import Foundation
import KanaKanjiConverterModule
import Testing
@testable import AzooKeyCore

extension KeyboardSessionTests {
    @Test func restoredRulesApplyToPrimaryAndRefinedCandidates() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        let bytes = try await session.backup()
        var values = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        values["pinned"] = ["かな": "佳奈"]
        values["blocked"] = ["かな": ["加奈", "仮名"]]
        try await session.restore(JSONSerialization.data(withJSONObject: values))
        var updates: [String] = []
        session.onChange = { [weak session] in
            guard let session else { return }
            updates.append(document.marked)
            #expect(session.candidates.first == "佳奈")
            #expect(!session.candidates.contains("仮名"))
            #expect(!session.candidates.contains("加奈"))
        }
        await convertKana(session)
        #expect(updates == ["佳奈", "佳奈"])
        session.press(.commit)
        #expect(document.left == "左佳奈")
        #expect(session.personal.corrections.isEmpty)
    }

    @Test func fixedCandidateSurvivesEachStageAndReturnsToNaturalOrderWhenReleased() async throws {
        let converter = Converter()
        let document = Document()
        let timer = ManualTimer()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        try session.register(reading: "かな", surface: "佳奈")
        await convertKana(session)
        session.beginCandidatePress("佳奈")
        try session.apply(.pin, to: "佳奈", for: "かな")
        #expect(document.marked == "佳奈")
        #expect(session.candidates.first == "佳奈")
        #expect(session.candidates.filter { $0 == "佳奈" }.count == 1)
        #expect(session.personal.pinned["かな"] == "佳奈")
        session.press(.commit)
        #expect(document.left == "左佳奈")
        try session.unregister(reading: "かな", surface: "佳奈")

        session.press(.flick(ka, nil))
        session.press(.flick(na, nil))
        var displays: [String] = []
        session.onChange = { displays.append(document.marked) }
        timer.advance(180)
        await session.waitForConversion()
        #expect(displays == ["佳奈", "佳奈"])
        #expect(session.candidates.first == "佳奈")
        try session.apply(.pin, to: "香奈", for: "かな")
        #expect(document.marked == "香奈")
        #expect(session.candidates.first == "香奈")
        #expect(!session.candidates.contains("佳奈"))
        try session.apply(.unpin, to: "香奈", for: "かな")
        #expect(session.personal.pinned["かな"] == nil)
        #expect(session.candidates.first == "仮名")
        #expect(document.marked == "仮名")
    }

    @Test func ruleAppliesToHeldResultAndLaterInputForThisReadingOnly() async throws {
        let converter = Converter()
        let timer = ManualTimer()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        await converter.duringNextRefinement(cancels: false) { session.beginCandidatePress("仮名") }
        await convertKana(session)
        #expect(document.marked == "加奈")
        try session.apply(.block, to: "仮名", for: "かな")
        session.cancelCandidatePress()
        #expect(!session.candidates.contains("仮名"))
        #expect(document.marked == session.candidates.first)
        session.press(.commit)
        #expect(!document.left.hasSuffix("仮名"))

        session.press(.flick(ka, nil))
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "仮名")
        session.press(.flick(na, nil))
        timer.advance(180)
        await session.waitForConversion()
        #expect(!session.candidates.contains("仮名"))
        #expect(document.marked != "仮名")
        try session.unblock("仮名", for: "かな")
        session.press(.convert)
        await session.waitForConversion()
        #expect(document.marked == "仮名")
        #expect(session.personal.blocked["かな"] == nil)
    }

    @Test(arguments: [true, false])
    func blockingAnotherWordKeepsTheRefinedResult(held: Bool) async throws {
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement(cancels: false) {
            session.beginCandidatePress("香奈")
            if !held {
                do { try session.apply(.block, to: "香奈", for: "かな") }
                catch { Issue.record(error) }
            }
        }
        await convertKana(session)
        if held { try session.apply(.block, to: "香奈", for: "かな") }
        #expect(session.stage == .refined)
        #expect(document.marked == "仮名")
        #expect(!session.candidates.contains("香奈"))
    }

    @Test func deletingACorrectionRepeatsTheRequestWithoutIt() async throws {
        let converter = Converter()
        let timer = ManualTimer()
        let session = KeyboardSession(document: Document(), converter: converter, timer: timer)
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        await convertKana(session)
        #expect(await converter.requests.last?.corrections.count == 1)
        try session.apply(.forget, to: "香奈", for: "かな")
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.last?.corrections.isEmpty == true)
        #expect(session.stage == .refined)
    }

    @Test func blockingASelectionDoesNotReactivateADeletedCorrection() async throws {
        let converter = Converter()
        let timer = ManualTimer()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        await convertKana(session)
        session.press(.select("香奈"))
        session.press(.commit)
        await convertKana(session)
        session.press(.select("加奈"))
        try session.apply(.forget, to: "香奈", for: "かな")
        #expect(document.marked == "加奈")
        try session.apply(.block, to: "加奈", for: "かな")
        #expect(document.marked == "かな")
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.last?.corrections.isEmpty == true)
        #expect(session.stage == .refined)
        #expect(document.marked == "仮名")
        #expect(!session.candidates.contains("加奈"))
    }

    @Test func blockingSelectedAndFixedWordsChangesThePendingCommitImmediately() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        await convertKana(session)
        try session.apply(.pin, to: "香奈", for: "かな")
        session.press(.select("加奈"))
        try session.apply(.block, to: "加奈", for: "かな")
        #expect(document.marked == "香奈")
        #expect(!session.candidates.contains("加奈"))
        try session.apply(.block, to: "香奈", for: "かな")
        #expect(session.personal.pinned["かな"] == nil)
        #expect(session.candidates.first == "仮名")
        #expect(!session.candidates.contains("香奈"))
        #expect(document.marked == "仮名")
        session.press(.flick(FlickKey.japanese[3][1], .left))
        #expect(document.left == "左仮名。")
        session.press(.modify(nil))
        #expect(document.marked == "かな")
        #expect(session.personal.blocked["かな"] == ["加奈", "香奈"])
        #expect(session.personal.unigrams.isEmpty)
    }

    @Test func emojiStillRequiresAnExplicitSelectionWithRules() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: EmojiConverter())
        await convertKana(session)
        for text in ["🍣", "候補👩🏽‍💻"] {
            #expect(throws: (any Error).self) { try session.apply(.pin, to: text, for: "かな") }
        }
        #expect(session.personal.pinned.isEmpty)
        #expect(document.marked == "かな")
        session.press(.select("🍣"))
        #expect(document.marked == "🍣")
        try session.apply(.block, to: "🍣", for: "かな")
        #expect(!session.candidates.contains("🍣"))
        #expect(document.marked == "かな")
        session.press(.commit)
        #expect(document.left == "左かな")
    }

    @Test func staleMenuAndInvalidProfileLeaveTheCurrentInputAlone() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        await convertKana(session)
        session.beginCandidatePress("香奈")
        session.press(.flick(ka, nil))
        session.press(.convert)
        await session.waitForConversion()
        let before = session.personal
        for action: KeyboardSession.CandidateAction in [.pin, .unpin, .block, .forget] {
            #expect(throws: (any Error).self) { try session.apply(action, to: "香奈", for: "かな") }
            #expect(throws: (any Error).self) { try session.apply(action, to: "別の候補", for: "かなか") }
        }
        for value in ["\u{EE01}", " \n ", "  ", String(repeating: "あ", count: 43)] {
            #expect(throws: (any Error).self) { try session.setProfile(.init(preference: value)) }
        }
        #expect(session.personal == before)
        #expect(session.reading == "かなか")
        #expect(document.marked == "仮名")
    }

    @Test func profileChangesInterruptOlderWorkAndReachTheVeryNextRequest() async throws {
        let timer = ManualTimer()
        let converter = Converter()
        let document = Document()
        let session = KeyboardSession(document: document, converter: converter, timer: timer)
        let profile = PersonalProfile(profile: "言語学", topic: "日本語", style: "敬体", preference: "かな表記")
        await converter.duringNextRefinement {
            do { try session.setProfile(profile) } catch { Issue.record(error) }
        }
        await convertKana(session)
        timer.advance(180)
        await session.waitForConversion()
        #expect(await converter.requests.map(\.profile) == [.init(), profile])
        #expect(document.marked == "仮名")
        try session.setProfile(.init())
        session.press(.convert)
        await session.waitForConversion()
        #expect(await converter.requests.last?.profile == PersonalProfile())
    }

    @Test(arguments: [true, false])
    func controlsSurviveRestartAndJSONTransfer(shared: Bool) async throws {
        let group = MemoryStorage(denied: !shared)
        let local = MemoryStorage()
        let original = KeyboardSession(document: Document(), converter: Converter())
        try await original.openStorage(shared: group, local: local)
        let profile = PersonalProfile(profile: "音声学", topic: "国語", style: "ですます", preference: "ひらがな")
        try original.setProfile(profile)
        await convertKana(original)
        try original.apply(.pin, to: "香奈", for: "かな")
        try original.apply(.block, to: "仮名", for: "かな")
        original.press(.commit)
        try await original.flush()
        let bytes = try await original.backup()
        #expect(group.probes == 1)
        #expect(local.probes == (shared ? 0 : 1))
        #expect((shared ? group : local).read() != nil)
        #expect((shared ? local : group).read() == nil)

        let converter = Converter()
        let restarted = KeyboardSession(document: Document(), converter: converter)
        try await restarted.openStorage(shared: group, local: local)
        let imported = KeyboardSession(document: Document(), converter: converter)
        try await imported.openStorage(shared: nil, local: MemoryStorage())
        try await imported.restore(bytes)
        for session in [restarted, imported] {
            #expect(session.personal == original.personal)
            await convertKana(session)
            #expect(session.candidates.first == "香奈")
            #expect(!session.candidates.contains("仮名"))
            #expect(await converter.requests.last?.profile == profile)
        }
    }

    @Test func forgettingOneWordKeepsOtherChoicesAndDictionaryEntries() async throws {
        let converter = Converter()
        let session = KeyboardSession(document: Document(), converter: converter)
        try session.register(reading: "かな", surface: "佳奈")
        for text in ["佳奈", "香奈", "佳奈"] {
            await convertKana(session)
            session.press(.select(text))
            session.press(.commit)
        }
        session.press(.flick(ka, nil))
        session.press(.convert)
        await session.waitForConversion()
        session.press(.select("香奈"))
        session.press(.commit)
        await convertKana(session)
        try session.apply(.pin, to: "佳奈", for: "かな")
        try session.apply(.forget, to: "香奈", for: "かな")
        let expected = [Correction(reading: "かな", surface: "佳奈"),
                        Correction(reading: "かな", surface: "佳奈"),
                        Correction(reading: "か", surface: "香奈")]
        #expect(session.personal.corrections == expected)
        #expect(session.personal.unigrams == ["佳奈": 2])
        #expect(session.personal.conversionCount == 4)
        #expect(session.personal.dictionary == ["かな": ["佳奈"]])
        #expect(session.personal.pinned == ["かな": "佳奈"])
        session.press(.convert)
        await session.waitForConversion()
        #expect(await converter.requests.last?.corrections == expected)
        let copy = KeyboardSession(document: Document())
        try await copy.restore(session.backup())
        #expect(copy.personal == session.personal)
    }

    @Test func forgettingAnEntryCannotBeReversedByUndoInAnotherDocument() async throws {
        let store = PersonalStore()
        let first = KeyboardSession(document: Document(), converter: Converter(), store: store)
        await convertKana(first)
        first.press(.select("香奈"))
        first.press(.commit)
        await convertKana(first)
        first.press(.select("加奈"))
        first.press(.commit)
        let second = KeyboardSession(document: Document(), converter: Converter(), store: store)
        await convertKana(second)
        try second.apply(.forget, to: "香奈", for: "かな")
        first.press(.modify(nil))
        #expect(first.personal.conversionCount == 1)
        #expect(first.personal.unigrams.isEmpty)
        #expect(first.personal.corrections.isEmpty)
        let next = KeyboardSession(document: Document())
        try await next.restore(first.backup())
        #expect(next.personal == second.personal)
    }

    @Test(arguments: ["語0", "語320", "香奈"])
    func forgettingDuringUndoRestoresOnlyUndeletedStatistics(removed: String) async throws {
        let store = PersonalStore()
        let first = KeyboardSession(document: Document(), converter: Converter(), store: store)
        let second = KeyboardSession(document: Document(), converter: Converter(), store: store)
        let bytes = try await first.backup()
        var data = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        data["conversionCount"] = 512
        let words = (0..<512).map { "語" + String($0) }
        data["unigrams"] = Dictionary(uniqueKeysWithValues: words.map { ($0, 1) })
        data["entries"] = words
        data["corrections"] = [["reading": "かな", "surface": "語0"]]
        try await first.restore(JSONSerialization.data(withJSONObject: data))
        try second.register(reading: "かな", surface: removed)
        await convertKana(first)
        first.press(.select("香奈"))
        first.press(.commit)
        #expect(first.personal.unigrams["語0"] == nil)
        await convertKana(second)
        try second.apply(.forget, to: removed, for: "かな")
        first.press(.modify(nil))
        #expect(first.reading == "かな")
        #expect(first.personal.conversionCount == 512)
        #expect(first.personal.unigrams["香奈"] == nil)
        #expect(first.personal.unigrams["語0"] == (removed == "語0" ? nil : 1))
        #expect(first.personal.unigrams["語320"] == (removed == "語320" ? nil : 1))
        #expect(first.personal.corrections.map(\.surface) == (removed == "語0" ? [] : ["語0"]))
        let next = KeyboardSession(document: Document())
        try await next.restore(first.backup())
        #expect(next.personal == first.personal)
    }

    @Test func forgettingAWordKeepsEvictionOrderWhenStatisticsAreFull() async throws {
        let session = KeyboardSession(document: Document(), converter: Converter())
        func add(_ n: Int) async throws {
            let surface = "語" + String(n)
            try session.register(reading: "かな", surface: surface)
            await convertKana(session)
            session.press(.select(surface))
            session.press(.commit)
            try session.unregister(reading: "かな", surface: surface)
        }
        for n in 0...513 { try await add(n) }
        try session.register(reading: "かな", surface: "語320")
        await convertKana(session)
        try session.apply(.forget, to: "語320", for: "かな")
        let next = KeyboardSession(document: Document())
        try await next.restore(session.backup())
        #expect(next.personal.unigrams.count == 511)
        #expect(next.personal.unigrams["語320"] == nil)
        #expect(next.personal.unigrams["語2"] == 1)
        session.press(.delete)
        session.press(.delete)
        try await add(514)
        try await add(515)
        #expect(session.personal.unigrams.count == 512)
        #expect(session.personal.unigrams["語2"] == nil)
        #expect(session.personal.unigrams["語3"] == 1)
        #expect(session.personal.unigrams["語513"] == 1)
        try await next.restore(session.backup())
        #expect(next.personal == session.personal)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: ".assets/Q5_K_M.gguf")))
    func rejectingRealFlickCorrectionAlsoClearsTheHighlightOnLaterInput() async throws {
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
        let sa = FlickKey.japanese[0][2]
        session.press(.flick(sa, .left))
        session.press(.flick(sa, .left))
        session.press(.flick(FlickKey.japanese[3][0], .top))
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "写真")
        #expect(session.readingHighlight != nil)
        try session.apply(.block, to: "写真", for: "ししん")
        #expect(document.marked != "写真")
        #expect(session.readingHighlight == nil)
        session.press(.delete)
        session.press(.flick(FlickKey.japanese[3][0], .top))
        timer.advance(180)
        await session.waitForConversion()
        #expect(!session.candidates.contains("写真"))
        #expect(session.readingHighlight == nil)
        #expect(document.marked == session.candidates.first)
        #expect(session.reading == "ししん")
    }

    @Test func rulesStayWithinTheBackupLimitsAndDoNotPartiallyApply() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        let bytes = try await session.backup()
        var values = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        values["pinned"] = Dictionary(uniqueKeysWithValues: (0..<256).map { ("よみ" + String($0), "語") })
        values["blocked"] = ["かな": (0..<8).map { "別" + String($0) }]
        try await session.restore(JSONSerialization.data(withJSONObject: values))
        await convertKana(session)
        let before = session.personal
        #expect(throws: (any Error).self) { try session.apply(.pin, to: "仮名", for: "かな") }
        #expect(throws: (any Error).self) { try session.apply(.block, to: "仮名", for: "かな") }
        #expect(session.personal == before)
        #expect(document.marked == "仮名")
        try session.unblock("別0", for: "かな")
        try session.apply(.block, to: "仮名", for: "かな")
        #expect(session.candidates.first != "仮名")
        let other = KeyboardSession(document: Document())
        try await other.restore(session.backup())
        #expect(other.personal == session.personal)
    }

    @Test func rejectingTheLastCandidateDoesNotCommitItOrInsertEmoji() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        await convertKana(session)
        for text in ["かな", "仮名", "加奈", "香奈"] {
            try session.apply(.block, to: text, for: "かな")
        }
        #expect(session.candidates.isEmpty)
        #expect(document.marked == "かな")
        #expect(session.reading == "かな")
        #expect(document.left == "左")
        session.press(.convert)
        await session.waitForConversion()
        #expect(session.candidates.isEmpty)
        #expect(document.marked == "かな")
        try session.unblock("香奈", for: "かな")
        session.press(.convert)
        await session.waitForConversion()
        #expect(document.marked == "香奈")
    }

    @Test func failedWriteCanBeRetriedWithoutLosingControls() async throws {
        let local = MemoryStorage()
        let session = KeyboardSession(document: Document(), converter: Converter())
        try await session.openStorage(shared: nil, local: local)
        local.allowWrites(false)
        await convertKana(session)
        try session.apply(.block, to: "仮名", for: "かな")
        try session.apply(.pin, to: "香奈", for: "かな")
        try session.setProfile(.init(topic: "人名"))
        await #expect(throws: (any Error).self) { try await session.flush() }
        #expect(session.saveFailed)
        local.allowWrites(true)
        try await session.flush()
        #expect(!session.saveFailed)
        let next = KeyboardSession(document: Document(), converter: Converter())
        try await next.openStorage(shared: nil, local: local)
        #expect(next.personal == session.personal)
        await convertKana(next)
        #expect(next.candidates.first == "香奈")
        #expect(!next.candidates.contains("仮名"))
    }

    @Test func changesFromASecondKeyboardInvalidateTheHeldInference() async throws {
        let store = PersonalStore()
        let converter = Converter()
        let timer = ManualTimer()
        let document = Document()
        let first = KeyboardSession(document: document, converter: converter, store: store, timer: timer)
        let other = KeyboardSession(document: Document(), store: store)
        await converter.duringNextRefinement(cancels: false) { first.beginCandidatePress("仮名") }
        await convertKana(first)
        let profile = PersonalProfile(topic: "趣味")
        try other.setProfile(profile)
        first.cancelCandidatePress()
        #expect(document.marked != "仮名")
        timer.advance(180)
        await first.waitForConversion()
        #expect(await converter.requests.last?.profile == profile)
        #expect(document.marked == "仮名")
    }

    @Test func releasingARuleDoesNotChangeTheContentsOfAnotherField() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        await convertKana(session)
        try session.apply(.block, to: "仮名", for: "かな")
        document.identifier = UUID()
        document.marked = "別の入力欄"
        try session.unblock("仮名", for: "かな")
        #expect(document.marked == "別の入力欄")
        #expect(session.reading.isEmpty)
    }

    @Test func emojiCanStillBeChosenByHandWhenTheReadingIsRejected() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: EmojiConverter())
        await convertKana(session)
        try session.apply(.block, to: "かな", for: "かな")
        #expect(document.marked == "かな")
        #expect(!session.candidates.contains("かな"))
        #expect(session.selectedCandidate == nil)
        #expect(session.candidates.contains("🍣"))
        session.press(.select("🍣"))
        #expect(document.marked == "🍣")
        session.press(.commit)
        #expect(document.left == "左🍣")
    }

    @Test func legacyEmojiSettingsSurviveRestoreWithoutAutomaticSelection() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        try session.setProfile(.init(topic: "料理"))
        let bytes = try await session.backup()
        var values = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        values["pinned"] = ["かな": "🍣"]
        try await session.restore(JSONSerialization.data(withJSONObject: values))
        await convertKana(session)
        #expect(session.personal.profile.topic == "料理")
        #expect(session.candidates.first == "仮名")
        #expect(document.marked == "仮名")
        #expect(session.candidates.contains("🍣"))
        let copy = KeyboardSession(document: Document())
        try await copy.restore(session.backup())
        #expect(copy.personal.pinned == ["かな": "🍣"])
        #expect(copy.personal == session.personal)
        session.press(.select("🍣"))
        #expect(document.marked == "🍣")
        try session.apply(.unpin, to: "🍣", for: "かな")
        #expect(session.personal.pinned.isEmpty)
        #expect(!session.candidates.contains("🍣"))
    }

    @Test(arguments: [true, false])
    func lateInferenceDoesNotReplaceTextAfterCursorMovement(held: Bool) async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        let move: @MainActor @Sendable () -> Void = {
            document.left = "移動先"
            document.marked = "ほかの文章"
        }
        await converter.duringNextRefinement(cancels: false) {
            if held { session.beginCandidatePress("加奈") }
            else { move() }
        }
        await convertKana(session)
        if held {
            move()
            session.cancelCandidatePress()
        }
        #expect(session.reading.isEmpty)
        #expect(document.marked == "ほかの文章")
    }

    @Test func releasingAHeldInferenceDoesNotReplaceTextInAnotherField() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await converter.duringNextRefinement(cancels: false) { session.beginCandidatePress("加奈") }
        await convertKana(session)
        document.identifier = UUID()
        document.marked = "別の入力欄"
        session.cancelCandidatePress()
        #expect(session.reading.isEmpty)
        #expect(document.marked == "別の入力欄")
    }

    @Test func savingAProfileDoesNotReplaceTextInAnotherField() async throws {
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter())
        await convertKana(session)
        document.identifier = UUID()
        document.marked = "別の入力欄"
        try session.setProfile(.init(topic: "言語学"))
        #expect(session.reading.isEmpty)
        #expect(document.marked == "別の入力欄")
    }

    @Test func editingAProfileDoesNotTypeOrLearnInTheHost() async throws {
        let document = Document()
        let converter = Converter()
        let session = KeyboardSession(document: document, converter: converter)
        await convertKana(session)
        let original = session.personal
        let discarded = ProfileEditor(field: .domain, settings: original, converter: converter)
        await convertKana(discarded.keyboard)
        discarded.keyboard.press(.select("香奈"))
        discarded.keyboard.press(.commit)
        #expect(discarded.text() == "香奈")
        discarded.keyboard.detach()
        #expect(session.personal == original)
        #expect(document.marked == "仮名")

        for field in ProfileField.allCases {
            let editor = ProfileEditor(field: field, settings: session.personal, converter: converter)
            editor.keyboard.press(.literal(field.rawValue))
            await convertKana(editor.keyboard)
            editor.keyboard.press(.select("香奈"))
            try editor.save(to: session)
            editor.keyboard.detach()
            #expect(document.marked == "かな")
            #expect(document.left == "左")
            #expect(document.right == "右")
        }
        let expected = PersonalProfile(profile: "分野香奈", topic: "話題香奈", style: "文体香奈", preference: "表記の好み香奈")
        #expect(session.personal.profile == expected)
        #expect(session.personal.unigrams.isEmpty)
        #expect(session.personal.corrections.isEmpty)
        session.press(.convert)
        await session.waitForConversion()
        #expect(await converter.requests.last?.profile == expected)
    }

    @Test func editingAConvertedProfileReadingKeepsTheCandidateUntilTheReadingChanges() async {
        let editor = ProfileEditor(field: .topic, settings: .init(), converter: Converter())
        let keyboard = editor.keyboard
        await convertKana(keyboard)
        keyboard.press(.select("香奈"))
        keyboard.press(.modify(nil))
        #expect(editor.text() == "香奈")

        keyboard.press(.flick(ka, nil))
        #expect(editor.text() == "かなか")
        keyboard.press(.modify(.left))
        #expect(editor.text() == "かなが")
        keyboard.press(.delete)
        #expect(editor.text() == "かな")
        keyboard.press(.commit)
        #expect(editor.text() == "かな")
        #expect(keyboard.reading.isEmpty)
    }

    @Test func longProfileShowsTheInsertionPointEvenBesideAnotherBarAndEmoji() throws {
        let session = KeyboardSession(document: Document())
        let left = "│👩🏼‍💻"
        let right = String(repeating: "例", count: 35)
        try session.setProfile(.init(preference: left + right))
        let editor = ProfileEditor(field: .preference, settings: session.personal, converter: nil)
        editor.keyboard.beginTrackpad()
        _ = editor.keyboard.dragTrackpad(from: .zero, to: CGPoint(x: -9 * right.count, y: 0))
        #expect(editor.display.text == left + "│" + right)
        #expect(editor.display.range == NSRange(location: left.utf16.count, length: 1))
        editor.keyboard.endTrackpad()

        editor.keyboard.press(.flick(ka, nil))
        #expect(editor.display.text == left + "か│" + right)
        #expect(editor.display.range == NSRange(location: (left + "か").utf16.count, length: 1))
        #expect(editor.display.spoken == left + "か、入力位置、" + right)
        try editor.save(to: session)
        #expect(session.personal.profile.preference == left + "か" + right)
    }

    @Test func profileEditingHandlesTheCursorAndRetryAfterInvalidInput() throws {
        let document = Document()
        let session = KeyboardSession(document: document)
        try session.setProfile(.init(style: "文👩🏼‍💻"))
        let editor = ProfileEditor(field: .style, settings: session.personal, converter: nil)
        editor.keyboard.beginTrackpad()
        editor.keyboard.moveCursor(by: -1)
        editor.keyboard.endTrackpad()
        #expect(editor.display.text == "文│👩🏼‍💻")
        editor.keyboard.press(.literal("体"))
        editor.keyboard.press(.literal("\u{EE06}"))
        #expect(throws: (any Error).self) { try editor.save(to: session) }
        #expect(session.personal.profile.style == "文👩🏼‍💻")
        editor.keyboard.press(.delete)
        try editor.save(to: session)
        #expect(session.personal.profile.style == "文体👩🏼‍💻")
        #expect(document.text == "左右")
    }
}
