#!/usr/bin/env python3
"""Read the put-back records (ptbL, ptbN) of a .DS_Store file two ways.

1. Through the B-tree, with the ds_store library (pip install ds_store): these
   are the records the Finder still uses.
2. By carving the whole file for the "ptbLustr" and "ptbNustr" markers, the way
   MacOS.Forensics.Trash does it: this also returns copies left in unallocated
   parts of the file.

Written to cross-check the PutBack source of MacOS.Forensics.Trash.

Usage: dsstore_putback.py DS_STORE_FILE [DS_STORE_FILE ...]
"""
import re
import struct
import sys


def carve(data):
    """Return [(offset, record, item name, value)] for every marker in the file."""
    out = []
    for m in re.finditer(rb"ptb[LN]ustr", data):
        off = m.start()
        record = data[off:off + 4].decode()
        length = struct.unpack(">I", data[off + 8:off + 12])[0]
        if not 0 < length < 2048:
            continue
        value = data[off + 12:off + 12 + 2 * length].decode("utf-16-be", "replace")
        name = None
        for k in range(1, 256):            # walk back to the name of the item
            start = off - 2 * k - 4
            if start < 0:
                break
            if struct.unpack(">I", data[start:start + 4])[0] == k:
                try:
                    name = data[start + 4:off].decode("utf-16-be")
                    break
                except UnicodeDecodeError:
                    pass
        out.append((off, record, name, value))
    return out


def btree(path):
    """Return ([(record, item name, value)], error) read with the ds_store library."""
    try:
        from ds_store import DSStore
    except ImportError as exc:
        return None, "ds_store library missing (%s)" % exc
    found = []
    try:
        with DSStore.open(path, "r") as store:
            for entry in store:
                code = entry.code.decode() if isinstance(entry.code, bytes) else entry.code
                if code in ("ptbL", "ptbN"):
                    found.append((code, entry.filename, entry.value))
    except Exception as exc:               # a damaged file must not stop the carving
        return found, "parse error (%r)" % exc
    return found, None


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for path in sys.argv[1:]:
        data = open(path, "rb").read()
        print("##### %s (%d bytes)" % (path, len(data)))
        allocated, err = btree(path)
        if err:
            print("   B-tree: %s" % err)
        in_tree = set(allocated or [])
        if allocated is not None:
            print("   B-tree items: %s" % sorted({name for _, name, _ in allocated}))
        by_name = {}
        for off, record, name, value in carve(data):
            by_name.setdefault(name, []).append((off, record, value, (record, name, value) in in_tree))
        for name in sorted(by_name, key=lambda n: n or ""):
            copies = by_name[name]
            where = "; ".join("%s@%d%s" % (rec, off, "" if live else " (not in the B-tree)")
                              for off, rec, _, live in copies)
            print("   carved %-40s %d record(s): %s" % (name, len(copies), where))
            for rec, value in sorted({(rec, value) for _, rec, value, _ in copies}):
                print("        %s = %s" % (rec, value))


if __name__ == "__main__":
    main()
