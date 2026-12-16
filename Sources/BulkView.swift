import SwiftUI

struct BulkWorkspaceView: View {
    @Bindable var bulk: BulkWorkspace

    private var status: String {
        if let operation = bulk.operation {
            return "\(operation)  \(bulk.completed) / \(bulk.total)"
        }
        if bulk.folder != nil {
            let failures = bulk.files.filter { $0.exportFailure != nil }.count
            return (bulk.stopped ? "已停止 · " : "") + "已导出 \(bulk.saved) 份" + (failures > 0 ? " · \(failures) 份写入失败" : "")
        }
        if bulk.stopped { return "已停止。再次检查可重新生成全部预览。" }
        if bulk.checked {
            var parts = ["可导出 \(bulk.ready.count) 份", "共替换 \(bulk.totalMatches) 处"]
            if bulk.noMatches > 0 { parts.append("\(bulk.noMatches) 份无匹配") }
            if bulk.failed > 0 { parts.append("\(bulk.failed) 份失败") }
            return parts.joined(separator: " · ")
        }
        return "仅在本机处理，另存副本"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { bulk.active = false } label: { Label("返回", systemImage: "chevron.left") }
                    .help("返回单文件编辑，保留批量设置")
                Text("多文件批量替换").font(.title2.weight(.semibold))
                Spacer()
                Button { bulk.choose() } label: { Label("添加 PDF…", systemImage: "plus") }
            }.disabled(bulk.running).controlSize(.large).padding(.horizontal, 20).frame(height: 60)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Text("文件列表").font(.headline)
                        Text("\(bulk.files.count) 份").foregroundStyle(.secondary)
                        Spacer()
                        if !bulk.files.isEmpty { Button("清空列表") { bulk.clear() }.buttonStyle(.link) }
                    }.padding(.horizontal, 20).frame(height: 42)
                    Divider()
                    if bulk.files.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "doc.on.doc").font(.system(size: 40)).foregroundStyle(.secondary)
                            Text("把多份 PDF 拖到这里").font(.title3.weight(.semibold))
                            Text("也可以在打开窗口中按住 ⌘ 多选文件。")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("选择 PDF…") { bulk.choose() }.controlSize(.large)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(bulk.files) { row in
                                    BulkRow(row: row, working: bulk.currentID == row.id, nameConflict:
                                                bulk.files.contains { $0.id != row.id && $0.source.lastPathComponent == row.source.lastPathComponent },
                                            show: { bulk.preview = row.preview }, remove: { bulk.remove(row) })
                                    Divider().padding(.leading, 52)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                Divider()
                BulkRuleView(bulk: bulk).frame(width: 356)
            }.disabled(bulk.running)
            Divider()
            HStack(spacing: 12) {
                if bulk.running {
                    ProgressView().controlSize(.small)
                } else if bulk.folder != nil {
                    Image(systemName: "folder.badge.checkmark").foregroundStyle(Color.accentColor)
                }
                Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if let folder = bulk.folder, !bulk.running {
                    Button("在访达中显示") { NSWorkspace.shared.open(folder) }.buttonStyle(.link)
                }
                Spacer(minLength: 8)
                if bulk.running {
                    Button(bulk.cancelRequested ? "正在停止…" : "停止") { bulk.cancelRequested = true }
                        .disabled(bulk.cancelRequested).help("当前文件处理完成后停止")
                } else {
                    if bulk.checked {
                        Button("重新检查") { bulk.scan() }.disabled(!bulk.canScan)
                        Button("导出 \(bulk.ready.count) 份副本…") { bulk.chooseExport() }
                            .buttonStyle(.borderedProminent).disabled(!bulk.canSave)
                    } else {
                        Button("检查并预览") { bulk.scan() }.buttonStyle(.borderedProminent)
                            .disabled(!bulk.canScan)
                    }
                }
            }.controlSize(.large).padding(.horizontal, 20).frame(height: 60)
        }
        .sheet(item: $bulk.preview) { item in
            BulkPreview(name: item.name, original: item.original, result: item.result, pages: item.pages)
        }
        .alert("无法完成批量操作", isPresented: Binding(get: { bulk.error != nil },
                                                    set: { if !$0 { bulk.error = nil } })) {
            Button("好") { bulk.error = nil }
        } message: { Text(bulk.error ?? "") }
    }
}

private struct BulkRow: View {
    let row: BulkFile
    let working: Bool
    let nameConflict: Bool
    let show, remove: () -> Void

    var body: some View {
        let failed = row.failure != nil || row.exportFailure != nil
        HStack(spacing: 12) {
            if working { ProgressView().controlSize(.small).frame(width: 22) }
            else {
                Image(systemName: failed ? "exclamationmark.triangle" :
                        row.exported != nil ? "checkmark.circle.fill" : row.ready ? "doc.text.magnifyingglass" : "doc.text")
                    .font(.title2).frame(width: 22)
                    .foregroundStyle(failed ? Color.orange : row.ready ? Color.accentColor : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(row.source.lastPathComponent).font(.body.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                if nameConflict && row.finished {
                    Text(row.source.deletingLastPathComponent().path).font(.caption).lineLimit(1)
                        .truncationMode(.head).foregroundStyle(.secondary)
                }
                Text(row.exportFailure ?? (row.exported.map { url in
                    let folder = nameConflict ? url.deletingLastPathComponent().lastPathComponent + "/" : ""
                    return "已导出 " + folder + url.lastPathComponent
                } ?? row.summary))
                    .font(.callout).foregroundStyle(failed ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).help(row.source.path)
            if row.ready { Button("预览", action: show) }
            Button(action: remove) { Image(systemName: "xmark.circle").foregroundStyle(.secondary) }
                .buttonStyle(.borderless).help("从列表移除，不会删除文件")
                .accessibilityLabel("移除 " + row.source.lastPathComponent)
        }.padding(.vertical, 13).padding(.horizontal, 18)
    }
}

private struct BulkRuleView: View {
    @Bindable var bulk: BulkWorkspace
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("查找原文").font(.headline)
                field($bulk.rule.find, label: "查找原文", focus: true)
                HStack {
                    Text("替换为").font(.headline)
                    Spacer()
                    if !bulk.rule.needle.isEmpty && bulk.rule.lines > 1 {
                        Text("\(bulk.rule.lines) 行整段匹配").font(.caption).foregroundStyle(.secondary)
                    }
                }
                field($bulk.rule.replacement, label: "替换为", focus: false)
                Group {
                    if let reason = bulk.rule.validation, !bulk.rule.find.isEmpty {
                        Text(reason).foregroundStyle(.orange)
                    } else if !bulk.rule.needle.isEmpty && bulk.rule.output.isEmpty {
                        Text("替换内容为空，匹配的文字将被删除。").foregroundStyle(.orange)
                    } else {
                        Text("单行查找匹配行内文字。粘贴多行时，仅替换连续匹配的整段。").foregroundStyle(.secondary)
                    }
                }.font(.callout).fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("区分大小写", isOn: $bulk.rule.caseSensitive)
                Toggle("允许替代字体", isOn: $bulk.rule.allowFallback)
                Text(bulk.rule.allowFallback ? "保留字号，原字体缺字时允许替代。无文字层的页面会跳过。" :
                     "保留各行字体和字号。缺字或空间不足的文件将单独提示。无文字层的页面会跳过。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }
    func field(_ text: Binding<String>, label: String, focus: Bool) -> some View {
        TextInput(text: text, batchMode: true, focusOnAppear: focus, fieldName: label)
            .frame(height: 132)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.28)))
    }
}
