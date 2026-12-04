#!/usr/bin/env python3
"""Generate tiny, deterministic EPUB fixtures for the ReaderCore EPUB tests.

Usage: scripts/make_fixtures.py [output_dir]
Default output: Packages/ReaderCore/Tests/Fixtures
"""
import os
import struct
import sys
import zipfile
import zlib

CONTAINER = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""

XHTML_HEAD = ('<?xml version="1.0" encoding="utf-8"?>\n'
              '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">\n'
              '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
              '<head><title>t</title><style>p { color: red }</style></head>')


def xhtml(body):
    return XHTML_HEAD + "<body>" + body + "</body></html>"


def opf(title, creators, lang, identifiers, manifest, spine, version="2.0", toc="ncx"):
    ids = "".join(
        '<dc:identifier id="id%d"%s>%s</dc:identifier>' % (
            i, (' opf:scheme="%s"' % s) if s else "", v)
        for i, (s, v) in enumerate(identifiers))
    cr = "".join('<dc:creator opf:role="aut">%s</dc:creator>' % c for c in creators)
    items = "".join(
        '<item id="%s" href="%s" media-type="%s"%s/>' % (i, h, m, (' properties="%s"' % p) if p else "")
        for (i, h, m, p) in manifest)
    refs = "".join('<itemref idref="%s"%s/>' % (r, ' linear="no"' if not lin else "") for (r, lin) in spine)
    toc_attr = (' toc="%s"' % toc) if toc else ""
    return ('<?xml version="1.0" encoding="UTF-8"?>\n'
            '<package xmlns="http://www.idpf.org/2007/opf" version="%s" unique-identifier="id0">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">'
            '<dc:title>%s</dc:title>%s<dc:language>%s</dc:language>%s</metadata>'
            '<manifest>%s</manifest><spine%s>%s</spine></package>') % (
        version, title, cr, lang, ids, items, toc_attr, refs)


def ncx(points):
    pts = "".join(
        '<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/></navPoint>'
        % (i, i + 1, t, s) for i, (t, s) in enumerate(points))
    return ('<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
            '<head/><docTitle><text>x</text></docTitle><navMap>%s</navMap></ncx>' % pts)


def nav(points):
    lis = "".join('<li><a href="%s">%s</a></li>' % (s, t) for t, s in points)
    return xhtml('<nav epub:type="toc"><ol>%s</ol></nav>'
                 '<nav epub:type="landmarks"><ol><li><a href="c1.xhtml">Landmark</a></li></ol></nav>' % lis)


