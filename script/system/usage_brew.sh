#!/usr/bin/env bash
# brew-usage-check.sh: do I actually use the "Meh" packages from the Brew audit sheet?
#
# Read-only. Uninstalls nothing, changes nothing, and nothing leaves the machine.
# What it checks for each package:
#   - Shell history: atuin, zsh, bash, fish, nushell. Counts runs of each of the
#     package's binaries, total and in the last 90 days, plus the date of the last run.
#   - Config references: greps your dotfiles for the binary names
#     (sketchybar/hammerspoon scripts, aliases, nvim LSP setup...).
#   - Last access time of the binaries on disk (a weak hint: APFS updates atime lazily).
#   - For casks, Spotlight's "last used" date of the .app.
#   - Whether brew recorded it as installed on request, when it was installed, and its size.
# Output: a table on screen, plus ~/brew-usage-report.tsv
#
# Usage:  bash brew-usage-check.sh            (DAYS=180 bash brew-usage-check.sh to widen "recent")

set -u
export LC_ALL=C
DAYS=${DAYS:-90}
OUT="$HOME/brew-usage-report.tsv"

MEH_FORMULAE="aha aircrack-ng amass apr-util arduino-cli aria2 armadillo asciiquarium automake bettercap bfg bison boost bottom c cbonsai cloudflared cmatrix coursier cpanminus cproto docker dotnet dua-cli espeak-ng ettercap feh figlet fish fontforge git-secrets gnuplot gobuster gsl gtop htop http-server ifstat latexml lazydocker libimobiledevice libpq librtlsdr libvterm lolcat lsd macmon masscan massdns mycli mysql-client ncdu nginx nsnake nushell octave oh-my-posh openal-soft opencore-amr openfst osx-cpu-temp perl picocom pipes-sh plantuml pnpm poetry pydantic-core scala sentencepiece slides starship swig taplo tor tty-clock typewritten unbound vim winetricks wxwidgets yarn z3 zellij"
MEH_CASKS="basictex mitmproxy notion-cli wireshark"
# Dependencies that would be autoremoved along with the Meh set but have CLIs you might use directly
WATCH_FORMULAE="node imagemagick ghostscript tesseract graphviz gcc ruby"
# Names too generic to grep configs for (vim matches every nvim config line, etc.)
NO_CONFIG_GREP=" c vim perl "

die() {
    echo "error: $*" >&2
    exit 1
}
command -v brew >/dev/null || die "brew not found"
command -v jq >/dev/null || die "jq not found (brew install jq)"

