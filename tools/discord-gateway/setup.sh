#!/usr/bin/env bash
# Run interactively on the Docker host, outside any source checkout.
set -euo pipefail
set +x
cd "$(dirname "$0")"
: "${PLOZZ_GATEWAY_SECRETS:?Set an absolute private directory outside the checkout}"
[[ "$PLOZZ_GATEWAY_SECRETS" == /* && -t 0 ]] || { echo "Use an absolute path and an interactive terminal." >&2; exit 1; }
umask 077
mkdir -p "$PLOZZ_GATEWAY_SECRETS"
trap 'rm -f "$PLOZZ_GATEWAY_SECRETS/discord.new" "$PLOZZ_GATEWAY_SECRETS/dispatch.new"' EXIT
for name in discord dispatch; do
    if [[ "$name" == discord ]]; then
        prompt="Existing Discord bot token"
    else
        prompt="Plozz-only GitHub Actions dispatch token"
    fi
    read -r -s -p "$prompt: " value
    echo
    [[ -n "$value" ]] || { echo "Missing $name credential." >&2; exit 1; }
    printf '%s\n' "$value" > "$PLOZZ_GATEWAY_SECRETS/$name.new"
    unset value
    chown 10001:10001 "$PLOZZ_GATEWAY_SECRETS/$name.new"
    chmod 400 "$PLOZZ_GATEWAY_SECRETS/$name.new"
done
for name in discord dispatch; do
    mv "$PLOZZ_GATEWAY_SECRETS/$name.new" "$PLOZZ_GATEWAY_SECRETS/$name"
done
docker compose up -d --build --force-recreate listener
