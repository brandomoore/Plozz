#!/usr/bin/env bash
# Run from the checkout root, inside the shared Apple build lease. The shell
# holds both descriptors through build, test, product inspection and teardown.
lock_plozz_build() {
  local lane="$1" access="$2" locks="$PWD/.build/local-build-locks"
  if [[ ! "$lane" =~ ^[a-zA-Z0-9_-]+$ || "$lane" == project || ( "$access" != read && "$access" != write ) ]]; then
    echo "Invalid local build lane or project access mode" >&2
    return 2
  fi
  # Nested invocations can inherit the host lease on nonstandard descriptors.
  case ":${APPLE_BUILD_LEASE_LOCK_FD:-}:${APPLE_BUILD_LEASE_PROOF_FD:-}:" in
    *:4:*|*:5:*) echo "Local build lock descriptor conflicts with the Apple build lease" >&2; return 75 ;;
  esac
  if [[ -L .build || -L "$locks" || -L "$locks/project.lock" || -L "$locks/$lane.lock" ]]; then
    echo "Refusing redirected worktree build locks" >&2
    return 75
  fi
  mkdir -p "$locks"
  exec 4>>"$locks/project.lock" 5>>"$locks/$lane.lock"
  /usr/bin/python3 - "$lane" "$access" <<'PY'
import fcntl
import signal
import sys

lane, access = sys.argv[1:]

def timeout(*_):
    print(f"Timed out waiting for this checkout's {lane} build. No build was interrupted.", file=sys.stderr)
    sys.exit(75)

signal.signal(signal.SIGALRM, timeout)
signal.alarm(3600)
# Lock the writer first so a second queued build doesn't hold a project read lock.
for fd, mode, name in [(5, fcntl.LOCK_EX, lane),
                       (4, fcntl.LOCK_EX if access == "write" else fcntl.LOCK_SH, "Xcode project")]:
    try:
        fcntl.flock(fd, mode | fcntl.LOCK_NB)
    except BlockingIOError:
        print(f"Waiting for this checkout's {name}...", file=sys.stderr, flush=True)
        fcntl.flock(fd, mode)
PY
}

# Running built tests doesn't read the project, so let other builds regenerate it.
release_plozz_project_lock() {
  exec 4>&-
}

# Ordinary builds can read an existing project concurrently. Generation and
# package scheme discovery mutate the same project even across platforms.
prepare_plozz_debug_project() {
  local lane="$1" regen="${2:-0}"
  if [[ "$regen" == 1 || ! -f Plozz.xcodeproj/project.pbxproj ]]; then
    lock_plozz_build "$lane" write
    if [[ "$regen" == 1 || ! -f Plozz.xcodeproj/project.pbxproj ]]; then
      tools/generate-project.sh
    fi
  else
    lock_plozz_build "$lane" read
    if [[ ! -f Plozz.xcodeproj/project.pbxproj ]]; then
      echo "Xcode project disappeared while waiting for a build lock" >&2
      return 75
    fi
  fi
}

# The app and its hosted tests use the same SDK, Debug products and pinned
# dependencies. Test selectors, simulator UUIDs and task names are not cache keys.
plozz_debug_storage() {
  case "$1" in
    macos|ios|tvos) ;;
    *) echo "Unknown local build platform: $1" >&2; return 2 ;;
  esac
  PLOZZ_DEBUG_ROOT="$PWD/.build/xcbuild/$1-debug"
  if [[ -L .build/xcbuild || -L "$PLOZZ_DEBUG_ROOT" || -L "$PLOZZ_DEBUG_ROOT/SourcePackages" ]]; then
    echo "Refusing redirected worktree build storage" >&2
    return 75
  fi
  configure_plozz_package_resolution "${2:-$PLOZZ_DEBUG_ROOT/SourcePackages}"
}

