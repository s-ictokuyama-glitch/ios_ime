# 文脈補正モデルの弱点を調べ、Exner LM で追加学習する

[ADR 0003](adr/0003-staged-zenz-v35-with-mck-bench-gate.md) の Stage 2 を、アプリに組み込んだモデルとは別のディレクトリで試します。[検証結果](#linux-での検証結果)に基づいて、標準モデルを維持しました。学習に使うのは公開された訓練用の日本語だけです。キーボードの入力内容、訂正履歴、個人プロファイルは使いません。開発時に公開ファイルを取得します。Colab を使う場合はコードを含むノートブックをアップロードし、モデルと検証記録をダウンロードします。キーボードからの通信はありません。

## 1. Stage 1 の誤答を確認する

[Linux の準備](../README.md#linux-で検証する) と Release ビルドを済ませ、リポジトリのルートで実行します。Python は 3.11 以上、以下の検証は 3.12 を使用しました。`stage2.py` の出力先には毎回新しい名前を指定します。

```sh
python3 scripts/evaluate.py --check-stage1 --output .bench/stage1
python3 scripts/stage2.py analyze --baseline .bench/stage1 --output .bench/analysis
```

`analysis.md` は、誤答した大問、分野・型別の件数、正解が下位候補に残ったか、一次変換では正しかったかを示します。`analysis.json` から大問と文の ID をたどれます。分析は固定した公式採点器を再実行し、1,131件すべての ID、出力、集計の対応を確認します。分野別の文正解率の平均と、全931文のうち正解した文数を区別します。

## 2. コーパスを抽出し、重複を検査する

```sh
python3 scripts/stage2.py extract --output .bench/corpus
python3 scripts/stage2.py audit --corpus .bench/corpus/corpus.jsonl
```

[UD Japanese GSD](https://github.com/UniversalDependencies/UD_Japanese-GSD/tree/0f221451aaee08fa03949888ab9d37d0c929299b) の train 7,050文が出発点です。短い単語をつなぐときは長単位の注釈と読みを照合します。文節全体と先頭の長単位から、直前最大40文字の左文脈、2〜20文字の読み、表記、原文と位置を取得します。同じ読みで2〜6通りの表記が異なる左文脈の原文に実在する組を残します。

| 観点 | 検査 |
| --- | --- |
| 評価側 | MCK-Bench 400 の全931文、AJIMEE-Bench の全200問。文脈・読み・全許容解の単体と連結、対照語、元の文、分割した入力を含めます。 |
| 訓練側 | 原文、左文脈、読み、全対照候補、左文脈と読み、左文脈と表記、読みと表記、3項目の連結を検査します。 |
| 表記の揺れ | Unicode 互換分解、英字の大文字・小文字の統一、カタカナからひらがなへの変換と再合成を行います。空白、句読点、不可視文字などを取り除きます。 |
| 除外単位 | 正規化後の全体一致と、2〜5文字の評価項目の埋め込み、6文字以上の共通部分を除きます。1文字だけの項目は単独一致を除きます。例えば左文脈「し」を含むあらゆる文を除くと、無関係な文が大量に落ちるためです。 |

`overlap.json` には採用数、除外理由別の件数、入力の SHA-256、`overlap.mck` と `overlap.ajimee` が残ります。上の規則で重複した訓練例をベンチマーク別に数えます。同じ例が複数箇所で一致しても各ベンチマークにつき1件です。1件でもあれば件数を表示して停止します。監査は原本から再抽出したバイト列とも照合します。言い換えや、公開済みモデルの事前学習で使われた文章までは判定できません。

`homophone` は同じ読みを持つ異表記、`compound` は複数の短単位を含む長単位、`segmentation` は候補間で長単位の境界が異なる例です。`kana` は2候補の一方がかな書きの例で、異なる語義も含みます。評価側の型と訓練側の分類は別に集計します。候補を作るために評価の語彙や正答を転記しません。

## 3. Linux の CPU で一巡させる

[Exner LM v1](https://huggingface.co/xoughn/exner-lm-v1/tree/b8be6de5eed1e0ecd29db8f4a4e260fbbc9f5b83) の ONNX と [zenz-v3.5-xsmall](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall/tree/d67a9356f6c6fa87c3968598f361ef5b57c585a5) の重み、モデル定義、トークナイザーを初回に取得します。[入力一覧](../scripts/stage2_sources.py) の版と SHA-256 を確認してから読み込みます。学習には Python 3.12 と [PyTorch 2.9.1](https://pytorch.org/get-started/previous-versions/) を使います。

```sh
python3 -m venv .bench/stage2-env
. .bench/stage2-env/bin/activate
python -m pip install torch==2.9.1 --index-url https://download.pytorch.org/whl/cpu
python -m pip install -r scripts/stage2-requirements.txt
python scripts/check_stage2_smoke.py --output .bench/smoke
deactivate
```

この試験は `train --smoke --device cpu` を呼び、次の順で確認します。

1. 評価項目を除外した訓練例を毎回作り直します。教師には左文脈と読みを与えます。同じ読みを仮の表記として置き、読みの全区間に対する各候補のスコアを一括計算します。教師には原文の正解を知らせません。Exner IME 全体の辞書探索は行いません。
2. 教師の1位が原文と一致し、2位との差が0.5以上の表記を残します。同じ読みで別の左文脈から2表記以上が残ることが条件です。スモークではそのうち1組2例、通常は各表記につき最大4例を使います。`labels.jsonl` には候補順の点数、1位、差、採否が入ります。
3. 生徒の入力は ZenzBackend v4 と同じく、左文脈、カタカナの読み、出力開始の順です。出力表記と終端だけの交差エントロピーで AdamW を1回実行します。BF16 で再読込しても元の重みから変わったことを検査します。
4. [azooKey/llama.cpp](https://github.com/azooKey/llama.cpp/tree/1d50055985c521dde0d784f042b8fbc5fcd6958e) で Q8_0 を作り、[Stage 1 と同じ方式](stage1.md) で Q5_K_M を作ります。2ファイルとも Release の評価 CLI で読み、13例ずつの打鍵と確定を再生します。重み、教師の出力、取得元、設定、更新件数は `manifest.json` で追跡できます。

比較手順まで試す場合は `check_stage2_smoke.py` に `--compare` を付けます。セクション5で取得した `--ipa PersonalIME.ipa --release-digest "$release_digest"` を付けると、その重みとの比較と、スモークの重みでは検証用コピーを作成できないことを確認します。この試験は比較処理の正しさを検証するため、候補が精度未達でも判定が正しければ成功します。

## 4. Google Colab で実行する

```sh
python3 scripts/stage2.py colab --output .bench/stage2.ipynb
```

1. [Colab](https://colab.research.google.com/) にノートブックをアップロードします。コードを含むので非公開のまま扱ってください。リポジトリ、秘密情報、個人の入力を渡す必要はありません。
2. GPU の利用枠と料金を確認し、ランタイムで L4 または A100 を選びます。`SMOKE = False` のまま上から全セルを実行します。CPU の動作確認には CPU ランタイムで `SMOKE = True` を選びます。インストール先は実行ごとの仮想環境です。教師の ONNX と GGUF の生成は CPU、生徒の追加学習は通常 CUDA を使います。
3. ZIP と画面の SHA-256 を保存します。訓練例や教師の個別点数、中間重みが必要ならランタイムの終了前に `result` ディレクトリから取得します。

GPU 本学習の出力は `stage2.zip` です。手元の Linux で次の先頭行を実行し、画面の SHA-256 と一致することを確かめてから展開します。

```sh
sha256sum stage2.zip
mkdir .bench/colab && python3 -m zipfile -e stage2.zip .bench/colab
cat .bench/colab/overlap.json .bench/colab/manifest.json
sha256sum .bench/colab/*.gguf
```

GPU 本学習では `smoke` が `false`、`training.device` が `cuda` であることを確認します。CPU スモークでは上のコマンドのファイル名を `stage2-smoke.zip`、展開先を `.bench/colab-smoke` に変えます。期待値は `true` と `cpu` です。スモーク用のモデルは実機には使いません。

どちらも重複が両方0件で、2つの GGUF のハッシュが `weights` と一致することを確認します。ZIP は2つの GGUF と記録2点に限定しています。GPU の種類や演算順によって学習結果が異なる可能性があるため、実際に生成したファイルを毎回採点します。

同じ通常設定を Linux の CPU で試すには、セクション3の仮想環境で次を実行します。

```sh
.bench/stage2-env/bin/python scripts/stage2.py train --device cpu \
  --epochs 1 --batch-size 8 --learning-rate 1e-5 --seed 91 --output .bench/full
```

## 5. 精度と速度で判断する

実機に入れるものと同じ [未署名の PersonalIME.ipa](../README.md#iphone-で試す) から標準 Q5_K_M を取り出します。Q8_0 が同じでも、CPU によって量子化した Q5_K_M の内容が変わる場合があります。

例では [#9 の統合ビルド](https://github.com/s-ictokuyama-glitch/ios_ime/actions/runs/52246438660) を使います。別のビルドなら Summary にある未公開リリースのタグに `tag` を変更します。認証済みの GitHub CLI から、元の配布ファイルに対して GitHub が記録したダイジェストを取得します。手元のファイルから計算した値で代用すると、重みのすり替えを検出できません。検査対象のファイルがリポジトリのルートにある場合は `gh release download` を省きます。

検証用コピーには元の IPA の実行ファイルが残ります。`targetCommitish` に記録されたコミットと、比較に使う CLI のソースを照合してください。エンジンや辞書、索引の生成手順が異なる場合は、同じ版で CLI をビルドし直すか、版の違いを明記して実機の結果を別に判定してください。今回の比較で差分があるのは `scripts/assets.py` の取得処理だけです。取得元と期待するハッシュは同一です。

```sh
tag='ipa-52246438660-1'
source_sha=$(gh release view "$tag" --repo s-ictokuyama-glitch/ios_ime --json targetCommitish --jq .targetCommitish)
git fetch --no-tags --no-write-fetch-head origin "$source_sha"
git diff "$source_sha" -- Engine AzooKeyCore Keyboard Bench Package.swift Package.resolved \
  scripts/assets.py scripts/prepare.py scripts/associations.py scripts/flick_words.py 'scripts/*.patch'
gh release download "$tag" --repo s-ictokuyama-glitch/ios_ime --pattern PersonalIME.ipa
release_digest=$(gh release view "$tag" --repo s-ictokuyama-glitch/ios_ime \
  --json assets --jq '.assets[] | select(.name == "PersonalIME.ipa") | .digest')
model=.bench/colab/Q5_K_M.gguf
python3 scripts/stage2.py compare --ipa PersonalIME.ipa --release-digest "$release_digest" \
  --model "$model" --output .bench/comparison
```

`compare` は同じ実行ファイル・辞書・索引で Stage 1 と更新候補を順に実行し、両方の公式採点と差を `analysis.md` と `analysis.json` に残します。一次変換が一致し、[PLAN 6.1](PLAN.md) の分野ごとの条件も含めて、次の3条件すべてを満たすと終了コード0です。

- MCK-Bench 400 の大問正解数が増える。
- 8分野のいずれも大問正解数が減らない。
- AJIMEE-Bench の文脈あり・文脈なしがそれぞれ100問中で前回の正解数を維持または上回る。

終了コード3は精度未達です。試験結果は残ります。採用時は [PLAN 6.1](PLAN.md) の弱点も確認します。`changes.types` に型ごとに誤答から正解に変わった大問数（`gained`）と正解から誤答に変わった大問数（`lost`）が残ります。同音異義語・複合語・かな書きが改善したかを、全体の増減と分けて判断してください。

Q8_0 も調べる場合は `--model .bench/colab/Q8_0.gguf` と別の出力先を指定します。比較の基準はいずれも Stage 1 の標準 Q5_K_M です。実行ファイル、辞書、単語ベクトルと読みの両索引、モデルと出力の SHA-256 を照合します。いずれかを更新した場合や、以前の記録にハッシュがない場合は、先に同じ環境で再採点してください。

```sh
before=.bench/comparison/baseline/Q5_K_M.gguf
python3 scripts/benchmark.py --before-model "$before" --after-model "$model" \
  --runs 14 --profile --output .bench/timing
python3 scripts/benchmark.py --before-model "$before" --after-model "$model" --runs 10 --cycles 2 \
  --live-before --live-after --profile --output .bench/timing-live
```

Linux の `perf` が必要です。測定結果は `summary.json` に中央値・最小・最大の順で保存します。打鍵、一次変換、文脈補正、確定、生成1トークンを確認し、変換結果の不一致やラン間の変動を超える退行があれば採用しません。速度比較は精度未達の原因調査にも使えます。

IPA を使わず Linux で試す場合は `compare` の `--ipa` と `--release-digest` を省き、速度測定では `before=.assets/Q5_K_M.gguf` とします。次の検証用コピーは、比較した標準モデルと元の IPA の重みが一致した場合だけ作成できます。

## 6. 合格した Q5_K_M を iPhone で確認する

比較に使った元の IPA と同じ環境で次を実行します。先に「保存と復元」で JSON を退避します。

```sh
python3 scripts/stage2.py ipa --ipa PersonalIME.ipa --release-digest "$release_digest" --model "$model" \
  --comparison .bench/comparison --output PersonalIME-stage2.ipa
python3 scripts/check_ipa.py PersonalIME-stage2.ipa --engine
```

`ipa` は学習記録・重複検査・重みと比較時の入力を照合し、比較結果を再採点します。スモーク、精度未達、元の辞書や重みの不一致なら停止します。成功時は元の IPA を保持し、Q5_K_M と出典表示だけを更新した検証用コピーを作ります。Q8_0 は Stage 1 のままです。検査結果が2 App ID・未署名で、Q5_K_M の SHA-256 が実行したモデルと一致することを確認します。

1. SideStore または AltStore で Keyboard 拡張を残して署名し、歯車で標準モデルを選びます。まず元の IPA で、次に検証用コピーで、同じ端末・設定・入力を使います。
2. [実機の確認項目](stage1.md#iphone-で確認すること)に沿って連続入力、中断、選び直し、確定を繰り返し、応答の遅れと異常終了の有無を記録します。起動後ピークの比較は起動を分けます。
3. 8 GB RAM の iPhone で常駐 `phys_footprint` が42 MB以下、起動後ピークが48 MB未満であることを確認します。Linux の RSS や GGUF のサイズからは判定できません。未達の場合は元の IPA に戻します。

## 出典

公開コーパスの注釈と生徒の重みは [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)、教師の重みは [MIT](https://huggingface.co/xoughn/exner-lm-v1/blob/b8be6de5eed1e0ecd29db8f4a4e260fbbc9f5b83/LICENSE) です。UD Japanese GSD の提供者、Miwa-Keita、xoughn とそれぞれの変更内容を検証用 IPA の出典表示にも記載します。原本の説明・ライセンスは `.assets/stage2/` 以下で確認できます。

## Linux での検証結果

**Stage 1 の標準モデルを維持します。** 同じ Linux x86-64 の Release ビルドで、#9 の IPA に入っている標準モデルと、開発機で量子化した標準モデルを別々に基準として測りました。追加学習後の Q5_K_M はどちらを基準にしても精度条件を満たしませんでした。

| 評価 CLI に渡したモデル | MCK 大問 | 正解文 | 文正解率の分野平均 | AJIMEE-Bench |
| --- | ---: | ---: | ---: | ---: |
| Stage 1 Q5_K_M（IPA） | 199/400 | 698/931 | 74.96% | 148/200 |
| Stage 1 Q5_K_M（開発機） | 204/400 | 703/931 | 75.51% | 148/200 |
| スモーク Q5_K_M | 202/400 | 701/931 | 75.28% | 150/200 |
| スモーク Q8_0 | 202/400 | 701/931 | 75.30% | 150/200 |
| 257例 Q5_K_M | 197/400 | 695/931 | 74.65% | 150/200 |
| 257例 Q8_0 | 200/400 | 698/931 | 74.98% | 151/200 |

### IPA の標準モデルと比べた結果

- 257例の Q5_K_M は大問正解数が2問減り、同音異義語は4問が改善し7問が悪化しました。分野別では encyclopedia と news が各1問、official が2問減りました。
- 同じ257例の Q8_0 は大問正解数が1問増えましたが、chat が3問、AJIMEE-Bench の文脈なしが1問減りました。
- スモークの Q5_K_M は全体で3問増えましたが、fiction で2問、encyclopedia で1問減りました。スモークの Q8_0 は8分野に低下がなく、AJIMEE-Bench は文脈あり・なしともに1問増えました。精度条件を満たしたのはこの比較だけです。スモークは2例で手順を検査するため、実機向けの採用対象から除きました。

### Stage 1 の弱点

IPA の標準モデルの誤答は201大問、このうち同音異義語は139大問でした。以下は開発機の標準モデルの内訳です。

誤答196大問のうち134大問を占める同音異義語を優先します。MCK-Bench 400 のタグがないものを同音異義語に仮分類しました。この型の誤答163文中114文は下位候補に正解があり、24文は一次変換で正解していました。この2つの集計は重なります。

| 型 | 誤答大問 / 対象 |
| --- | ---: |
| 同音異義語 | 134 / 272 |
| 区切り | 15 / 44 |
| かな書き | 14 / 21 |
| カタカナ | 14 / 20 |
| 複合語 | 13 / 26 |
| 活用・口語 | 6 / 17 |

各分野は50大問ずつです。誤答大問数は fiction と mail が各29、sns が26、encyclopedia と official が各25、chat と news が各21、tech が20でした。

### 追加学習

7,050文中、原文との照合などで115文、評価項目との重複で4,149文を除外しました。さらに各区間と表記を検査した結果、217通りの読みで1,046例が残りました。MCK-Bench 400 と AJIMEE-Bench の重複はともに0件です。

- スモークは「しゃりょうも」の「車両も」「社領も」を使いました。8トークン、1ステップで223,143個のパラメータが BF16 保存後も変化しました。生成したノートブックを別の Linux CPU 環境で実行し、ダウンロード直前の ZIP に入った両モデルが直接実行とバイト単位で一致しました。
- 全例に教師を適用すると814例で1位が原文に一致し、点差と表記の対照を満たした88通りの読み、257例が残りました。CPU で1周、33ステップ、739トークンの追加学習後、1,566,457個のパラメータが変化しました。
- 開発機の標準 Q5_K_M と257例で追加学習した Q5_K_M を、抽出した1,046例でも比較しました。第1候補が原文と一致した件数は、訓練した257例で206から214に増えました。一方、同じ読みの残り172例では125から122、別の読みの617例では434から431に減りました。この確認には教師が選んだ例も含むため、独立した精度評価には使えません。

[打鍵から確定までの速度検証](stage2-timing.md)には、スモークと通常設定を標準モデルと比較した結果を記録しています。ここまでの実測は Linux CPU です。クラウド GPU、iPhone のメモリと操作感は未検証です。
