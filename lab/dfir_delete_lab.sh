#!/bin/bash
# =============================================================================
# dfir_delete_lab.sh  -  "File deletion on macOS" lab
#
# Purpose: on a test Mac, produce controlled deletions (one method per canary
# file) and collect the traces each method leaves behind.
#
# Safety:
#   - the script ONLY deletes its own canary files (DFIRLAB_<run>_*)
#   - it NEVER empties the Trash itself
#   - all collection is read-only (copies into the results folder)
#
# Requirements: macOS 13+ (eslogger), an admin account, Terminal with Full
# Disk Access. Preferably run in a fresh user account.
#
# Written for bash 3.2 (the one shipped with macOS). Run on macOS 27.2.1.
# Every command is logged with its return code in _commands.log.
#
# Usage: bash dfir_delete_lab.sh <check|init|watch-start|run|watch-stop|final|capture LABEL|report|pack|status>
# =============================================================================
set -u

VERSION="1.3"
STATE_DIR="$HOME/.dfir_delete_lab"
STATE_FILE="$STATE_DIR/state"
KEYPREFIX="DFIRLAB"

# Scenarios: "number|suffix|type" (type = manual or auto)
SCENARIOS="
01|cmd_delete|manual
02|context_menu|manual
03|menu_bar|manual
04|drag_dock|manual
05|finder_script|auto
06|api_trash|auto
07|rm|auto
08|delete_immediately|manual
09|put_back|manual
10|mv_then_rm|auto
11|trash_delete_one|manual
12|empty_trash|manual
"

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------
say()  { printf '%s\n' "$*"; }
hr()   { printf '%s\n' "----------------------------------------------------------------------"; }
ts_utc()   { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
ts_local() { date '+%Y-%m-%d %H:%M:%S'; }
have() { command -v "$1" >/dev/null 2>&1; }

RUNID=""; LAB=""; OUT=""; SEQ=0; LAST_TS=""; SNAPNAME=""

save_state() {
    mkdir -p "$STATE_DIR"
    {
        printf 'RUNID=%s\n' "$RUNID"
        printf 'LAB=%s\n' "$LAB"
        printf 'OUT=%s\n' "$OUT"
        printf 'SEQ=%s\n' "$SEQ"
        printf 'LAST_TS=%s\n' "$LAST_TS"
        printf 'SNAPNAME=%s\n' "$SNAPNAME"
    } > "$STATE_FILE"
}

load_state() {
    if [ ! -f "$STATE_FILE" ]; then
        say "No lab in progress. Run first: bash $0 init"
        exit 1
    fi
    while IFS='=' read -r k v; do
        case "$k" in
            RUNID) RUNID="$v" ;;
            LAB) LAB="$v" ;;
            OUT) OUT="$v" ;;
            SEQ) SEQ="$v" ;;
            LAST_TS) LAST_TS="$v" ;;
            SNAPNAME) SNAPNAME="$v" ;;
        esac
    done < "$STATE_FILE"
}

# logrun OUTPUT_FILE command...   (never makes the script fail)
logrun() {
    _lr_out="$1"; shift
    "$@" > "$_lr_out" 2>&1
    _lr_rc=$?
    printf '%s\trc=%s\t%s\t-> %s\n' "$(ts_utc)" "$_lr_rc" "$*" "$_lr_out" >> "$OUT/_commands.log"
    return 0
}

canary_path() { printf '%s/%s_%s_%s_%s.txt' "$LAB" "$KEYPREFIX" "$RUNID" "$1" "$2"; }
canary_name() { printf '%s_%s_%s_%s.txt' "$KEYPREFIX" "$RUNID" "$1" "$2"; }

sudo_ready() {
    say "Admin rights required (sudo):"
    sudo -v || { say "sudo refused, stopping."; exit 1; }
}

# ----------------------------------------------------------------------------
# check: state of the machine and of the accesses, without changing anything
# ----------------------------------------------------------------------------
check_line() { printf '  [%s] %s\n' "$1" "$2"; }

