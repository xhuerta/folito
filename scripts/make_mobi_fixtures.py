#!/usr/bin/env python3
"""Generate small, deterministic MOBI / AZW3 / PalmDOC fixtures for the ReaderCore MOBI tests (#162).

Kindle files can't be downloaded for the tests, so this writes them from scratch: the Palm database, record 0
(PalmDOC + MOBI header + EXTH), text records (uncompressed, PalmDOC LZ77 or HUFF/CDIC, with multibyte and TBS
trailing entries), image records, the NCX index, and for KF8 the FDST, skeleton and fragment indexes. Every text
is written for the tests. Usage: scripts/make_mobi_fixtures.py [output_dir]
Default output: Packages/ReaderCore/Tests/Fixtures/MOBI
"""
import os
import re
import struct
import sys
import zlib

NULL = 0xFFFFFFFF
RECORD_SIZE = 1024  # small, so the books span several text records


def png(w, h, rgb):
    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


COVER = png(120, 180, (30, 60, 90))
FIGURE = png(200, 120, (200, 180, 40))

# --- Compression -------------------------------------------------------------------------------------------------


def palmdoc_compress(data):
    """Greedy PalmDOC LZ77: back-references (3-10 bytes, distance < 2048), space+char pairs, literal runs."""
    out = bytearray()
    i, n = 0, len(data)
    while i < n:
        best_len, best_dist = 0, 0
        for dist in range(1, min(i, 2047) + 1):
            length = 0
            while length < 10 and i + length < n and data[i + length] == data[i - dist + length]:
                length += 1
            if length > best_len:
                best_len, best_dist = length, dist
        if best_len >= 3:
            v = 0x8000 | (best_dist << 3) | (best_len - 3)
            out += bytes([v >> 8, v & 0xFF])
            i += best_len
            continue
        c = data[i]
        if c == 0x20 and i + 1 < n and 0x40 <= data[i + 1] <= 0x7F:
            out.append(data[i + 1] ^ 0x80)
            i += 2
        elif c == 0 or 0x09 <= c <= 0x7F:
            out.append(c)
            i += 1
        else:
            run = bytearray()
            while i < n and len(run) < 8 and not (data[i] == 0 or 0x09 <= data[i] <= 0x7F):
                run.append(data[i])
                i += 1
            out.append(len(run))
            out += run
    return bytes(out)


class Huff:
    """HUFF/CDIC with fixed 8-bit codes: code byte b stands for phrase 255 - b. Literal phrases cover every byte of
    the text plus a few words; one phrase is itself compressed (it expands into others)."""

    WORDS = [b"the ", b"keeper", b"lamp", b" and ", b"ing ", b"</p>", b"<p>", b"harbour", b"ships"]

    def __init__(self, text):
        phrases = sorted(set(bytes([b]) for b in text)) + [w for w in self.WORDS]
        assert len(phrases) < 255
        self.phrases = [(p, True) for p in phrases]
        self.index = {p: i for i, p in enumerate(phrases)}
        # A compressed phrase: "keeper " = "keeper" + " ".
        self.recursive = b"keeper "
        self.phrases.append((self.encode(b"keeper "), False))
        self.index[self.recursive] = len(self.phrases) - 1
        self.longest = sorted(self.index, key=len, reverse=True)

    def encode(self, data):
        out = bytearray()
        i = 0
        longest = getattr(self, "longest", sorted(self.index, key=len, reverse=True))
        while i < len(data):
            for p in longest:
                if data.startswith(p, i):
                    out.append(255 - self.index[p])
                    i += len(p)
                    break
            else:
                raise ValueError("byte not in dictionary")
        return bytes(out)

    def records(self):
        dict1 = b"".join(struct.pack(">L", (255 << 8) | 0x80 | 8) for _ in range(256))
        dict2 = bytes(64 * 4)
        huff = b"HUFF" + struct.pack(">LLL", 24, 24, 24 + len(dict1)) + bytes(8) + dict1 + dict2
        offsets, body = [], bytearray()
        base = 2 * len(self.phrases)
        for p, literal in self.phrases:
            offsets.append(base + len(body))
            body += struct.pack(">H", len(p) | (0x8000 if literal else 0)) + p
        cdic = b"CDIC" + struct.pack(">LLL", 16, len(self.phrases), 8) + b"".join(struct.pack(">H", o) for o in offsets) + body
        return [huff, cdic]


