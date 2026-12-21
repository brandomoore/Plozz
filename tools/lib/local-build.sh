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