cmd_check() {
    hr; say "dfir_delete_lab v$VERSION - checks (nothing is modified)"; hr
    say "System:"
    have sw_vers && sw_vers 2>/dev/null | sed 's/^/  /'
    say "  arch            : $(uname -m)"
    say "  model           : $(sysctl -n hw.model 2>/dev/null)"
    say "  boot session    : $(sysctl -n kern.bootsessionuuid 2>/dev/null)"
    say "  languages       : $(defaults read -g AppleLanguages 2>/dev/null | tr -d '\n ')"
    say "  SIP             : $(csrutil status 2>/dev/null)"
    say "  FileVault       : $(fdesetup status 2>/dev/null | head -1)"
    say "  Spotlight       : $(mdutil -s /System/Volumes/Data 2>/dev/null | tr '\n' ' ')"
    say ""
    say "Access (Terminal needs Full Disk Access):"
    if ls "$HOME/.Trash" >/dev/null 2>&1; then
        n=$(find "$HOME/.Trash" -mindepth 1 -maxdepth 1 ! -name '.DS_Store' 2>/dev/null | wc -l | tr -d ' ')
        check_line "OK" "~/.Trash readable ($n item(s) in it)"
        if [ "$n" != "0" ]; then
            check_line "!!" "The Trash is not empty: use a fresh account, scenario 12 empties it completely"
        fi
    else
        check_line "KO" "~/.Trash unreadable -> give Terminal Full Disk Access, then restart Terminal"
    fi
    if ls "$HOME/Library/Biome/streams/restricted" >/dev/null 2>&1; then
        check_line "OK" "~/Library/Biome readable"
        if [ -d "$HOME/Library/Biome/streams/restricted/App.MenuItem" ]; then
            check_line "OK" "Biome App.MenuItem stream present"
        else
            check_line "--" "App.MenuItem stream absent (expected before macOS 26)"
        fi
    else
        check_line "KO" "~/Library/Biome unreadable (Full Disk Access missing?)"
    fi
    say ""
    say "Tools:"
    for t in eslogger log mdfind mdls tmutil diskutil sqlite3 perl osascript xattr shasum uuidgen ditto strings; do
        if have "$t"; then check_line "OK" "$t"; else check_line "KO" "$t not found"; fi
    done
    say ""
    say "Tests with sudo (password requested):"
    sudo -v || { say "  sudo refused: root tests skipped."; return 0; }
    if sudo ls /System/Volumes/Data/.fseventsd >/dev/null 2>&1; then
        check_line "OK" "FSEvents readable ($(sudo ls /System/Volumes/Data/.fseventsd 2>/dev/null | wc -l | tr -d ' ') files)"
    else
        check_line "KO" "/System/Volumes/Data/.fseventsd unreadable"
    fi
    if sudo ls /System/Volumes/Data/.DocumentRevisions-V100 >/dev/null 2>&1; then
        check_line "OK" "DocumentRevisions readable"
    else
        check_line "--" ".DocumentRevisions-V100 unreadable or absent"
    fi
    if have eslogger; then
        tmp_e="/tmp/dfirlab_eslogger_test.$$"
        sudo sh -c "nohup eslogger unlink > '$tmp_e.out' 2> '$tmp_e.err' < /dev/null &"
        sleep 2
        probe_burst "check_$$"
        sleep 3
        sudo pkill -x eslogger >/dev/null 2>&1
        sleep 1
        if sudo grep -q "esprobe_check_$$" "$tmp_e.out" 2>/dev/null; then
            check_line "OK" "eslogger records deletions"
        elif sudo grep -qi "NOT_PERMITTED\|not permitted\|Full Disk Access" "$tmp_e.err" 2>/dev/null; then
            check_line "KO" "eslogger refused: Full Disk Access missing for Terminal"
        else
            check_line "KO" "eslogger recorded nothing ($(sudo wc -c < "$tmp_e.out" 2>/dev/null | tr -d ' ') bytes). Error: $(sudo head -c 300 "$tmp_e.err" 2>/dev/null | tr '\n' ' ')"
        fi
        sudo rm -f "$tmp_e.out" "$tmp_e.err"
    fi
    say "  Local snapshots: $(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple')"
    say "  30-day Trash removal (FXRemoveOldTrashItems): $(defaults read com.apple.finder FXRemoveOldTrashItems 2>/dev/null || echo 'not set')"
    hr
    say "If everything is OK: bash $0 init"
}

# ----------------------------------------------------------------------------
# capture: light collection after each scenario
# ----------------------------------------------------------------------------
copy_if() {  # copy_if SOURCE DEST  (plain copy, no error if absent)
    if [ -e "$1" ]; then
        cp -Rp "$1" "$2" 2>> "$OUT/_commands.log" || true
    fi
}

