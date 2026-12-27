import Foundation

struct DocumentContext: Hashable {
    let left: String?
    let selection: String?
    let right: String?
    let documentIdentifier: UUID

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
    func mark(_ text: String, cursor: Int)
    func commit()
    func insert(_ text: String)
    func deleteBackward()
    func moveCursor(byUTF16Offset offset: Int)
}

extension KeyboardDocument {
    func mark(_ text: String) {
        mark(text, cursor: text.utf16.count)
    }
}

final class CursorMove {
    private let origin: DocumentContext
    private var intermediate: Set<DocumentContext> = []
    private(set) var target: DocumentContext
    var timedOut = false

    init(origin: DocumentContext, target: DocumentContext) {
        self.origin = origin
        self.target = target
    }

    func advance(to next: DocumentContext) {
        intermediate.insert(target)
        target = next
    }

    func inTransit(_ current: DocumentContext) -> Bool {
        current == origin || intermediate.contains(current)
    }

    func resolve(_ current: DocumentContext, marking reading: String) -> DocumentContext? {
        guard current.documentIdentifier == target.documentIdentifier,
              current.selection?.isEmpty != false else { return nil }
        let before = current.left ?? ""
        let after = current.right ?? ""
        let start = target.left ?? ""
        let end = target.right ?? ""
        if before == start && after == end { return current }
        guard !inTransit(current) else { return nil }
        guard after.hasPrefix(end) || (!after.isEmpty && end.hasPrefix(after)) else { return nil }
        func matches(_ prefix: String) -> Bool {
            guard prefix.hasSuffix(start) || (!prefix.isEmpty && start.hasSuffix(prefix)) else { return false }
            if prefix == start || after == end { return true }
            return prefix.count == (origin.left ?? "").count && after.count == (origin.right ?? "").count
        }
        if !reading.isEmpty, before.hasSuffix(reading) {
            let prefix = String(before.dropLast(reading.count))
            if matches(prefix) {
                return DocumentContext(left: prefix, selection: nil, right: current.right,
                                       documentIdentifier: current.documentIdentifier)
            }
        }
        return matches(before) ? current : nil
    }
}