# Share Xcode's content-addressed compilation cache (CAS) and module cache
# across local worktrees even when each checkout uses its own DerivedData path.
# Disabled by default in CI; set PLOZZ_SHARED_CACHE=0 to opt out locally.
configure_plozz_shared_build_caches() {
  local enabled="${PLOZZ_SHARED_CACHE:-}"
  if [[ -z "$enabled" ]]; then
    if [[ "${CI:-}" == "true" || "${GITHUB_ACTIONS:-}" == "true" ]]; then
      enabled=0
    else
      enabled=1
    fi
  fi
  if [[ "$enabled" == "0" ]]; then
    PLOZZ_SHARED_CACHE_ARGS=()
    return 0
  fi

  local default_dd="${HOME}/Library/Developer/Xcode/DerivedData"
  local cas_path="${PLOZZ_COMPILATION_CACHE_PATH:-$default_dd/CompilationCache.noindex}"
  local module_cache="${PLOZZ_MODULE_CACHE_PATH:-$default_dd/ModuleCache.noindex}"
  local limit_mb="${PLOZZ_COMPILATION_CACHE_LIMIT_MB:-20480}"
  if [[ ! "$limit_mb" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid PLOZZ_COMPILATION_CACHE_LIMIT_MB: $limit_mb" >&2
    return 2
  fi
  if [[ -L "$cas_path" || -L "$module_cache" ]]; then
    echo "Refusing redirected shared build caches" >&2
    return 75
  fi

  PLOZZ_SHARED_CACHE_ARGS=(
    COMPILATION_CACHE_ENABLE_CACHING=YES
    "COMPILATION_CACHE_CAS_PATH=$cas_path"
    "COMPILATION_CACHE_LIMIT_SIZE=$limit_mb"
    "MODULE_CACHE_DIR=$module_cache"
  )
}

# Throttle parallel local Xcode builds across worktrees so multiple agents
# saturate cores cleanly instead of thrashing CPU and antivirus I/O.
# Disabled by default in CI; tune via PLOZZ_MAX_CONCURRENT_BUILDS / PLOZZ_XCODE_JOBS.
configure_plozz_build_concurrency() {
  local jobs="${PLOZZ_XCODE_JOBS:-}"
  PLOZZ_XCODE_JOBS_AUTO=0
  if [[ -z "$jobs" ]]; then
    if [[ "${CI:-}" == "true" || "${GITHUB_ACTIONS:-}" == "true" ]]; then
      jobs=0
    else
      jobs=10
      PLOZZ_XCODE_JOBS_AUTO=1
    fi
  fi
  if [[ "$jobs" == "0" ]]; then
    PLOZZ_XCODE_JOBS_ARGS=()
  elif [[ "$jobs" =~ ^[1-9][0-9]*$ ]]; then
    PLOZZ_XCODE_JOBS_ARGS=(-jobs "$jobs")
  else
    echo "Invalid PLOZZ_XCODE_JOBS: $jobs" >&2
    return 2
  fi

  local max_slots="${PLOZZ_MAX_CONCURRENT_BUILDS:-}"
  if [[ -z "$max_slots" ]]; then
    if [[ "${CI:-}" == "true" || "${GITHUB_ACTIONS:-}" == "true" ]]; then
      max_slots=0
    else
      max_slots=2
    fi
  fi
  if [[ "$max_slots" == "0" || "$max_slots" =~ ^[1-9][0-9]*$ ]]; then
    PLOZZ_MAX_CONCURRENT_BUILDS_RESOLVED="$max_slots"
  else
    echo "Invalid PLOZZ_MAX_CONCURRENT_BUILDS: $max_slots" >&2
    return 2
  fi
}

plozz_run_in_host_build_slot() {
  if [[ -z "${PLOZZ_MAX_CONCURRENT_BUILDS_RESOLVED+x}" ]]; then
    configure_plozz_build_concurrency
  fi
  local max_slots="$PLOZZ_MAX_CONCURRENT_BUILDS_RESOLVED"
  if [[ "$max_slots" == "0" ]]; then
    "$@"
    return $?
  fi

  local slots_dir="${PLOZZ_HOST_BUILD_SLOTS_DIR:-$HOME/.local/state/plozz-build-slots}"
  if [[ -L "$slots_dir" ]]; then
    echo "Refusing redirected host build slots" >&2
    return 75
  fi
  mkdir -p "$slots_dir"

  local slot_script='
import fcntl
import os
import signal
import subprocess
import sys
import time

slots_dir = sys.argv[1]
max_slots = int(sys.argv[2])
auto_jobs = sys.argv[3]
if sys.argv[4] != "--" or len(sys.argv) < 6:
    print("plozz_run_in_host_build_slot: missing command", file=sys.stderr)
    sys.exit(2)
cmd = list(sys.argv[5:])

fd_env_names = (
    "APPLE_BUILD_LEASE_LOCK_FD",
    "APPLE_BUILD_LEASE_PROOF_FD",
    "APPLE_BUILD_LEASE_POLICY_LOCK_FD",
    "APPLE_BUILD_LEASE_ROLLOUT_FD",
    "PLOZZ_MAIN_LANDING_FD",
)
keep_fds = []
for name in fd_env_names:
    raw = os.environ.get(name)
    if not raw:
        continue
    try:
        fd = int(raw)
        if fd >= 3:
            os.fstat(fd)
            if fd not in keep_fds:
                keep_fds.append(fd)
    except (ValueError, OSError):
        continue

slot_paths = [os.path.join(slots_dir, f"slot-{i}.lock") for i in range(max_slots)]
for p in slot_paths:
    if os.path.islink(p):
        print(f"Refusing redirected host build slot lock: {p}", file=sys.stderr)
        sys.exit(75)

deadline = time.monotonic() + 3600
announced = False
lock_fh = None
acquired_path = None
while lock_fh is None:
    for p in slot_paths:
        if os.path.islink(p):
            print(f"Refusing redirected host build slot lock: {p}", file=sys.stderr)
            sys.exit(75)
        fh = open(p, "a")
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            lock_fh = fh
            acquired_path = p
            break
        except BlockingIOError:
            fh.close()
    if lock_fh is None:
        if not announced:
            print(f"Waiting for one of {max_slots} host Xcode build slots...", file=sys.stderr, flush=True)
            announced = True
        if time.monotonic() >= deadline:
            print("Timed out waiting for a host Xcode build slot.", file=sys.stderr)
            sys.exit(75)
        time.sleep(0.25)

if auto_jobs == "1" and max_slots >= 2:
    sibling_busy = False
    for p in slot_paths:
        if p == acquired_path or os.path.islink(p):
            continue
        try:
            probe_fh = open(p, "a")
        except OSError:
            continue
        try:
            fcntl.flock(probe_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sibling_busy = True
        finally:
            probe_fh.close()
        if sibling_busy:
            break
    if sibling_busy:
        for idx in range(len(cmd) - 1):
            if cmd[idx] == "-jobs" and cmd[idx + 1] == "10":
                cmd[idx + 1] = "6"
                break

proc = None

def _forward(signum, _frame):
    if proc is not None and proc.poll() is None:
        try:
            proc.send_signal(signum)
        except OSError:
            pass

for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(sig, _forward)

try:
    proc = subprocess.Popen(cmd, pass_fds=tuple(keep_fds))
    sys.exit(proc.wait())
finally:
    lock_fh.close()
'
  /usr/bin/python3 -c "$slot_script" "$slots_dir" "$max_slots" "${PLOZZ_XCODE_JOBS_AUTO:-0}" -- "$@"
}

# A beta Xcode can hang before launching any test once a newer Xcode has updated the shared
# system frameworks. Launch with the newest installed release; builds keep the active Xcode.
plozz_test_developer_dir() {
  local active applications="${PLOZZ_APPLICATIONS:-/Applications}"
  active="${DEVELOPER_DIR:-$(xcode-select -p)}"
  if [[ -n "${DEVELOPER_DIR:-}" || "$(printf '%s' "$active" | tr '[:upper:]' '[:lower:]')" != *beta* ]]; then
    echo "$active"
    return
  fi
  local app version newest="" newest_version=0
  for app in "$applications"/Xcode*.app; do
    [[ "$(printf '%s' "$app" | tr '[:upper:]' '[:lower:]')" != *beta* && -d "$app/Contents/Developer" ]] || continue
    version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist" 2>/dev/null)" || continue
    if [[ "$(printf '%s\n%s\n' "$newest_version" "$version" | sort -V | tail -n 1)" == "$version" ]]; then
      newest="$app/Contents/Developer" newest_version="$version"
    fi
  done
  echo "${newest:-$active}"
}

# Prints the test manifest that build-for-testing just wrote for a scheme.
plozz_test_manifest() {
  local manifest
  manifest="$(ls -t "$1/Build/Products/$2"_*.xctestrun 2>/dev/null | head -n 1)"
  [[ -n "$manifest" ]] || { echo "No test manifest was built for $2." >&2; return 1; }
  echo "$manifest"
}
