#!/usr/bin/env bash
# Build, atomically replace, and restart ~/Applications/Plozz Mac Preview.app
# (com.thatcube.Plozz.Mac) without touching Store/Direct/iCloud-Test Mac apps
# or leaving a stale old Preview process running in memory.
set -euo pipefail
cd "$(dirname "$0")/.."
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"

REGEN=0
BUILD_ONLY=0
NO_BUILD=0
NO_LAUNCH=0
ACTIVATE=0
SOURCE_APP=""
DEST_APP="${PLOZZ_MAC_PREVIEW_APP:-$HOME/Applications/Plozz Mac Preview.app}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --regen) REGEN=1; shift ;;
        --build-only) BUILD_ONLY=1; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --no-launch) NO_LAUNCH=1; shift ;;
        --activate) ACTIVATE=1; shift ;;
        --app)
            [[ $# -ge 2 ]] || { echo "deploy-mac-preview.sh: --app requires a path" >&2; exit 2; }
            SOURCE_APP="$2"
            shift 2
            ;;
        --dest)
            [[ $# -ge 2 ]] || { echo "deploy-mac-preview.sh: --dest requires a path" >&2; exit 2; }
            DEST_APP="$2"
            shift 2
            ;;
        -h|--help)
            cat <<'EOF'
Usage: tools/deploy-mac-preview.sh [options]

Builds the standalone Plozz Mac Preview (com.thatcube.Plozz.Mac), quits any
running Plozz Mac Preview / widget process, atomically replaces
~/Applications/Plozz Mac Preview.app, and relaunches the new binary.

Options:
  --regen       Force full XcodeGen regeneration before building
  --build-only  Build and validate only; do not replace or restart the app
  --no-build    Install and restart an existing built bundle (see --app)
  --app PATH    Source .app bundle when using --no-build
  --dest PATH   Override destination path (default: ~/Applications/Plozz Mac Preview.app)
  --no-launch   Replace the bundle and stop any stale process without relaunching
  --activate    Bring Plozz Mac Preview to the foreground on relaunch
EOF
            exit 0
            ;;
        *)
            echo "deploy-mac-preview.sh: unknown option: $1" >&2
            exit 2
            ;;
    esac
done

if [[ "$BUILD_ONLY" == "1" && "$NO_BUILD" == "1" ]]; then
    echo "deploy-mac-preview.sh: --build-only and --no-build cannot be combined" >&2
    exit 2
fi

if [[ "$NO_BUILD" == "0" ]]; then
    build_args=()
    if [[ "$REGEN" == "1" ]]; then
        build_args+=(--regen)
    fi
    build_log="$(mktemp "${TMPDIR:-/tmp}/plozz-mac-preview-build.XXXXXXXX")"
    trap 'rm -f "$build_log"' EXIT
    tools/build-mac-preview.sh ${build_args[@]+"${build_args[@]}"} | tee "$build_log"
    if [[ -z "$SOURCE_APP" ]]; then
        SOURCE_APP="$(sed -n 's/^Standalone Mac Preview: //p' "$build_log" | tail -n 1)"
    fi
fi

if [[ "$BUILD_ONLY" == "1" ]]; then
    exit 0
fi

if [[ -z "$SOURCE_APP" ]]; then
    SOURCE_APP="$PWD/.build/mac-preview/Build/Products/Release/Plozz.app"
fi

INSTALL_SCRIPT='
import errno
import filecmp
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

PREVIEW_ID = os.environ.get("PLOZZ_MAC_PREVIEW_EXPECTED_ID") or "com.thatcube.Plozz.Mac"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

src = Path(sys.argv[1]).resolve()
dest = Path(os.path.expanduser(sys.argv[2]))
no_launch = sys.argv[3] == "1"
force_activate = sys.argv[4] == "1"


def fail(msg: str, code: int = 1) -> "None":
    print(f"deploy-mac-preview: {msg}", file=sys.stderr)
    raise SystemExit(code)


def read_plist(path: Path) -> dict:
    try:
        return plistlib.loads(path.read_bytes())
    except Exception as exc:
        fail(f"cannot read plist {path}: {exc}")


def verify_codesign(bundle: Path) -> None:
    if os.environ.get("PLOZZ_MAC_PREVIEW_SKIP_CODESIGN") == "1":
        return
    res = subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(bundle)],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        fail(f"codesign verification failed for {bundle}: {res.stderr.strip()}")


