#!/usr/bin/env python3
"""Reference reader for raw .fseventsd log files (formats 1SLD, 2SLD and 3SLD).

Written to cross-check the rows returned by MacOS.Forensics.FSEvents against a
raw copy of the same folder.

Usage: fsevents_raw.py FSEVENTSD_DIR [SUBSTRING]
  Prints the number of records, and every record whose path contains SUBSTRING.
"""
import glob
import gzip
import os
import struct
import sys


def records(path):
    """Yield (magic, event_id, node_id, flags, path) for one gzip log file."""
    data = gzip.open(path, "rb").read()
    off = 0
    while off + 12 <= len(data):
        magic = data[off:off + 4]
        if magic not in (b"1SLD", b"2SLD", b"3SLD"):
            break
        end = off + struct.unpack("<I", data[off + 8:off + 12])[0]
        q = off + 12
        while q < end:
            z = data.find(b"\0", q, end)
            if z < 0:
                break
            name = data[q:z]
            q = z + 1
            event_id, flags = struct.unpack("<QI", data[q:q + 12])
            q += 12
            node = None
            if magic != b"1SLD":           # the node ID (inode) arrived with 2SLD
                node = struct.unpack("<Q", data[q:q + 8])[0]
                q += 8
            if magic == b"3SLD":           # 3SLD adds four more bytes per record
                q += 4
            yield magic.decode(), event_id, node, flags, name.decode("utf-8", "replace")
        off = end


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    folder = sys.argv[1]
    key = sys.argv[2] if len(sys.argv) > 2 else None
    total = unreadable = files = 0
    versions, hits = set(), []
    for path in sorted(glob.glob(os.path.join(folder, "*"))):
        base = os.path.basename(path)
        if base == "fseventsd-uuid" or base.startswith("."):
            continue
        files += 1
        try:
            for magic, event_id, node, flags, name in records(path):
                total += 1
                versions.add(magic)
                if key and key in name:
                    hits.append((event_id, node, flags, name, base))
        except (OSError, EOFError, struct.error):
            unreadable += 1
    print("log files %d, unreadable %d, formats %s, records %d" % (files, unreadable, sorted(versions), total))
    if key:
        print("records matching %r: %d" % (key, len(hits)))
        for event_id, node, flags, name, base in sorted(hits):
            print("  id=%d node=%s flags=0x%08x %s [%s]" % (event_id, node, flags, name, base))


if __name__ == "__main__":
    main()
