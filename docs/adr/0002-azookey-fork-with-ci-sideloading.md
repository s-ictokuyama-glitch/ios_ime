# azooKey フォーク基盤と非公開リポジトリ向け分離 CI + SideStore/AltStore 配布

MIT ライセンスの `azooKey` および `AzooKeyKanaKanjiConverter` をフォークして土台とし、非公開（PRIVATE）リポジトリのまま Windows 環境から開発する。GitHub Actions の非公開リポジトリにおける `macos` ランナーの 10 倍分数消費を抑えるため、日常の変換コア単体テスト・`MCK-Bench 400` 精度評価・通信 API 不使用検査は 1 倍消費の Linux（`ubuntu-latest`）ランナーおよびローカルで実行し、`macos-15` ランナーでの未署名 Release `.ipa` ビルドは `DerivedData` キャッシュを効かせた上で手動実行（`workflow_dispatch`）またはリリースタグ作成時のみに限定する。生成した `.ipa` は AltStore または SideStore で個人の iPhone 実機（8GB RAM 世代）へ署名・インストールする。

## Considered Options

- **リポジトリを公開（PUBLIC）化して毎コミット `macos` ビルドを回す案**: `macos` ランナーが無料無制限になる利点はあるが、自分専用の語彙テストや個人向け調整をそのままコミットしにくくなるため却下した。

## Consequences

- 無償 Apple ID の週 10 App ID 上限を圧迫しないよう、同梱ターゲットは本体アプリ（`MainApp`）とキーボード拡張（`Keyboard`）の 2 App ID のみに固定する。
- 実機の Xcode Instruments が常時使えないため、キーボード拡張内に `phys_footprint`（現在値・ピーク値）を表示・確認できる自己計測テレメトリを組み込む。
