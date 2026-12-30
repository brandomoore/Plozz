#!/usr/bin/env bash

# Configure Xcode's SwiftPM storage without sharing mutable checkout state
# between independent writers. The compressed repository/artifact cache is safe
# to reuse; checkouts and artifact extraction remain private to the caller.
configure_plozz_package_resolution() {
  if [[ "$#" -ne 1 || -z "$1" ]]; then
    echo "configure_plozz_package_resolution: expected a writer-specific checkout path" >&2
    return 2
  fi

  local cloned_source_packages="$1"
  local package_cache="${PLOZZ_PACKAGE_CACHE_PATH:-$HOME/Library/Caches/org.swift.swiftpm}"
  PACKAGE_RESOLUTION_ARGS=(
    -clonedSourcePackagesDirPath "$cloned_source_packages"
    -packageCachePath "$package_cache"
    -onlyUsePackageVersionsFromResolvedFile
  )
  # Skipping updates is only safe while the checkout, or the cache a new one is cloned
  # from, has every pinned commit.
  if plozz_package_checkout_has_pins "$cloned_source_packages" "$package_cache"; then
    PACKAGE_RESOLUTION_ARGS+=(-skipPackageUpdates)
  fi
}

plozz_package_checkout_has_pins() {
  local repositories="$1/repositories" resolved="${PLOZZ_PACKAGE_RESOLVED:-Package.resolved}"
  [[ -d "$repositories" ]] || repositories="$2/repositories"
  local name revision repository
  [[ -d "$repositories" && -f "$resolved" ]] || return 0
  while read -r name revision; do
    for repository in "$repositories/$name"-*; do
      [[ -d "$repository" ]] || continue
      git -c safe.bareRepository=all -C "$repository" cat-file -e "$revision" 2>/dev/null || return 1
    done
  done < <(/usr/bin/python3 -c '
import json, sys
for pin in json.load(open(sys.argv[1]))["pins"]:
    if pin["state"].get("revision"):
        name = pin["location"].rstrip("/").rsplit("/", 1)[-1]
        print(name[:-4] if name.endswith(".git") else name, pin["state"]["revision"])
' "$resolved")
}
