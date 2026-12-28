import Foundation
import KanaKanjiConverterModule

protocol KeyboardConverter: Actor {
    func primary(_ reading: String) async throws -> [String]
    func refine(_ request: ConversionRequest) async throws -> Inference
}

extension OnDeviceConverter: KeyboardConverter {}

enum ConversionStage: String {
    case input = "入力中"
    case primary = "一次"
    case refining = "文脈…"
    case refined = "文脈"
}

@MainActor
final class KeyboardSession {
    enum CandidateAction { case pin, unpin, block, forget }

    private struct CandidateResult {
        let source: [String]
        let inference: Inference?
        let revision: Int
        let origin: DocumentContext
    }

    enum Key {
        case flick(FlickKey, FlickDirection?)
        case modify(FlickDirection?)
        case literal(String), layout(KeyboardLayout)
        case convert, select(String)
        case delete, space, commit, newline
    }

    private final class Commit {
        let reading: String
        let cursor: Int
        let text: String
        let context: DocumentContext
        let recordID: Int?
        let restoreGeneration: Int
        var confirmed: DocumentContext?

        init(reading: String, cursor: Int, text: String, context: DocumentContext,
             recordID: Int?, restoreGeneration: Int) {
            self.reading = reading
            self.cursor = cursor
            self.text = text
            self.context = context
            self.recordID = recordID
            self.restoreGeneration = restoreGeneration
        }

        func matches(_ current: DocumentContext) -> Bool {
            if let confirmed { return current == confirmed }
            guard current.documentIdentifier == context.documentIdentifier,
                  current.selection?.isEmpty != false,
                  (current.right ?? "") == (context.right ?? ""), let left = current.left,
                  left != context.left, left.hasSuffix(text) else { return false }
            let prefix = left.dropLast(text.count)
            let previous = context.left ?? ""
            return previous.hasSuffix(prefix) && (!prefix.isEmpty || left.count >= previous.count)
        }
    }

    private enum ConversionWork {
        case idle, restored, waiting, waitingForCursor
        case running(Task<Void, Never>)

        var active: Bool {
            switch self {
            case .idle, .restored: return false
            case .waiting, .waitingForCursor, .running: return true
            }
        }
    }

    private let document: any KeyboardDocument
    private let converter: (any KeyboardConverter)?
    private let timer: (any ConversionTimer)?
    private var inputRevision = 0
    private var change: (revision: Int, context: DocumentContext)?
    private var context: DocumentContext?
    private var pending: PendingDocumentChange?
    private var lastCommit: Commit?
    private(set) var layout: KeyboardLayout = .kana
    private(set) var isTrackingCursor = false
    private let store: PersonalStore
    private var conversion = ConversionWork.idle
    private var generation = 0
    private var conversionEnabled = true
    private(set) var reading = ""
    private var readingCursor = 0
    private var automaticCandidate: String?
    private(set) var candidates: [String] = []
    private(set) var selectedCandidate: String?
    var currentCandidate: String? { selectedCandidate ?? automaticCandidate }
    private var marked: String { currentCandidate ?? reading }
    private var replacedMarks: [String] = []
    private(set) var pressedCandidate: String?
    private var displayedResult: CandidateResult?
    private var pendingResult: CandidateResult?
    var inference: Inference? { displayedResult?.inference }
    private(set) var conversionFailed = false
    var onChange: (() -> Void)?

    init(document: any KeyboardDocument, converter: (any KeyboardConverter)? = nil,
         store: PersonalStore = .init(), timer: (any ConversionTimer)? = nil) {
        self.document = document
        self.converter = converter
        self.store = store
        self.timer = converter == nil ? nil : (timer ?? DispatchConversionTimer())
        store.attach(self)
        self.timer?.onFire = { [weak self] in
            guard let self else { return }
            switch self.conversion {
            case .waiting: break
            case .waitingForCursor: self.pending?.timedOut = true
            default: return
            }
            self.conversion = .idle
            self.convert(delayed: true)
        }
    }

