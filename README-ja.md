[English](README.md) | 日本語

# ChromeTranscriber

Google Chrome で再生中の動画の音声を、Mac 上でほぼリアルタイムに日本語で文字起こしするアプリです。

- **音声の取り込み**: ScreenCaptureKit で Chrome の音声だけを取得（BlackHole などの仮想デバイスは不要。他のアプリの音は入りません）
- **文字起こし**: WhisperKit（Apple Silicon 向けに最適化された Whisper）、または試験的に Cohere Transcribe 2.0 をローカルで実行。無料で、音声は外部に送られません
- **表示**: 数秒ごとに確定した文をタイムスタンプ付きで追加し、確定前の途中経過をグレーで表示
- **その他**: コピー、テキスト保存（⌘S）、最前面表示、開始/停止（⌘Space）

## 必要なもの

- Apple Silicon の Mac、macOS 14 (Sonoma) 以降（Apple翻訳は macOS 15 Sequoia 以降。PLaMo での翻訳は macOS 14 でも使えます）
- Xcode 16 以降（`xcode-select -p` が Xcode を指していること）

## ビルドと起動

```bash
cd ~/devel/ChromeTranscriber
chmod +x build_app.sh
./build_app.sh
open build/ChromeTranscriber.app
```

初回ビルドは依存パッケージの取得で数分かかります。Xcode で開きたい場合は `open Package.swift` でも開けます（Xcode から実行すると、画面収録の許可は Xcode に対して求められます）。

## 初回起動時

1. 「開始」を押すと **画面収録とシステムオーディオ録音** の許可を求められます。
   システム設定 › プライバシーとセキュリティ › 画面収録とシステムオーディオ録音 で ChromeTranscriber をオンにし、アプリを再起動してください。
2. 選んだモデルが Hugging Face からダウンロードされます（高精度モデルは約630MB、初回のみ）。
3. Chrome で動画を再生すると文字起こしが始まります。

> アドホック署名のため、**ビルドし直すたびに画面収録の許可がリセットされる**ことがあります。その場合は設定で一度オフ→オンにしてください。

## モデルの選び方

| モデル | 特徴 |
|---|---|
| 高精度 (large-v3 turbo / 約630MB) | 既定。large-v3 turbo の圧縮版。M1 以降なら概ねリアルタイムで追従 |
| 高精度・非圧縮 (large-v3 turbo) | 圧縮なし版。サイズは大きいが、Mac では速度・精度ともに良好 |
| 高精度・低速 (large-v3 / 約950MB) | turbo ではない本来の large-v3。かなり遅くなるので、遅れの警告が出る場合は turbo に戻す |
| 試験的 (Cohere 2.0 / 約4GB) | Cohere Transcribe 2.0。開発元の測定では、日本語の誤りが large-v3 の約半分。ダウンロードが大きく、メモリも多く使う |
| 試験的・軽量 (Cohere 2.0 Nano / 約0.5GB) | 上の小型・高速版。言語が混ざる話には弱い |
| 標準 (small) | 軽くて速い。精度はやや落ちる |
| 軽量 (base) | 古めの Mac やバッテリー節約向け |

## 2つのモデルの比較（試験的）

「比較」メニューで2つ目のモデルを選ぶと、確定した行をそのモデルでも起こし、結果が違う部分を確認できます。既定は「比較なし」です。主モデルと同じモデルを選んだときも比較しません。

- 主モデルの動作は今までと同じで、優先して動きます。2つ目のモデルは、行が確定した後に裏で動きます。
- 時系列表示では、結果が違う行の下に両方の結果を並べ、違う部分に色を付けます。句読点・空白・全角半角・大文字小文字の違いは無視します。2つ目のモデルだけが起こせた発話も表示します。
- フッターに「一致した行 / 比較した行」を表示します。隣のボタンで、違った行だけをテキストに保存できます。通常のコピー・保存・翻訳には主のモデルの結果を使います（次の場合を除く）。
- 主のモデルの結果が空か、話している長さに対して文字が少なすぎて、2つ目のモデルの文字が明らかに多いときは、2つ目の結果をその行に使います。時系列表示では「比較モデルの結果で補いました」と示し、時系列のコピーと保存では行末に（比較モデル）を付けます。段落表示では印を付けません。2つ目のモデルでも何も聞き取れなければ、文字がほとんどない行は取り除きます。
- 2つのモデルを同時にメモリに置くため、Mac の負荷が増えます。比較待ちの音声が約60秒を超えると、その行の比較は省略します。

