# DictApp

EPWING 辞書ビューアの新しい macOS アプリです。UI は SwiftUI、EPWING 処理のコアは Rust、辞書の読み込みには libeb を使用しています。macOS 13 以降（arm64）を対象としています。

## スクリーンショット

ライト:

![ライト](docs/screenshots/v10-light.png)

ダーク:

![ダーク](docs/screenshots/v10-dark.png)

本文の配色「セピア」:

![セピア](docs/screenshots/v10-sepia.png)

呼び出しパレット (`⌃⌥K`):

![呼び出しパレット](docs/screenshots/v10-palette.png)

## 現状の機能

- 辞書フォルダの走査: 起動時に既定の `~/Dictionaries/epwing` 配下を走査し、EPWING 辞書を一覧表示します。ツールバーの「フォルダを追加」から別のフォルダも選択できます。
- 語のカード: 検索結果は見出しごとにまとまり、語釈の上に収録辞書のタブ（`N冊`）が並びます。タブを切り替えると同じ語を別の辞書で読み比べられます。
- 検索: 前方一致／後方一致／完全一致。入力後 0.25 秒で自動検索します。既定は全辞書検索です。
- キーボード: `↑↓` 候補、`←→` 辞書タブ、`⌘1`〜`⌘9` 辞書指定、`⌘C` / `⌘⇧C` コピー（引用形式）、`⌘D` お気に入り、`⌘⇧N` ノートに保存、`⌘⇧R` 読書モード、`⌘+` / `⌘-` / `⌘0` 文字サイズ。
- 0 件のとき: 「前方一致で探す」「全文検索で探す」「もしかして（編集距離 1〜2 の見出し候補）」を提示します。
- 全文検索: 検索バーの「全文」で、選択中の辞書の本文を対象にした全文検索。初回はツールバーの「全文索引を作成」で索引（SQLite FTS5）を作成します。
- 左ペインの 3 タブ: **候補**（検索結果）／**★お気に入り**（☆ で登録・絞り込み・削除、クリックで再検索）／**履歴**（直近 50 件、件数と日時つき、クリックで再検索、削除）。入力欄が空のときは履歴を表示します。
- 検索語のハイライト: 候補リストと見出しで、検索語に一致した部分をアクセント色で強調します。
- URLスキーム: `dictapp://search?q=<語>` で外部（Obsidian・Raycast・スクリプト）から検索を起動できます。
- 呼び出しパレット: `⌃⌥K`（どこからでも）でパレットが開き、全辞書を横断検索。`↑↓` 候補、`←→` 辞書、`⏎` コピー、`esc` 閉じる。メニューバーに常駐します。
- 参照チップ: 語釈中の相互参照（→みん‐しゅ【民主】など）を集め、本文下の「参照:」チップからクリックでその語へジャンプします。
- お気に入りの書き出し: お気に入りタブの「書き出す」から Markdown / Anki CSV / クリップボードに出力します。
- MDict 対応: `~/Dictionaries/mdict_extracted` 配下に展開した `.mdx`（MDict）辞書も一覧に加わり、検索できます（辞書名の末尾に `（MDict）` と表示）。検索は初回のみ読み込みで少し時間がかかり、以降はキャッシュされます。本文は HTML を平文にして表示します（画像・音声資源は未対応）。
- サブブック切替: 複数のサブブックを持つ辞書（例: 広辞苑第六版＋付属資料）では、リーダー上部の「サブブック」メニューで切替えて検索できます。
- 選択テキストで引く: `⌃⌥K` を押すと、他アプリで選択中のテキストを検索語に自動入力します（要アクセシビリティ許可。未許可でもパレットは通常どおり使えます）。
- ノート: 「ノート」ボタン（`⌘⇧N`）で 1 語 1 ノートの Markdown ファイルを保存します。保存先は初回に選択（既定なし）。既存ノートには `## 辞書名` の節を追加または置換します。書式は設定のテンプレートで変更できます（`{{見出し}} {{読み}} {{辞書}} {{本文}} {{引用}} {{日付}}`）。
- 設定（⌘,）: 文字サイズ 12〜24pt、行間 1.4〜2.0、外観（システム／ライト／ダーク）、本文の配色（標準／セピア／ダーク）、読書モード、引用の形式、ノートの保存先・テンプレート（Obsidian / Logseq プリセット）。
- 本文表示: 外字はビットマップを画像として本文中にインライン表示します。