def backward_size(size):
    """The size of a trailing entry, as kindlegen writes it: a varint read backwards from the end."""
    groups = []
    while True:
        groups.insert(0, size & 0x7F)
        size >>= 7
        if not size:
            break
    groups[0] |= 0x80
    return bytes(groups)


def tbs_entry(k):
    """A trailing (TBS-like) entry of 3 or 130 bytes, size included."""
    total = 3 if k % 2 == 0 else 130
    return bytes([0x11] * (total - len(backward_size(total)))) + backward_size(total)


def text_records(text, compress, extra_flags):
    records = []
    for k, start in enumerate(range(0, len(text), RECORD_SIZE)):
        chunk = text[start:start + RECORD_SIZE]
        rec = compress(chunk)
        if extra_flags & 1:
            # Multibyte overlap: the continuation bytes of a character cut by the record end (copied, not moved).
            nxt = text[start + RECORD_SIZE:start + RECORD_SIZE + 3]
            overlap = bytearray()
            for b in nxt:
                if b & 0xC0 != 0x80:
                    break
                overlap.append(b)
            rec += bytes(overlap) + bytes([len(overlap)])
        if extra_flags & 2:
            rec += tbs_entry(k)
        records.append(rec)
    return records


# --- Containers --------------------------------------------------------------------------------------------------


def pdb(name, ident, records):
    n = len(records)
    header = name.encode("latin-1")[:31].ljust(32, b"\0")
    header += struct.pack(">HHLLLLLL", 0, 0, 0x5F000000, 0x5F000000, 0, 0, 0, 0)
    header += ident + struct.pack(">LLH", 0, (n * 2 - 1) & 0xFFFFFFFF, n)
    offset = 78 + n * 8 + 2
    table = b""
    for i, r in enumerate(records):
        table += struct.pack(">LL", offset, (i * 2) & 0xFFFFFF)
        offset += len(r)
    return header + table + b"\0\0" + b"".join(records)


def exth(items):
    body = b""
    for kind, value in items:
        if isinstance(value, int):
            value = struct.pack(">L", value)
        elif isinstance(value, str):
            value = value.encode("utf-8")
        body += struct.pack(">LL", kind, len(value) + 8) + value
    data = b"EXTH" + struct.pack(">LL", 12 + len(body), len(items)) + body
    return data + bytes((4 - len(data) % 4) % 4)


def record0(text_length, text_count, compression=2, encoding=65001, version=6, first_image=NULL, exth_items=(),
            full_name="", extra_flags=0, ncx=NULL, huff=(NULL, 0), encryption=0, kf8=None, first_non_book=NULL):
    mobi_length = 264
    r = bytearray(16 + mobi_length)
    struct.pack_into(">HHLHHHH", r, 0, compression, 0, text_length, text_count, RECORD_SIZE, encryption, 0)
    r[16:20] = b"MOBI"
    struct.pack_into(">LLLLL", r, 20, mobi_length, 2, encoding, 0x1234, version)
    for off in range(40, 80, 4):
        struct.pack_into(">L", r, off, NULL)
    struct.pack_into(">L", r, 80, first_non_book)
    struct.pack_into(">LLL", r, 92, 9, 0, 0)
    struct.pack_into(">LL", r, 104, version, first_image)
    struct.pack_into(">LLLL", r, 112, huff[0], huff[1], 0, 0)
    struct.pack_into(">L", r, 128, 0x50 if exth_items else 0)
    struct.pack_into(">LLLLL", r, 164, NULL, NULL, 0, 0, 0)
    if kf8:
        struct.pack_into(">LL", r, 0xC0, kf8["fdst"], kf8["fdst_count"])
    else:
        struct.pack_into(">HHL", r, 0xC0, 1, text_count, 1)
    struct.pack_into(">LLLL", r, 0xC8, NULL, 1, NULL, 1)
    struct.pack_into(">L", r, 0xE0, NULL)
    struct.pack_into(">H", r, 0xF2, extra_flags)
    struct.pack_into(">L", r, 0xF4, ncx)
    struct.pack_into(">LLLL", r, 0xF8, kf8["frag"] if kf8 else NULL, kf8["skel"] if kf8 else NULL, NULL,
                     NULL)
    for off in range(0x108, 0x118, 4):
        struct.pack_into(">L", r, off, NULL)
    r += exth(exth_items)
    name = full_name.encode("utf-8")
    struct.pack_into(">LL", r, 84, len(r), len(name))
    r += name + bytes(4 + (4 - len(name) % 4) % 4)
    return bytes(r)


