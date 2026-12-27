struct FlickKey: Sendable {
    let center: String
    let variations: [FlickDirection: String]

    init(center: String, left: String, top: String, right: String, bottom: String? = nil) {
        self.center = center
        let directions: [FlickDirection] = [.left, .top, .right, .bottom]
        variations = Dictionary(uniqueKeysWithValues: zip(directions, [left, top, right, bottom]))
            .compactMapValues { $0 }
    }

    func text(for direction: FlickDirection?) -> String? {
        guard let direction else { return center }
        return variations[direction]
    }

    static let japanese: [[Self]] = [
        [
            .init(center: "あ", left: "い", top: "う", right: "え", bottom: "お"),
            .init(center: "か", left: "き", top: "く", right: "け", bottom: "こ"),
            .init(center: "さ", left: "し", top: "す", right: "せ", bottom: "そ")
        ],
        [
            .init(center: "た", left: "ち", top: "つ", right: "て", bottom: "と"),
            .init(center: "な", left: "に", top: "ぬ", right: "ね", bottom: "の"),
            .init(center: "は", left: "ひ", top: "ふ", right: "へ", bottom: "ほ")
        ],
        [
            .init(center: "ま", left: "み", top: "む", right: "め", bottom: "も"),
            .init(center: "や", left: "「", top: "ゆ", right: "」", bottom: "よ"),
            .init(center: "ら", left: "り", top: "る", right: "れ", bottom: "ろ")
        ],
        [
            .init(center: "わ", left: "を", top: "ん", right: "ー"),
            .init(center: "、", left: "。", top: "？", right: "！")
        ]
    ]
}
