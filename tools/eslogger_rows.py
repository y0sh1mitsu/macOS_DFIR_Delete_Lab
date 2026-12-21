#!/usr/bin/env python3
"""Print one line per eslogger event: time, event type, process, pid, paths.

eslogger (macOS 13+) prints Endpoint Security events as JSON lines. The lab
records rename, unlink, setextattr and deleteextattr, which gives the ground
truth: which process made which system call, and when.

Usage: eslogger_rows.py ESLOGGER.jsonl [SUBSTRING]
  With SUBSTRING, only the lines that contain it are printed.
"""
import json
import sys


def path_of(node):
    return (node or {}).get("path")


def describe(kind, event):
    if kind == "rename":
        dest = event.get("destination", {})
        if "new_path" in dest:
            new = dest["new_path"]
            target = "%s/%s" % (path_of(new.get("dir")) or "?", new.get("filename", "?"))
        elif "existing_file" in dest:
            target = path_of(dest["existing_file"])
        else:
            target = str(dest)[:80]
        return "%s -> %s" % (path_of(event.get("source")), target)
    if kind == "unlink":
        return str(path_of(event.get("target")))
    if kind in ("setextattr", "deleteextattr"):
        return "%s  [%s]" % (path_of(event.get("target")), event.get("extattr"))
    return str(event)[:120]


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    key = sys.argv[2] if len(sys.argv) > 2 else None
    count = 0
    with open(sys.argv[1], errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line.startswith("{") or (key and key not in line):
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            count += 1
            events = d.get("event", {})
            kind = next(iter(events), "?")
            proc = d.get("process", {})
            exe = (proc.get("executable") or {}).get("path", "?")
            pid = (proc.get("audit_token") or {}).get("pid")
            print("%s %-13s %-32s pid=%-6s %s" % (
                d.get("time", ""), kind, exe.rsplit("/", 1)[-1][:32], pid, describe(kind, events.get(kind, {}))))
    print("events: %d" % count)


if __name__ == "__main__":
    main()
