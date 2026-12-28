import Foundation
import KanaKanjiConverterModule

enum StorageLocation: Sendable, Equatable {
    case shared, local
}

enum StorageState: Sendable, Equatable {
    case opening, available, unavailable
}

protocol StorageContainer: Sendable {
    func probe() throws
    func read() throws -> Data?
    func write(_ bytes: Data) throws
}

struct FileStorage: StorageContainer {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("PersonalData.json") }

    func probe() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let probe = directory.appendingPathComponent(UUID().uuidString)
        try Data([0]).write(to: probe, options: .withoutOverwriting)
        try FileManager.default.removeItem(at: probe)
    }

    func read() throws -> Data? {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: PersonalData.maxJSONBytes + 1) ?? Data()
        guard bytes.count <= PersonalData.maxJSONBytes else { throw CocoaError(.fileReadTooLarge) }
        return bytes
    }

    func write(_ bytes: Data) throws {
        guard bytes.count <= PersonalData.maxJSONBytes else { throw PersonalData.Invalid.limit }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
    }
}

private actor StorageProvider {
    private var container: (any StorageContainer)?

    func open(
        shared: (any StorageContainer)?, local: any StorageContainer
    ) throws -> (StorageLocation, Result<PersonalData, Error>) {
        if let shared, (try? shared.probe()) != nil {
            let result = Result { try load(shared) }
            switch result {
            case .failure(CocoaError.fileReadNoPermission):
                break
            default:
                container = shared
                return (.shared, result)
            }
        }
        try local.probe()
        container = local
        return (.local, Result { try load(local) })
    }

    private func load(_ source: any StorageContainer) throws -> PersonalData {
        guard let bytes = try source.read() else { return PersonalData() }
        return try decode(bytes)
    }

    func decode(_ bytes: Data) throws -> PersonalData {
        guard bytes.count <= PersonalData.maxJSONBytes else { throw CocoaError(.fileReadTooLarge) }
        guard !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let decoder = JSONDecoder()
        let value = try decoder.decode(PersonalData.self, from: bytes)
        try value.validate()
        _ = try JSONSerialization.jsonObject(with: bytes)
        try checkSeparators(bytes, decoder: decoder)
        return value
    }

    // JSONDecoder accepts trailing commas and collapses duplicate object keys.
    private func checkSeparators(_ bytes: Data, decoder: JSONDecoder) throws {
        var keys: [Set<String>] = []
        var afterComma = false
        var literal = bytes.prefix(0)
        var quotedAt: Data.Index?
        var escaped = false
        for i in bytes.indices {
            let byte = bytes[i]
            if let start = quotedAt {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    literal = bytes[start...i]
                    quotedAt = nil
                }
                continue
            }
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case UInt8(ascii: "\""): quotedAt = i
            case UInt8(ascii: "{"): keys.append([])
            case UInt8(ascii: ":"):
                let key = try decoder.decode(String.self, from: literal)
                guard !keys.isEmpty, keys[keys.count - 1].insert(key).inserted else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard !afterComma else { throw CocoaError(.fileReadCorruptFile) }
                if byte == UInt8(ascii: "}") { keys.removeLast() }
            default: break
            }
            afterComma = byte == UInt8(ascii: ",")
        }
    }

    func encode(_ value: PersonalData) throws -> Data {
        try value.validate()
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= PersonalData.maxJSONBytes else { throw PersonalData.Invalid.limit }
        return bytes
    }

    func save(_ value: PersonalData) throws {
        try container?.write(encode(value))
    }
}

@MainActor
final class PersonalStore {
    enum EditingError: Error { case busy }

    enum Change {
        case rules(String, resetSelectionIn: KeyboardSession? = nil)
        case dictionary(String)
        case profile, history, replacement
    }

    private struct Session {
        weak var keyboard: KeyboardSession?
    }

    private var sessions: [Session] = []
    private(set) var data = PersonalData()
    private(set) var location: StorageLocation?
    private(set) var saveFailed = false
    private(set) var restoreGeneration = 0
    private(set) var inferenceRevision = 0
    var state: StorageState {
        if loadError != nil { return .unavailable }
        return location == nil ? .opening : .available
    }

    private typealias Record = (id: Int, change: PersonalData.RecordChange)
    private typealias Edit = @Sendable (inout PersonalData, inout Record?) -> Void
    private var lastRecord: Record?
    private var recordID = 0
    private let provider = StorageProvider()
    private var startupEdits: [Edit]?
    private var restoreEdits: [Edit] = []
    private var restores = 0
    private var loadError: (any Error)?
    private var lastOperation: Task<Void, Error>?
    private var dirty = false
    private var saveQueued = false

