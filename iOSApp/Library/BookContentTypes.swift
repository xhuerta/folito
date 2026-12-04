import UniformTypeIdentifiers

/// The content types the document pickers offer (#162). They match the document types in project.yml
/// (`CFBundleDocumentTypes` / `UTImportedTypeDeclarations`), so Files and the share sheet offer Folito for the
/// same files. The picker only narrows the choice: `BookImporter` decides by the content, and refuses anything
/// else with a clear message.
enum BookContentTypes {
    static let epub = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") ?? .data
    /// `.kepub` (a `.kepub.epub` is an EPUB already).
    static let kepub = UTType("com.kobo.kepub") ?? UTType(filenameExtension: "kepub") ?? .data
    static let txtz = UTType("com.calibre-ebook.txtz") ?? UTType(filenameExtension: "txtz") ?? .data
    static let fb2 = UTType("org.fictionbook.fb2") ?? UTType(filenameExtension: "fb2") ?? .xml
    static let fbz = UTType("org.fictionbook.fbz") ?? UTType(filenameExtension: "fbz") ?? .data

    /// HTML pages (`.html`, `.htm`, `.xhtml`) and Calibre's zipped HTML.
    static let htmlz = UTType("com.calibre-ebook.htmlz") ?? UTType(filenameExtension: "htmlz") ?? .data
    static let html: [UTType] = [.html, UTType("public.xhtml") ?? .html, htmlz]

    static let importable: [UTType] = [epub, kepub, .plainText, txtz] + html + [fb2, fbz]
}
