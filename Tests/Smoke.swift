import Foundation
import PDFKit

// Uses only a private copy of the built-in demo. The second page has no text.
@main
struct Smoke {
    static func main() {
        do { try run() }
        catch {
            print("验证未完成", error)
            exit(1)
        }
    }
    static func run() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let src = dir.appendingPathComponent("样本.pdf")
        let dst = dir.appendingPathComponent("导出结果.pdf")
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: src)
        let before = try Data(contentsOf: src)
        print("读取 PDF")
        let session = try Session.open(src)
        defer { session.cleanUp() }
        precondition(session.pageCount == 2)
        guard let line = session.info.lines.first(where: { $0.text == "南岸码头东门" }) else {
            throw Problem("示例 PDF 文字提取失败")
        }
        var change = Edit(0, line, mode: "replace")
        change.text = "公园北门"
        let scan = try Engine.inspect(session.input, 1)
        precondition(scan.lines.isEmpty)
        print("调用 Vision 识别扫描页")
        let boxes = try Engine.recognize(session.input, 1, scan)
        guard let title = boxes.first(where: { $0.text.contains("出发前") }) else {
            throw Problem("识别扫描页失败")
        }
        print("OCR", boxes.count, title.color, title.fill ?? "")
        var cover = Edit(1, title, mode: "cover")
        cover.text = "出发前的清单"
        let note = Line(text: "Test", x: 300, y: 15, w: 70, h: 16, size: 11, color: "#554433", font: "sans")
        let added = Edit(0, note, mode: "add")
        let result = try Engine.render(session, [change, cover, added])
        try session.export(result, to: dst)
        precondition(tryRead(result) == tryRead(dst))
        let pdf = PDFDocument(url: dst)!
        let native = pdf.page(at: 0)!.string ?? ""
        precondition(native.contains("公园北门") && !native.contains("南岸码头东门") && native.contains("Test"))
        precondition(pdf.page(at: 1)?.string?.contains("出发前的清单") == true)
        let link = dir.appendingPathComponent("指向原件的链接.pdf")
        try fm.createSymbolicLink(at: link, withDestinationURL: src)
        for url in [src, link] {
            do {
                try session.export(result, to: url)
                fatalError("原件保护失败")
            } catch let error as Problem {
                precondition(error.message.contains("保留原件"))
            }
        }
        precondition(tryRead(src) == before)
        let bad = dir.appendingPathComponent("损坏.pdf")
        try Data("bad".utf8).write(to: bad)
        do {
            let broken = try Session.open(bad)
            broken.cleanUp()
            fatalError("未检测到无效 PDF")
        } catch { print("损坏文件已拦截") }
        print("PASS — 识别、双页修改、插入文本、导出、PDFKit 重新打开和原件保护")
    }
    static func tryRead(_ url: URL) -> Data { try! Data(contentsOf: url) }
}