    var stage: ConversionStage {
        if inference != nil { return .refined }
        if candidates.isEmpty { return .input }
        if case .running = conversion { return .refining }
        if pendingResult != nil { return .refining }
        return .primary
    }

    var readingCorrection: ReadingCorrection? {
        guard let correction = inference?.correction,
              currentCandidate == correction.surface else { return nil }
        return correction
    }

    var readingHighlight: (text: String, range: NSRange, edit: String, spoken: String)? {
        guard let correction = readingCorrection else { return nil }
        let range = NSRange(location: correction.utf16Offset, length: 1)
        let fixed = (correction.reading as NSString).substring(with: range)
        let spoken = reading + "、誤打鍵補正、" + correction.reading
        if readingCursor < correction.reading.utf16.count {
            let gap = NSRange(location: range.location, length: 0)
            let text = (reading as NSString).replacingCharacters(in: gap, with: "│")
            return (text, range, "＋" + fixed, spoken)
        }
        let before = (reading as NSString).substring(with: range)
        return (reading, range, before + " → " + fixed, spoken)
    }

    var personal: PersonalData { store.data }
    var location: StorageLocation? { store.location }
    var storageState: StorageState { store.state }
    var saveFailed: Bool { store.saveFailed }

    private var undoableCommit: Commit? {
        guard let lastCommit, lastCommit.restoreGeneration == store.restoreGeneration else { return nil }
        let current = document.context
        guard pending?.inTransit(current) != true else { return nil }
        guard lastCommit.matches(current) else {
            self.lastCommit = nil
            return nil
        }
        pending = nil
        lastCommit.confirmed = current
        return lastCommit
    }

    var canUndo: Bool { undoableCommit != nil }

    func setAlphabetLayout(_ style: AlphabetLayout) {
        guard (personal.alphabetLayout ?? .qwerty) != style else { return }
        lastCommit = nil
        store.update { $0.alphabetLayout = style }
    }

    func beginTrackpad() {
        guard !isTrackingCursor else { return }
        change = nil
        lastCommit = nil
        guard commit() else { return }
        isTrackingCursor = true
    }

    private func rememberMark() {
        guard document.contextMayIncludeMark else { return }
        if replacedMarks.count == 8 { replacedMarks.removeFirst() }
        replacedMarks.append(marked)
    }

    private func acknowledgeMarkChange(from previous: DocumentContext, to current: DocumentContext) -> Bool {
        guard let context else { return false }
        let old = replacedMarks.firstIndex(where: { context.shows($0, in: previous) })
        if context.shows(marked, in: current),
           old != nil || context.shows(marked, in: previous, reading: reading) {
            replacedMarks.removeAll(keepingCapacity: true)
            return true
        }
        guard let old else {
            return context.advancesReading(reading, from: previous, to: current)
        }
        let later = replacedMarks[(old + 1)...]
        guard let next = later.firstIndex(where: { context.shows($0, in: current) }) else { return false }
        replacedMarks.removeFirst(next)
        return true
    }

    private func position(_ observed: DocumentContext) -> DocumentContext? {
        if let pending {
            let visible = replacedMarks.last(where: { pending.target.shows($0, in: observed) }) ?? marked
            if let current = pending.resolve(observed, marking: visible, reading: reading) {
                self.pending = nil
                if !reading.isEmpty { context = current }
                return current
            }
            if pending.inTransit(observed, marking: visible, reading: reading) { return pending.target }
        } else if let context {
            if context.matches(observed, marking: marked, reading: reading) ||
                replacedMarks.contains(where: { context.shows($0, in: observed) }) { return context }
        } else {
            return observed
        }
        reset()
        return nil
    }

    private func expectChange(from start: DocumentContext, to target: DocumentContext) {
        if let pending {
            pending.advance(to: target)
        } else {
            pending = PendingDocumentChange(origin: start, target: target)
        }
    }

    private func moveCursor(from start: DocumentContext, by offset: Int) {
        let move = start.moving(by: offset)
        expectChange(from: start, to: move.context)
        document.moveCursor(byUTF16Offset: move.utf16Offset)
    }

