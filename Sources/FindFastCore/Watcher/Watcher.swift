import Foundation
import CoreServices

struct Changes: Sendable {
    var dirs = Set<String>()
    var eventID: UInt64 = 0
    var historyDone = false

    mutating func merge(_ other: Changes) {
        dirs.formUnion(other.dirs)
        eventID = max(eventID, other.eventID)
        historyDone = historyDone || other.historyDone
    }
}

// The stream retains its context until all outstanding callbacks finish.
private final class Callback {
    let root: String
    let receive: (Changes) -> Void

    init(root: String, receive: @escaping (Changes) -> Void) {
        self.root = root
        self.receive = receive
    }
}

private func deliver(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
    let pointers = paths.assumingMemoryBound(to: UnsafeMutablePointer<CChar>.self)
    var batch = Changes()
    for i in 0..<count {
        let flag = Int(flags[i])
        if flag & kFSEventStreamEventFlagHistoryDone != 0 {
            batch.historyDone = true
            continue
        }
        batch.eventID = max(batch.eventID, ids[i])
        if flag & (kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped |
                   kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged) != 0 {
            batch.dirs.insert(callback.root)
            continue
        }
        let path = String(cString: pointers[i]).precomposedStringWithCanonicalMapping
        if path == callback.root || flag & (kFSEventStreamEventFlagMustScanSubDirs |
            kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0 {
            batch.dirs.insert(path)
        } else {
            // Recursive enumeration of the parent also picks up moved subtrees.
            batch.dirs.insert((path as NSString).deletingLastPathComponent)
        }
    }
    callback.receive(batch)
}

final class Watcher {
    private let queue = DispatchQueue(label: "net.youngsam.findfast.watcher", qos: .utility)
    private var stream: FSEventStreamRef?

    func start(root: String, since: UInt64, receive: @escaping (Changes) -> Void) -> Bool {
        stop()
        let box = Callback(root: root, receive: receive)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                if let ptr { _ = Unmanaged<Callback>.fromOpaque(ptr).retain() }
                return ptr
            },
            release: { ptr in
                if let ptr { Unmanaged<Callback>.fromOpaque(ptr).release() }
            }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        let created = withExtendedLifetime(box) {
            FSEventStreamCreate(nil, deliver, &context, [root] as CFArray,
                since == 0 ? UInt64.max : since, 0.5, FSEventStreamCreateFlags(flags))
        }
        guard let created else { return false }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        return true
    }

    // Called on a background dispatch queue. Wait for the history boundary
    // before returning cached results, including for a one-shot CLI search.
    static func replay(root: String, since: UInt64) -> Changes? {
        let now = FSEventsGetCurrentEventId()
        guard since > 0, since <= now else { return nil }
        if since == now { return Changes(eventID: since) }
        let watcher = Watcher()
        let done = DispatchSemaphore(value: 0)
        var history = Changes(eventID: since)
        guard watcher.start(root: root, since: since, receive: { batch in
            guard !history.historyDone else { return }
            history.merge(batch)
            if history.historyDone { done.signal() }
        }) else { return nil }
        defer { watcher.stop() }
        guard done.wait(timeout: .now() + 3) == .success else { return nil }
        return watcher.queue.sync { history }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
