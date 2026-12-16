import SwiftUI
import UniformTypeIdentifiers

struct BulkRule: Equatable {
    var find = ""
    var replacement = ""
    var caseSensitive = true
    var allowFallback = false

    static func normalize(_ input: String) -> String {
        input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }
    var needle: String {
        var text = Self.normalize(find)
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }
    var lines: Int { needle.components(separatedBy: "\n").count }
    var output: String {
        var text = Self.normalize(replacement)
        if text.hasSuffix("\n") && text.components(separatedBy: "\n").count == lines + 1 {
            text.removeLast()
        }
        return text
    }
    var validation: String? {
        if needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请输入要查找的文字。" }
        if needle.components(separatedBy: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "请去掉查找内容中的空行。"
        }
        if !output.isEmpty && output.components(separatedBy: "\n").count != lines {
            return "替换内容应为 \(lines) 行，或全部留空以删除匹配项。"
        }
        if needle == output { return "原文与新文字相同，请修改替换内容。" }
        return nil
    }
}

struct BulkPreviewItem: Identifiable {
    let id: UUID
    let name: String
    let original: URL
    let result: URL
    let pages: [Int]
}

struct BulkFile: Identifiable {
    let id = UUID()
    let source: URL
    var report: Engine.BulkResult?
    var preview: BulkPreviewItem?
    var failure: String?
    var exported: URL?
    var exportFailure: String?
    var finished: Bool { report != nil || failure != nil }
    var ready: Bool { preview != nil && failure == nil }
    var summary: String {
        if let failure {
            let count = report?.count ?? 0
            return (count > 0 ? "\(count) 处 · " : "") + failure
        }
        guard let r = report else { return source.deletingLastPathComponent().lastPathComponent }
        if r.pageCount > 0 && r.skippedPages.count == r.pageCount { return "未找到文字层，可在单文件模式下识别扫描页" }
        var text = r.count > 0 ? "匹配 \(r.count) 处，涉及 \(r.pages.count) 页" : "共 \(r.pageCount) 页，未找到匹配文字"
        if !r.skippedPages.isEmpty { text += " · 跳过 \(r.skippedPages.count) 个无文字页" }
        return text
    }