    func moveCursor(by offset: Int) {
        guard isTrackingCursor, offset != 0, let start = position(document.context) else { return }
        moveCursor(from: start, by: offset)
    }

    func moveCursorByLine(down: Bool) {
        guard isTrackingCursor, let start = position(document.context) else { return }
        moveCursor(from: start, by: start.lineOffset(down: down))
    }

    func endTrackpad() {
        guard isTrackingCursor else { return }
        change = nil
        isTrackingCursor = false
        if pending != nil { _ = position(document.context) }
    }

    func openStorage(shared: (any StorageContainer)?, local: any StorageContainer) async throws {
        try await store.open(shared: shared, local: local)
    }

    func setConversionEnabled(_ enabled: Bool) {
        guard conversionEnabled != enabled else { return }
        conversionEnabled = enabled
        revertToReading()
    }

    func setDelay(milliseconds: Int) {
        let delay = min(350, max(100, milliseconds))
        guard delay != personal.delayMilliseconds else { return }
        store.update { $0.delayMilliseconds = delay }
        switch conversion {
        case .idle, .restored, .waitingForCursor: break
        case .waiting: timer?.arm(milliseconds: delay)
        case .running: revertToReading()
        }
    }

    func useModel(_ model: KeyboardModel) {
        guard model != personal.model else { return }
        store.update { $0.model = model }
        revertToReading()
    }

    func register(reading: String, surface: String) throws {
        try store.checkCanEdit()
        guard PersonalData.validTerm(reading), PersonalData.validTerm(surface) else { throw PersonalData.Invalid.word }
        let words = personal.dictionary[reading] ?? []
        if words.contains(surface) { return }
        guard !words.isEmpty || personal.dictionary.count < PersonalData.maxReadings,
              words.count < PersonalData.maxWords else { throw PersonalData.Invalid.limit }
        store.update(.dictionary(reading)) { $0.dictionary[reading, default: []].append(surface) }
    }

    func unregister(reading: String, surface: String) throws {
        try store.checkCanEdit()
        guard personal.dictionary[reading]?.contains(surface) == true else { return }
        store.update(.dictionary(reading)) {
            $0.dictionary[reading]?.removeAll { $0 == surface }
            if $0.dictionary[reading]?.isEmpty == true { $0.dictionary[reading] = nil }
        }
    }

    func setProfile(_ value: PersonalProfile) throws {
        try store.checkCanEdit()
        guard PersonalData.validProfile(value) else { throw PersonalData.Invalid.settings }
        guard value != personal.profile else { return }
        store.setProfile(value)
    }

    func apply(_ action: CandidateAction, to surface: String, for reading: String) throws {
        try store.checkCanEdit()
        guard self.reading == reading, PersonalData.validTerm(reading), PersonalData.validTerm(surface),
              candidates.contains(surface), personal.blocked[reading]?.contains(surface) != true,
              position(document.context) != nil else { throw PersonalData.Invalid.word }
        switch action {
        case .pin:
            guard !PersonalData.containsEmoji(surface) else { throw PersonalData.Invalid.word }
            guard personal.pinned[reading] != nil || personal.pinned.count < PersonalData.maxReadings else {
                throw PersonalData.Invalid.limit
            }
            store.update(.rules(reading, resetSelectionIn: self)) { $0.pinned[reading] = surface }
        case .unpin:
            guard personal.pinned[reading] == surface else { throw PersonalData.Invalid.word }
            store.update(.rules(reading, resetSelectionIn: self)) { $0.pinned[reading] = nil }
        case .block:
            let count = personal.blocked[reading]?.count ?? 0
            guard count < PersonalData.maxWords,
                  count > 0 || personal.blocked.count < PersonalData.maxReadings else {
                throw PersonalData.Invalid.limit
            }
            store.update(.rules(reading)) {
                if $0.pinned[reading] == surface { $0.pinned[reading] = nil }
                $0.blocked[reading, default: []].insert(surface)
            }
        case .forget:
            store.forget(reading: reading, surface: surface)
        }
    }

