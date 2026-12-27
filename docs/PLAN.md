# 個人用 iOS 日本語入力キーボード 設計・実装計画書

本書は、iPhone 標準キーボードの漢字変換精度に対する不満を解消するため、個人の iPhone 実機専用に構築する日本語入力キーボードの設計と実装計画を定める。用語は [GLOSSARY.md](../GLOSSARY.md) に準拠し、設計判断の背景は `docs/adr/` 配下の ADR に記録する。

## 1. 目標と設計前提

- **対象端末**: 8GB RAM 世代の iPhone（iPhone 15 Pro / 16 / 17 シリーズ以降、iOS 17 以上）。
- **実行境界**: 辞書引き・**一次変換**・ニューラル言語モデルによる**文脈補正**をすべて `Keyboard` 拡張の単一プロセス内で完結させる（[ADR 0001](./adr/0001-in-extension-on-device-inference.md)）。外部通信は一切行わない。
- **開発・配布環境**: 手元に Mac を持たない Windows 環境から非公開 GitHub リポジトリで開発する。日常テストと精度評価は Linux ランナーで実行し、未署名 `.ipa` 生成のみ `macos-15` ランナーで実行して SideStore または AltStore（無償 Apple ID）から実機へ導入する（[ADR 0002](./adr/0002-azookey-fork-with-ci-sideloading.md)）。
- **操作体験の指針**: キーボード面の配列と指の操作感は iPhone 標準の 12 キー日本語かなキーボードを忠実に再現し、変換エンジン・**遅延ライブ変換**・候補バーの制御には `Mozkey`・`azooKey`・`MCK-Bench` の知見を統合する。

## 2. システムアーキテクチャとメモリ予算

### 2.1 コンポーネント構成

```mermaid
flowchart TD
    Touch["12キーフリック / サブ配列入力"] --> InputSM["遅延ライブ変換ステートマシン"]
    Proxy["UITextDocumentProxy (左文脈 / 右文脈取得)"] --> InputSM
    InputSM --> Draft["一次変換エンジン (LOUDS辞書 + 個人5-gram)"]
    Draft --> Refine["文脈補正エンジン (ZenzBackend v4 + zenz-v3.5-xsmall)"]
    Refine --> Filter["候補制御フィルタ (先頭固定 / 補正ブロック / 絵文字抑止)"]
    Storage["二段ストレージ (App Group -> 拡張ローカルフォールバック)"] --> Draft
    Storage --> Refine
    Storage --> Filter
    Filter --> Strip["読み確認バー + 候補バーUI"]
    Filter --> Commit["markedText更新 / 句読点単打確定"]
```

### 2.2 Keyboard Extension メモリ予算（`phys_footprint`）

iOS の Jetsam によるキーボード強制終了を防ぐため、拡張プロセスの常駐 `phys_footprint` を常時 **42MB 以下**（ピーク警告閾値 **48MB**）に収める。

| 領域 | 予算目安 | 制御方針 |
| --- | --- | --- |
| UI・タッチ制御・触覚生成 | 10〜12MB | 画像アセット最小化、ビュー再利用、事前準備済み `UIImpactFeedbackGenerator` の単一保持 |
| 辞書・LOUDS・個人 5-gram | 10〜12MB | `AzooKeyKanaKanjiConverter` の LOUDS キャッシュ上限設定を有効化 |
| 推論ランタイム・KV キャッシュ | 12〜16MB | `ZenzaiCPU`（CPU 2 スレッド、Metal 不使用）、最大系列長 256 トークン、GQA（KV 2 ヘッド） |
| モデル重みファイル（GGUF） | 4〜8MB（ダーティ分） | `zenz-v3.5-xsmall` を `mmap` で読み取り専用マッピング（初期標準は `Q5_K_M` 約 24MB、8GB RAM 実機で `Q8_0` 58.4MB の安定性も実測比較） |

キーボード内の設定パネルに `task_info`（`TASK_VM_INFO`）から取得した現在の `phys_footprint` と起動後ピーク値を表示する自己計測メーターを組み込み、Xcode Instruments なしでも実機上でメモリ余裕を検証できるようにする。

