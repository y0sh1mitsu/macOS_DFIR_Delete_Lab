#!/usr/bin/env python3
"""Merge Velociraptor result tables into one timeline, sorted by time.

Each input is a JSON-lines export of one artifact source, as downloaded from a
Velociraptor notebook or found under results/ in a collection zip:

  --biome      MacOS.Forensics.Biome
  --trash      MacOS.Forensics.Trash/TrashItems
  --putback    MacOS.Forensics.Trash/PutBack
  --fsevents   MacOS.Forensics.FSEvents
  --snapshots  MacOS.System.LocalSnapshots/TimeMachineLocal  (needs --utc-offset)

Every source goes in on its own clock. FSEvents records have none: they are
placed at the modification time of the log file that holds them, which is a
ceiling and not the time of the event. Put-back records have no clock at all
and are listed after the timeline.

Example:
  merge_timeline.py --biome biome.json --trash trashitems.json \
      --fsevents fsevents.json --snapshots snapshots.json --utc-offset 1 \
      --bundle finder --since 2026-12-06T23:00 --markdown
"""
import argparse
import json
import re
from datetime import datetime, timedelta, timezone


def rows(path):
    with open(path, encoding="utf-8") as fh:
        return [json.loads(line) for line in fh if line.strip()]


def norm(ts):
    """'2026-12-07T12:44:49.528651952Z' -> sortable '2026-12-07T12:44:49.528651952'."""
    m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d+))?", ts or "")
    if not m:
        return None
    return m.group(1) + "." + (m.group(2) or "").ljust(9, "0")[:9]


def shown(key, precise=True):
    """Time as printed: truncated to the millisecond, or to the second."""
    return key[:23].replace("T", " ") if precise else key[:19].replace("T", " ")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ("biome", "trash", "putback", "fsevents", "snapshots"):
        ap.add_argument("--" + name, metavar="FILE")
    ap.add_argument("--utc-offset", type=float, metavar="HOURS",
                    help="offset of the Mac's local time from UTC; snapshot names are in local time")
    ap.add_argument("--bundle", metavar="REGEX", help="keep only Biome entries whose BundleId matches")
    ap.add_argument("--since", metavar="ISO", help="drop events before this UTC time")
    ap.add_argument("--until", metavar="ISO", help="drop events after this UTC time")
    ap.add_argument("--markdown", action="store_true", help="print a Markdown table instead of TSV")
    a = ap.parse_args()

    events = []   # (sort key, precise?, source, text)

    if a.biome:
        for r in rows(a.biome):
            if a.bundle and not re.search(a.bundle, r.get("BundleId") or "", re.I):
                continue
            menu = r.get("MenuPath") or r.get("Strings") or []
            k = norm(r.get("EntryTime"))
            if k:
                events.append((k, True, "Biome", "%s | %s" % (r.get("BundleId", "?"), " > ".join(menu))))

    if a.trash:
        for r in rows(a.trash):
            name = r.get("Name") or str(r.get("OSPath", "?")).rsplit("/", 1)[-1]
            if name == ".DS_Store":
                for col, what in (("Btime", "Trash .DS_Store created"), ("Mtime", "Trash .DS_Store last written")):
                    k = norm(r.get(col))
                    if k:
                        events.append((k, True, "Trash item", what))
            else:
                k = norm(r.get("Ctime"))
                if k:
                    events.append((k, True, "Trash item", "Change time of %s (inode %s)" % (name, r.get("Inode"))))

    if a.fsevents:
        for r in rows(a.fsevents):
            k = norm(r.get("SourceMtime"))
            if k:
                events.append((k, True, "FSEvents", "Log file %s written; it holds: %s %s (event ID %s, FileId %s)" % (
                    r.get("SourceFile"), r.get("EntryFlags"), r.get("EntryPath"), r.get("EntryId"), r.get("FileId"))))

    if a.snapshots:
        if a.utc_offset is None:
            ap.error("--snapshots needs --utc-offset: snapshot names carry the local time")
        tz = timezone(timedelta(hours=a.utc_offset))
        for r in rows(a.snapshots):
            if not (r.get("LocalDate") and r.get("LocalTime")):
                continue
            local = datetime.strptime(r["LocalDate"] + r["LocalTime"], "%Y-%m-%d%H%M%S").replace(tzinfo=tz)
            k = local.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S") + ".000000000"
            events.append((k, False, "Local snapshot", r.get("Snapshot", "?")))

    def bound(value):
        """Accept 2026-12-06, 2026-12-06T23:20 or 2026-12-06T23:20:05."""
        if not value:
            return None
        value = value.strip().replace(" ", "T")
        value += {10: "T00:00:00", 16: ":00"}.get(len(value), "")
        key = norm(value)
        if not key:
            ap.error("cannot read the time %r" % value)
        return key

    lo, hi = bound(a.since), bound(a.until)
    events = sorted(e for e in events if (not lo or e[0] >= lo) and (not hi or e[0] <= hi))

    if a.markdown:
        print("| Time (UTC) | Source | Event |\n| --- | --- | --- |")
        for k, precise, src, text in events:
            print("| %s | %s | %s |" % (shown(k, precise), src, text.replace("|", "\\|")))
    else:
        print("time_utc\tsource\tevent")
        for k, precise, src, text in events:
            print("%s\t%s\t%s" % (shown(k, precise), src, text))

    if a.putback:
        print("\nPut-back records (no timestamp):")
        for r in rows(a.putback):
            print("  %s came from %s as %s (%s record(s) in %s)" % (
                r.get("TrashName"), r.get("OriginalFolder"), r.get("OriginalName"), r.get("RecordCount"), r.get("DSStore")))


if __name__ == "__main__":
    main()
