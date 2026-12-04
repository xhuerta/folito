import Foundation

/// Removes the markup Kobo adds to a KEPUB (#162) from the event stream before the text is extracted:
/// `<span class="koboSpan" id="kobo.N.M">` around every sentence and the `book-columns` / `book-inner` `div`s
/// around the body content. Their content is kept; the elements disappear, so element paths, sibling indices,
/// ids and text offsets are those of the original EPUB, and a word split by a span reads as one word.
final class KoboMarkupFilter<Inner: XMLEventHandler>: XMLEventHandler {
    let inner: Inner
    /// One entry per open element: true when it was dropped (its end tag is dropped too).
    private var dropped: [Bool] = []

    init(_ inner: Inner) { self.inner = inner }

    static func isKoboMarkup(_ name: String, attributes: [String: String]) -> Bool {
        let classes = (attributes["class"] ?? "").lowercased().split(separator: " ")
        let id = (attributes["id"] ?? "").lowercased()
        switch name {
        case "span":
            return classes.contains("kobospan") || id.hasPrefix("kobo.")
        case "div":
            return id == "book-columns" || id == "book-inner"
                || classes.contains("book-columns") || classes.contains("book-inner")
        default:
            return false
        }
    }

    func startElement(_ name: String, attributes: [String: String]) {
        let drop = Self.isKoboMarkup(name, attributes: attributes)
        dropped.append(drop)
        if !drop { inner.startElement(name, attributes: attributes) }
    }

    func endElement(_ name: String) {
        // The readers report balanced events (the lenient one closes what it opened), so the stack matches.
        let drop = dropped.popLast() ?? false
        if !drop { inner.endElement(name) }
    }

    func characters(_ text: String) { inner.characters(text) }
}
