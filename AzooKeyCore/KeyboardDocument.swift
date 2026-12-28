import Foundation

struct DocumentContext: Hashable {
    let left: String?
    let selection: String?
    let right: String?
    let documentIdentifier: UUID

    init(left: String?, selection: String?, right: String?, documentIdentifier: UUID) {
        let hidden = left == nil && right == nil
        self.left = hidden ? nil : left ?? ""
        self.right = hidden ? nil : right ?? ""
        self.selection = selection?.isEmpty == true ? nil : selection
        self.documentIdentifier = documentIdentifier
    }

    func inserting(_ text: String) -> Self {
        Self(left: left.map { $0 + text }, selection: nil, right: right, documentIdentifier: documentIdentifier)
    }

    var deletingBackward: Self {
        let before = left ?? ""
        return Self(left: selection?.isEmpty == false ? before : String(before.dropLast()),
                    selection: nil, right: right, documentIdentifier: documentIdentifier)
    }

    func shows(_ text: String, in current: Self, reading: String = "") -> Bool {
        (current.left ?? "") != (left ?? "") && matches(current, marking: text, reading: reading)
    }

    func advancesReading(_ reading: String, from previous: Self, to current: Self) -> Bool {
        guard shows(reading, in: previous, reading: reading),
              shows(reading, in: current, reading: reading) else { return false }
        let projected = (left ?? "") + reading
        guard let before = projected.range(of: previous.left ?? ""),
              let after = projected.range(of: current.left ?? "") else { return false }
        return before.upperBound < after.upperBound
    }

    func matches(_ current: Self, marking text: String, reading: String = "") -> Bool {
        guard current.documentIdentifier == documentIdentifier, current.selection?.isEmpty != false,
              (current.right ?? "") == (right ?? "") else { return false }
        let before = current.left ?? ""
        let start = left ?? ""
        if before == start { return true }
        guard !text.isEmpty, !before.isEmpty else { return false }
        let marked = start + text
        if before == marked || (before.count >= start.count && marked.hasSuffix(before)) { return true }
        guard !reading.isEmpty else { return false }
        if before.hasPrefix(start) { return reading.hasPrefix(before.dropFirst(start.count)) }
        // 未確定文字列を含む入力先では、打鍵途中の読みで左文脈の先頭が押し出される。
        return before.count >= start.count && (start + reading).contains(before)
    }

    func moving(by offset: Int) -> (context: Self, utf16Offset: Int) {
        let lhs = left ?? ""
        let rhs = right ?? ""
        let moved = offset < 0 ? lhs.suffix(-offset) : rhs.prefix(offset)
        let delta = moved.count
        let before = offset < 0 ? String(lhs.dropLast(delta)) : lhs + moved
        let after = offset < 0 ? moved + rhs : String(rhs.dropFirst(delta))
        let target = Self(left: before, selection: nil, right: after, documentIdentifier: documentIdentifier)
        let units = moved.utf16.count
        return (target, units == 0 ? offset.signum() : offset < 0 ? -units : units)
    }

    func lineOffset(down: Bool) -> Int {
        let lhs = left ?? ""
        let rhs = right ?? ""
        let column = lhs.reversed().prefix { !$0.isNewline }.count
        if down {
            let remaining = rhs.prefix { !$0.isNewline }.count
            guard remaining < rhs.count else { return max(1, remaining) }
            let next = rhs.dropFirst(remaining + 1).prefix { !$0.isNewline }.count
            return remaining + 1 + min(column, next)
        }
        guard column < lhs.count else { return -max(1, column) }
        let previous = lhs.dropLast(column + 1).reversed().prefix { !$0.isNewline }.count
        return -(max(previous, column) + 1)
    }
}

@MainActor
protocol KeyboardDocument {
    var context: DocumentContext { get }
    var contextMayIncludeMark: Bool { get }
    func prepareToReplaceMark()
    func mark(_ text: String, cursor: Int)
    func commit()
    func insert(_ text: String)
    func deleteBackward()
    func moveCursor(byUTF16Offset offset: Int)
}

