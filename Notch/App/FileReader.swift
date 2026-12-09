//
//  FileReader.swift
//  Turns dropped files into Claude Messages API content blocks.
//

import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum FileReader {
    private static let frMaxChars = 120_000
    private static let frMaxPDFPages = 60
    private static let frImageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif"]
    private static let frOfficeExts: Set<String> = ["doc", "docx", "rtf", "rtfd", "odt", "pages-export", "wordml"]
    private static let frHTMLExts: Set<String> = ["html", "htm", "xhtml"]
    private static let frUnsupportedExts: Set<String> = ["xlsx", "xls", "numbers", "key", "pages", "pptx", "ppt"]

    /// Content blocks for the Claude Messages API plus a short label for the UI chip.
    @MainActor
    static func contentBlocks(for urls: [URL]) async -> (blocks: [JSON], summary: String) {
        let list = urls
        let result = await Task.detached(priority: .userInitiated) { () -> (blocks: [JSON], summary: String) in
            var blocks: [JSON] = []
            for u in list { blocks.append(contentsOf: FileReader.frBlocks(for: u)) }
            return (blocks, FileReader.frSummary(list))
        }.value
        return result
    }

    // MARK: Summary

    nonisolated private static func frSummary(_ urls: [URL]) -> String {
        let names = urls.map(\.lastPathComponent)
        let head = names.prefix(2).joined(separator: ", ")
        let more = names.count > 2 ? " +\(names.count - 2)" : ""
        return "\(urls.count) file\(urls.count == 1 ? "" : "s") · \(head)\(more)"
    }

    // MARK: Per file

    nonisolated private static func frText(_ s: String) -> JSON { ["type": "text", "text": s] }

    nonisolated private static func frIsPrivate(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        let name = url.lastPathComponent.lowercased()
        return p.contains("/Library/Keychains") || p.contains("/.ssh/") || p.hasSuffix("/.ssh")
            || p.contains("/.env") || name.contains("password")
    }

    nonisolated private static func frBlocks(for url: URL) -> [JSON] {
        let name = url.lastPathComponent
        if frIsPrivate(url) { return [frText("Skipped for privacy: \(name)")] }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return [frText("File not found: \(name)")]
        }
        if isDir.boolValue && !["app", "rtfd", "pages", "numbers", "key"].contains(url.pathExtension.lowercased()) {
            return [frFolder(url)]
        }
        let ext = url.pathExtension.lowercased()
        if frImageExts.contains(ext) {
            if let data = frJPEG(from: url, maxSide: 1600) {
                return [frText("File: \(name)"), frImageBlock(data)]
            }
            return [frText("Could not read image: \(name)")]
        }
        if ext == "pdf" { return frPDF(url) }
        if ext == "webloc" || ext == "url" { return [frWebloc(url)] }
        if frUnsupportedExts.contains(ext) {
            return [frText("File: \(name)\nThis file type (.\(ext)) is not supported. Export it to PDF or CSV and drop it again.")]
        }
        if frHTMLExts.contains(ext), let t = frHTMLText(url) { return [frTextFile(name, t)] }
        if frOfficeExts.contains(ext) {
            if let a = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
                return [frTextFile(name, a.string)]
            }
            return [frText("Could not read document: \(name)")]
        }
        if let t = frPlain(url) { return [frTextFile(name, t)] }
        return [frText("File: \(name)\nUnsupported or binary file; contents not read.")]
    }

    nonisolated private static func frTextFile(_ name: String, _ body: String) -> JSON {
        var t = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var cut = false
        if t.count > frMaxChars { t = String(t.prefix(frMaxChars)); cut = true }
        if t.isEmpty { return frText("File: \(name)\n(no text found)") }
        return frText("File: \(name)\n\(t)\(cut ? "\n(truncated)" : "")")
    }

    nonisolated private static func frPlain(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: frMaxChars * 4 + 8), !data.isEmpty else { return nil }
        if data.prefix(4096).contains(0) { return nil }
        let s = String(decoding: data, as: UTF8.self)
        // Reject files that are mostly replacement characters (binary).
        let bad = s.prefix(4096).filter { $0 == "\u{FFFD}" }.count
        if bad > 8 { return nil }
        return s
    }

    nonisolated private static func frHTMLText(_ url: URL) -> String? {
        guard var s = frPlain(url) else { return nil }
        for pat in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<[^>]+>"] {
            s = s.replacingOccurrences(of: pat, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s.replacingOccurrences(of: "[ \\t]*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
    }

    nonisolated private static func frWebloc(_ url: URL) -> JSON {
        if let d = try? Data(contentsOf: url),
           let p = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) as? [String: Any],
           let u = p["URL"] as? String {
            return frText("Web link: \(url.deletingPathExtension().lastPathComponent)\nURL: \(u)")
        }
        return frText("Web link: \(url.lastPathComponent)")
    }

    nonisolated private static func frFolder(_ url: URL) -> JSON {
        var names: [String] = []
        var total = 0
        let base = url.standardizedFileURL.path
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: [.skipsHiddenFiles]) {
            for case let f as URL in e {
                let isDir = (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir { continue }
                total += 1
                if names.count < 200 {
                    var rel = f.standardizedFileURL.path
                    if rel.hasPrefix(base + "/") { rel.removeFirst(base.count + 1) }
                    names.append(rel)
                }
            }
        }
        let more = total > names.count ? "\n(+\(total - names.count) more)" : ""
        return frText("Folder: \(url.lastPathComponent) (\(total) files)\n" + names.joined(separator: "\n") + more)
    }

    // MARK: PDF

    nonisolated private static func frPDF(_ url: URL) -> [JSON] {
        let name = url.lastPathComponent
        guard let doc = PDFDocument(url: url) else { return [frText("Could not read PDF: \(name)")] }
        if doc.isLocked { return [frText("File: \(name)\nThis PDF is password protected.")] }
        let pages = doc.pageCount
        var text = ""
        var cut = false
        for i in 0..<min(pages, frMaxPDFPages) {
            guard let s = doc.page(at: i)?.string else { continue }
            text += "\n[Page \(i + 1)]\n" + s
            if text.count > frMaxChars { text = String(text.prefix(frMaxChars)); cut = true; break }
        }
        if pages > frMaxPDFPages { cut = true }
        let letters = text.filter { !$0.isWhitespace && !($0.isNewline) }.count
        if letters < 40 * min(pages, 5) / 2 + 20 && pages > 0 {
            // Scanned: render the first 5 pages as images.
            var out: [JSON] = [frText("File: \(name) (\(pages) pages, scanned; showing first \(min(pages, 5)))")]
            for i in 0..<min(pages, 5) {
                if let page = doc.page(at: i), let d = frRender(page, maxSide: 1400) { out.append(frImageBlock(d)) }
            }
            return out
        }
        return [frText("File: \(name) (\(pages) pages)\(text)\(cut ? "\n(truncated)" : "")")]
    }

    nonisolated private static func frRender(_ page: PDFPage, maxSide: CGFloat) -> Data? {
        let b = page.bounds(for: .mediaBox)
        guard b.width > 0, b.height > 0 else { return nil }
        let scale = maxSide / max(b.width, b.height)
        let w = Int(b.width * scale), h = Int(b.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -b.origin.x, y: -b.origin.y)
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return frEncodeJPEG(img)
    }

    // MARK: Images

    nonisolated private static func frImageBlock(_ jpeg: Data) -> JSON {
        ["type": "image",
         "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()] as JSON]
    }

    nonisolated private static func frJPEG(from url: URL, maxSide: Int) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return frEncodeJPEG(img)
    }

    nonisolated private static func frEncodeJPEG(_ img: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // JPEG has no alpha: flatten onto white.
        var final = img
        if img.alphaInfo != .none && img.alphaInfo != .noneSkipLast && img.alphaInfo != .noneSkipFirst,
           let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(r)
            ctx.draw(img, in: r)
            if let flat = ctx.makeImage() { final = flat }
        }
        CGImageDestinationAddImage(dest, final, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