capture() {
    local label D now_local f s
    label="$1"
    SEQ=$((SEQ + 1))
    D="$OUT/captures/$(printf '%02d' "$SEQ")_$label"
    mkdir -p "$D"
    now_local="$(ts_local)"
    {
        printf 'label=%s\nutc=%s\nlocal=%s\nprevious_capture_local=%s\n' "$label" "$(ts_utc)" "$now_local" "$LAST_TS"
    } > "$D/meta.txt"

    # 1. Lab folder
    logrun "$D/lab_ls.txt" ls -la@eOiT "$LAB"
    : > "$D/lab_stat.tsv"
    for f in "$LAB"/"${KEYPREFIX}_${RUNID}"_*; do
        [ -e "$f" ] || continue
        stat -f '%i|%SB|%Sm|%Sc|%Sa|%z|%N' -t '%Y-%m-%dT%H:%M:%S%z' "$f" >> "$D/lab_stat.tsv" 2>&1
    done
    copy_if "$LAB/.DS_Store" "$D/lab_DS_Store.bin"
    copy_if "$HOME/.DS_Store" "$D/home_DS_Store.bin"

    # 2. Trash
    logrun "$D/trash_ls.txt" ls -la@eOiT "$HOME/.Trash"
    : > "$D/trash_items.txt"
    for f in "$HOME/.Trash"/"${KEYPREFIX}_${RUNID}"_*; do
        [ -e "$f" ] || continue
        {
            printf '=== %s\n' "$f"
            stat -f 'inode=%i birth=%SB mtime=%Sm ctime=%Sc atime=%Sa size=%z' -t '%Y-%m-%dT%H:%M:%S%z' "$f"
            printf -- '--- xattr\n'; xattr -l "$f"
            printf -- '--- mdls\n'; mdls "$f"
        } >> "$D/trash_items.txt" 2>&1
    done
    copy_if "$HOME/.Trash/.DS_Store" "$D/trash_DS_Store.bin"

    # 3. Spotlight (live index)
    logrun "$D/mdfind_name.txt" mdfind -name "${KEYPREFIX}_${RUNID}"
    logrun "$D/mdfind_content.txt" mdfind "${KEYPREFIX}_${RUNID}"

    # 4. Biome (user intent). The keyword filter below covers English and French
    #    menu titles: add the titles used by your own system language.
    for s in App.MenuItem App.InFocus; do
        if [ -d "$HOME/Library/Biome/streams/restricted/$s" ]; then
            mkdir -p "$D/biome"
            cp -Rp "$HOME/Library/Biome/streams/restricted/$s" "$D/biome/" 2>> "$OUT/_commands.log" || true
        fi
    done
    if [ -d "$D/biome/App.MenuItem" ]; then
        find "$D/biome/App.MenuItem" -type f -exec strings -a {} \; 2>/dev/null \
            | grep -i -E 'trash|move to bin|empty bin|delete|put back|corbeille|supprim|remettre|vider' > "$D/biome_menuitem_strings.txt" 2>/dev/null
    fi

    # 5. Recent files, Finder preferences, snapshots
    copy_if "$HOME/Library/Application Support/com.apple.sharedfilelist" "$D/sharedfilelist"
    logrun "$D/finder_prefs.txt" defaults read com.apple.finder
    logrun "$D/snapshots.txt" tmutil listlocalsnapshots /

    # 6. Unified logs since the previous capture
    if [ -n "$LAST_TS" ]; then
        logrun "$D/unifiedlog.ndjson" log show --start "$LAST_TS" --info --debug --style ndjson \
            --predicate "eventMessage CONTAINS \"${KEYPREFIX}_\" OR (process == \"Finder\" AND eventMessage CONTAINS[c] \"trash\") OR (process == \"Finder\" AND subsystem == \"com.apple.AppKit\" AND category == \"Menu\") OR (process == \"Dock\" AND eventMessage CONTAINS[c] \"trash\") OR eventMessage CONTAINS[c] \"empty trash\""
    fi

    LAST_TS="$now_local"
    save_state
    say "  capture -> $D"
}

