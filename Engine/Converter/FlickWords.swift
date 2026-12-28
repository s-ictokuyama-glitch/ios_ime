import Foundation

public struct ReadingCorrection: Sendable {
    public let reading: String
    public let utf16Offset: Int
    public let surface: String
}

struct FlickWords {
    private let data: Data
    private let count: Int

    init(at url: URL, vectorCount: Int) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= 12, data.starts(with: "IME2".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let (size, vectors) = data.withUnsafeBytes {
            (Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
             Int($0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        }
        guard size > 0, vectors == vectorCount, Table.rowStart(size) < data.count else { throw CocoaError(.fileReadCorruptFile) }
        count = size
    }

    func correction(_ reading: String, surface: String, left: String, vectors: WordAssociations.Index) -> ReadingCorrection? {
        guard reading.utf8.count >= 6 else { return nil }
        let input = KanaKey(reading[...])
        let segments = Self.partitions(reading: reading, surface: surface)
        guard input != nil || !segments.isEmpty else { return nil }
        let context = Array(vectors.context(in: left, limit: 20).suffix(4))
        guard !context.isEmpty else { return nil }
        return data.withUnsafeBytes { bytes in
            let table = Table(bytes: bytes, count: count)
            if let input, let hit = table.match(input, surface: surface[...], vectors: vectors,
                                                context: context, minimum: 0.48) {
                return hit
            }
            for (raw, rendered) in segments {
                guard !Task.isCancelled, let part = KanaKey(raw),
                      let hit = table.match(part, surface: rendered, vectors: vectors,
                                            context: context, minimum: 0.58) else { continue }
                var fixed = reading
                fixed.replaceSubrange(raw.startIndex..<raw.endIndex, with: hit.reading)
                var text = surface
                text.replaceSubrange(rendered.startIndex..<rendered.endIndex, with: hit.surface)
                return ReadingCorrection(reading: fixed, utf16Offset: reading[..<raw.startIndex].utf16.count + hit.utf16Offset,
                                         surface: text)
            }
            return nil
        }
    }

    private static let particles = Set("はをにがでへとのもな")

    private static func partitions(reading: String, surface: String) -> [(Substring, Substring)] {
        var words: [(Substring, Substring)] = []
        var middle: (reading: String.Index, surface: String.Index)?
        for i in reading.prefix(10).dropFirst().indices where particles.contains(reading[i]) {
            guard let j = surface.dropFirst().prefix(6).firstIndex(of: reading[i]) else { continue }
            words.append((reading[..<i], surface[..<j]))
            middle = (reading.index(after: i), surface.index(after: j))
            break
        }
        for i in reading.suffix(10).dropLast().indices.reversed() where particles.contains(reading[i]) {
            guard let j = surface.dropLast().suffix(6).lastIndex(of: reading[i]) else { continue }
            if let middle, middle.reading < i, middle.surface < j {
                words.append((reading[middle.reading..<i], surface[middle.surface..<j]))
            }
            words.append((reading[reading.index(after: i)...], surface[surface.index(after: j)...]))
            break
        }
        return words
    }

    private struct Table {
        let bytes: UnsafeRawBufferPointer
        let count: Int
        static let headerSize = 12
        static let rowSize = 16
        static let vectorField = 8
        static let textField = 12

        static func rowStart(_ row: Int) -> Int { headerSize + row * rowSize }

        func match(_ input: KanaKey, surface: Substring, vectors: WordAssociations.Index,
                   context: [Int], minimum: Float) -> ReadingCorrection? {
            var original: Float = 0
            if let chosen = vectors.find(surface.unicodeScalars) {
                original = vectors.affinity(chosen, context)
            }
            lookup(input.value) { _, id in
                if let vector = vectors.offset(id) {
                    original = max(original, vectors.affinity(vector, context))
                }
            }
            var threshold = max(minimum, original + 0.20)
            guard threshold < 1 else { return nil }
            var best: (row: Int, id: Int, key: UInt64, position: Int)?
            input.variants { key, position, penalty in
                lookup(key) { row, id in
                    guard let vector = vectors.offset(id), !context.contains(vector) else { return }
                    let score = vectors.affinity(vector, context) - penalty
                    if score > threshold {
                        threshold = score
                        best = (row, id, key, position)
                    }
                }
            }
            guard let best, let word = text(at: best.row), word != surface else { return nil }
            var key = best.key
            lookup(input.value, limit: count) { _, id in
                if id == best.id { key = input.value }
            }
            return ReadingCorrection(reading: KanaKey.decode(key), utf16Offset: best.position, surface: word)
        }

        func lookup(_ key: UInt64, limit: Int = 8, visit: (Int, Int) -> Void) {
            var low = 0
            var high = count
            while low < high {
                let mid = (low + high) / 2
                let value = bytes.loadUnaligned(fromByteOffset: Self.rowStart(mid), as: UInt64.self)
                if value < key { low = mid + 1 } else { high = mid }
            }
            for row in low..<min(low + limit, count) {
                let offset = Self.rowStart(row)
                guard bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self) == key else { break }
                visit(row, Int(bytes.loadUnaligned(fromByteOffset: offset + Self.vectorField, as: UInt32.self)))
            }
        }

        func text(at row: Int) -> String? {
            let base = Self.rowStart(count)
            func start(_ index: Int) -> Int {
                let field = Self.rowStart(index) + Self.textField
                return index == count ? bytes.count : base + Int(bytes.loadUnaligned(fromByteOffset: field, as: UInt32.self))
            }
            let lower = start(row)
            let upper = start(row + 1)
            guard lower < upper, upper <= bytes.count else { return nil }
            let encoded = bytes[lower..<upper]
            let word = String(decoding: encoded, as: UTF8.self)
            return word.utf8.elementsEqual(encoded) ? word : nil
        }
    }
}

private struct KanaKey {
    private static let bitsPerKana = 7
    private static let mask: UInt64 = (1 << bitsPerKana) - 1
    let value: UInt64
    let count: Int