T=$(mktemp -d "${TMPDIR:-/tmp}/brewusage.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$T"' EXIT
NOW=$(date +%s)
CUTOFF=$((NOW - DAYS * 86400))
OS=$(uname -s)
BREW_PREFIX=$(brew --prefix)
CELLAR=$(brew --cellar)
CASKROOM=$(brew --caskroom 2>/dev/null || echo "$BREW_PREFIX/Caskroom")

fmt_date() { # epoch -> YYYY-MM-DD, "-" for 0/empty
    [ -z "${1:-}" ] || [ "$1" = 0 ] && {
        echo "-"
        return
    }
    if [ "$OS" = Darwin ]; then date -r "$1" +%Y-%m-%d; else date -d "@$1" +%Y-%m-%d; fi
}
file_atime() {
    if [ "$OS" = Darwin ]; then stat -L -f %a "$1" 2>/dev/null; else stat -L -c %X "$1" 2>/dev/null; fi
}
human_kb() { awk -v k="${1:-0}" 'BEGIN{ if(k>=1048576) printf "%.1fG",k/1048576; else if(k>=1024) printf "%.0fM",k/1024; else printf "%dK",k }'; }

echo "==> Collecting shell history" >&2
H="$T/hist.tsv"
: >"$H"
ATUIN_DB="${ATUIN_DB:-$HOME/.local/share/atuin/history.db}"
if [ -f "$ATUIN_DB" ] && command -v sqlite3 >/dev/null; then
    sqlite3 -readonly -separator "$(printf '\t')" "$ATUIN_DB" \
        "select timestamp/1000000000, replace(replace(command, char(10), ' '), char(9), ' ') from history where deleted_at is null;" \
        >>"$H" 2>/dev/null && echo "    atuin:   $(wc -l <"$H" | tr -d ' ') commands" >&2
fi
ZH="${HISTFILE:-$HOME/.zsh_history}"
[ -f "$ZH" ] || ZH="$HOME/.zsh_history"
if [ -f "$ZH" ]; then
    n0=$(wc -l <"$H")
    awk '{ if (match($0, /^: [0-9]+:[0-9]+;/)) { split(substr($0,3), a, ":"); print a[1] "\t" substr($0, RLENGTH+1) } else print "0\t" $0 }' "$ZH" >>"$H"
    echo "    zsh:     $(($(wc -l <"$H") - n0)) lines" >&2
fi
if [ -f "$HOME/.bash_history" ]; then
    n0=$(wc -l <"$H")
    awk '/^#[0-9]+$/ { t=substr($0,2); next } { print (t?t:0) "\t" $0; t=0 }' "$HOME/.bash_history" >>"$H"
    echo "    bash:    $(($(wc -l <"$H") - n0)) lines" >&2
fi
FH="$HOME/.local/share/fish/fish_history"
if [ -f "$FH" ]; then
    n0=$(wc -l <"$H")
    awk '/^- cmd: / { if (c!="") print w "\t" c; c=substr($0,8); w=0; next }
       /^  when: / { w=substr($0,9); next }
       END { if (c!="") print w "\t" c }' "$FH" >>"$H"
    echo "    fish:    $(($(wc -l <"$H") - n0)) commands" >&2
fi
for NU in "$HOME/Library/Application Support/nushell/history.sqlite3" "$HOME/.config/nushell/history.sqlite3"; do
    if [ -f "$NU" ] && command -v sqlite3 >/dev/null; then
        n0=$(wc -l <"$H")
        sqlite3 -readonly -separator "$(printf '\t')" "$NU" \
            "select coalesce(start_timestamp,0)/1000, replace(replace(command_line, char(10), ' '), char(9), ' ') from history;" >>"$H" 2>/dev/null
        echo "    nushell: $(($(wc -l <"$H") - n0)) commands" >&2
    fi
done
for NU in "$HOME/Library/Application Support/nushell/history.txt" "$HOME/.config/nushell/history.txt"; do
    [ -f "$NU" ] && awk '{ print "0\t" $0 }' "$NU" >>"$H"
done
HIST_FROM=$(awk -F'\t' '$1>0 && (m==0 || $1<m) { m=$1 } END { print m+0 }' "$H")
[ -s "$H" ] || echo "    warning: no shell history found, so usage counts will all be 0" >&2

echo "==> Mapping packages to their binaries" >&2
MAP="$T/map.tsv"
: >"$MAP" # bin \t pkg
APPS="$T/apps.tsv"
: >"$APPS" # pkg \t app path
KIND="$T/kind.tsv"
: >"$KIND" # pkg \t kind (meh|watch|cask)
for f in $MEH_FORMULAE $WATCH_FORMULAE; do
    case " $WATCH_FORMULAE " in *" $f "*) k=watch ;; *) k=meh ;; esac
    printf '%s\t%s\n' "$f" "$k" >>"$KIND"
    for d in "$BREW_PREFIX/opt/$f/bin" "$BREW_PREFIX/opt/$f/sbin"; do
        [ -d "$d" ] || continue
        for b in "$d"/*; do [ -e "$b" ] && printf '%s\t%s\n' "${b##*/}" "$f" >>"$MAP"; done
    done
