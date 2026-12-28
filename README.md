# 個人用 iOS 日本語 IME

自分の iPhone（8GB RAM 世代）専用に設計した、完全オンデバイス・文脈考慮型の日本語入力キーボードプロジェクトです。

## iPhone で試す

ソースコードは公開しています。未署名 IPA は、書き込み権限のある担当者が対象の変更を確認して `gh workflow run build-ipa.yml --ref main` を実行したときに未公開リリースへ保存します。個人の入力や設定の JSON は GitHub に投稿しないでください。

1. このリポジトリに書き込み権限のあるアカウントで GitHub にログインします。[Unsigned PersonalIME](https://github.com/s-ictokuyama-glitch/ios_ime/actions/workflows/build-ipa.yml) で成功した実行の **Summary** を開きます。
   - iPhone では Safari で未公開リリースのリンクを開き、**Assets** の `PersonalIME.ipa` を「ファイル」に保存します。
   - Windows では認証済みの GitHub CLI で **Summary** の `gh release download` コマンドを実行します。取得した `PersonalIME.ipa` を iPhone に転送します。
2. SideStore または AltStore でファイルを選び、`Keyboard` 拡張を残して署名・インストールします。アプリと拡張で 2 App ID を使います。
3. **設定 → 一般 → キーボード → キーボード → 新しいキーボードを追加** で **PersonalIME** を追加します。追加した項目を開き、フルアクセスを許可します。
4. **PersonalIME** の試し入力欄で地球儀キーを長押しし、**PersonalIME** に切り替えます。「か」「な」と続けて打つと読み確認バーに「かな」と表示されます。指を止めて候補を選び、**確定** を押します。
5. 「川にかかる」の直後に「はし」と打ちます。一次変換に続いて文脈補正が終わったら「橋」を確定します。左文脈を「ご飯を食べるために使う一膳の」に変えると「箸」が出ます。歯車で待ち時間やモデルを選び、現在と起動後ピークのメモリ使用量を比較できます。

[キー操作の手順](docs/keyboard.md) では、確定直後の取り消し、空白の長押しによるカーソル移動、英数字の入力を試せます。[遅延ライブ変換と誤打鍵補正の確認手順](docs/live-conversion.md) では、元の読みと補正箇所の見方や句読点単打確定を試せます。

候補を長押しすると、先頭固定や補正ブロックを設定できます。歯車の「個人」では分野・話題・文体・表記の好みを編集できます。[候補と個人プロファイルの使い方](docs/candidates.md) を参照してください。

再署名や再インストールの前に、歯車の「保存と復元」で JSON をコピーしてください。[ユーザー辞書、保存先と復元の手順](docs/storage.md) を参照してください。

## Linux で検証する

Swift 6.1 以上、Python 3.12、C++17、CMake、curl、tar、patch を使います。最初のビルドでは、固定した版の辞書・モデル・単語ベクトル・評価用ファイルと依存ソースを取得します。ダウンロード用の Python コードはキーボードに組み込みません。プッシュと PR では Linux CI が次を実行します。

```sh
bash scripts/check_no_network.sh
python3 scripts/check_guards.py
python3 scripts/prepare.py --bench
bash scripts/check_engine.sh
swiftc -frontend -parse Keyboard/*.swift MainApp/*.swift
swift test -c release
swift build -c release --product ime-bench
python3 scripts/check_sources.py .build/checkouts/*/Sources
python3 scripts/check_conversion.py
python3 scripts/evaluate.py --check-stage1
python3 scripts/check_stage2.py
```

変換結果は `.bench/stage1/results.jsonl`、採点結果は `.bench/stage1/scores.json` に保存されます。[Stage 1 の比較と追試手順](docs/stage1.md) に旧世代との比較、速度測定、実機での確認項目をまとめています。

[Stage 2 の弱点分析と追加学習](docs/stage2.md)では、MCK-Bench 400 の誤答を分析し、Exner LM を使って公開コーパスから文脈補正の候補モデルを作ります。Linux CPU と Google Colab の手順を用意しました。CI では誤答分析、重複検査、ノートブックの生成を確認します。

外部通信の静的検査はソース内の禁止 API 参照を検出します。配布物は `python3 scripts/check_ipa.py PersonalIME.ipa --engine` で確認できます。新しいビルドが必要なときだけ `gh workflow run build-ipa.yml --ref main` を実行します。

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
  - [0006 公開リポジトリでの手動ビルドと未公開リリース](./docs/adr/0006-public-repository-manual-ipa.md)
