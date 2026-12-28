import Foundation
import SwiftUtils

final class ZenzDecoder {
    enum Failure: Error { case invalidInput, contextLimit, tokenization, decode, invalidOutput }
    private static let capacity = 256
    private static let reserved = CharacterSet(charactersIn: "\u{EE00}"..."\u{EE08}").union(.newlines)

    private let model: NeuralRuntimeModel
    private let context: NeuralRuntimeContext
    private let boundaries: [NeuralToken: [[NeuralToken]]]

    init(weight: URL) throws {
        let model = try NeuralRuntimeModel(path: weight.path)
        self.model = model
        context = try model.makeContext(threads: 2)
        let tags = (0xEE00...0xEE08).compactMap(UnicodeScalar.init).map(String.init) + ["\n"]
        let markers = try tags.map { try Self.tokenize($0, using: model) }
        boundaries = Dictionary(grouping: markers, by: { $0.last! })
    }

    private func tokens(_ text: String) throws -> [NeuralToken] {
        try Self.tokenize(text, using: model)
    }

    private static func tokenize(_ text: String, using model: NeuralRuntimeModel) throws -> [NeuralToken] {
        let count = Int32(text.utf8.count)
        var result = [NeuralToken](repeating: 0, count: Int(count) + 1)
        let length = result.withUnsafeMutableBufferPointer {
            model.tokenize(text, byteCount: count, into: $0.baseAddress!, capacity: count + 1, addBOS: false)
        }
        guard length > 0, length <= result.count else { throw Failure.tokenization }
        result.removeLast(result.count - length)
        return result
    }

    private func prompt(_ request: ConversionRequest) throws -> (prefix: [NeuralToken], neutral: String, canReorder: Bool) {
        func clean(_ text: String) -> String {
            text.components(separatedBy: Self.reserved).joined().replacingOccurrences(of: " ", with: "　")
        }
        let input = clean(request.reading).toKatakana()
        guard !input.isEmpty else { throw Failure.invalidInput }
        func encode(_ profile: PersonalProfile, left: String, right: String) throws -> [NeuralToken] {
            let mode = ConvertRequestOptions.ZenzaiV3DependentMode(
                profile: profile.profile, topic: profile.topic, style: profile.style, preference: profile.preference,
                leftSideContext: left, rightSideContext: right
            )
            return try tokens(ZenzPromptBuilder.candidateEvaluationPrompt(
                input: input, userDictionaryPrompt: "", versionDependentConfig: .v3(mode)
            ))
        }
        let p = request.profile
        let profile = PersonalProfile(
            profile: clean(p.profile), topic: clean(p.topic), style: clean(p.style), preference: clean(p.preference)
        )
        var limit = 40
        let left = clean(String(request.left.suffix(limit)))
        let right = clean(String(request.right.prefix(limit)))
        let neutral = "\u{EE00}" + input + "\u{EE01}"
        var prompt = try encode(profile, left: left, right: right)
        let budget = Self.capacity - min(120, input.count + 12)
        if prompt.count > budget {
            let required = try tokens(neutral).count
            guard required < Self.capacity else { throw Failure.contextLimit }
            while prompt.count > max(budget, required), limit > 0 {
                try Task.checkCancellation()
                limit /= 2
                let fieldLimit = max(1, limit)
                let shorter = PersonalProfile(
                    profile: String(profile.profile.suffix(fieldLimit)), topic: String(profile.topic.suffix(fieldLimit)),
                    style: String(profile.style.suffix(fieldLimit)), preference: String(profile.preference.suffix(fieldLimit))
                )
                prompt = try encode(shorter, left: String(left.suffix(limit)), right: String(right.prefix(limit)))
            }
            guard prompt.count < Self.capacity else { throw Failure.contextLimit }
        }

        var records = [[NeuralToken]]()
        var remaining = budget - prompt.count
        var canReorder = !request.left.isEmpty
        for entry in request.corrections.suffix(4).reversed() where remaining > 0 {
            guard !entry.reading.isEmpty, !entry.surface.isEmpty,
                  entry.reading.rangeOfCharacter(from: Self.reserved) == nil,
                  entry.surface.rangeOfCharacter(from: Self.reserved) == nil else { continue }
            var record = try tokens("\u{EE00}" + entry.reading.toKatakana() + "\u{EE01}" + entry.surface)
            record.append(model.eos)
            guard record.count <= remaining else { break }
            if entry.reading == request.reading { canReorder = false }
            records.append(record)
            remaining -= record.count
        }
        if records.isEmpty { return (prompt, neutral, canReorder) }
        return (records.reversed().flatMap { $0 } + prompt, neutral, canReorder)
    }

