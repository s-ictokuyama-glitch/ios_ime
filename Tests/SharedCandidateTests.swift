import Foundation
import KanaKanjiConverterModule
import Testing
@testable import AzooKeyCore

extension KeyboardSessionTests {
    private func twoKeyboardsShowingKana() async -> (Document, KeyboardSession, KeyboardSession) {
        let store = PersonalStore()
        let document = Document()
        let first = KeyboardSession(document: document, converter: Converter(), store: store)
        let second = KeyboardSession(document: Document(), converter: Converter(), store: store)
        await convertKana(first)
        await convertKana(second)
        return (document, first, second)
    }

    @Test func sharedBlockRemovesAnAlreadyDisplayedCandidateBeforeCommit() async throws {
        let (document, first, second) = await twoKeyboardsShowingKana()
        #expect(document.marked == "仮名")
        var updates: [String] = []
        first.onChange = { updates.append(document.marked) }
        first.beginCandidatePress("仮名")
        try second.apply(.block, to: "仮名", for: "かな")
        #expect(!first.candidates.contains("仮名"))
        #expect(first.pressedCandidate == nil)
        #expect(updates.last == "加奈")
        first.press(.select("仮名"))
        #expect(document.marked == "加奈")
        first.press(.commit)
        #expect(document.left == "左加奈")
    }

    @Test func sharedBlockTakesEffectBeforeTheFirstDisplayCallback() async throws {
        let store = PersonalStore()
        let document = Document()
        let first = KeyboardSession(document: Document(), converter: Converter(), store: store)
        let second = KeyboardSession(document: document, converter: Converter(), store: store)
        await convertKana(first)
        await convertKana(second)
        first.onChange = { second.press(.commit) }
        try first.apply(.block, to: "仮名", for: "かな")
        #expect(document.left == "左加奈")
    }

    @Test func sharedRuleDoesNotMarkTextInANewDocument() async throws {
        let (document, first, second) = await twoKeyboardsShowingKana()
        document.identifier = UUID()
        document.marked = "別の入力"
        try second.apply(.pin, to: "香奈", for: "かな")
        #expect(document.marked == "別の入力")
        #expect(first.candidates.isEmpty)
    }

    @Test func sharedPinAndUnblockUpdateTheOtherKeyboardWithoutAnotherKeystroke() async throws {
        let (document, first, second) = await twoKeyboardsShowingKana()
        try second.apply(.pin, to: "香奈", for: "かな")
        #expect(first.candidates.first == "香奈")
        #expect(document.marked == "香奈")
        try second.apply(.unpin, to: "香奈", for: "かな")
        #expect(document.marked == "仮名")
        try second.apply(.block, to: "仮名", for: "かな")
        #expect(document.marked == "加奈")
        try second.unblock("仮名", for: "かな")
        #expect(document.marked == "仮名")
    }

    @Test func sharedRestoreDoesNotCommitAResultFromBeforeTheChange() async throws {
        let store = PersonalStore()
        let document = Document()
        let first = KeyboardSession(document: document, converter: Converter(), store: store)
        let second = KeyboardSession(document: Document(), store: store)
        let source = KeyboardSession(document: Document(), converter: Converter())
        await convertKana(source)
        try source.apply(.block, to: "仮名", for: "かな")
        await convertKana(first)
        #expect(document.marked == "仮名")
        try await second.restore(source.backup())
        #expect(!first.candidates.contains("仮名"))
        first.press(.commit)
        #expect(document.left == "左かな")
    }

    @Test func sharedRestoreReplacesTheUndoKeyOnTheOtherKeyboard() async throws {
        let store = PersonalStore()
        let first = KeyboardSession(document: Document(), converter: Converter(), store: store)
        let second = KeyboardSession(document: Document(), store: store)
        let backup = try await second.backup()
        await convertKana(first)
        first.press(.commit)
        var showsUndo = first.canUndo
        #expect(showsUndo)
        first.onChange = { [weak first] in showsUndo = first?.canUndo == true }
        try await second.restore(backup)
        #expect(!first.canUndo)
        #expect(!showsUndo)
    }

    @Test func sharedProfileRefreshesTheOtherKeyboardAfterDisplay() async throws {
        let store = PersonalStore()
        let timer = ManualTimer()
        let firstConverter = Converter()
        let document = Document()
        let first = KeyboardSession(document: document, converter: firstConverter, store: store, timer: timer)
        let second = KeyboardSession(document: Document(), store: store)
        await convertKana(first)
        #expect(document.marked == "仮名")
        var updates: [String] = []
        first.onChange = { updates.append(document.marked) }
        let profile = PersonalProfile(topic: "文学")
        try second.setProfile(profile)
        #expect(updates.last == "かな")
        #expect(document.marked == "かな")
        timer.advance(180)
        await first.waitForConversion()
        #expect(await firstConverter.requests.last?.profile == profile)
        #expect(document.marked == "仮名")
    }

    @Test func sharedRulesPreserveAnUnrelatedReadingAndAnExplicitSelection() async throws {
        let (document, first, second) = await twoKeyboardsShowingKana()
        first.press(.select("香奈"))
        try second.apply(.block, to: "仮名", for: "かな")
        #expect(document.marked == "香奈")
        #expect(!first.candidates.contains("仮名"))
        first.beginCandidatePress("加奈")
        try second.register(reading: "ほか", surface: "他")
        #expect(first.pressedCandidate == "加奈")
        first.cancelCandidatePress()
        #expect(document.marked == "香奈")
        first.press(.commit)
        #expect(document.left == "左香奈")
    }

    @Test func sharedDictionaryEditsReachAnExistingCandidateList() async throws {
        let store = PersonalStore()
        let timer = ManualTimer()
        let first = KeyboardSession(document: Document(), converter: Converter(), store: store, timer: timer)
        let second = KeyboardSession(document: Document(), store: store)
        await convertKana(first)
        try second.register(reading: "かな", surface: "佳奈")
        timer.advance(180)
        await first.waitForConversion()
        #expect(first.candidates.contains("佳奈"))
        try second.unregister(reading: "かな", surface: "佳奈")
        timer.advance(180)
        await first.waitForConversion()
        #expect(!first.candidates.contains("佳奈"))
    }

    @Test func sharedProfileTimerDoesNotWriteIntoAMovedDocument() async throws {
        let timer = ManualTimer()
        let document = Document()
        let session = KeyboardSession(document: document, converter: Converter(), timer: timer)
        await convertKana(session)
        try session.setProfile(.init(topic: "文学"))
        #expect(document.marked == "かな")
        document.left = "移動先"
        document.marked = "別の入力"
        timer.advance(180)
        await session.waitForConversion()
        #expect(document.marked == "別の入力")
        #expect(session.candidates.isEmpty)
    }
}
