import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @Bindable var model: Workspace
    @State private var targeted = false
    var body: some View {
        ZStack {
            if model.bulk.active { BulkWorkspaceView(bulk: model.bulk) }
            else if model.session == nil { welcome }
            else {
                HStack(spacing: 0) {
                    GeometryReader { geo in
                        let fit = max(0.01, (geo.size.width-68) / model.pageInfo.width)
                        let scale = model.zoom == 0 ? fit : model.zoom
                        VStack(spacing: 0) {
                            Controls(model: model, scale: scale).frame(height: 48)
                            Divider()
                            PaperCanvas(model: model, scale: scale)
                                .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
                                .accessibilityLabel("PDF 页面。可在右侧选择本页文字。")
                            Divider()
                            footer
                        }
                    }
                    Divider()
                    Inspector(model: model)
                }
            }
            if targeted {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [9, 4]))
                    .background(Color.accentColor.opacity(0.08)).padding(8).allowsHitTesting(false)
            }
            if let progress = model.busy {
                ZStack {
                    Color.primary.opacity(0.035).contentShape(Rectangle()).onTapGesture {}
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(progress)
                    }.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(model.busy != nil)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $targeted) { providers in
            guard !providers.isEmpty, model.busy == nil, !model.bulk.running,
                  model.bulk.preview == nil else { return false }
            Task { @MainActor in
                var urls = [URL]()
                for provider in providers {
                    let file: URL? = await withCheckedContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                            continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                        }
                    }
                    if let file { urls.append(file) }
                }
                if urls.isEmpty { model.error = "无法读取拖入的文件。请尝试使用打开窗口。" }
                else { model.openFiles(urls) }
            }
            return true
        }
        .alert("暂时无法完成操作", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    var welcome: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 116, height: 116)
            Text("纸间 PDF").font(.largeTitle.weight(.semibold)).padding(.top, 8)
            Text("拖入一份 PDF 直接改字，或多选文件批量替换。").font(.title3).foregroundStyle(.secondary)
                .padding(.top, 8)
            Button { model.chooseFile() } label: {
                Label("打开 PDF…", systemImage: "folder").frame(minWidth: 144)
            }
            .controlSize(.extraLarge).buttonStyle(.borderedProminent).padding(.top, 28)
            Button { model.bulk.active = true } label: {
                Label("多文件批量替换", systemImage: "doc.on.doc").frame(minWidth: 144)
            }.controlSize(.extraLarge).padding(.top, 12)
            Button("试用两页示例") {
                if let url = Bundle.main.url(forResource: "Sample", withExtension: "pdf") { model.open(url) }
            }.buttonStyle(.link).padding(.top,16)
            Label("仅在本机处理，导出时保留原件", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 48)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var footer: some View {
        HStack(spacing: 8) {
            if model.compare {
                Label("原件对照", systemImage: "eye").foregroundStyle(Color.accentColor)
            } else {
                Text(model.batch != nil ? "粘贴多行，按 ⌘↩ 全部替换" : model.draft != nil ? "在右侧编辑，按 ⌘↩ 应用" : model.tool.hint)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if model.hasDraft {
                Text("尚未应用").foregroundStyle(.orange)
            } else if model.lastExport != nil && !model.isDirty {
                Button { if let url = model.lastExport { NSWorkspace.shared.activateFileViewerSelecting([url]) } } label: {
                    Label("已导出 · 在访达中显示", systemImage: "checkmark.circle")
                }.buttonStyle(.link)
            } else if model.isDirty {
                Text("\(model.edits.count) 处修改 · 待导出").foregroundStyle(.secondary)
            } else {
                Label("本机处理", systemImage: "lock").foregroundStyle(.secondary)
            }
        }.font(.callout).padding(.horizontal, 16).frame(height: 32)
    }
}

struct Controls: View {
    @Bindable var model: Workspace
    let scale: CGFloat
    @State private var input = ""
    @FocusState private var editingPage: Bool
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { model.navigate(model.page-1) } label: { Image(systemName: "chevron.left").frame(width: 16) }
                    .disabled(model.page == 0).help("上一页  ⌘[")
                TextField("页码", text: $input).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center).frame(width: (model.session?.pageCount ?? 0) < 100 ? 34 : 48)
                    .focused($editingPage)
                    .onAppear { input = String(model.page+1) }
                    .onChange(of: model.page) { _, value in input = String(value+1) }
                    .onChange(of: editingPage) { _, focused in if !focused { input = String(model.page+1) } }
                    .onSubmit {
                        if let number = Int(input), number > 0 { model.navigate(number-1) }
                        input = String(model.page+1); editingPage = false
                    }
                Text("/ \(model.session?.pageCount ?? 0)").foregroundStyle(.secondary).monospacedDigit()
                Button { model.navigate(model.page+1) } label: { Image(systemName: "chevron.right").frame(width: 16) }
                    .disabled(model.page+1 == model.session?.pageCount).help("下一页  ⌘]")
            }.buttonStyle(.borderless)
            Spacer(minLength: 0)
            Picker("工具", selection: Binding(get: { model.tool }, set: { model.chooseTool($0) })) {
                ForEach(Tool.allCases) { tool in
                    Text(tool.rawValue).tag(tool)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320).disabled(model.compare)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Button { model.zoom = max(0.2, scale / 1.2) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("缩小  ⌘−").disabled(scale <= 0.2)
                Menu {
                    Button("适合页宽") { model.zoom = 0 }
                    ForEach([50,75,100,125,150,200,300,400,500], id: \.self) { n in
                        Button("\(n)%") { model.zoom = CGFloat(n) / 100 }
                    }
                } label: { Text("\(Int((scale*100).rounded()))%").monospacedDigit() }
                    .menuStyle(.borderlessButton).frame(width: 64).help("缩放比例")
                Button { model.zoom = min(5, scale * 1.2) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("放大  ⌘+").disabled(scale >= 5)
            }.buttonStyle(.borderless)
        }.padding(.horizontal,12)
    }
}