if not src.is_dir():
    fail(f"built Mac Preview bundle not found at {src}")

src_info = read_plist(src / "Contents/Info.plist")
src_id = src_info.get("CFBundleIdentifier")
if src_id != PREVIEW_ID:
    fail(f"refusing source bundle with CFBundleIdentifier={src_id!r} (expected {PREVIEW_ID})")

src_widget_plist = src / "Contents/PlugIns/PlozzMacWidgets.appex/Contents/Info.plist"
if src_widget_plist.is_file():
    w_id = read_plist(src_widget_plist).get("CFBundleIdentifier")
    if w_id != f"{PREVIEW_ID}.Widgets":
        fail(f"unexpected widget CFBundleIdentifier={w_id!r}")

src_exec = src / "Contents/MacOS" / str(src_info.get("CFBundleExecutable") or "Plozz")
if not src_exec.is_file():
    fail(f"missing executable {src_exec}")

verify_codesign(src)

# Refuse symlinks anywhere at dest or its parent, and never touch /Applications/Plozz.app.
if dest.is_symlink() or dest.parent.is_symlink():
    fail(f"refusing symlinked destination path: {dest}")
dest.parent.mkdir(parents=True, exist_ok=True)
resolved_parent = dest.parent.resolve()
dest_real = resolved_parent / dest.name
if str(dest_real) == "/Applications/Plozz.app":
    fail("refusing to overwrite /Applications/Plozz.app")

if dest.exists():
    if not dest.is_dir():
        fail(f"destination exists and is not an app bundle directory: {dest}")
    existing_plist = dest / "Contents/Info.plist"
    if not existing_plist.is_file():
        fail(f"existing destination lacks Contents/Info.plist: {dest}")
    existing_id = read_plist(existing_plist).get("CFBundleIdentifier")
    if existing_id != PREVIEW_ID:
        fail(
            f"refusing to overwrite {dest} because its CFBundleIdentifier is "
            f"{existing_id!r} (expected {PREVIEW_ID})"
        )


def was_preview_frontmost() -> bool:
    if os.environ.get("PLOZZ_MAC_PREVIEW_ASSUME_FRONTMOST") == "1":
        return True
    if os.environ.get("PLOZZ_MAC_PREVIEW_ASSUME_FRONTMOST") == "0":
        return False
    try:
        front_asn = subprocess.check_output(["lsappinfo", "front"], text=True, timeout=3).strip()
        if not front_asn:
            return False
        info = subprocess.check_output(
            ["lsappinfo", "info", "-only", "bundleid", front_asn],
            text=True,
            timeout=3,
        )
        return f"\"{PREVIEW_ID}\"" in info
    except Exception:
        return False


def matching_preview_pids() -> list[int]:
    prefixes = {f"{dest}/Contents/", f"{dest_real}/Contents/"}
    out = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True, timeout=10)
    me = os.getpid()
    found: list[int] = []
    for raw in out.splitlines():
        stripped = raw.strip()
        if not stripped:
            continue
        parts = stripped.split(None, 1)
        if len(parts) != 2:
            continue
        try:
            pid = int(parts[0])
        except ValueError:
            continue
        comm = parts[1]
        if pid != me and any(comm.startswith(prefix) for prefix in prefixes):
            found.append(pid)
    return found


