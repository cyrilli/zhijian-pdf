// From the repository root, run swift Artwork/Generate.swift on macOS.
import AppKit
import CoreText
import PDFKit

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
func col(_ x: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(x >> 16) / 255, green: CGFloat((x >> 8) & 255) / 255,
            blue: CGFloat(x & 255) / 255, alpha: alpha)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func bitmap(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func flip(_ g: CGContext, _ height: CGFloat, _ scale: CGFloat = 1) {
    g.translateBy(x: 0, y: height * scale)
    g.scaleBy(x: scale, y: -scale)
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}
func poly(_ points: [CGPoint]) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: points)
    p.closeSubpath()
    return p
}
extension CGContext {
    func fill(_ p: CGPath, _ c: CGColor) {
        addPath(p); setFillColor(c); fillPath()
    }
    func stroke(_ p: CGPath, _ c: CGColor, _ w: CGFloat) {
        addPath(p); setStrokeColor(c); setLineWidth(w); strokePath()
    }
    func line(_ a: CGPoint, _ b: CGPoint, _ c: CGColor, _ w: CGFloat) {
        move(to: a); addLine(to: b); setStrokeColor(c); setLineWidth(w); strokePath()
    }
    func gradient(_ p: CGPath, _ colors: [CGColor], _ a: CGPoint, _ b: CGPoint, _ stops: [CGFloat]? = nil) {
        saveGState()
        addPath(p); clip()
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
        drawLinearGradient(ramp, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }
    func shadow(_ p: CGPath, _ c: CGColor, _ blur: CGFloat, _ offset: CGSize) {
        saveGState()
        setShadow(offset: offset, blur: blur, color: c)
        fill(p, col(0xffffff))
        restoreGState()
    }
}

func icon(_ scale: CGFloat) -> CGImage {
    let g = bitmap(Int(1024 * scale), Int(1024 * scale))
    flip(g, 1024, scale)
    g.setLineCap(.round); g.setLineJoin(.round)
    // Continuous-curvature app silhouette, with the standard macOS inset.
    let tile = CGMutablePath()
    tile.move(to: pt(512, 100))
    for angle in 0...3 {
        var matrix = CGAffineTransform(translationX: 512, y: 512)
        matrix = matrix.rotated(by: CGFloat(angle) * .pi / 2)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x, y).applying(matrix) }
        tile.addLine(to: p(121, -412))
        tile.addCurve(to: p(348, -348), control1: p(248, -412), control2: p(304, -392))
        tile.addCurve(to: p(412, -121), control1: p(392, -304), control2: p(412, -248))
        tile.addLine(to: p(412, 0))
    }
    tile.closeSubpath()
    g.shadow(tile, col(0x0b244e, 0.27), 20 * scale, CGSize(width: 0, height: -12 * scale))
    g.gradient(tile, [0x70cbff, 0x2c93ff, 0x135aea, 0x14369e].map { col($0) },
               pt(330, 90), pt(690, 944), [0, 0.29, 0.7, 1])
    g.saveGState(); g.addPath(tile); g.clip()
    g.stroke(tile, col(0x002667, 0.28), 5)
    g.translateBy(x: 0, y: 3); g.stroke(tile, col(0xffffff, 0.40), 5)
    g.restoreGState()

    // Ivory paper, curl and lifted folded corner.
    let sheet = CGMutablePath()
    sheet.move(to: pt(344, 217))
    sheet.addLine(to: pt(544, 217))
    sheet.addQuadCurve(to: pt(579, 232), control: pt(565, 217))
    sheet.addLine(to: pt(692, 345))
    sheet.addQuadCurve(to: pt(707, 381), control: pt(707, 360))
    sheet.addLine(to: pt(707, 733))
    sheet.addCurve(to: pt(640, 800), control1: pt(707, 775), control2: pt(682, 800))
    sheet.addLine(to: pt(344, 800))
    sheet.addCurve(to: pt(277, 733), control1: pt(302, 800), control2: pt(277, 775))
    sheet.addLine(to: pt(277, 284))
    sheet.addCurve(to: pt(344, 217), control1: pt(277, 242), control2: pt(302, 217))
    sheet.closeSubpath()
    g.shadow(sheet, col(0x001873, 0.52), 36 * scale, CGSize(width: 0, height: -20 * scale))
    g.shadow(sheet, col(0x00196d, 0.35), 5 * scale, CGSize(width: 0, height: -6 * scale))
    g.gradient(sheet, [col(0xffffff), col(0xf5fbff), col(0xd1e3ff)], pt(445, 280), pt(539, 800))
    g.stroke(sheet, col(0xffffff, 0.77), 3)
    let fold = CGMutablePath()
    fold.move(to: pt(545, 218))
    fold.addQuadCurve(to: pt(579, 232), control: pt(565, 217))
    fold.addLine(to: pt(692, 345))
    fold.addQuadCurve(to: pt(706, 381), control: pt(707, 360))
    fold.addQuadCurve(to: pt(672, 368), control: pt(695, 368))
    fold.addLine(to: pt(607, 368))
    fold.addCurve(to: pt(558, 319), control1: pt(576, 368), control2: pt(558, 350))
    fold.addLine(to: pt(558, 253))
    fold.addQuadCurve(to: pt(545, 218), control: pt(558, 228))
    g.saveGState(); g.addPath(sheet); g.clip()
    g.shadow(fold, col(0x003fa0, 0.30), 21 * scale, CGSize(width: -5 * scale, height: -12 * scale))
    g.gradient(fold, [col(0x9fc7fa), col(0xeef8ff), col(0xffffff)], pt(565, 360), pt(648, 277))
    g.restoreGState()
    for (x, y, w) in [(351, 347, 130), (351, 449, 277), (351, 532, 184), (351, 615, 99)] {
        let mark = rect(CGFloat(x), CGFloat(y), CGFloat(w), 36, 18)
        g.gradient(mark, [col(0x216cde), col(0x419dff)], pt(350, CGFloat(y)), pt(352, CGFloat(y + 38)))
    }
    // A diagonal lacquer pencil with wood facets and a dark graphite tip.
    g.saveGState()
    g.translateBy(x: 479, y: 729)
    g.rotate(by: -.pi / 4)
    let silhouette = CGMutablePath()
    silhouette.move(to: pt(7, -10)); silhouette.addLine(to: pt(112, -64))
    silhouette.addLine(to: pt(452, -64))
    silhouette.addCurve(to: pt(500, -16), control1: pt(483, -64), control2: pt(500, -47))
    silhouette.addLine(to: pt(500, 16))
    silhouette.addCurve(to: pt(452, 64), control1: pt(500, 47), control2: pt(483, 64))
    silhouette.addLine(to: pt(112, 64)); silhouette.addLine(to: pt(7, 10))
    silhouette.addQuadCurve(to: pt(7, -10), control: pt(-8, 0))
    silhouette.closeSubpath()
    g.shadow(silhouette, col(0x031857, 0.53), 23 * scale, CGSize(width: 4 * scale, height: -16 * scale))
    g.addPath(silhouette); g.clip()
    g.gradient(silhouette, [0xff9337, 0xffca37, 0xff9e08, 0xff6716, 0xca3416].map { col($0) },
               pt(0, -64), pt(0, 64), [0, 0.28, 0.5, 0.75, 1])
    g.fill(rect(96, -39, 298, 12, 6), col(0xfff49a, 0.61))
    g.fill(rect(96, 31, 298, 6, 3), col(0xe6340b, 0.31))
    let wood = CGMutablePath()
    wood.move(to: pt(-10, -64)); wood.addLine(to: pt(112, -64))
    wood.addQuadCurve(to: pt(112, -21), control: pt(142, -42))
    wood.addQuadCurve(to: pt(112, 21), control: pt(142, 0))
    wood.addQuadCurve(to: pt(112, 64), control: pt(142, 42)); wood.addLine(to: pt(-10, 64)); wood.closeSubpath()
    g.gradient(wood, [col(0xffcd7d), col(0xffefc0), col(0xf09749)], pt(84, -54), pt(84, 50))
    g.gradient(rect(-2, -28, 47, 56), [col(0x424d77), col(0x071539)], pt(32, -17), pt(32, 19))
    g.gradient(rect(391, -67, 44, 134), [0x98adcb, 0xffffff, 0xd9e5f5, 0x788fba].map { col($0) },
               pt(0, -64), pt(0, 64), [0, 0.29, 0.65, 1])
    g.gradient(rect(435, -67, 69, 134), [0xff6733, 0xff9e69, 0xff5531, 0xc11f17].map { col($0) },
               pt(0, -64), pt(0, 64), [0, 0.26, 0.63, 1])
    g.stroke(silhouette, col(0xfff1cf, 0.38), 4)
    g.restoreGState()
    return g.makeImage()!
}

