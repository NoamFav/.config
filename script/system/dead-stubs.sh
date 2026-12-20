#!/usr/bin/env bash
# Steam shortcuts in ~/Applications whose game is no longer installed
set -euo pipefail

vdf="$HOME/Library/Application Support/Steam/steamapps/libraryfolders.vdf"
libs=$(grep -oE '"path"[[:space:]]+"[^"]+"' "$vdf" | sed -E 's/.*"([^"]+)"$/\1/')

for app in ~/Applications/*.app; do
    id=$(grep -rhaoE 'steam://(run|rungameid)/[0-9]+' "$app" 2>/dev/null |
        head -1 | grep -oE '[0-9]+$') || continue # not a Steam stub → skip
    found=0
    while IFS= read -r lib; do
        [[ -f "$lib/steamapps/appmanifest_$id.acf" ]] && {
            found=1
            break
        }
    done <<<"$libs"
    ((found)) || echo "$app"
done
