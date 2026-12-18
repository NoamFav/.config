#!/usr/bin/env bash
# Apps in /Applications that some cask knows by bundle ID but brew doesn't manage
set -euo pipefail

idx=$(mktemp)
trap 'rm -f "$idx"' EXIT
curl -fsSL https://formulae.brew.sh/api/cask.json |
    jq -r '.[] | "\(.token)\t\(tostring)"' >"$idx" # one line per cask: token + entire cask JSON

installed=$(brew list --cask -1)

for app in /Applications/*.app; do
    [[ -d "$app/Contents/_MASReceipt" ]] && continue # App Store
    id=$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null) || continue
    [[ $id == com.apple.* ]] && continue # Apple stuff gets referenced by half the casks
    tokens=$(grep -F -- "$id" "$idx" | cut -f1 || true)
    [[ -z $tokens ]] && continue
    grep -qxF -f <(printf '%s\n' "$tokens") <<<"$installed" && continue
    printf '%-28s %-38s %s\n' "${app##*/}" "$id" "$(paste -sd' ' - <<<"$tokens")"
done