    init(waitForStorage: Bool = false) {
        if waitForStorage { startupEdits = [] }
    }

    func attach(_ keyboard: KeyboardSession) {
        sessions.removeAll { $0.keyboard == nil }
        sessions.append(Session(keyboard: keyboard))
    }

    func detach(_ keyboard: KeyboardSession) {
        sessions.removeAll { $0.keyboard === keyboard }
    }

    private func refreshSessions(_ change: Change) {
        var updated: [KeyboardSession] = []
        for entry in sessions {
            if let keyboard = entry.keyboard, keyboard.settingsChanged(change) {
                updated.append(keyboard)
            }
        }
        for keyboard in updated { keyboard.onChange?() }
    }

    func checkCanEdit() throws {
        if startupEdits != nil || restores > 0 { throw EditingError.busy }
        if let loadError { throw loadError }
    }

    @discardableResult
    private func enqueue(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
        let previous = lastOperation
        let task = Task {
            _ = await previous?.result
            try await operation()
        }
        lastOperation = task
        return task
    }

    func open(shared: (any StorageContainer)?, local: any StorageContainer) async throws {
        if location == nil, startupEdits == nil, loadError == nil { startupEdits = [] }
        try await enqueue { [self] in
            if let loadError { throw loadError }
            guard location == nil else { return }
            do {
                let (selected, result) = try await provider.open(shared: shared, local: local)
                location = selected
                replace(try result.get(), replaying: startupEdits ?? [])
            } catch {
                startupEdits = nil
                loadError = error
                saveFailed = true
                throw error
            }
        }.value
    }

    func update(_ change: Change? = nil, _ edit: @escaping @Sendable (inout PersonalData) -> Void) {
        apply { data, _ in edit(&data) }
        if let change { refreshSessions(change) }
    }

    func setProfile(_ value: PersonalProfile) {
        inferenceRevision &+= 1
        update(.profile) { $0.profile = value }
    }

    func record(reading: String, surface: String, corrected: Bool) -> Int {
        recordID &+= 1
        apply { [recordID] data, last in
            last = (recordID, data.record(reading: reading, surface: surface, corrected: corrected))
        }
        return recordID
    }

    func undoRecord(_ id: Int) {
        guard lastRecord?.id == id else { return }
        apply { data, last in
            guard let record = last, record.id == id else { return }
            data.undoRecord(record.change)
            last = nil
        }
    }

    func forget(reading: String, surface: String) {
        inferenceRevision &+= 1
        apply { data, last in
            data.forget(reading: reading, surface: surface)
            last?.change.forget(reading: reading, surface: surface)
        }
        refreshSessions(.history)
    }

    private func apply(_ edit: @escaping Edit) {
        startupEdits?.append(edit)
        if restores > 0 { restoreEdits.append(edit) }
        edit(&data, &lastRecord)
        dirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        guard location != nil, loadError == nil, dirty, !saveQueued else { return }
        saveQueued = true
        Task(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(500))
            enqueue { [self] in
                saveQueued = false
                try await saveChanges()
            }
        }
    }

    private func saveChanges() async throws {
        if let loadError { throw loadError }
        guard location != nil, dirty else { return }
        dirty = false
        do {
            try await provider.save(data)
            saveFailed = false
        } catch {
            saveFailed = true
            dirty = true
            throw error
        }
    }

    func flush() async throws {
        try await enqueue { [self] in
            repeat { try await saveChanges() } while dirty && location != nil
        }.value
    }

    func backup() async throws -> Data {
        _ = await lastOperation?.result
        return try await provider.encode(data)
    }

    func restore(_ bytes: Data) async throws {
        let start = restoreEdits.count
        restores += 1
        try await enqueue { [self] in
            defer {
                restores -= 1
                if restores == 0 { restoreEdits.removeAll() }
            }
            let value = try await provider.decode(bytes)
            if let loadError, location == nil { throw loadError }
            do {
                try await provider.save(value)
            } catch {
                saveFailed = true
                throw error
            }
            restoreGeneration &+= 1
            replace(value, replaying: restoreEdits[start...])
        }.value
    }

    private func replace(_ value: PersonalData, replaying edits: some Sequence<Edit>) {
        inferenceRevision &+= 1
        data = value
        lastRecord = nil
        for edit in edits { edit(&data, &lastRecord) }
        loadError = nil
        saveFailed = false
        startupEdits = location == nil && startupEdits != nil ? [{ [data] target, _ in target = data }] : nil
        dirty = value != data
        scheduleSave()
        refreshSessions(.replacement)
    }
}
