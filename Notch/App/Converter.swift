//
//  Converter.swift
//  Convert files on the shelf with what macOS already has, so nothing is installed and nothing leaves the Mac:
//    • photos (HEIC, PNG, TIFF, WebP…) → JPG, or → PNG          (sips)
//    • videos (MOV, MP4, M4V)          → MP4, → smaller 720p MP4, or → audio only (M4A)   (avconvert)
//    • PDFs                            → smaller PDF (images re-saved for screen)          (PDFKit)
//  The result goes next to the original with a new name (never overwriting anything) and onto the shelf.
//  A short moment grows out of the notch when it's done, with Open and Show in Finder. Our own design.
//

import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum Converter {
    struct Option: Identifiable, Hashable { let id: String; let label: String; let ext: String }

    static func options(for url: URL) -> [Option] {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return [] }
        if t.conforms(to: .pdf) { return [Option(id: "pdf-small", label: "Smaller PDF", ext: "pdf")] }
        if t.conforms(to: .image) {
            var o: [Option] = []
            if !t.conforms(to: .jpeg) { o.append(Option(id: "jpg", label: "JPG", ext: "jpg")) }
            if !t.conforms(to: .png) { o.append(Option(id: "png", label: "PNG", ext: "png")) }
            return o
        }
        if t.conforms(to: .movie) || t.conforms(to: .video) {
            return [Option(id: "mp4", label: "MP4", ext: "mp4"), Option(id: "mp4-small", label: "Smaller MP4 (720p)", ext: "mp4"),
                    Option(id: "m4a", label: "Audio only (M4A)", ext: "m4a")]
        }
        return []
    }

    /// Converts in the background; returns the new file, or nil with a reason.
    static func convert(_ url: URL, _ o: Option) async -> (URL?, String) {
        let out = freeName(beside: url, ext: o.ext, tag: o.id.contains("small") ? "smaller" : nil)
        let ok: Bool
        switch o.id {
        case "jpg": ok = await run("/usr/bin/sips", ["-s", "format", "jpeg", "-s", "formatOptions", "85", url.path, "--out", out.path], timeout: 120)
        case "png": ok = await run("/usr/bin/sips", ["-s", "format", "png", url.path, "--out", out.path], timeout: 120)
        case "mp4": ok = await run("/usr/bin/avconvert", ["-p", "PresetHighestQuality", "-s", url.path, "-o", out.path], timeout: 1800)
        case "mp4-small": ok = await run("/usr/bin/avconvert", ["-p", "Preset1280x720", "-s", url.path, "-o", out.path], timeout: 1800)
        case "m4a": ok = await run("/usr/bin/avconvert", ["-p", "PresetAppleM4A", "-s", url.path, "-o", out.path], timeout: 900)
        case "pdf-small": ok = await smallerPDF(url, out)
        default: ok = false
        }
        guard ok, FileManager.default.fileExists(atPath: out.path) else { return (nil, "Couldn't convert \(url.lastPathComponent).") }
        let before = size(url), after = size(out)
        var note = "\(out.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: after, countStyle: .file))"
        if after < before, before > 0 { note += " (\(Int((1 - Double(after) / Double(before)) * 100))% smaller)" }
        return (out, note)
    }

    /// Convert, put the result on the shelf, and show a moment under the notch.
    static func convertAndShow(_ url: URL, _ o: Option) {
        IslandEvents.shared.post(IslandEvent(icon: "arrow.triangle.2.circlepath", app: "Shelf", title: "Converting \(url.lastPathComponent)",
                                             body: "to \(o.label)"))
        Task { @MainActor in
            let (out, note) = await convert(url, o)
            guard let out else {
                IslandEvents.shared.post(IslandEvent(icon: "exclamationmark.triangle", app: "Shelf", title: note,
                                                     tint: NotchStyle.amber))
                return
            }
            ModuleCenter.shared.modules.compactMap { $0 as? ShelfModule }.first?.add([out])
            IslandEvents.shared.post(IslandEvent(icon: "checkmark", app: "Shelf", title: "Converted", body: note, actions: [
                IslandAction(label: "Open", primary: true) { NSWorkspace.shared.open(out) },
                IslandAction(label: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([out]) },
            ]))
        }
    }

    // MARK: helpers

    /// "photo.HEIC" → "photo.jpg", or "photo (converted).jpg" / "talk (smaller) 2.mp4" if taken.
    static func freeName(beside url: URL, ext: String, tag: String?) -> URL {
        let dir = url.deletingLastPathComponent(), base = url.deletingPathExtension().lastPathComponent
        let first = tag.map { "\(base) (\($0))" } ?? base
        var candidate = dir.appendingPathComponent(first).appendingPathExtension(ext)
        if candidate.path == url.path || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(tag ?? "converted"))").appendingPathExtension(ext)
        }
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(tag ?? "converted")) \(n)").appendingPathExtension(ext); n += 1
        }
        return candidate
    }

    private static func size(_ u: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int64) ?? 0 }

    private static func smallerPDF(_ src: URL, _ out: URL) async -> Bool {
        guard let doc = PDFDocument(url: src) else { return false }
        return doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
    }

    nonisolated private static func run(_ tool: String, _ args: [String], timeout: Double) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                p.qualityOfService = .utility
                guard (try? p.run()) != nil else { cont.resume(returning: false); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                p.waitUntilExit(); killer.cancel()
                cont.resume(returning: p.terminationStatus == 0)
            }
        }
    }
}