# ----------------------------------------------------------------------------
# init: canary files + baseline
# ----------------------------------------------------------------------------
cmd_init() {
    if [ -f "$STATE_FILE" ]; then
        say "A lab already exists ($STATE_FILE). To start over: rm -rf \"$STATE_DIR\""
        exit 1
    fi
    sudo_ready
    RUNID="R$(date '+%y%m%d%H%M%S')"
    LAB="$HOME/${KEYPREFIX}_${RUNID}"
    # .noindex: Spotlight does not index the results (otherwise they pollute the sweep)
    OUT="$HOME/dfir_lab_results_${RUNID}.noindex"
    mkdir -p "$LAB" "$OUT/captures" "$OUT/live"
    : > "$OUT/_commands.log"
    printf 'scenario\tfile\tsha256\tinode\tcontent_uuid\n' > "$OUT/canaries.tsv"

    echo "$SCENARIOS" | while IFS='|' read -r num name kind; do
        [ -n "$num" ] || continue
        f="$(canary_path "$num" "$name")"
        u="$(uuidgen 2>/dev/null || echo no-uuid)"
        {
            printf 'CONTENT-MARKER %s_%s_%s %s\n' "$KEYPREFIX" "$RUNID" "$num" "$u"
            printf 'Canary file of the deletion lab. Scenario %s (%s, %s).\n' "$num" "$name" "$kind"
            i=0
            while [ "$i" -lt 60 ]; do
                printf 'filler line %02d to reach a few kilobytes ................\n' "$i"
                i=$((i + 1))
            done
        } > "$f"
        h="$(shasum -a 256 "$f" 2>/dev/null | awk '{print $1}')"
        ino="$(stat -f '%i' "$f" 2>/dev/null)"
        printf '%s\t%s\t%s\t%s\t%s\n' "$num" "$(basename "$f")" "$h" "$ino" "$u" >> "$OUT/canaries.tsv"
    done

    {
        printf 'run=%s\nutc=%s\n' "$RUNID" "$(ts_utc)"
        sw_vers 2>&1
        printf 'arch=%s\nmodel=%s\nbootsession=%s\n' "$(uname -m)" "$(sysctl -n hw.model 2>/dev/null)" "$(sysctl -n kern.bootsessionuuid 2>/dev/null)"
        printf 'languages=%s\n' "$(defaults read -g AppleLanguages 2>/dev/null | tr -d '\n ')"
        printf 'uid=%s user=%s\n' "$(id -u)" "$(id -un)"
    } > "$OUT/environment.txt"
    printf 'scenario\tfile\tstart_local\tend_local\tnote\n' > "$OUT/timeline.tsv"

    say "Canary files created in $LAB"
    have open && open "$LAB" 2>/dev/null

    say "Waiting for Spotlight indexing (60 s max)..."
    i=0
    while [ "$i" -lt 12 ]; do
        c=$(mdfind -name "${KEYPREFIX}_${RUNID}" 2>/dev/null | wc -l | tr -d ' ')
        [ "$c" -ge 12 ] && break
        sleep 5
        i=$((i + 1))
    done
    say "  Spotlight sees $c canary file(s)."

    say "Creating a reference APFS snapshot..."
    sudo tmutil localsnapshot > "$OUT/snapshot_create.txt" 2>&1
    SNAPNAME="$(tmutil listlocalsnapshots / 2>/dev/null | grep 'com.apple' | tail -1 | sed 's/^.*com\.apple/com.apple/')"
    say "  snapshot: ${SNAPNAME:-none (see snapshot_create.txt)}"

    LAST_TS="$(ts_local)"
    save_state
    capture "baseline"
    hr
    say "Ready. Next steps:"
    say "  1) bash $0 watch-start"
    say "  2) bash $0 run"
}

# ----------------------------------------------------------------------------
# watch: live monitoring (who does what, at which second)
# ----------------------------------------------------------------------------
# Creates then deletes 300 probe files: enough events to flush
# any output buffer of eslogger.
probe_burst() {  # probe_burst LABEL
    _i=0
    while [ "$_i" -lt 300 ]; do
        : > "/tmp/esprobe_$1_$_i" && rm -f "/tmp/esprobe_$1_$_i"
        _i=$((_i + 1))
    done
}

monitors_check() {  # returns 0 if the monitors are running and recording
    _mok=0
    if have eslogger; then
        if pgrep -x eslogger >/dev/null 2>&1; then
            probe_burst "mon_$$"
            sleep 3
            if sudo grep -q "esprobe_mon_$$" "$OUT/live/eslogger_raw.jsonl" 2>/dev/null; then
                say "  [OK] eslogger is recording (probe events seen)"
            else
                say "  [KO] eslogger is running but writes nothing. See $OUT/live/eslogger.err"
                _mok=1
            fi
        else
            say "  [KO] eslogger is not running. See $OUT/live/eslogger.err"
            _mok=1
        fi
    fi
    if pgrep -f "log stream --info --debug --style ndjson" >/dev/null 2>&1; then
        say "  [OK] log stream is running"
    else
        say "  [KO] log stream is not running. See $OUT/live/logstream.err"
        _mok=1
    fi
    return "$_mok"
}

cmd_watch_start() {
    load_state
    sudo_ready
    # nohup + stdin from /dev/null: the monitors survive the closing of the
    # Terminal window and leave the terminal settings alone.
    if have eslogger; then
        sudo sh -c "nohup eslogger rename unlink setextattr deleteextattr > '$OUT/live/eslogger_raw.jsonl' 2>> '$OUT/live/eslogger.err' < /dev/null &"
        say "eslogger started -> $OUT/live/eslogger_raw.jsonl"
    else
        sudo sh -c "nohup fs_usage -w -f filesys > '$OUT/live/fs_usage_raw.txt' 2>> '$OUT/live/fs_usage.err' < /dev/null &"
        say "eslogger absent: fs_usage started -> $OUT/live/fs_usage_raw.txt"
    fi
    sudo sh -c "nohup log stream --info --debug --style ndjson --predicate 'eventMessage CONTAINS \"${KEYPREFIX}_\" OR process == \"Finder\" OR eventMessage CONTAINS[c] \"trash\"' >> '$OUT/live/logstream.ndjson' 2>> '$OUT/live/logstream.err' < /dev/null &"
    say "log stream started -> $OUT/live/logstream.ndjson"
    sleep 3
    stty sane 2>/dev/null
    if monitors_check; then
        say "Monitoring is on. Now run: bash $0 run"
    else
        say "Monitoring is incomplete: check the .err files listed above before starting run."
    fi
}

