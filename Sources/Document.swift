import AppKit
import UniformTypeIdentifiers
import Vision

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Line: Codable, Equatable {
    var text: String
    var x, y, w, h, size: CGFloat
    var color, font: String
    var fill: String?
    var directionAngle: Int?
    var preserveByDefault: Bool?
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

struct PageInfo: Codable {
    var width, height: CGFloat
    var lines: [Line]
    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
}

struct Edit: Codable, Identifiable, Equatable {
    let id: UUID
    var page: Int
    var text: String
    var x, y, w, h, size: CGFloat
    var color, mode, font, original, fill: String
    var preserveStyle: Bool?
    var allowFallback: Bool?
    var batchRow: Int?
    var directionAngle: Int?
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    init(_ page: Int, _ line: Line, mode: String) {
        id = UUID()
        self.page = page
        text = line.text
        (x,y,w,h,size) = (line.x,line.y,line.w,line.h,line.size)
        color = line.color
        self.mode = mode
        font = "auto"
        original = line.text
        if mode == "replace" && line.preserveByDefault == true {
            preserveStyle = true
        }
        directionAngle = line.directionAngle
        fill = line.fill ?? "#FFFFFF"
    }
    func matches(_ line: Line) -> Bool {
        rect == line.rect && line.text == original
    }
}

struct PageItem: Identifiable {
    let id: String
    let edit: Edit
    let modified: Bool
    var width: CGFloat? = nil
    var rect: CGRect {
        guard let width, width > 0, edit.mode == "replace" else { return edit.rect }
        var result = edit.rect
        switch edit.directionAngle {
        case 90: result.origin.y = result.maxY - width; result.size.height = width
        case 180: result.origin.x = result.maxX - width; result.size.width = width
        case 270: result.size.height = width
        default: result.size.width = width
        }
        return result
    }
    var label: String { edit.text.isEmpty ? "已清除文字" : edit.text }
}

extension CGPDFPage {
    // One coordinate system for the canvas, Vision and the PDF engine.
    // The caller supplies a bottom-left, y-up Core Graphics context.
    func paint(in context: CGContext, rect: CGRect) {
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        // CGPDFPage.getDrawingTransform caps enlargement at 100%. Apply our
        // own exact scale after accounting for the page rotation and crop.
        let crop = getBoxRect(.cropBox).intersection(getBoxRect(.mediaBox))
        let turn = abs(rotationAngle) % 180 == 90
        let natural = CGRect(x: 0, y: 0, width: turn ? crop.height : crop.width,
                             height: turn ? crop.width : crop.height)
        guard !natural.isEmpty else { context.restoreGState(); return }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width/natural.width, y: rect.height/natural.height)
        context.concatenate(getDrawingTransform(.cropBox, rect: natural, rotate: 0, preserveAspectRatio: false))
        context.drawPDFPage(self)
        context.restoreGState()
    }
}

struct Session {
    let source: URL
    let dir: URL
    var input: URL { dir.appendingPathComponent("source.pdf") }
    let pageCount: Int
    let info: PageInfo

