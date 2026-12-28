import KanaKanjiConverterModule

enum KeyboardModel: Int, CaseIterable, Codable, Sendable {
    case standard, highPrecision
}

struct PersonalData: Codable, Equatable, Sendable {
    enum Invalid: Error { case version, settings, word, limit }

    static let maxJSONBytes = 2_097_152
    static let maxReadings = 256
    static let maxWords = 8
    static let maxUnigrams = 512

    private(set) var version = 1
    var model = KeyboardModel.standard
    var alphabetLayout: AlphabetLayout?
    var delayMilliseconds = 180
    var dictionary: [String: [String]] = [:]
    var pinned: [String: String] = [:]
    var blocked: [String: Set<String>] = [:]
    var profile = PersonalProfile()
    var corrections: [Correction] = []
    private(set) var conversionCount = 0
    private(set) var unigrams: [String: Int] = [:]
    private var entries: [String] = []
    private var oldest = 0

    static func validTerm(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 128
            && !text.allSatisfy(\.isWhitespace)
            && !text.unicodeScalars.contains {
                $0.properties.generalCategory == .control || (0xEE00...0xEE08).contains($0.value)
            }
    }

    static func validProfile(_ profile: PersonalProfile) -> Bool {
        [profile.profile, profile.topic, profile.style, profile.preference].allSatisfy {
            $0.isEmpty || validTerm($0)
        }
    }

    func validate() throws {
        guard version == 1 else { throw Invalid.version }
        guard (100...350).contains(delayMilliseconds), Self.validProfile(profile) else { throw Invalid.settings }
        guard dictionary.count <= Self.maxReadings, pinned.count <= Self.maxReadings,
              blocked.count <= Self.maxReadings, unigrams.count <= Self.maxUnigrams,
              entries.count == unigrams.count, Set(entries) == Set(unigrams.keys),
              (0..<Self.maxUnigrams).contains(oldest), entries.count == Self.maxUnigrams || oldest == 0,
              corrections.count <= 4 else { throw Invalid.limit }
        for (reading, words) in dictionary {
            guard Self.validTerm(reading), (1...Self.maxWords).contains(words.count),
                  Set(words).count == words.count, words.allSatisfy(Self.validTerm) else { throw Invalid.word }
        }
        for (reading, surface) in pinned {
            guard Self.validTerm(reading), Self.validTerm(surface),
                  blocked[reading]?.contains(surface) != true else { throw Invalid.word }
        }
        for (reading, words) in blocked {
            guard Self.validTerm(reading), (1...Self.maxWords).contains(words.count),
                  words.allSatisfy(Self.validTerm) else { throw Invalid.word }
        }
        guard corrections.allSatisfy({ Self.validTerm($0.reading) && Self.validTerm($0.surface) }),
              conversionCount >= 0 else { throw Invalid.word }
        var remaining = conversionCount
        for (word, count) in unigrams {
            guard Self.validTerm(word), count > 0, count <= remaining else { throw Invalid.word }
            remaining -= count
        }
    }

    struct RecordChange: Sendable {
        fileprivate let conversionCount: Int
        fileprivate var corrections: [Correction]
        fileprivate var counted: String?
        fileprivate var evicted: (index: Int, word: String, count: Int)?

        mutating func forget(reading: String, surface: String) {
            corrections.removeAll { $0.reading == reading && $0.surface == surface }
            if evicted?.word == surface { evicted = nil }
        }
    }

    @discardableResult
    mutating func record(reading: String, surface: String, corrected: Bool) -> RecordChange {
        var change = RecordChange(conversionCount: conversionCount, corrections: corrections)
        let canCount = conversionCount < Int.max
        if canCount { conversionCount += 1 }
        guard Self.validTerm(surface) else { return change }
        if corrected, Self.validTerm(reading) {
            if corrections.count == 4 { corrections.removeFirst() }
            corrections.append(Correction(reading: reading, surface: surface))
        }
        guard canCount else { return change }
        change.counted = surface
        if let count = unigrams[surface] {
            unigrams[surface] = count + 1
        } else {
            if entries.count == Self.maxUnigrams {
                let word = entries[oldest]
                if let count = unigrams.removeValue(forKey: word) {
                    change.evicted = (oldest, word, count)
                }
                entries[oldest] = surface
                oldest = (oldest + 1) % Self.maxUnigrams
            } else {
                entries.append(surface)
            }
            unigrams[surface] = 1
        }
        return change
    }

    mutating func undoRecord(_ change: RecordChange) {
        conversionCount = change.conversionCount
        corrections = change.corrections
        guard let surface = change.counted else { return }
        if let count = unigrams[surface], count > 1 {
            unigrams[surface] = count - 1
            return
        }
        if let evicted = change.evicted, entries.count == Self.maxUnigrams {
            unigrams[surface] = nil
            oldest = evicted.index
            entries[oldest] = evicted.word
            unigrams[evicted.word] = evicted.count
        } else {
            removeUnigram(surface)
            if let evicted = change.evicted {
                entries.insert(evicted.word, at: 0)
                unigrams[evicted.word] = evicted.count
            }
        }
    }

    mutating func forget(reading: String, surface: String) {
        corrections.removeAll { $0.reading == reading && $0.surface == surface }
        removeUnigram(surface)
    }

    private mutating func removeUnigram(_ surface: String) {
        guard unigrams.removeValue(forKey: surface) != nil else { return }
        restoreInsertionOrder()
        if entries.last == surface { entries.removeLast() }
        else { entries.removeAll { $0 == surface } }
    }

    private mutating func restoreInsertionOrder() {
        guard oldest != 0 else { return }
        entries = Array(entries[oldest...]) + entries[..<oldest]
        oldest = 0
    }

    private func includingDictionary(_ candidates: [String], for reading: String) -> [String] {
        guard let words = dictionary[reading] else { return candidates }
        var result: [String] = []
        result.reserveCapacity(candidates.count + words.count)
        if let first = candidates.first { result.append(first) }
        for word in words where word != candidates.first { result.append(word) }
        for word in candidates.dropFirst() where !words.contains(word) { result.append(word) }
        return result
    }

    static func containsEmoji(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            // 数字、#、* は単独なら文字、囲みキーの一部なら絵文字。
            scalar.value == 0x20E3 || scalar.value == 0xFE0F || (!scalar.isASCII && scalar.properties.isEmoji)
        }
    }

    func activePin(for reading: String) -> String? {
        guard let word = pinned[reading], !Self.containsEmoji(word) else { return nil }
        return word
    }

    func candidates(from source: [String], for reading: String) -> (choices: [String], automatic: String?) {
        let excluded = blocked[reading]
        var choices = includingDictionary(source, for: reading)
        if let excluded {
            choices.removeAll { $0.isEmpty || excluded.contains($0) }
        } else if choices.contains(where: \.isEmpty) {
            choices.removeAll(where: \.isEmpty)
        }
        if let first = activePin(for: reading) {
            if choices.first != first {
                choices.removeAll { $0 == first }
                choices.insert(first, at: 0)
            }
            return (choices, first)
        }
        if let manual = pinned[reading], !choices.contains(manual) {
            choices.append(manual)
        }
        if let index = choices.firstIndex(where: { !Self.containsEmoji($0) }) {
            if index != 0 {
                let preferred = choices.remove(at: index)
                choices.insert(preferred, at: 0)
            }
        } else {
            guard excluded?.contains(reading) != true else { return (choices, nil) }
            choices.insert(reading, at: 0)
        }
        return (choices, choices.first)
    }
}
