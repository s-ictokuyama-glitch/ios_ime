import Foundation
import KanaKanjiConverterModule
import Testing
@testable import AzooKeyCore

final class MemoryStorage: StorageContainer, @unchecked Sendable {
    enum Failure: Error { case unavailable }
    private let lock = NSLock()
    private var bytes: Data?
    private var checks = 0
    private var saves = 0
    private var denied: Bool
    private var beforeWrite: (@Sendable () -> Void)?

    init(_ bytes: Data? = nil, denied: Bool = false) {
        self.bytes = bytes
        self.denied = denied
    }

    var probes: Int { lock.withLock { checks } }
    var writes: Int { lock.withLock { saves } }

    func allowWrites(_ allow: Bool) {
        lock.withLock { denied = !allow }
    }

    func onNextWrite(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeWrite = action }
    }

    func probe() throws {
        try lock.withLock {
            checks += 1
            if denied { throw Failure.unavailable }
        }
    }

    func read() -> Data? {
        lock.withLock { bytes }
    }

    func write(_ bytes: Data) throws {
        let action = lock.withLock {
            defer { beforeWrite = nil }
            return beforeWrite
        }
        action?()
        try lock.withLock {
            if denied { throw Failure.unavailable }
            self.bytes = bytes
            saves += 1
        }
    }
}

actor Converter: KeyboardConverter {
    enum Failure: Error { case unavailable }

    private(set) var requests: [ConversionRequest] = []
    private var interrupt: (cancels: Bool, run: @MainActor @Sendable () -> Void)?
    private let unavailable: Bool

    init(unavailable: Bool = false) {
        self.unavailable = unavailable
    }

    func duringNextRefinement(cancels: Bool = true, _ action: @escaping @MainActor @Sendable () -> Void) {
        interrupt = (cancels, action)
    }

    func primary(_ reading: String) -> [String] {
        ["加奈", "仮名", "香奈", reading]
    }

    func refine(_ request: ConversionRequest) async throws -> Inference {
        requests.append(request)
        if unavailable { throw Failure.unavailable }
        if let action = interrupt {
            interrupt = nil
            await action.run()
            #expect(Task.isCancelled == action.cancels)
        }
        return Inference(text: "仮名", promptTokens: 5, generatedTokens: 2,
                         forward: .zero, prefill: .zero, cachedBytes: 0)
    }
}

@MainActor
final class Document: KeyboardDocument {
    var left = "左"
    var marked = ""
    var right = "右"
    var text: String { left + marked + right }
    var selected: String?
    var hidesContext = false
    var contextLimit: Int?
    var pendingLeft: String?
    var pendingRight: String?
    var identifier = UUID()
    var context: DocumentContext {
        let visible = pendingLeft ?? left
        let before = contextLimit.map { String(visible.suffix($0)) } ?? visible
        let following = pendingRight ?? right
        let after = contextLimit.map { String(following.prefix($0)) } ?? following
        return .init(left: hidesContext ? nil : before, selection: selected,
                     right: hidesContext ? nil : after, documentIdentifier: identifier)
    }

    func moveCursor(byUTF16Offset offset: Int) {
        let text = left + right
        let units = text.utf16
        let next = min(units.count, max(0, left.utf16.count + offset))
        guard let cursor = String.Index(units.index(units.startIndex, offsetBy: next), within: text) else {
            Issue.record("移動先が文字の途中です。UTF-16 の移動量は \(offset)")
            return
        }
        left = String(text[..<cursor])
        right = String(text[cursor...])
    }

    func mark(_ text: String, cursor: Int) {
        #expect(cursor == text.utf16.count)
        marked = text
    }

    func commit() {
        left += marked
        marked = ""
    }

    func insert(_ text: String) {
        marked = ""
        left += text
    }

    func deleteBackward() {
        if !left.isEmpty { left.removeLast() }
    }
}

@Suite(.serialized)
@MainActor
struct KeyboardSessionTests {
    let ka = FlickKey.japanese[0][1]
    let na = FlickKey.japanese[1][1]
    private let wa = FlickKey.japanese[3][0]

