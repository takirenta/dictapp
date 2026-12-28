# DictApp

EPWING 辞書ビューアの新しい macOS アプリです。UI は SwiftUI、EPWING 処理のコアは Rust、辞書の読み込みには libeb を使用しています。macOS 13 以降（arm64）を対象としています。

## スクリーンショット

全辞書検索（ライト）:

![全辞書検索](docs/screenshots/search-all.png)

全文検索（ダーク）:

![全文検索](docs/screenshots/fulltext.png)

本文の配色「セピア」:

![セピア](docs/screenshots/sepia.png)

## 現状の機能

- 辞書フォルダの走査: 起動時に既定の `~/Dictionaries/epwing` 配下を走査し、EPWING 辞書を一覧表示します。ツールバーの「フォルダを追加」から別のフォルダも選択できます。
- 検索: UI からは前方一致／後方一致／完全一致を選んで検索できます（`eb_search_word` / `eb_search_endword` / `eb_search_exactword`）。入力後 0.25 秒で自動検索します。
- 全辞書検索: 検索バーの「全辞書」にチェックを入れると、読み込んでいるすべての辞書を横断して検索し、辞書ごとにグループ化して表示します（ヒットは全体で最大 300 件）。
- 全文検索: 検索バーの「全文」にチェックを入れると、選択中の辞書の本文を対象にした全文検索を行います。初回はツールバーの「全文索引を作成」で索引（SQLite FTS5）を作成します。
- 検索履歴: 直近 50 件を保存し、検索バー右の時計ボタンから呼び出せます。
- 設定（⌘,）: 文字サイズ 12〜24pt、外観（システム／ライト／ダーク）、本文の配色（標準／セピア／ダーク）。
- 検索結果表示: 見出しと本文を表示し、本文はテキスト選択可能です。外字はビットマップを画像として本文中にインライン表示します。
- 辞書の絞り込み: サイドバー上部の欄で辞書名を絞り込めます。

## 既知の制限

- 検索は各書籍の先頭サブブックのみを対象にします（全辞書検索では全書籍の先頭サブブックを横断します）。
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

DMG を作成するには次を実行します。内部で `scripts/build_app.sh` を実行した後、`build/DictApp-0.3.0-alpha.dmg` を生成します。

```sh
bash scripts/make_dmg.sh
```

## 辞書の置き場所

辞書は既定で `~/Dictionaries/epwing` に置きます。EPWING 形式の辞書フォルダ（`CATALOGS` または `catalog` を含むフォルダ）を配置してください。

辞書データはリポジトリにもアプリバンドルにも同梱していません。

## クレジット

本アプリは次のオープンソースソフトウェア（BSD-3-Clause）を使用しています。

- EB Library（libeb）— Copyright (c) Motoyuki Kasahara。EPWING 処理の基盤（静的リンク）
- コトノコ（Kotonoko）— Copyright 1998-2012 Atsushi Tagami。libeb の macOS/arm64 向けビルド修正を利用

## 謝辞

EPWING 辞書ビューアの事実上の標準を作った EBMac / EBWin / EBPocket（EB シリーズ）の作者、石田裕久（Hirohisa Ishida）氏に敬意を表します。本アプリは氏のコードを使用していませんが、その存在がこの分野の基準になっています。

## ライセンス

本アプリの独自コード（SwiftUI アプリおよび Rust コア）に加え、EPWING 処理に libeb（BSD-3-Clause ライセンス）を静的リンクしています。各ライブラリのライセンス条件に従ってください。