    func unblock(_ surface: String, for reading: String) throws {
        try store.checkCanEdit()
        guard personal.blocked[reading]?.contains(surface) == true else { throw PersonalData.Invalid.word }
        store.update(.rules(reading)) {
            $0.blocked[reading]?.remove(surface)
            if $0.blocked[reading]?.isEmpty == true { $0.blocked[reading] = nil }
        }
    }

    func settingsChanged(_ change: PersonalStore.Change) -> Bool {
        guard !reading.isEmpty else {
            guard let lastCommit, lastCommit.restoreGeneration != store.restoreGeneration else { return false }
            self.lastCommit = nil
            return true
        }
        if case .restored = conversion { return false }
        switch change {
        case let .rules(target, resetSelectionIn):
            guard target == reading, displayedResult != nil else { return false }
            refreshCandidates(keepingSelection: resetSelectionIn !== self)
        case .history where selectedCandidate != nil:
            refreshCandidates(keepingSelection: true)
        case let .dictionary(target) where target != reading:
            return false
        case .profile, .history, .dictionary, .replacement:
            revertToReading()
        }
        return true
    }

    private func refreshCandidates(keepingSelection: Bool) {
        guard let result = pendingResult ?? displayedResult, position(document.context) != nil else { return }
        pressedCandidate = nil
        pendingResult = nil
        display(result, selection: keepingSelection ? selectedCandidate : nil)
    }

    func flush() async throws {
        try await store.flush()
    }

    func backup() async throws -> Data {
        try await store.backup()
    }

    func restore(_ bytes: Data) async throws {
        lastCommit = nil
        let interrupted = conversion.active || pendingResult != nil
        if interrupted || pressedCandidate != nil { cancelConversion() }
        let previous = generation
        do {
            try await store.restore(bytes)
        } catch {
            if interrupted, previous == generation {
                revertToReading()
                onChange?()
            }
            throw error
        }
    }

    func detach() {
        store.detach(self)
        onChange = nil
        timer?.onFire = nil
        isTrackingCursor = false
        reset()
    }

    deinit {
        if case let .running(task) = conversion { task.cancel() }
    }

    func documentWillChange() {
        change = (inputRevision, document.context)
    }

    func documentDidChange() {
        let beforeChange = change?.revision == inputRevision ? change?.context : nil
        change = nil
        let current = document.context
        if let pending {
            guard position(current) != nil, self.pending == nil else { return }
            if let lastCommit {
                guard lastCommit.matches(current) else { self.lastCommit = nil; return }
                lastCommit.confirmed = current
            }
            switch conversion {
            case .waitingForCursor, .running: convert()
            case .idle where pending.timedOut && selectedCandidate == nil && pressedCandidate == nil:
                convert()
            default: break
            }
            return
        }
        if let lastCommit, !lastCommit.matches(current) {
            self.lastCommit = nil
        }
        if let context, context.documentIdentifier != current.documentIdentifier || current.selection?.isEmpty == false {
            reset()
        } else if let beforeChange, beforeChange != current {
            if case .restored = conversion, context?.matches(current, marking: reading) == true { return }
            if acknowledgeMarkChange(from: beforeChange, to: current) { return }
            reset()
        }
    }

    func beginCandidatePress(_ text: String) {
        guard candidates.contains(text) else { return }
        pressedCandidate = text
    }

    func cancelCandidatePress() {
        guard pressedCandidate != nil else { return }
        pressedCandidate = nil
        if let pendingResult {
            self.pendingResult = nil
            show(pendingResult)
        } else if conversionFailed {
            onChange?()
        }
    }

