import SwiftUI

/// A selection represents existing PDF lines in reading order. Input line breaks
/// are explicit slots. Blank slots clear just that line and never shift neighbours.
struct BatchDraft: Identifiable {
    let id = UUID()
    let rows: [PageItem]
    let originals: [Line?]
    var text: String
    var allowFallback = false

    init(rows: [PageItem], page: PageInfo) {
        self.rows = rows
        originals = rows.map { item in page.lines.first(where: { item.edit.matches($0) }) }
        text = rows.map { $0.edit.text }.joined(separator: "\n")
    }

    static func split(_ input: String, count: Int) -> [String] {
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        var values = normalized.components(separatedBy: "\n")
        // Most text editors include one final newline on copy.
        if values.count == count + 1 && values.last == "" { values.removeLast() }
        return values
    }

    var values: [String] { Self.split(text, count: rows.count) }
    var hasScan: Bool { rows.contains { $0.edit.mode == "cover" } }
    var modified: Bool { values != rows.map { $0.edit.text } }
    var valid: Bool {
        values.count == rows.count && modified && (!hasScan || allowFallback)
    }
    var changeCount: Int {
        zip(rows, values).filter { $0.0.edit.text != $0.1 }.count
    }
    var clearCount: Int {
        zip(rows, values).filter { !$0.0.edit.text.isEmpty && $0.1.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }
    var typography: String {
        let styles = Set(originals.compactMap { line -> String? in
            guard let line else { return nil }
            let size = Double(line.size).formatted(.number.precision(.fractionLength(0...2)))
            return "\(line.font) · \(size) pt"
        })
        if hasScan { return "扫描文字的字体与字号为估计值" }
        if styles.count == 1, let style = styles.first { return style }
        return "保留各行的原字体和字号"
    }

    /// Keep unrelated edits and their draw order. Restore an exact original
    /// by deleting its patch. The caller commits the entire result atomically.
    func replacing(in current: [Edit]) -> [Edit] {
        guard valid else { return current }
        var next = current
        let strings = values
        for (i, row) in rows.enumerated() {
            let value = strings[i]
            guard value != row.edit.text else { continue }
            var e = row.edit
            let old = next.firstIndex { $0.id == e.id }
            if e.mode == "replace" && value == e.original {
                if let old { next.remove(at: old) }
                continue
            }
            e.text = value
            e.preserveStyle = true
            e.allowFallback = allowFallback
            e.batchRow = i + 1
            e.font = "auto"
            if let original = originals[i] {
                e.size = original.size
                e.color = original.color
            }
            if let old { next[old] = e } else { next.append(e) }
        }
        return next
    }
}

extension PageItem {
    var canBatch: Bool {
        (edit.mode == "replace" || (edit.mode == "cover" && !edit.original.isEmpty)) &&
            !edit.text.contains(where: { $0.isNewline })
    }
    func selected(by bounds: CGRect) -> Bool {
        let common = rect.intersection(bounds)
        return canBatch && !common.isNull && common.height >= rect.height * 0.45 &&
               common.width >= min(rect.width * 0.22, max(2, rect.height * 0.65))
    }
}

extension Workspace {
    @discardableResult
    func startBatch(_ rows: [PageItem]) -> Bool {
        guard !compare, confirmDiscard(false) else { return false }
        let allowed = rows.filter(\.canBatch)
        resetSelection()
        tool = .batch
        query = ""
        if !allowed.isEmpty { batch = BatchDraft(rows: allowed, page: pageInfo) }
        return true
    }

    func pickBatch(_ row: PageItem, reveal: Bool = false) {
        guard row.canBatch else {
            error = "请选择 PDF 中的原有文字行。新增文本框或已换行的内容可以单独编辑。"
            return
        }
        var ids = Set(batch?.rows.map(\.id) ?? [])
        if !ids.insert(row.id).inserted { ids.remove(row.id) }
        guard startBatch(items.filter { ids.contains($0.id) }) else { return }
        if reveal { scrollTo = row.rect }
    }

    func selectRegion(_ area: CGRect) {
        let chosen = items.filter { $0.selected(by: area) }
        if chosen.isEmpty {
            error = pageInfo.lines.isEmpty && !useOCR
                ? "未找到可选文字。扫描页可先点「识别本页文字」，再框选识别结果。"
                : "没有选中文字行。请拖动鼠标，让选框经过要修改的文字。"
            return
        }
        startBatch(chosen)
    }
}

struct BatchInspector: View {
    var model: Workspace
    @Binding var batch: BatchDraft

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { if model.confirmDiscard(false) { model.resetSelection() } } label: {
                    Image(systemName: "chevron.left")
                }.buttonStyle(.borderless).help("返回本页文字")
                Text("多行替换").font(.title3.weight(.semibold))
                Spacer()
                Text("已选 \(batch.rows.count) 行").foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("原文").font(.headline)
                        Spacer()
                        Text("点击纸面文字增减行").font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(batch.rows.enumerated()), id: \.element.id) { n, item in
                                HStack(spacing: 8) {
                                    Text("\(n+1)").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                        .frame(minWidth: 14, alignment: .trailing)
                                    Text(item.label).lineLimit(1).truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button { model.pickBatch(item) } label: {
                                        Image(systemName: "minus.circle")
                                    }.buttonStyle(.borderless).help("从选区移除第 \(n+1) 行")
                                        .accessibilityLabel("移除第 \(n+1) 行")
                                }.frame(height: 19).help(item.label)
                            }
                        }.padding(.trailing, 4)
                    }.frame(height: min(CGFloat(batch.rows.count) * 25, 156))
                    Divider()
                    HStack {
                        Text("新文字").font(.headline)
                        Spacer()
                        Text("\(batch.values.count) / \(batch.rows.count) 行")
                            .monospacedDigit().foregroundStyle(batch.values.count == batch.rows.count ? Color.secondary : .orange)
                    }
                    TextInput(text: $batch.text, batchMode: true)
                        .frame(height: max(132, min(208, CGFloat(batch.rows.count) * 19 + 36)))
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.28)))
                    advice
                    Divider()
                    Label(batch.typography, systemImage: batch.hasScan ? "text.viewfinder" : "lock")
                        .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    Toggle("允许替代字体", isOn: $batch.allowFallback)
                    Text(batch.hasScan ? "扫描件没有可读取的原字体。请允许替代字体后核对预览。" :
                            batch.allowFallback ? "仅在原字体不可用时替换字形，字号保持不变。" :
                            "缺字或空间不足时会提示，不会自动换字体或缩小字号。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            Divider()
            HStack {
                Button("取消") { model.resetSelection() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("全部替换") { model.apply() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).disabled(!batch.valid)
            }.controlSize(.large).padding(16)
        }
    }

    @ViewBuilder private var advice: some View {
        Group {
            if batch.values.count != batch.rows.count {
                Text("请输入 \(batch.rows.count) 行，每行对应一行原文。需要清除的行请留空。")
                    .foregroundStyle(.orange)
            } else if batch.clearCount > 0 {
                Text("将清除 \(batch.clearCount) 行文字。其他行的位置不变。").foregroundStyle(.orange)
            } else if batch.modified {
                Text("将修改 \(batch.changeCount) 行，可一次撤销。").foregroundStyle(.secondary)
            } else {
                Text("可直接粘贴整段文字，每行对应上方一行原文。").foregroundStyle(.secondary)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
