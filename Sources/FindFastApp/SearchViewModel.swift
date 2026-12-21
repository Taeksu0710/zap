import AppKit
import FindFastCore

@MainActor
final class SearchViewModel: ObservableObject {
    private static let rootPathDefaultsKey = "net.youngsam.findfast.rootPath"
    @Published var rootPath: String
    @Published var queryText = ""
    @Published var sortOrder: SearchSortOrder = .modified {
        didSet {
            guard oldValue != sortOrder else { return }
            sortAscending = sortOrder == .name || sortOrder == .relevance
        }
    }
    @Published var sortAscending = false
    @Published var results: [SearchResult] = []
    @Published var statusText = "인덱스 준비 중"
    @Published var warning: String?
    @Published var isIndexing = false
    @Published var watching = false
    @Published var skipped = 0

    private let defaults: UserDefaults
    private let store = IndexStore()
    private var count = 0
    private var searchTask: Task<Void, Never>?
    private var observation: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rootPath = defaults.string(forKey: Self.rootPathDefaultsKey) ?? NSHomeDirectory()
        observation = Task { [weak self, updates = store.updates] in
            for await update in updates {
                guard let self else { break }
                switch update {
                case .progress(let total):
                    if isIndexing { statusText = "\(total.formatted())개 확인 중…" }
                case .changed(let total, let omitted):
                    guard !isIndexing else { continue }
                    count = total
                    skipped = omitted
                    queryChanged()
                case .warning(let reason):
                    warning = reason
                    watching = await store.isWatching
                }
            }
        }
    }

    deinit {
        observation?.cancel()
        searchTask?.cancel()
    }

    func loadAndWatch() { load(rescan: false) }
    func rebuildIndex() { load(rescan: true) }

    private func load(rescan: Bool) {
        guard !isIndexing else { return }
        let selected = rootPath
        searchTask?.cancel()
        isIndexing = true
        watching = false
        warning = nil
        statusText = rescan ? "폴더 스캔 중…" : "인덱스 불러오는 중…"
        Task {
            let total = rescan ? await store.build(root: selected) : await store.loadOrBuild(root: selected)
            if let error = await store.lastError {
                warning = error
                watching = await store.isWatching
                if let previous = await store.currentRoot { rootPath = previous }
            } else {
                if rescan { await store.saveIndex() }
                count = total
                skipped = await store.skippedCount
                rootPath = await store.currentRoot ?? selected
                defaults.set(rootPath, forKey: Self.rootPathDefaultsKey)
                watching = await store.startWatching()
                if !watching { warning = "실시간 감시를 시작할 수 없습니다. 변경 후 다시 스캔하세요." }
            }
            isIndexing = false
            queryChanged()
        }
    }

    func queryChanged() {
        searchTask?.cancel()
        guard !isIndexing else { return }
        let parsed = QueryParser.parse(queryText)
        let order = sortOrder, ascending = sortAscending
        searchTask = Task { [weak self, store] in
            guard !Task.isCancelled else { return }
            let start = Date()
            let found = await store.search(parsed, limit: 501, sortOrder: order, ascending: ascending)
            guard !Task.isCancelled, let self else { return }
            let elapsed = String(format: "%.2f", Date().timeIntervalSince(start) * 1000)
            results = Array(found.prefix(500))
            if parsed.raw.isEmpty && parsed.extensionFilter.isEmpty {
                statusText = "전체 \(count.formatted())개 · \(results.count)개 표시"
            } else {
                statusText = (found.count > 500 ? "상위 500개 표시" : "검색 결과 \(found.count)개") + " · \(elapsed)ms"
            }
        }
    }

    func open(_ result: SearchResult, reveal: Bool = false) {
        let url = URL(fileURLWithPath: result.path)
        guard FileManager.default.fileExists(atPath: result.path) else {
            warning = "파일을 찾을 수 없습니다. \(result.name)"
            return
        }
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if !NSWorkspace.shared.open(url) {
            warning = "파일을 열 수 없습니다. \(result.name)"
        }
    }
}