let full = icon(2)
func chunk(_ tag: String, _ payload: Data) -> Data {
    var length = UInt32(payload.count + 8).bigEndian
    return Data(tag.utf8) + Data(bytes: &length, count: 4) + payload
}
let tags = [16: ["icp4", "ic11"], 32: ["icp5", "ic12"], 128: ["ic07", "ic13"], 256: ["ic08", "ic14"], 512: ["ic09", "ic10"]]
var icons = Data()
for pts in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let n = pts * factor
        let g = bitmap(n, n)
        g.interpolationQuality = .high
        g.draw(full, in: CGRect(x: 0, y: 0, width: n, height: n))
        let data = NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
        icons += chunk(tags[pts]![factor-1], data)
        if n == 1024 { try data.write(to: root.appendingPathComponent("AppIcon.png")) }
    }
}
let icns = root.appendingPathComponent("AppIcon.icns")
try chunk("icns", icons).write(to: icns)
if let appIcon = NSImage(contentsOf: icns) { print("ICNS sizes:", appIcon.representations.map { $0.pixelsWide }) }

// Sample pages have the same physical size, one as text and one as a 216 dpi "scan".
let ink = col(0x122646), blue = col(0x2167ce), muted = col(0x526783), gray = col(0xc9d6e3)
let accent = col(0xeb742f), white = col(0xffffff)
func label(_ g: CGContext, _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
           _ color: CGColor, _ fontName: String = "PingFangSC-Regular", right: Bool = false) {
    let font = CTFontCreateWithName(fontName as CFString, size, nil)
    let a = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    let line = CTLineCreateWithAttributedString(a)
    let offset = right ? CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) : 0
    g.saveGState()
    g.translateBy(x: x - offset, y: y)
    g.scaleBy(x: 1, y: -1)
    g.textMatrix = .identity
    g.textPosition = .zero
    CTLineDraw(line, g)
    g.restoreGState()
}
let bold = "PingFangSC-Semibold", latin = "AvenirNext-DemiBold", digits = "AvenirNext-Bold"
func illustration(_ g: CGContext, _ second: Bool) {
    g.saveGState()
    g.translateBy(x: 48, y: 169)
    let area = rect(0, 0, 499, 155)
    g.addPath(area); g.clip()
    g.gradient(area, [col(0xd8ecff), col(0xf0f8fe)], pt(0, 0), pt(0, 102))
    if second {
        g.translateBy(x: 499, y: 0); g.scaleBy(x: -1, y: 1)
    }
    g.fill(CGPath(ellipseIn: CGRect(x: 344, y: 20, width: 71, height: 71), transform: nil), col(0xff8f4a))
    for (x, y, w): (CGFloat, CGFloat, CGFloat) in [(20, 51, 62), (42, 44, 52), (228, 32, 47), (248, 25, 30), (393, 56, 42)] {
        g.fill(rect(x, y, w, 4, 2), col(0xffffff, 0.88))
    }
    // Two tiers of waterfront architecture.
    for (x, y, w): (CGFloat, CGFloat, CGFloat) in [(0,81,44), (53,67,23), (82,88,38), (109,62,18), (129,77,48), (224,74,18), (253,57,26), (277,68,20), (300,80,42), (351,83,42), (413,66,31), (446,46,14), (465,51,23), (485,62,28)] {
        g.fill(rect(x, y, w, 107 - y), col(0xa6c8f0))
    }
    let deep = col(0x1e4c97)
    for (x, y, w): (CGFloat, CGFloat, CGFloat) in [(0,94,35), (30,83,21), (54,94,33), (88,48,17), (110,91,19), (150,91,24), (215,93,35), (247,82,36), (294,73,16), (313,84,14), (332,90,29), (380,95,44), (433,84,28), (465,76,33)] {
        g.fill(rect(x, y, w, 110 - y), col(0x4b88d0))
        for v in stride(from: x+4, to: x+w-3, by: 5) {
            g.fill(rect(v, y+5, 1.2, 104-y), col(0xcde8ff, 0.66))
        }
    }
    g.fill(rect(0, 106, 499, 54), col(0x619ce3))
    g.fill(rect(0, 105, 499, 4), deep)
    for (x, y, w): (CGFloat, CGFloat, CGFloat) in [(24,116,68), (39,121,74), (0,141,48), (121,137,51), (218,121,65), (207,126,24), (345,117,61), (353,123,36), (368,129,14), (462,132,45), (254,148,72)] {
        g.fill(rect(x, y, w, 2.5, 1), col(0xc7eaff, 0.78))
    }
    // Asymmetrical cable-stayed pedestrian bridge.
    for step in 0...6 {
        let i = CGFloat(step)
        let start = pt(193 - i * 1.7, 21 + i*7)
        g.line(start, pt(36 + i*19, 90), deep, 1.3)
        g.line(start, pt(327 - i*17, 90), deep, 1.3)
    }
    g.fill(poly([pt(191, 15), pt(196, 15), pt(182, 110), pt(168, 110)]), deep)
    g.fill(rect(0, 89, 335, 5), deep)
    for x: CGFloat in [23, 114, 258, 328] { g.fill(rect(x, 91, 6, 19), deep) }
    for x: CGFloat in [76, 388, 441] {
        let boatY: CGFloat = x == 388 ? 140 : 127
        g.fill(poly([pt(x, boatY), pt(x+32, boatY), pt(x+26, boatY+5), pt(x+4, boatY+5)]), ink)
        g.fill(poly([pt(x+4, boatY-2), pt(x+18, boatY-34), pt(x+18, boatY-2)]), white)
        g.fill(poly([pt(x+20, boatY-2), pt(x+20, boatY-24), pt(x+30, boatY-2)]), col(0xff9954))
    }
    g.restoreGState()
}

