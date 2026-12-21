#!/usr/bin/env python3
"""Mirror of the SEGB v2 logic used in VQL by MacOS.Forensics.Biome, checked
against the ccl-segb reference reader on a synthetic stream file.

Usage: CCL_SEGB=/path/to/ccl-segb check_segb.py
  CCL_SEGB is a clone of https://github.com/cclgroupltd/ccl-segb
The menu titles are in English and in French on purpose: Biome stores them as
displayed.
"""
import struct, zlib, sys, os, re, random, datetime, tempfile
if os.environ.get('CCL_SEGB'): sys.path.insert(0, os.environ['CCL_SEGB'])
from ccl_segb import ccl_segb2

random.seed(7)
COCOA = 978307200
def pb_string(field, s):            # minimal protobuf: length-delimited field
    b = s.encode('utf-8'); assert len(b) < 128
    return bytes([(field << 3) | 2, len(b)]) + b
def pb_double(field, v): return bytes([(field << 3) | 1]) + struct.pack('<d', v)

labels = ['Move to Trash', 'Empty Trash', 'Placer dans la corbeille', 'Vider la corbeille',
          'Supprimer immédiatement…', 'Put Back', 'New Folder', 'Get Info']
payloads, metas = [], []
t0 = 786_000_000.25
for i in range(40):
    p = pb_string(1, 'com.apple.finder') + pb_string(2, random.choice(labels)) + pb_double(4, t0 + i * 3.5)
    if i % 6 == 0: p += b'\x00' * (i % 5)        # odd lengths to exercise the 4-byte alignment
    payloads.append(p)

body = b''; trailer = []
for i, p in enumerate(payloads):
    rec = struct.pack('<Ii', zlib.crc32(p), 0) + p
    body += rec
    end = len(body)                              # relative to the end of the header
    ts = t0 + i * 3.5
    trailer.append((end, 1, ts))
    if i % 9 == 4: trailer.append((end, 3, ts + 100))   # same region later marked deleted
    body += b'\x00' * ((4 - end % 4) % 4)
trailer.append((0, 4, 0.0)); trailer.append((0, 4, 0.0))   # unused slots
random.shuffle(trailer)                                     # order in the trailer must not matter
count = len(trailer)
data = struct.pack('<4sid16s', b'SEGB', count, t0, b'\x00' * 16) + body
data += b'\x00' * 64                                        # free space before the trailer
data += b''.join(struct.pack('<2id', *t) for t in trailer)
SEGB_PATH = os.path.join(tempfile.mkdtemp(prefix='check_segb_'), 'synthetic_App.MenuItem.segb')
open(SEGB_PATH, 'wb').write(data)

# --- reference reader
ref = [(e.metadata.end_offset, int(e.state), e.timestamp1, e.data, e.crc_passed)
       for e in ccl_segb2.read_segb2_file(SEGB_PATH)]

# --- mirror of the VQL
size = len(data)
magic, cnt, created = struct.unpack_from('<4sid', data, 0)
assert magic == b'SEGB' and cnt > 0 and cnt * 16 + 32 <= size
tl = [dict(zip(('EndOffset', 'State', 'Created'), struct.unpack_from('<2id', data, size - 16 * cnt + 16 * k)))
      for k in range(cnt)]
def previous_end(end):
    c = sorted((e['EndOffset'] for e in tl if e['EndOffset'] < end and e['State'] != 4), reverse=True)
    return c[0] if c else None
mine = []
for e in tl:
    if not (e['State'] != 4 and e['EndOffset'] > 0): continue
    start = 32 + 4 * int(((previous_end(e['EndOffset']) or 0) + 3) / 4)
    if 32 + e['EndOffset'] - start < 8: continue
    payload = data[start + 8: 32 + e['EndOffset']]
    strings = [s for s in re.sub(r'[^\w\s.,;:!?…\'"()\-–]+', '\n', payload.decode('utf-8', 'replace').replace('�', '\n')).split('\n') if len(s) >= 3]
    mine.append((e['EndOffset'], e['State'], e['Created'], payload, strings))

key = lambda r: (r[0], r[1])
ref.sort(key=key); mine.sort(key=key)
same = len(ref) == len(mine) and all(a[0] == b[0] and a[1] == b[1] and a[3] == b[3] and
        abs((a[2] - datetime.datetime(2001, 1, 1)).total_seconds() - b[2]) < 1e-3 for a, b in zip(ref, mine))
print('entries: reference', len(ref), 'mirror', len(mine), '| crc all ok in reference:', all(r[4] for r in ref),
      '| identical offsets, states, times and payloads:', same)
print('sample strings:', mine[0][4], mine[3][4])
