#!/usr/bin/env python3
"""Host-wide cross-worktree lock for physical Apple devices (Apple TV / iOS).

Prevents two concurrent agent sessions from installing, launching, profiling,
or running XCTest drivers on the same physical device simultaneously, even when
one session passes a CoreDevice UUID and another passes the hardware UDID.
Supports nested re-entry within the same process tree via inherited lock FDs.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import runpy
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
ALIAS_CACHE_TTL_SEC = 60.0


class DeviceBusyError(RuntimeError):
    """Raised when wait=False and another process holds the physical device lock."""


class DeviceLockSecurityError(RuntimeError):
    """Raised when the device lock directory or lock file is a symlink."""


def _sanitize_key(raw: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_-]", "_", raw.strip().lower())
    if not cleaned:
        raise ValueError("Empty physical device identifier")
    return cleaned


def _parse_devicectl_aliases(payload: dict) -> dict[str, str]:
    aliases: dict[str, str] = {}
    devices = payload.get("result", {}).get("devices", [])
    if not isinstance(devices, list):
        return aliases
    for entry in devices:
        if not isinstance(entry, dict):
            continue
        hw = entry.get("hardwareProperties") or {}
        if hw.get("reality") != "physical":
            continue
        udid = str(hw.get("udid") or "").strip()
        core_id = str(entry.get("identifier") or "").strip()
        dp = entry.get("deviceProperties") or {}
        name = str(dp.get("name") or "").strip()
        canonical_raw = udid or core_id
        if not canonical_raw:
            continue
        canonical = _sanitize_key(canonical_raw)
        for candidate in (udid, core_id, name):
            if candidate:
                aliases[candidate.lower()] = canonical
                aliases[_sanitize_key(candidate)] = canonical
    return aliases


def _load_aliases(locks_dir: Path) -> dict[str, str]:
    fixture = os.environ.get("PLOZZ_DEVICE_ALIAS_JSON")
    if fixture:
        try:
            return _parse_devicectl_aliases(json.loads(Path(fixture).read_text(encoding="utf-8")))
        except (OSError, ValueError):
            return {}

    if os.environ.get("PLOZZ_SKIP_DEVICE_ALIAS_LOOKUP") == "1":
        return {}

    cache_path = locks_dir / ".device-aliases.json"
    if cache_path.is_symlink():
        raise DeviceLockSecurityError("Refusing symlinked device alias cache")
    now = time.time()
    if cache_path.is_file():
        try:
            cached = json.loads(cache_path.read_text(encoding="utf-8"))
            if isinstance(cached, dict) and now - float(cached.get("ts", 0)) < ALIAS_CACHE_TTL_SEC:
                table = cached.get("aliases")
                if isinstance(table, dict):
                    return {str(k): str(v) for k, v in table.items()}
        except (OSError, ValueError, TypeError):
            pass

    try:
        with tempfile.NamedTemporaryFile(prefix="devicectl-", suffix=".json", dir=locks_dir, delete=True) as tmp:
            proc = subprocess.run(
                ["xcrun", "devicectl", "list", "devices", "--json-output", tmp.name],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=6,
                check=False,
            )
            if proc.returncode != 0:
                return {}
            aliases = _parse_devicectl_aliases(json.loads(Path(tmp.name).read_text(encoding="utf-8")))
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}

    try:
        pending = locks_dir / f".device-aliases.{os.getpid()}.tmp"
        pending.write_text(json.dumps({"ts": now, "aliases": aliases}), encoding="utf-8")
        pending.replace(cache_path)
    except OSError:
        pass
    return aliases


def resolve_canonical_device_key(device: str, locks_dir: Path | None = None) -> str:
    raw = device.strip()
    if not raw:
        raise ValueError("Missing physical device identifier")
    fallback = _sanitize_key(raw)
    if locks_dir is None:
        return fallback
    aliases = _load_aliases(locks_dir)
    return aliases.get(raw.lower()) or aliases.get(fallback) or fallback


def _parse_held_env(raw: str) -> dict[str, int]:
    held: dict[str, int] = {}
    for item in raw.split(","):
        item = item.strip()
        if "=" not in item:
            continue
        k, _, v = item.partition("=")
        try:
            fd = int(v)
            if k and fd >= 3:
                held[k] = fd
        except ValueError:
            continue
    return held


def _format_held_env(mapping: dict[str, int]) -> str:
    return ",".join(f"{k}={fd}" for k, fd in sorted(mapping.items()))


def _describe_holder(meta_path: Path) -> str:
    if not meta_path.is_file() or meta_path.is_symlink():
        return ""
    try:
        info = json.loads(meta_path.read_text(encoding="utf-8"))
        pid = info.get("pid")
        owner = info.get("owner")
        if pid and owner:
            return f" (owned by PID {pid}: {owner})"
        if pid:
            return f" (owned by PID {pid})"
    except (OSError, ValueError):
        pass
    return ""


@contextmanager
def physical_device_lock(
    device: str,
    *,
    wait: bool = True,
    timeout: float = 1800.0,
    owner: str = "plozz",
):
    locks_dir = Path(
        os.environ.get("PLOZZ_DEVICE_LOCKS_DIR")
        or (Path.home() / ".local/state/plozz-device-locks")
    )
    if locks_dir.is_symlink():
        raise DeviceLockSecurityError(f"Refusing redirected physical device lock directory: {locks_dir}")
    locks_dir.mkdir(parents=True, exist_ok=True)

    key = resolve_canonical_device_key(device, locks_dir)
    lock_path = locks_dir / f"{key}.lock"
    meta_path = locks_dir / f"{key}.owner.json"
    if lock_path.is_symlink() or meta_path.is_symlink():
        raise DeviceLockSecurityError(f"Refusing redirected physical device lock file: {lock_path}")

    prev_env = os.environ.get("PLOZZ_HELD_DEVICE_LOCKS", "")
    held = _parse_held_env(prev_env)
    if key in held and lock_path.exists():
        inherited_fd = held[key]
        try:
            fd_stat = os.fstat(inherited_fd)
            path_stat = lock_path.stat()
            if (fd_stat.st_dev, fd_stat.st_ino) == (path_stat.st_dev, path_stat.st_ino):
                yield key
                return
        except OSError:
            pass

    fh = lock_path.open("a+")
    fd = fh.fileno()
    deadline = time.monotonic() + timeout
    announced = False
    try:
        while True:
            if lock_path.is_symlink() or meta_path.is_symlink():
                raise DeviceLockSecurityError(f"Refusing redirected physical device lock file: {lock_path}")
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError as exc:
                holder = _describe_holder(meta_path)
                if not wait:
                    raise DeviceBusyError(
                        f"Physical device {device} ({key}) is currently in use{holder}. "
                        "It has not been interrupted."
                    ) from exc
                if not announced:
                    print(
                        f"Waiting for physical device {device} ({key}){holder}...",
                        file=sys.stderr,
                        flush=True,
                    )
                    announced = True
                if time.monotonic() >= deadline:
                    raise TimeoutError(
                        f"Timed out after {timeout:g}s waiting for physical device {device} ({key}){holder}."
                    ) from exc
                time.sleep(0.5)

        try:
            meta_path.write_text(
                json.dumps(
                    {
                        "pid": os.getpid(),
                        "owner": owner,
                        "device": device,
                        "canonicalKey": key,
                        "acquiredAt": time.time(),
                    }
                )
                + "\n",
                encoding="utf-8",
            )
        except OSError:
            pass

        updated_held = dict(held)
        updated_held[key] = fd
        os.environ["PLOZZ_HELD_DEVICE_LOCKS"] = _format_held_env(updated_held)
        try:
            yield key
        finally:
            if prev_env:
                os.environ["PLOZZ_HELD_DEVICE_LOCKS"] = prev_env
            else:
                os.environ.pop("PLOZZ_HELD_DEVICE_LOCKS", None)
    finally:
        fh.close()


def _collect_pass_fds() -> tuple[int, ...]:
    fds: list[int] = []
    try:
        lease_fds = runpy.run_path(str(ROOT / "tools/run-bounded.py"))["inherited_lease_fds"]()
        for fd in lease_fds:
            if fd not in fds:
                fds.append(fd)
    except Exception:
        pass
    for name in ("PLOZZ_MAIN_LANDING_FD",):
        raw = os.environ.get(name)
        if raw:
            try:
                fd = int(raw)
                if fd >= 3 and fd not in fds:
                    os.fstat(fd)
                    fds.append(fd)
            except (ValueError, OSError):
                pass
    for fd in _parse_held_env(os.environ.get("PLOZZ_HELD_DEVICE_LOCKS", "")).values():
        try:
            os.fstat(fd)
            if fd not in fds:
                fds.append(fd)
        except OSError:
            pass
    return tuple(fds)


def main(argv: list[str] | None = None) -> int:
    args_list = list(sys.argv[1:] if argv is None else argv)
    if "--" not in args_list:
        print(
            "usage: physical-device-lock.py [--no-wait] [--timeout SECS] [--owner LABEL] <device> -- <command...>",
            file=sys.stderr,
        )
        return 2
    sep = args_list.index("--")
    head, cmd = args_list[:sep], args_list[sep + 1 :]
    if not cmd:
        print("physical-device-lock.py: missing command after --", file=sys.stderr)
        return 2

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--no-wait", action="store_true")
    parser.add_argument("--timeout", type=float, default=1800.0)
    parser.add_argument("--owner", default="cli")
    parser.add_argument("device")
    parsed = parser.parse_args(head)

    try:
        with physical_device_lock(
            parsed.device,
            wait=not parsed.no_wait,
            timeout=parsed.timeout,
            owner=parsed.owner,
        ):
            keep_fds = _collect_pass_fds()
            proc = subprocess.Popen(cmd, pass_fds=keep_fds)

            def _forward(signum, _frame):
                if proc.poll() is None:
                    try:
                        proc.send_signal(signum)
                    except OSError:
                        pass

            for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
                signal.signal(sig, _forward)
            return proc.wait()
    except (DeviceBusyError, DeviceLockSecurityError, TimeoutError) as exc:
        print(f"physical-device-lock: {exc}", file=sys.stderr)
        return 75
    except ValueError as exc:
        print(f"physical-device-lock: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