cmd_watch_stop() {
    load_state
    sudo_ready
    sudo pkill -x eslogger >/dev/null 2>&1
    sudo pkill -x fs_usage >/dev/null 2>&1
    sudo pkill -f "log stream --info --debug --style ndjson" >/dev/null 2>&1
    sleep 1
    sudo chown -R "$(id -un)" "$OUT" 2>/dev/null
    # Useful extract (canaries, Trash, .DS_Store), then compression of the raw file.
    if [ -f "$OUT/live/eslogger_raw.jsonl" ]; then
        grep -E "${KEYPREFIX}_|\.Trash|\.DS_Store" "$OUT/live/eslogger_raw.jsonl" | grep -v "esprobe_" > "$OUT/live/eslogger.jsonl"
        gzip -f "$OUT/live/eslogger_raw.jsonl"
    fi
    if [ -f "$OUT/live/fs_usage_raw.txt" ]; then
        grep -E "${KEYPREFIX}_|\.Trash|\.DS_Store" "$OUT/live/fs_usage_raw.txt" > "$OUT/live/fs_usage.txt"
        gzip -f "$OUT/live/fs_usage_raw.txt"
    fi
    say "Monitoring stopped."
    for f in eslogger.jsonl fs_usage.txt logstream.ndjson; do
        [ -f "$OUT/live/$f" ] && say "  $f : $(wc -l < "$OUT/live/$f" | tr -d ' ') line(s)"
    done
}

pause_done() {
    printf '\n>>> %s\n' "$1"
    printf '    Press Enter when done (or type s then Enter to skip): '
    stty sane 2>/dev/null
    read -r _ans
    [ "$_ans" = "s" ] && return 1
    return 0
}

timeline_add() {  # scenario file start end note
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >> "$OUT/timeline.tsv"
}