## 言語モード

モデル選択の隣のメニューで切り替えます。

| モード | 動作 |
|---|---|
| 日本語＋英語（既定） | 日本語で起こしつつ、英単語や英文は英語のまま残す。区間が空振りしたときは言語自動判定で起こし直す |
| 言語を自動判定 | 区間ごとに言語を判定する。言語が切り替わる・わからない動画向け |
| 日本語のみ | 日本語に固定する（従来の動作） |
| 英語のみ | 英語に固定する。英語の動画向け。日本語の発話は英訳されたりスキップされたりすることがある |

## 表示形式

ウインドウ右上で切り替えます。いつでも切り替えられ、すでに起こした分にも反映されます。コピーと保存も、表示中の形式になります。

| 形式 | 動作 |
|---|---|
| 時系列（既定） | 確定した行ごとに時刻を付けて並べる |
| 段落 | 時刻を付けず、行をつなげて段落にまとめる。長い間、話題が変わる言葉、ある程度長くなった後の文末で段落を変える。訳文も段落ごとに表示する |

## 翻訳

翻訳メニューで翻訳先を選びます（翻訳なし／日本語／英語／中国語（簡体）／韓国語／フランス語／ドイツ語／スペイン語）。確定した行ごとに翻訳し、原文の下にグレーで表示します。コピーと保存では原文の次の行に訳文が入ります。

- 「翻訳エンジン」メニューで、何で翻訳するかを選びます。どれも Mac 内で動き、音声も文字も Mac の外には送りません。

| エンジン | 特徴 |
|---|---|
| Apple翻訳（macOS 15 以降の既定） | Apple の Translation フレームワーク。macOS 14 では使えない |
| PLaMo 3 2B（約1.8GB） | Preferred Networks の PLaMo 3 Translate を llama.cpp で GPU 上で動かす。速い。macOS 14 以降 |
| PLaMo 3 8B（約5.3GB・高精度） | より大きく高精度な版。遅くなり、メモリも多く使う |