extension KeyboardDocument {
    var contextMayIncludeMark: Bool { true }
    func prepareToReplaceMark() {}

    func mark(_ text: String) {
        mark(text, cursor: text.utf16.count)
    }
}

final class PendingDocumentChange {
    private let origin: DocumentContext
    private var intermediate: [DocumentContext] = []
    var atCapacity: Bool { intermediate.count == 32 }
    private let undo: (base: DocumentContext, text: String, reading: String)?
    private(set) var target: DocumentContext
    var timedOut = false

    init(origin: DocumentContext, target: DocumentContext, undoing commit: (text: String, reading: String)? = nil) {
        self.origin = origin
        self.target = target
        self.undo = commit.map { (target, $0.text, $0.reading) }
    }

    func advance(to next: DocumentContext) {
        guard target != next else { return }
        if atCapacity { intermediate.removeFirst() }
        intermediate.append(target)
        target = next
        timedOut = false
    }

    func inTransit(_ current: DocumentContext, marking text: String = "", reading: String = "") -> Bool {
        guard current.documentIdentifier == target.documentIdentifier else { return false }
        if current.selection != nil {
            return current == origin && (intermediate.first ?? target) == origin.inserting("")
        }
        if current == origin || isUndoInProgress(current) { return true }
        return intermediate.contains { match($0, in: current, marking: text, reading: reading) != nil }
    }

    private func isUndoInProgress(_ current: DocumentContext) -> Bool {
        guard let undo, current.right == undo.base.right, let before = current.left else { return false }
        if undo.base.matches(current, marking: undo.reading) { return true }
        let start = undo.base.left ?? ""
        if before.hasPrefix(start), undo.text.hasPrefix(before.dropFirst(start.count)) { return true }
        // 左文脈が一定長に切り詰められる入力先では、削除するたびに表示範囲が左へずれる。
        guard before.count == start.count, let committed = origin.left,
              committed.count < start.count + undo.text.count else { return false }
        return (start + undo.text).contains(before)
    }

    func resolve(_ current: DocumentContext, marking text: String, reading: String) -> DocumentContext? {
        guard current.documentIdentifier == target.documentIdentifier, current.selection == nil else { return nil }
        if current == target || target.left == nil { return current }
        if target == undo?.base { return target.matches(current, marking: text, reading: reading) ? target : nil }
        guard current != origin, !intermediate.contains(current), !isUndoInProgress(current) else { return nil }
        return match(target, in: current, marking: text, reading: reading)
    }

    private func match(_ expected: DocumentContext, in current: DocumentContext,
                       marking text: String, reading: String) -> DocumentContext? {
        if expected == current { return current }
        let before = current.left ?? ""
        let after = current.right ?? ""
        let start = expected.left ?? ""
        let end = expected.right ?? ""
        guard after == end || (after.count == (origin.right ?? "").count &&
            (after.hasPrefix(end) || (!after.isEmpty && end.hasPrefix(after)))) else { return nil }
        if !text.isEmpty && expected.matches(current, marking: text, reading: reading) { return expected }
        func matches(_ prefix: Substring) -> Bool {
            if prefix == start { return true }
            guard prefix.hasSuffix(start) || (!prefix.isEmpty && start.hasSuffix(prefix)) else { return false }
            let width = (origin.left ?? "").count
            return before.count == width || prefix.count == width ||
                (width < prefix.count && prefix.count < start.count)
        }
        if !text.isEmpty, before.hasSuffix(text) {
            let prefix = before.dropLast(text.count)
            if matches(prefix) {
                return DocumentContext(left: String(prefix), selection: nil, right: current.right,
                                       documentIdentifier: current.documentIdentifier)
            }
        }
        return matches(before[...]) ? current : nil
    }
}