    func inspect(_ rule: BulkRule, root: URL) -> BulkFile {
        var row = self
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let original = folder.appendingPathComponent("original.pdf")
        let dst = folder.appendingPathComponent("preview.pdf")
        let fm = FileManager.default
        do {
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw Problem("文件不可读，请检查文件位置。") }
            try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try fm.copyItem(at: source, to: original)
            let report = try Engine.bulk(original, to: dst, find: rule.needle, replacement: rule.output,
                                         caseSensitive: rule.caseSensitive, allowFallback: rule.allowFallback)
            row.report = report
            if !report.ok {
                row.failure = report.error ?? "处理失败，请检查文档和查找内容。"
            } else if report.count > 0 {
                row.preview = BulkPreviewItem(id: id, name: source.lastPathComponent, original: original,
                                              result: dst, pages: report.pages)
            }
        } catch { row.failure = error.localizedDescription }
        if row.preview == nil { try? fm.removeItem(at: folder) }
        return row
    }

    // Create a private output folder. FileManager doesn't overwrite existing
    // targets, even if an external writer creates one between two calls.
    static func newFolder(in parent: URL, base: String = "PDF 批量替换结果") throws -> URL {
        let fm = FileManager.default
        for i in 1...10000 {
            let name = i == 1 ? base : "\(base) \(i)"
            let dst = parent.appendingPathComponent(name, isDirectory: true)
            do {
                try fm.createDirectory(at: dst, withIntermediateDirectories: false)
                return dst
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw Problem("无法创建新的结果文件夹，请另选位置。")
    }

    func writeCopy(to parent: URL) -> BulkFile {
        guard let preview else { return self }
        var row = self
        row.exportFailure = nil
        row.exported = nil
        let name = source.lastPathComponent
        var url = parent.appendingPathComponent(name)
        do {
            do {
                try FileManager.default.copyItem(at: preview.result, to: url)
            } catch CocoaError.fileWriteFileExists {
                // Let the destination filesystem decide which names collide.
                let folder = try Self.newFolder(in: parent, base: "同名文件")
                url = folder.appendingPathComponent(name)
                try FileManager.default.copyItem(at: preview.result, to: url)
            }
            row.exported = url
        } catch {
            row.exportFailure = error.localizedDescription
        }
        return row
    }
}

@Observable @MainActor
final class BulkWorkspace {
    var active = false
    var files = [BulkFile]()
    var rule = BulkRule() {
        didSet { if rule != oldValue { invalidate() } }
    }
    var operation: String?
    var currentID: UUID?
    var completed = 0
    var total = 0
    var cancelRequested = false
    var stopped = false
    var folder: URL?
    var error: String?
    var preview: BulkPreviewItem?
    @ObservationIgnored private var temp: URL?
    var running: Bool { operation != nil }
    var ready: [BulkFile] { files.filter(\.ready) }
    var saved: Int { files.filter { $0.exported != nil }.count }
    var checked: Bool { !files.isEmpty && files.allSatisfy(\.finished) }
    var canScan: Bool { !files.isEmpty && rule.validation == nil && !running }
    var canSave: Bool { checked && !ready.isEmpty && !running }
    var totalMatches: Int { ready.reduce(0) { $0 + ($1.report?.count ?? 0) } }
    var failed: Int { files.filter { $0.failure != nil }.count }
    var noMatches: Int { files.filter { $0.report?.count == 0 && $0.failure == nil }.count }

    func cleanUp() {
        if let temp { try? FileManager.default.removeItem(at: temp) }
        temp = nil
    }

    func invalidate() {
        guard !running else { return }
        if temp != nil || files.contains(where: \.finished) {
            files = files.map { BulkFile(source: $0.source) }
            preview = nil
            cleanUp()
        }
        folder = nil
        stopped = false
        error = nil
    }

    func add(_ urls: [URL]) {
        guard !running else { return }
        var existing = Set(files.map(\.source))
        let new = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }
            .map { $0.resolvingSymlinksInPath().standardizedFileURL }
            .filter { existing.insert($0).inserted }
        if new.isEmpty {
            error = "未添加文件。请选择尚未导入的 PDF。"
            return
        }
        error = nil
        folder = nil
        files.append(contentsOf: new.map { BulkFile(source: $0) })
    }

    func remove(_ row: BulkFile) {
        guard !running else { return }
        files.removeAll { $0.id == row.id }
        if let temp { try? FileManager.default.removeItem(at: temp.appendingPathComponent(row.id.uuidString)) }
        if files.isEmpty { invalidate() }
    }
    func clear() {
        guard !running else { return }
        files.removeAll()
        invalidate()
    }
    func choose() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "添加文件"
        if panel.runModal() == .OK { add(panel.urls) }
    }
    func scan() {
        guard canScan else { return }
        invalidate()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZJBulk-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { self.error = error.localizedDescription; return }
        temp = root
        let rule = rule
        run("正在检查", rows: files) { row in row.inspect(rule, root: root) }
    }
    func chooseExport() {
        guard canSave else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "导出 \(ready.count) 份"
        panel.message = "将在「PDF 批量替换结果」中按原文件名导出副本。重名的副本会分开放在不同文件夹。"
        if panel.runModal() == .OK, let parent = panel.url { export(to: parent) }
    }
    func export(to parent: URL) {
        guard canSave else { return }
        do {
            let dest = try BulkFile.newFolder(in: parent)
            folder = dest
            for i in files.indices { files[i].exported = nil; files[i].exportFailure = nil }
            run("正在导出", rows: ready) { row in row.writeCopy(to: dest) }
        } catch { self.error = error.localizedDescription }
    }

    private func run(_ message: String, rows: [BulkFile], work: @escaping @Sendable (BulkFile) -> BulkFile) {
        operation = message
        total = rows.count
        completed = 0
        error = nil
        cancelRequested = false; stopped = false
        Task {
            for row in rows {
                if cancelRequested { stopped = true; break }
                currentID = row.id
                let result = await Task.detached(priority: .userInitiated) { work(row) }.value
                if let i = files.firstIndex(where: { $0.id == row.id }) { files[i] = result }
                completed += 1
            }
            currentID = nil
            operation = nil
            cancelRequested = false
        }
    }
}
