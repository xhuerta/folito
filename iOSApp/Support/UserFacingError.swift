import Foundation
import ReaderCore

/// An error as the user sees it: a specific title (what happened) and a message (why, and what to do).
/// Built from the underlying error by pure functions so the wording is unit-tested.
struct UserFacingError: Equatable, Identifiable {
    var id: String { title + "\n" + message }
    let title: String
    let message: String

    // MARK: Library import

    /// The picked/opened file could not be copied into the app (not downloaded, permission revoked...).
    static func fileUnreadable(fileName: String) -> UserFacingError {
        UserFacingError(
            title: String(localized: "Couldn’t Open File", comment: "Alert title: an imported file could not be read"),
            message: String(localized: "Folito couldn’t read “\(fileName)”. If it is stored in iCloud Drive or another cloud service, open it once in the Files app so it is downloaded, then try again.",
                            comment: "Alert message; the placeholder is the file name"))
    }

    /// The document picker itself reported an error.
    static func pickerFailed() -> UserFacingError {
        UserFacingError(
            title: String(localized: "Couldn’t Open File", comment: "Alert title: an imported file could not be read"),
            message: String(localized: "The selected file couldn’t be opened. Try choosing it again.",
                            comment: "Alert message when the system file picker fails"))
    }

    /// Converting the book failed, or its format can't be imported (#162).
    static func importFailed(fileName: String, error: Error) -> UserFacingError {
        let title = String(localized: "Couldn’t Import Book", comment: "Alert title: converting an EPUB failed")
        if let e = error as? BookImportError {
            return UserFacingError(title: title, message: importMessage(e, fileName: fileName))
        }
        if let e = error as? EPUBError {
            switch e {
            case .invalidArchive, .missingContainer, .missingPackageDocument, .malformedXML:
                return UserFacingError(title: title, message: String(
                    localized: "“\(fileName)” isn’t a valid EPUB file or is damaged. Try downloading or exporting the book again.",
                    comment: "Import error; the placeholder is the file name"))
            case .emptySpine:
                return UserFacingError(title: title, message: String(
                    localized: "“\(fileName)” doesn’t contain any readable chapters.",
                    comment: "Import error; the placeholder is the file name"))
            case .missingResource:
                return UserFacingError(title: title, message: String(
                    localized: "“\(fileName)” is incomplete: part of the book is missing from the file. Try downloading it again.",
                    comment: "Import error; the placeholder is the file name"))
            case .entryTooLarge, .archiveTooLarge:
                return UserFacingError(title: title, message: String(
                    localized: "“\(fileName)” is too large to convert for Apple Watch. Try a smaller edition of the book, for example one without images.",
                    comment: "Import error; the placeholder is the file name"))
            case .notImplemented:
                break
            }
        }
        if let e = error as? CocoaError, e.code == .fileWriteOutOfSpace {
            return UserFacingError(title: title, message: String(
                localized: "There isn’t enough free storage on this iPhone. Free up some space and try again.",
                comment: "Import error when the disk is full"))
        }
        return UserFacingError(title: title, message: String(
            localized: "Something went wrong while converting “\(fileName)”. Try again; if it keeps failing, the file may use a format Folito doesn’t support.",
            comment: "Generic import error; the placeholder is the file name"))
    }

    /// Why a file of a format Folito can't import (or a DRM-protected, empty or unknown file) was refused.
    static func importMessage(_ error: BookImportError, fileName: String) -> String {
        switch error {
        case .unsupportedFormat(let format) where format.isFixedLayout:
            return String(localized: "“\(fileName)” is a \(format.displayName) file. Folito can’t import it: its pages have a fixed layout that can’t be reflowed for Apple Watch.",
                          comment: "Import error for PDF, comics and DjVu; the placeholders are the file name and the format (PDF, CBZ/CBR, DjVu)")
        case .unsupportedFormat(let format):
            return formatNotImportable(format.displayName, fileName: fileName)
        case .formatNotImportable(let format):
            return formatNotImportable(format.displayName, fileName: fileName)
        case .drmProtected:
            return String(localized: "“\(fileName)” is protected with DRM, so Folito can’t read it. Only DRM-free books can be imported.",
                          comment: "Import error; the placeholder is the file name")
        case .unrecognizedFormat:
            return String(localized: "“\(fileName)” isn’t a book in a format Folito can read, such as EPUB or plain text.",
                          comment: "Import error for a file that is no known book format; the placeholder is the file name")
        case .emptyFile:
            return String(localized: "“\(fileName)” is empty.", comment: "Import error; the placeholder is the file name")
        case .noText:
            return String(localized: "“\(fileName)” doesn’t contain any readable chapters.",
                          comment: "Import error; the placeholder is the file name")
        case .damagedFile:
            return String(localized: "“\(fileName)” is damaged or incomplete. Try downloading or exporting the book again.",
                          comment: "Import error for an archive (TXTZ, ...) that can't be read; the placeholder is the file name")
        case .fileTooLarge:
            return String(localized: "“\(fileName)” is too large to convert for Apple Watch. Try a smaller edition of the book, for example one without images.",
                          comment: "Import error; the placeholder is the file name")
        }
    }

