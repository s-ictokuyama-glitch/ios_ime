enum KanaModifier {
    private struct Forms: Sendable {
        let plain: Character
        let voiced: Character?
        let semiVoiced: Character?
        let small: Character?
        let next: Character
    }

    private static let forms: [Character: Forms] = {
        var result = [Character: Forms]()
        func add(_ plain: Character, voiced: Character? = nil,
                 semiVoiced: Character? = nil, small: Character? = nil) {
            let cycle = [plain, voiced, semiVoiced, small].compactMap { $0 }
            for (index, character) in cycle.enumerated() {
                result[character] = Forms(plain: plain, voiced: voiced, semiVoiced: semiVoiced,
                                          small: small, next: cycle[(index + 1) % cycle.count])
            }
        }
        for (plain, small) in zip("あいえおやゆよわ", "ぁぃぇぉゃゅょゎ") {
            add(plain, small: small)
        }
        for (plain, voiced) in zip("かきくけこさしすせそたちてと", "がぎぐげござじずぜぞだぢでど") {
            add(plain, voiced: voiced)
        }
        add("つ", voiced: "づ", small: "っ")
        add("う", voiced: "ゔ", small: "ぅ")
        add("は", voiced: "ば", semiVoiced: "ぱ")
        add("ひ", voiced: "び", semiVoiced: "ぴ")
        add("ふ", voiced: "ぶ", semiVoiced: "ぷ")
        add("へ", voiced: "べ", semiVoiced: "ぺ")
        add("ほ", voiced: "ぼ", semiVoiced: "ぽ")
        return result
    }()

    static func replacement(for character: Character, direction: FlickDirection?) -> Character? {
        guard let forms = forms[character] else { return nil }
        switch direction {
        case .left: return forms.voiced
        case .right: return forms.semiVoiced
        case .top: return forms.small
        case .bottom: return forms.plain
        case nil: return forms.next
        }
    }
}
