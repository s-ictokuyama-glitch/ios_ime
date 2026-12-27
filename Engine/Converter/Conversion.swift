public import Foundation

public struct Correction: Codable, Equatable, Sendable {
    public let reading: String
    public let surface: String

    public init(reading: String, surface: String) {
        self.reading = reading
        self.surface = surface
    }
}

public struct PersonalProfile: Codable, Equatable, Sendable {
    public var profile: String
    public var topic: String
    public var style: String
    public var preference: String

    public init(profile: String = "", topic: String = "", style: String = "", preference: String = "") {
        self.profile = profile
        self.topic = topic
        self.style = style
        self.preference = preference
    }
}

public struct ConversionRequest: Sendable {
    public let reading: String
    public let left: String
    public let right: String
    public let corrections: [Correction]
    public let profile: PersonalProfile
    public var primary: [String] = []

    public init(reading: String, left: String = "", right: String = "",
                corrections: [Correction] = [], profile: PersonalProfile = .init()) {
        self.reading = reading
        self.left = left
        self.right = right
        self.corrections = corrections
        self.profile = profile
    }
}

public struct Inference: Sendable {
    public private(set) var text: String
    public private(set) var correction: ReadingCorrection?
    public let modelText: String
    public let promptTokens: Int
    public let generatedTokens: Int
    public let forward: Duration
    public let prefill: Duration
    public let cachedBytes: Int

    public init(text: String, promptTokens: Int, generatedTokens: Int,
                forward: Duration, prefill: Duration, cachedBytes: Int) {
        self.text = text
        self.modelText = text
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.forward = forward
        self.prefill = prefill
        self.cachedBytes = cachedBytes
    }

    mutating func reorder(_ request: ConversionRequest, using associations: WordAssociations) {
        text = associations.preferred(modelText, alternatives: request.primary, left: request.left)
        if let match = associations.correction(request.reading, surface: text, left: request.left) {
            text = match.surface
            if match.reading != request.reading && !request.primary.contains(text) {
                correction = match
            }
        }
    }

    public func candidates(from primary: [String]) -> [String] {
        let selected = text == modelText ? [text] : [text, modelText]
        return selected + primary.filter { $0 != text && $0 != modelText }
    }
}

private extension ComposingCount {
    var directCount: Int {
        switch self {
        case let .inputCount(n), let .surfaceCount(n): n
        case let .composite(lhs, rhs): lhs.directCount + rhs.directCount
        }
    }
}

public actor OnDeviceConverter {
    public static let dictionaryCandidateLimit = 12
    private let directory: URL
    private var weight: URL
    private let associationURL: URL?
    private let compareContext: Bool
    private var associations: WordAssociations?
    private var decoder: ZenzDecoder?
    private lazy var store = DicdataStore(dictionaryURL: directory)
    private lazy var dictionary = KanaKanjiConverter(dicdataStore: store)
    private lazy var options = ConvertRequestOptions(
        N_best: 6, requireJapanesePrediction: .disabled, requireEnglishPrediction: .disabled,
        keyboardLanguage: .ja_JP, learningType: .nothing,
        memoryDirectoryURL: directory, sharedContainerURL: directory,
        textReplacer: .empty, specialCandidateProviders: [], typoCorrectionMode: .disabled, metadata: nil
    )

    public init(dictionary: URL, weight: URL, associations: URL? = nil, compareContext: Bool = true) {
        self.directory = dictionary
        self.weight = weight
        associationURL = associations
        self.compareContext = compareContext
    }

    public func useModel(at url: URL) {
        guard !Task.isCancelled, url != weight else { return }
        decoder = nil
        weight = url
    }

    public func primary(_ reading: String) throws -> [String] {
        try Task.checkCancellation()
        var input = ComposingText()
        input.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = dictionary.requestCandidates(input, options: options)
        try Task.checkCancellation()
        var seen = Set<String>()
        var candidates = [String]()
        for candidate in result.mainResults {
            guard candidate.inputable, candidate.composingCount.directCount == input.input.count,
                  !candidate.text.isEmpty, seen.insert(candidate.text).inserted else { continue }
            candidates.append(candidate.text)
            if candidates.count == Self.dictionaryCandidateLimit { break }
        }
        if seen.insert(reading).inserted { candidates.append(reading) }
        return candidates
    }

    public func refine(_ request: ConversionRequest) throws -> Inference {
        try Task.checkCancellation()
        let decoder = try self.decoder ?? ZenzDecoder(weight: weight)
        self.decoder = decoder
        var result = try decoder.convert(request, cachedBytes: store.loudses.bytes, compareContext: compareContext)
        if let associationURL, result.canReorder {
            let associations = try self.associations ?? WordAssociations(at: associationURL)
            self.associations = associations
            result.inference.reorder(request, using: associations)
        }
        try Task.checkCancellation()
        return result.inference
    }
}
