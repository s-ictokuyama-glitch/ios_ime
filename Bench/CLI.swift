import AzooKeyCore
import Foundation
import KanaKanjiConverterModule

struct Input: Decodable {
    let id: String
    let reading: String
    let left: String?
    let right: String?
    let corrections: [Correction]?
    let profile: PersonalProfile?

    var request: ConversionRequest {
        ConversionRequest(reading: reading, left: left ?? "", right: right ?? "",
                          corrections: corrections ?? [], profile: profile ?? .init())
    }
}

struct ResultRow: Encodable {
    let id: String
    let candidates: [String]
    let modelText: String
    let correctedReading: String?
    let highlightedReading: String?
    let correctionOffset: Int?
    let primary: String
    let primaryNS: Int64
    let contextNS: Int64
    let promptTokens: Int
    let generatedTokens: Int
    let prefillNS: Int64
    let forwardNS: Int64
    let cachedBytes: Int
    let strokesNS: [Int64]?
    let commitNS: Int64?

    init(id: String, primary: String, candidates: [String], result: Inference,
         first: Duration, display: Duration, strokes: [Duration]? = nil, commit: Duration? = nil,
         highlightedReading: String? = nil) {
        self.id = id
        self.candidates = candidates
        modelText = result.modelText
        correctedReading = result.correction?.reading
        self.highlightedReading = highlightedReading
        correctionOffset = result.correction?.utf16Offset
        self.primary = primary
        primaryNS = first.ns
        contextNS = display.ns
        promptTokens = result.promptTokens
        generatedTokens = result.generatedTokens
        prefillNS = result.prefill.ns
        forwardNS = result.forward.ns
        cachedBytes = result.cachedBytes
        strokesNS = strokes?.map(\.ns)
        commitNS = commit?.ns
    }
}

extension Duration {
    var ns: Int64 { components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000 }
}

@main
enum CLI {
    @MainActor
    static func measure(_ input: Input, converter: OnDeviceConverter, replay: Bool, live: Bool) async throws -> ResultRow {
        var request = input.request
        guard !request.reading.isEmpty else { fail("empty reading") }
        #if os(Linux)
        if replay {
            let run = try await SessionReplay(request, using: converter, live: live)
            return ResultRow(id: input.id, primary: run.primary, candidates: run.candidates, result: run.result,
                             first: run.first, display: run.display, strokes: run.strokes, commit: run.commit,
                             highlightedReading: run.highlightedReading)
        }
        #else
        if replay { fail("--replay requires Linux") }
        #endif
        let start = ContinuousClock.now
        let primary = try await converter.primary(request.reading)
        let first = ContinuousClock.now
        request.primary = primary
        let result = try await converter.refine(request)
        let candidates = result.candidates(from: primary)
        let end = ContinuousClock.now
        return ResultRow(id: input.id, primary: primary[0], candidates: candidates, result: result,
                         first: start.duration(to: first), display: start.duration(to: end))
    }

    static func main() async {
        var args = CommandLine.arguments
        let live = args.last == "--live"
        let replay = live || args.last == "--replay"
        if replay { args.removeLast() }
        let greedy = args.last == "--greedy"
        if greedy { args.removeLast() }
        guard (3...4).contains(args.count) else { fail("ime-bench DICTIONARY MODEL.gguf [Associations.bin] [--greedy] [--replay|--live] < requests.jsonl") }
        let directory = URL(fileURLWithPath: args[1], isDirectory: true)
        guard FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("louds/charID.chid").path),
              FileManager.default.isReadableFile(atPath: args[2]) else { fail("missing dictionary or model") }
        let converter = OnDeviceConverter(dictionary: directory, weight: URL(fileURLWithPath: args[2]),
                                          associations: args.count == 4 ? URL(fileURLWithPath: args[3]) : nil,
                                          compareContext: !greedy)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        #if os(Linux)
        if replay {
            do { try await SessionReplay.start() }
            catch { fail("replay storage: \(error)") }
        }
        #endif
        var count = 0
        while let line = readLine() {
            do {
                let input = try decoder.decode(Input.self, from: Data(line.utf8))
                let row = try await measure(input, converter: converter, replay: replay, live: live)
                print(String(decoding: try encoder.encode(row), as: UTF8.self))
                count += 1
            } catch { fail("line \(count + 1) \(error)") }
        }
        if count == 0 { fail("empty request stream") }
        #if os(Linux)
        if replay {
            do { try await SessionReplay.finish(count: count) }
            catch { fail("replay statistics: \(error)") }
        }
        #endif
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