    init?(_ reading: Substring) {
        var value: UInt64 = 0
        var count = 0
        for scalar in reading.unicodeScalars {
            guard count < 9, (0x3041...0x3096).contains(scalar.value) || scalar == "ー" else { return nil }
            value |= Self.code(scalar) << (count * Self.bitsPerKana)
            count += 1
        }
        guard count >= 2 else { return nil }
        self.value = value
        self.count = count
    }

    private static func code(_ kana: Unicode.Scalar) -> UInt64 {
        kana == "ー" ? 92 : UInt64(kana.value - 0x3040)
    }

    static func decode(_ value: UInt64) -> String {
        var bits = value
        var text = ""
        while bits > 0 {
            let kana = UInt32(bits & mask)
            if let scalar = Unicode.Scalar(kana == 92 ? 0x30FC : 0x3040 + kana) {
                text.unicodeScalars.append(scalar)
            }
            bits >>= bitsPerKana
        }
        return text
    }

    private static let replacements: [[(UInt64, Float)]] = {
        var options = Array(repeating: [(UInt64, Float)](), count: 93)
        for (from, to) in [
            ("かきくけこさしすせそたちつてとはひふへほう", "がぎぐげござじずぜぞだぢづでどばびぶべぼゔ"),
            ("はひふへほ", "ぱぴぷぺぽ"), ("つやゆよあいうえおわ", "っゃゅょぁぃぅぇぉゎ")
        ] {
            for (a, b) in zip(from.unicodeScalars, to.unicodeScalars) {
                options[Int(code(a))].append((code(b), 0))
            }
        }
        let keys = ["あいうえお", "かきくけこ", "さしすせそ", "たちつてと", "なにぬねの",
                    "はひふへほ", "まみむめも", "や ゆ よ", "らりるれろ", "わをんー"].map { Array($0.unicodeScalars) }
        for (i, key) in keys.enumerated() {
            for (j, kana) in key.enumerated() where kana != " " {
                let index = Int(code(kana))
                for (p, other) in key.enumerated() where other != kana && other != " " {
                    if j == 0 || p == 0 || abs(j - p) != 2 {
                        options[index].append((code(other), 0.08))
                    }
                }
                for p in [i - 1, i + 1, i - 3, i + 3] where keys.indices.contains(p) {
                    guard (abs(i - p) == 3 || i / 3 == p / 3), keys[p].indices.contains(j), keys[p][j] != " " else { continue }
                    options[index].append((code(keys[p][j]), 0.16))
                }
            }
        }
        return options
    }()

    private static let palatal = Set("きぎしじちぢにひびぴみり".unicodeScalars.map(code))
    private static let small = "っゃゅょ".unicodeScalars.map(code)

    func variants(_ visit: (UInt64, Int, Float) -> Void) {
        var previous: UInt64 = 0
        for i in 0..<count {
            let shift = i * Self.bitsPerKana
            let kana = (value >> shift) & Self.mask
            for (other, penalty) in Self.replacements[Int(kana)] {
                visit(value ^ ((kana ^ other) << shift), i, penalty)
            }
            if i > 0, count < 9 {
                let prefix = value & ((1 << shift) - 1)
                let rest = (value ^ prefix) << Self.bitsPerKana
                for inserted in Self.small.prefix(Self.palatal.contains(previous) ? 4 : 1) {
                    visit(prefix | (inserted << shift) | rest, i, 0)
                }
            }
            previous = kana
        }
    }
}
