import Foundation

enum KeyboardLayout: Equatable, Sendable {
    case kana, numbers, alphabet

    var title: String {
        switch self {
        case .kana: "かな"
        case .numbers: "☆123"
        case .alphabet: "ABC"
        }
    }
}

enum AlphabetLayout: Int, Codable, CaseIterable, Sendable {
    case qwerty, twelveKey
}

enum Keycap: Sendable {
    case kana(FlickKey), literal(FlickKey), change(KeyboardLayout, right: KeyboardLayout? = nil)
    case modifier, shift, globe, delete, space, enter

    func title(shifted: Bool, canUndo: Bool, composing: Bool) -> String {
        switch self {
        case let .kana(key): key.center
        case let .literal(key): shifted ? key.center.uppercased() : key.center
        case let .change(layout, _): layout.title
        case .modifier: canUndo ? "取り消し" : "小゛゜"
        case .shift: "⇧"
        case .globe: "地球儀"
        case .delete: "⌫"
        case .space: "空白"
        case .enter: composing ? "確定" : "改行"
        }
    }

    func preview(_ direction: FlickDirection, shifted: Bool) -> String? {
        switch self {
        case let .literal(key): shifted ? key.text(for: direction)?.uppercased() : key.text(for: direction)
        case let .kana(key): key.text(for: direction)
        case let .change(_, right): direction == .right ? right?.title : nil
        case .modifier:
            switch direction {
            case .left: "゛"
            case .top: "小"
            case .right: "゜"
            case .bottom: "清音"
            }
        default: nil
        }
    }
}

struct KeySlot: Sendable {
    let cap: Keycap
    let bounds: CGRect

    init(_ cap: Keycap, _ column: CGFloat, _ row: Int, width: CGFloat = 2, height: CGFloat = 1) {
        self.cap = cap
        bounds = CGRect(x: column, y: CGFloat(row), width: width, height: height)
    }
}

enum KeyboardPage {
    case kana, numbers, twelveKey, qwerty

    var keys: [KeySlot] {
        switch self {
        case .kana: Self.japanese
        case .numbers: Self.numbersPage
        case .twelveKey: Self.letters
        case .qwerty: Self.full
        }
    }

    private static let faces = FlickKey(center: "(^_^)", left: "(>_<)", top: "(・ω・)", right: "(^o^)/", bottom: "m(_ _)m")

    private static func grid(_ rows: [[FlickKey]], next: Keycap, side: Keycap,
                             kana: Bool = false) -> [KeySlot] {
        var keys = [KeySlot(next, 0, 0), KeySlot(.literal(faces), 0, 1),
                    KeySlot(side, 0, 2), KeySlot(.globe, 0, 3),
                    KeySlot(.delete, 8, 0), KeySlot(.space, 8, 1), KeySlot(.enter, 8, 2, height: 2)]
        for (row, line) in rows.enumerated() {
            for (index, key) in line.enumerated() {
                let x = 4 - line.count + index
                keys.append(KeySlot(kana ? .kana(key) : .literal(key), CGFloat(2 * x), row))
            }
        }
        return keys
    }

    private static let japanese = grid(FlickKey.japanese, next: .change(.alphabet, right: .numbers),
                                       side: .modifier, kana: true)
    private static let numbersPage = grid([
        [.init(center: "1", left: "☆", top: "♪", right: "→"),
         .init(center: "2", left: "¥", top: "$", right: "€"),
         .init(center: "3", left: "%", top: "°", right: "#")],
        [.init(center: "4", left: "○", top: "*", right: "・"),
         .init(center: "5", left: "+", top: "×", right: "÷"),
         .init(center: "6", left: "<", top: "=", right: ">")],
        [.init(center: "7", left: "「", top: "」", right: ":"),
         .init(center: "8", left: "〒", top: "々", right: "〆"),
         .init(center: "9", left: "^", top: "|", right: "\\")],
        [.init(center: "(", left: ")", top: "[", right: "]"),
         .init(center: "0", left: "〜", top: "…", right: "∞"),
         .init(center: ".", left: ",", top: "-", right: "/")]
    ], next: .change(.kana), side: .change(.alphabet))

    private static let letters = grid([
        [.init(center: "@", left: "#", top: "/", right: "&", bottom: "_"),
         .init(center: "a", left: "b", top: "c"), .init(center: "d", left: "e", top: "f")],
        [.init(center: "g", left: "h", top: "i"), .init(center: "j", left: "k", top: "l"),
         .init(center: "m", left: "n", top: "o")],
        [.init(center: "p", left: "q", top: "r", right: "s"), .init(center: "t", left: "u", top: "v"),
         .init(center: "w", left: "x", top: "y", right: "z")],
        [.init(center: "'", left: "\"", top: "(", right: ")"),
         .init(center: "-", left: "_", top: "+", right: "="),
         .init(center: ".", left: ",", top: "?", right: "!", bottom: ":")]
    ], next: .change(.kana, right: .numbers), side: .shift)

    private static let full: [KeySlot] = {
        var keys = [KeySlot(.shift, 0, 2, width: 1.5), KeySlot(.delete, 8.5, 2, width: 1.5),
                    KeySlot(.change(.numbers), 0, 3, width: 1.6), KeySlot(.globe, 1.6, 3, width: 1.2),
                    KeySlot(.change(.kana), 2.8, 3, width: 1.4), KeySlot(.space, 4.2, 3, width: 3),
                    KeySlot(.literal(.init(center: ".", left: ",", top: "@", right: "?", bottom: "!")),
                            7.2, 3, width: 1), KeySlot(.enter, 8.2, 3, width: 1.8)]
        for (row, line) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            let offset = CGFloat(10 - line.count) / 2
            for (column, letter) in line.enumerated() {
                let key = FlickKey(center: String(letter))
                keys.append(KeySlot(.literal(key), offset + CGFloat(column), row, width: 1))
            }
        }
        return keys
    }()
}

extension KeyboardSession {
    var page: KeyboardPage {
        switch layout {
        case .kana: .kana
        case .numbers: .numbers
        case .alphabet: personal.alphabetLayout == .twelveKey ? .twelveKey : .qwerty
        }
    }

    func press(_ cap: Keycap, flick: FlickDirection?, shifted: Bool = false) {
        switch cap {
        case let .kana(key): press(.flick(key, flick))
        case let .literal(key):
            if let text = key.text(for: flick) {
                press(.literal(shifted ? text.uppercased() : text))
            }
        case let .change(layout, right):
            if flick == nil { press(.layout(layout)) }
            if flick == .right, let right { press(.layout(right)) }
        case .modifier: press(.modify(flick))
        case .delete: press(.delete)
        case .space: press(.space)
        case .enter: press(reading.isEmpty ? .newline : .commit)
        case .shift, .globe: break
        }
    }

    func dragTrackpad(from anchor: CGPoint, to point: CGPoint) -> CGPoint {
        let rows = Int((point.y - anchor.y) / 36)
        let columns = Int((point.x - anchor.x) / 9)
        for _ in 0..<abs(rows) { moveCursorByLine(down: rows > 0) }
        if columns != 0 { moveCursor(by: columns) }
        return CGPoint(x: anchor.x + CGFloat(columns) * 9, y: anchor.y + CGFloat(rows) * 36)
    }
}