    private static func formatNotImportable(_ format: String, fileName: String) -> String {
        String(localized: "“\(fileName)” is a \(format) file, a format Folito can’t import yet. Convert it to EPUB, for example with Calibre, and import it again.",
               comment: "Import error for MOBI/AZW and other formats Folito recognizes but doesn't read; the placeholders are the file name and the format (MOBI/AZW, FB2, ...)")
    }

    // MARK: Sync

    /// Message for a failed KOSync request (shown inline in the Sync screen).
    static func syncMessage(for error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .appTransportSecurityRequiresSecureConnection:
                return String(localized: "iOS blocked the unencrypted http:// connection. Use an https:// address, or a local-network address (IP address, .local or a name without dots).",
                              comment: "Sync error")
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return String(localized: "This iPhone is offline. Connect to the internet and try again.", comment: "Sync error")
            case .cannotFindHost, .dnsLookupFailed, .unsupportedURL, .badURL:
                return String(localized: "The server address couldn’t be found. Check the server URL.", comment: "Sync error")
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed:
                return String(localized: "A secure connection to the server couldn’t be made. The server’s certificate isn’t trusted by this iPhone.",
                              comment: "Sync error")
            default:
                break
            }
        }
        if let e = error as? ReadestError { return readestMessage(for: e) }
        guard let e = error as? KOSyncError else {
            return String(localized: "The server couldn’t be reached. Check the server URL and your internet connection, then try again.",
                          comment: "Generic sync error")
        }
        switch e {
        case .unauthorized:
            return String(localized: "The server didn’t accept this username and password. Check them, or create an account on the sync server first.",
                          comment: "Sync error: wrong credentials")
        case .userExists:
            return String(localized: "That username is already registered on this server.", comment: "Sync error")
        case .offline:
            return String(localized: "The server couldn’t be reached. Check the server URL and your internet connection, then try again.",
                          comment: "Generic sync error")
        case .notFound:
            return String(localized: "The server didn’t recognise the request. Check that the URL points to a KOReader sync server.",
                          comment: "Sync error")
        case .server(let status):
            return String(localized: "The server reported an error (HTTP \(status)). Try again later.",
                          comment: "Sync error; the placeholder is an HTTP status code")
        case .invalidResponse:
            return String(localized: "The server sent a response Folito couldn’t understand. Check that the URL points to a KOReader sync server.",
                          comment: "Sync error")
        case .notImplemented:
            return String(localized: "This server doesn’t support that request.", comment: "Sync error")
        }
    }

    /// Message for a failed Readest Cloud request.
    static func readestMessage(for error: ReadestError) -> String {
        switch error {
        case .invalidCredentials:
            return String(localized: "Readest didn’t accept this email and password. Check them, or create an account in the Readest app first.",
                          comment: "Readest sync error: wrong email or password")
        case .unauthorized, .notSignedIn:
            return String(localized: "Your Readest session has ended. Sign in again.",
                          comment: "Readest sync error: session expired or revoked")
        case .rateLimited:
            return String(localized: "Too many attempts. Wait a few minutes, then try again.",
                          comment: "Readest sync error: rate limited")
        case .offline:
            return String(localized: "Readest couldn’t be reached. Check your internet connection, then try again.",
                          comment: "Readest sync error: no connection")
        case .server(let status, _):
            return String(localized: "The server reported an error (HTTP \(status)). Try again later.",
                          comment: "Sync error; the placeholder is an HTTP status code")
        case .notFound, .invalidResponse:
            return String(localized: "Readest sent a response Folito couldn’t understand. Try again later.",
                          comment: "Readest sync error: unexpected response")
        case .quotaExceeded, .fileTooLarge:
            return readestLibraryMessage(for: error)
        }
    }

    // MARK: Dictionaries

    /// Downloading or converting a dictionary failed. `language` is the dictionary's language name.
    // MARK: Online book details

    /// A lookup on Open Library the user asked for failed (the background lookup fails quietly instead).
    static func onlineLookupFailed(_ error: Error) -> UserFacingError {
        let title = String(localized: "Couldn’t Reach Open Library",
                           comment: "Error title: looking up book details online failed")
        let message: String
        switch error as? OnlineMetadataError {
        case .offline?:
            message = String(localized: "Your iPhone seems to be offline. Connect to the internet and try again.",
                             comment: "Error message: looking up book details online needs a connection")
        case .rateLimited?:
            message = String(localized: "Open Library is busy right now. Try again in a few minutes.",
                             comment: "Error message: Open Library asked the app to slow down")
        default:
            message = String(localized: "Open Library didn’t answer as expected. Try again later.",
                             comment: "Error message: Open Library returned an error or an unexpected answer")
        }
        return UserFacingError(title: title, message: message)
    }

    // MARK: Catalogs (OPDS)

    /// Reading a catalog page failed (opening a catalog, a section, the next page, or checking a new address).
    static func catalogFailed(_ error: Error) -> UserFacingError {
        UserFacingError(
            title: String(localized: "Couldn’t Open Catalog", comment: "Error title: an OPDS catalog page could not be read"),
            message: catalogMessage(for: error))
    }

    /// Searching a catalog failed (reading its search description or the results).
    static var catalogSearchFailedTitle: String {
        String(localized: "Couldn’t Search Catalog", comment: "Error title: searching an OPDS catalog failed")
    }

    /// Downloading a book from a catalog failed (converting it is reported like any import).
    static func catalogDownloadFailed(title: String, error: Error) -> UserFacingError {
        let alertTitle = String(localized: "Couldn’t Download Book", comment: "Alert title: downloading a book from a catalog failed")
        switch error as? OPDSError {
        case .notAnEPUB?:
            return UserFacingError(title: alertTitle, message: String(
                localized: "The catalog didn’t send the book file for “\(title)”. The book may need a sign-in or be available only in its web page.",
                comment: "Catalog download error; the placeholder is the book title"))
        case .tooLarge?:
            return UserFacingError(title: alertTitle, message: String(
                localized: "“\(title)” is too large to download. Try another edition of the book.",
                comment: "Catalog download error; the placeholder is the book title"))
        default:
            return UserFacingError(title: alertTitle, message: catalogMessage(for: error))
        }
    }

    static func catalogMessage(for error: Error) -> String {
        guard let e = error as? OPDSError else {
            return String(localized: "The catalog couldn’t be reached. Check your internet connection, then try again.",
                          comment: "Catalog error: generic")
        }
        switch e {
        case .offline:
            return String(localized: "The catalog couldn’t be reached. Check your internet connection, then try again.",
                          comment: "Catalog error: generic")
        case .cannotFindHost:
            return String(localized: "The catalog’s address couldn’t be found. Check the address.",
                          comment: "Catalog error: unknown host")
        case .insecureConnection:
            return String(localized: "A secure connection to the catalog couldn’t be made. Its certificate isn’t trusted by this iPhone.",
                          comment: "Catalog error: TLS failure")
        case .httpNotAllowed:
            return String(localized: "iOS blocked the unencrypted http:// connection. Use an https:// address, or a local-network address (IP address, .local or a name without dots).",
                          comment: "Sync error")
        case .authenticationRequired:
            return String(localized: "This catalog needs a sign-in with a user name and password.",
                          comment: "Catalog error: the server answered 401/403 to a request without a sign-in")
        case .credentialsRejected:
            return String(localized: "The catalog didn’t accept the user name and password. Check them, then try again.",
                          comment: "Catalog error: the server answered 401 to the saved or entered sign-in")
        case .accessDenied:
            return String(localized: "The catalog doesn’t let this account open this page.",
                          comment: "Catalog error: the server answered 403 to a signed-in request")
        case .signInRequiresHTTPS:
            return String(localized: "Folito sends a user name and password only over a secure connection. Use the catalog’s https:// address.",
                          comment: "Catalog error: a sign-in was needed or entered for a plain http:// catalog; Folito refuses to send it")
        case .notFound:
            return String(localized: "The catalog doesn’t have this page any more. Check the address, or go back and try again.",
                          comment: "Catalog error: 404")
        case .server(let status):
            return String(localized: "The server reported an error (HTTP \(status)). Try again later.",
                          comment: "Sync error; the placeholder is an HTTP status code")
        case .notAFeed:
            return String(localized: "This address doesn’t lead to an OPDS catalog. Check that it is the catalog’s address, not its web page.",
                          comment: "Catalog error: the answer is not an Atom/OPDS feed")
        case .searchNotSupported:
            return String(localized: "Folito can’t use this catalog’s search. Browse its sections instead.",
                          comment: "Catalog error: the catalog's OpenSearch description has no search Folito can use")
        case .notAnEPUB:
            return String(localized: "The catalog didn’t send the book file.", comment: "Catalog error: the download is not a book file (EPUB, TXT, ...)")
        case .tooLarge:
            return String(localized: "The catalog sent more data than Folito can read.",
                          comment: "Catalog error: response too large")
        }
    }

    static func dictionaryFailed(language: String, error: Error) -> UserFacingError {
        let title = String(localized: "Couldn’t Install Dictionary", comment: "Alert title: downloading or converting a dictionary failed")
        if let e = error as? CocoaError, e.code == .fileWriteOutOfSpace {
            return UserFacingError(title: title, message: String(
                localized: "There isn’t enough free storage on this iPhone. Free up some space and try again.",
                comment: "Import error when the disk is full"))
        }
        if error is URLError || error is FileDownload.Failure {
            return UserFacingError(title: title, message: String(
                localized: "The \(language) dictionary couldn’t be downloaded. Check your internet connection and try again.",
                comment: "Dictionary error; the placeholder is a language name"))
        }
        if let e = error as? DictionaryImportError, e == .checksumMismatch {
            return UserFacingError(title: title, message: String(
                localized: "The \(language) dictionary arrived incomplete or damaged. Try again.",
                comment: "Dictionary error: size or checksum mismatch; the placeholder is a language name"))
        }
        return UserFacingError(title: title, message: String(
            localized: "The \(language) dictionary file couldn’t be converted. Try again later; the source may have changed its format.",
            comment: "Dictionary error: conversion failed; the placeholder is a language name"))
    }
}
