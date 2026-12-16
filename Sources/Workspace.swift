import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
    case select = "修改文字", batch = "多行替换", cover = "框选覆盖", add = "添加文字"
    var id: Self { self }
    var icon: String {
        switch self {
        case .select: "cursorarrow"
        case .batch: "text.alignleft"
        case .cover: "rectangle.dashed"
        case .add: "textformat"
        }
    }
    var hint: String {
        switch self {
        case .select: "点击改一行，拖框改多行"
        case .batch: "拖框选多行，点选可增减行"
        case .cover: "拖出矩形，覆盖框内的文字和图像"
        case .add: "点击空白处，或拖出一个文本框"
        }
    }
}

@MainActor @Observable
final class Workspace {
    let bulk = BulkWorkspace()
    var session: Session?
    var original: CGPDFDocument?
    var rendered: CGPDFDocument?
    var page = 0
    var pageInfo = PageInfo(width: 595, height: 842, lines: [])
    var items = [PageItem]()
    var tool = Tool.select
    var busy: String?
    var error: String?
    var zoom: CGFloat = 0
    var compare = false
    var showOutlines = false
    var query = ""
    var batch: BatchDraft?
    @ObservationIgnored private var widths: [String: CGFloat] = [:]
    var draft: Edit?
    var initial: Edit?
    var draftSource = ""
    var edits = [Edit]()
    var undoStack = [[Edit]]()
    var redoStack = [[Edit]]()
    var saved = [Edit]()
    var lastExport: URL?
    var preview: URL?
    var scrollTo: CGRect?
    var focusSearch = 0
    @ObservationIgnored private var infoCache = [Int:PageInfo]()
    @ObservationIgnored private var scanCache = [Int:[Line]]()

    var canWork: Bool { session != nil && busy == nil }
    var isDirty: Bool { edits != saved || hasDraft }
    var hasDraft: Bool {
        if let batch { return batch.modified }
        guard let d = draft else { return false }
        return d != initial || (d.mode == "cover" && d.original.isEmpty && !edits.contains(where: { $0.id == d.id }))
    }
    var canApply: Bool {
        if let batch { return batch.valid }
        guard let d = draft else { return false }
        return hasDraft && (d.mode != "add" || !d.text.isEmpty) && d.size > 0 && d.size <= 999
    }
    var currentPDF: CGPDFDocument? { compare ? original : rendered }
    var useOCR: Bool { scanCache[page] != nil }
    var name: String {
        guard let source = session?.source else { return "纸间 PDF" }
        return source == Bundle.main.url(forResource: "Sample", withExtension: "pdf") ? "城市漫步计划 · 示例" : source.lastPathComponent
    }

