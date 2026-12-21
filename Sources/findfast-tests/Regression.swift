import Foundation
import FindFastCore

@MainActor
func regressionChecks(_ check: Check) async {
    let fm = FileManager.default
    let cache = fm.temporaryDirectory.appendingPathComponent("zap-regression-\(UUID())")
    IndexFile.baseDirectoryOverride = cache
    defer {
        try? fm.removeItem(at: cache)
        IndexFile.baseDirectoryOverride = nil
    }

    check.suite("CLI flags") {
        for input in [["-s", "-p", "/tmp"], ["-s", "x", "-p"], ["-p", "--search", "x"]] {
            let parsed = CLIArguments.parse(["findfast"] + input, defaultRoot: "/")
            check.isTrue(parsed.searchTerm == nil, "reject \(input)")
        }
    }

    await check.suite("search") {
        let dir = try makeFixture()
        defer { try? fm.removeItem(at: dir) }
        try Data().write(to: dir.appendingPathComponent("aaaaaa.TxT"))
        try Data().write(to: dir.appendingPathComponent("나눔나눔.txt"))
        let store = IndexStore()
        _ = await store.build(root: dir.path)
        for order in SearchSortOrder.allCases {
            for limit in [-1, 0] {
                check.equal(await store.search(QueryParser.parse(""), limit: limit, sortOrder: order).count, 0, "limit")
            }
            for ascending in [true, false] {
                let all = await store.search(QueryParser.parse(""), sortOrder: order, ascending: ascending)
                let subset = await store.search(QueryParser.parse(""), limit: 2, sortOrder: order, ascending: ascending)
                check.equal(subset, Array(all.prefix(2)), "prefix \(order)")
                if order == .name {
                    let names = all.map { $0.name.lowercased() }
                    check.equal(names, names.sorted(by: ascending ? (<) : (>)), "name order")
                }
                if order == .modified || order == .created {
                    let times = all.map { order == .modified ? $0.mtime : $0.crtime }
                    check.equal(times, times.sorted(by: ascending ? (<) : (>)), "time order")
                }
            }
        }
        for (term, hits) in [("ㄴㄴ", 3), ("ㄴㄴㄴ", 1), ("ㄴㄴ *.TXT", 2), ("ext:pdf *.txt", 5),
                             ("aaa", 1), ("*.ttf ㄴ", 1), ("ext:xyz", 0), ("report ext:pdf", 1)] {
            for order in SearchSortOrder.allCases {
                let results = await store.search(QueryParser.parse(term), sortOrder: order)
                check.equal(results.count, hits, "\(term) \(order)")
                check.equal(Set(results.map(\.path)).count, hits, "unique \(term)")
            }
        }
    }

    await check.suite("reconciliation") {
        let dir = try makeFixture()
        let other = try makeFixture()
        defer {
            try? fm.removeItem(at: dir)
            try? fm.removeItem(at: other)
        }
        let store = IndexStore()
        let root = Scanner.normalizedRoot(dir.path)
        _ = await store.build(root: dir.path + "/")
        await store.handleDirtyPaths([root, root + "/sub1", root + "/sub1/sub2", other.path])
        check.equal(await store.entryCount, 7, "nested and outside")
        let sibling = dir.appendingPathComponent("sub10")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
        await store.handleDirtyPaths([root])
        try Data().write(to: sibling.appendingPathComponent("동시A.txt"))
        try Data().write(to: dir.appendingPathComponent("sub1/동시B.txt"))
        async let a: Void = store.handleDirtyPaths([sibling.path])
        async let b: Void = store.handleDirtyPaths([root + "/sub1"])
        _ = await (a,b)
        check.equal(await store.entryCount, 10, "concurrent count")
        check.equal(await store.search(QueryParser.parse("동시")).count, 2, "concurrent hits")
        let saved = try IndexFile.load(expecting: root)
        check.equal(saved.count, 10, "saved count")
        check.equal(Set(saved.map(\.fullPath)).count, 10, "saved unique")
        let previous = try Data(contentsOf: IndexFile.indexURL)
        for invalid in [root + "/missing", root + "/report.pdf", ""] {
            _ = await store.loadOrBuild(root: invalid)
            check.isTrue(await store.lastError != nil, "error for invalid root")
            check.equal(await store.entryCount, 10, "keep valid index")
            let data = try Data(contentsOf: IndexFile.indexURL)
            check.equal(data, previous, "keep valid cache")
        }
        _ = await store.build(root: other.path)
        await store.handleDirtyPaths([root])
        check.equal(await store.entryCount, 7, "ignore old root")
    }

    await check.suite("relative roots") {
        let cwd = fm.currentDirectoryPath
        let dir = try makeFixture()
        defer {
            _ = fm.changeCurrentDirectoryPath(cwd)
            try? fm.removeItem(at: dir)
        }
        for (path, expected) in [(dir.path, 7), (dir.path + "/sub1", 3)] {
            guard fm.changeCurrentDirectoryPath(path) else { throw CocoaError(.fileReadNoSuchFile) }
            let store = IndexStore()
            check.equal(await store.loadOrBuild(root: "."), expected, "relative root")
            check.equal(await store.currentRoot, Scanner.normalizedRoot(path), "absolute root")
        }
    }

    await check.suite("cache validation") {
        let dir = try makeFixture()
        defer { try? fm.removeItem(at: dir) }
        let long = dir.appendingPathComponent(String(repeating: "가", count: 65))
        try fm.createDirectory(at: long, withIntermediateDirectories: false)
        let root = Scanner.normalizedRoot(long.path)
        check.isTrue(root.utf8.count > 255, "long fixture")
        let record = FileEntry(name: "한글", parentPath: root, isDirectory: false, size: 0, mtime: 2, crtime: 1, fileID: 4)
        try IndexFile.save(entries: [record], scanRoot: root)
        let loaded = try IndexFile.load(expecting: root)
        check.equal(loaded.first?.fullPath, record.fullPath, "long root")
        let clean = try Data(contentsOf: IndexFile.indexURL)
        for offset in [12, 16, 20, 28, 36, 44, 84, 512 + root.utf8.count + 32] {
            var broken = clean
            for i in offset..<(offset + 8) { broken[i] = 255 }
            try broken.write(to: IndexFile.indexURL)
            do {
                _ = try IndexFile.load(expecting: root)
                check.isTrue(false, "accepted corrupt field \(offset)")
            } catch IndexFileError.corrupted { }
        }
        let store = IndexStore()
        _ = await store.loadOrBuild(root: root)
        let repaired = try IndexFile.load(expecting: root)
        check.equal(repaired.count, 0, "repair damaged cache")
    }

    await check.suite("offline changes") {
        let dir = try makeFixture()
        defer { try? fm.removeItem(at: dir) }
        let store = IndexStore()
        _ = await store.loadOrBuild(root: dir.path)
        try fm.removeItem(at: dir.appendingPathComponent("report.pdf"))
        try Data().write(to: dir.appendingPathComponent("sub1/재시작.txt"))
        try await Task.sleep(for: .seconds(2))
        let restarted = IndexStore()
        _ = await restarted.loadOrBuild(root: dir.path)
        check.equal(await restarted.search(QueryParser.parse("report")).count, 0, "removed offline")
        check.equal(await restarted.search(QueryParser.parse("재시작")).count, 1, "created offline")
        check.equal(await restarted.entryCount, 7, "no duplicate replay")
    }
}