done
for c in $MEH_CASKS; do
    printf '%s\t%s\n' "$c" cask >>"$KIND"
    brew info --cask --json=v2 "$c" 2>/dev/null | jq -r '
    .casks[0].artifacts[]? | to_entries[]
    | select(.key=="app" or .key=="binary")
    | .key as $k | .value as $v
    | ($v[0] // "") as $p
    | (if ($v[1]|type)=="object" and $v[1].target then $v[1].target else ($p|split("/")|last) end) as $t
    | "\($k)\t\($t)"' 2>/dev/null |
        while IFS="$(printf '\t')" read -r k t; do
            [ -n "$t" ] || continue
            if [ "$k" = app ]; then
                printf '%s\t%s\n' "$c" "/Applications/$t" >>"$APPS"
            else printf '%s\t%s\n' "${t##*/}" "$c" >>"$MAP"; fi
        done
done
# basictex ships as a .pkg with no binary stanza
grep -q "$(printf '\t')basictex$" "$MAP" || for b in tlmgr pdflatex xelatex lualatex latexmk; do printf '%s\tbasictex\n' "$b" >>"$MAP"; done

echo "==> Counting runs in history" >&2
USE="$T/use.tsv" # pkg \t total \t recent \t last_epoch
awk -F'\t' -v cutoff="$CUTOFF" '
  NR==FNR { m[$1] = (m[$1] ? m[$1] " " : "") $2; next }
  {
    t = $1 + 0; cmd = $0; sub(/^[^\t]*\t/, "", cmd)
    gsub(/\$\(|`|\|\||&&|[|;&(){}]/, "\n", cmd)
    ns = split(cmd, seg, "\n")
    for (i = 1; i <= ns; i++) {
      nw = split(seg[i], w, /[ \t]+/)
      for (j = 1; j <= nw; j++) {
        x = w[j]
        if (x == "" || x ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
        if (x ~ /^(sudo|doas|env|command|builtin|exec|nohup|time|noglob|nice|caffeinate|then|do|else|xargs|-[A-Za-z-]+)$/) continue
        gsub(/^["\047\\]+|["\047]+$/, "", x)
        sub(/.*\//, "", x)
        if (x in m) {
          np = split(m[x], p, " ")
          for (k = 1; k <= np; k++) { tot[p[k]]++; if (t >= cutoff) rec[p[k]]++; if (t > last[p[k]]) last[p[k]] = t; seen[p[k]] = 1 }
        }
        break
      }
    }
  }
  END { for (q in seen) printf "%s\t%d\t%d\t%d\n", q, tot[q], rec[q], last[q] }
' "$MAP" "$H" >"$USE"

echo "==> Grepping dotfiles for references" >&2
NAMES="$T/names.txt"
{
    cut -f1 "$MAP"
    cut -f1 "$KIND"
} | sort -u | awk -v skip="$NO_CONFIG_GREP" 'length($0)>=3 && index(skip, " " $0 " ")==0' >"$NAMES"
CFG="$T/cfg.tsv"
: >"$CFG" # pkg \t refcount \t example file
TARGETS=""
for p in "$HOME/.config" "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.zshenv" "$HOME/.bashrc" "$HOME/.bash_profile" \
    "$HOME/.profile" "$HOME/.hammerspoon" "$HOME/.tmux.conf" "$HOME/.gitconfig" "$HOME/.local/bin"; do
    [ -e "$p" ] && TARGETS="$TARGETS
$p"
done
if [ -n "$TARGETS" ] && [ -s "$NAMES" ]; then
    echo "$TARGETS" | sed '/^$/d' | tr '\n' '\0' | xargs -0 grep -rIHowF -f "$NAMES" \
        --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=lazy --exclude-dir=mason \
        --exclude-dir=plugged --exclude-dir=site-packages --exclude-dir=.cache --exclude-dir=Cache \
        --exclude="*.log" --exclude="*history*" --exclude="*.lock" --exclude="lazy-lock.json" 2>/dev/null |
        awk -F: -v home="$HOME" '
    NR==FNR { split($0, a, "\t"); m[a[1]] = (m[a[1]] ? m[a[1]] " " : "") a[2]; next }
    { word = $NF; file = $0; sub(/:[^:]*$/, "", file); sub("^" home, "~", file)
      if (word in m) { np = split(m[word], p, " "); for (k = 1; k <= np; k++) { c[p[k]]++; if (!(p[k] in ex)) ex[p[k]] = file } } }
    END { for (q in c) printf "%s\t%d\t%s\n", q, c[q], ex[q] }
  ' <({
            cat "$MAP"
            awk -F'\t' '{ print $1 "\t" $1 }' "$KIND"
        } | sort -u) - >"$CFG"
fi

echo "==> Reading brew install records" >&2
INFO="$T/info.tsv" # pkg \t on_request \t installed_epoch
brew info --json=v2 --installed 2>/dev/null | jq -r '
  (.formulae[] | "f:\(.name)\t\(.installed[0].installed_on_request // false)\t\(.installed[0].time // 0)"),
  (.casks[]    | "c:\(.token)\ttrue\t\(.installed_time // 0)")' >"$INFO" 2>/dev/null

echo "==> Measuring and stat-ing" >&2
ROWS="$T/rows.tsv"
: >"$ROWS"
lookup() { awk -F'\t' -v k="$2" -v col="$3" '$1==k { print $col; exit }' "$1"; }
while IFS="$(printf '\t')" read -r pkg kind; do
    # size
    if [ "$kind" = cask ]; then
        kb=$(du -sk "$CASKROOM/$pkg" 2>/dev/null | awk '{print $1}')
        app=$(lookup "$APPS" "$pkg" 2)
        if [ -n "$app" ] && [ -d "$app" ]; then kb=$((${kb:-0} + $(du -sk "$app" 2>/dev/null | awk '{print $1}'))); fi
    else
        kb=$(du -sk "$CELLAR/$pkg" 2>/dev/null | awk '{print $1}')
    fi
    kb=${kb:-0}
    ik="f:$pkg"
    [ "$kind" = cask ] && ik="c:$pkg"
    installed=yes
    [ "$kb" = 0 ] && [ -z "$(lookup "$INFO" "$ik" 1)" ] && installed=no
    # history
    tot=$(lookup "$USE" "$pkg" 2)
    rec=$(lookup "$USE" "$pkg" 3)
    last=$(lookup "$USE" "$pkg" 4)
    tot=${tot:-0}
    rec=${rec:-0}
    last=${last:-0}
    # config refs
    refs=$(lookup "$CFG" "$pkg" 2)
    ex=$(lookup "$CFG" "$pkg" 3)
    refs=${refs:-0}
    # binaries + atime
    nbin=$(awk -F'\t' -v k="$pkg" '$2==k' "$MAP" | wc -l | tr -d ' ')
    at=0
    if [ "$kind" != cask ]; then
        for d in "$BREW_PREFIX/opt/$pkg/bin" "$BREW_PREFIX/opt/$pkg/sbin"; do
            [ -d "$d" ] || continue
            for b in "$d"/*; do
                a=$(file_atime "$b")
                [ -n "$a" ] && [ "$a" -gt "$at" ] && at=$a
            done
        done
    fi
    # cask app last used (Spotlight)
    appused=0
    if [ "$kind" = cask ] && [ "$OS" = Darwin ]; then
        app=$(lookup "$APPS" "$pkg" 2)
        if [ -n "$app" ] && [ -d "$app" ]; then
            d=$(mdls -raw -name kMDItemLastUsedDate "$app" 2>/dev/null)
            case "$d" in "" | "(null)") ;; *) appused=$(date -j -f "%Y-%m-%d %H:%M:%S %z" "$d" +%s 2>/dev/null || echo 0) ;; esac
        fi
    fi
    onreq=$(lookup "$INFO" "$ik" 2)
    inst=$(lookup "$INFO" "$ik" 3)
    # verdict
    if [ "$installed" = no ]; then
        st=GONE
    elif [ "$rec" -gt 0 ] || [ "$appused" -ge "$CUTOFF" ]; then
        st=USED
    elif [ "$refs" -gt 0 ]; then
        st=CONFIG
    elif [ "$tot" -gt 0 ] || { [ "$appused" -gt 0 ] && [ "$appused" -lt "$CUTOFF" ]; }; then
        st=STALE
    elif [ "$nbin" = 0 ] && [ "$kind" != cask ]; then
        st=LIBONLY
    else st=NEVER; fi
    lastuse=$last
    [ "$appused" -gt "$lastuse" ] && lastuse=$appused
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$st" "$pkg" "$kind" "$kb" "$rec" "$tot" "$(fmt_date "$lastuse")" "$refs" "$(fmt_date "$at")" \
        "${onreq:--}" "$(fmt_date "${inst:-0}")" "${ex:--}" >>"$ROWS"
done <"$KIND"

# sort: NEVER, LIBONLY, STALE, CONFIG, USED, GONE; then by size desc
{
    printf 'status\tpackage\tkind\tsize_kb\truns_%sd\truns_total\tlast_run\tconfig_refs\tbin_atime\ton_request\tinstalled\tconfig_example\n' "$DAYS"
    awk -F'\t' 'BEGIN{o["NEVER"]=1;o["LIBONLY"]=2;o["STALE"]=3;o["CONFIG"]=4;o["USED"]=5;o["GONE"]=6} {print o[$1] "\t" $0}' "$ROWS" |
        sort -t "$(printf '\t')" -k1,1n -k5,5nr | cut -f2-
} >"$OUT"

echo
echo "History covers: $(fmt_date "$HIST_FROM") to today ($(wc -l <"$H" | tr -d ' ') entries). 'Recent' = last $DAYS days."
echo
awk -F'\t' 'NR==1 { printf "%-8s %-18s %-5s %7s %6s %6s %-10s %5s %-10s %-10s %s\n","STATUS","PACKAGE","KIND","SIZE","RECENT","TOTAL","LAST RUN","REFS","ATIME","INSTALLED","CONFIG EXAMPLE"; next }
  $1=="GONE" { next }
  { k=$4; s=(k>=1048576)?sprintf("%.1fG",k/1048576):(k>=1024)?sprintf("%.0fM",k/1024):sprintf("%dK",k)
    printf "%-8s %-18s %-5s %7s %6s %6s %-10s %5s %-10s %-10s %s\n",$1,$2,substr($3,1,5),s,$5,$6,$7,$8,$9,$11,$12 }' "$OUT"

gone=$(awk -F'\t' 'NR>1 && $1=="GONE" { printf "%s ", $2 }' "$OUT")
[ -n "$gone" ] && echo "Not installed (skipped): $gone"
echo
echo "Totals by status:"
awk -F'\t' 'NR>1 && $3!="watch" { n[$1]++; kb[$1]+=$4 } END { for (s in n) printf "  %-8s %3d packages  %s\n", s, n[s], (kb[s]>=1048576)?sprintf("%.1fG",kb[s]/1048576):sprintf("%.0fM",kb[s]/1024) }' "$OUT"
echo
echo "Legend: NEVER = no runs, no config refs | LIBONLY = library with no binaries, nothing depends on it"
echo "        STALE = ran, but not in the last $DAYS days | CONFIG = no recent runs but your dotfiles mention it"
echo "        USED = ran in the last $DAYS days | GONE = not installed"
echo "        kind 'watch' = a dependency that leaves with the Meh set; USED there means pin it (brew install <it>)"
echo "Caveat: history counts the command word, so an alias (e.g. vim=nvim) counts as the aliased name."
echo
echo "Full report: $OUT  (paste the table above back to Claude)"