def varint(v):
    out = [v & 0x7F]
    v >>= 7
    while v:
        out.insert(0, v & 0x7F)
        v >>= 7
    out[-1] |= 0x80
    return bytes(out)


def indx_header(kind, start, count, total=0, ncncx=0, tagx=0):
    words = [192, 0, kind, 0, start, count, 65001, NULL, total, 0, 0, 0, ncncx]
    h = b"INDX" + b"".join(struct.pack(">L", w) for w in words)
    h = h.ljust(180, b"\0") + struct.pack(">L", tagx)
    return h.ljust(192, b"\0")


def indx(tagx, entries, strings=()):
    """An index: main record (header + TAGX), one data record, one CNCX record when there are strings.
    tagx: [(tag, values per entry, mask)]; entries: [(ident bytes, {tag: [values]})]. Returns the records and the
    CNCX offset of each string."""
    cncx, offsets = b"", {}
    for s in strings:
        if s not in offsets:
            offsets[s] = len(cncx)
            b = s.encode("utf-8")
            cncx += varint(len(b)) + b
    tagx_bytes = b"".join(bytes([t, n, m, 0]) for t, n, m in tagx) + bytes([0, 0, 0, 1])
    tagx_record = b"TAGX" + struct.pack(">LL", 12 + len(tagx_bytes), 1) + tagx_bytes

    def resolve(v):
        return offsets[v] if isinstance(v, str) else v

    body, positions = b"", []
    for ident, tags in entries:
        positions.append(192 + len(body))
        control, values = 0, b""
        for tag, per, mask in tagx:
            if tag in tags:
                count = len(tags[tag]) // per
                shift = (mask & -mask).bit_length() - 1
                assert (count << shift) & mask == count << shift
                control |= count << shift
                values += b"".join(varint(resolve(v)) for v in tags[tag])
        body += bytes([len(ident)]) + ident + bytes([control]) + values
    body += bytes((4 - len(body) % 4) % 4)
    idxt = b"IDXT" + b"".join(struct.pack(">H", p) for p in positions)
    data = indx_header(1, 192 + len(body), len(entries)) + body + idxt
    data += bytes((4 - len(data) % 4) % 4)
    main = indx_header(0, 0, 1, total=len(entries), ncncx=1 if strings else 0, tagx=192) + tagx_record
    return [main, data] + ([cncx.ljust((len(cncx) + 3) // 4 * 4, b"\0")] if strings else [])


def metadata(cover=True, kf8_boundary=None, title="The Harbour Keeper"):
    items = [(100, "Ada Example"), (100, "Quill"), (101, "Example Press"),
             (103, "<p>A keeper and a <b>lighthouse</b>.</p><p>Second paragraph.</p>"),
             (104, "978-0-306-40615-7"), (105, "Sea stories"), (106, "2019-05-01T00:00:00+00:00"),
             (113, "B000TEST01"), (503, title), (524, "en")]
    if cover:
        items += [(201, 0), (202, 0)]
    if kf8_boundary is not None:
        items.append((121, kf8_boundary))
    return items


# --- Mobipocket 6 text ---------------------------------------------------------------------------------------------

KF7_TEMPLATE = """<html><head><guide><reference type="toc" title="Contents" [[L:toc]] /></guide></head><body>
<p><img recindex="00001" /></p>
<mbp:pagebreak/>
[[T:toc]]<h1>Contents</h1>
<p><a [[L:ch1]]>Chapter One</a></p>
<p><a [[L:ch2]]>Chapter Two</a></p>
<mbp:pagebreak/>
[[T:ch1]]<h2>Chapter One</h2>
<p>The keeper climbed the <b>hundred</b> steps at dusk, as he had for <i>forty</i> years.[[T:ref1]]<sup><a [[L:note1]]>1</a></sup> The lamp was lit and the harbour was calm.</p>
<p>He trimmed the wick and watched the ships come in, one by one, until the last of them was home.</p>
<p><img recindex="00002" alt="The harbour at night" /></p>
[[T:sec]]<h3>A Quiet Night</h3>
<p>Nothing happened that night, and the keeper was glad of it. %(line)s</p>
<mbp:pagebreak>
[[T:ch2]]<h2>Chapter Two</h2>
<p>The ships came home in the morning. See <a [[L:ch1]]>the first chapter</a> for the night before.</p>
<p>%(line)s %(line)s</p>
<p>The keeper slept until noon, and the lamp waited for him.</p>
<mbp:pagebreak/>
[[T:notes]]<h2>Notes</h2>
[[T:note1]]<p><a [[L:ref1]]>1</a> Forty years and one winter.</p>
</body></html>"""

KF7_SOURCE_LINE = "The keeper wrote it down."
UTF8_LINE = "Ünïcödé café — “quoted” 日本の灯台 ü."
CP1252_LINE = "Café crème — “naïve” façade."


def kf7_text(encoding, line, source=None):
    template = KF7_TEMPLATE % {"line": line}
    if source:
        template = template.replace("<p>The keeper slept", "<p>%s</p>\n<p>The keeper slept" % source)
    pieces = re.split(r"(\[\[[TL]:\w+\]\])", template)
    # Pass 1: target positions (links are fixed width, so they don't move targets).
    pos, targets = 0, {}
    for p in pieces:
        if p.startswith("[[T:"):
            targets[p[4:-2]] = pos
        elif p.startswith("[[L:"):
            pos += len("filepos=0000000000")
        else:
            pos += len(p.encode(encoding))
    out = b""
    for p in pieces:
        if p.startswith("[[T:"):
            continue
        if p.startswith("[[L:"):
            out += b"filepos=%010d" % targets[p[4:-2]]
        else:
            out += p.encode(encoding)
    return out, targets


NCX7_TAGX = [(1, 1, 0x01), (2, 1, 0x02), (3, 1, 0x04), (4, 1, 0x08)]


def kf7_ncx(targets):
    rows = [("ch1", "Chapter One", 0), ("sec", "A Quiet Night", 1), ("ch2", "Chapter Two", 0), ("notes", "Notes", 0)]
    entries = [(b"%03d" % i, {1: [targets[k]], 2: [10], 3: [label], 4: [level]}) for i, (k, label, level) in enumerate(rows)]
    return indx(NCX7_TAGX, entries, [label for _, label, _ in rows])


def kf7_book(compression="palmdoc", encoding="utf-8", extra_flags=3, with_ncx=True, encryption=0, cover=True,
             with_exth=True, source=None, combined=False):
    """A Mobipocket 6 book's records. combined: the KF7 part of a combined file (no EOF record; EXTH 121 names the
    record after the BOUNDARY that follows)."""
    line = UTF8_LINE if encoding == "utf-8" else CP1252_LINE
    text, targets = kf7_text(encoding, line, source)
    huff = None
    if compression == "palmdoc":
        comp, code = palmdoc_compress, 2
    elif compression == "huff":
        huff = Huff(text)
        comp, code = huff.encode, 17480
    elif compression == "none":
        comp, code = (lambda b: b), 1
    else:
        comp, code = (lambda b: b), compression
    texts = text_records(text, comp, extra_flags)
    records = [None] + texts
    ncx_index = NULL
    if with_ncx:
        ncx_index = len(records)
        records += kf7_ncx(targets)
    huff_pos = (NULL, 0)
    if huff:
        huff_pos = (len(records), 2)
        records += huff.records()
    first_image = len(records)
    records += [COVER, FIGURE]
    if not combined:
        records.append(b"\xe9\x8e\r\n")  # EOF
    items = metadata(cover=cover, kf8_boundary=len(records) + 1 if combined else None) if with_exth else []
    records[0] = record0(len(text), len(texts), code, 65001 if encoding == "utf-8" else 1252, 6, first_image, items,
                         "The Harbour Keeper (full name)", extra_flags, ncx_index, huff_pos, encryption,
                         first_non_book=len(texts) + 1)
    return records


# --- KF8 -----------------------------------------------------------------------------------------------------------

POS_WIDTH = len("kindle:pos:fid:0000:off:0000000000")


def b32(v, width):
    digits = "0123456789ABCDEFGHIJKLMNOPQRSTUV"
    s = ""
    while v:
        s = digits[v % 32] + s
        v //= 32
    return s.rjust(width, "0")


SHELL_HEAD = ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head>'
              '<title>%s</title><link href="kindle:flow:0001?mime=text/css" rel="stylesheet" type="text/css"/>'
              '</head><body aid="0">')
SHELL_TAIL = "</body></html>"

KF8_PARTS = [
    ("Chapter One", [
        '<div aid="1">[[T:ch1]]<h1>Chapter One</h1><p>The keeper climbed the <b>hundred</b> steps at dusk, as he '
        'had for <i>forty</i> years.[[T:ref1]]<sup><a href="[[L:note1]]">1</a></sup> The lamp was lit and the '
        'harbour was calm.</p><p>He trimmed the wick and watched the ships come in. %(source)s</p>'
        '<p><img src="kindle:embed:0002?mime=image/png" alt="The harbour at night"/></p></div>',
        '<div aid="2">[[T:sec]]<h2>A Quiet Night</h2><p>Nothing happened that night. ' + UTF8_LINE + '</p>'
        '<p>See <a href="[[L:ch2]]">the next chapter</a>.</p></div>',
    ]),
    ("Chapter Two", [
        '<div aid="3">[[T:ch2]]<h1>Chapter Two</h1><p>The ships came home in the morning.</p>'
        '<p>The keeper slept until noon, and the lamp waited for him.</p></div>',
    ]),
    ("Notes", [
        '<div aid="4">[[T:notes]]<h1>Notes</h1>[[T:note1]]<p aid="5"><a href="[[L:ref1]]">1</a> Forty years and one '
        'winter.</p></div>',
    ]),
]


def kf8_flows(source):
    """flow 0 (skeletons, each followed by its fragments) and the tables that put it back together."""
    skeletons, fragments, targets, links = [], [], {}, []
    flow = bytearray()
    for title, frags in KF8_PARTS:
        head = (SHELL_HEAD % title).encode("utf-8")
        skel = head + SHELL_TAIL.encode("utf-8")
        skel_pos = len(flow)
        flow += skel
        insert = skel_pos + len(head)
        built = []
        for frag in frags:
            frag = frag % {"source": source} if "%(source)s" in frag else frag
            pieces = re.split(r"(\[\[[TL]:\w+\]\])", frag)
            data = bytearray()
            for p in pieces:
                if p.startswith("[[T:"):
                    targets[p[4:-2]] = (len(fragments), len(data))
                elif p.startswith("[[L:"):
                    links.append((len(fragments), len(data), p[4:-2]))
                    data += b"#" * POS_WIDTH
                else:
                    data += p.encode("utf-8")
            fragments.append({"insert": insert, "data": data, "file": len(skeletons), "flow_pos": len(flow)})
            built.append(data)
            flow += data
            insert += len(data)
        skeletons.append({"pos": skel_pos, "len": len(skel), "count": len(frags)})
    for frag_index, offset, name in links:
        fid, off = targets[name]
        ref = ("kindle:pos:fid:%s:off:%s" % (b32(fid, 4), b32(off, 10))).encode()
        f = fragments[frag_index]
        f["data"][offset:offset + POS_WIDTH] = ref
        flow[f["flow_pos"] + offset:f["flow_pos"] + offset + POS_WIDTH] = ref
    return bytes(flow), skeletons, fragments, targets


SKEL_TAGX = [(1, 1, 0x03), (6, 2, 0x0C)]
FRAG_TAGX = [(2, 1, 0x01), (3, 1, 0x02), (4, 1, 0x04), (6, 2, 0x08)]
NCX8_TAGX = [(1, 1, 0x01), (2, 1, 0x02), (3, 1, 0x04), (4, 1, 0x08), (6, 2, 0x10)]


def kf8_records(source="", corrupt_skeleton=False, compression="palmdoc", extra_flags=3):
    """The KF8 part: [record 0 placeholder, text..., FDST, SKEL, FRAG, NCX] (indices relative to record 0)."""
    flow0, skeletons, fragments, targets = kf8_flows(source)
    css = b"p { margin: 0 }"
    text = flow0 + css
    comp = palmdoc_compress if compression == "palmdoc" else (lambda b: b)
    texts = text_records(text, comp, extra_flags)
    records = [None] + texts
    fdst = len(records)
    records.append(b"FDST" + struct.pack(">LLLLLL", 12, 2, 0, len(flow0), len(flow0), len(text)))
    skel_index = len(records)
    skel_entries = [(b"SKEL%010d" % i, {1: [s["count"]], 6: [s["pos"], s["len"], s["pos"], s["len"]]})
                    for i, s in enumerate(skeletons)]
    if corrupt_skeleton:
        skel_entries[0][1][6] = [len(text) * 4, 99, len(text) * 4, 99]
    records += indx(SKEL_TAGX, skel_entries)
    frag_index = len(records)
    selectors = ["P-//*[@aid='%d']" % i for i in range(len(fragments))]
    frag_entries = [(b"%010d" % f["insert"], {2: [selectors[i]], 3: [f["file"]], 4: [i], 6: [0, len(f["data"])]})
                    for i, f in enumerate(fragments)]
    records += indx(FRAG_TAGX, frag_entries, selectors)
    ncx_index = len(records)
    rows = [("ch1", "Chapter One", 0), ("sec", "A Quiet Night", 1), ("ch2", "Chapter Two", 0), ("notes", "Notes", 0)]
    ncx_entries = []
    for i, (key, label, level) in enumerate(rows):
        fid, off = targets[key]
        ncx_entries.append((b"%03d" % i, {1: [fragments[fid]["insert"] + off], 2: [10], 3: [label], 4: [level],
                                          6: [fid, off]}))
    records += indx(NCX8_TAGX, ncx_entries, [r[1] for r in rows])
    kf8 = {"fdst": fdst, "fdst_count": 2, "skel": skel_index, "frag": frag_index}
    return records, len(text), len(texts), ncx_index, kf8


def kf8_only(encryption=0):
    records, text_length, count, ncx, kf8 = kf8_records(source="Read from the KF8 part.")
    first_image = len(records)
    records += [COVER, FIGURE, b"\xe9\x8e\r\n"]
    records[0] = record0(text_length, count, 2, 65001, 8, first_image, metadata(), "The Harbour Keeper (full name)",
                         3, ncx, encryption=encryption, kf8=kf8)
    return records


def combined(corrupt_kf8=False):
    kf7 = kf7_book(source="Read from the KF7 part.", combined=True)
    kf8_start = len(kf7) + 1
    records, text_length, count, ncx, kf8 = kf8_records(source="Read from the KF8 part.",
                                                        corrupt_skeleton=corrupt_kf8)
    # The KF8 part shares the KF7 part's images: its first image counts back from its own record 0.
    rel_image = (kf7.index(COVER) - kf8_start) & 0xFFFFFFFF
    records[0] = record0(text_length, count, 2, 65001, 8, rel_image, metadata(), "The Harbour Keeper (full name)",
                         3, ncx, kf8=kf8)
    return kf7 + [b"BOUNDARY"] + records + [b"\xe9\x8e\r\n"]


PALMDOC_TEXT = """THE LIGHTHOUSE LOG

Chapter 1

The lamp was lit at dusk. The keeper wrote the time in the log, as every night.

Chapter 2

The ships passed safely, all eleven of them, and the keeper slept.
"""


def palmdoc():
    text = PALMDOC_TEXT.encode("cp1252")
    texts = [palmdoc_compress(text[i:i + RECORD_SIZE]) for i in range(0, len(text), RECORD_SIZE)]
    rec0 = struct.pack(">HHLHHL", 2, 0, len(text), len(texts), RECORD_SIZE, 0)
    return [rec0] + texts


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "Packages", "ReaderCore", "Tests", "Fixtures", "MOBI")
    os.makedirs(out, exist_ok=True)

    def write(name, data):
        with open(os.path.join(out, name), "wb") as f:
            f.write(data)

    book = pdb("The_Harbour_Keeper", b"BOOKMOBI", kf7_book())
    write("harbour.mobi", book)
    write("harbour-cp1252-uncompressed.mobi",
          pdb("The_Harbour_Keeper", b"BOOKMOBI", kf7_book(compression="none", encoding="cp1252", extra_flags=2,
                                                          with_ncx=False)))
    write("harbour-huff.azw", pdb("The_Harbour_Keeper", b"BOOKMOBI", kf7_book(compression="huff")))
    write("harbour.azw3", pdb("The_Harbour_Keeper", b"BOOKMOBI", kf8_only()))
    write("harbour-combined.mobi", pdb("The_Harbour_Keeper", b"BOOKMOBI", combined()))
    write("broken-kf8-combined.mobi", pdb("The_Harbour_Keeper", b"BOOKMOBI", combined(corrupt_kf8=True)))
    write("no-exth.prc", pdb("Plain_Harbour", b"BOOKMOBI", kf7_book(with_exth=False, with_ncx=False)))
    write("drm.mobi", pdb("Locked", b"BOOKMOBI", kf7_book(encryption=2)))
    write("drm.azw3", pdb("Locked", b"BOOKMOBI", kf8_only(encryption=2)))
    write("unknown-compression.mobi", pdb("Odd", b"BOOKMOBI", kf7_book(compression=99)))
    replica = kf7_book()
    replica[1] = b"%MOP" + bytes(60)
    write("replica.azw4", pdb("Replica", b"BOOKMOBI", replica))
    write("lighthouse.pdb", pdb("Lighthouse_Log", b"TEXtREAd", palmdoc()))
    write("truncated.mobi", book[: len(book) // 3])


if __name__ == "__main__":
    main()
