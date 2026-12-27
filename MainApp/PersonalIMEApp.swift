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
                    Text("「か」「な」の順にタップし、「確定」を押します。「か」を左にフリックすると「き」を入力できます。")
                }

                Section("キーボードを追加") {
                    Label("「設定」で「一般」→「キーボード」→「キーボード」を開きます。", systemImage: "1.circle")
                    Label("「新しいキーボードを追加」から「PersonalIME」を選びます。", systemImage: "2.circle")
                    Label("この画面の入力欄をタップし、地球儀キーを長押しして「PersonalIME」を選びます。", systemImage: "3.circle")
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
