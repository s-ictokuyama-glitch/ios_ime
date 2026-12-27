import SwiftUI

@main
struct PersonalIMEApp: App {
    var body: some Scene {
        WindowGroup {
            InputGuide()
        }
    }
}

private struct InputGuide: View {
    @State private var sample = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ここをタップ", text: $sample, axis: .vertical)
                        .lineLimit(3...6)
                        .font(.title3)
                        .focused($isTyping)
                        .autocorrectionDisabled()
                } header: {
                    Text("試し入力")
                } footer: {
                    Text("「か」「な」と続けて打ち、読み確認バーの「かな」を確認します。候補を選んで「確定」を押し、直後に「取り消し」を押すと「かな」に戻ります。")
                }

                Section("キーボードを追加") {
                    Label("「設定」で「一般」→「キーボード」→「キーボード」を開きます。", systemImage: "1.circle")
                    Label("「新しいキーボードを追加」から「PersonalIME」を選びます。", systemImage: "2.circle")
                    Label("この画面の入力欄をタップし、地球儀キーを長押しして「PersonalIME」を選びます。", systemImage: "3.circle")
                }
                Section("キー操作") {
                    Label("左上の「ABC」を押すと英字、右にフリックすると数字に切り替わります。", systemImage: "textformat.abc")
                    Label("空白を長押しし、文字が消えたら指を動かしてカーソルを移動します。", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
            }
            .navigationTitle("PersonalIME")
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if isTyping {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる") { isTyping = false }
                    }
                }
            }
        }
    }
}
