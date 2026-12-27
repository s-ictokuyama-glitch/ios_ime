import Foundation

struct WordAssociations {
    private let data: Data
    private let count: Int
    private static let vectorBytes = 154

    init(at url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= 8, data.starts(with: "IME1".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        count = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard data.count == 8 + count * (8 + Self.vectorBytes) else { throw CocoaError(.fileReadCorruptFile) }
    }

    func preferred(_ surface: String, alternatives: [String], left: String) -> String {
        guard !left.isEmpty, !alternatives.isEmpty else { return surface }
        return data.withUnsafeBytes { bytes in
            let index = Index(bytes: bytes, count: count)
            var leftWords: [Int]?
            var best = surface
            var margin: Float = 0.1
            for match in surface.matches(of: /[一-龥]{2,6}/) {
                let prefix = surface[..<match.range.lowerBound]
                let suffix = surface[match.range.upperBound...]
                guard prefix.last?.isKanji != true, suffix.first?.isKanji != true,
                      let original = index.find(match.output.unicodeScalars) else { continue }
                var baseline: Float?
                var context = [Int]()
                for candidate in alternatives where candidate != surface {
                    guard candidate.hasPrefix(prefix), candidate.hasSuffix(suffix) else { continue }
                    let word = candidate.dropFirst(prefix.count).dropLast(suffix.count)
                    guard (2...6).contains(word.count), word.allSatisfy(\.isKanji),
                          let other = index.find(word.unicodeScalars) else { continue }
                    if baseline == nil {
                        if leftWords == nil { leftWords = index.context(in: left) }
                        context = (leftWords ?? []) + index.context(in: String(prefix)) + index.context(in: String(suffix))
                        if context.isEmpty { break }
                        baseline = index.affinity(original, context)
                    }
                    let score = index.affinity(other, context)
                    let difference = score - (baseline ?? 0)
                    if score >= 0.36 && difference > margin {
                        best = candidate
                        margin = difference
                    }
                }
            }
            return best
        }
    }

    private struct Index {
        let bytes: UnsafeRawBufferPointer
        let count: Int

        private func lookup(_ key: UInt64) -> Int? {
            var low = 0
            var high = count
            while low < high {
                let mid = (low + high) / 2
                let current = bytes.loadUnaligned(fromByteOffset: 8 + mid * 8, as: UInt64.self)
                if current == key { return 8 + count * 8 + mid * vectorBytes }
                if current < key { low = mid + 1 } else { high = mid }
            }
            return nil
        }

        func find(_ scalars: Substring.UnicodeScalarView) -> Int? {
            lookup(scalars.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1.value)) &* 1099511628211 })
        }

        func context(in left: String) -> [Int] {
            let scalars = Array(left.suffix(64).unicodeScalars)
            var offsets = [Int]()
            var start = 0
            while start < scalars.count {
                let limit = min(scalars.count, start + 6)
                var key: UInt64 = 14695981039346656037
                var end = start + 1
                var hit: Int?
                for i in start..<limit {
                    key = (key ^ UInt64(scalars[i].value)) &* 1099511628211
                    if let offset = lookup(key) {
                        end = i + 1
                        hit = offset
                    }
                }
                if let hit { offsets.append(hit) }
                start = end
            }
            return offsets
        }

        func affinity(_ word: Int, _ context: [Int]) -> Float {
            let inverseNorm = bytes.loadUnaligned(fromByteOffset: word, as: Float.self)
            var best: Float = -1
            for token in context {
                var dot = 0
                for i in 4..<vectorBytes {
                    let a = Int(bytes[word + i])
                    let b = Int(bytes[token + i])
                    dot += ((a & 15) - 8) * ((b & 15) - 8) + ((a >> 4) - 8) * ((b >> 4) - 8)
                }
                let scale = bytes.loadUnaligned(fromByteOffset: token, as: Float.self)
                best = max(best, Float(dot) * inverseNorm * scale)
            }
            return best
        }
    }
}

private extension Character {
    var isKanji: Bool { ("一"..."龥").contains(self) }
}
