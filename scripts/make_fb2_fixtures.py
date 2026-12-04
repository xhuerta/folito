#!/usr/bin/env python3
"""Generate small, deterministic FB2 / FBZ fixtures for the ReaderCore FB2 tests (#162).

Every text is written for the tests. Usage: scripts/make_fb2_fixtures.py [output_dir]
Default output: Packages/ReaderCore/Tests/Fixtures/FB2
"""
import base64
import os
import struct
import sys
import zipfile
import zlib

NS = ('xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" '
      'xmlns:l="http://www.w3.org/1999/xlink"')


def png(w, h, rgb):
    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def binary(id_, data, content_type="image/png"):
    b64 = base64.b64encode(data).decode("ascii")
    lines = "\n".join(b64[i:i + 76] for i in range(0, len(b64), 76))
    return '<binary id="%s" content-type="%s">\n%s\n</binary>' % (id_, content_type, lines)


def fb2(description, bodies, binaries="", encoding="utf-8"):
    return ('<?xml version="1.0" encoding="%s"?>\n<FictionBook %s>\n%s\n%s\n%s\n</FictionBook>\n'
            % (encoding, NS, description, bodies, binaries))


HARBOUR_DESCRIPTION = """<description>
 <title-info>
  <genre>adventure</genre>
  <author><first-name>Ada</first-name><middle-name>Lovelace</middle-name><last-name>Example</last-name></author>
  <author><nickname>Quill</nickname></author>
  <book-title>The Harbour Keeper</book-title>
  <annotation><p>A keeper and a <emphasis>lighthouse</emphasis>.</p><p>Second paragraph.</p></annotation>
  <date value="2019-05-01">2019</date>
  <coverpage><image l:href="#cover.png"/></coverpage>
  <lang>en</lang>
  <translator><first-name>Tom</first-name><last-name>Turner</last-name></translator>
  <sequence name="Harbour Tales" number="2"/>
 </title-info>
 <document-info><author><nickname>maker</nickname></author><id>harbour-keeper-1</id><version>1.0</version></document-info>
 <publish-info><publisher>Example Press</publisher><year>2020</year><isbn>978-0-306-40615-7</isbn></publish-info>
</description>"""

HARBOUR_BODY = """<body>
 <image l:href="#cover.png"/>
 <title><p>The Harbour Keeper</p><p>A Tale</p></title>
 <epigraph><p>The sea remembers.</p><text-author>Old Saying</text-author></epigraph>
 <section>
  <title><p>Part One</p><p>Arrival</p></title>
  <section>
   <title><p>Chapter 1</p></title>
   <p>The harbour was <emphasis>quiet</emphasis> and <strong>cold</strong>.<a l:href="#n1" type="note">[1]</a></p>
   <empty-line/>
   <p>The keeper lit the lamp<a l:href="#n2" type="note">2</a> at dusk.</p>
   <image l:href="#map.png" alt="A map of the harbour"/>
   <subtitle>* * *</subtitle>
   <cite><p>Keep the light burning.</p><text-author>The Log</text-author></cite>
  </section>
  <section>
   <title><p>Chapter 2</p></title>
   <poem>
    <title><p>Night Song</p></title>
    <stanza><v>The waves come in,</v><v>the waves go out,</v></stanza>
    <stanza><v>and the light <emphasis>turns</emphasis> about.</v></stanza>
    <text-author>The Keeper</text-author>
   </poem>
   <section>
    <title><p>The Storm</p></title>
    <p>Rain fell all night.<a l:href="#n1" type="note">[1]</a></p>
    <image l:href="#rule.png"/>
   </section>
  </section>
 </section>
 <section>
  <title><p>Part Two</p></title>
  <p>Morning came.</p>
 </section>
</body>
<body name="notes">
 <title><p>Notes</p></title>
 <section id="n1"><title><p>1</p></title><p>A harbour is a sheltered place for ships.</p></section>
 <section id="n2"><title><p>2</p></title><p>An oil lamp.</p><p>It burned whale oil.</p></section>
</body>"""


def harbour():
    binaries = "\n".join([binary("cover.png", png(120, 180, (0x20, 0x40, 0x80))),
                          binary("map.png", png(64, 48, (0x80, 0x60, 0x20)), content_type="image/jpeg"),
                          binary("rule.png", png(200, 4, (0, 0, 0)))])
    return fb2(HARBOUR_DESCRIPTION, HARBOUR_BODY, binaries)


