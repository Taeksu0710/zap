import Foundation

extension IndexStore {
    public func search(_ query: ParsedQuery, limit: Int = Int.max, sortOrder: SearchSortOrder = .relevance, ascending: Bool = true) -> [SearchResult] {
        guard limit > 0, index.count > 0, !Task.isCancelled else { return [] }
        let lower = query.raw.lowercased()
        let bytes = Array(lower.utf8)
        let ext = Set(query.extensionFilter)
        var candidates = index.mtimeSortedIndices
        var timeOrdered = true
        if ext.count == 1, let key = ext.first {
            guard let ids = index.extensionIndex[key] else { return [] }
            candidates = ids
        }
        if query.isJamoQuery {
            for key in HangulDecomposer.indexKeys(query.raw) {
                guard let ids = index.jamoIndex[key] else { return [] }
                if ids.count < candidates.count { candidates = ids }
            }
        } else if lower.unicodeScalars.count >= 3 {
            // The rarest posting is a superset. Exact verification below avoids
            // building large intermediate sets for common substrings.
            for hash in TrigramIndex.trigrams(of: Array(lower.unicodeScalars)) {
                guard let ids = index.trigramIndex[hash] else { return [] }
                if ids.count < candidates.count {
                    candidates = ids
                    timeOrdered = false
                }
            }
        }

        func matches(_ i: Int) -> Bool {
            if !ext.isEmpty && !ext.contains(index.extensions[i]) { return false }
            if bytes.isEmpty { return true }
            if query.isJamoQuery { return jamoString(at: i).contains(query.raw) }
            return lowerContains(at: i, qBytes: bytes)
        }

        if sortOrder == .modified && timeOrdered {
            var results: [SearchResult] = []
            results.reserveCapacity(min(limit, 1000))
            for offset in candidates.indices {
                if offset & 255 == 0 && Task.isCancelled { return [] }
                let id = candidates[ascending ? candidates.count - offset - 1 : offset]
                if matches(Int(id)) {
                    results.append(makeResult(at: Int(id)))
                    if results.count == limit { break }
                }
            }
            return results
        }

        var matched: [(id: Int, rank: Int, key: String)] = []
        var previous: UInt32?
        for (offset, id) in candidates.enumerated() {
            if offset & 255 == 0 && Task.isCancelled { return [] }
            // A repeated trigram can add adjacent copies of the same ID.
            if previous == id { continue }
            previous = id
            let i = Int(id)
            guard matches(i) else { continue }
            var rank = 0
            if sortOrder == .relevance && !query.isJamoQuery && !bytes.isEmpty {
                let start = Int(index.lowerOffsets[i])
                if Int(index.lowerLengths[i]) != bytes.count {
                    rank = index.lowerBuffer[start..<(start + bytes.count)].elementsEqual(bytes) ? 1 : 2
                }
            }
            matched.append((i, rank, sortOrder == .name ? lowerString(at: i) : ""))
        }

        guard !Task.isCancelled else { return [] }
        var comparisons = 0
        do {
            try matched.sort { a, b in
                comparisons += 1
                if comparisons & 1023 == 0 { try Task.checkCancellation() }
                let i = a.id, j = b.id
                switch sortOrder {
                case .relevance:
                    if a.rank != b.rank { return a.rank < b.rank }
                    if index.nameLengths[i] != index.nameLengths[j] { return index.nameLengths[i] < index.nameLengths[j] }
                case .name:
                    if a.key != b.key { return ascending ? a.key < b.key : a.key > b.key }
                case .modified, .created:
                    let times = sortOrder == .modified ? index.mtimes : index.crtimes
                    if times[i] != times[j] { return ascending ? times[i] < times[j] : times[i] > times[j] }
                }
                let reverseTie = sortOrder == .modified && ascending
                return pathPrecedes(reverseTie ? j : i, reverseTie ? i : j, names: index.nameBuffer,
                    offsets: index.nameOffsets, lengths: index.nameLengths, parents: index.parentPaths,
                    parentIndices: index.parentIndices)
            }
        } catch { return [] }
        guard !Task.isCancelled else { return [] }
        return matched.prefix(limit).map { makeResult(at: $0.id) }
    }

    private func nameString(at i: Int) -> String {
        let offset = Int(index.nameOffsets[i])
        let length = Int(index.nameLengths[i])
        return index.nameBuffer.withUnsafeBufferPointer { buf in
            String(decoding: buf[offset..<(offset + length)], as: UTF8.self)
        }
    }

    private func lowerString(at i: Int) -> String {
        let offset = Int(index.lowerOffsets[i])
        let length = Int(index.lowerLengths[i])
        return index.lowerBuffer.withUnsafeBufferPointer { buf in
            String(decoding: buf[offset..<(offset + length)], as: UTF8.self)
        }
    }

    // Byte-level substring search against the pre-stored lowercased buffer.
    // Avoids any String allocation for candidates that don't match — the hot
    // path is O(candidates) calls, so every allocation saved here matters.
    private func lowerContains(at i: Int, qBytes: [UInt8]) -> Bool {
        let offset = Int(index.lowerOffsets[i])
        let length = Int(index.lowerLengths[i])
        let qLen = qBytes.count
        guard length >= qLen else { return false }
        return index.lowerBuffer.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress! + offset
            return qBytes.withUnsafeBufferPointer { qBuf in
                let qBase = qBuf.baseAddress!
                for start in 0...(length - qLen) {
                    if memcmp(base + start, qBase, qLen) == 0 { return true }
                }
                return false
            }
        }
    }

    private func jamoString(at i: Int) -> String {
        let offset = Int(index.jamoOffsets[i])
        let length = Int(index.jamoLengths[i])
        return index.jamoBuffer.withUnsafeBufferPointer { buf in
            String(decoding: buf[offset..<(offset + length)], as: UTF8.self)
        }
    }

    private func makeResult(at i: Int) -> SearchResult {
        let name = nameString(at: i)
        let parentPath = index.parentPaths[Int(index.parentIndices[i])]
        let fullPath = parentPath == "/" ? "/\(name)" : "\(parentPath)/\(name)"
        return SearchResult(
            name: name,
            path: fullPath,
            isDirectory: index.isDirectory[i],
            size: index.sizes[i],
            mtime: index.mtimes[i],
            crtime: index.crtimes[i]
        )
    }
}
