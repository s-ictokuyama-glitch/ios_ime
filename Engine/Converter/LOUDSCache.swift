final class LOUDSCache {
    static let limit = 4 * 1024 * 1024

    private final class Entry {
        let key: String
        let value: LOUDS
        weak var older: Entry?
        var newer: Entry?

        init(_ key: String, _ value: LOUDS) {
            self.key = key
            self.value = value
        }
    }

    private var entries: [String: Entry] = [:]
    private var oldest: Entry?
    private var newest: Entry?
    private(set) var bytes = 0

    subscript(key: String) -> LOUDS? {
        get {
            guard let entry = entries[key] else { return nil }
            if entry !== newest {
                unlink(entry)
                append(entry)
            }
            return entry.value
        }
        set {
            removeValue(forKey: key)
            guard let value = newValue, value.allocatedBytes <= Self.limit else { return }
            while bytes + value.allocatedBytes > Self.limit, let oldest {
                removeValue(forKey: oldest.key)
            }
            let entry = Entry(key, value)
            entries[key] = entry
            append(entry)
            bytes += value.allocatedBytes
        }
    }

    func removeValue(forKey key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        bytes -= entry.value.allocatedBytes
        unlink(entry)
    }

    private func unlink(_ entry: Entry) {
        if entry === oldest { oldest = entry.newer }
        if entry === newest { newest = entry.older }
        entry.older?.newer = entry.newer
        entry.newer?.older = entry.older
        entry.newer = nil
        entry.older = nil
    }

    private func append(_ entry: Entry) {
        if oldest == nil { oldest = entry }
        entry.older = newest
        newest?.newer = entry
        newest = entry
    }
}
