#!/bin/bash
# velo_collect.sh - Velociraptor collection for the "file deletion on macOS" lab.
#
# Usage: sudo bash velo_collect.sh LABEL
#   e.g. sudo bash velo_collect.sh 1_trash_full
#
# It needs:
#   velociraptor                        (macOS binary, downloaded by you, next to
#                                        this script or given with VELO=/path)
#   MacOS.Forensics.Trash.yaml          (next to this script, in ../artifacts,
#   MacOS.Forensics.Biome.yaml           or in the folder given with ARTDIR=/path)
#   MacOS.System.LocalSnapshots.yaml
#
# The script deletes nothing and changes nothing outside its output folder.
# Status: run with Velociraptor 0.77.4 on macOS 27.2.1. The *.log files hold
# any VQL error.

LABEL="${1:-collection}"
DIR="$(cd "$(dirname "$0")" && pwd)"
VELO="${VELO:-$DIR/velociraptor}"
FILTER="${FILTER:-DFIRLAB}"
OUT="$DIR/velo_results.noindex"   # .noindex: Spotlight does not index this folder
ARTDIR="${ARTDIR:-}"
if [ -z "$ARTDIR" ]; then
    if [ -f "$DIR/MacOS.Forensics.Trash.yaml" ]; then ARTDIR="$DIR"; else ARTDIR="$DIR/../artifacts"; fi
fi

if [ ! -x "$VELO" ]; then
    echo "Velociraptor binary not found or not executable: $VELO"
    echo "Run: chmod +x \"$VELO\"   (or start with VELO=/path/to/velociraptor)"
    exit 1
fi
if [ "$(id -u)" != "0" ]; then
    echo "Run this script with sudo: the Trash, Biome and .fseventsd need root + Full Disk Access."
    exit 1
fi

mkdir -p "$OUT" || exit 1
# Dedicated definitions folder: Velociraptor finds only the three artifacts in it.
DEFS="$OUT/_definitions"
rm -rf "$DEFS"; mkdir -p "$DEFS" || exit 1
for y in MacOS.Forensics.Trash.yaml MacOS.Forensics.Biome.yaml MacOS.System.LocalSnapshots.yaml; do
    if [ ! -f "$ARTDIR/$y" ]; then
        echo "Missing artifact file: $ARTDIR/$y"
        exit 1
    fi
    cp "$ARTDIR/$y" "$DEFS/" || exit 1
done
STAMP="$(date '+%Y-%m-%dT%H:%M:%S%z')"
echo "$STAMP  $LABEL" >> "$OUT/collections.txt"
"$VELO" version > "$OUT/${LABEL}_version.txt" 2>&1

run_one() {
    # $1 = short name, the rest = arguments of "artifacts collect"
    short="$1"; shift
    zip="$OUT/${LABEL}_${short}.zip"
    log="$OUT/${LABEL}_${short}.log"
    rm -f "$zip"
    echo ">>> $short"
    "$VELO" --definitions "$DEFS" artifacts collect "$@" --output "$zip" -v > "$log" 2>&1
    rc=$?
    echo "    return code $rc  ->  $zip"
    # Number of rows per source (0 if the source returned nothing).
    awk '/Starting collection of /{n=$NF; if(!(n in rows)){order[++k]=n; rows[n]=0}}
         /Collected [0-9]+ rows for /{rows[$NF]=$(NF-3)}
         END{for(i=1;i<=k;i++) printf "    %6d row(s)  %s\n", rows[order[i]], order[i]}' "$log" 2>/dev/null \
        | tee "$log.rows"
    if [ "$short" = "trash" ]; then
        items="$(awk '/TrashItems$/{print $1}' "$log.rows" 2>/dev/null)"
        putback="$(awk '/PutBack$/{print $1}' "$log.rows" 2>/dev/null)"
        if [ "${items:-0}" -ge 2 ] && [ "${putback:-0}" -eq 0 ]; then
            echo "    !!! PutBack = 0 although the Trash holds items."
            echo "    !!! DO NOT EMPTY the Trash: read $log first"
        fi
    fi
    # The '"Error": null' line of Velociraptor's final summary means there was no error.
    grep -i -E 'error|unknown|not found|symbol|unrecognized|expecting' "$log" 2>/dev/null \
        | grep -v '"Error": null' > "$log.errors"
    if [ -s "$log.errors" ]; then
        echo "    WARNING: $(wc -l < "$log.errors" | tr -d ' ') suspicious line(s), see $log.errors"
    else
        rm -f "$log.errors"
        echo "    no suspicious line in the log"
    fi
}

# One artifact per collection: an error in one does not hide the others.
run_one trash     MacOS.Forensics.Trash
run_one biome     MacOS.Forensics.Biome
run_one snapshots MacOS.System.LocalSnapshots
run_one fsevents  MacOS.Forensics.FSEvents --args "PathRegex=$FILTER"

# Make the results readable by your account (the script runs as root).
if [ -n "$SUDO_USER" ]; then
    chown -R "$SUDO_USER" "$OUT" 2>/dev/null
fi

echo
echo "Done. Results in: $OUT"
ls -l "$OUT" | grep "${LABEL}_"
