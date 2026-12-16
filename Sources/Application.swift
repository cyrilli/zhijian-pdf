import SwiftUI
import AppKit

@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let model = Workspace()
    private var window: NSWindow!
    private var pending = [URL]()
    private var closed = false

    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        createMenus()
        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let rect = NSRect(x: 0, y: 0, width: min(1160, available.width - 40), height: min(804, available.height - 88))
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.delegate = self
        window.minSize = NSSize(width: 888, height: 580)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.title = "纸间 PDF"
        window.contentView = NSHostingView(rootView: WorkspaceView(model: model))
        window.toolbarStyle = .unified
        window.center()
        window.setFrameAutosaveName("ZhiJianMain")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        watch()
        if !pending.isEmpty { model.openFiles(pending); pending = [] }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if window == nil { pending.append(contentsOf: urls) }
        else { window.makeKeyAndOrderFront(nil); model.openFiles(urls) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { model.confirmDiscard(true) }
    func windowWillClose(_ notification: Notification) { closed = true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if closed || model.confirmDiscard(true) { return .terminateNow }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { model.session?.cleanUp(); model.bulk.cleanUp() }

    private func watch() {
        withObservationTracking {
            let multi = model.bulk.active
            window.title = multi ? "纸间 PDF" : model.name
            window.isDocumentEdited = !multi && model.isDirty
            if !multi && model.session != nil && window.toolbar == nil {
                let toolbar = NSToolbar(identifier: "EditTools")
                toolbar.displayMode = .iconOnly
                toolbar.allowsUserCustomization = false
                toolbar.delegate = self
                window.toolbar = toolbar
            } else if (multi || model.session == nil) && window.toolbar != nil {
                window.toolbar = nil
            }
            for item in window.toolbar?.items ?? [] {
                guard let action = item.action ?? (item.view as? NSButton)?.action else { continue }
                let enabled = available(action)
                item.isEnabled = enabled
                (item.view as? NSButton)?.isEnabled = enabled
                if action == #selector(compare) {
                    item.image = NSImage(systemSymbolName: model.compare ? "eye.slash" : "eye", accessibilityDescription: "对照原件")
                    item.toolTip = model.compare ? "返回编辑" : "查看原件"
                }
            }
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.watch() }
        }
    }

    private let commands: [(String, String, Selector)] = [
        ("打开 PDF", "folder", #selector(openPDF)),
        ("多文件批量替换", "doc.on.doc", #selector(multiPDF)),
        ("撤销修改", "arrow.uturn.backward", #selector(undoPDF)),
        ("重做修改", "arrow.uturn.forward", #selector(redoPDF)),
        ("对照原件", "eye", #selector(compare)),
        ("导出副本", "square.and.arrow.down", #selector(save))
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + commands.map { NSToolbarItem.Identifier($0.0) }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let (title, symbol, action) = commands.first(where: { $0.0 == itemIdentifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = title
        item.toolTip = title
        item.autovalidates = false
        item.target = self
        item.action = action
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        if action == #selector(save) {
            let b = NSButton(title: "导出副本", target: self, action: action)
            b.bezelStyle = .rounded
            b.bezelColor = .controlAccentColor
            b.image = item.image; b.imagePosition = .imageLeading
            b.sizeToFit()
            item.view = b
            item.visibilityPriority = .high
        }
        return item
    }

    private func createMenus() {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let m = NSMenu(title: name)
            let item = NSMenuItem()
            item.submenu = m
            bar.addItem(item)
            return m
        }
        func add(_ m: NSMenu, _ name: String, _ action: Selector, _ key: String = "",
                 _ modifiers: NSEvent.ModifierFlags = .command, system: Bool = false) {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            if !system { item.target = self }
            m.addItem(item)
        }
        let app = menu("纸间 PDF")
        add(app, "关于纸间 PDF", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), system: true)
        app.addItem(.separator())
        add(app, "隐藏纸间 PDF", #selector(NSApplication.hide(_:)), "h", system: true)
        add(app, "隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command,.option], system: true)
        add(app, "全部显示", #selector(NSApplication.unhideAllApplications(_:)), system: true)
        app.addItem(.separator())
        add(app, "退出纸间 PDF", #selector(NSApplication.terminate(_:)), "q", system: true)

        let file = menu("文件")
        add(file, "打开 PDF…", #selector(openPDF), "o")
        add(file, "多文件批量替换", #selector(multiPDF), "b", [.command, .shift])
        add(file, "打开示例", #selector(sample))
        add(file, "关闭文档", #selector(closeDoc), "w")
        file.addItem(.separator())
        add(file, "导出副本…", #selector(save), "s")
        let edit = menu("编辑")
        add(edit, "撤销", #selector(undo), "z")
        add(edit, "重做", #selector(redo), "z", [.command,.shift])
        edit.addItem(.separator())
        add(edit, "剪切", #selector(NSText.cut(_:)), "x", system: true)
        add(edit, "拷贝", #selector(NSText.copy(_:)), "c", system: true)
        add(edit, "粘贴", #selector(NSText.paste(_:)), "v", system: true)
        add(edit, "全选", #selector(NSText.selectAll(_:)), "a", system: true)
        edit.addItem(.separator())
        add(edit, "查找本页文字", #selector(find), "f")
        add(edit, "多行替换", #selector(startBatch), "r", [.command,.shift])
        add(edit, "识别本页图片文字", #selector(recognize))
        add(edit, "应用修改", #selector(apply), "\r")
        let view = menu("显示")
        add(view, "对照原件", #selector(compare), "d")
        add(view, "标出可编辑文字", #selector(outlines), "e")
        view.addItem(.separator())
        add(view, "上一页", #selector(previous), "[")
        add(view, "下一页", #selector(next), "]")
        view.addItem(.separator())
        add(view, "放大", #selector(zoomIn), "=")
        add(view, "缩小", #selector(zoomOut), "-")
        add(view, "适合页宽", #selector(fit), "0")
        let windows = menu("窗口")
        add(windows, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m", system: true)
        add(windows, "缩放", #selector(NSWindow.performZoom(_:)), system: true)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    private var textUndo: UndoManager? { (window.firstResponder as? NSTextView)?.undoManager }
    private func available(_ action: Selector) -> Bool {
        if model.busy != nil || model.bulk.running || model.bulk.preview != nil { return false }
        if model.bulk.active {
            switch action {
            case #selector(openPDF), #selector(closeDoc): return true
            case #selector(undo): return textUndo?.canUndo == true
            case #selector(redo): return textUndo?.canRedo == true
            case #selector(save): return model.bulk.canSave
            case #selector(apply): return model.bulk.canScan
            default: return false
            }
        }
        switch action {
        case #selector(openPDF), #selector(sample), #selector(closeDoc), #selector(multiPDF): return true
        case #selector(undo): return textUndo?.canUndo == true || !model.undoStack.isEmpty
        case #selector(redo): return textUndo?.canRedo == true || !model.redoStack.isEmpty
        case #selector(undoPDF): return !model.undoStack.isEmpty
        case #selector(redoPDF): return !model.redoStack.isEmpty
        case #selector(previous): return model.page > 0 && model.session != nil
        case #selector(next): return model.page + 1 < (model.session?.pageCount ?? 0)
        case #selector(compare): return !model.edits.isEmpty || model.compare
        case #selector(apply): return model.canApply && !model.compare
        case #selector(recognize): return model.canWork && !model.useOCR
        default: return model.canWork
        }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return false }
        if action == #selector(apply) { menuItem.title = model.bulk.active ? "检查并预览" : "应用修改" }
        if action == #selector(closeDoc) { menuItem.title = model.bulk.active ? "返回单文件编辑" : "关闭文档" }
        if action == #selector(compare) { menuItem.state = model.compare ? .on : .off }
        if action == #selector(outlines) { menuItem.state = model.showOutlines ? .on : .off }
        return available(action)
    }

    @objc private func openPDF() { model.chooseFile() }
    @objc private func multiPDF() { model.bulk.active = true }
    @objc private func closeDoc() {
        if model.bulk.active { model.bulk.active = false }
        else if model.session != nil { model.closeDocument() }
        else { window.performClose(nil) }
    }
    @objc private func sample() {
        if let url = Bundle.main.url(forResource: "Sample", withExtension: "pdf") { model.open(url) }
    }
    @objc private func undo() { if let u = textUndo, u.canUndo { u.undo() } else { model.undo() } }
    @objc private func redo() { if let u = textUndo, u.canRedo { u.redo() } else { model.redo() } }
    @objc private func undoPDF() { model.undo() }
    @objc private func redoPDF() { model.redo() }
    @objc private func save() {
        if model.bulk.active { model.bulk.chooseExport() } else { model.exportCopy() }
    }
    @objc private func apply() {
        if model.bulk.active { model.bulk.scan() } else { model.apply() }
    }
    @objc private func startBatch() { model.chooseTool(.batch) }
    @objc private func find() { model.search() }
    @objc private func recognize() { model.recognize() }
    @objc private func compare() { model.compare.toggle() }
    @objc private func outlines() { model.showOutlines.toggle() }
    @objc private func previous() { model.navigate(model.page-1) }
    @objc private func next() { model.navigate(model.page+1) }
    private var currentScale: CGFloat {
        model.zoom == 0 ? max(0.05, (window.contentLayoutRect.width-361)/model.pageInfo.width) : model.zoom
    }
    @objc private func zoomIn() { model.zoom = min(5, currentScale * 1.2) }
    @objc private func zoomOut() { model.zoom = max(0.2, currentScale / 1.2) }
    @objc private func fit() { model.zoom = 0 }
}