- PLaMo には直前の2行も文脈として渡し、言葉づかいをそろえます。モデルは PLaMo で初めて翻訳するときに Hugging Face からダウンロードし、進み具合をメニューの横に表示します。途中でやめると、次は最初からダウンロードします。
- PLaMo のモデルは `~/Library/Application Support/ChromeTranscriber/Models` に保存します。容量を空けたいときは、アプリを終了してからこの中の `.gguf` ファイルを削除してください。必要になればもう一度ダウンロードします。
- PLaMo には独自のライセンスがあります。仕事で使う前に[ライセンス](#ライセンス)を確認してください。
- Apple翻訳では、初めて使う言語の組み合わせでは、言語のダウンロード確認が表示されます。システム設定 › 一般 › 言語と地域 › 翻訳言語 からも管理できます。
- すでに翻訳先と同じ言語の行は訳しません。翻訳先を選んだ後に確定した行から翻訳します。翻訳先を変えたときに翻訳待ちだった行は、訳さないままになります。

## 調整ポイント

`Sources/ChromeTranscriber/TranscriptionController.swift` の先頭付近で変えられます。

- `maxSegmentSeconds`（15秒）: 話し続けているときに強制的に区切る長さ
- `softSegmentSeconds`（8秒）: これを超えたら息継ぎ程度の短い間（`pauseWindowSeconds` 0.3秒、区間平均の `pauseRelativeLevel` 25% 以下）でも区切る
- `maxComparisonBacklogSeconds`（60秒）: 2つ目のモデルを待つ音声がこれを超えたら、比較を省略する
- `silenceRMS`（0.008）: 無音判定のしきい値の上限。まだ確定していない音声の中でいちばん大きい音の `silenceRelativeLevel`（15%）まで自動で下がる（下限は `minSilenceRMS` の 0.002）。大きい声の後の小さい声を無音とみなさないため。BGM が大きい動画で区切られにくい場合は上げる
- `minVoicedSeconds`（0.3秒）: 音が鳴っていた時間がこれより短い区間は、無音として捨てる
- `minCharactersPerVoicedSecond`（4）: `sparseCheckSeconds`（3秒）以上音が鳴っていた区間で、1秒あたりの文字がこれより少なければ、発言が抜けたとみなす。2つ目のモデルの結果を使い、比較していないときは区間を半分に分けて起こし直す
- `language`（"ja"）: 「日本語＋英語」「日本語のみ」モードで使う主言語
- 翻訳先の言語: `Sources/ChromeTranscriber/LiveTranslation.swift` の `TranslationTarget` で追加・削除できます
- 段落の区切り方: `Sources/ChromeTranscriber/ParagraphGrouping.swift` の `ParagraphGrouping` の先頭で、間の長さ・段落の長さ・話題が変わる言葉を変えられます
- `mixedPrompt`: 「日本語＋英語」モードで Whisper に渡す例文。英語をそのまま書く文体だと教えるためのもの
- `japanesePrompt`／`englishPrompt`: 「日本語のみ」「英語のみ」モードで Whisper に渡す例文。句読点を付ける文体だと教えるためのもの
- 句読点の補完: `Sources/ChromeTranscriber/Punctuation.swift` で、Whisper が省いた「、」「。」を補います（句読点代わりの空白、「です」などの文末）

取りこぼしを調べるときは、フッターの「空振り N 区間」と「無音扱い N 区間」（かすかな音を無音とみなした数）を見るか、ターミナルで次を実行すると区間ごとの結果が見られます。

```
log stream --predicate 'subsystem == "ChromeTranscriber"'
```

## 構成

```
Package.swift                         依存関係（WhisperKit、FluidAudio、llama.cpp）
Sources/ChromeTranscriber/
  ChromeTranscriberApp.swift          アプリ本体
  ContentView.swift                   画面
  AudioCapture.swift                  Chrome の音声取り込みと 16kHz 変換
  TranscriptionController.swift       区切り判定と文字起こし
  CohereTranscriber.swift             Cohere Transcribe 2.0（試験的）
  ModelComparison.swift               2つのモデルの比較結果
  TextDiff.swift                      2つの結果の違いを調べる処理
  ParagraphGrouping.swift             行を段落にまとめる処理
  Punctuation.swift                   日本語の句読点を補う処理
  LiveTranslation.swift               オンデバイス翻訳（エンジンと翻訳先の言語）
  PlamoTranslator.swift               PLaMo 3 Translate（ダウンロードと llama.cpp での実行）
Resources/Info.plist                  .app 用の設定
Resources/PLaMo-LICENSE.txt           PLaMo コミュニティライセンス契約の写し
Resources/AppIcon.icns                アプリのアイコン（元データは AppIcon.svg）
build_app.sh                          .app を作るスクリプト
```

## ライセンス

[MIT License](LICENSE) で公開しています。Copyright (c) 2026 Hideki Saito

このアプリが利用しているサードパーティ製ソフトウェアのライセンスは [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) にまとめています。

### PLaMo

**Built with PLaMo**

PLaMo 3 Translate のモデルには MIT License ではなく、PLaMo コミュニティライセンス契約が適用されます（[このリポジトリ内の写し](Resources/PLaMo-LICENSE.txt)、[原文](https://huggingface.co/pfnet/plamo-3-translate-2b-GGUF/blob/main/LICENSE/ja)）。モデルを使うと、この契約に同意したことになります。2026年11月17日改定版の主な点は次のとおりです。正確な条件は契約の原文を確認してください。

- 商業目的の利用（社内での利用も含む）には[事前の登録](https://forms.gle/mTL8tBLrMYXKNZD56)が必要です。利用者と関係会社の直近事業年度の収入または売上が10億円を超えないことも条件です（第3条）。
- 訳文は、PLaMo を使ったと書かずに公表できます。ただし、書籍や論文などの長文の全部または実質的な部分として公表するときは、PLaMo を使ったことをその中に明示します（第5条）。
- アプリに組み込むなどしてモデルを第三者に提供するときは、契約の写しの提供と「Built with PLaMo」の表示が必要です（第4条）。

## 商標について

Google Chrome is a trademark of Google LLC.
Google Chrome は Google LLC の商標です。本プロジェクトは Google LLC とは関係がなく、同社による承認や支援を受けたものではありません。
