# 私の声 — 好みの声を作り、ほかのアプリから使う

Irodori-TTS v5 Small MF INT8 をiPhoneの中だけで動かし、保存した声を音声プロバイダー拡張でほかのアプリに提供する検証用アプリ。ミコ v2 との比較結果は [BENCHMARK.md](BENCHMARK.md)（比較後、ミコは2026-12-28にアプリとリポジトリから外した）。

「私の〇〇」シリーズの一つ。ほかのアプリで声を使うときの決まりは [watashi-no-kihon](https://github.com/pppp606/watashi-no-kihon) の `series-instructions.md` の「声」にまとめる。

| スキーム | 中身 | 実機の署名 |
|---|---|---|
| `WatashiNoKoe` | 通常アプリだけ | ワイルドカードのプロファイルで足りる |
| `WatashiNoKoeFull` | 通常アプリ＋音声プロバイダー拡張 | App ID 2つと App Group `group.local.watashi.koe` の登録が必要 |
| `KoeCaller` | 標準API（`AVSpeechSynthesizer`）だけで呼ぶテスト用アプリ | ワイルドカードで足りる |

通常アプリの2つは同じ Bundle ID（`local.watashi.koe`）で、入れ替えてもモデルを取り直さない。

## 準備

必要なもの：Xcode 27、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、iOS 18以降のiPhone（空き容量 5 GB 以上を目安）。

```sh
echo 'DEVELOPMENT_TEAM = <自分のTeam ID>' > Local.xcconfig   # Gitに入れない
xcodegen generate
open WatashiNoKoe.xcodeproj
```

XcodeでスキームとiPhoneを選んで実行する。スキームは Release・デバッガなしに設定済み。

コマンドで入れる場合：

```sh
xcrun devicectl list devices
export KOE_DEVICE=<UDID>
xcodebuild -project WatashiNoKoe.xcodeproj -scheme WatashiNoKoe -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd build
xcrun devicectl device install app --device $KOE_DEVICE build/dd/Build/Products/Release-iphoneos/WatashiNoKoe.app
```

## 使い方

最初に**取得**（1.57 GB）を押す。端末向けの変換まで続けて行う。中断したら、もう一度押すと検証済みのファイルの次から続く。アプリを入れ直した後やOSの更新後は**変換**だけ必要になる。

1. **別の声を試す**：seedを引き直して、文章の最初の部分を読む。気に入るまで繰り返す。全文を読まないのは、SDKが長い文章を分けて合成し、参照音声がないと分けた所で声が変わるため
2. **調整**：話し方・タグを変えて再生する。話し方はSDKの上限が32トークン（言葉の区切り。先頭の決まり文句を含む）で、日本語では40文字前後が目安。超えると「話し方の指定を短くしてください」と出て合成しない。参照音声がないうちは、文章や話し方を変えると声も変わることがある
3. **この声を保存**：いま聴いた音声を参照音声として保存する。以後はどの文もその声に寄せて読む。読み上げが1〜30秒になる文章で作る（長めの方が声の手がかりが多い）
4. 保存した声を押すと、その声で文章を読む。話し方・タグだけを変えて「変更を保存」で上書きできる。名前の変更と削除は「…」から

「音声ファイルから追加」で、利用許可のある1〜30秒の音声も使える。声はアプリの中だけに保存し、アプリを削除すると消える。拡張を含む版（`WatashiNoKoeFull`）では、保存した声がiPhoneの声として登録され、ほかのアプリから呼べる。

「計測」を開くと、待ち時間とメモリ、いまの声での連続計測、結果の共有（CSV、Markdown、JSONL。音声は含まない）がある。標準設定の計測は、画面ではなく下のスクリプトで行う。

Macから全部まとめて測る：`KOE_DEVICE=<UDID> scripts/bench-device.sh`。iPhoneのロックを解除し、充電しながら置いておく。結果は `device-results/`。

### 拡張

1. スキーム `WatashiNoKoeFull` を実機で実行する（App IDとApp Groupは2026-12-28に登録済み。別のTeamではXcodeが登録する）。取得済みのモデルは「変換」を押したときにApp Groupへ移る
2. `KoeCaller` を入れて開き、保存した声の「読む」を押す
3. 声が一覧にないときは失敗にする。純正音声では代用しない
4. 拡張は App Group に書き込めないので、記録（`ext-irodori.jsonl`）は拡張自身の領域に残る。「結果を共有」には含まれない。`scripts/pull-ext.sh <出力先>` で、呼び出し側の `caller.jsonl` と一緒に取り出す。両者は時刻で対応付ける

一覧に出るのは保存した声だけ。標準の声（`*.voice`）と経路確認の音（`*.tone`）は計測用で、`KOE_TEST_VOICES=YES` を付けてビルドすると出る。`KoeCaller` は確認用で、声を使うだけなら入れなくてよい。

Macから測る（`KOE_DEVICE=<UDID>` を付ける。標準の声を有効にしたビルドが必要）：

| スクリプト | 内容 |
|---|---|
| `scripts/bench-ext.sh` | 変換 → 初回×3 → 3文×10回 → 停止と再開 |
| `scripts/bench-ext-suite.sh` | 連続計測だけ |
| `scripts/bench-ext-background.sh` | ロック中の計測。起動したらサイドボタンで画面を消す。`build/dd-full` にビルドした `KoeCaller` を使う |

自分のアプリから呼ぶ：

```swift
// 声は名前か識別子で選ぶ。識別子は声の名前を変えても変わらない
let voice = AVSpeechSynthesisVoice.speechVoices().first { $0.name == "私の声 声1" }
let utterance = AVSpeechUtterance(string: "次の分岐を右です。")
utterance.voice = voice   // nil なら純正の声になるので、見つからないときの扱いを決めておく
synthesizer.speak(utterance)
```

注意：

- OSは声の識別子の前に拡張のBundle IDを付ける（例：`local.watashi.koe.irodori.local.watashi.koe.irodori.voice`）
- 画面を消したまま読み上げるには、呼び出し側に `UIBackgroundModes: audio` と `AVAudioSession` の `.playback` が必要。音楽を止めないなら `.duckOthers` を付け、読み上げ後に `setActive(false, options: .notifyOthersOnDeactivation)` で音量を戻す
- アプリを入れ直した後の最初の読み上げは、Irodoriで10〜20秒ほどかかる
- **1語だけの文は避ける。** 「ご」「さん」などは、声によって無音や途切れた音になる。数字を数えるときは「10、9、…、1、スタート。」と1つの文で作り、間で切り分ける（実装は [私のラン](https://github.com/pppp606/watashi-no-run) の `SpeechClips.swift` と `CountdownVoice.swift`）
- 同じ声でも、文が変わると少し違って聞こえる
- `AVSpeechUtterance` の `rate` は効かない。速さは話し方で変える

## 値の意味

| 値 | 定義 |
|---|---|
| 最初のPCM | 要求（ボタンの処理開始）から最初のPCMまで。初回はロードを含む。Irodori SDKは全文の完成後に返すので完成時刻と同じ。 |
| 合成 | 文章の処理を含み、ロード・再生・保存を除く |
| RTF | 合成 ÷ 音声の長さ |
| 前処理 | Irodoriは合成の内訳。 |
| 最初の出力バッファ | 最初のレンダーが割り当てられた出力時刻。スピーカーの遅延（`outputLatencyMS`）は含まない |
| ピークRAM | physical footprintの、プロセス開始からの最大値（カーネルの記録 `ledger_phys_footprint_peak`）。5 msごとの観測最大値も別に残す |
| `terminated` | 開始の記録だけが残った試行。原因は断定しない。設定 → プライバシーとセキュリティ → 解析と改善 → 解析データ の `JetsamEvent` で確認する |

## 固定した版

| もの | 版・リビジョン | SHA-256 |
|---|---|---|
| Irodori SDK | [irodori-tts-coreml](https://github.com/Corvelis/irodori-tts-coreml) v0.5.0（`f888fd0`） | – |
| Irodoriモデル | [Small MF Core ML](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML) `620086ab`（v0.1.0）`int8/` | 一覧 `distribution.json`：`88c1adfc7561d772eede047ea2e9f4e3c69fe6095ffba32901419b0183d45d82`。各ファイルはSDKが照合 |

設定：Irodoriは4ステップ・標準48 kHzデコーダー・seed 11。

## テスト

```sh
swift test --package-path Packages/KoeCore   # 集計、RTF、失敗・異常終了の記録、時間切れとキャンセル、SSML、声を探す範囲
```

## アイコン

口を開けて声を出す横顔の一筆書き。`swift design/make-icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png` と `ICON_LAYER=1 swift design/make-icon.swift App/AppIcon.icon/Assets/line.png` で書き出す。

## ライセンス

このリポジトリのコードは MIT（`LICENSE`）。モデルは含まず、初回の「取得」で配布元からダウンロードする。

- Irodori-TTS v5 Small MF：MIT。Core ML版はMIT / Apache-2.0。他人の声の再現には本人の同意が必要

本人の端末内での検証用。モデルと生成音声は公開・再配布しない。