    static func open(_ url: URL) throws -> Session {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("ZhiJian-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            let file = folder.appendingPathComponent("source.pdf")
            guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw Problem("请选择一个本机 PDF 文件。") }
            try fm.copyItem(at: url.resolvingSymlinksInPath(), to: file)
            guard let pdf = CGPDFDocument(file as CFURL) else { throw Problem("无法读取 PDF。请检查文件格式或重新下载。") }
            guard pdf.isUnlocked else { throw Problem("此 PDF 已加密。请先解锁并另存一个未加密的副本。") }
            guard pdf.numberOfPages > 0 else { throw Problem("这份 PDF 没有可编辑的页面。") }
            let page = try Engine.inspect(file, 0)
            return Session(source: url, dir: folder, pageCount: pdf.numberOfPages, info: page)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
    func cleanUp() { try? FileManager.default.removeItem(at: dir) }

    func export(_ current: URL, to dst: URL) throws {
        let a = source.resolvingSymlinksInPath().standardizedFileURL
        let b = dst.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        func fileID(_ u: URL) -> NSObject? {
            (try? u.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier) as? NSObject
        }
        guard a != b, !(fm.fileExists(atPath: b.path) && fileID(a)?.isEqual(fileID(b)) == true)
        else { throw Problem("为保留原件，请使用其他文件名或保存位置。") }
        let data = try Data(contentsOf: current, options: .mappedIfSafe)
        guard !data.isEmpty, CGPDFDocument(current as CFURL)?.numberOfPages == pageCount
        else { throw Problem("文件校验失败，未写入目标位置。请重新应用修改。") }
        try data.write(to: dst, options: .atomic)
    }
}

enum Engine {
    private struct Request: Encodable {
        var cmd: String
        var src: String
        var page: Int?
        var dst: String?
        var edits: [Edit]?
        var find: String?
        var replacement: String?
        var caseSensitive: Bool?
        var allowFallback: Bool?
    }
    struct BulkResult: Decodable {
        let ok: Bool
        let count: Int
        let pages: [Int]
        let pageCount: Int
        let skippedPages: [Int]
        var error: String?
    }
    static func bulk(_ original: URL, to result: URL, find: String, replacement: String,
                     caseSensitive: Bool, allowFallback: Bool) throws -> BulkResult {
        let data = try call(Request(cmd: "bulk", src: original.path, dst: result.path,
                                    find: find, replacement: replacement, caseSensitive: caseSensitive,
                                    allowFallback: allowFallback))
        let status = try JSONDecoder().decode(BulkResult.self, from: data)
        if status.ok && status.count > 0 {
            guard status.pageCount > 0, !status.pages.isEmpty,
                  CGPDFDocument(result as CFURL)?.numberOfPages == status.pageCount
            else { throw Problem("未能生成完整的替换结果。") }
        }
        return status
    }
    private struct Status: Decodable { var error: String?; var ok: Bool?; var widths: [String: CGFloat]? }
    struct Preview {
        let url: URL
        let widths: [String: CGFloat]
    }
    private static func call(_ req: Request) throws -> Data {
        let process = Process()
        guard let base = Bundle.main.resourceURL else { throw Problem("缺少应用资源，请重新安装。") }
        let helper = base.appendingPathComponent("helper/pdf-engine")
        process.executableURL = helper
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = URL(fileURLWithPath: req.src).deletingLastPathComponent()
        let data = try JSONEncoder().encode(req)
        try process.run()
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let status = try? JSONDecoder().decode(Status.self, from: result)
        if let error = status?.error,
           req.cmd != "bulk" || (try? JSONDecoder().decode(BulkResult.self, from: result)) == nil {
            throw Problem(error)
        }
        guard process.terminationStatus == 0, status != nil,
              req.cmd != "render" || status?.ok == true
        else { throw Problem("PDF 处理失败。请检查文件是否完整，或尝试在其他页面操作。") }
        return result
    }

    static func inspect(_ url: URL, _ page: Int) throws -> PageInfo {
        let data = try call(Request(cmd: "inspect", src: url.path, page: page))
        var info = try JSONDecoder().decode(PageInfo.self, from: data)
        guard info.width > 0, info.height > 0, info.width < 1e6, info.height < 1e6 else {
            throw Problem("页面尺寸异常，无法显示。")
        }
        info.lines = info.lines.filter { !$0.rect.isEmpty && $0.rect.intersects(info.bounds) }
        return info
    }

    static func render(_ session: Session, _ edits: [Edit]) throws -> URL {
        try renderPreview(session, edits).url
    }

