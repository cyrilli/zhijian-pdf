import SwiftUI

struct Inspector: View {
    @Bindable var model: Workspace
    @FocusState private var searching: Bool

    var results: [PageItem] {
        if model.query.isEmpty { return model.items }
        return model.items.filter { $0.label.localizedCaseInsensitiveContains(model.query) }
    }
    var body: some View {
        Group {
            if model.compare {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
                    Text("正在查看原件").font(.headline)
                    Text("退出对照后可继续编辑。").foregroundStyle(.secondary)
                    Button("返回编辑") { model.compare = false }.controlSize(.large)
                }.frame(maxHeight: .infinity)
            } else if let group = model.batch {
                let binding = Binding<BatchDraft>(get: {
                    guard let active = model.batch, active.id == group.id else { return group }
                    return active
                }, set: { value in
                    if model.batch?.id == group.id { model.batch = value }
                })
                BatchInspector(model: model, batch: binding).id(group.id)
            } else if let snapshot = model.draft {
                // SwiftUI may still read the retiring inspector during a transition.
                // Never force-unwrap the optional binding after the draft is dismissed.
                let binding = Binding<Edit>(get: {
                    guard let active = model.draft, active.id == snapshot.id else { return snapshot }
                    return active
                }, set: { value in
                    if model.draft?.id == snapshot.id { model.draft = value }
                })
                EditInspector(model: model, edit: binding).id(snapshot.id)
            } else { index }
        }
        .frame(width: 292)
        .frame(maxHeight: .infinity)
        .background(.regularMaterial)
        .onChange(of: model.focusSearch) { _, _ in
            DispatchQueue.main.async { searching = true }
        }
    }

    @ViewBuilder var index: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("本页文字").font(.title3.weight(.semibold))
                Text("\(model.items.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Toggle(isOn: $model.showOutlines) { Image(systemName: "rectangle.dashed.badge.record") }
                    .toggleStyle(.button).help("标出所有可编辑文字").accessibilityLabel("标出文字")
            }.padding(.horizontal, 16).padding(.top, 16)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("查找本页文字", text: $model.query).textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if let row = results.first { model.select(row, reveal: true) }
                    }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("清空查找")
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? Color.accentColor : Color.secondary.opacity(0.26), lineWidth: searching ? 2 : 1))
            .padding(.horizontal,16).padding(.vertical,12)
            if model.tool == .batch && !model.items.isEmpty {
                Label("在页面拖框选中多行，或点击下方文字开始选择。", systemImage: "rectangle.dashed")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 12)
            }
            Divider()
            if model.items.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "text.viewfinder").font(.largeTitle).foregroundStyle(.secondary)
                    Text("本页没有可选文字").font(.headline)
                    Text("扫描件可在本机识别，也可以选取「框选覆盖」后拖出文字区域。")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("识别本页文字") { model.recognize() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }.padding(.horizontal, 24).frame(maxWidth: .infinity)
                Spacer()
            } else {
                let matches = results
                if matches.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Text("没有匹配的文字").font(.headline)
                        Button("清空查找") { model.query = "" }.buttonStyle(.link)
                    }.frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { row in
                                IndexRow(row: row) { model.select(row, reveal: true) }
                            }
                        }.padding(.vertical, 8).padding(.horizontal, 8)
                    }.id("\(model.page)-\(model.query)")
                }
                Divider()
                HStack {
                    if model.useOCR {
                        Label("已在本机识别", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        Button { model.recognize() } label: {
                            Label("识别图片文字", systemImage: "text.viewfinder")
                        }.help("在本机识别本页的中英文图片文字")
                    }
                    Spacer()
                    if !model.query.isEmpty { Text("\(matches.count) 项").foregroundStyle(.secondary) }
                }.padding(12)
            }
        }
    }
}

private struct IndexRow: View {
    let row: PageItem
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(row.label).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(row.edit.text.isEmpty ? .secondary : .primary)
                Spacer(minLength: 0)
                if row.modified {
                    Image(systemName: "pencil.circle.fill").foregroundStyle(Color.accentColor).help("已修改")
                } else if row.edit.mode == "cover" {
                    Image(systemName: "text.viewfinder").foregroundStyle(.secondary).help("识别结果")
                } else if hover {
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).font(.caption)
                }
            }
            .padding(.horizontal, 8).frame(height: 32)
            .background(hover ? Color.primary.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(row.label)
    }
}

private struct EditInspector: View {
    let model: Workspace
    @Binding var edit: Edit
    var existing: Bool { model.edits.contains { $0.id == edit.id } }
    var title: String {
        switch edit.mode {
        case "add": "添加文字"
        case "cover": edit.original.isEmpty ? "框选覆盖" : "修改识别文字"
        default: "修改文字"
        }
    }

