# 公開リポジトリでの手動ビルドと未公開リリース

[ADR 0002](0002-azookey-fork-with-ci-sideloading.md) のうち、リポジトリを非公開とする決定だけを変更する。標準の GitHub ホストランナーで検証を継続するため、リポジトリを公開した。個人の入力や端末から書き出した JSON は、コミット、Issue、実行ログに含めない。

## 実行条件

push と PR では、読み取り権限だけの Linux CI がテストと採点を行う。未署名 IPA を作るときは、書き込み権限のある担当者が対象ブランチと変更内容を確認してから [Unsigned PersonalIME](../../.github/workflows/build-ipa.yml) を手動で実行する。

公開範囲で判定すると、公開後は手動で実行してもジョブがスキップされる。そこで `archive` は `s-ictokuyama-glitch/ios_ime` への `workflow_dispatch` に限定する。リポジトリの改名や移管時には実行先を見直す。

`macos-15` で外部通信ゼロ検査を行い、`MainApp` と `Keyboard` の 2 App ID を検査する。検査済みの `PersonalIME.ipa` だけを対象コミットの未公開リリースに保存する。書き込み権限のあるアカウントで取得し、[iPhone での手順](../../README.md#iphone-で試す)に従って署名する。

## 実行条件の確認

リポジトリのルートで Node.js 24 と npm を使う。次の試験は実際のジョブの条件式を、5 イベント、3 リポジトリ、公開・非公開の計 30 通りで評価する。macOS ランナーは起動しない。

```sh
npm install --prefix .audit/ipa-workflow --ignore-scripts --no-save --no-package-lock @actions/expressions@0.3.62 yaml@2.9.1
cp scripts/check_ipa_workflow.mjs .audit/ipa-workflow/
node .audit/ipa-workflow/check_ipa_workflow.mjs .github/workflows/build-ipa.yml
```