cmd_run() {
    load_state
    hr
    say "Deletion scenarios - run $RUNID"
    stty sane 2>/dev/null
    if ! monitors_check; then
        say "The monitors are not running: the ground truth will be missing."
        printf '    Continue anyway? (y/n): '
        read -r _go
        [ "$_go" = "y" ] || { say "Stopping. Run again: bash $0 watch-start"; exit 1; }
    fi
    say "Each canary file matches ONE method. Make exactly the gesture asked,"
    say "on the right file, in the Finder window of this folder:"
    say "  $LAB"
    hr

    echo "$SCENARIOS" > "$STATE_DIR/scenarios.tmp"
    exec 3< "$STATE_DIR/scenarios.tmp"
    while IFS='|' read -r num name kind <&3; do
        [ -n "$num" ] || continue
        f="$(canary_path "$num" "$name")"
        b="$(canary_name "$num" "$name")"
        t0="$(ts_local)"
        note=""
        pre=""
        [ -e "$f" ] || pre="canary_missing_at_start "
        case "$name" in
            cmd_delete)
                pause_done "[$num] Finder: select $b then press Command-Delete (keyboard shortcut)." || note="skipped" ;;
            context_menu)
                pause_done "[$num] Finder: right-click $b > Move to Trash." || note="skipped" ;;
            menu_bar)
                pause_done "[$num] Finder: select $b then File menu > Move to Trash." || note="skipped" ;;
            drag_dock)
                pause_done "[$num] Finder: drag $b onto the Trash icon in the Dock." || note="skipped" ;;
            finder_script)
                say ""; say ">>> [$num] Automatic: deletion by script (AppleScript -> Finder)."
                say "    macOS may ask to allow Terminal to control the Finder: accept."
                osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' -e 'end run' "$f" > "$OUT/live/s05_osascript.txt" 2>&1
                note="rc=$?" ;;
            api_trash)
                say ""; say ">>> [$num] Automatic: trashing through the API (NSFileManager), without the Finder."
                osascript -l JavaScript -e 'function run(argv){ObjC.import("Foundation");var u=$.NSURL.fileURLWithPath(argv[0]);return $.NSFileManager.defaultManager.trashItemAtURLResultingItemURLError(u,null,null);}' "$f" > "$OUT/live/s06_api.txt" 2>&1
                note="rc=$? $(tr '\n' ' ' < "$OUT/live/s06_api.txt")" ;;
            rm)
                say ""; say ">>> [$num] Automatic: rm in Terminal."
                rm -f "$f"; note="rc=$?" ;;
            delete_immediately)
                pause_done "[$num] Finder: select $b then press Option-Command-Delete (Delete Immediately) and confirm." || note="skipped" ;;
            put_back)
                pause_done "[$num] Finder: Command-Delete on $b, open the Trash, right-click this file > Put Back." || note="skipped" ;;
            mv_then_rm)
                say ""; say ">>> [$num] Automatic: rename then rm (the name changes before the deletion)."
                mv "$f" "$LAB/renamed_${RUNID}_before_rm.dat" && rm -f "$LAB/renamed_${RUNID}_before_rm.dat"
                note="rc=$?" ;;
            trash_delete_one)
                pause_done "[$num] Finder: Command-Delete on $b, open the Trash, right-click THIS file only > Delete Immediately." || note="skipped" ;;
            empty_trash)
                capture "before_empty_trash"
                say ""
                say ">>> [$num] EMPTY THE TRASH. Warning: this destroys ALL its content."
                say "    Current content other than the lab files:"
                find "$HOME/.Trash" -mindepth 1 -maxdepth 1 ! -name '.DS_Store' ! -name "${KEYPREFIX}_*" 2>/dev/null | sed 's/^/      /'
                say "    Pick ONE method and note it:"
                say "      a) Finder menu > Empty Trash"
                say "      b) right-click the Trash in the Dock > Empty Trash"
                say "      c) shortcut Shift-Command-Delete"
                say "      d) Empty button at the top of the Trash window"
                _m=""
                while [ "$_m" != "a" ] && [ "$_m" != "b" ] && [ "$_m" != "c" ] && [ "$_m" != "d" ] && [ "$_m" != "s" ]; do
                    printf '    Method used (a/b/c/d, or s to skip): '
                    stty sane 2>/dev/null
                    read -r _m || { _m="s"; break; }
                done
                if [ "$_m" = "s" ]; then
                    note="skipped"
                else
                    pause_done "Empty the Trash now with method $_m." || true
                    note="method=$_m"
                fi ;;
        esac
        t1="$(ts_local)"
        timeline_add "$num" "$b" "$t0" "$t1" "$pre$note"
        sleep 4
        capture "s${num}_${name}"
    done
    exec 3<&-
    rm -f "$STATE_DIR/scenarios.tmp"
    hr
    say "Scenarios done. Next:"
    say "  bash $0 watch-stop"
    say "  bash $0 final"
}

# ----------------------------------------------------------------------------
# final: heavy collection (FSEvents, revisions, QuickLook, sweep, snapshot)
# ----------------------------------------------------------------------------
# Shared scanner: looks for a key in UTF-8 and in UTF-16 (null byte between characters)
PERL_SCAN='my ($mode,$k)=(shift,shift); my $u=join("\x00",split(//,$k)); my $n=0;
for my $f (@ARGV){ open(my $h,"<",$f) or next; binmode($h); local $/; my $c=<$h>; close($h);
  next unless defined $c; my $a=(index($c,$k)>=0)?1:0; my $b=(index($c,$u)>=0)?1:0;
  next unless $a||$b; $n++;
  print(($a?"utf8":"").($a&&$b?"+":"").($b?"utf16":"")."\t$f\n") if $mode eq "list"; }
print "$n\n" if $mode eq "count";'

sweep() {  # sweep OUTPUT_FILE folders...
    local _sw_out key d
    _sw_out="$1"; shift
    key="${KEYPREFIX}_${RUNID}"
    for d in "$@"; do
        [ -n "$d" ] && [ -e "$d" ] || continue
        if have perl; then
            sudo find "$d" -type f -size -300M ! -path "$OUT/*" -print0 2>/dev/null \
                | sudo xargs -0 perl -e "$PERL_SCAN" list "$key" 2>/dev/null
        else
            sudo grep -rl -a "$key" "$d" 2>/dev/null | grep -v "^$OUT/" | sed 's/^/utf8	/'
        fi
    done > "$_sw_out"
}

