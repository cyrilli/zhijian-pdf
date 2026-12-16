import SwiftUI

struct PaperCanvas: NSViewRepresentable {
    let model: Workspace
    let scale: CGFloat

    func makeNSView(context: Context) -> PaperScroll {
        let scroll = PaperScroll()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = scroll.paper
        scroll.paper.model = model
        return scroll
    }

    func updateNSView(_ scroll: PaperScroll, context: Context) {
        let view = scroll.paper
        let key = "\(model.session?.dir.lastPathComponent ?? "")-\(model.page)"
        let changed = view.pageKey != key
        view.pageKey = key
        view.page = model.currentPDF?.page(at: model.page + 1)
        view.size = model.pageInfo.bounds.size
        view.items = model.items
        view.selection = model.draft.flatMap { current in
            model.items.first(where: { $0.edit.id == current.id })?.rect ?? current.rect
        }
        view.group = Set(model.batch?.rows.map(\.id) ?? [])
        view.mode = model.tool
        view.compare = model.compare
        view.outlines = model.showOutlines
        view.locked = model.busy != nil
        view.search = model.query
        if changed || view.locked || view.compare || view.mode != .select { view.hover = nil }
        scroll.updatePage(scale: scale, reset: changed, reveal: model.scrollTo)
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

final class PaperScroll: NSScrollView {
    let paper = PaperView()
    private var reveal: CGRect?
    private var resizing = false
    override func layout() {
        super.layout()
        fitPage()
    }
    private func fitPage() {
        guard !resizing else { return }
        resizing = true
        defer { resizing = false }
        let needed = CGSize(width: max(contentSize.width, ceil(paper.size.width * paper.scale) + 48),
                            height: max(contentSize.height, ceil(paper.size.height * paper.scale) + 48))
        if paper.frame.size != needed {
            paper.setFrameSize(needed)
            paper.needsDisplay = true
        }
    }
    func updatePage(scale: CGFloat, reset: Bool, reveal target: CGRect?) {
        let oldCenter = paper.pointOnPDF(CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY))
        let zooming = paper.scale != scale
        paper.scale = scale
        fitPage()
        if reset {
            paper.scroll(.zero)
        } else if zooming && oldCenter.x > 0 && oldCenter.y > 0 {
            let p = paper.onScreen(CGRect(origin: oldCenter, size: .zero)).origin
            paper.scroll(CGPoint(x: max(0, p.x - contentSize.width/2),
                                 y: max(0, p.y - contentSize.height/2)))
        }
        if let target, reveal != target {
            paper.scrollToVisible(paper.onScreen(target).insetBy(dx: -24, dy: -60))
        }
        reveal = target
    }
    override func magnify(with event: NSEvent) {
        paper.model?.zoom = min(5, max(0.2, paper.scale * (1 + event.magnification)))
    }
}

final class PaperView: NSView {
    weak var model: Workspace?
    var page: CGPDFPage?
    var pageKey = ""
    var size = CGSize(width: 595, height: 842)
    var scale: CGFloat = 1
    var items = [PageItem]()
    var selection: CGRect?
    var group = Set<String>()
    var mode = Tool.select
    var locked = false
    var compare = false
    var outlines = false
    var search = ""
    var hover: CGRect? { didSet { if oldValue != hover { needsDisplay = true } } }
    private var anchor: CGPoint?
    private var drag: CGRect?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    var sheet: CGRect {
        CGRect(x: floor((bounds.width - size.width*scale)/2), y: floor((bounds.height - size.height*scale)/2),
               width: size.width*scale, height: size.height*scale)
    }
    func onScreen(_ r: CGRect) -> CGRect {
        CGRect(x: sheet.minX + r.minX*scale, y: sheet.minY + r.minY*scale,
               width: r.width*scale, height: r.height*scale)
    }
    func pointOnPDF(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - sheet.minX)/scale, y: (p.y - sheet.minY)/scale)
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if !compare && !locked && mode != .select { addCursorRect(sheet, cursor: .crosshair) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let page else { return }
        let paper = sheet
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.2))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(paper)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.translateBy(x: 0, y: paper.minY + paper.maxY)
        ctx.scaleBy(x: 1, y: -1)
        page.paint(in: ctx, rect: paper)
        ctx.restoreGState()
        guard !compare else { return }
        let tint = NSColor.controlAccentColor
        func mark(_ r: CGRect, _ color: NSColor, opacity: CGFloat, stroke: CGFloat, dash: Bool = false) {
            let rect = onScreen(r).insetBy(dx: -1.5, dy: -1)
            let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            color.withAlphaComponent(opacity).setFill()
            path.fill()
            if stroke > 0 {
                color.withAlphaComponent(stroke).setStroke()
                path.lineWidth = stroke > 0.85 ? 1.5 : 1
                if dash { path.setLineDash([3, 2], count: 2, phase: 0) }
                path.stroke()
            }
        }
        for row in items where onScreen(row.rect).intersects(dirtyRect.insetBy(dx: -3, dy: -3)) {
            if mode == .batch && group.contains(row.id) {
                mark(row.rect, tint, opacity: 0.13, stroke: 1)
            } else if let drag, (mode == .batch || mode == .select), row.selected(by: drag) {
                mark(row.rect, tint, opacity: 0.10, stroke: 0.70)
            } else if !search.isEmpty && row.label.localizedCaseInsensitiveContains(search) {
                mark(row.rect, .systemYellow, opacity: 0.34, stroke: 0)
            } else if row.modified {
                mark(row.rect, tint, opacity: 0, stroke: 0.65, dash: true)
            } else if outlines {
                mark(row.rect, tint, opacity: 0.045, stroke: 0.32)
            }
        }
        if let hover, hover != selection { mark(hover, tint, opacity: 0.12, stroke: 0.7) }
        if let selection { mark(selection, tint, opacity: 0.12, stroke: 1) }
        if let drag { mark(drag, tint, opacity: 0.1, stroke: 1, dash: true) }
    }

    func hitItem(_ point: CGPoint) -> PageItem? {
        items.filter { $0.rect.insetBy(dx: -1.5/scale, dy: -1.5/scale).contains(point) }.min { a, b in
            if a.modified != b.modified { return a.modified }
            return abs(a.rect.midY-point.y) < abs(b.rect.midY-point.y)
        }
    }
    private func position(_ event: NSEvent) -> CGPoint {
        pointOnPDF(convert(event.locationInWindow, from: nil))
    }
    override func mouseMoved(with event: NSEvent) {
        guard mode == .select, !compare, !locked else { return }
        hover = hitItem(position(event))?.rect
        (hover == nil ? NSCursor.arrow : NSCursor.iBeam).set()
    }
    override func mouseExited(with event: NSEvent) { hover = nil; NSCursor.arrow.set() }
    override func mouseDown(with event: NSEvent) {
        guard !locked, !compare else { return }
        let point = position(event)
        if CGRect(origin: .zero, size: size).contains(point) {
            anchor = point
            hover = nil
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let p = position(event)
        drag = CGRect(x: min(p.x, anchor.x), y: min(p.y, anchor.y),
                      width: abs(p.x-anchor.x), height: abs(p.y-anchor.y))
                  .intersection(CGRect(origin: .zero, size: size))
        needsDisplay = true
        autoscroll(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        defer { self.anchor = nil; drag = nil; needsDisplay = true }
        guard let anchor, !locked, !compare, let model else { return }
        let area = drag ?? CGRect(origin: anchor, size: .zero)
        if mode == .batch || mode == .select {
            if area.width * scale >= 4 && area.height * scale >= 4 {
                model.selectRegion(area)
            } else if let row = hitItem(anchor) {
                if event.modifierFlags.contains(.shift) && mode == .select {
                    let group = items.filter { $0.edit.id == model.draft?.id || $0.id == row.id }
                    model.startBatch(group)
                } else {
                    model.select(row)
                }
            } else if model.draft != nil && model.confirmDiscard(false) { model.resetSelection() }
        } else { model.drawBox(area) }
    }
}
