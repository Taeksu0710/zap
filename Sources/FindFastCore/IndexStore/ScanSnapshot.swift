import Foundation
import CoreServices

public struct ScanFailure: Error, Sendable, CustomStringConvertible {
    public let path: String
    public let code: Int32

    public var description: String {
        let reason: String
        switch code {
        case EACCES, EPERM: reason = "접근 권한이 없습니다"
        case ENOENT: reason = "폴더를 찾을 수 없습니다"
        case ENOTDIR: reason = "폴더가 아닙니다"
        case ENXIO, ENODEV, EIO: reason = "디스크에 접근할 수 없습니다"
        default: reason = String(cString: strerror(code))
        }
        return "\(reason) (\(path))"
    }
}

private final class ScanIssues: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var errors: [String: Int32] = [:]

    func record(_ path: String, _ code: Int32) {
        lock.withLock { errors[path] = code }
    }
}

struct ScanSnapshot: Sendable {
    let root: String
    var entries: [FileEntry] = []
    var eventID: UInt64
    var skipped: [String: Int32] = [:]

    static func validate(_ input: String) throws -> String {
        guard !input.isEmpty else { throw ScanFailure(path: input, code: ENOENT) }
        let root = Scanner.normalizedRoot(input)
        let fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ScanFailure(path: root, code: errno) }
        close(fd)
        return root
    }

    static func load(root: String, useCache: Bool, progress: @Sendable @escaping (Int) -> Void)
        throws -> (snapshot: Self, needsSave: Bool) {
        if useCache, let saved = try? IndexFile.loadSnapshot(expecting: root),
           let history = Watcher.replay(root: root, since: saved.eventID) {
            var result = Self(root: root, entries: saved.entries, eventID: saved.eventID)
            let changed = try result.refresh(history, progress: progress)
            return (result, changed)
        }
        // Capture the checkpoint before scanning to include concurrent edits on restart.
        var result = Self(root: root, eventID: FSEventsGetCurrentEventId())
        _ = try result.refresh(Changes(dirs: [root]), progress: progress)
        return (result, true)
    }

    mutating func refresh(_ batch: Changes, progress: @Sendable @escaping (Int) -> Void) throws -> Bool {
        let root = self.root
        let cacheDir = Scanner.normalizedRoot(IndexFile.indexURL.deletingLastPathComponent().path)
        var dirs = Set<String>()
        for path in batch.dirs {
            guard Scanner.contains(path, in: root), !Scanner.isPathExcluded(path, root: root),
                  !path.split(separator: "/").contains("..") else { continue }
            let dir = Scanner.normalizedRoot(path)
            guard (dir != cacheDir || dir == root), Scanner.contains(dir, in: root),
                  !Scanner.isPathExcluded(dir, root: root) else { continue }
            dirs.insert(dir)
        }
        eventID = max(eventID, batch.eventID)
        guard !dirs.isEmpty else { return false }
        // Keep only topmost changed directories. Path-component boundaries
        // matter here, e.g. changing "work" must not remove "workshop".
        let top = dirs.filter { path in
            var parent = path
            while parent != root {
                let next = (parent as NSString).deletingLastPathComponent
                if next == parent || dirs.contains(next) { return false }
                parent = next
            }
            return true
        }
        let builder = IndexBuilder()
        let issues = ScanIssues()
        for dir in top {
            Scanner.scan(root: dir, onError: issues.record) { batch in
                if let count = builder.add(batch) { progress(count) }
            }
        }
        if let code = issues.errors[root] { throw ScanFailure(path: root, code: code) }
        // Many files share a parent. Avoid a file-by-directory cross product
        // after a large transfer or a long period with the app closed.
        var affectedParents: [String: Bool] = [:]
        func affected(_ path: String) -> Bool {
            if top.count == 1, let first = top.first { return Scanner.contains(path, in: first) }
            if let cached = affectedParents[path] { return cached }
            var current = path
            while current != root && !top.contains(current) {
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current { break }
                current = parent
            }
            let result = top.contains(current)
            affectedParents[path] = result
            return result
        }
        skipped = skipped.filter { !affected($0.key) }
        for (dir, code) in issues.errors where code != ENOENT && code != ENOTDIR {
            skipped[dir] = code
        }
        if top.contains(root) {
            entries = builder.snapshotEntries()
        } else {
            entries.removeAll { affected($0.parentPath) }
            entries.append(contentsOf: builder.snapshotEntries())
        }
        return true
    }
}