    func press(_ key: Key) {
        guard !isTrackingCursor else { return }
        inputRevision &+= 1
        switch key {
        case let .flick(key, direction):
            guard let text = key.text(for: direction) else { return }
            if key.isPunctuation {
                if reading.isEmpty { insert(text) }
                else { commit(punctuation: text, undoable: true) }
                return
            }
            if reading.isEmpty {
                lastCommit = nil
                let current = document.context
                let start = position(current) ?? current
                if start.selection != nil {
                    expectChange(from: start, to: start.inserting(""))
                }
                context = pending?.target ?? start
            }
            editReading(immediate: key.hasClosingBracket && direction == .right) {
                reading += text
                readingCursor += text.utf16.count
            }
        case let .modify(direction):
            modify(direction)
        case let .literal(text):
            insert(text)
        case let .layout(layout):
            commit()
            self.layout = layout
        case .convert:
            convert()
        case let .select(candidate):
            guard candidates.contains(candidate), position(document.context) != nil else { return }
            cancelConversion()
            if candidate != marked { rememberMark() }
            selectedCandidate = candidate
            document.mark(candidate)
        case .delete:
            if pending != nil, position(document.context) == nil { return }
            if reading.isEmpty {
                lastCommit = nil
                if let pending { pending.advance(to: pending.target.deletingBackward) }
                document.deleteBackward()
            } else {
                if candidates.isEmpty { rememberMark() }
                editReading {
                    readingCursor -= reading.removeLast().utf16.count
                }
            }
        case .commit:
            commit(undoable: true)
        case .space:
            insert(" ")
        case .newline:
            insert("\n")
        }
    }

    private func insert(_ text: String) {
        guard commit() else { return }
        if pending?.atCapacity == true { _ = position(document.context) }
        let start = pending?.target ?? document.context
        expectChange(from: start, to: start.inserting(text))
        document.insert(text)
    }

    private func modify(_ direction: FlickDirection?) {
        guard let last = reading.last else {
            defer { lastCommit = nil }
            if direction == nil, let commit = undoableCommit { undo(commit) }
            return
        }
        guard let replacement = KanaModifier.replacement(for: last, direction: direction),
              replacement != last else { return }
        if candidates.isEmpty { rememberMark() }
        editReading {
            reading.removeLast()
            reading.append(replacement)
            readingCursor += replacement.utf16.count - last.utf16.count
        }
    }

    private func undo(_ commit: Commit) {
        guard let confirmed = commit.confirmed else { return }
        pending = PendingDocumentChange(origin: confirmed, target: commit.context, undoing: (commit.text, commit.reading))
        for _ in commit.text { document.deleteBackward() }
        if let id = commit.recordID { store.undoRecord(id) }
        context = commit.context
        reading = commit.reading
        readingCursor = commit.cursor
        conversion = .restored
        document.mark(reading, cursor: readingCursor)
    }

    @discardableResult
    private func commit(punctuation: String? = nil, undoable: Bool = false) -> Bool {
        guard !reading.isEmpty else {
            lastCommit = nil
            return true
        }
        let observed = document.context
        guard let previous = position(observed) else { return false }
        let surface = marked
        let text = punctuation.map { surface + $0 } ?? surface
        let record = currentCandidate.map {
            store.record(reading: reading, surface: $0, corrected: $0 != automaticCandidate)
        }
        let original = reading
        let cursor = readingCursor
        let target = previous.inserting(text)
        let showsCommit = observed.left?.hasSuffix(text) == true && previous.matches(observed, marking: text)
        expectChange(from: showsCommit ? previous : observed, to: target)
        clearReading()
        if punctuation != nil { document.mark(text) }
        document.commit()
        if undoable {
            lastCommit = Commit(reading: original, cursor: cursor, text: text, context: previous,
                                recordID: record, restoreGeneration: store.restoreGeneration)
        }
        return true
    }

    private func reset() {
        isTrackingCursor = false
        pending = nil
        clearReading()
    }

    private func clearReading() {
        clearCandidates()
        replacedMarks.removeAll(keepingCapacity: true)
        lastCommit = nil
        reading = ""
        readingCursor = 0
        context = nil
    }

    private func cancelConversion() {
        generation &+= 1
        pressedCandidate = nil
        pendingResult = nil
        let previous = conversion
        conversion = .idle
        switch previous {
        case .idle, .restored: break
        case .waiting, .waitingForCursor: timer?.cancel()
        case let .running(task): task.cancel()
        }
    }

