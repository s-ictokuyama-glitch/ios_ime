# 個人用 iOS 日本語 IME

自分の iPhone（8GB RAM 世代）専用に設計した、完全オンデバイス・文脈考慮型の日本語入力キーボードプロジェクトです。

## iPhone で試す

1. このリポジトリに書き込み権限のあるアカウントで GitHub にログインします。[Unsigned PersonalIME](https://github.com/s-ictokuyama-glitch/ios_ime/actions/workflows/build-ipa.yml) で成功した実行の **Summary** を開きます。
   - iPhone では Safari で未公開リリースのリンクを開き、**Assets** の `PersonalIME.ipa` を「ファイル」に保存します。
   - Windows では認証済みの GitHub CLI で **Summary** の `gh release download` コマンドを実行します。取得した `PersonalIME.ipa` を iPhone に転送します。
2. SideStore または AltStore でファイルを選び、`Keyboard` 拡張を残して署名・インストールします。アプリと拡張で 2 App ID を使います。
3. **設定 → 一般 → キーボード → キーボード → 新しいキーボードを追加** で **PersonalIME** を追加します。追加した項目を開き、フルアクセスを許可します。
4. **PersonalIME** の試し入力欄で地球儀キーを長押しし、**PersonalIME** に切り替えます。「か」「な」をタップし、**確定** を押します。確定した「かな」の後ろに「か」の左フリックで「き」が入ることを確認します。

## Linux で検証する

Swift 6.1 以上と Python 3 を使います。プッシュと PR では Linux CI が次の検証を実行します。

```sh
bash scripts/check_no_network.sh
python3 scripts/check_guards.py
swiftc -frontend -parse Keyboard/*.swift MainApp/*.swift
swift test -c release
```

外部通信の静的検査はソース内の禁止 API 参照を検出します。配布物は `python3 scripts/check_ipa.py PersonalIME.ipa` で確認できます。新しいビルドが必要なときだけ `gh workflow run build-ipa.yml --ref main` を実行します。

## 取り込んだコード

[azooKey の e5c31f1](https://github.com/azooKey/azooKey/tree/e5c31f1ea17f5c01da19995b7828dc894fbadc29) から `FlickDirection`、`FlickJapaneseCustard` のかな配列、拡張の `Info.plist` を取り込み、個人用に変更しました。[MIT ライセンス](LICENSE.azooKey) をアプリにも同梱します。

## ドキュメント一覧

- [GLOSSARY.md](./GLOSSARY.md): ドメイン用語の定義集
- [docs/PLAN.md](./docs/PLAN.md): アーキテクチャ設計・メモリ予算・UI仕様・評価基盤・段階的実装計画
- アーキテクチャ決定記録（ADR）:
  - [0001: Keyboard Extension 単一プロセス内での完全オンデバイス推論](./docs/adr/0001-in-extension-on-device-inference.md)
  - [0002: azooKey フォーク基盤と非公開リポジトリ向け分離 CI + SideStore/AltStore 配布](./docs/adr/0002-azookey-fork-with-ci-sideloading.md)
  - [0003: zenz-v3.5-xsmall + ZenzBackend v4 の先行統合と MCK-Bench 評価ゲートによる段階的モデル改善](./docs/adr/0003-staged-zenz-v35-with-mck-bench-gate.md)
  - [0004: 無償 Apple ID サイドロードに備えた Keyboard Extension 自己完結ストレージ](./docs/adr/0004-extension-self-contained-storage-fallback.md)
  - [0005: フルアクセス有効化と CI 静的検査による外部通信ゼロ保証の両立](./docs/adr/0005-open-access-with-ci-enforced-zero-network.md)
