import SwiftUI
import PDFKit

@main
struct BatchSmoke {
    @MainActor static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let file = try Session.open(source)
        defer { file.cleanUp() }
        let model = Workspace()
        model.session = file
        model.pageInfo = file.info
        model.rebuildItems()
        let box = CGRect(x: 50, y: 112, width: 280, height: 103)
        model.selectRegion(box)
        guard var draft = model.batch else { throw Problem("框选没有匹配到地址") }
        let old = draft.rows.map { $0.edit.text }
        precondition(old.count == 5 && old.last == "Exampleland")
        precondition(!draft.valid && !model.hasDraft)
        let new = ["Blue Kite Studio", "Mail Room 12", "85 Lantern Lane", "Skyford, ZZ 00001", "hello@example.org"]
        draft.text = new.dropLast().joined(separator: "\n")
        precondition(!draft.valid && draft.modified)
        draft.text = new.joined(separator: "\r\n") + "\r\n"
        precondition(draft.valid && draft.changeCount == 5 && draft.values == new)
        model.batch = draft
        precondition(model.canApply && model.isDirty)
        let changed = draft.replacing(in: [])
        precondition(changed.allSatisfy { $0.preserveStyle == true && $0.allowFallback == false })
        let result = try Engine.renderPreview(file, changed)
        precondition(result.widths.count == 5)
        let export = file.dir.appendingPathComponent(file.source.lastPathComponent)
        let original = try Data(contentsOf: file.source)
        try file.export(result.url, to: export)
        let afterExport = try Data(contentsOf: file.source)
        precondition(original == afterExport && export.lastPathComponent == source.lastPathComponent)
        let exported = try Engine.inspect(export, 0)
        precondition(exported.lines.count == file.info.lines.count)
        let content = PDFDocument(url: export)?.string ?? ""
        for (index, edit) in changed.enumerated() {
            precondition(content.contains(new[index]) && !content.contains(old[index]))
            let written = exported.lines.first { $0.text == new[index] }!
            precondition(written.font == "Helvetica" && written.size == 13)
            precondition(written.color == edit.color && abs(written.y-edit.y) < 0.01 && abs(written.x-edit.x) < 0.01)
            let row = PageItem(id: edit.id.uuidString, edit: edit, modified: true, width: result.widths[edit.id.uuidString])
            precondition(abs(row.rect.width - written.w) < 0.1)
        }
        let untouched = file.info.lines.filter { !old.contains($0.text) }
        precondition(untouched.count == 3 && untouched.allSatisfy(exported.lines.contains))
        draft.text = [old[0], "", old[2], old[3], old[4]].joined(separator: "\n")
        precondition(draft.valid && draft.clearCount == 1 && draft.replacing(in: []).count == 1)
        let again = BatchDraft(rows: changed.map { PageItem(id: $0.id.uuidString, edit: $0, modified: true) }, page: file.info)
        var restore = again
        restore.text = old.joined(separator: "\n")
        precondition(restore.replacing(in: changed).isEmpty)
        print("PASS — 框选五行、行数校验、空行、字体、字号、定位、相邻内容、恢复原文")
    }
}