## 3. 変換パイプラインと遅延ライブ変換

### 3.1 状態遷移（フリックのみ ＋ 遅延ライブ変換 ＋ 句読点単打確定）

12 キーかな入力は「フリックのみ」（同キー連打によるトグル文字巡回なし）を標準とする。同段連打の待機時間をゼロにし、短いデバウンスで**遅延ライブ変換**を起動する。

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> ComposingRaw: かなフリック打鍵
    ComposingRaw --> ComposingRaw: 連続打鍵 (デバウンスタイマー再設定)
    ComposingRaw --> DraftConverted: 打鍵停止 (初期値180ms) または文節境界
    DraftConverted --> ContextRefined: ZenzBackend v4 非同期推論完了
    DraftConverted --> ComposingRaw: 追加打鍵 (推論キャンセル)
    ContextRefined --> ComposingRaw: 追加打鍵
    ComposingRaw --> Committed: 句読点 (、。？！) 単打 / 確定キー
    DraftConverted --> Committed: 句読点 (、。？！) 単打 / 確定キー
    ContextRefined --> Committed: 句読点 (、。？！) 単打 / 確定キー
    Committed --> ComposingRaw: 直後の「取り消し」タップで元の読みへ復元
    Committed --> Idle: 次の入力待ち (確定文を左文脈へ追加)