func design(_ g: CGContext, _ scan: Bool) {
    g.fill(rect(0, 0, 595, 842), white)
    g.fill(rect(48, 47, 15, 3), accent)
    g.fill(rect(48, 53, 23, 3), blue)
    label(g, "CITY WALK    /    江岸漫游", 80, 56, 11, blue, bold)
    label(g, scan ? "02    /    02" : "01    /    02", 547, 56, 11, muted, latin, right: true)
    label(g, scan ? "出发前的准备" : "城市漫步计划", 47, 113, 37, ink, bold)
    label(g, scan ? "出门前核对随身物品，沿途留意河岸的三个小细节。" : "沿着南岸走过老码头、桥下书店和日落时分的灯塔。", 49, 143, 14, muted)
    illustration(g, scan)
    let details = scan ?
        [("随身物品", "水壶和轻便雨衣"), ("记录工具", "相机或手机"), ("建议穿着", "舒适的步行鞋")] :
        [("出发日期", "2027年4月17日"), ("集合地点", "南岸码头东门"), ("步行距离", "约 3.5 公里")]
    for i in details.indices {
        let x: CGFloat = [48, 239, 417][i]
        label(g, details[i].0, x, 359, 11, muted, bold)
        label(g, details[i].1, x, 387, 16, ink, bold)
    }
    g.line(pt(48, 411), pt(547, 411), gray, 0.75)
    label(g, scan ? "沿途观察" : "沿途安排", 48, 457, 21, ink, bold)
    let rows = scan ?
        [("01", "老码头的地砖", "找一块刻着年份的地砖，记下上面的数字。"),
         ("02", "桥下的光影", "等一辆车经过，看看桥下的光线有什么变化。"),
         ("03", "灯塔的颜色", "日落前后各拍一张照片，比较两张照片里的天空。")] :
        [("14:00", "南岸老码头", "在东门的蓝色路牌下集合，沿河岸向西出发。"),
         ("15:20", "桥下书店", "在靠窗的长桌休息，给朋友寄一张明信片。"),
         ("17:00", "白塔公园", "从公园北门沿石阶上行，在灯塔旁看江面落日。")]
    for i in rows.indices {
        let y: CGFloat = 500 + CGFloat(i)*73
        let (time, name, body) = rows[i]
        label(g, time, 49, y, 15, blue, digits)
        label(g, name, 131, y, 15, ink, bold)
        label(g, body, 131, y+23, 13, muted)
    }
    g.fill(rect(48, 720, 3, 17), accent)
    label(g, scan ? "返程时请带走所有随身物品。" : "如遇大雨，集合地点改为桥下书店一楼。", 61, 734, 13, ink)
    g.line(pt(48, 772), pt(547, 772), gray, 0.7)
    label(g, "纸间 PDF  ·  示例文档", 48, 797, 10, muted)
    label(g, scan ? "扫描页" : "文字页", 547, 797, 10, muted, right: true)
}

let sample = root.appendingPathComponent("Sample.pdf")
var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
let options = [kCGPDFContextTitle: "城市漫步计划", kCGPDFContextAuthor: "纸间 PDF"] as CFDictionary
let pdf = CGContext(sample as CFURL, mediaBox: &bounds, options)!
pdf.beginPDFPage(nil)
flip(pdf, 842); design(pdf, false)
pdf.endPDFPage()
pdf.beginPDFPage(nil)
let scan = bitmap(595*3, 842*3)
flip(scan, 842, 3)
design(scan, true)
pdf.draw(scan.makeImage()!, in: bounds)
pdf.endPDFPage()
pdf.closePDF()
let verify = PDFDocument(url: sample)!
precondition(verify.pageCount == 2)
print(verify.page(at: 0)?.string ?? "First page is missing its text layer")
print("Page 2 text length:", verify.page(at: 1)?.string?.count ?? 0)