    private func perform<T>(_ label: String, _ work: @escaping () throws -> T,
                            success: @escaping (T) -> Void) {
        guard busy == nil else { return }
        busy = label
        error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async {
                self.busy = nil
                switch result {
                case .success(let value): success(value)
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }

    func confirmDiscard(_ all: Bool) -> Bool {
        guard busy == nil, !bulk.running else { NSSound.beep(); return false }
        guard all ? isDirty : hasDraft else { return true }
        let dialog = NSAlert()
        dialog.messageText = all ? "要放弃未导出的修改吗？" : "要放弃当前输入吗？"
        dialog.informativeText = all ? "原 PDF 不受影响。要保留修改，请先返回并导出副本。" : "这次输入还没有应用。之前已应用的修改会保留。"
        dialog.addButton(withTitle: "返回编辑")
        dialog.addButton(withTitle: "放弃修改")
        dialog.buttons.last?.hasDestructiveAction = true
        return dialog.runModal() == .alertSecondButtonReturn
    }

    func openFiles(_ urls: [URL]) {
        guard busy == nil, !bulk.running, !urls.isEmpty else { return }
        let pdfs = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }
        if bulk.active || pdfs.count > 1 {
            bulk.active = true
            bulk.add(pdfs)
        } else if let url = pdfs.first { open(url) }
        else { error = "请选择一个或多个 PDF 文件。" }
    }

    func chooseFile() {
        guard busy == nil else { return }
        if bulk.active { bulk.choose(); return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.pdf]
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.prompt = "打开"
        if p.runModal() == .OK { openFiles(p.urls) }
    }

    func open(_ url: URL) {
        guard confirmDiscard(true) else { return }
        perform("正在打开 PDF…", { try Session.open(url) }) { [self] file in
            guard let pdf = CGPDFDocument(file.input as CFURL) else {
                file.cleanUp()
                error = "读取失败。请重新选择文件。"
                return
            }
            let old = session
            session = file
            original = pdf
            rendered = pdf
            preview = file.input; widths = [:]
            page = 0
            pageInfo = file.info
            infoCache = [0:file.info]
            scanCache = [:]
            edits = []; saved = []; redoStack = []; undoStack = []
            lastExport = nil; zoom = 0; query = ""; showOutlines = false
            resetSelection()
            rebuildItems()
            old?.cleanUp()
        }
    }

    func closeDocument() {
        guard confirmDiscard(true) else { return }
        let old = session
        resetSelection()
        session = nil; original = nil; rendered = nil; preview = nil
        edits = []; saved = []; undoStack = []; redoStack = []
        items = []; scanCache = [:]; infoCache = [:]; pageInfo.lines = []
        old?.cleanUp()
    }

    func navigate(_ index: Int) {
        guard let file = session, (0..<file.pageCount).contains(index),
              index != page, confirmDiscard(false) else { return }
        func switchPage(_ data: PageInfo) {
            page = index; pageInfo = data
            infoCache[index] = data
            query = ""
            resetSelection()
            rebuildItems()
        }
        if let cached = infoCache[index] { switchPage(cached) }
        else { perform("正在读取第 \(index+1) 页…", { try Engine.inspect(file.input, index) }, success: switchPage) }
    }

    func recognize() {
        guard let file = session, confirmDiscard(false) else { return }
        let index = page, data = pageInfo
        perform("正在本机识别本页文字…", { try Engine.recognize(file.input, index, data) }) { [self] lines in
            // Retain native text where it already exists, so the OCR result never masks it.
            let extra = lines.filter { scan in
                !data.lines.contains { l in
                    let common = scan.rect.intersection(l.rect)
                    return !common.isNull && common.width * common.height > 0.35 * scan.w * scan.h
                }
            }
            if extra.isEmpty {
                error = data.lines.isEmpty ? "没有识别出文字。可用「框选覆盖」在页面上拖出需要修改的区域。" : "未识别到其他文字。可直接点选已有文字，或使用「框选覆盖」。"
                return
            }
            scanCache[index] = extra
            resetSelection()
            rebuildItems()
        }
    }

    func rebuildItems() {
        let local = edits.filter { $0.page == page }
        var rows = local.map { PageItem(id: $0.id.uuidString, edit: $0, modified: true, width: widths[$0.id.uuidString]) }
        let lines = pageInfo.lines + (scanCache[page] ?? [])
        for (i,line) in lines.enumerated() {
            if local.contains(where: { edit in
                if edit.mode == "replace" && edit.matches(line) { return true }
                guard edit.mode == "cover" else { return false }
                let overlap = edit.rect.intersection(line.rect)
                return !overlap.isNull && overlap.width*overlap.height >= line.w*line.h*0.65
            }) { continue }
            let edit = Edit(page, line, mode: line.font == "OCR" ? "cover" : "replace")
            rows.append(PageItem(id: "p\(page)-\(i)", edit: edit, modified: false))
        }
        items = rows.sorted {
            if $0.rect.midY.rounded() == $1.rect.midY.rounded() { return $0.rect.minX < $1.rect.minX }
            return $0.rect.midY < $1.rect.midY
        }
    }

    func select(_ item: PageItem, reveal: Bool = false) {
        if tool == .batch { pickBatch(item, reveal: reveal); return }
        guard !compare, item.edit.id != draft?.id, confirmDiscard(false) else { return }
        resetSelection()
        draft = item.edit
        initial = item.edit
        draftSource = pageInfo.lines.first(where: { item.edit.matches($0) })?.font ?? ""
        scrollTo = reveal ? item.rect : nil
    }

    func drawBox(_ area: CGRect) {
        guard !compare, tool == .cover || tool == .add, confirmDiscard(false) else { return }
        var r = area
        if (r.width < 4 || r.height < 4) && tool == .add {
            r = CGRect(x: min(r.minX, max(0, pageInfo.width-64)),
                       y: max(0, min(r.minY-8, pageInfo.height-24)), width: 200, height: 24)
        }
        r = r.intersection(pageInfo.bounds)
        guard r.width >= 4, r.height >= 4 else { error = "框选范围太小。请拖出完整的文字区域。"; return }
        let line = Line(text: "", x: r.minX, y: r.minY, w: r.width, h: r.height,
                        size: min(14, max(3, (r.height * 0.8).rounded())), color: "#111111", font: "")
        let edit = Edit(page, line, mode: tool == .add ? "add" : "cover")
        draft = edit; initial = edit; draftSource = ""
        tool = .select; scrollTo = nil
    }

    func chooseTool(_ target: Tool) {
        guard target != tool else { return }
        if target == .batch {
            let selected = items.filter { $0.edit.id == draft?.id }
            startBatch(selected)
            return
        }
        guard confirmDiscard(false) else { return }
        resetSelection()
        tool = target
    }

    func resetSelection() {
        draft = nil; initial = nil; draftSource = ""; batch = nil
        tool = .select; compare = false; scrollTo = nil
    }

    func apply(andExport: Bool = false) {
        if let batch {
            guard batch.valid else { return }
            change(batch.replacing(in: edits), .apply, export: andExport)
            return
        }
        guard var edit = draft, canApply else { return }
        edit.batchRow = nil
        if edit.preserveStyle == true && edit.mode == "replace" && edit.text == edit.original {
            if edits.contains(where: { $0.id == edit.id }) {
                change(edits.filter { $0.id != edit.id }, .apply, export: andExport)
            } else {
                resetSelection()
                if andExport { exportCopy() }
            }
            return
        }
        var next = edits.filter { $0.id != edit.id }
        if let old = edits.firstIndex(where: { $0.id == edit.id }) {
            next.insert(edit, at: old)
        } else { next.append(edit) }
        change(next, .apply, export: andExport)
    }
    func restore() {
        guard let id = draft?.id else { return }
        change(edits.filter { $0.id != id }, .apply)
    }
    func undo() {
        guard let next = undoStack.last, confirmDiscard(false) else { return }
        change(next, .undo)
    }
    func redo() {
        guard let next = redoStack.last, confirmDiscard(false) else { return }
        change(next, .redo)
    }
    private enum Step { case apply, undo, redo }
    private func change(_ next: [Edit], _ step: Step, export: Bool = false) {
        guard let file = session else { return }
        perform("正在生成预览…", { try Engine.renderPreview(file, next) }) { [self] result in
            let url = result.url
            guard let pdf = CGPDFDocument(url as CFURL) else { error = "无法预览本次修改。"; return }
            switch step {
            case .apply: undoStack.append(edits); redoStack.removeAll()
            case .undo: _ = undoStack.popLast(); redoStack.append(edits)
            case .redo: _ = redoStack.popLast(); undoStack.append(edits)
            }
            if undoStack.count > 100 { undoStack.removeFirst() }
            let previous = preview
            rendered = pdf; preview = url; edits = next; widths = result.widths
            resetSelection()
            rebuildItems()
            if !query.isEmpty && !items.contains(where: { $0.label.localizedCaseInsensitiveContains(query) }) {
                query = ""
            }
            if let previous, previous != file.input, previous != url {
                try? FileManager.default.removeItem(at: previous)
            }
            if export { exportCopy() }
        }
    }
    func exportCopy() {
        guard let file = session, let preview, busy == nil else { return }
        if hasDraft {
            if canApply { apply(andExport: true) }
            else { error = "请完成或取消正在编辑的内容。" }
            return
        }
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.canCreateDirectories = true
        p.prompt = "导出"
        p.message = "默认保留原文件名，请选择其他文件夹保存副本。"
        if let lastExport { p.directoryURL = lastExport.deletingLastPathComponent() }
        p.nameFieldStringValue = file.source.lastPathComponent
        guard p.runModal() == .OK, let url = p.url else { return }
        perform("正在导出副本…", { try file.export(preview, to: url) }) { [self] _ in
            saved = edits
            lastExport = url
            compare = false
        }
    }

    func search() {
        guard confirmDiscard(false) else { return }
        resetSelection()
        focusSearch += 1
    }
}
