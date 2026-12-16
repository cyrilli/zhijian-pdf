import Foundation
import PDFKit

@main
struct BulkSmoke {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let b = BulkWorkspace()
        defer { b.cleanUp() }
        func complete() async throws {
            while b.running { try await Task.sleep(nanoseconds: 40_000_000) }
        }
        let names = ["north/delivery.pdf", "south/delivery.pdf", "express.pdf", "unrelated.pdf", "scan.pdf"]
        let files = names.map { root.appendingPathComponent($0) }
        let originals = try files.map { try Data(contentsOf: $0) }
        let bad = root.appendingPathComponent("broken.pdf")
        try Data("broken".utf8).write(to: bad)
        b.add(files + [files[0], bad])
        precondition(b.files.count == 6 && !b.canScan)
        b.rule.find = "Quill & Comet Workshop\nDispatch Room 07\n42 Paper Lantern Walk\nCloudmere, ZZ 00000\nExampleland"
        b.rule.replacement = "Incomplete"
        precondition(!b.canScan)
        b.rule.replacement = "Blue Kite Studio\nMail Room 12\n85 Lantern Lane\nSkyford, ZZ 00001\nSample Isles"
        precondition(b.canScan)
        b.scan()
        try await complete()
        for file in b.files { print(file.source.lastPathComponent, file.summary) }
        precondition(b.checked && b.canSave && b.totalMatches == 4)
        precondition(b.ready.count == 3 && b.failed == 1 && b.noMatches == 2)
        precondition(b.files.first?.report?.pages == [1, 2])
        func exportAndCheck() async throws -> URL {
            b.export(to: root)
            try await complete()
            precondition(b.saved == 3 && b.ready.allSatisfy { $0.exportFailure == nil })
            let folder = b.folder!.standardizedFileURL
            let results = b.files.compactMap(\.exported).map(\.standardizedFileURL)
            precondition(Set(results).count == 3)
            precondition(results.contains(folder.appendingPathComponent("express.pdf")))
            let deliveries = results.filter { $0.lastPathComponent == "delivery.pdf" }
            precondition(deliveries.count == 2)
            precondition(Set(deliveries.map { $0.deletingLastPathComponent() }).count == 2)
            for row in b.ready {
                let output = row.exported!.standardizedFileURL
                precondition(output.lastPathComponent == row.source.lastPathComponent)
                precondition(output.pathComponents.starts(with: folder.pathComponents))
                let text = PDFDocument(url: output)?.string ?? ""
                precondition(text.contains("Blue Kite Studio") && !text.contains("Quill & Comet Workshop"))
                let actual = try Data(contentsOf: output)
                let expected = try Data(contentsOf: row.preview!.result)
                precondition(actual == expected)
            }
            return folder
        }
        let firstFolder = try await exportAndCheck()
        let secondFolder = try await exportAndCheck()
        precondition(secondFolder != firstFolder)
        b.rule.find = "Lantern"
        precondition(!b.canSave && !b.checked)
        b.rule.replacement = "Ribbon"
        b.scan()
        b.cancelRequested = true
        try await complete()
        precondition(!b.canSave && b.stopped)
        b.remove(b.files.last!)
        b.scan()
        try await complete()
        precondition(b.totalMatches == 4 && b.canSave)
        b.clear()
        precondition(b.files.isEmpty && !b.canScan && !b.canSave)
        let after = try files.map { try Data(contentsOf: $0) }
        precondition(after == originals)
        print("PASS — 保留原文件名、同名分目录、去重、异常隔离、预览、匹配计数、停止、重试、重复导出和原件校验")
    }
}
