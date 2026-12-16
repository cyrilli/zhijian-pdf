import SwiftUI
import PDFKit

/// A read-only comparison of the affected pages of one file. Page numbers
/// crossing the sheet boundary are one-based, including the navigation list.
struct BulkPreview: View {
    let name: String
    let original: URL
    let result: URL
    let pages: [Int]

    @Environment(\.dismiss) private var dismiss
    @State private var before: PDFDocument?
    @State private var after: PDFDocument?
    @State private var loaded = false
    @State private var showResult = true
    @State private var index = 0
    @State private var zoom: CGFloat?
    @FocusState private var comparing: Bool
    private let width: CGFloat = 816

    init(name: String, original: URL, result: URL, pages: [Int]) {
        self.name = name
        self.original = original
        self.result = result
        self.pages = Set(pages.filter { $0 > 0 }).sorted()
    }

    private var document: PDFDocument? { showResult ? after : before }
    private var number: Int { pages.indices.contains(index) ? pages[index] : 0 }
    private var page: PDFPage? {
        guard let document, number > 0, number <= document.pageCount else { return nil }
        return document.page(at: number - 1)
    }
    private var paperSize: CGSize {
        guard let page else { return .zero }
        return page.bounds(for: .cropBox).applying(page.transform(for: .cropBox)).size
    }
    private var scale: CGFloat { zoom ?? (width - 56) / max(1, paperSize.width) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label(name, systemImage: "doc.text").font(.headline)
                    .lineLimit(1).truncationMode(.middle).help(name)
                Spacer(minLength: 8)
                Picker("对照版本", selection: $showResult) {
                    Text("原件").tag(false)
                    Text("替换后").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 168).focused($comparing)
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 16).frame(height: 52)
            Divider()
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if !loaded {
                    ProgressView("正在读取预览…")
                } else if let page, paperSize.width > 0, paperSize.height > 0 {
                    ComparisonPaper(page: page, number: number, size: paperSize, scale: scale)
                        .accessibilityLabel("\(showResult ? "替换后" : "原件")，第 \(number) 页")
                } else {
                    ContentUnavailableView(pages.isEmpty ? "没有命中页" : "无法预览第 \(number) 页",
                                           systemImage: "doc.questionmark",
                                           description: Text("请关闭预览，重新检查文件。"))
                }
            }
            Divider()
            HStack(spacing: 12) {
                if let document, page != nil {
                    Text("第 \(number) 页，共 \(document.pageCount) 页")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button { zoom = max(0.1, scale / 1.25) } label: {
                    Label("缩小", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                }.help("缩小").disabled(scale <= 0.1)
                Button { zoom = nil } label: {
                    Text(zoom == nil ? "适合页宽" : "\(Int((scale * 100).rounded()))%")
                        .monospacedDigit().frame(minWidth: 60)
                }.help("恢复适合页宽")
                Button { zoom = min(6, scale * 1.25) } label: {
                    Label("放大", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                }.help("放大").disabled(scale >= 6)
            }
            .buttonStyle(.borderless).disabled(page == nil)
            .overlay { navigation }
            .padding(.horizontal, 16).frame(height: 48)
        }
        .frame(width: width, height: 496)
        .defaultFocus($comparing, true)
        .onExitCommand { dismiss() }
        .task {
            before = original.isFileURL ? PDFDocument(url: original) : nil
            after = result.isFileURL ? PDFDocument(url: result) : nil
            loaded = true
        }
    }

    private var navigation: some View {
        HStack(spacing: 12) {
            Button { index -= 1 } label: {
                Label("上一命中页", systemImage: "chevron.left")
            }.keyboardShortcut(.leftArrow, modifiers: .option).disabled(index == 0)
            Text("\(pages.isEmpty ? 0 : index + 1) / \(pages.count)").monospacedDigit()
                .accessibilityLabel("命中页进度")
                .accessibilityValue("\(pages.isEmpty ? 0 : index + 1)，共 \(pages.count) 页")
            Button { index += 1 } label: {
                HStack(spacing: 4) { Text("下一命中页"); Image(systemName: "chevron.right") }
            }.keyboardShortcut(.rightArrow, modifiers: .option).disabled(index + 1 >= pages.count)
        }
    }
}

// Draw only the requested PDFPage. Embedded links and forms stay inert, and
// scrolling cannot move the preview to a different page behind the page label.
private struct ComparisonPaper: NSViewRepresentable {
    let page: PDFPage
    let number: Int
    let size: CGSize
    let scale: CGFloat

    func makeNSView(context: Context) -> PaperScroll {
        let scroll = PaperScroll()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = Paper()
        return scroll
    }

    func updateNSView(_ scroll: PaperScroll, context: Context) {
        guard let paper = scroll.documentView as? Paper else { return }
        let changed = paper.content?.number != number
        let oldScale = paper.content?.scale ?? scale
        let visible = scroll.documentVisibleRect
        let center = CGPoint(x: (visible.midX - paper.rect.minX) / oldScale,
                             y: (visible.midY - paper.rect.minY) / oldScale)
        paper.content = self
        scroll.fitPaper()
        paper.needsDisplay = true
        if changed {
            paper.scroll(.zero)
        } else if scale != oldScale {
            paper.scroll(CGPoint(x: max(0, paper.rect.minX + center.x * scale - visible.width / 2),
                                 y: max(0, paper.rect.minY + center.y * scale - visible.height / 2)))
        }
    }

    final class PaperScroll: NSScrollView {
        override func layout() {
            super.layout()
            fitPaper()
        }
        func fitPaper() {
            guard let paper = documentView as? Paper, let item = paper.content else { return }
            let frame = CGSize(width: max(contentSize.width, ceil(item.size.width * item.scale) + 32),
                               height: max(contentSize.height, ceil(item.size.height * item.scale) + 32))
            if paper.frame.size != frame {
                paper.setFrameSize(frame)
                paper.needsDisplay = true
            }
        }
    }

    final class Paper: NSView {
        var content: ComparisonPaper?
        override var isFlipped: Bool { true }
        var rect: CGRect {
            guard let content else { return .zero }
            let w = content.size.width * content.scale, h = content.size.height * content.scale
            return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let content, let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(rect)
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: content.scale, y: -content.scale)
            content.page.draw(with: .cropBox, to: ctx)
        }
    }
}