```

### 3.2 文脈補正・誤打鍵補正・出力ガード

1. **文脈と履歴の注入**: `ZenzBackend v4`（`ZenzaiV3DependentMode`）に対し、`UITextDocumentProxy` から取得した**左文脈**・**右文脈**、セッション内の直近**訂正履歴**（Nagamochi 互換形式）、およびユーザー設定の**個人プロファイル**（`profile`・`topic`・`style`・`preference`）を渡す。
2. **誤打鍵補正の自動適用**: フリック入力で頻発する濁点・半濁点・小書き抜け（例: `きよう` と `きょう`）や隣接方向への打ち損じについて、**左文脈**との整合スコアが元の読みを大きく上回る場合は、**遅延ライブ変換**の第 1 候補にも**誤打鍵補正**を自動適用する。
3. **Mozkey 流の出力ガード**:
   - **絵文字自動混入の禁止**: 読みに直接対応する絵文字変換を明示選択した場合を除き、**遅延ライブ変換**の第 1 候補へ絵文字が混入することを禁止する。
   - **先頭固定の強制適用**: 該当する読みに**先頭固定**エントリが存在する場合は、統計スコアや言語モデル出力より常に優先して第 1 候補に配置する。
   - **補正ブロックの除外**: 過去にユーザーが拒否した（読み・誤変換表記）ペアが**補正ブロック**に登録されている場合、候補リストから除外または下位へ降格する。

## 4. UI/UX 設計（iPhone 標準 12 キー再現 ＋ 候補バー拡張）

### 4.1 キーボード面（iPhone 標準かな配列互換）

```text
+-------------------------------------------------------+
| [状態: 文脈] きょうはいいてんき  (誤打鍵補正箇所は強調) | <- 読み確認バー
+-------------------------------------------------------+
| [今日はいい天気] [今日は良い天気] [きょうは...] [⚙]   | <- 候補バー (長押しで固定/ブロック)
+-------------------------------------------------------+
|  [☆123/ABC] |   あ   |   か   |   さ   |   [削除 ⌫]   |
|  [  ^_^   ] |   た   |   な   |   は   |   [ 空白  ]  | <- 長押しでカーソルトラックパッド
|  [小゛゜/取消]|   ま   |   や   |   ら   |   [改行/確定]|
|  [   🌐   ] |        |   わ   | 、。？！|              | <- 、。？！は句読点単打確定
+-------------------------------------------------------+
```

- **濁点・小書き・取り消しキー**: 入力中はタップで濁点・半濁点・小書きを順送り（フリック方向指定も可）し、確定直後（**句読点単打確定**および**誤打鍵補正**を含む確定の直後）は iPhone 標準同様に **取り消し** キーへ切り替わり、1 タップで確定を取り消して元のひらがな**未確定文字列**へ戻す。
- **空白キー長押しカーソル移動**: 空白キーの長押しでキー面全体をトラックパッド化し、自由なカーソル移動を提供する。カーソル移動後は移動先の**左文脈**と**右文脈**を再取得する。
- **内蔵サブ配列**: 同一拡張プロセス内に「12 キー数字・記号フリック（`☆123`）」と「英字配列（QWERTY 英字および 12 キー ABC を設定で選択可）」を内蔵する。地球儀キーで別キーボードプロセスへ遷移せずに英数字を混在入力できるため、**左文脈**と**訂正履歴**が途切れない。
- **触覚フィードバック**: フルアクセス有効化（[ADR 0005](./adr/0005-open-access-with-ci-enforced-zero-network.md)）を前提に、事前 `prepare()` 済みの `UIImpactFeedbackGenerator(style: .light)` で遅延のない打鍵振動を鳴らす。

### 4.2 読み確認バーと候補長押しメニュー

- **読み確認バー**: iOS のテキスト欄にはインラインのルビ表示 API がないため、候補バー最上段のスリムな領域に元の読みと変換段階バッジ（`入力中`・`一次`・`文脈…`・`文脈`）を表示する。**誤打鍵補正**によって読みが補われた文字はハイライト表示し、意図しない補正にすぐ気づけるようにする。
- **候補長押しコンテキストメニュー**: 候補チップの長押しで以下の操作を即座に実行できる。
  1. **この読みで先頭に固定**（**先頭固定**への登録・解除）
  2. **この補正をブロック**（**補正ブロック**への登録と候補リストの即時更新）
  3. **学習履歴から削除**

## 5. ストレージ・バックアップ・プライバシー保証

### 5.1 二段フォールバックストレージ（[ADR 0004](./adr/0004-extension-self-contained-storage-fallback.md)）

無償 Apple ID による SideStore / AltStore 再署名で App Group が無効化された場合でも機能停止しないよう、`StorageProvider` を以下の優先順で初期化する。

1. App Group 共有ディレクトリへのテスト書き込みが成功すれば共有領域を使用する。
2. 失敗した場合は Keyboard Extension ローカルの `Library/Application Support/PersonalIME/` へ自動フォールバックする。
3. **個人プロファイル**編集、**遅延ライブ変換**の待機時間（ms）調整、メモリ計測表示、および JSON バックアップ入出力はキーボード拡張内のミニ設定シートからも直接操作可能にする。

### 5.2 ワンタップ JSON バックアップ（7 日署名切れ対策）

ユーザー辞書・**先頭固定**・**補正ブロック**・**個人プロファイル**・個人 N-gram 学習履歴を単一のバージョニング付き JSON スキーマへシリアライズし、クリップボードまたはファイル書き出しで 1 タップ退避・復元できるようにする。万一 7 日署名の更新漏れでアプリ再インストールが必要になっても、退避 JSON をペーストするだけで全学習状態を復元できる。

### 5.3 CI による外部通信ゼロ保証（[ADR 0005](./adr/0005-open-access-with-ci-enforced-zero-network.md)）

フルアクセスを有効化する代わりに、`scripts/check_no_network.sh` を毎回の CI で実行し、`Keyboard/`・`AzooKeyCore/` および依存ターゲット内に `URLSession`、`NWConnection`、`CFNetwork`、`CFSocket`、`SCNetworkReachability` 等のネットワーク API 参照が存在しないことを検査する。違反が 1 件でもあればビルドを失敗させる。

## 6. MCK-Bench 評価基盤とモデル改善計画（[ADR 0003](./adr/0003-staged-zenz-v35-with-mck-bench-gate.md)）

### 6.1 自動ベンチマークパイプライン（Stage 1 評価ゲート）

`AzooKeyKanaKanjiConverter` の `CliTool`（Linux ビルド対応）を拡張し、以下の 2 ベンチマークを自動採点する `scripts/eval_benchmarks.py` を構築する。

- **MCK-Bench 400**（`xoughn/mck-bench`、8 分野・400 大問・931 文）: 各問題の `context` を**左文脈**として与え、`reading` を変換して上位候補リストを出力し、公式 `score.py` で大問正解率（同一読みの対照文すべてに正解して 1 点）と文単位正解率を算出する。
- **AJIMEE-Bench**（200 問）: 文脈あり／文脈なしの 1 位完全一致率を算出する。

| 段階 | 評価対象 | 合格ゲート・確認指標 |
| --- | --- | --- |
| Baseline | 現行 `zenz-v3.2-xsmall`（Q5_K_M, 21MB） | MCK-Bench 400 / AJIMEE-Bench の初期基準値を記録 |
| Stage 1 | `zenz-v3.5-xsmall`（Q5_K_M 約 24MB / Q8_0 58.4MB）+ `ZenzBackend v4` | Baseline 比での大問正解率向上、1 トークン推論 1ms 未満、実機 `phys_footprint` 42MB 以下 |
| Stage 2 | 弱点分野特化の蒸留・追加 SFT モデル（約 20〜30MB GGUF） | Stage 1 で誤答した同音異義語・複合語・補助かな書き大問の改善、他分野での退行なし |

### 6.2 Google Colab / クラウド GPU での Stage 2 蒸留手順

開発用の Windows PC にはローカル NVIDIA GPU がないため、Stage 2 の学習は Google Colab（L4 / A100）上で完結する再現スクリプトとして分離する。

1. **ベンチマーク非汚染コーパスの準備**: Wikipedia・国会会議録・公的文書など公開日本語テキストから、`MCK-Bench 400` および `AJIMEE-Bench` の問題文と重複しない文のみを抽出する。
2. **教師モデルによる対照ラベル生成**: Stage 1 の誤答傾向（同音異義語、複合語区切り、補助動詞のかな書き等）と同じ型を持つ文に対し、`xoughn/exner-lm`（297MB）を用いて文脈付き正解表記を付与する。
3. **小型モデルへの蒸留と GGUF 変換**: `Miwa-Keita/zenz-v3.5-xsmall` をベースに追加 SFT / 知識蒸留を行い、`azooKey/llama.cpp` フォークで `Q5_K_M`（および `Q8_0`）GGUF へ量子化して Stage 1 と同一の CLI ベンチマークで比較検証する。

## 7. 非公開リポジトリ向け CI/CD と実機導入フロー

非公開リポジトリにおける GitHub Actions `macos` ランナーの 10 倍分数消費を抑えるため、ワークフローを 2 本に分離する（[ADR 0002](./adr/0002-azookey-fork-with-ci-sideloading.md)）。

1. **`.github/workflows/ci-linux.yml`（`push` / `pull_request` 毎、`ubuntu-latest` 1 倍消費）**:
   - `scripts/check_no_network.sh` による外部通信コードゼロ検査
   - Swift 変換コア単体テスト（状態機械・**先頭固定**・**補正ブロック**・JSON シリアライズ）
   - `MCK-Bench 400` スモーク評価とスコア回帰チェック
2. **`.github/workflows/build-ipa.yml`（`workflow_dispatch` 手動実行および `v*` タグ時のみ、`macos-15` 10 倍消費）**:
   - `DerivedData` と SwiftPM / `ZenzBackend.xcframework` キャッシュの復元
   - `MainApp` と `Keyboard` の 2 ターゲットのみ（2 App ID 厳守）で `xcodebuild -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO` を実行
   - `Payload/MainApp.app` を圧縮して未署名 `PersonalIME.ipa` を生成し、Actions Artifact / GitHub Release に添付
   - Windows PC で `PersonalIME.ipa` をダウンロードし、SideStore または AltStore から iPhone 実機へ署名・インストールする

## 8. 段階的実装ロードマップ（検証可能な 6 フェーズ）

各フェーズは単独でビルド・検証可能な単位（PR）として順番に着地させる。

### Phase 1: フォーク基盤・分離 CI・未署名 `.ipa` パイプライン構築
- **実装内容**: `azooKey`（MIT）をベースとして取り込み、ターゲットを `MainApp` と `Keyboard` の 2 App ID に整理する。`scripts/check_no_network.sh`、`ci-linux.yml`、`build-ipa.yml` を作成する。
- **完了検証**: Linux CI がグリーンになり、手動実行した `build-ipa.yml` から生成された `PersonalIME.ipa` が SideStore / AltStore 経由で iPhone 実機にインストール・起動できること。

### Phase 2: `ZenzBackend v4` + `zenz-v3.5-xsmall` 統合と `MCK-Bench 400` 評価ハーネス
- **実装内容**: `AzooKeyKanaKanjiConverter` を `ZenzBackend v4`（**訂正履歴**・LOUDS キャッシュ上限対応）へ更新し、`zenz-v3.5-xsmall` 量子化モデル（`Q5_K_M`）を組み込む。`CliTool` を用いた `MCK-Bench 400` / `AJIMEE-Bench` 自動採点スクリプトを追加する。
- **完了検証**: CLI 上で `zenz-v3.2-xsmall` と `zenz-v3.5-xsmall` の `MCK-Bench 400` スコアおよび推論速度が定量出力され、`v3.5` の優位が確認できること。

### Phase 3: 二段フォールバックストレージ・JSON バックアップ・実機メモリメーター
- **実装内容**: App Group と拡張ローカルコンテナの自動フォールバック `StorageProvider`、ワンタップ JSON クリップボード退避／復元、および `phys_footprint` リアルタイム計測表示を実装する。
- **完了検証**: App Group 無効状態のテストケースで設定・辞書・学習の読み書きが完結し、8GB RAM iPhone 実機での連続入力時に `phys_footprint` が 42MB 以下（`Q5_K_M` 時）および `Q8_0` 比較時の実測値として確認できること。

### Phase 4: 遅延ライブ変換・句読点単打確定・誤打鍵補正・読み確認バー
- **実装内容**: デバウンス付き**遅延ライブ変換**ステートマシン、**句読点単打確定**、文脈連動の**誤打鍵補正**（第 1 候補自動適用＋絵文字自動混入禁止ガード）、および候補欄上部の**読み確認バー**（元の読み・補正ハイライト・変換段階バッジ）を実装する。
- **完了検証**: 状態遷移の単体テストがすべて通り、実機フリック連打中に**未確定文字列**のちらつきがなく、打鍵停止で**遅延ライブ変換**が発動し、`、。？！` 単打で**句読点単打確定**が動作すること。

### Phase 5: iPhone 標準 12 キーフリック忠実再現 UI と候補長押し制御
- **実装内容**: フリックのみ標準の iPhone 標準かな配列（`小゛゜` 順送り、確定直後の **取り消し** 復元、空白長押しトラックパッドカーソル移動、`☆123` / `ABC` 内蔵サブ配列、事前準備ハプティクス）を仕上げる。候補長押しメニュー（**先頭固定**・**補正ブロック**・履歴削除）と**個人プロファイル**設定 UI を追加する。
- **完了検証**: **先頭固定**した候補が常に第 1 候補に出ること、**補正ブロック**した誤変換が二度と第 1 候補に出ないこと、確定直後の **取り消し** キーで**誤打鍵補正**や**句読点単打確定**を 1 タップで元の読みに戻せることが単体テストと実機で確認できること。

### Phase 6: `MCK-Bench 400` 弱点分析と Colab 蒸留による Stage 2 モデル改善
- **実装内容**: Phase 2〜5 完了時点での `MCK-Bench 400` 誤答大問を分野・型別に集計し、Google Colab 用蒸留スクリプト（`Exner LM` 教師ラベル生成 -> `zenz-v3.5-xsmall` 追加学習 -> GGUF 量子化）を作成・実行してモデル重みを更新する。
- **完了検証**: 更新後の GGUF モデルが実機メモリ予算内に収まり、かつ `MCK-Bench 400` 大問正解率が Stage 1 ベースラインを上回り既存正解分野での退行がないこと。