## 既知の制限

- サブブックは個別検索では切替できます（読み込み時に自動検出）。全辞書検索と全文検索は先頭サブブックのみ対象です。
- 全文検索は索引を作成した辞書のみが対象です。索引は辞書ごとに `~/Library/Application Support/DictApp/ft/` に保存されます（広辞苑で約 350MB・作成に約 20 秒）。
- 全文検索の 1〜2 文字の語は索引を使わないため遅くなります。
- 署名は ad-hoc 署名のみで、Apple Developer ID 署名や公証は行われていません。
- App Store での配信はありません。

## ビルド・実行手順

Xcode が必要です（`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` を使用します）。

`app/Package.swift` は事前にビルドされた Rust コアの静的ライブラリ（`core/target/release/libdictcore.a`）と libeb の静的ライブラリ（`~/.local/lib`）を絶対パスで参照しているため、これらが用意されている必要があります。

アプリバンドルをビルドするには次を実行します。スクリプト内で `DEVELOPER_DIR` を設定し、`app/` で `swift build -c release` を実行した後、`build/DictApp.app` を組み立てて ad-hoc 署名します。

```sh
bash scripts/build_app.sh
```

出力されるバンドルのパスは `build/DictApp.app` です。実行するには次のようにします。

```sh
open build/DictApp.app
```

直接ビルドコマンドを実行する場合は次のとおりです。

```sh
cd app
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build -c release
```

このコマンドはバンドル化されていない実行ファイル `app/.build/release/DictApp` を生成します。

DMG を作成するには次を実行します。内部で `scripts/build_app.sh` を実行した後、`build/DictApp-1.0.1-alpha.dmg` を生成します。

```sh
bash scripts/make_dmg.sh
```

## MDict 辞書の置き場所

MDict（.mdx）は `~/Dictionaries/mdict_extracted` に展開して置きます。ZIP に .7z が入っているものは、いったん展開してから中の `.7z` も展開してください（例: `7z x -o~/Dictionaries/mdict_extracted "Genius6.zip"`）。アプリはこのフォルダ配下の `.mdx` を起動時に拾います。

## 辞書の置き場所

辞書は既定で `~/Dictionaries/epwing` に置きます。EPWING 形式の辞書フォルダ（`CATALOGS` または `catalog` を含むフォルダ）を配置してください。


## クレジット

本アプリは次のオープンソースソフトウェア（BSD-3-Clause）を使用しています。

- EB Library（libeb）— Copyright (c) Motoyuki Kasahara。EPWING 処理の基盤（静的リンク）
- コトノコ（Kotonoko）— Copyright 1998-2012 Atsushi Tagami。libeb の macOS/arm64 向けビルド修正を利用

## 関連プロジェクト

- qolibri — Qt 製の EPWING ビューア（GPL-2.0、現在も開発継続中）: https://github.com/mvf/qolibri
- コトノコ（Kotonoko）— かつての macOS 向け EPWING ビューア（BSD-3-Clause）
- EBWin / EBMac / EBPocket（EB シリーズ）— EPWING ビューアの草分け

本アプリのコードは上記いずれの実装からも流用していません（libeb・wodix の OSS のみ利用）。

## ライセンス

本アプリの独自コード（SwiftUI アプリおよび Rust コア）に加え、EPWING 処理に libeb（BSD-3-Clause ライセンス）を静的リンクしています。各ライブラリのライセンス条件に従ってください。