    @Test func repeatedTapsStayMarkedUntilCommit() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(ka, nil))
        session.press(.flick(wa, .top))
        #expect(document.marked == "かかん")
        #expect(document.left == "左")

        session.press(.commit)
        #expect(document.marked.isEmpty)
        #expect(document.left == "左かかん")
        session.press(.flick(na, nil))
        #expect(document.marked == "な")
        #expect(document.text == "左かかんな右")
    }

    @Test func flicksSelectKanaWithoutInsertingAnUnassignedDirection() {
        let document = Document()
        let session = KeyboardSession(document: document)
        for direction in [FlickDirection.left, .top, .right, .bottom] {
            session.press(.flick(ka, direction))
        }
        session.press(.flick(wa, .bottom))
        #expect(document.marked == "きくけこ")
        #expect(document.text == "左きくけこ右")
    }

    @Test func deleteConsumesMarkedTextBeforeTheLeftContext() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.delete)
        #expect(document.marked == "か")
        session.press(.delete)
        #expect(document.marked.isEmpty)
        #expect(document.text == "左右")
        session.press(.delete)
        #expect(document.text == "右")
    }

    @Test func externalCursorMoveDoesNotRepeatTheReading() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.documentWillChange()
        document.commit()
        document.right = document.text
        document.left = ""
        session.documentDidChange()
        session.press(.flick(na, nil))
        #expect(document.marked == "な")
        #expect(document.text == "な左か右")
    }

    @Test func unchangedDocumentKeepsTheReading() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.documentWillChange()
        session.documentDidChange()
        session.press(.flick(na, nil))
        #expect(document.marked == "かな")
    }

    @Test func separatorsCommitTheReadingOnceAtTheCursor() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.space)
        #expect(document.left == "左か ")
        session.press(.flick(na, nil))
        session.press(.newline)
        session.press(.commit)
        #expect(document.marked.isEmpty)
        #expect(document.text == "左か な\n右")
    }

    func convertKana(_ session: KeyboardSession) async {
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.convert)
        await session.waitForConversion()
    }

    @Test func writableGroupIsSelectedOnceAcrossDocuments() async throws {
        let shared = MemoryStorage()
        let local = MemoryStorage()
        let store = PersonalStore()
        let first = KeyboardSession(document: Document(), store: store)
        try await first.openStorage(shared: shared, local: local)
        first.useModel(.highPrecision)
        try first.register(reading: "かな", surface: "佳奈")
        let next = KeyboardSession(document: Document(), converter: Converter(), store: store)
        try await next.openStorage(shared: shared, local: local)
        await convertKana(next)
        #expect(next.candidates == ["仮名", "佳奈", "加奈", "香奈", "かな"])
        next.press(.select("佳奈"))
        next.press(.commit)
        try await next.flush()
        #expect(shared.probes == 1)
        #expect(local.probes == 0)
        #expect(local.read() == nil)
        let restarted = KeyboardSession(document: Document())
        try await restarted.openStorage(shared: shared, local: local)
        #expect(restarted.location == .shared)
        #expect(restarted.personal == first.personal)
        #expect(restarted.personal.unigrams == ["佳奈": 1])
    }

    @Test(arguments: [false, true])
    func unavailableGroupKeepsPersonalDataAfterRestartAndRestore(missing: Bool) async throws {
        let shared = missing ? nil : MemoryStorage(denied: true)
        let local = MemoryStorage()
        let original = KeyboardSession(document: Document(), converter: Converter())
        try await original.openStorage(shared: shared, local: local)
        #expect(original.location == .local)
        original.useModel(.highPrecision)
        try original.register(reading: "かな", surface: "佳奈")
        try original.register(reading: "かな", surface: "香菜")
        try original.unregister(reading: "かな", surface: "香菜")
        await convertKana(original)
        original.press(.select("佳奈"))
        original.press(.commit)
        let bytes = try await original.backup()
        try await original.flush()
        #expect((shared?.probes ?? 0) == (missing ? 0 : 1))
        #expect(local.probes == 1)
        let data = original.personal
        #expect(data.model == .highPrecision)
        #expect(data.dictionary == ["かな": ["佳奈"]])
        #expect(data.corrections == [Correction(reading: "かな", surface: "佳奈")])
        #expect(data.unigrams == ["佳奈": 1])

        let restarted = KeyboardSession(document: Document())
        try await restarted.openStorage(shared: nil, local: local)
        #expect(restarted.personal == data)
        let clean = MemoryStorage()
        let imported = KeyboardSession(document: Document())
        try await imported.openStorage(shared: nil, local: clean)
        try await imported.restore(bytes)
        #expect(imported.personal == data)
        let converter = Converter()
        let restored = KeyboardSession(document: Document(), converter: converter)
        try await restored.openStorage(shared: nil, local: clean)
        #expect(restored.personal == data)
        await convertKana(restored)
        #expect(await converter.requests.last?.corrections == data.corrections)
        #expect(restored.candidates.contains("佳奈"))
    }

    @Test func invalidRestorePreservesCurrentAndStoredData() async throws {
        let local = MemoryStorage()
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: nil, local: local)
        try session.register(reading: "かな", surface: "佳奈")
        try await session.flush()
        let before = session.personal
        let saved = local.read()
        let valid = try await session.backup()
        let fields = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        #expect(fields["version"] as? Int == 1)
        var invalid = [Data("{".utf8), Data("{}".utf8), Data([0xff]), Data(count: PersonalData.maxJSONBytes + 1)]
        let text = String(decoding: valid, as: UTF8.self)
        let trailing = String(text.dropLast()) + ", \n}"
        let repeated = #"{"\u0076ersion":1,"version":2,"# + text.dropFirst()
        invalid.append(Data(trailing.utf8))
        invalid.append(Data(repeated.utf8))
        for malformed in [#""\q""#, "1e", "01"] {
            let extra = String(text.dropLast()) + #","extra":"# + malformed + "}"
            invalid.append(Data(extra.utf8))
        }
        for (key, value) in ["version": 99, "delayMilliseconds": 99, "model": -1,
                             "unigrams": ["佳奈": -1], "dictionary": ["かな": [""]]] as [String: Any] {
            var bad = fields
            bad[key] = value
            invalid.append(try JSONSerialization.data(withJSONObject: bad))
        }
        for bytes in invalid {
            await #expect(throws: (any Error).self) { try await session.restore(bytes) }
            #expect(session.personal == before)
            #expect(local.read() == saved)
        }
    }

    @Test func backupAcceptsFormattingAndEscapedPunctuation() async throws {
        let source = KeyboardSession(document: Document())
        try source.register(reading: "かな", surface: "名,]} \"\\\":仮名")
        let object = try JSONSerialization.jsonObject(with: await source.backup())
        let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let restored = KeyboardSession(document: Document())
        try await restored.restore(pretty)
        #expect(restored.personal == source.personal)
    }

    @Test func saturatedStatisticsStillAllowCorrections() async throws {
        let session = KeyboardSession(document: Document(), converter: Converter())
        let backup = try await session.backup()
        var fields = try #require(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        fields["conversionCount"] = Int.max
        try await session.restore(JSONSerialization.data(withJSONObject: fields))
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        #expect(session.personal.corrections.last?.surface == "香奈")
        #expect(session.personal.conversionCount == Int.max)
        let next = KeyboardSession(document: Document())
        try await next.restore(session.backup())
        #expect(next.personal == session.personal)
    }

    @Test(arguments: [false, true])
    func failedRestorePreservesUndo(writeFails: Bool) async throws {
        let disk = MemoryStorage()
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        try await session.openStorage(shared: nil, local: disk)
        let empty = try await session.backup()
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        try await session.flush()
        #expect(session.canUndo)
        disk.allowWrites(!writeFails)
        let bytes = writeFails ? empty : Data("{".utf8)
        await #expect(throws: (any Error).self) { try await session.restore(bytes) }
        let canUndo = session.canUndo
        try #require(canUndo)
        session.press(.modify(nil))
        #expect(document.marked == "かな")
        #expect(document.left == "左")
        #expect(session.personal.corrections.isEmpty)
        #expect(session.personal.conversionCount == 0)
    }

    @Test(arguments: [true, false])
    func undoDuringRestoreLeavesImportedHistoryIntact(writesAllowed: Bool) async throws {
        let source = KeyboardSession(document: Document(), converter: Converter())
        await convertKana(source)
        source.press(.select("加奈"))
        source.press(.commit)
        let backup = try await source.backup()

        let disk = MemoryStorage()
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        try await session.openStorage(shared: nil, local: disk)
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        try await session.flush()
        disk.allowWrites(writesAllowed)
        disk.onNextWrite {
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                session.press(.modify(nil))
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 3) == .success)
        }
        if writesAllowed {
            try await session.restore(backup)
        } else {
            await #expect(throws: (any Error).self) { try await session.restore(backup) }
            disk.allowWrites(true)
        }
        #expect(document.marked == "かな")
        #expect(document.left == "左")
        try await session.flush()
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: disk)
        #expect(next.personal == session.personal)
        #expect(next.personal.corrections.map(\.surface) == (writesAllowed ? ["加奈"] : []))
        #expect(next.personal.conversionCount == (writesAllowed ? 1 : 0))
    }

    @Test func failedWriteIsRetriedAndCannotReplaceGoodData() async throws {
        let disk = MemoryStorage()
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: nil, local: disk)
        let empty = try await session.backup()
        session.useModel(.highPrecision)
        try await session.flush()
        let saved = disk.read()
        disk.allowWrites(false)
        await #expect(throws: (any Error).self) { try await session.restore(empty) }
        #expect(session.personal.model == .highPrecision)
        try session.register(reading: "かな", surface: "佳奈")
        await #expect(throws: (any Error).self) { try await session.flush() }
        #expect(session.saveFailed)
        #expect(disk.read() == saved)
        disk.allowWrites(true)
        try await session.flush()
        #expect(!session.saveFailed)
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: disk)
        #expect(next.personal == session.personal)
    }

    @Test func changesDuringRestoreReachTheNextLaunch() async throws {
        let original = KeyboardSession(document: Document())
        try original.register(reading: "かな", surface: "佳奈")
        let backup = try await original.backup()
        let local = MemoryStorage()
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: nil, local: local)
        local.onNextWrite {
            let edited = DispatchSemaphore(value: 0)
            Task { @MainActor in
                session.useModel(.highPrecision)
                #expect(throws: (any Error).self) { try session.register(reading: "かな", surface: "佳奈") }
                edited.signal()
            }
            #expect(edited.wait(timeout: .now() + 3) == .success)
        }
        try await session.restore(backup)
        try await session.flush()
        #expect(session.personal.model == .highPrecision)
        #expect(session.personal.dictionary == ["かな": ["佳奈"]])
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal == session.personal)
    }

    @Test func damagedDataRequiresExplicitRecovery() async throws {
        let source = KeyboardSession(document: Document())
        try source.register(reading: "かな", surface: "香奈")
        let backup = try await source.backup()
        let local = MemoryStorage(Data("{".utf8))
        let store = PersonalStore(waitForStorage: true)
        let session = KeyboardSession(document: Document(), store: store)
        #expect(session.storageState == .opening)
        await #expect(throws: (any Error).self) { try await session.openStorage(shared: nil, local: local) }
        #expect(session.storageState == .unavailable)
        try await session.restore(backup)
        #expect(!session.saveFailed)
        #expect(session.storageState == .available)
        local.allowWrites(false)
        try session.register(reading: "かな", surface: "佳奈")
        await #expect(throws: (any Error).self) { try await session.flush() }
        let next = KeyboardSession(document: Document(), store: store)
        try await next.openStorage(shared: nil, local: local)
        #expect(next.storageState == .available)
        #expect(next.saveFailed)
        local.allowWrites(true)
        try next.unregister(reading: "かな", surface: "佳奈")
        try await next.flush()
        #expect(!next.saveFailed)
        #expect(local.probes == 1)
        let restarted = KeyboardSession(document: Document())
        try await restarted.openStorage(shared: nil, local: local)
        #expect(restarted.personal == source.personal)
    }

    @Test func restoreCannotWriteBackIntoADifferentDocument() async throws {
        let document = Document()
        let session = KeyboardSession(document: document)
        let local = MemoryStorage()
        try await session.openStorage(shared: nil, local: local)
        let backup = try await session.backup()
        session.press(.flick(ka, nil))
        local.onNextWrite {
            let moved = DispatchSemaphore(value: 0)
            Task { @MainActor in
                session.detach()
                document.mark("別の入力欄")
                moved.signal()
            }
            #expect(moved.wait(timeout: .now() + 3) == .success)
        }
        try await session.restore(backup)
        #expect(document.marked == "別の入力欄")
    }

    @Test func noWritesForRawInputAndOneForABurstOfChanges() async throws {
        let local = MemoryStorage()
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: nil, local: local)
        for _ in 0..<32 { session.press(.flick(ka, nil)) }
        session.press(.commit)
        try await session.flush()
        #expect(local.writes == 0)
        for index in 0..<50 {
            try session.register(reading: "かな" + String(index), surface: "香奈")
        }
        try await session.flush()
        #expect(local.probes == 1)
        #expect(local.writes == 1)
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal == session.personal)
    }

    @Test func ordinaryCommitsReachStorageWithoutExplicitFlush() async throws {
        let local = MemoryStorage()
        let session = KeyboardSession(document: Document(), converter: Converter())
        try await session.openStorage(shared: nil, local: local)
        await convertKana(session)
        session.press(.commit)
        let deadline = ContinuousClock.now + .seconds(3)
        while local.writes == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(local.writes == 1)
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal.unigrams == ["仮名": 1])
    }

    @Test func recentNewTermsStillCountWhenStatisticsAreFull() async throws {
        let session = KeyboardSession(document: Document(), converter: Converter())
        for n in 0...512 {
            let word = "佳奈" + String(n)
            try session.register(reading: "かな", surface: word)
            await convertKana(session)
            session.press(.select(word))
            session.press(.commit)
            try session.unregister(reading: "かな", surface: word)
        }
        let local = MemoryStorage()
        let restored = KeyboardSession(document: Document())
        try await restored.openStorage(shared: nil, local: local)
        let backup = try await session.backup()
        try await restored.restore(backup)
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal == session.personal)
        #expect(next.personal.unigrams.count == 512)
        #expect(next.personal.conversionCount == 513)
        #expect(next.personal.unigrams["佳奈0"] == nil)
        #expect(next.personal.unigrams["佳奈512"] == 1)
    }

    @Test func corruptFileIsNeverReplacedDuringTyping() async throws {
        let damaged = Data("{".utf8)
        let local = MemoryStorage(damaged)
        let session = KeyboardSession(document: Document(), converter: Converter())
        await #expect(throws: (any Error).self) { try await session.openStorage(shared: nil, local: local) }
        await convertKana(session)
        session.press(.commit)
        await #expect(throws: (any Error).self) { try await session.flush() }
        #expect(session.personal.unigrams == ["仮名": 1])
        #expect(local.read() == damaged)
    }

    @Test func fileProbeFallsBackWhenGroupIsNotADirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("shared")
        try Data([1]).write(to: file)
        let local = FileStorage(directory: root.appendingPathComponent("PersonalIME"))
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: FileStorage(directory: file), local: local)
        #expect(session.location == .local)
        for _ in 0..<32 { session.press(.flick(ka, nil)) }
        session.press(.commit)
        #expect(try local.read() == nil)
        session.useModel(.highPrecision)
        try await session.flush()
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal.model == .highPrecision)
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test func stagesUseContextBeforeTheFirstStroke() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: ManualTimer())
        var marks = [String]()
        session.onChange = { marks.append(document.marked) }
        session.press(.flick(ka, nil))
        document.left = "左か"
        document.right = "変更後"
        session.press(.flick(na, nil))
        #expect(session.candidates.isEmpty)
        #expect(await converter.requests.isEmpty)
        session.press(.convert)
        await session.waitForConversion()
        let requests = await converter.requests
        let request = try #require(requests.first)
        #expect(request.reading == "かな")
        #expect(request.left == "左")
        #expect(request.right == "右")
        #expect(marks == ["加奈", "仮名"])
        #expect(session.candidates == ["仮名", "加奈", "香奈", "かな"])
        #expect(session.inference?.generatedTokens == 2)
    }

    @Test func correctionsTrackOnlyTheLastFourCommittedAlternatives() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await convertKana(session)
        session.press(.select("加奈"))
        session.press(.select("仮名"))
        session.press(.commit)
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.delete)
        session.press(.delete)
        let choices = ["香奈", "加奈", "香奈", "かな", "加奈"]
        for choice in choices {
            await convertKana(session)
            session.press(.select(choice))
            session.press(.commit)
        }
        await convertKana(session)
        let requests = await converter.requests
        try #require(requests.count == 8)
        #expect(requests[2].corrections.isEmpty)
        #expect(requests.last?.corrections == choices.suffix(4).map { Correction(reading: "かな", surface: $0) })
        #expect(document.left == "左仮名" + choices.joined())
        #expect(document.marked == "仮名")
    }

    @Test func selectingDuringRefinementStopsTheLateResult() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement { session.press(.select("香奈")) }
        await convertKana(session)
        #expect(document.marked == "香奈")
        #expect(session.inference == nil)
        session.press(.commit)
        await convertKana(session)
        let request = await converter.requests.last
        #expect(request?.corrections == [Correction(reading: "かな", surface: "香奈")])
        #expect(document.text == "左香奈仮名右")
    }

    @Test func replacingWithTheSameReadingRejectsTheOldInference() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: ManualTimer())
        await converter.duringNextRefinement {
            session.press(.delete)
            session.press(.flick(na, nil))
        }
        await convertKana(session)
        #expect(document.marked == "かな")
        #expect(session.candidates.isEmpty)
        #expect(session.inference == nil)
    }

    @Test func movedCursorRejectsOutstandingConversion() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement {
            session.documentWillChange()
            document.commit()
            session.documentDidChange()
        }
        await convertKana(session)
        #expect(session.reading.isEmpty)
        #expect(document.text == "左加奈右")
        #expect(document.marked.isEmpty)
    }

    @Test func failedRefinementKeepsDictionaryChoices() async {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter(unavailable: true))
        await convertKana(session)
        #expect(session.conversionFailed)
        #expect(session.stage.rawValue == "一次")
        #expect(document.marked == "加奈")
        session.press(.select("香奈"))
        session.press(.commit)
        #expect(document.text == "左香奈右")
        #expect(!session.conversionFailed)
    }
}