CYRILLIC = fb2("""<description><title-info>
  <author><first-name>Анна</first-name><last-name>Пример</last-name></author>
  <book-title>Маяк</book-title><lang>ru</lang><sequence name="Морские рассказы" number="1"/>
 </title-info></description>""", """<body>
 <section><title><p>Глава первая</p></title>
  <p>Ночь была тихой.<a l:href="#n1" type="note">1</a> Смотритель зажёг огонь.</p></section>
 <section><title><p>Глава вторая</p></title><p>Утром пришёл корабль.</p></section>
</body>
<body name="notes"><section id="n1"><title><p>1</p></title><p>Примечание о ночи.</p></section></body>""",
                encoding="windows-1251")


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


def write_zip(path, entries):
    with zipfile.ZipFile(path, "w") as z:
        for name, data in entries:
            z.writestr(zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0)), data, compress_type=zipfile.ZIP_DEFLATED)


def build(out):
    os.makedirs(out, exist_ok=True)
    book = harbour().encode("utf-8")
    write(os.path.join(out, "harbour.fb2"), book)
    write_zip(os.path.join(out, "harbour.fbz"), [("harbour.fb2", book)])
    write_zip(os.path.join(out, "harbour.fb2.zip"), [("__MACOSX/._harbour.fb2", b"\0\0"), ("Harbour Keeper.fb2", book)])
    write(os.path.join(out, "truncated.fbz"), open(os.path.join(out, "harbour.fbz"), "rb").read()[:200])

    write(os.path.join(out, "mayak-cp1251.fb2"), CYRILLIC.encode("cp1251"))
    write(os.path.join(out, "mayak-koi8r.fb2"), CYRILLIC.replace("windows-1251", "koi8-r").encode("koi8_r"))
    # Declared UTF-8 but written in Windows-1251 (a common mislabel), and no declaration at all.
    write(os.path.join(out, "mayak-mislabelled.fb2"), CYRILLIC.replace("windows-1251", "utf-8").encode("cp1251"))
    write(os.path.join(out, "mayak-nodecl.fb2"), CYRILLIC.split("\n", 1)[1].encode("utf-8"))

    # No description: the title comes from the file name.
    write(os.path.join(out, "no-description.fb2"),
          fb2("", "<body><section><p>Only text.</p></section></body>").encode("utf-8"))
    # A cover and a picture whose binaries are missing, a note whose target is missing, a non-note link.
    write(os.path.join(out, "missing-binary.fb2"), fb2(
        '<description><title-info><book-title>Gaps</book-title>'
        '<coverpage><image l:href="#nope.jpg"/></coverpage></title-info></description>',
        '<body><section><p>Before.<a l:href="#n9" type="note">9</a></p>'
        '<image l:href="#gone.png" alt="A lost drawing"/><image l:href="#gone2.png"/>'
        '<p>See <a l:href="http://example.com">the site</a>.</p></section></body>').encode("utf-8"))
    # Malformed: an unclosed emphasis, a stray ampersand, and the file cut off mid-section.
    write(os.path.join(out, "malformed.fb2"), (
        '<?xml version="1.0" encoding="utf-8"?>\n<FictionBook %s><description><title-info>'
        '<book-title>Broken &amp; Bent</book-title></title-info></description><body><section>'
        '<title><p>One</p></title><p>Salt & <emphasis>spray</p><p>Second line.</p></section>'
        '<section><title><p>Two</p></title><p>Cut off he' % NS).encode("utf-8"))
    # A description and no text.
    write(os.path.join(out, "no-body.fb2"), fb2(
        "<description><title-info><book-title>Empty</book-title></title-info></description>",
        "<body><section><empty-line/></section></body>").encode("utf-8"))
    # Notes nothing refers to stay readable; unnamed sections; text directly in the body.
    write(os.path.join(out, "loose.fb2"), fb2(
        "<description><title-info><book-title>Loose</book-title></title-info></description>",
        "<body><p>A paragraph outside any section.</p><section><p>Untitled section.</p>"
        "<section><title><p>Inner</p></title><p>Inner text.</p></section></section></body>"
        '<body name="notes"><title><p>Comments</p></title><section id="c1"><p>An unreferenced comment.</p></section></body>'
    ).encode("utf-8"))


if __name__ == "__main__":
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    build(sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "Packages/ReaderCore/Tests/Fixtures/FB2"))