def write_epub(path, files, raw_container=None):
    info_date = (2020, 1, 1, 0, 0, 0)
    with zipfile.ZipFile(path, "w") as z:
        zi = zipfile.ZipInfo("mimetype", info_date)
        z.writestr(zi, "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        zi = zipfile.ZipInfo("META-INF/container.xml", info_date)
        z.writestr(zi, raw_container or CONTAINER, compress_type=zipfile.ZIP_DEFLATED)
        for name, data in files.items():
            zi = zipfile.ZipInfo(name, info_date)
            if isinstance(data, str):
                data = data.encode("utf-8")
            z.writestr(zi, data, compress_type=zipfile.ZIP_DEFLATED)


XH = "application/xhtml+xml"


def build(out):
    # 1. simple (EPUB2 + NCX)
    write_epub(os.path.join(out, "simple.epub"), {
        "OEBPS/content.opf": opf("Simple Book", ["Jane Author", "John Coauthor"], "en",
                                 [("UUID", "urn:uuid:1234"), ("ISBN", "9781234567890")],
                                 [("ncx", "toc.ncx", "application/x-dtbncx+xml", None), ("c1", "c1.xhtml", XH, None)],
                                 [("c1", True)]),
        "OEBPS/toc.ncx": ncx([("Chapter One", "c1.xhtml")]),
        "OEBPS/c1.xhtml": xhtml("<h1>Chapter One</h1>\n<p>Hello,   world.\n  Second line.</p>\n<p>Another paragraph.</p>"),
    })
    # 2. nested divs / mixed content / blockquote / list
    write_epub(os.path.join(out, "nested.epub"), {
        "OEBPS/content.opf": opf("Nested", ["N"], "en", [(None, "nested-1")],
                                 [("c1", "c1.xhtml", XH, None)], [("c1", True)], toc=None),
        "OEBPS/c1.xhtml": xhtml(
            "<div class=\"a\"><div class=\"b\"><p>Inner one</p><p>Inner two</p></div>"
            "Tail text<div>Deep <span>span <em>em</em></span> text</div></div>"
            "<blockquote><p>Quoted</p></blockquote><ul><li>Item A</li><li>Item <b>B</b></li></ul>"
            "<div><img src=\"x.png\"/></div><p>   </p><h2>Sub</h2>"),
    })
    # 3. inline styles
    write_epub(os.path.join(out, "inline.epub"), {
        "OEBPS/content.opf": opf("Inline", ["I"], "en", [(None, "inline-1")],
                                 [("c1", "c1.xhtml", XH, None)], [("c1", True)], toc=None),
        "OEBPS/c1.xhtml": xhtml(
            "<p>Plain <b>bold</b> and <i>italic</i> and <strong><em>both</em></strong> end.</p>"
            "<p><b>All bold</b></p><p>a<b>b</b><b>c</b>d</p>"),
    })
    # 4. multi spine: linear=no item, svg cover item, EPUB3 nav
    write_epub(os.path.join(out, "multispine.epub"), {
        "OEBPS/content.opf": opf("Multi", ["M"], "fr", [(None, "multi-1")],
                                 [("nav", "nav.xhtml", XH, "nav"),
                                  ("cover", "cover.svg", "image/svg+xml", None),
                                  ("c1", "text/c1.xhtml", XH, None),
                                  ("c2", "text/c2.xhtml", XH, None),
                                  ("c3", "text/c3.xhtml", XH, None)],
                                 [("cover", True), ("c1", True), ("c2", False), ("c3", True)],
                                 version="3.0", toc=None),
        "OEBPS/nav.xhtml": nav([("Un", "text/c1.xhtml"), ("Deux", "text/c2.xhtml#s1"), ("Trois", "text/c3.xhtml")]),
        "OEBPS/cover.svg": "<svg xmlns=\"http://www.w3.org/2000/svg\"><text>cover</text></svg>",
        "OEBPS/text/c1.xhtml": xhtml("<p>One</p>"),
        "OEBPS/text/c2.xhtml": xhtml("<p>Two</p>"),
        "OEBPS/text/c3.xhtml": xhtml("<p>Three</p>"),
    })
    # 5. entities + not well-formed XHTML
    write_epub(os.path.join(out, "entities.epub"), {
        "OEBPS/content.opf": opf("Entities &amp; More", ["E"], "en", [(None, "ent-1")],
                                 [("c1", "c1.xhtml", XH, None), ("c2", "c2.xhtml", XH, None)],
                                 [("c1", True), ("c2", True)], toc=None),
        "OEBPS/c1.xhtml": xhtml("<p>A&nbsp;B &copy; &eacute;t&eacute; &mdash; &#8212; &#x41; &amp; &lt;ok&gt;</p>"),
        "OEBPS/c2.xhtml": ("<html><body><p>Unclosed <br>break &unknown; AT&T"
                           "<p>Second <b>bold</p><p>Third</body></html>"),
    })
    # 6. unicode
    write_epub(os.path.join(out, "unicode.epub"), {
        "OEBPS/content.opf": opf("日本語の本", ["山田 太郎"], "ja", [(None, "uni-1")],
                                 [("c1", "c1.xhtml", XH, None)], [("c1", True)], toc=None),
        "OEBPS/c1.xhtml": xhtml("<p>日本語のテキスト。</p><p>Emoji \U0001F600 and é combining.</p>"),
    })


def build_toc(out):
    """Table-of-contents fixtures (several chapters per file, group headings, NCX-only, odd hrefs)."""
    # Parts with several chapters per file: fragments on headings, a wrapper div, an inline span mid-paragraph,
    # an empty <a id>, <a name>, an id inside svg, an image-only paragraph and a missing id. The nav has a
    # <span> group heading, an <a> labelled only by @title, a hidden sub-list, landmarks and a page-list;
    # the stale NCX disagrees and must lose.
    toc_nav = xhtml(
        '<nav epub:type="toc"><h1>Contents</h1><ol>'
        '<li><a href="part1.xhtml#p1">Part One</a><ol hidden="">'
        '<li><a href="part1.xhtml#c1">Chapter 1</a></li>'
        '<li><a href="part1.xhtml#c2">Chapter 2</a></li>'
        '<li><a href="part1.xhtml#c3">Chapter 3</a></li></ol></li>'
        '<li><span>Part Two</span><ol>'
        '<li><a href="part2.xhtml#c4">Chapter 4</a></li>'
        '<li><a href="part2.xhtml#c5">Chapter 5</a></li>'
        '<li><a href="part2.xhtml#c6" title="Chapter 6"></a></li></ol></li>'
        '<li><a href="part3.xhtml#fig">Figure</a></li>'
        '<li><a href="part3.xhtml#img">Image</a></li>'
        '<li><a href="part3.xhtml#missing">Missing</a></li>'
        '<li><a href="https://example.com/">External</a></li>'
        '</ol></nav>'
        '<nav epub:type="landmarks" hidden=""><ol><li><a epub:type="bodymatter" href="part1.xhtml">Start</a></li></ol></nav>'
        '<nav epub:type="page-list" hidden=""><ol><li><a href="part1.xhtml#c2">2</a></li></ol></nav>')
    write_epub(os.path.join(out, "toc_parts.epub"), {
        "OEBPS/content.opf": opf("Parts", ["P"], "en", [(None, "toc-parts-1")],
                                 [("nav", "nav.xhtml", XH, "nav"), ("ncx", "toc.ncx", "application/x-dtbncx+xml", None),
                                  ("p1", "part1.xhtml", XH, None), ("p2", "part2.xhtml", XH, None),
                                  ("p3", "part3.xhtml", XH, None)],
                                 [("p1", True), ("p2", True), ("p3", True)], version="3.0"),
        "OEBPS/nav.xhtml": toc_nav,
        "OEBPS/toc.ncx": ncx([("Stale One", "part1.xhtml"), ("Stale Two", "part2.xhtml")]),
        "OEBPS/part1.xhtml": xhtml(
            '<h1 id="p1">Part One</h1><h2 id="c1">Chapter 1</h2><p>Body one.</p>'
            '<h2 id="c2">Chapter 2</h2><p>Body two.</p>'
            '<div id="c3" class="chapter"><h2>Chapter 3</h2><p>Body three.</p></div>'),
        "OEBPS/part2.xhtml": xhtml(
            '<h1>Part Two</h1><p>Intro text. <span id="c4"></span>Chapter four starts here.</p>'
            '<p>Four body.</p><a id="c5"></a><h2>Chapter 5</h2><p>Five body.</p>'
            '<p><a name="c6"></a>Chapter six text.</p>'),
        "OEBPS/part3.xhtml": xhtml(
            '<p>Before figure.</p><svg xmlns="http://www.w3.org/2000/svg"><g id="fig"><text>x</text></g></svg>'
            '<p>After figure.</p><p id="img"><img src="x.png" alt=""/></p><p>After image.</p>'),
    })
    # EPUB 2, NCX only: nesting, wrong/duplicate playOrder, an empty label, percent-encoded hrefs and ids,
    # a textless spine item, a chapter split over two files, a non-spine and a missing target, and an
    # out-of-order duplicate.
    points = [
        (0, 3, "Book One", "Text/Chapter%201.xhtml"),
        (1, 1, "Chapter One", "Text/Chapter%201.xhtml#c1"),
        (1, 1, "", "Text/Chapter%201.xhtml#c2"),
        (0, 7, "Book Two", "Text/blank.xhtml"),
        (1, 2, "Été", "Text/%C3%A9t%C3%A9.xhtml#%C3%A9t%C3%A9"),
        (1, 4, "Split", "Text/ch5_split_000.xhtml"),
        (0, 5, "Notes", "Text/notes.xhtml"),
        (0, 6, "Missing", "Text/missing.xhtml"),
        (0, 2, "Again", "Text/Chapter%201.xhtml#c1"),
    ]
    xml, depth = "", -1
    for i, (d, order, label, src) in enumerate(points):
        if d <= depth:
            xml += "</navPoint>" * (depth - d + 1)
        xml += ('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/>'
                % (i, order, label, src))
        depth = d
    xml += "</navPoint>" * (depth + 1)
    write_epub(os.path.join(out, "toc_ncx.epub"), {
        "OEBPS/content.opf": opf("NCX Only", ["N"], "en", [(None, "toc-ncx-1")],
                                 [("ncx", "toc.ncx", "application/x-dtbncx+xml", None),
                                  ("a", "Text/Chapter%201.xhtml", XH, None), ("b", "Text/blank.xhtml", XH, None),
                                  ("e", "Text/%C3%A9t%C3%A9.xhtml", XH, None),
                                  ("s0", "Text/ch5_split_000.xhtml", XH, None), ("s1", "Text/ch5_split_001.xhtml", XH, None),
                                  ("notes", "Text/notes.xhtml", XH, None)],
                                 [("a", True), ("b", True), ("e", True), ("s0", True), ("s1", True)]),
        "OEBPS/toc.ncx": ('<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
                          '<head/><docTitle><text>x</text></docTitle><navMap>%s</navMap>'
                          '<pageList><pageTarget id="pg1" type="normal" value="1"><navLabel><text>1</text></navLabel>'
                          '<content src="Text/Chapter%%201.xhtml"/></pageTarget></pageList></ncx>' % xml),
        "OEBPS/Text/Chapter 1.xhtml": xhtml(
            '<section id="c1"><h2>First Heading</h2><p>One.</p></section><h2 id="c2">Second Heading</h2><p>Two.</p>'),
        "OEBPS/Text/blank.xhtml": xhtml('<div><img src="x.png" alt=""/></div>'),
        "OEBPS/Text/été.xhtml": xhtml('<p>Intro.</p><h2 id="été">Été</h2><p>Summer.</p>'),
        "OEBPS/Text/ch5_split_000.xhtml": xhtml('<h2>Split</h2><p>First half.</p>'),
        "OEBPS/Text/ch5_split_001.xhtml": xhtml('<p>Second half.</p>'),
        "OEBPS/Text/notes.xhtml": xhtml('<p>A note.</p>'),
    })
    # No nav, no NCX: the TOC falls back to h1-h3 headings (h1 then h3 still nests one level deep).
    write_epub(os.path.join(out, "toc_none.epub"), {
        "OEBPS/content.opf": opf("No TOC", ["X"], "en", [(None, "toc-none-1")],
                                 [("c1", "c1.xhtml", XH, None), ("c2", "c2.xhtml", XH, None)],
                                 [("c1", True), ("c2", True)], toc=None),
        "OEBPS/c1.xhtml": xhtml('<h1>Alpha</h1><p>a</p><h3>Alpha sub</h3><p>b</p><h4>Too deep</h4><p>c</p>'),
        "OEBPS/c2.xhtml": xhtml('<h2>Beta</h2><p>d</p>'),
    })


def tiny_png(w=2, h=3, rgb=(0x3D, 0x5A, 0x80)):
    """A valid w x h solid-colour PNG, built without third-party modules."""
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


# Not decodable; the parser never decodes images, it only finds them.
FAKE_JPEG = b"\xff\xd8\xff\xe0fixture-jpeg\xff\xd9"
FAKE_GIF = b"GIF89a-fixture"

OPF_NS = ('<?xml version="1.0" encoding="UTF-8"?>\n'
          '<package xmlns="http://www.idpf.org/2007/opf" version="%s" unique-identifier="id0">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">')


def build_covers(out):
    # EPUB 3: cover-image property, belongs-to-collection series, refined roles, escaped-HTML description.
    write_epub(os.path.join(out, "cover_epub3.epub"), {
        "OEBPS/content.opf": (OPF_NS % "3.0") +
        '<dc:identifier id="id0">urn:uuid:5e1a0000-0000-0000-0000-000000000001</dc:identifier>'
        '<dc:identifier id="isbn">urn:isbn:978-0-441-17271-9</dc:identifier>'
        '<dc:title>Dune Messiah</dc:title>'
        '<dc:creator id="c1">Frank Herbert</dc:creator>'
        '<meta refines="#c1" property="role" scheme="marc:relators">aut</meta>'
        '<meta refines="#c1" property="file-as">Herbert, Frank</meta>'
        '<dc:creator id="c2">Some Illustrator</dc:creator>'
        '<meta refines="#c2" property="role" scheme="marc:relators">ill</meta>'
        '<dc:description>&lt;p&gt;The &lt;b&gt;second&lt;/b&gt; book.&lt;/p&gt;&lt;p&gt;Paul rules &amp;amp; doubts.&lt;/p&gt;</dc:description>'
        '<dc:publisher>Ace</dc:publisher>'
        '<dc:date>1969-10-15</dc:date>'
        '<dc:language>en</dc:language>'
        '<dc:subject>Science fiction</dc:subject><dc:subject>Dune (Imaginary place)</dc:subject>'
        '<dc:subject>Science fiction</dc:subject>'
        '<meta property="belongs-to-collection" id="s1">Dune</meta>'
        '<meta refines="#s1" property="collection-type">series</meta>'
        '<meta refines="#s1" property="group-position">2</meta>'
        '<meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>'
        '</metadata><manifest>'
        '<item id="img" href="images/cover.png" media-type="image/png" properties="cover-image"/>'
        '<item id="c1x" href="c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="c1x"/></spine></package>',
        "OEBPS/images/cover.png": tiny_png(),
        "OEBPS/c1.xhtml": xhtml("<p>Text.</p>"),
    })
    # EPUB 2: <meta name="cover">, calibre series, opf:role/opf:file-as, plain description, ISBN-10 scheme.
    write_epub(os.path.join(out, "cover_meta.epub"), {
        "OEBPS/content.opf": (OPF_NS % "2.0") +
        '<dc:identifier id="id0" opf:scheme="calibre">c0ffee</dc:identifier>'
        '<dc:identifier opf:scheme="ISBN">0-306-40615-2</dc:identifier>'
        '<dc:title>Second Tale</dc:title>'
        '<dc:creator opf:role="aut" opf:file-as="Writer, Ann">Ann Writer</dc:creator>'
        '<dc:creator opf:role="edt">Ed Itor</dc:creator>'
        '<dc:creator opf:role="aut">Bo Coauthor</dc:creator>'
        '<dc:description>First paragraph.\n\nSecond   paragraph.</dc:description>'
        '<dc:date opf:event="modification">2020-02-02</dc:date>'
        '<dc:date opf:event="publication">2003</dc:date>'
        '<dc:language>es</dc:language>'
        '<meta name="calibre:series" content="The Tales"/>'
        '<meta name="calibre:series_index" content="2.5"/>'
        '<meta name="cover" content="cov"/>'
        '</metadata><manifest>'
        '<item id="cov" href="cover.jpg" media-type="image/jpeg"/>'
        '<item id="c1x" href="c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="c1x"/></spine></package>',
        "OEBPS/cover.jpg": FAKE_JPEG,
        "OEBPS/c1.xhtml": xhtml("<p>Text.</p>"),
    })
    # Guide reference to a cover page holding an <img>; no other cover markers.
    write_epub(os.path.join(out, "cover_guide.epub"), {
        "OEBPS/content.opf": (OPF_NS % "2.0") +
        '<dc:identifier id="id0">guide-1</dc:identifier><dc:title>Guided</dc:title>'
        '<dc:creator>No Role</dc:creator><dc:language>en</dc:language>'
        '</metadata><manifest>'
        '<item id="cp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="ci" href="images/c.gif" media-type="image/gif"/>'
        '<item id="c1x" href="text/c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="c1x"/></spine>'
        '<guide><reference type="cover" title="Cover" href="text/cover.xhtml"/></guide></package>',
        "OEBPS/text/cover.xhtml": xhtml('<div><img src="../images/c.gif" alt="cover"/></div>'),
        "OEBPS/images/c.gif": FAKE_GIF,
        "OEBPS/text/c1.xhtml": xhtml("<p>Text.</p>"),
    })
    # Only the first spine item points at the cover, through an SVG <image xlink:href>.
    write_epub(os.path.join(out, "cover_spine.epub"), {
        "OEBPS/content.opf": (OPF_NS % "2.0") +
        '<dc:identifier id="id0">spine-1</dc:identifier><dc:title>Spined</dc:title>'
        '<dc:language>en</dc:language>'
        '</metadata><manifest>'
        '<item id="t" href="titlepage.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="ci" href="img/c.jpeg" media-type="image/jpeg"/>'
        '<item id="c1x" href="c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="t"/><itemref idref="c1x"/></spine></package>',
        "OEBPS/titlepage.xhtml": xhtml('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
                                       'viewBox="0 0 2 3"><image width="2" height="3" xlink:href="img/c.jpeg"/></svg>'),
        "OEBPS/img/c.jpeg": FAKE_JPEG,
        "OEBPS/c1.xhtml": xhtml("<p>Text.</p>"),
    })


def build_illustrated(out):
    """Images in the text (#71): kept pictures, decoration, the repeated cover, SVG and damaged files."""
    write_epub(os.path.join(out, "illustrated.epub"), {
        "OEBPS/content.opf": (OPF_NS % "3.0") +
        '<dc:identifier id="id0">illustrated-1</dc:identifier><dc:title>Illustrated</dc:title>'
        '<dc:language>en</dc:language><meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>'
        '</metadata><manifest>'
        '<item id="cov" href="images/cover.png" media-type="image/png" properties="cover-image"/>'
        '<item id="cp" href="text/cover.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="c2" href="text/c2.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="amb" href="images/ambigram.png" media-type="image/png"/>'
        '<item id="orn" href="images/fleuron.png" media-type="image/png"/>'
        '<item id="rule" href="images/rule.png" media-type="image/png"/>'
        '<item id="note" href="images/note.png" media-type="image/png"/>'
        '<item id="ban" href="images/banner.png" media-type="image/png"/>'
        '<item id="svg" href="images/diagram.svg" media-type="image/svg+xml"/>'
        '<item id="bad" href="images/broken.jpg" media-type="image/jpeg"/>'
        '<item id="plate" href="images/plate.png" media-type="image/png"/>'
        '</manifest><spine><itemref idref="cp"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>',
        "OEBPS/text/cover.xhtml": xhtml('<div><img src="../images/cover.png" alt="Cover"/></div>'),
        "OEBPS/text/c1.xhtml": xhtml(
            '<h1>Chapter One</h1>'
            '<p>Before the picture.</p>'
            '<div id="fig1"><img src="../images/ambigram.png" alt="The word  Earth,\n drawn as an ambigram"/></div>'
            '<p><img src="../images/fleuron.png" alt="*"/></p>'
            '<div><img src="../images/rule.png" alt="rule"/></div>'
            '<p>A note in his hand: <img src="../images/note.png"/> as written.</p>'
            '<p><img src="../images/banner.png" alt=""/></p>'
            '<p><a href="c2.xhtml"><img src="../images/banner.png" alt=""/></a></p>'
            '<p><img src="../images/diagram.svg" alt="A diagram of the four elements"/></p>'
            '<p><img src="../images/broken.jpg" alt="A damaged picture"/></p>'
            '<p><img src="../images/cover.png" alt="Cover again"/></p>'
            '<p><img src="../images/missing.png"/></p>'
            '<p><img src="../images/ambigram.png" role="presentation"/></p>'
            '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 300 400">'
            '<image width="300" height="400" xlink:href="../images/plate.png"/></svg>'
            '<p>After the pictures.</p>'),
        "OEBPS/text/c2.xhtml": xhtml('<p>Second chapter.</p>'),
        "OEBPS/images/cover.png": tiny_png(300, 450, (0x80, 0x20, 0x20)),
        "OEBPS/images/ambigram.png": tiny_png(400, 300),
        "OEBPS/images/fleuron.png": tiny_png(32, 32),
        "OEBPS/images/rule.png": tiny_png(600, 8),
        "OEBPS/images/note.png": tiny_png(500, 200, (0xF0, 0xE0, 0xC0)),
        "OEBPS/images/banner.png": tiny_png(200, 150),
        "OEBPS/images/diagram.svg": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle r="4" cx="5" cy="5"/></svg>',
        "OEBPS/images/broken.jpg": FAKE_JPEG,
        "OEBPS/images/plate.png": tiny_png(300, 400, (0x20, 0x40, 0x20)),
    })


# --- Other formats (#162): KEPUB, DRM, TXT, TXTZ and files Folito refuses. Written to Fixtures/Formats. ---

def write_zip(path, files, stored=()):
    info_date = (2020, 1, 1, 0, 0, 0)
    with zipfile.ZipFile(path, "w") as z:
        for name, data in files.items():
            zi = zipfile.ZipInfo(name, info_date)
            if isinstance(data, str):
                data = data.encode("utf-8")
            z.writestr(zi, data, compress_type=zipfile.ZIP_STORED if name in stored else zipfile.ZIP_DEFLATED)


def wrap(text, width=70):
    import textwrap
    return textwrap.fill(" ".join(text.split()), width=width)


BOOK_CHAPTERS = [
    ("c1", "One", "<h1>One</h1><p>The harbour was <em>quiet</em> that morning.</p><p>Gulls waited on the wall.</p>"),
    ("c2", "Two", '<h1>Two</h1><p>Rain came in from the west.</p><h2 id="s2">The Storm</h2><p>The boats pulled at their ropes.</p>'),
]


def kobo(body):
    """kepubify-style markup: each sentence of a block in a koboSpan, the body in book-columns / book-inner divs.
    "Gulls" is split across two spans, as Kobo does at inline tags, to check that a word stays one word."""
    import re
    counter = [0]

    def block(m):
        counter[0] += 1
        tag, attrs, inner = m.group(1), m.group(2), m.group(3)
        if inner.startswith("Gulls"):
            sentences = ["Gu", inner[2:]]
        else:
            sentences = re.split(r"(?<=\.) ", inner)
        spans = "".join('<span class="koboSpan" id="kobo.%d.%d">%s%s</span>' % (
            counter[0], k, text, " " if k < len(sentences) and not text.endswith("Gu") else "")
            for k, text in enumerate(sentences, 1))
        return "<%s%s>%s</%s>" % (tag, attrs, spans, tag)

    body = re.sub(r'<(p|h1|h2)((?: id="[^"]+")?)>(.*?)</\1>', block, body)
    return '<div id="book-columns"><div id="book-inner">%s</div></div>' % body


def build_formats(root):
    out = os.path.join(root, "Formats")
    os.makedirs(out, exist_ok=True)

    def book_files(kepub):
        files = {
            "OEBPS/content.opf": opf("Harbour", ["Ada Example"], "en", [(None, "harbour-1")],
                                     [("nav", "nav.xhtml", XH, "nav")] + [(c, c + ".xhtml", XH, None) for c, _, _ in BOOK_CHAPTERS],
                                     [(c, True) for c, _, _ in BOOK_CHAPTERS], version="3.0", toc=None),
            "OEBPS/nav.xhtml": nav([("One", "c1.xhtml"), ("Two", "c2.xhtml"), ("The Storm", "c2.xhtml#s2")]),
        }
        for c, _, body in BOOK_CHAPTERS:
            files["OEBPS/%s.xhtml" % c] = xhtml(kobo(body) if kepub else body)
        return files

    write_epub(os.path.join(out, "book.epub"), book_files(False))
    write_epub(os.path.join(out, "book.kepub.epub"), book_files(True))

    # DRM: encrypted content (Adobe ADEPT style), a rights file, and font obfuscation only (not DRM).
    enc = ('<?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" '
           'xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod '
           'Algorithm="%s"/><enc:CipherData><enc:CipherReference URI="%s"/></enc:CipherData></enc:EncryptedData></encryption>')
    drm = book_files(False)
    drm["META-INF/encryption.xml"] = enc % ("http://www.w3.org/2001/04/xmlenc#aes128-cbc", "OEBPS/c1.xhtml")
    write_epub(os.path.join(out, "drm.epub"), drm)
    adept = book_files(False)
    adept["META-INF/rights.xml"] = '<?xml version="1.0"?><adept:rights xmlns:adept="http://ns.adobe.com/adept"/>'
    write_epub(os.path.join(out, "adept.epub"), adept)
    fonts = book_files(False)
    fonts["META-INF/encryption.xml"] = enc % ("http://www.idpf.org/2008/embedding", "OEBPS/fonts/a.otf")
    write_epub(os.path.join(out, "fonts.epub"), fonts)

    # TXT, hard-wrapped at 70 columns with a contents list and "CHAPTER I." + title lines.
    paras = {
        "I": ["The harbour was quiet that morning, and the boats lay still on water the colour of slate. "
              "Old Tomas walked the length of the wall twice before he sat down on the iron bollard by the steps.",
              "Nobody came. The gulls waited with him, patient as clerks, and the tide turned without a sound."],
        "II": ["By noon the wind had moved into the west. It pushed the rain ahead of it in grey curtains that "
               "hid the lighthouse and then the far end of the wall and then the steps themselves.",
               "The boats pulled at their ropes like dogs that have heard their names called from very far away."],
        "III": ["In the evening the sky cleared from the edges inwards. Tomas counted the boats and found them all, "
                "which was more than he had expected and less than he had hoped, since one of them was his brother's."],
    }
    titles = {"I": "THE BOAT", "II": "THE STORM", "III": "THE RETURN"}
    lines = ["This text was written for the Folito tests, laid out like a Project Gutenberg text.", "",
             "Title: The Small Harbour", "Author: Ada Example", "", "*** START OF THE TEXT ***", "", "", "CONTENTS", ""]
    for n in paras:
        lines.append("    CHAPTER %s.     %s" % (n, titles[n].title()))
    lines += ["", ""]
    for n, ps in paras.items():
        lines += ["CHAPTER %s." % n, titles[n], ""]
        for p in ps:
            lines += [wrap(p), ""]
        lines.append("")
    with open(os.path.join(out, "harbour-hardwrapped.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))

    def simple_text(headings, paragraphs):
        parts = []
        for h, ps in zip(headings, paragraphs):
            parts += [h, ""] + [x + "\n" for x in ps]
        return "\n".join(parts)

    es = simple_text(["Capítulo 1", "Capítulo 2"],
                     [["“Buenos días”, dijo la señora — y se marchó.", "El niño miró el mar desde la ventana."],
                      ["Por la tarde llovió sobre el puerto.", "Nadie salió a pescar aquel día."]])
    with open(os.path.join(out, "capitulos-cp1252-crlf.txt"), "wb") as f:
        f.write(es.replace("\n", "\r\n").encode("cp1252"))
    fr = simple_text(["Chapitre premier", "Chapitre II"],
                     [["Le garçon était déjà là, près de la fenêtre.", "Il pensait à sa sœur."],
                      ["À midi, la pluie tomba sur le port.", "Personne ne sortit ce jour-là."]])
    with open(os.path.join(out, "chapitres-latin1.txt"), "wb") as f:
        f.write(fr.replace("œ", "oe").encode("latin-1"))
    with open(os.path.join(out, "chapitres-utf16le.txt"), "wb") as f:
        f.write(b"\xff\xfe" + fr.encode("utf-16-le"))
    de = simple_text(["Kapitel 1", "Kapitel 2"],
                     [["Die Straße war leer und still.", "Über dem Hafen kreisten Möwen."],
                      ["Am Abend kam der Regen.", "Niemand fuhr hinaus."]])
    with open(os.path.join(out, "kapitel-utf16be.txt"), "wb") as f:
        f.write(b"\xfe\xff" + de.encode("utf-16-be"))
    it = simple_text(["Capitolo 1", "Capitolo 2"],
                     [["La città dormiva ancora.", "Il mare era calmo."], ["Più tardi arrivò la pioggia.", "Nessuno uscì."]])
    with open(os.path.join(out, "capitolo-utf16le-nobom.txt"), "wb") as f:
        f.write(it.encode("utf-16-le"))
    with open(os.path.join(out, "chapter-utf8bom.txt"), "wb") as f:
        f.write(b"\xef\xbb\xbf" + simple_text(["Chapter 1", "Chapter 2"],
                                               [["First words."], ["Second words."]]).encode("utf-8"))
    zh = simple_text(["第一章 港口", "第二章 风暴"], [["港口很安静。", "海鸥在墙上等待。"], ["下午下起了雨。", "没有人出海。"]])
    with open(os.path.join(out, "zh-chapters.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write(zh)
    ja = simple_text(["第1章", "第2章"], [["港は静かだった。", "カモメが待っていた。"], ["午後、雨が降った。", "誰も海に出なかった。"]])
    with open(os.path.join(out, "ja-chapters.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write(ja)
    roman = simple_text(["I", "II", "III"], [["The first part begins here."], ["The second part."], ["The third part ends it."]])
    with open(os.path.join(out, "roman.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("A short preface before any heading.\n\n" + roman)
    caps = simple_text(["THE FIRST MORNING", "A LETTER ARRIVES", "THE LAST EVENING"],
                       [["It was early.", "The house was cold.", "Someone knocked."],
                        ["The letter was short.", "It was not signed.", "She read it twice."],
                        ["They sat outside.", "Nobody spoke.", "The lamps came on."]])
    with open(os.path.join(out, "caps.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write(caps)
    with open(os.path.join(out, "no-headings.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("Just a note.\n\nWith two paragraphs, and no heading at all.\n")
    with open(os.path.join(out, "empty.txt"), "wb") as f:
        pass
    with open(os.path.join(out, "blank.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("   \n\n\t\n   \n")

    # TXTZ: calibre layout (index.txt + metadata.opf + cover), one without metadata, one truncated.
    meta = ('<?xml version="1.0" encoding="utf-8"?>\n<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
            'unique-identifier="uuid_id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/" '
            'xmlns:opf="http://www.idpf.org/2007/opf"><dc:title>The Lighthouse Keeper</dc:title>'
            '<dc:creator opf:role="aut" opf:file-as="Example, Ada">Ada Example</dc:creator>'
            '<dc:description>&lt;p&gt;A short book about a lighthouse.&lt;/p&gt;</dc:description>'
            '<dc:language>en</dc:language><dc:identifier id="uuid_id" opf:scheme="uuid">a1b2</dc:identifier>'
            '<meta name="calibre:series" content="Coast"/><meta name="calibre:series_index" content="2"/>'
            '</metadata><guide><reference type="cover" href="cover.png" title="Cover"/></guide></package>')
    keeper = simple_text(["Chapter 1", "Chapter 2"], [["The lamp was lit at dusk."], ["The ships passed safely."]])
    write_zip(os.path.join(out, "keeper.txtz"),
              {"index.txt": keeper, "metadata.opf": meta, "cover.png": tiny_png(60, 90)})
    write_zip(os.path.join(out, "plain.txtz"), {"story.txt": "Once there was a small boat.\n\nIt sailed home.\n"})
    with open(os.path.join(out, "keeper.txtz"), "rb") as f:
        data = f.read()
    with open(os.path.join(out, "truncated.txtz"), "wb") as f:
        f.write(data[: len(data) // 2])

    # Formats Folito refuses, and files that are no book at all.
    with open(os.path.join(out, "scan.pdf"), "wb") as f:
        f.write(b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n")
    mobi = bytearray(b"Harbour".ljust(32, b"\0")) + bytes(28) + b"BOOKMOBI" + bytes(40)
    with open(os.path.join(out, "book.mobi"), "wb") as f:
        f.write(bytes(mobi))
    with open(os.path.join(out, "book.azw3"), "wb") as f:
        f.write(bytes(mobi))
    with open(os.path.join(out, "scan.djvu"), "wb") as f:
        f.write(b"AT&TFORM\0\0\0\x20DJVUINFO" + bytes(24))
    write_zip(os.path.join(out, "comic.cbz"), {"001.png": tiny_png(10, 15), "002.png": tiny_png(10, 15),
                                               "003.png": tiny_png(10, 15)})
    with open(os.path.join(out, "comic.cbr"), "wb") as f:
        f.write(b"Rar!\x1a\x07\x00" + bytes(32))
    with open(os.path.join(out, "book.fb2"), "w", encoding="utf-8", newline="\n") as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
                '<description><title-info><book-title>Harbour</book-title></title-info></description>'
                '<body><section><p>The harbour was quiet.</p></section></body></FictionBook>\n')
    with open(os.path.join(out, "page.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write("<!DOCTYPE html>\n<html><head><title>Harbour</title></head><body><p>The harbour.</p></body></html>\n")
    with open(os.path.join(out, "random.bin"), "wb") as f:
        f.write(bytes((i * 151 + 7) % 256 for i in range(4096)))
    with open(os.path.join(out, "not-a-zip.epub"), "w", encoding="utf-8") as f:
        f.write("This is plain text that only pretends to be an EPUB.\n")


# --- HTML and HTMLZ (#162). Written to Fixtures/HTML; every text is made for the tests. ---

SLOPPY_HTML = """<TITLE>The Tide  Tables</TITLE>
<META NAME="Author" CONTENT="Ada Example">
<STYLE>p { margin: 0 }</STYLE>
<SCRIPT>if (a < b && c) { document.write("<p>not text</p>"); }</SCRIPT>
<NAV><A HREF="#one">One</A> | <A HREF="#two">Two</A></NAV>
<H1 ID="one">Chapter One</H1>
<P>The tide came in&nbsp;slowly, as it always did.<sup><a href="#fn1" id="r1">1</a></sup>
<P>Gulls&mdash;dozens of them&mdash;waited on the <B>harbour</B> wall.<BR>Nobody fed them.
<p><img src="http://example.com/gull.jpg" alt="A gull on the wall"><img src="missing.png" alt="The old map">
<h2 id="two">Chapter Two</h2>
<p>Rain came in from the west &amp; the boats pulled at their ropes.
<p>The keeper lit the lamp at dusk.
<hr>
<p id="fn1"><a href="#r1">1</a>. The tide tables were printed every spring.
"""

CP1252_HTML = ("<!DOCTYPE html>\n<html lang=\"es\"><head>"
               "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1252\">"
               "<title>Mareas</title></head><body>"
               "<h2>Capítulo uno</h2><p>“El café cuesta 2 €”, dijo la niña.</p>"
               "<h2>Capítulo dos</h2><p>La marea subió — despacio.</p></body></html>\n")

H3_HTML = ("<!DOCTYPE html>\n<html><head><title>Notes</title></head><body>"
           "<p>A short preface.</p><h3>First</h3><p>One.</p><h3>Second</h3><p>Two.</p><h4>Aside</h4><p>Three.</p>"
           "</body></html>\n")

NO_HEADINGS_HTML = ("<html><body><p>Once there was a small boat.</p><p>It sailed home.</p>"
                    "<div>The end.</div></body></html>\n")


def build_html(root):
    out = os.path.join(root, "HTML")
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "sloppy.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write(SLOPPY_HTML)
    with open(os.path.join(out, "mareas-cp1252.html"), "wb") as f:
        f.write(CP1252_HTML.encode("cp1252"))
    with open(os.path.join(out, "h3-only.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write(H3_HTML)
    with open(os.path.join(out, "no-headings.htm"), "w", encoding="utf-8", newline="\n") as f:
        f.write(NO_HEADINGS_HTML)
    # HTMLZ, calibre layout: index.html + metadata.opf + cover + a picture in the text.
    meta = ('<?xml version="1.0" encoding="utf-8"?>\n<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
            'unique-identifier="uuid_id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/" '
            'xmlns:opf="http://www.idpf.org/2007/opf"><dc:title>The Lighthouse Keeper</dc:title>'
            '<dc:creator opf:role="aut">Ada Example</dc:creator><dc:language>en</dc:language>'
            '<dc:identifier id="uuid_id" opf:scheme="uuid">c3d4</dc:identifier></metadata>'
            '<guide><reference type="cover" href="cover.png" title="Cover"/></guide></package>')
    index = ('<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">'
             '<title>index</title></head><body>'
             '<h1>Chapter 1</h1><p>The lamp was lit at dusk.</p>'
             '<p><img src="images/lamp.png" alt="The lamp" width="200" height="300"></p>'
             '<h1>Chapter 2</h1><p>The ships passed safely.</p></body></html>')
    write_zip(os.path.join(out, "keeper.htmlz"),
              {"index.html": index, "metadata.opf": meta, "cover.png": tiny_png(60, 90),
               "images/lamp.png": tiny_png(200, 300)})


if __name__ == "__main__":
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "Packages/ReaderCore/Tests/Fixtures")
    os.makedirs(out, exist_ok=True)
    build(out)
    build_covers(out)
    build_toc(out)
    build_illustrated(out)
    build_formats(out)
    build_html(out)
    print("fixtures written to", out)
