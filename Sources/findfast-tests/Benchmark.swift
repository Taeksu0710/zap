import Foundation
import FindFastCore

// Run in release mode with --benchmark. Keep all synthetic data out of the user's cache.
func benchmark() async throws {
    let storage = FileManager.default.temporaryDirectory.appendingPathComponent("zap-check-" + UUID().uuidString)
    let root = storage.appendingPathComponent("test-root")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    IndexFile.baseDirectoryOverride = storage
    defer {
        try? FileManager.default.removeItem(at: storage)
        IndexFile.baseDirectoryOverride = nil
    }
    let store = IndexStore()
    let path = Scanner.normalizedRoot(root.path)
    let entries = (0..<450_000).map { i in
        FileEntry(name: i % 10 == 0 ? "나눔고딕-\(i).txt" : "report-\(i).pdf",
                  parentPath: path, isDirectory: false, size: 50,
                  mtime: Int64(i), crtime: 0, fileID: UInt64(i))
    }
    try IndexFile.save(entries: entries, scanRoot: path)
    let count = await store.loadOrBuild(root: root.path)
    guard count == entries.count else { throw IndexFileError.corrupted("benchmark fixture was not loaded") }
    for (q, expected) in [("", 500), ("r", 500), ("ext:pdf", 500), ("ㄴㄴ", 500), ("report-12345", 10)] {
        let parsed = QueryParser.parse(q)
        var times = [Double]()
        for _ in 0..<7 {
            let start = DispatchTime.now().uptimeNanoseconds
            let hits = await store.search(parsed, limit: 500, sortOrder: .modified, ascending: false)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            guard hits.count == expected else { throw IndexFileError.corrupted("wrong hit count for \(q)") }
        }
        print(q.debugDescription, expected, String(format: "%.3f ms", times.sorted()[3]))
    }
}
