#!/usr/bin/env python3
"""Mirror, step by step, of the PutBack carving done in VQL by
MacOS.Forensics.Trash, checked against the ds_store reference library
(pip install ds_store) on a synthetic Trash .DS_Store.

Usage: check_dsstore.py [NUMBER_OF_EXTRA_ITEMS]   (default 120)
The names are deliberately accented, CJK and emoji: the records are UTF-16.
"""
import os, re, sys, tempfile
from ds_store import DSStore, DSStoreEntry

path = os.path.join(tempfile.mkdtemp(prefix='check_dsstore_'), 'synthetic_trash.DS_Store')
truth = {}
names = ['final report.docx', 'été 2026 – budget.xlsx', 'a', 'données_clients_a_very_long_file_name_to_test_the_length_limit.csv',
         '日本語のファイル.txt', 'emoji 😀 notes.md']
names += ['file_%03d_%s.txt' % (i, 'x' * (i % 9)) for i in range(int(sys.argv[1]) if len(sys.argv)>1 else 120)]
with DSStore.open(path, 'w+') as d:
    for i, n in enumerate(names):
        folder = 'System/Volumes/Data/Users/user/Documents/Projet é%d/' % (i % 7)
        orig = n if i % 5 else 'old name %d.txt' % i
        d.insert(DSStoreEntry(n, b'ptbL', b'ustr', folder))
        d.insert(DSStoreEntry(n, b'ptbN', b'ustr', orig))
        truth[n] = (folder, orig)
        if i % 3 == 0:  # unrelated records around them
            d.insert(DSStoreEntry(n, b'Iloc', b'blob', b'\x00' * 16))
            d.insert(DSStoreEntry(n, b'vSrn', b'long', 1))

raw = open(path, 'rb').read()
HEX = raw.hex()                                   # format("%x", read_file(...))

def u16be(h):                                     # U16BE(Hex)
    swapped = re.sub(r'(..)(..)', r'\2\1', h)
    return bytes.fromhex(swapped).decode('utf-16-le')

def name_length(pre):                             # NameLength(Pre)
    for n in range(1, 256):
        if len(pre) >= 4 * n + 8 and pre[len(pre) - 4 * n - 8: len(pre) - 4 * n] == '%08x' % n:
            return n
    return None

found = {}
hits = 0
for m in re.finditer(rb'ptb[LN]ustr', raw):       # yara hits: String.Offset
    off = m.start(); rec = raw[off:off + 4].decode()
    ln = int('0x' + HEX[2 * (off + 8): 2 * (off + 12)], 16)
    pre = HEX[max(0, 2 * off - 1028): 2 * off]
    if not (0 < ln < 2048): continue
    value = u16be(HEX[2 * (off + 12): 2 * (off + 12) + 4 * ln])
    n = name_length(pre)
    name = u16be(pre[len(pre) - 4 * n:]) if n else None
    found.setdefault(name, {})[rec] = value
    hits += 1

ok = bad = 0
for n, (folder, orig) in truth.items():
    got = found.get(n, {})
    if got.get('ptbL') == folder and got.get('ptbN') == orig: ok += 1
    else:
        bad += 1
        if bad <= 5: print('MISMATCH', repr(n), got)
extra = [k for k in found if k not in truth]
print('file size', len(raw), 'marker hits', hits, 'items', len(truth), 'ok', ok, 'bad', bad, 'unexpected names', len(extra))