PERL_NAMES='my $f=shift; open(my $h,"<",$f) or exit; binmode($h); local $/; my $d=<$h>; close($h); exit unless defined $d;
for my $n (@ARGV){ my $c8=()=$d=~/\Q$n\E/g; my $u=join("\x00",split(//,$n)); my $c16=()=$d=~/\Q$u\E/g;
  print "$f\t$n\t$c8\t$c16\n" if $c8+$c16; }'

# For each file found by the sweep: how many times each canary is named in it.
sweep_names() {  # sweep_names SWEEP_HITS OUTPUT
    local _sn_in _sn_out f names
    _sn_in="$1"; _sn_out="$2"
    have perl || return 0
    # The run key is counted too: every file found must give at least one line.
    names="${KEYPREFIX}_${RUNID} $(awk -F'\t' 'NR>1{print $2}' "$OUT/canaries.tsv" 2>/dev/null) renamed_${RUNID}_before_rm.dat"
    printf 'file\tcanary\tutf8\tutf16\n' > "$_sn_out"
    cut -f2 "$_sn_in" | sort -u | while IFS= read -r f; do
        [ -n "$f" ] || continue
        sudo perl -e "$PERL_NAMES" "$f" $names 2>> "$_sn_out.err" < /dev/null
    done >> "$_sn_out"
}

count_hits() {  # count_hits FOLDER KEY  -> number of files naming the key (UTF-8 or UTF-16)
    if have perl; then
        find "$1" -type f -size -100M -print0 2>/dev/null \
            | xargs -0 perl -e "$PERL_SCAN" count "$2" 2>/dev/null | awk '{s+=$1} END{print s+0}'
    else
        grep -rl -a "$2" "$1" 2>/dev/null | wc -l | tr -d ' '
    fi
}

cmd_final() {
    local label D ql mnt rel
    load_state
    sudo_ready
    label="${1:-final}"
    capture "$label"
    D="$OUT/captures/$(printf '%02d' "$SEQ")_$label"

    say "FSEvents (raw copy)..."
    sudo cp -Rp /System/Volumes/Data/.fseventsd "$D/fseventsd" 2>> "$OUT/_commands.log"
    sudo ls -laT /System/Volumes/Data/.fseventsd > "$D/fseventsd_ls.txt" 2>&1

    say "DocumentRevisions..."
    mkdir -p "$D/docrev"
    sudo sh -c "cp -p /System/Volumes/Data/.DocumentRevisions-V100/db-V1/db.sqlite* '$D/docrev/'" 2>> "$OUT/_commands.log"
    if [ -f "$D/docrev/db.sqlite" ]; then
        sudo sqlite3 "$D/docrev/db.sqlite" .dump 2>/dev/null | grep "${KEYPREFIX}_${RUNID}" > "$D/docrev_hits.txt"
    fi

    say "QuickLook cache..."
    ql="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)com.apple.quicklook.ThumbnailsAgent/com.apple.QuickLook.thumbnailcache"
    mkdir -p "$D/quicklook"
    sudo sh -c "cp -p '$ql'/index.sqlite* '$D/quicklook/'" 2>> "$OUT/_commands.log"
    if [ -f "$D/quicklook/index.sqlite" ]; then
        sudo sqlite3 "$D/quicklook/index.sqlite" .dump 2>/dev/null | grep "${KEYPREFIX}_${RUNID}" > "$D/quicklook_hits.txt"
    fi

    say "Spotlight (listing of the stores, no copy)..."
    sudo sh -c "ls -laT /System/Volumes/Data/.Spotlight-V100/Store-V2/*/ 2>&1" > "$D/spotlight_store_ls.txt"
    ls -laT "$HOME/Library/Metadata/CoreSpotlight" > "$D/corespotlight_ls.txt" 2>&1

    say "Reference snapshot: are the files still in it?"
    if [ -n "$SNAPNAME" ]; then
        mnt="/tmp/dfirlab_snap_$RUNID"
        mkdir -p "$mnt"
        if sudo mount_apfs -o ro,nobrowse -s "$SNAPNAME" /System/Volumes/Data "$mnt" > "$D/snapshot_mount.txt" 2>&1; then
            rel="${LAB#/}"
            sudo ls -la@eOiT "$mnt/$rel" > "$D/snapshot_lab_ls.txt" 2>&1
            sudo umount "$mnt" >> "$D/snapshot_mount.txt" 2>&1
        else
            say "  could not mount the snapshot (see snapshot_mount.txt)"
        fi
        rmdir "$mnt" 2>/dev/null
    fi

    say "Keyword sweep (can take several minutes)..."
    sweep "$D/sweep_hits.tsv" \
        "$HOME/Library" "$HOME/.Trash" \
        "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" \
        "/System/Volumes/Data/.DocumentRevisions-V100" "/System/Volumes/Data/.Spotlight-V100" \
        "/private/var/db/diagnostics" "/private/var/db/uuidtext"
    say "  $(wc -l < "$D/sweep_hits.tsv" | tr -d ' ') file(s) still contain the name of the canaries."
    sweep_names "$D/sweep_hits.tsv" "$D/sweep_names.tsv"
    say "  detail per canary -> sweep_names.tsv"

    # Unified logs over the whole lab: measures what is left of the Info-level lines.
    _start="20$(echo "$RUNID" | cut -c2-3)-$(echo "$RUNID" | cut -c4-5)-$(echo "$RUNID" | cut -c6-7) $(echo "$RUNID" | cut -c8-9):$(echo "$RUNID" | cut -c10-11):$(echo "$RUNID" | cut -c12-13)"
    logrun "$D/unifiedlog_menu_full.ndjson" log show --start "$_start" --info --debug --style ndjson \
        --predicate 'process == "Finder" AND ((subsystem == "com.apple.AppKit" AND category == "Menu") OR (subsystem == "com.apple.Finder" AND category == "Trash"))'

    sudo chown -R "$(id -un)" "$OUT" 2>/dev/null
    hr
    say "Final collection done. For the FSEvents not yet written to disk:"
    say "  restart the Mac, then run: bash $0 final after_reboot"
    say "Finally: bash $0 report   then   bash $0 pack"
}

# ----------------------------------------------------------------------------
# report: where is each canary still found in what was collected?
# ----------------------------------------------------------------------------
cmd_report() {
    load_state
    R="$OUT/REPORT.txt"
    {
        say "Deletion lab report - run $RUNID - $(ts_utc)"
        say ""
        say "== Environment"; cat "$OUT/environment.txt" 2>/dev/null
        say ""
        say "== Timeline of the gestures"; cat "$OUT/timeline.tsv" 2>/dev/null
        say ""
        say "== eslogger events per canary file (event type, process)"
        if [ -f "$OUT/live/eslogger.jsonl" ]; then
            echo "$SCENARIOS" | while IFS='|' read -r num name kind; do
                [ -n "$num" ] || continue
                b="$(canary_name "$num" "$name")"
                c=$(grep -c "$b" "$OUT/live/eslogger.jsonl" 2>/dev/null)
                say "  $b : $c line(s)"
                grep "$b" "$OUT/live/eslogger.jsonl" 2>/dev/null \
                    | sed -n 's/.*"executable":{[^}]*"path":"\([^"]*\)".*/      process: \1/p' | sort | uniq -c | head -5
            done
        else
            say "  (no eslogger capture)"
        fi
        say ""
        say "== Biome App.MenuItem: strings related to the Trash (last capture)"
        last_b="$(find "$OUT/captures" -name biome_menuitem_strings.txt 2>/dev/null | sort | tail -1)"
        if [ -n "$last_b" ]; then sort "$last_b" | uniq -c | sed 's/^/  /'; else say "  (stream absent)"; fi
        say ""
        say "== Presence of each canary name in the captures (number of collected files naming it)"
        echo "$SCENARIOS" | while IFS='|' read -r num name kind; do
            [ -n "$num" ] || continue
            b="$(canary_name "$num" "$name")"
            say "  --- $b"
            for cdir in "$OUT"/captures/*; do
                [ -d "$cdir" ] || continue
                n=$(count_hits "$cdir" "${b%.txt}")
                say "      $(basename "$cdir") : $n"
            done
        done
        say ""
        say "== Final sweep (system files still naming the canaries)"
        for s in "$OUT"/captures/*/sweep_hits.tsv; do
            [ -f "$s" ] || continue
            say "  -- $s"; sed 's/^/    /' "$s"
        done
    } > "$R" 2>&1
    say "Report: $R"
}

cmd_pack() {
    load_state
    sudo chown -R "$(id -un)" "$OUT" 2>/dev/null
    z="$OUT.zip"
    if have ditto; then
        ditto -c -k --keepParent "$OUT" "$z"
    else
        (cd "$(dirname "$OUT")" && zip -qr "$z" "$(basename "$OUT")")
    fi
    say "Archive: $z ($(du -h "$z" 2>/dev/null | awk '{print $1}'))"
    say "Check its content before sharing it: it holds Finder preferences and logs of this session."
}

cmd_status() {
    load_state
    say "run=$RUNID"; say "lab=$LAB"; say "results=$OUT"; say "captures=$SEQ"; say "snapshot=$SNAPNAME"
}

# ----------------------------------------------------------------------------
case "${1:-}" in
    check)        cmd_check ;;
    init)         cmd_init ;;
    watch-start)  cmd_watch_start ;;
    watch-stop)   cmd_watch_stop ;;
    run)          cmd_run ;;
    capture)      load_state; capture "${2:-manual}" ;;
    final)        cmd_final "${2:-final}" ;;
    report)       cmd_report ;;
    pack)         cmd_pack ;;
    status)       cmd_status ;;
    *)
        say "dfir_delete_lab v$VERSION"
        say "Usage: bash $0 <check|init|watch-start|run|watch-stop|final [label]|capture LABEL|report|pack|status>"
        say "Order: check -> init -> watch-start -> run -> watch-stop -> final -> (reboot) final after_reboot -> report -> pack"
        ;;
esac