@MainActor
final class ManualTimer: ConversionTimer {
    var onFire: (@MainActor () -> Void)?
    private var now = 0
    private var deadline: Int?

    func arm(milliseconds: Int) { deadline = now + milliseconds }
    func cancel() { deadline = nil }

    func advance(_ milliseconds: Int) {
        now += milliseconds
        if let deadline, now >= deadline {
            self.deadline = nil
            onFire?()
        }
    }
}

extension KeyboardSessionTests {
    @Test func modifierCyclesOnlyTheLastKanaAndCanChooseEachForm() {
        let ha = FlickKey.japanese[1][2]
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(ha, nil))
        for expected in ["かば", "かぱ", "かは"] {
            session.press(.modify(nil))
            #expect(document.marked == expected)
        }
        session.press(.modify(.right))
        #expect(document.marked == "かぱ")
        session.press(.modify(.left))
        #expect(document.marked == "かば")
        session.press(.modify(.top))
        #expect(document.marked == "かば")
        session.press(.modify(.bottom))
        #expect(document.marked == "かは")
        session.press(.flick(FlickKey.japanese[1][0], .top))
        for expected in ["かはづ", "かはっ", "かはつ"] {
            session.press(.modify(nil))
            #expect(document.marked == expected)
        }
        session.press(.flick(FlickKey.japanese[2][1], nil))
        session.press(.modify(.top))
        #expect(document.marked == "かはつゃ")
        session.press(.flick(wa, nil))
        session.press(.modify(nil))
        #expect(document.marked == "かはつゃゎ")
        session.press(.flick(FlickKey.japanese[0][0], .top))
        for expected in ["ゔ", "ぅ", "う"] {
            session.press(.modify(nil))
            #expect(document.marked == "かはつゃゎ" + expected)
        }
        #expect(document.left == "左")
    }

    @Test func modifierCancelsOldInferenceAndWaitsFromTheEdit() async {
        let document = Document()
        let converter = Converter()
        let timer = ManualTimer()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        await converter.duringNextRefinement { session.press(.modify(.left)) }
        session.press(.convert)
        await session.waitForConversion()
        #expect(document.marked == "が")
        #expect(session.stage == .input)
        timer.advance(179)
        #expect(await converter.requests.count == 1)
        timer.advance(1)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.reading) == ["か", "が"])
    }

    @Test func undoRemovesExactlyOneCommitIncludingAnyPunctuation() async throws {
        for ending in [KeyboardSession.Key.commit, .flick(FlickKey.japanese[3][1], nil),
                       .flick(FlickKey.japanese[3][1], .left), .flick(FlickKey.japanese[3][1], .top),
                       .flick(FlickKey.japanese[3][1], .right)] {
            let document = Document()
            let timer = ManualTimer()
            let session = KeyboardSession(document: document, converter: Converter(), timer: timer)
            let storage = MemoryStorage()
            try await session.openStorage(shared: nil, local: storage)
            await convertKana(session)
            session.press(.select("香奈"))
            session.press(ending)
            #expect(session.canUndo)
            #expect(session.personal.conversionCount == 1)
            #expect(session.personal.corrections.last?.surface == "香奈")
            try await session.flush()
            session.press(.modify(nil))
            #expect(!session.canUndo)
            #expect(document.left == "左")
            #expect(document.right == "右")
            #expect(document.marked == "かな")
            #expect(session.reading == "かな")
            #expect(session.candidates.isEmpty)
            timer.advance(360)
            await session.waitForConversion()
            #expect(document.marked == "かな")
            #expect(session.personal.conversionCount == 0)
            #expect(session.personal.corrections.isEmpty)
            try await session.flush()
            let next = KeyboardSession(document: Document())
            try await next.openStorage(shared: nil, local: storage)
            #expect(next.personal.conversionCount == 0)
            #expect(next.personal.corrections.isEmpty)
            #expect(next.personal.unigrams.isEmpty)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: ".assets/Q5_K_M.gguf")))
    func undoAfterRealFlickCorrectionRestoresTheTypedReading() async {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let converter = OnDeviceConverter(
            dictionary: root.appendingPathComponent("Engine/Vendor/dic/Dictionary"),
            weight: root.appendingPathComponent(".assets/Q5_K_M.gguf"),
            associations: root.appendingPathComponent(".assets/Associations.bin")
        )
        let document = Document()
        document.left = "一眼レフカメラで撮った"
        document.right = ""
        let timer = ManualTimer()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(FlickKey.japanese[0][2], .left))
        session.press(.flick(FlickKey.japanese[0][2], .left))
        session.press(.flick(wa, .top))
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "写真")
        #expect(session.readingHighlight?.text == "し│しん")
        session.press(.flick(FlickKey.japanese[3][1], .left))
        #expect(document.left == "一眼レフカメラで撮った写真。")
        session.press(.modify(nil))
        #expect(document.left == "一眼レフカメラで撮った")
        #expect(document.marked == "ししん")
        #expect(session.readingHighlight == nil)
    }

    @Test func undoRestoresKanaAfterAnExplicitMultiScalarEmoji() async {
        let document = Document()
        document.left = "既存👩🏽‍💻"
        let session = KeyboardSession(document: document, converter: EmojiConverter())
        await convertKana(session)
        session.press(.select("候補👩🏽‍💻"))
        session.press(.commit)
        #expect(document.text == "既存👩🏽‍💻候補👩🏽‍💻右")
        session.press(.modify(nil))
        #expect(document.marked == "かな")
        #expect(document.text == "既存👩🏽‍💻かな右")
        session.press(.delete)
        #expect(document.text == "既存👩🏽‍💻か右")
    }

    @Test func undoOnlyAppliesToTheLastVisibleCommitAtTheSameCursor() {
        for condition in 0...5 {
            let document = Document()
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            session.press(.commit)
            #expect(session.canUndo)
            switch condition {
            case 0: document.left += "外"
            case 1: document.right = "別"
            case 2: document.selected = "対象"
            case 3: document.hidesContext = true
            case 4: document.identifier = UUID()
            default:
                session.documentWillChange()
                document.left = "別か"
                session.documentDidChange()
            }
            let original = document.text
            session.press(.modify(nil))
            #expect(!session.canUndo)
            #expect(document.text == original)
            #expect(document.marked.isEmpty)
        }
    }

    @Test func undoDoesNotSurviveTheNextAction() {
        for action in [KeyboardSession.Key.space, .newline, .delete, .layout(.alphabet),
                       .literal("(^_^)"), .flick(na, nil), .flick(FlickKey.japanese[3][1], .top)] {
            let document = Document()
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            session.press(.flick(FlickKey.japanese[3][1], .right))
            #expect(session.canUndo)
            session.press(action)
            #expect(!session.canUndo)
        }
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.commit)
        session.press(.modify(nil))
        #expect(document.marked == "か")
        session.press(.modify(nil))
        #expect(document.marked == "が")
        #expect(document.left == "左")
    }

    @Test func undoAcceptsAClippedContextAndAHostThatCatchesUpAfterCommit() {
        let document = Document()
        document.left = "初めの文と次の文"
        document.contextLimit = 5
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.commit)
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(document.marked == "かな")
        #expect(document.left == "初めの文と次の文")
        document.pendingLeft = document.left
        session.press(.commit)
        document.pendingLeft = nil
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(document.marked == "かな")
        #expect(document.left == "初めの文と次の文")
    }

    @Test func undoRestoresAnEvictedWordAndTheEntireCorrectionHistory() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        for i in 0..<512 {
            let text = "語" + String(i)
            try session.register(reading: "かな", surface: text)
            await convertKana(session)
            session.press(.select(text))
            session.press(.commit)
            try session.unregister(reading: "かな", surface: text)
        }
        let baseline = session.personal
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        #expect(session.personal.unigrams["語0"] == nil)
        session.press(.modify(nil))
        #expect(session.personal == baseline)
        #expect(document.marked == "かな")
    }

    @Test func undoRequiresTheWholeCommitButDoesNotRequireAnExtraPrefix() {
        for limit in [1, 2, 10] {
            let document = Document()
            document.contextLimit = limit
            document.left = "初め"
            document.selected = "古い値"
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            document.selected = nil
            session.press(.flick(na, nil))
            session.press(.commit)
            #expect(session.canUndo == (limit >= 2))
            session.press(.modify(nil))
            #expect(document.left == (limit >= 2 ? "初め" : "初めかな"))
            #expect(document.marked == (limit >= 2 ? "かな" : ""))
        }
    }

    @Test func undoReplaysAgainstLoadedStatisticsAndStopsAtARestore() async throws {
        let original = KeyboardSession(document: Document(), converter: Converter())
        await convertKana(original)
        original.press(.select("香奈"))
        original.press(.commit)
        let baseline = try await original.backup()
        for undoBeforeLoad in [true, false] {
            let storage = MemoryStorage(baseline)
            let store = PersonalStore(waitForStorage: true)
            let document = Document()
            let session = KeyboardSession(document: document, converter: Converter(), store: store)
            await convertKana(session)
            session.press(.select("加奈"))
            session.press(.commit)
            if undoBeforeLoad { session.press(.modify(nil)) }
            try await session.openStorage(shared: nil, local: storage)
            if !undoBeforeLoad { session.press(.modify(nil)) }
            #expect(session.personal == original.personal)
            #expect(document.marked == "かな")
            session.press(.convert)
            await session.waitForConversion()
            session.press(.commit)
            #expect(session.canUndo)
            let other = KeyboardSession(document: Document(), store: store)
            try await other.restore(baseline)
            #expect(!session.canUndo)
            let before = document.text
            session.press(.modify(nil))
            #expect(document.text == before)
            #expect(session.personal == original.personal)
        }
    }

    @Test func heldSpaceAllowsCursorMovementThenReadsBothSides() async {
        let document = Document()
        document.left = "左👨‍👩‍👧‍👦なか"
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        session.moveCursor(by: -1)
        #expect(document.right == "右")
        session.beginTrackpad()
        #expect(session.isTrackingCursor)
        session.press(.flick(ka, nil))
        session.press(.space)
        session.press(.delete)
        session.moveCursor(by: -3)
        session.moveCursor(by: 1)
        session.endTrackpad()
        #expect(!session.isTrackingCursor)
        #expect(document.text == "左👨‍👩‍👧‍👦なか右")
        #expect(document.left == "左👨‍👩‍👧‍👦")
        await convertKana(session)
        let request = await converter.requests.last
        #expect(request?.left == "左👨‍👩‍👧‍👦")
        #expect(request?.right == "なか右")
    }

    @Test func movingWhileRefiningCommitsOnceWithoutASpace() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement {
            session.beginTrackpad()
            session.moveCursor(by: -1)
            session.endTrackpad()
        }
        await convertKana(session)
        #expect(document.text == "左加奈右")
        #expect(document.right == "奈右")
        #expect(!session.canUndo)
        #expect(session.reading.isEmpty)
        #expect(session.candidates.isEmpty)
        await convertKana(session)
        let request = await converter.requests.last
        #expect(request?.left == "左加")
        #expect(request?.right == "奈右")
    }

    @Test func verticalCursorMovementKeepsTheColumnAcrossExplicitLineBreaks() {
        let document = Document()
        document.left = "千葉\n東京"
        document.right = "都\n大阪市"
        let session = KeyboardSession(document: document)
        session.beginTrackpad()
        session.moveCursorByLine(down: false)
        #expect(document.left == "千葉")
        session.moveCursorByLine(down: true)
        #expect(document.left == "千葉\n東京")
        session.moveCursorByLine(down: true)
        #expect(document.right == "市")
        session.endTrackpad()
        #expect(document.text == "千葉\n東京都\n大阪市")
    }

    @Test func delayedCursorNotificationDoesNotConvertWithTheOldContext() async {
        let document = Document()
        let converter = Converter()
        let timer = ManualTimer()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        document.left = "海を眺める"
        document.pendingLeft = document.left
        document.pendingRight = document.right
        session.beginTrackpad()
        session.moveCursor(by: -3)
        session.endTrackpad()
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.isEmpty)
        #expect(document.marked == "かな")
        session.documentWillChange()
        document.pendingLeft = nil
        document.pendingRight = nil
        session.documentDidChange()
        await session.waitForConversion()
        let request = await converter.requests.last
        #expect(request?.left == "海を")
        #expect(request?.right == "眺める右")
        #expect(document.marked == "仮名")
    }

    @Test func delayedCommitNotificationAllowsTheImmediatelyFollowingUndo() {
        let document = Document()
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        document.pendingLeft = "左"
        session.press(.commit)
        session.documentWillChange()
        document.pendingLeft = nil
        session.documentDidChange()
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(document.left == "左")
        #expect(document.marked == "か")
    }

    @Test func delayedUndoNotificationsKeepTheRestoredReadingButRejectAnExternalEdit() async {
        for includesMark in [true, false] {
            let document = Document()
            let timer = ManualTimer()
            let converter = Converter()
            let session = KeyboardSession(document: document, converter: converter, timer: timer)
            await convertKana(session)
            session.press(.flick(FlickKey.japanese[3][1], .left))
            #expect(document.left == "左仮名。")
            document.pendingLeft = document.left
            session.press(.modify(nil))
            for next in ["左仮名", "左仮", includesMark ? "左かな" : "左"] {
                session.documentWillChange()
                document.pendingLeft = next
                session.documentDidChange()
                #expect(session.reading == "かな")
                #expect(session.candidates.isEmpty)
            }
            timer.advance(400)
            await session.waitForConversion()
            #expect(await converter.requests.count == 1)
            session.press(.flick(ka, nil))
            #expect(document.marked == "かなか")
            session.documentWillChange()
            document.pendingLeft = "別の場所"
            session.documentDidChange()
            #expect(session.reading.isEmpty)
        }
    }

    @Test func undoAcceptsAMarkAlreadyVisibleInAClippedLeftContext() {
        let document = Document()
        document.left = "ABCDEFG"
        document.contextLimit = 5
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        document.pendingLeft = document.left + document.marked
        session.press(.commit)
        document.pendingLeft = nil
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(document.left == "ABCDEFG")
        #expect(document.marked == "かな")
    }

    @Test func aClippedDeletionDoesNotConfirmAnIdenticalCommit() {
        let document = Document()
        document.left = "XYZAB"
        document.contextLimit = 5
        let session = KeyboardSession(document: document)
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        session.press(.flick(FlickKey.japanese[3][1], .left))
        document.pendingLeft = document.left
        session.press(.modify(nil))
        session.press(.commit)
        #expect(document.left == "XYZABかな")
        session.documentWillChange()
        document.pendingLeft = "ZABかな"
        session.documentDidChange()
        #expect(!session.canUndo)
        session.press(.modify(nil))
        #expect(document.left == "XYZABかな")
        #expect(document.marked.isEmpty)
    }

    @Test func anotherCommitDuringUndoAcceptsTheNewLeftContextLimit() async {
        let document = Document()
        document.left = "ABCDE"
        document.contextLimit = 5
        let session = KeyboardSession(document: document, converter: Converter(), timer: ManualTimer())
        await convertKana(session)
        session.press(.flick(FlickKey.japanese[3][1], .left))
        document.pendingLeft = document.left
        session.press(.modify(nil))
        session.press(.flick(ka, nil))
        session.press(.commit)
        #expect(document.left == "ABCDEかなか")
        session.documentWillChange()
        document.pendingLeft = nil
        session.documentDidChange()
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(document.left == "ABCDE")
        #expect(document.marked == "かなか")
    }

    @Test func punctuationCommitsEvenIfTheHostStillShowsAnEarlierMark() async {
        for converted in [false, true] {
            let document = Document()
            let session = KeyboardSession(document: document, converter: Converter(), timer: ManualTimer())
            session.press(.flick(ka, nil))
            document.pendingLeft = document.left + document.marked
            session.press(.flick(na, nil))
            if converted {
                document.pendingLeft = document.left + document.marked
                session.press(.convert)
                await session.waitForConversion()
            }
            session.press(.flick(FlickKey.japanese[3][1], .left))
            #expect(document.marked.isEmpty)
            #expect(document.left == (converted ? "左仮名。" : "左かな。"))
            session.documentWillChange()
            document.pendingLeft = nil
            session.documentDidChange()
            #expect(session.canUndo)
        }
    }

    @Test func aLateMarkAfterReplacementDoesNotLosePunctuationOrUndo() async {
        for notify in [false, true] {
            for (edit, expected, reading) in [(KeyboardSession.Key.modify(nil), "が", "が"), (.delete, "か", "か"),
                                              (.convert, "仮名", "かな"), (.select("香奈"), "香奈", "かな")] {
                let document = Document()
                let converter = Converter()
                let session = KeyboardSession(document: document, converter: converter, timer: ManualTimer())
                switch edit {
                case .select: await convertKana(session)
                case .delete, .convert:
                    session.press(.flick(ka, nil))
                    session.press(.flick(na, nil))
                default: session.press(.flick(ka, nil))
                }
                if case .convert = edit {
                    await converter.duringNextRefinement(cancels: false) {
                        document.pendingLeft = document.left + document.marked
                    }
                }
                document.pendingLeft = document.left + document.marked
                session.press(edit)
                await session.waitForConversion()
                if notify {
                    session.documentWillChange()
                    document.pendingLeft = document.left + document.marked
                    session.documentDidChange()
                }
                session.press(.flick(FlickKey.japanese[3][1], .left))
                document.pendingLeft = nil
                #expect(document.left == "左" + expected + "。")
                #expect(document.marked.isEmpty)
                #expect(session.canUndo)
                session.press(.modify(nil))
                #expect(document.left == "左")
                #expect(document.marked == reading)
            }
        }
    }

    @Test func consecutiveTapsSurviveALateNotificationForThePreviousReading() {
        for limit in [nil, 5] {
            let document = Document()
            document.left = "ABCDE"
            document.contextLimit = limit
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            document.pendingLeft = document.left + document.marked
            session.press(.flick(ka, nil))
            session.documentWillChange()
            document.pendingLeft = document.left + document.marked
            session.documentDidChange()
            session.press(.flick(ka, nil))
            #expect(document.marked == "かかか")
            session.press(.flick(na, nil))
            session.documentWillChange()
            document.pendingLeft = document.left + "かかか"
            session.documentDidChange()
            #expect(session.reading == "かかかな")
            session.documentWillChange()
            document.pendingLeft = document.left + "かか"
            session.documentDidChange()
            #expect(session.reading.isEmpty)
        }
    }

    @Test func repeatedModifiersAcceptTheFirstOrIntermediateMarkUntilCommit() {
        for notifications in [[], ["左ば"], ["左ば", "左ぱ"], ["左ぱ"]] {
            let document = Document()
            let session = KeyboardSession(document: document)
            session.press(.flick(FlickKey.japanese[1][2], nil))
            document.pendingLeft = document.left + document.marked
            session.press(.modify(nil))
            session.press(.modify(nil))
            #expect(document.marked == "ぱ")
            for visible in notifications {
                session.documentWillChange()
                document.pendingLeft = visible
                session.documentDidChange()
            }
            session.press(.flick(FlickKey.japanese[3][1], .left))
            document.pendingLeft = nil
            #expect(document.left == "左ぱ。")
            #expect(session.canUndo)
            session.press(.modify(nil))
            #expect(document.marked == "ぱ")
            #expect(document.left == "左")
        }
    }

    @Test func hiddenContextDoesNotDelayEveryConversionAfterACommit() async {
        let document = Document()
        document.hidesContext = true
        let timer = ManualTimer()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        session.press(.commit)
        #expect(!session.canUndo)
        for _ in 0..<128 { session.press(.literal("a")) }
        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        timer.advance(180)
        await session.waitForConversion()
        let request = await converter.requests.last
        #expect(request?.left == "")
        #expect(request?.right == "")
        #expect(document.marked == "仮名")
    }

    @Test func aLateDigitAfterAnAcknowledgedMoveEntersTheNextLeftContext() async {
        let document = Document()
        document.left = "AB"
        document.right = "CD"
        let timer = ManualTimer()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.beginTrackpad()
        session.moveCursor(by: -1)
        session.endTrackpad()
        session.press(.layout(.numbers))
        document.pendingLeft = document.left
        session.press(.literal("7"))
        session.press(.layout(.kana))
        session.press(.flick(ka, nil))
        document.pendingLeft = nil
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.left) == ["A7"])
        #expect(await converter.requests.map(\.right) == ["BCD"])
    }

    @Test func aNewDragUsesTheLastUnacknowledgedLocationAndCommit() {
        for commitFirst in [false, true] {
            let document = Document()
            document.left = "甲👩🏽‍💻" + (commitFirst ? "" : "乙")
            document.right = "丙"
            document.pendingLeft = document.left
            document.pendingRight = document.right
            let session = KeyboardSession(document: document)
            if commitFirst { session.press(.flick(ka, nil)) }
            for _ in 0..<(commitFirst ? 1 : 2) {
                session.beginTrackpad()
                session.moveCursor(by: -1)
                session.endTrackpad()
            }
            #expect(document.left == (commitFirst ? "甲👩🏽‍💻" : "甲"))
            #expect(document.right == (commitFirst ? "か丙" : "👩🏽‍💻乙丙"))
        }
    }

    @Test func digitsAndDeletionsAfterAnUnacknowledgedMoveKeepBothSides() async {
        let document = Document()
        document.left = "AB"
        document.right = "CD"
        document.pendingLeft = document.left
        document.pendingRight = document.right
        let timer = ManualTimer()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.beginTrackpad()
        session.moveCursor(by: -1)
        session.endTrackpad()
        session.press(.layout(.numbers))
        session.press(.literal("7"))
        session.press(.literal("8"))
        session.press(.delete)
        session.press(.layout(.kana))
        document.pendingLeft = nil
        document.pendingRight = nil
        session.press(.flick(ka, nil))
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.left) == ["A7"])
        #expect(await converter.requests.map(\.right) == ["BCD"])
    }

    @Test func replacingASelectionAllowsUndoOnlyAfterAcknowledgement() {
        for external in [false, true] {
            let document = Document()
            document.selected = "置換対象"
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            session.press(.flick(na, nil))
            if external { document.selected = "別の選択" }
            document.pendingLeft = document.left
            session.press(.flick(FlickKey.japanese[3][1], .left))
            #expect(!session.canUndo)
            session.documentWillChange()
            document.selected = nil
            document.pendingLeft = nil
            session.documentDidChange()
            #expect(document.left == (external ? "左" : "左かな。"))
            #expect(session.canUndo == !external)
            session.press(.modify(nil))
            #expect(document.left == "左")
            if !external { #expect(document.marked == "かな") }
        }
    }

    @Test func clippedIntermediatePositionsKeepTheLastDragAndReading() async {
        for step in [-1, 1] {
            for dragging in [false, true] {
                let document = Document()
                document.contextLimit = 5
                document.left = "ABCDEFG"
                document.right = "HIJKLMN"
                document.pendingLeft = document.left
                document.pendingRight = document.right
                let converter = Converter()
                let timer = ManualTimer()
                let session = KeyboardSession(document: document, converter: converter, timer: timer)
                session.beginTrackpad()
                session.moveCursor(by: step)
                let intermediate = (document.left, document.right)
                session.moveCursor(by: step)
                if !dragging {
                    session.endTrackpad()
                    session.press(.flick(ka, nil))
                    timer.advance(180)
                }
                session.documentWillChange()
                (document.pendingLeft, document.pendingRight) = intermediate
                session.documentDidChange()
                #expect(session.isTrackingCursor == dragging)
                if dragging {
                    session.endTrackpad()
                    session.press(.flick(ka, nil))
                    timer.advance(180)
                }
                await session.waitForConversion()
                #expect(session.reading == "か")
                #expect(await converter.requests.isEmpty)
                session.documentWillChange()
                document.pendingLeft = nil
                document.pendingRight = nil
                session.documentDidChange()
                await session.waitForConversion()
                #expect(await converter.requests.map(\.left) == [step < 0 ? "ABCDE" : "EFGHI"])
                #expect(await converter.requests.map(\.right) == [step < 0 ? "FGHIJ" : "JKLMN"])
            }
        }
    }

    @Test func aChangedInputFieldCancelsTrackingAndAcceptsTheNextKey() {
        for started in [false, true] {
            let document = Document()
            let session = KeyboardSession(document: document)
            session.press(.flick(ka, nil))
            if started { session.beginTrackpad() }
            document.identifier = UUID()
            if started { session.moveCursor(by: -1) }
            else { session.beginTrackpad() }
            #expect(!session.isTrackingCursor)
            session.press(.flick(na, nil))
            #expect(document.marked == "な")
        }
    }

    @Test func intermediateCursorNotificationsNeverReplaceTheFinalPosition() async {
        for whileDragging in [true, false] {
            let document = Document()
            let converter = Converter()
            let timer = ManualTimer()
            let session = KeyboardSession(document: document, converter: converter, timer: timer)
            document.left = "ABCDEF"
            document.right = "XYZ"
            document.pendingLeft = document.left
            document.pendingRight = document.right
            session.beginTrackpad()
            session.moveCursor(by: -1)
            session.moveCursor(by: -1)
            if !whileDragging {
                session.endTrackpad()
                session.press(.flick(ka, nil))
                timer.advance(180)
            }
            session.documentWillChange()
            document.pendingLeft = "ABCDE"
            document.pendingRight = "FXYZ"
            session.documentDidChange()
            if whileDragging {
                session.endTrackpad()
                session.press(.flick(ka, nil))
                timer.advance(180)
            }
            await session.waitForConversion()
            #expect(await converter.requests.isEmpty)
            #expect(session.reading == "か")
            session.documentWillChange()
            document.pendingLeft = "ABCDか"
            document.pendingRight = nil
            session.documentDidChange()
            await session.waitForConversion()
            #expect(session.reading == "か")
            #expect(await converter.requests.map(\.left) == ["ABCD"])
            #expect(await converter.requests.map(\.right) == ["EFXYZ"])
        }
    }

    @Test func aMissingCursorNotificationDoesNotBlockInputOrUseTheOldPosition() async {
        let document = Document()
        let converter = Converter()
        let timer = ManualTimer()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        document.pendingLeft = document.left
        document.pendingRight = document.right
        session.beginTrackpad()
        session.moveCursor(by: -1)
        session.endTrackpad()
        session.press(.flick(ka, nil))
        timer.advance(180)
        timer.advance(50)
        await session.waitForConversion()
        #expect(session.reading == "か")
        #expect(await converter.requests.map(\.left) == [""])
        #expect(await converter.requests.map(\.right) == [""])
        session.documentWillChange()
        document.pendingLeft = nil
        document.pendingRight = nil
        session.documentDidChange()
        await session.waitForConversion()
        #expect(await converter.requests.map(\.right) == ["", "左右"])
        #expect(session.reading == "か")
        session.press(.flick(na, nil))
        #expect(document.marked == "かな")
    }

    @Test func commitBeforeCursorNotificationCanBeUndoneAtTheDestinationOnly() {
        let document = Document()
        document.left = "ABCDEF"
        document.right = "XYZ"
        document.pendingLeft = document.left
        document.pendingRight = document.right
        let session = KeyboardSession(document: document)
        session.beginTrackpad()
        session.moveCursor(by: -2)
        session.endTrackpad()
        session.press(.flick(ka, nil))
        session.press(.commit)
        #expect(!session.canUndo)
        session.documentWillChange()
        document.pendingLeft = nil
        document.pendingRight = nil
        session.documentDidChange()
        #expect(session.canUndo)
        session.press(.modify(nil))
        #expect(session.reading == "か")
        #expect(document.left == "ABCD")
        #expect(document.right == "EFXYZ")
        #expect(document.marked == "か")
    }

    @Test func movementAcknowledgedWhileStartingConversionUsesBothSides() async {
        let document = Document()
        let timer = ManualTimer()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        document.pendingLeft = document.left
        document.pendingRight = document.right
        session.beginTrackpad()
        session.moveCursor(by: 1)
        session.endTrackpad()
        session.press(.flick(ka, nil))
        timer.advance(180)
        timer.advance(50)
        session.documentWillChange()
        document.pendingLeft = nil
        document.pendingRight = nil
        session.documentDidChange()
        await session.waitForConversion()
        #expect(await converter.requests.map(\.left) == ["左右"])
        #expect(await converter.requests.map(\.right) == [""])
    }

    @Test func outOfOrderNotificationsOfSeveralMovesKeepTheReadingAndUndo() async {
        for earlyCommit in [false, true] {
            let document = Document()
            document.left = "ABCDEF"
            document.right = "XYZ"
            document.pendingLeft = document.left
            document.pendingRight = document.right
            let timer = ManualTimer()
            let converter = Converter()
            let session = KeyboardSession(document: document, converter: converter, timer: timer)
            session.beginTrackpad()
            for _ in 0..<3 { session.moveCursor(by: -1) }
            session.endTrackpad()
            session.press(.flick(ka, nil))
            if earlyCommit {
                session.press(.commit)
            } else {
                timer.advance(180)
                timer.advance(50)
                await session.waitForConversion()
            }
            for (left, right) in [("ABCDE", "FXYZ"), ("ABCD", "EFXYZ"), ("ABCDE", "FXYZ")] {
                session.documentWillChange()
                document.pendingLeft = left
                document.pendingRight = right
                session.documentDidChange()
                #expect(!session.canUndo)
            }
            session.documentWillChange()
            document.pendingLeft = nil
            document.pendingRight = nil
            session.documentDidChange()
            if earlyCommit {
                #expect(session.canUndo)
                session.press(.modify(nil))
            } else {
                await session.waitForConversion()
                #expect(await converter.requests.map(\.left) == ["", "ABC"])
                #expect(await converter.requests.map(\.right) == ["", "DEFXYZ"])
            }
            #expect(session.reading == "か")
            #expect(document.left == "ABC")
        }
    }

    @Test func identicalAdjacentCharactersDoNotDisguiseAnOldCursorPosition() async {
        let document = Document()
        document.left = "かかか"
        document.right = "かか"
        document.pendingLeft = document.left
        document.pendingRight = document.right
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        session.beginTrackpad()
        session.moveCursor(by: -1)
        session.endTrackpad()
        session.press(.flick(ka, nil))
        session.press(.convert)
        await session.waitForConversion()
        #expect(await converter.requests.isEmpty)
        session.documentWillChange()
        document.pendingLeft = nil
        document.pendingRight = nil
        session.documentDidChange()
        await session.waitForConversion()
        #expect(await converter.requests.map(\.left) == ["かか"])
        #expect(await converter.requests.map(\.right) == ["かかか"])
    }

    @Test func twoVerticalMovesUseTheProjectedColumnDuringProxyLag() {
        let document = Document()
        document.left = "東京\n大\n神"
        document.right = "戸市"
        document.pendingLeft = document.left
        document.pendingRight = document.right
        let session = KeyboardSession(document: document)
        session.beginTrackpad()
        let anchor = session.dragTrackpad(from: .zero, to: CGPoint(x: -5, y: -78))
        #expect(anchor == CGPoint(x: 0, y: -72))
        session.endTrackpad()
        #expect(document.left == "東")
        #expect(document.right == "京\n大\n神戸市")
    }

    @Test func switchingLayoutsKeepsTheDocumentAndCorrections() async {
        for alphabet in AlphabetLayout.allCases {
            let converter = Converter()
            let document = Document()
            let session = KeyboardSession(document: document, converter: converter)
            session.setAlphabetLayout(alphabet)
            await convertKana(session)
            session.press(.select("香奈"))
            session.press(.layout(.alphabet))
            #expect(session.layout == .alphabet)
            #expect(!session.canUndo)
            #expect(document.marked.isEmpty)
            session.press(.literal("iOS"))
            session.press(.layout(.numbers))
            session.press(.literal("17"))
            session.press(.layout(.kana))
            #expect(document.left == "左香奈iOS17")
            await convertKana(session)
            let last = await converter.requests.last
            #expect(last?.left == "左香奈iOS17")
            #expect(last?.right == "右")
            #expect(last?.corrections.last?.surface == "香奈")
            #expect(session.personal.conversionCount == 1)
        }
    }

    @Test func theVisibleKeysEnterKanaNumbersFacesAndBothAlphabets() throws {
        let document = Document()
        let session = KeyboardSession(document: document)
        func tap(_ x: Double, _ y: Double, _ direction: FlickDirection? = nil, shifted: Bool = false) throws {
            let point = CGPoint(x: x, y: y)
            let matches = session.page.keys.filter { $0.bounds.contains(point) }
            try #require(matches.count == 1)
            session.press(matches[0].cap, flick: direction, shifted: shifted)
        }
        try tap(3, 0.5)
        try tap(3, 0.5)
        try tap(5, 0.5)
        try tap(1, 2.5, .left)
        #expect(document.marked == "ああが")
        try tap(9, 3.5)
        #expect(document.left == "左ああが")
        try tap(1, 2.5)
        #expect(document.marked == "ああが")
        try tap(1, 1.5)
        #expect(document.left == "左ああが(^_^)")
        try tap(1, 0.5, .right)
        #expect(session.page == .numbers)
        try tap(1, 0.5)
        #expect(session.page == .kana)
        try tap(1, 0.5)
        #expect(session.page == .qwerty)
        try tap(0.5, 0.5, shifted: true)
        try tap(2.5, 0.5)
        try tap(7.7, 3.5, .top)
        try tap(0.5, 3.5)
        #expect(session.page == .numbers)
        try tap(5, 0.5, .left)
        try tap(3, 0.5)
        try tap(5, 3.5)
        try tap(5, 3.5)
        try tap(9, 0.5)
        try tap(7, 3.5, .right)
        try tap(1, 0.5)
        #expect(session.page == .kana)
        session.setAlphabetLayout(.twelveKey)
        try tap(1, 0.5)
        #expect(session.page == .twelveKey)
        try tap(5, 0.5, .top, shifted: true)
        try tap(7, 2.5, .right)
        try tap(9, 1.5)
        try tap(9, 2.5)
        #expect(document.left == "左ああが(^_^)Qe@¥10/Cz \n")
        try tap(1, 0.5, .right)
        #expect(session.page == .numbers)
        try tap(1, 0.5)
        #expect(session.page == .kana)
        try tap(5, 3.5)
        try tap(7, 3.5, .top)
        #expect(document.left.hasSuffix("わ？"))
    }

    @Test func eachKeyboardPageHasDistinctKeysAndAllCharacters() {
        let document = Document()
        let session = KeyboardSession(document: document)
        for (mode, style) in [(KeyboardLayout.kana, AlphabetLayout.qwerty), (.numbers, .qwerty),
                              (.alphabet, .qwerty), (.alphabet, .twelveKey)] {
            session.setAlphabetLayout(style)
            session.press(.layout(mode))
            var letters = Set<Character>()
            var globeCount = 0
            for (index, slot) in session.page.keys.enumerated() {
                #expect(slot.bounds.minX >= 0 && slot.bounds.maxX <= 10.0001)
                #expect(slot.bounds.minY >= 0 && slot.bounds.maxY <= 4)
                for other in session.page.keys.prefix(index) {
                    let overlap = slot.bounds.intersection(other.bounds)
                    #expect(overlap.isNull || overlap.width * overlap.height < 0.0001)
                }
                if case .globe = slot.cap { globeCount += 1 }
                if case let .literal(key) = slot.cap {
                    letters.formUnion(key.center + key.alternatives)
                }
            }
            #expect(globeCount == 1)
            if mode == .alphabet { #expect(Set("abcdefghijklmnopqrstuvwxyz").isSubset(of: letters)) }
            if mode == .numbers { #expect(Set("0123456789.¥/%+×").isSubset(of: letters)) }
        }
    }

    @Test func alphabetLayoutSurvivesRestartAndOlderBackupsStillOpen() async throws {
        let storage = MemoryStorage()
        let session = KeyboardSession(document: Document())
        try await session.openStorage(shared: nil, local: storage)
        session.setAlphabetLayout(.twelveKey)
        try await session.flush()
        let next = KeyboardSession(document: Document())
        try await next.openStorage(shared: nil, local: storage)
        #expect(next.personal.alphabetLayout == .twelveKey)
        let bytes = try await next.backup()
        var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        fields.removeValue(forKey: "alphabetLayout")
        try await next.restore(JSONSerialization.data(withJSONObject: fields))
        #expect(next.personal.alphabetLayout == nil)
        fields["alphabetLayout"] = -1
        await #expect(throws: (any Error).self) {
            try await next.restore(JSONSerialization.data(withJSONObject: fields))
        }
    }
}

actor EmojiConverter: KeyboardConverter {
    func primary(_ reading: String) -> [String] { ["🍣", "かな"] }

    func refine(_ request: ConversionRequest) async throws -> Inference {
        Inference(text: "候補👩🏽‍💻", promptTokens: 1, generatedTokens: 2,
                  forward: .zero, prefill: .zero, cachedBytes: 0)
    }
}

extension KeyboardSessionTests {
    @Test func realDelayFiresOnceAfterTheLastStroke() async throws {
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter)
        session.setDelay(milliseconds: 100)
        var stages: [ConversionStage] = []
        var first: ContinuousClock.Instant?
        session.onChange = { [weak session] in
            if let session {
                stages.append(session.stage)
                if first == nil { first = .now }
            }
        }
        for interrupt in [false, true] {
            first = nil
            session.press(.flick(ka, nil))
            if interrupt {
                session.setConversionEnabled(false)
                try await Task.sleep(for: .milliseconds(100))
                #expect(first == nil)
                #expect(document.marked == "か")
                session.setConversionEnabled(true)
            }
            let last = ContinuousClock.now
            session.press(.flick(na, nil))
            let end = last.advanced(by: .seconds(3))
            while session.stage != .refined && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(10))
            }
            let observed = try #require(first)
            #expect(last.duration(to: observed) >= .milliseconds(100))
            #expect(document.marked == "仮名")
            session.press(.commit)
        }
        #expect(stages == [.refining, .refined, .refining, .refined])
        #expect(await converter.requests.map(\.reading) == ["かな", "かな"])
    }

    @Test func changingDelayRestartsWaitAndPreservesSelection() async {
        let timer = ManualTimer()
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        timer.advance(90)
        session.setDelay(milliseconds: 999)
        timer.advance(349)
        #expect(session.stage == .input)
        #expect(session.personal.delayMilliseconds == 350)
        timer.advance(1)
        await session.waitForConversion()
        session.press(.select("香奈"))
        session.setDelay(milliseconds: 0)
        timer.advance(100)
        await session.waitForConversion()
        #expect(session.personal.delayMilliseconds == 100)
        #expect(document.marked == "香奈")
        #expect(await converter.requests.count == 1)
    }

    @Test func cancelledResultCannotOverwriteANewerRequestWithTheSameReading() async {
        let converter = Converter()
        let timer = ManualTimer()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        await converter.duringNextRefinement {
            session.press(.flick(na, nil))
            session.press(.delete)
        }
        timer.advance(180)
        await session.waitForConversion()
        #expect(session.stage == .input)
        #expect(document.marked == "か")
        timer.advance(180)
        await session.waitForConversion()
        #expect(session.stage == .refined)
        #expect(await converter.requests.map(\.reading) == ["か", "か"])
    }

    @Test(arguments: [true, false])
    func pressingPrimaryPreservesItsPositionUntilRelease(select: Bool) async {
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement(cancels: false) { session.beginCandidatePress("香奈") }
        await convertKana(session)
        #expect(session.candidates.first == "加奈")
        #expect(document.marked == "加奈")
        if select {
            session.press(.select("香奈"))
            #expect(document.marked == "香奈")
            #expect(session.stage == .primary)
        } else {
            session.cancelCandidatePress()
            #expect(document.marked == "仮名")
            #expect(session.stage == .refined)
        }
        session.press(.commit)
        #expect(document.left == (select ? "左香奈" : "左仮名"))
        #expect(session.personal.corrections.count == (select ? 1 : 0))
    }

    @Test func heldResultIsDiscardedAfterTheNextStroke() async {
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement(cancels: false) { session.beginCandidatePress("仮名") }
        await convertKana(session)
        session.press(.flick(wa, nil))
        session.cancelCandidatePress()
        #expect(session.stage == .input)
        #expect(document.marked == "かなわ")
    }

    @Test func typingRestartsTheDelayAndDisplaysBothStages() async throws {
        let timer = ManualTimer()
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        var updates = [String]()
        session.onChange = { [weak session] in
            if let session { updates.append(session.stage.rawValue + document.marked) }
        }
        session.press(.flick(ka, nil))
        timer.advance(179)
        session.press(.flick(na, nil))
        timer.advance(179)
        #expect(session.stage.rawValue == "入力中")
        #expect(document.marked == "かな")
        #expect(await converter.requests.isEmpty)
        timer.advance(1)
        await session.waitForConversion()
        #expect(updates == ["文脈…加奈", "文脈仮名"])
        #expect(session.reading == "かな")
        #expect(document.marked == "仮名")
        session.press(.delete)
        #expect(document.marked == "か")
        #expect(session.stage == .input)
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.reading) == ["かな", "か"])
    }

    @Test(arguments: [100, 350])
    func delaySurvivesRestoreAndControlsNextConversion(milliseconds: Int) async throws {
        let source = KeyboardSession(document: Document())
        source.setDelay(milliseconds: milliseconds)
        let timer = ManualTimer()
        let session = KeyboardSession(document: Document(), converter: Converter(), timer: timer)
        try await session.restore(source.backup())
        session.press(.flick(ka, nil))
        timer.advance(milliseconds - 1)
        #expect(session.stage == .input)
        timer.advance(1)
        await session.waitForConversion()
        #expect(session.stage == .refined)
    }

    @Test func startupAcceptsKeysAndDefersConversion() async {
        let timer = ManualTimer()
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.setConversionEnabled(false)
        session.press(.flick(ka, nil))
        timer.advance(351)
        session.press(.convert)
        await session.waitForConversion()
        #expect(document.marked == "か")
        #expect(await converter.requests.isEmpty)
        session.setConversionEnabled(true)
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "仮名")
        #expect(await converter.requests.count == 1)
    }

    @Test func failedRestoreResumesTheInterruptedDelay() async {
        let timer = ManualTimer()
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        timer.advance(160)
        await #expect(throws: (any Error).self) { try await session.restore(Data("{}".utf8)) }
        timer.advance(179)
        #expect(document.marked == "か")
        timer.advance(1)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.reading) == ["か"])
        #expect(document.marked == "仮名")
    }

    @Test func newStrokeDuringRefinementCancelsAndKeepsReading() async {
        let timer = ManualTimer()
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        await converter.duringNextRefinement { session.press(.flick(na, nil)) }
        session.press(.flick(ka, nil))
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "かな")
        #expect(session.candidates.isEmpty)
        #expect(session.stage == .input)
        timer.advance(179)
        #expect(document.marked == "かな")
        timer.advance(1)
        await session.waitForConversion()
        #expect(document.marked == "仮名")
        #expect(await converter.requests.map(\.reading) == ["か", "かな"])
    }

    @Test func changingDocumentOrDetachingStopsThePendingDelay() async {
        let timer = ManualTimer()
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        session.documentWillChange()
        document.left = "別"
        document.mark("入力欄")
        session.documentDidChange()
        timer.advance(181)
        await session.waitForConversion()
        #expect(document.marked == "入力欄")
        session.press(.flick(na, nil))
        session.detach()
        timer.advance(181)
        await session.waitForConversion()
        #expect(await converter.requests.isEmpty)
    }

    @Test func explicitBoundaryBypassesTheDelayOnlyOnce() async {
        let timer = ManualTimer()
        let converter = Converter()
        let session = KeyboardSession(document: Document(), converter: converter, timer: timer)
        session.press(.flick(ka, nil))
        session.press(.flick(FlickKey.japanese[2][1], .right))
        await session.waitForConversion()
        #expect(await converter.requests.last?.reading == "か」")
        timer.advance(200)
        await session.waitForConversion()
        #expect(await converter.requests.count == 1)
    }

    @Test func punctuationCommitsTheVisibleTextAndFeedsTheNextContext() async {
        let key = FlickKey.japanese[3][1]
        let cases: [(FlickDirection?, String)] = [(nil, "、"), (.left, "。"), (.top, "？"), (.right, "！")]
        for (direction, symbol) in cases {
            let document = Document()
            let timer = ManualTimer()
            let converter = Converter()
            let session = KeyboardSession(document: document, converter: converter, timer: timer)
            session.press(.flick(key, direction))
            session.press(.flick(ka, nil))
            session.press(.flick(key, direction))
            timer.advance(200)
            #expect(await converter.requests.isEmpty)
            #expect(document.text == "左" + symbol + "か" + symbol + "右")
            #expect(session.reading.isEmpty)
            await convertKana(session)
            session.press(.flick(key, direction))
            #expect(document.marked.isEmpty)
            #expect(document.left.hasSuffix("仮名" + symbol))
            await convertKana(session)
            session.press(.select("香奈"))
            session.press(.flick(key, direction))
            #expect(session.personal.corrections.last?.surface == "香奈")
            await convertKana(session)
            let requests = await converter.requests
            #expect(requests.map(\.left) == ["左\(symbol)か\(symbol)", "左\(symbol)か\(symbol)仮名\(symbol)",
                                             "左\(symbol)か\(symbol)仮名\(symbol)香奈\(symbol)"])
            #expect(requests.last?.right == "右")
        }
    }

    @Test func punctuationDuringRefinementCommitsPrimaryOnlyOnce() async {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement { session.press(.flick(FlickKey.japanese[3][1], .left)) }
        await convertKana(session)
        #expect(document.marked.isEmpty)
        #expect(document.text == "左加奈。右")
        #expect(session.personal.unigrams == ["加奈": 1])
        #expect(session.stage == .input)
    }

    @Test func emojiNeedsAnExplicitChoiceAtEitherStage() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: EmojiConverter())
        try session.register(reading: "かな", surface: "1️⃣")
        var shown = [String]()
        session.onChange = { shown.append(document.marked) }
        await convertKana(session)
        #expect(shown == ["かな", "かな"])
        #expect(session.candidates.contains("候補👩🏽‍💻"))
        #expect(session.candidates.contains("🍣"))
        #expect(session.candidates.contains("1️⃣"))
        session.press(.select("🍣"))
        session.press(.commit)
        #expect(document.text == "左🍣右")
    }
}
