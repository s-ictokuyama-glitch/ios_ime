# 個人用 iOS 日本語 IME（設計・実装計画リポジトリ）

自分の iPhone（8GB RAM 世代）専用に設計した、完全オンデバイス・文脈考慮型の日本語入力キーボードプロジェクトです。

## ドキュメント一覧

- [GLOSSARY.md](./GLOSSARY.md): ドメイン用語の定義集
- [docs/PLAN.md](./docs/PLAN.md): アーキテクチャ設計・メモリ予算・UI仕様・評価基盤・段階的実装計画
- アーキテクチャ決定記録（ADR）:
  - [0001: Keyboard Extension 単一プロセス内での完全オンデバイス推論](./docs/adr/0001-in-extension-on-device-inference.md)
  - [0002: azooKey フォーク基盤と非公開リポジトリ向け分離 CI + SideStore/AltStore 配布](./docs/adr/0002-azookey-fork-with-ci-sideloading.md)
  - [0003: zenz-v3.5-xsmall + ZenzBackend v4 の先行統合と MCK-Bench 評価ゲートによる段階的モデル改善](./docs/adr/0003-staged-zenz-v35-with-mck-bench-gate.md)
  - [0004: 無償 Apple ID サイドロードに備えた Keyboard Extension 自己完結ストレージ](./docs/adr/0004-extension-self-contained-storage-fallback.md)
  - [0005: フルアクセス有効化と CI 静的検査による外部通信ゼロ保証の両立](./docs/adr/0005-open-access-with-ci-enforced-zero-network.md)