    static func renderPreview(_ session: Session, _ edits: [Edit]) throws -> Preview {
        if edits.isEmpty { return Preview(url: session.input, widths: [:]) }
        let dst = session.dir.appendingPathComponent(UUID().uuidString + ".pdf")
        do {
            let data = try call(Request(cmd: "render", src: session.input.path, dst: dst.path, edits: edits))
            guard CGPDFDocument(dst as CFURL)?.numberOfPages == session.pageCount else {
                throw Problem("生成的 PDF 未通过页数校验。请撤回此处修改后重试。")
            }
            let status = try JSONDecoder().decode(Status.self, from: data)
            return Preview(url: dst, widths: status.widths ?? [:])
        } catch {
            try? FileManager.default.removeItem(at: dst)
            throw error
        }
    }

    static func recognize(_ source: URL, _ index: Int, _ info: PageInfo) throws -> [Line] {
        let factor = min(4, 3400 / max(info.width, info.height))
        let w = Int((info.width * factor).rounded()), h = Int((info.height * factor).rounded())
        guard let page = CGPDFDocument(source as CFURL)?.page(at: index + 1),
              w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 4*w, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Problem("页面无法转换为图像，请手动框选。") }
        page.paint(in: ctx, rect: CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = ctx.makeImage() else { throw Problem("未能读取页面，请手动框选。") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.003
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        func background(_ rect: CGRect) -> String {
            guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return "#FFFFFF" }
            var samples = [[Int]](repeating: [], count: 3)
            for i in 0...24 {
                let x = max(0, min(w - 1, Int((rect.minX + rect.width * CGFloat(i) / 24) * factor)))
                for r in [rect.minY, rect.maxY] {
                    let y = max(0, min(h - 1, Int(r * factor)))
                    for c in 0..<3 { samples[c].append(Int(p[(y*w+x)*4+c])) }
                }
            }
            return "#" + samples.map { String(format: "%02X", $0.sorted()[$0.count / 2]) }.joined()
        }
        // Estimate the ink colour from the strongest local contrast. The
        // edge median alone would give text on a coloured sheet a black fill.
        func ink(_ rect: CGRect, _ rgb: Int) -> String {
            let bg = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
            let fallback = bg[0]*3 + bg[1]*6 + bg[2] > 1280 ? "#111111" : "#FFFFFF"
            guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return fallback }
            let x0 = max(0, Int(rect.minX*factor)), x1 = min(w, Int(rect.maxX*factor))
            let y0 = max(0, Int(rect.minY*factor)), y1 = min(h, Int(rect.maxY*factor))
            let step = max(1, Int(sqrt(Double(max(0,x1-x0)*max(0,y1-y0)) / 5500.0)))
            var pixels = [(Int, Int)]()
            for y in stride(from: y0, to: y1, by: step) {
                for x in stride(from: x0, to: x1, by: step) {
                    let offset = (y*w+x)*4
                    let dr = Int(p[offset])-bg[0], dg = Int(p[offset+1])-bg[1], db = Int(p[offset+2])-bg[2]
                    pixels.append((dr*dr + dg*dg + db*db, offset))
                }
            }
            pixels.sort { $0.0 > $1.0 }
            let sample = pixels.prefix(max(1, pixels.count/20))
            guard let last = sample.last, last.0 > 1600 else { return fallback }
            var result = "#"
            for c in 0...2 {
                let values = sample.map { Int(p[$0.1+c]) }.sorted()
                result += String(format: "%02X", values[values.count / 2])
            }
            return result
        }
        return (request.results ?? []).compactMap { box in
            guard let text = box.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let b = box.boundingBox
            let rect = CGRect(x: info.width * b.minX, y: info.height * (1-b.maxY),
                              width: info.width * b.width, height: info.height * b.height)
                .insetBy(dx: -0.7, dy: -0.6).intersection(info.bounds)
            guard rect.width > 1, rect.height > 1 else { return nil }
            let fill = background(rect)
            let rgb = Int(fill.dropFirst(), radix: 16) ?? 0xffffff
            return Line(text: text, x: rect.minX, y: rect.minY, w: rect.width, h: rect.height,
                        size: max(3, rect.height * 0.86), color: ink(rect, rgb),
                        font: "OCR", fill: fill)
        }
    }
}