def stop_existing_preview() -> set[int]:
    initial = set(matching_preview_pids())
    if not initial:
        return set()
    for pid in initial:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        remaining = matching_preview_pids()
        if not remaining:
            return initial
        time.sleep(0.15)
    for pid in matching_preview_pids():
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    kill_deadline = time.monotonic() + 3.0
    while time.monotonic() < kill_deadline:
        if not matching_preview_pids():
            return initial
        time.sleep(0.1)
    still = matching_preview_pids()
    if still:
        fail(f"could not terminate existing Plozz Mac Preview process(es): {still}")
    return initial


stage_dir = Path(tempfile.mkdtemp(prefix=".plozz-mac-preview-stage.", dir=resolved_parent))
try:
    staged_app = stage_dir / dest.name
    subprocess.run(["ditto", str(src), str(staged_app)], check=True, timeout=120)
    subprocess.run(
        ["xattr", "-dr", "com.apple.quarantine", str(staged_app)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
        timeout=15,
    )
    verify_codesign(staged_app)

    activate = force_activate or was_preview_frontmost()
    stopped_pids = stop_existing_preview()

    backup_app = stage_dir / "previous.app"
    had_existing = dest_real.exists()
    if had_existing:
        dest_real.rename(backup_app)
    try:
        staged_app.rename(dest_real)
    except Exception as exc:
        if had_existing and backup_app.exists() and not dest_real.exists():
            backup_app.rename(dest_real)
        fail(f"atomic bundle replacement failed: {exc}")

    verify_codesign(dest_real)
    dest_exec = dest_real / "Contents/MacOS" / src_exec.name
    if not filecmp.cmp(str(src_exec), str(dest_exec), shallow=False):
        fail("installed executable bytes do not match built executable")
finally:
    shutil.rmtree(stage_dir, ignore_errors=True)

if Path(LSREGISTER).is_file() and os.environ.get("PLOZZ_MAC_PREVIEW_SKIP_LSREGISTER") != "1":
    subprocess.run(
        [LSREGISTER, "-f", str(dest_real)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
        timeout=15,
    )

version = src_info.get("CFBundleShortVersionString", "?")
build = src_info.get("CFBundleVersion", "?")

if no_launch:
    print(f"Installed Plozz Mac Preview {version} ({build}) at {dest_real} [launch skipped]")
    raise SystemExit(0)

open_bin = os.environ.get("PLOZZ_MAC_PREVIEW_OPEN_BIN", "/usr/bin/open")
open_cmd = [open_bin]
if not activate:
    open_cmd.append("-g")
open_cmd.append(str(dest_real))
subprocess.run(open_cmd, check=True, timeout=30)

expected_execs = {f"{dest}/Contents/MacOS/{src_exec.name}", f"{dest_real}/Contents/MacOS/{src_exec.name}"}
launch_deadline = time.monotonic() + 10.0
launched_pid = None
while time.monotonic() < launch_deadline:
    out = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True, timeout=10)
    for raw in out.splitlines():
        parts = raw.strip().split(None, 1)
        if len(parts) == 2 and parts[1] in expected_execs:
            try:
                candidate = int(parts[0])
            except ValueError:
                continue
            if candidate not in stopped_pids:
                launched_pid = candidate
                break
    if launched_pid is not None:
        break
    time.sleep(0.2)

if launched_pid is None:
    fail(f"installed Plozz Mac Preview {version} ({build}) at {dest_real}, but new process did not appear within 10s")

mode = "activated" if activate else "background-ready"
print(f"Deployed and restarted Plozz Mac Preview {version} ({build}) at {dest_real} [PID {launched_pid}, {mode}]")
'

/usr/bin/python3 tools/lib/physical-device-lock.py --owner "deploy-mac-preview" "mac-preview-app" -- \
    /usr/bin/python3 -c "$INSTALL_SCRIPT" "$SOURCE_APP" "$DEST_APP" "$NO_LAUNCH" "$ACTIVATE"
