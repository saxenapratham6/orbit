import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

enum FileKind { case image, pdf, video, audio, archive, document, other }

struct FileToolError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum FileTools {
    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static let ffprobe = ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"].first { FileManager.default.isExecutableFile(atPath: $0) }

    static let imageTargets = ["png", "jpg", "heic", "webp", "tiff", "gif", "bmp", "avif", "ico", "pdf"]
    static let videoTargets = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "gif", "mp3", "m4a", "wav"]
    static let audioTargets = ["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "aiff"]
    static let documentTargets = ["pdf", "docx", "txt", "rtf", "html", "odt", "doc"]
    static let pdfTargets = ["png", "jpg", "txt", "rtf", "html", "docx"]
    static let archiveExts: Set = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "7z", "rar", "cpio", "xar", "iso", "lzma", "zst"]

    static func kind(of url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        if archiveExts.contains(ext) { return .archive }
        if ext == "pdf" { return .pdf }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .text) || t.conforms(to: .rtf) || t.conforms(to: .html)
            || ["doc", "docx", "odt", "rtfd", "webarchive", "pages", "md"].contains(ext) { return .document }
        return .other
    }

    static func targets(for kind: FileKind) -> [String] {
        switch kind {
        case .image: return imageTargets
        case .pdf: return pdfTargets
        case .video: return videoTargets
        case .audio: return audioTargets
        case .document: return documentTargets
        case .archive, .other: return []
        }
    }

    // MARK: Zip / extract

    static func zip(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw FileToolError(message: "Nothing to zip.") }
        let parent = first.deletingLastPathComponent()
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let out = unique(parent, base, "zip")
        if urls.count == 1 {
            try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, out.path])
        } else {
            // zip(1) stores paths relative to cwd, so stage siblings by name; -y keeps symlinks as links.
            guard urls.allSatisfy({ $0.deletingLastPathComponent() == parent }) else {
                throw FileToolError(message: "Zip several items from the same folder.")
            }
            try run("/usr/bin/zip", ["-r", "-y", "-X", "-q", out.path] + urls.map(\.lastPathComponent), cwd: parent)
        }
        return out
    }

    /// Extracts into a fresh sibling folder. bsdtar/ditto both refuse absolute paths and `..`
    /// entries by default, so a hostile archive can't write outside that folder.
    static func extract(_ url: URL) throws -> URL {
        let parent = url.deletingLastPathComponent()
        var base = url.deletingPathExtension().lastPathComponent
        if base.hasSuffix(".tar") { base = String(base.dropLast(4)) }
        let dest = unique(parent, base, nil)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
        do {
            if url.pathExtension.lowercased() == "zip" {
                try run("/usr/bin/ditto", ["-x", "-k", url.path, dest.path])
            } else {
                try run("/usr/bin/bsdtar", ["-x", "-f", url.path, "-C", dest.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw FileToolError(message: "Refused to extract: the archive is damaged, password-protected, or has entries that try to write outside its folder.")
        }
        // Unwrap a single top-level folder so "x.zip" -> "x/" instead of "x/x/".
        let items = try FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.lastPathComponent != "__MACOSX" }
        if items.count == 1, (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let target = unique(parent, items[0].lastPathComponent, nil)
            try FileManager.default.moveItem(at: items[0], to: target)
            try FileManager.default.removeItem(at: dest)
            return target
        }
        return dest
    }

    // MARK: Convert

    static func convert(_ url: URL, to ext: String) throws -> URL {
        let kind = kind(of: url)
        let parent = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let out = unique(parent, base, ext)

        switch (kind, ext) {
        case (.image, "pdf"):
            return try imagesToPDF([url])
        case (.image, "ico"):
            try ffmpegRun(["-i", url.path, "-vf", "scale=256:256:force_original_aspect_ratio=decrease,format=rgba,pad=256:256:(ow-iw)/2:(oh-ih)/2:color=0x00000000", out.path])
            return out
        case (.image, _):
            if let type = UTType(filenameExtension: ext), imageIOWritable(type) {
                try writeImage(from: url, to: out, type: type, quality: 0.92, maxPixel: nil)
            } else {
                try ffmpegRun(["-i", url.path, out.path])
            }
            return out
        case (.pdf, "png"), (.pdf, "jpg"):
            return try pdfToImages(url, ext: ext)
        case (.pdf, "txt"):
            guard let doc = PDFDocument(url: url) else { throw FileToolError(message: "Can't read that PDF.") }
            try (doc.string ?? "").write(to: out, atomically: true, encoding: .utf8)
            return out
        case (.pdf, _):
            guard let doc = PDFDocument(url: url) else { throw FileToolError(message: "Can't read that PDF.") }
            let txt = parent.appendingPathComponent(".\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: txt) }
            try (doc.string ?? "").write(to: txt, atomically: true, encoding: .utf8)
            try run("/usr/bin/textutil", ["-convert", ext, txt.path, "-output", out.path])
            return out
        case (.document, "pdf"):
            try documentToPDF(url, out: out)
            return out
        case (.document, _):
            var src = url
            var tmp: URL?
            if url.pathExtension.lowercased() == "md" {
                tmp = parent.appendingPathComponent(".\(UUID().uuidString).txt")
                try FileManager.default.copyItem(at: url, to: tmp!)
                src = tmp!
            }
            defer { if let tmp { try? FileManager.default.removeItem(at: tmp) } }
            try run("/usr/bin/textutil", ["-convert", ext, src.path, "-output", out.path])
            return out
        case (.video, "gif"):
            try ffmpegRun(["-i", url.path, "-vf", "fps=12,scale='min(640,iw)':-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0", out.path])
            return out
        case (.video, "mp3"), (.video, "m4a"), (.video, "wav"):
            try ffmpegRun(["-i", url.path, "-vn", out.path])
            return out
        case (.video, "webm"):
            try ffmpegRun(["-i", url.path, "-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32", "-c:a", "libopus", out.path])
            return out
        case (.video, _):
            try ffmpegRun(["-i", url.path, "-c:v", "libx264", "-preset", "medium", "-crf", "21", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", out.path])
            return out
        case (.audio, _):
            try ffmpegRun(["-i", url.path, "-vn", out.path])
            return out
        default:
            throw FileToolError(message: "Can't convert .\(url.pathExtension) to .\(ext).")
        }
    }

    static func imagesToPDF(_ urls: [URL]) throws -> URL {
        let first = urls[0]
        let out = unique(first.deletingLastPathComponent(), urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Combined", "pdf")
        let doc = PDFDocument()
        for u in urls {
            guard let img = NSImage(contentsOf: u), let page = PDFPage(image: img) else {
                throw FileToolError(message: "Can't read \(u.lastPathComponent).")
            }
            doc.insert(page, at: doc.pageCount)
        }
        guard doc.write(to: out) else { throw FileToolError(message: "Couldn't write PDF.") }
        return out
    }

    static func mergePDFs(_ urls: [URL]) throws -> URL {
        let out = unique(urls[0].deletingLastPathComponent(), "Merged", "pdf")
        let doc = PDFDocument()
        for u in urls {
            guard let d = PDFDocument(url: u) else { throw FileToolError(message: "Can't read \(u.lastPathComponent).") }
            for i in 0..<d.pageCount { if let p = d.page(at: i) { doc.insert(p, at: doc.pageCount) } }
        }
        guard doc.write(to: out) else { throw FileToolError(message: "Couldn't write PDF.") }
        return out
    }

    // MARK: Shrink to a target size

    static func shrink(_ url: URL, maxBytes: Int) throws -> (URL, String?) {
        let size = fileSize(url)
        if size <= maxBytes { return (url, "Already \(format(size)), under the limit.") }
        switch kind(of: url) {
        case .image: return (try shrinkImage(url, maxBytes: maxBytes), nil)
        case .pdf: return try shrinkPDF(url, maxBytes: maxBytes)
        case .video: return (try shrinkMedia(url, maxBytes: maxBytes, video: true), nil)
        case .audio: return (try shrinkMedia(url, maxBytes: maxBytes, video: false), nil)
        default:
            let z = try zip([url])
            if fileSize(z) > maxBytes {
                throw FileToolError(message: "Zipped to \(format(fileSize(z))), still over. This file type doesn't compress further.")
            }
            return (z, "Zipped")
        }
    }

    private static func shrinkImage(_ url: URL, maxBytes: Int) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            throw FileToolError(message: "Can't read that image.")
        }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 4000
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 4000
        let longest = max(w, h)
        let heic = url.pathExtension.lowercased() == "heic"
        let type: UTType = heic ? .heic : .jpeg
        let out = unique(url.deletingLastPathComponent(), url.deletingPathExtension().lastPathComponent + " (small)", heic ? "heic" : "jpg")

        for scale in [1.0, 0.85, 0.7, 0.55, 0.42, 0.32, 0.24, 0.16, 0.1] {
            let px = max(64, Int(Double(longest) * scale))
            // Binary search quality at this resolution; keep the best that fits.
            var lo = 0.2, hi = 0.95, best: Data?
            for _ in 0..<7 {
                let q = (lo + hi) / 2
                let data = try encodeImage(src, type: type, quality: q, maxPixel: scale == 1 ? nil : px)
                if data.count <= maxBytes { best = data; lo = q } else { hi = q }
            }
            if let best {
                try best.write(to: out)
                return out
            }
        }
        throw FileToolError(message: "Couldn't get that image under \(format(maxBytes)).")
    }

    private static func shrinkPDF(_ url: URL, maxBytes: Int) throws -> (URL, String?) {
        guard let doc = PDFDocument(url: url) else { throw FileToolError(message: "Can't read that PDF.") }
        let out = unique(url.deletingLastPathComponent(), url.deletingPathExtension().lastPathComponent + " (small)", "pdf")

        // Pass 1: lossless-ish. Recompress embedded images, keep text selectable.
        if doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]),
           fileSize(out) <= maxBytes {
            return (out, nil)
        }
        // Pass 2: rasterize pages, shrinking the longest side until it fits (never above 150 dpi).
        for (longPx, q) in [(2400.0, 0.75), (2000, 0.68), (1700, 0.62), (1450, 0.56), (1250, 0.5), (1050, 0.45), (900, 0.4), (760, 0.35), (640, 0.3)] {
            try rasterizePDF(doc, to: out, longSide: longPx, quality: q)
            if fileSize(out) <= maxBytes {
                return (out, "Pages flattened to images (~\(Int(longPx))px tall) to fit, so text is no longer selectable.")
            }
        }
        try? FileManager.default.removeItem(at: out)
        throw FileToolError(message: "Couldn't get that PDF under \(format(maxBytes)) without making it unreadable.")
    }

    private static func rasterizePDF(_ doc: PDFDocument, to out: URL, longSide: Double, quality: Double) throws {
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw FileToolError(message: "Couldn't write PDF.") }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var box = page.bounds(for: .mediaBox)
            let s = min(150.0 / 72, longSide / max(box.width, box.height))
            let pw = max(1, Int(box.width * s)), ph = max(1, Int(box.height * s))
            guard let bmp = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            bmp.setFillColor(.white)
            bmp.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
            bmp.scaleBy(x: s, y: s)
            bmp.translateBy(x: -box.origin.x, y: -box.origin.y)
            page.draw(with: .mediaBox, to: bmp)
            guard let raster = bmp.makeImage() else { continue }
            let jpeg = NSMutableData()
            guard let dst = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dst, raster, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            CGImageDestinationFinalize(dst)
            // Built from a JPEG provider, Quartz embeds the DCT stream as-is instead of re-encoding.
            guard let provider = CGDataProvider(data: jpeg),
                  let img = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { continue }
            box.origin = .zero
            ctx.beginPage(mediaBox: &box)
            ctx.draw(img, in: box)
            ctx.endPage()
        }
        ctx.closePDF()
        try (pdfData as Data).write(to: out, options: .atomic)
    }

    private static func shrinkMedia(_ url: URL, maxBytes: Int, video: Bool) throws -> URL {
        guard let ffprobe else { throw FileToolError(message: "Install ffmpeg (brew install ffmpeg) for audio/video.") }
        let durText = try run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", url.path])
        guard let duration = Double(durText.trimmingCharacters(in: .whitespacesAndNewlines)), duration > 0 else {
            throw FileToolError(message: "Couldn't read the duration.")
        }
        let totalKbps = Double(maxBytes) * 8 * 0.94 / duration / 1000
        let base = url.deletingPathExtension().lastPathComponent + " (small)"
        if !video {
            let kbps = Int(min(320, max(24, totalKbps)))
            let out = unique(url.deletingLastPathComponent(), base, "m4a")
            try ffmpegRun(["-i", url.path, "-vn", "-c:a", "aac", "-b:a", "\(kbps)k", out.path])
            return out
        }
        let audioKbps = totalKbps > 400 ? 128.0 : 64.0
        let videoKbps = Int(totalKbps - audioKbps)
        guard videoKbps >= 60 else {
            throw FileToolError(message: "\(Int(duration))s of video can't fit in \(format(maxBytes)) at watchable quality.")
        }
        // Lower resolution for low bitrates so it doesn't turn to mush.
        let height = videoKbps < 400 ? 360 : videoKbps < 900 ? 540 : videoKbps < 2500 ? 720 : 1080
        let out = unique(url.deletingLastPathComponent(), base, "mp4")
        let passlog = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-\(UUID().uuidString)").path
        let common = ["-i", url.path, "-vf", "scale=-2:'min(\(height),ih)'", "-c:v", "libx264", "-preset", "medium",
                      "-b:v", "\(videoKbps)k", "-pix_fmt", "yuv420p", "-passlogfile", passlog]
        try ffmpegRun(common + ["-pass", "1", "-an", "-f", "mp4", "/dev/null"])
        try ffmpegRun(common + ["-pass", "2", "-c:a", "aac", "-b:a", "\(Int(audioKbps))k", "-movflags", "+faststart", out.path])
        for suffix in ["-0.log", "-0.log.mbtree"] { try? FileManager.default.removeItem(atPath: passlog + suffix) }
        return out
    }

    // MARK: Helpers

    private static func pdfToImages(_ url: URL, ext: String) throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw FileToolError(message: "Can't read that PDF.") }
        let parent = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let folder = doc.pageCount > 1 ? unique(parent, base + " pages", nil) : parent
        if doc.pageCount > 1 { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        let type: UTType = ext == "png" ? .png : .jpeg
        var single: URL?
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let s = 200.0 / 72
            guard let bmp = CGContext(data: nil, width: Int(box.width * s), height: Int(box.height * s), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            bmp.setFillColor(.white)
            bmp.fill(CGRect(x: 0, y: 0, width: box.width * s, height: box.height * s))
            bmp.scaleBy(x: s, y: s)
            bmp.translateBy(x: -box.origin.x, y: -box.origin.y)
            page.draw(with: .mediaBox, to: bmp)
            guard let img = bmp.makeImage() else { continue }
            let name = doc.pageCount > 1 ? String(format: "page-%03d", i + 1) : base
            let out = unique(folder, name, ext)
            guard let dst = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            CGImageDestinationFinalize(dst)
            single = out
        }
        return doc.pageCount > 1 ? folder : (single ?? folder)
    }

    private static func documentToPDF(_ url: URL, out: URL) throws {
        var attr: NSAttributedString?
        if url.pathExtension.lowercased() == "md", let s = try? String(contentsOf: url, encoding: .utf8) {
            attr = try? NSAttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        }
        if attr == nil { attr = try NSAttributedString(url: url, options: [:], documentAttributes: nil) }
        guard let text = attr else { throw FileToolError(message: "Can't read that document.") }
        var thrown: Error?
        let render = {
            let info = NSPrintInfo(dictionary: [.jobSavingURL: out])
            info.jobDisposition = .save
            info.paperSize = NSSize(width: 612, height: 792)
            for m in [\NSPrintInfo.topMargin, \.bottomMargin, \.leftMargin, \.rightMargin] { info[keyPath: m] = 54 }
            info.horizontalPagination = .fit
            info.isVerticallyCentered = false
            let width = info.paperSize.width - info.leftMargin - info.rightMargin
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
            view.textStorage?.setAttributedString(text)
            view.isVerticallyResizable = true
            view.textContainer?.widthTracksTextView = true
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            let used = view.layoutManager?.usedRect(for: view.textContainer!).height ?? 10
            view.setFrameSize(NSSize(width: width, height: max(used + 20, 10)))
            let op = NSPrintOperation(view: view, printInfo: info)
            op.showsPrintPanel = false
            op.showsProgressPanel = false
            if !op.run() { thrown = FileToolError(message: "Couldn't render PDF.") }
        }
        if Thread.isMainThread { render() } else { DispatchQueue.main.sync(execute: render) }
        if let thrown { throw thrown }
        guard FileManager.default.fileExists(atPath: out.path) else { throw FileToolError(message: "Couldn't render PDF.") }
    }

    private static func imageIOWritable(_ type: UTType) -> Bool {
        let ids = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return ids.contains(type.identifier)
    }

    private static func writeImage(from url: URL, to out: URL, type: UTType, quality: Double, maxPixel: Int?) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw FileToolError(message: "Can't read that image.") }
        try encodeImage(src, type: type, quality: quality, maxPixel: maxPixel).write(to: out)
    }

    private static func encodeImage(_ src: CGImageSource, type: UTType, quality: Double, maxPixel: Int?) throws -> Data {
        let image: CGImage?
        if let maxPixel {
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        guard let image else { throw FileToolError(message: "Can't decode that image.") }
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw FileToolError(message: "Can't write .\(type.preferredFilenameExtension ?? "?").")
        }
        var opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        // Keep orientation when we didn't bake it in via the thumbnail path.
        if maxPixel == nil, let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let o = props[kCGImagePropertyOrientation] {
            opts[kCGImagePropertyOrientation] = o
        }
        CGImageDestinationAddImage(dst, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw FileToolError(message: "Image encode failed.") }
        return data as Data
    }

    private static func ffmpegRun(_ args: [String]) throws {
        guard let ffmpeg else { throw FileToolError(message: "Install ffmpeg (brew install ffmpeg) for this conversion.") }
        try run(ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y"] + args)
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: e, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? "failed"
            throw FileToolError(message: "\(URL(fileURLWithPath: exe).lastPathComponent): \(msg)")
        }
        return String(decoding: o, as: UTF8.self)
    }

    static func unique(_ dir: URL, _ base: String, _ ext: String?) -> URL {
        func make(_ n: Int) -> URL {
            let name = n == 0 ? base : "\(base) \(n + 1)"
            return ext.map { dir.appendingPathComponent(name).appendingPathExtension($0) } ?? dir.appendingPathComponent(name, isDirectory: true)
        }
        var n = 0
        while FileManager.default.fileExists(atPath: make(n).path) { n += 1 }
        return make(n)
    }

    static func fileSize(_ url: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        // Not URL.resourceValues: those are cached per URL instance and go stale when we rewrite a file.
        if !isDir.boolValue { return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let f = e?.nextObject() as? URL { total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }

    static func format(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