    private func clearCandidates(rearming: Bool = false) {
        if rearming, case .waiting = conversion { return }
        cancelConversion()
        displayedResult = nil
        automaticCandidate = nil
        candidates = []
        selectedCandidate = nil
        conversionFailed = false
    }

    func revertToReading() {
        guard !reading.isEmpty, position(document.context) != nil else { return }
        if case .restored = conversion { return }
        updateReading()
    }

    private func editReading(immediate: Bool = false, _ edit: () -> Void) {
        document.prepareToReplaceMark()
        edit()
        updateReading(immediate: immediate)
    }

    private func updateReading(immediate: Bool = false) {
        let shouldWait = !reading.isEmpty && !immediate && conversionEnabled
        if !candidates.isEmpty { rememberMark() }
        clearCandidates(rearming: shouldWait)
        document.mark(reading, cursor: readingCursor)
        if reading.isEmpty {
            context = nil
            replacedMarks.removeAll(keepingCapacity: true)
            document.commit()
        } else if immediate {
            convert()
        } else if shouldWait, let timer {
            conversion = .waiting
            timer.arm(milliseconds: store.data.delayMilliseconds)
        }
    }

    private func convert(delayed: Bool = false) {
        guard conversionEnabled, let converter, !reading.isEmpty else { return }
        let origin = document.context
        guard context?.documentIdentifier == origin.documentIdentifier else { reset(); onChange?(); return }
        if delayed || pending != nil || displayedResult != nil || origin.selection != nil {
            guard position(origin) != nil else { onChange?(); return }
        }
        if let pending {
            guard pending.timedOut else {
                cancelConversion()
                conversion = .waitingForCursor
                timer?.arm(milliseconds: 50)
                return
            }
            context = DocumentContext(left: nil, selection: nil, right: nil,
                                      documentIdentifier: pending.target.documentIdentifier)
        }
        guard let context else { return }
        let wasConverted = !candidates.isEmpty
        if wasConverted { rememberMark() }
        clearCandidates()
        if wasConverted { document.mark(reading, cursor: readingCursor) }
        let revision = store.inferenceRevision
        let input = ConversionRequest(reading: reading, left: context.left ?? "",
                                      right: context.right ?? "", corrections: personal.corrections, profile: personal.profile)
        conversion = .running(Task { [weak self, generation] in
            do {
                try Task.checkCancellation()
                var request = input
                let words = try await converter.primary(request.reading)
                guard self?.generation == generation, !Task.isCancelled else { return }
                let limit = OnDeviceConverter.dictionaryCandidateLimit + 1
                let primary = words.count <= limit ? words : Array(words.prefix(limit))
                self?.show(CandidateResult(source: primary, inference: nil, revision: revision, origin: origin))
                try Task.checkCancellation()
                request.primary = primary
                let result = try await converter.refine(request)
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.conversion = .idle
                self.show(CandidateResult(source: result.candidates(from: primary), inference: result,
                                          revision: revision, origin: origin))
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.conversion = .idle
                self.conversionFailed = true
                self.onChange?()
            }
        })
    }

    private func show(_ result: CandidateResult) {
        if pressedCandidate != nil {
            pendingResult = result
            return
        }
        let observed = document.context
        defer { onChange?() }
        guard observed == result.origin || position(observed) != nil else { return }
        display(result, selection: nil)
    }

    private func display(_ result: CandidateResult, selection: String?) {
        let (choices, automatic) = personal.candidates(from: result.source, for: reading)
        let selected = selection.flatMap { choices.contains($0) ? $0 : nil }
        guard selected != nil || result.revision == store.inferenceRevision else {
            revertToReading()
            return
        }
        if (selected ?? automatic ?? reading) != marked { rememberMark() }
        displayedResult = result
        automaticCandidate = automatic
        candidates = choices
        selectedCandidate = selected
        document.mark(marked)
    }

    func waitForConversion() async {
        if case let .running(task) = conversion { await task.value }
    }
}