    func color(_ key: WritableKeyPath<Edit, String>) -> Binding<Color> {
        Binding {
            let hex = Int(edit[keyPath: key].dropFirst(), radix: 16) ?? 0
            return Color(.sRGB, red: Double(hex>>16)/255,
                         green: Double((hex>>8)&255)/255, blue: Double(hex&255)/255)
        } set: { newValue in
            guard let c = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            edit[keyPath: key] = String(format: "#%02X%02X%02X", Int((c.redComponent*255).rounded()),
                                         Int((c.greenComponent*255).rounded()), Int((c.blueComponent*255).rounded()))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { if model.confirmDiscard(false) { model.resetSelection() } } label: {
                    Image(systemName: "chevron.left")
                }.buttonStyle(.borderless).help("返回本页文字")
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                if existing {
                    Button(edit.mode == "replace" ? "恢复原文" : "移除修改") { model.restore() }
                        .buttonStyle(.link)
                }
            }.padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !edit.original.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(edit.mode == "replace" ? "原文" : "识别结果，请核对").foregroundStyle(.secondary)
                            Text(edit.original).lineLimit(4).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("新文字").font(.headline)
                            Spacer()
                            if !edit.text.isEmpty {
                                Button("清空") { edit.text = "" }.buttonStyle(.link)
                            }
                        }
                        TextInput(text: $edit.text)
                            .frame(height: 112)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.28)))
                        if edit.text.isEmpty && edit.mode != "add" {
                            Text("留空并应用可清除框内原文。").font(.callout).foregroundStyle(.orange)
                        }
                    }
                    if edit.mode == "replace" {
                        Toggle("保留原字体和字号", isOn: Binding(
                            get: { edit.preserveStyle == true },
                            set: { value in
                                edit.preserveStyle = value ? true : nil
                                edit.allowFallback = nil
                                if value, let source = model.pageInfo.lines.first(where: { edit.matches($0) }) {
                                    edit.size = source.size
                                    edit.font = "auto"
                                    edit.color = source.color
                                }
                            }))
                    }
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text("字体")
                            Picker("字体", selection: $edit.font) {
                                Text("自动匹配").tag("auto")
                                Text("黑体 / 无衬线").tag("sans")
                                Text("宋体 / 衬线").tag("serif")
                                Text("等宽").tag("mono")
                            }.labelsHidden()
                        }
                        GridRow {
                            Text("字号")
                            HStack(spacing: 6) {
                                TextField("字号", value: Binding(get: { Double(edit.size) }, set: { edit.size = CGFloat($0) }), format: .number.precision(.fractionLength(0...2)))
                                    .textFieldStyle(.roundedBorder).frame(width: 64)
                                Stepper("字号", value: $edit.size, in: 1...999, step: 0.5).labelsHidden()
                                Text("pt").foregroundStyle(.secondary)
                            }
                        }
                        GridRow {
                            Text("字色")
                            HStack {
                                ColorPicker("文字颜色", selection: color(\.color), supportsOpacity: false).labelsHidden()
                                Text(edit.color).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            }
                        }
                        if edit.mode == "cover" {
                            GridRow {
                                Text("底色")
                                ColorPicker("覆盖底色", selection: color(\.fill), supportsOpacity: false).labelsHidden()
                            }
                        }
                    }.disabled(edit.preserveStyle == true)
                    if edit.mode == "cover" {
                        Label("底色会盖住选区内的图像和线条。请在应用后检查边缘。", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if edit.preserveStyle == true {
                        Toggle("允许替代字体", isOn: Binding(get: { edit.allowFallback == true },
                                                        set: { edit.allowFallback = $0 }))
                        Text("保留字号，仅限单行。需要整段修改时请使用「多行替换」。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("文字过长时会缩小字号以适应选区。").font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.draftSource.isEmpty {
                        Text("原字体  " + model.draftSource).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            Divider()
            HStack {
                Button("取消") { model.resetSelection() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(edit.text.isEmpty && edit.mode != "add" ? "应用清除" : "应用修改") { model.apply() }
                    .buttonStyle(.borderedProminent).disabled(!model.canApply)
                    .keyboardShortcut(.return, modifiers: .command)
            }.controlSize(.large).padding(16)
        }
    }
}

struct TextInput: NSViewRepresentable {
    @Binding var text: String
    var batchMode = false
    var focusOnAppear = true
    var fieldName: String?
    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TextInput
        init(_ parent: TextInput) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let t = notification.object as? NSTextView else { return }
            parent.text = t.string
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.allowsUndo = true
        view.drawsBackground = false; scroll.drawsBackground = false
        view.font = NSFont.preferredFont(forTextStyle: .title3)
        view.textContainerInset = NSSize(width: 5, height: 8)
        if batchMode {
            view.font = NSFont.preferredFont(forTextStyle: .body)
            view.isHorizontallyResizable = true
            view.maxSize = NSSize(width: 1000000, height: 1000000)
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = view.maxSize
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
        }
        view.string = text
        view.setAccessibilityLabel(fieldName ?? (batchMode ? "多行新文字" : "新文字"))
        if focusOnAppear {
            DispatchQueue.main.async {
                view.window?.makeFirstResponder(view)
                view.selectAll(nil)
            }
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        (scroll.documentView as? NSTextView)?.isEditable = context.environment.isEnabled
        if let v = scroll.documentView as? NSTextView, v.string != text, !v.hasMarkedText() {
            v.string = text
        }
    }
}
