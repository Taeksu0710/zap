import Foundation

public enum SearchSortOrder: String, CaseIterable, Sendable {
    case relevance, name, modified, created
}

public enum IndexUpdate: Sendable {
    case progress(Int)
    case changed(Int, skipped: Int)
    case warning(String)
}

private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try work() })
        }
    }
}

public actor IndexStore {
    private(set) var index: BuiltIndex = .empty
    private var snapshot: ScanSnapshot?
    private var generation = 0
    private var watcher: Watcher?
    private var listener: Task<Void, Never>?
    private var pending = Changes()
    private var worker: Task<Void, Never>?
    private static let writer = DispatchQueue(label: "net.youngsam.findfast.save", qos: .utility)
    private let notifications: AsyncStream<IndexUpdate>.Continuation
    public nonisolated let updates: AsyncStream<IndexUpdate>
    public private(set) var lastBuildDuration: TimeInterval = 0
    public private(set) var lastError: String?
    public private(set) var saveError: String?
    public var isWatching: Bool { watcher != nil }
    public var entryCount: Int { index.count }
    public var skippedCount: Int { snapshot?.skipped.count ?? 0 }
    public var currentRoot: String? { snapshot?.root }

    public init() {
        (updates, notifications) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(32))
    }

    deinit {
        listener?.cancel()
        notifications.finish()
    }

    @discardableResult
    public func build(root: String = "/") async -> Int {
        await replace(root: root, useCache: false)
    }

    @discardableResult
    public func loadOrBuild(root: String = "/") async -> Int {
        await replace(root: root, useCache: true)
    }

    private func replace(root input: String, useCache: Bool) async -> Int {
        let start = Date()
        let restoreWatch = watcher != nil
        stopWatching()
        let token = generation
        lastError = nil
        saveError = nil
        do {
            let (fresh, built, needsSave) = try await background { [weak self] in
                let root = try ScanSnapshot.validate(input)
                let (fresh, needsSave) = try ScanSnapshot.load(root: root, useCache: useCache) { [weak self] count in
                    Task { await self?.progress(count, token: token) }
                }
                return (fresh, IndexBuilder.build(from: fresh.entries), needsSave)
            }
            guard token == generation else { return 0 }
            snapshot = fresh
            index = built
            lastBuildDuration = needsSave ? Date().timeIntervalSince(start) : 0
            if useCache && needsSave { await saveIndex() }
            return built.count
        } catch {
            guard token == generation else { return 0 }
            lastError = String(describing: error)
            if restoreWatch { startWatching() }
            return 0
        }
    }

    private func progress(_ count: Int, token: Int) {
        if generation == token { notifications.yield(.progress(count)) }
    }

    // Submit while still isolated. FIFO ensures a slower, older write never
    // replaces a newer snapshot, even across windows in this process.
    public func saveIndex() async {
        guard let snapshot, snapshot.skipped.isEmpty else { return }
        // Watching the cache directory itself must not cause a save/rescan loop.
        guard snapshot.root != Scanner.normalizedRoot(IndexFile.indexURL.deletingLastPathComponent().path)
        else { return }
        let token = generation
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Self.writer.async {
                    continuation.resume(with: Result {
                        try IndexFile.save(entries: snapshot.entries, scanRoot: snapshot.root,
                                           savedEventID: snapshot.eventID)
                    })
                }
            }
        } catch {
            if token == generation {
                let message = "인덱스 저장 실패 · \(error)"
                saveError = message
                notifications.yield(.warning(message))
            }
        }
    }

    @discardableResult
    public func startWatching(root: String? = nil) -> Bool {
        guard let snapshot else { return false }
        if let root, Scanner.normalizedRoot(root) != snapshot.root { return false }
        stopWatching()
        let token = generation
        let watch = Watcher()
        // The serial callback queue yields in event-ID order, even while a
        // previous scan is awaiting I/O. Only the worker commits checkpoints.
        let (events, sink) = AsyncStream<Changes>.makeStream()
        guard watch.start(root: snapshot.root, since: snapshot.eventID, receive: { batch in
            if !batch.dirs.isEmpty { sink.yield(batch) }
        }) else { return false }
        watcher = watch
        listener = Task { [weak self] in
            for await batch in events {
                guard !Task.isCancelled else { break }
                await self?.enqueue(batch, token: token)
            }
        }
        return true
    }

    public func stopWatching() {
        generation += 1
        watcher?.stop()
        watcher = nil
        listener?.cancel()
        listener = nil
        worker?.cancel()
        worker = nil
        pending = Changes()
    }

    public func handleDirtyPaths(_ dirs: Set<String>) async {
        let paths = dirs.filter { !$0.split(separator: "/").contains("..") }
        enqueue(Changes(dirs: Set(paths.map(Scanner.normalizedRoot))), token: generation)
        await worker?.value
    }

    private func enqueue(_ changes: Changes, token: Int) {
        guard generation == token, let snapshot else { return }
        var batch = changes
        batch.dirs = changes.dirs.filter {
            Scanner.contains($0, in: snapshot.root) && !Scanner.isPathExcluded($0, root: snapshot.root)
        }
        guard !batch.dirs.isEmpty else { return }
        pending.merge(batch)
        if worker == nil {
            worker = Task { await self.drain(token: token) }
        }
    }

    private func drain(token: Int) async {
        defer { if generation == token { worker = nil } }
        while token == generation, !pending.dirs.isEmpty, let previous = snapshot {
            let batch = pending
            pending = Changes()
            do {
                let (fresh, built) = try await background {
                    var copy = previous
                    let changed = try copy.refresh(batch) { _ in }
                    return (copy, changed ? IndexBuilder.build(from: copy.entries) : nil)
                }
                guard token == generation else { return }
                guard let built else { continue }
                snapshot = fresh
                index = built
                notifications.yield(.changed(index.count, skipped: skippedCount))
                await saveIndex()
            } catch {
                guard token == generation else { return }
                stopWatching()
                notifications.yield(.warning(String(describing: error)))
            }
        }
    }
}