    func convert(_ request: ConversionRequest, cachedBytes: Int, compareContext: Bool) throws
        -> (inference: Inference, canReorder: Bool) {
        let (prefix, neutral, canReorder) = try prompt(request)
        var compare = compareContext && canReorder
        var promptTokens = prefix.count
        try Task.checkCancellation()
        guard context.removeSequence(0, from: 0) else { throw Failure.decode }
        defer { context.removeSequence(0, from: 0) }
        let clock = ContinuousClock()
        var generated = [NeuralToken]()
        generated.reserveCapacity(min(Self.capacity - prefix.count, request.reading.utf8.count))
        var elapsed = Duration.zero
        var prefill = Duration.zero
        var position = 0
        var batch = prefix[...]
        while position + batch.count <= Self.capacity {
            try Task.checkCancellation()
            let start = clock.now
            let ok = context.decode(batch, position: position, sequence: 0, logitsStart: batch.count - 1)
            let time = start.duration(to: clock.now)
            try Task.checkCancellation()
            guard ok, let scores = context.logits else { throw Failure.decode }
            if position == 0 { prefill = time } else { elapsed += time }
            position += batch.count

            var best = 0
            var second = 1
            if scores[second] > scores[best] { swap(&best, &second) }
            for index in 2..<model.vocabularySize {
                if scores[index] > scores[best] {
                    second = best
                    best = index
                } else if scores[index] > scores[second] {
                    second = index
                }
            }
            guard scores[best].isFinite else { throw Failure.decode }
            if let end = boundaryStart(NeuralToken(best), after: generated) {
                let text = try surface(generated[..<end])
                let result = Inference(text: text, promptTokens: promptTokens, generatedTokens: generated.count,
                                       forward: elapsed, prefill: prefill, cachedBytes: cachedBytes)
                return (result, canReorder)
            }
            // At the first close decision, discount the preference already present without context.
            let gap = scores[best] - scores[second]
            if compare, gap <= 1.5, boundaryStart(NeuralToken(second), after: generated) == nil {
                compare = false
                let prior = try tokens(neutral) + generated
                if position + prior.count <= Self.capacity {
                    defer { context.removeSequence(1, from: 0) }
                    let start = clock.now
                    let ok = context.decode(prior[...], position: 0, sequence: 1, logitsStart: prior.count - 1)
                    prefill += start.duration(to: clock.now)
                    try Task.checkCancellation()
                    guard ok, let logits = context.logits else { throw Failure.decode }
                    promptTokens += prior.count
                    let priorGap = logits[best] - logits[second]
                    if priorGap >= 3 && 3 * gap < priorGap { best = second }
                }
            }
            batch = []
            generated.append(NeuralToken(best))
            batch = generated.suffix(1)
        }
        throw Failure.contextLimit
    }

    private func boundaryStart(_ next: NeuralToken, after generated: [NeuralToken]) -> Int? {
        if next == model.eos { return generated.count }
        guard let marker = boundaries[next]?.first(where: {
            generated.suffix($0.count - 1).elementsEqual($0.dropLast())
        }) else { return nil }
        return generated.count - (marker.count - 1)
    }

    private func surface(_ ids: ArraySlice<NeuralToken>) throws -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        var output = [UInt8]()
        output.reserveCapacity(ids.count * 3)
        for token in ids {
            let count = buffer.withUnsafeMutableBufferPointer {
                model.tokenPiece(token, into: $0.baseAddress!, capacity: Int32($0.count))
            }
            guard count > 0, count <= buffer.count else { throw Failure.invalidOutput }
            output.append(contentsOf: buffer.prefix(Int(count)).map(UInt8.init(bitPattern:)))
        }
        guard let text = String(bytes: output, encoding: .utf8) else { throw Failure.invalidOutput }
        // Zenz may emit another input record before EOS. Only the first surface belongs here.
        let end = text.rangeOfCharacter(from: Self.reserved)?.lowerBound ?? text.endIndex
        guard end > text.startIndex else { throw Failure.invalidOutput }
        return String(text[..<end])
    }
}
