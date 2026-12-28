# scripts

`scripts/build_app.sh` は `app/` でリリースビルド（`swift build -c release`）を実行し、`build/DictApp.app` を組み立てて ad-hoc 署名した後、そのパスを出力します。`scripts/make_dmg.sh` は `build_app.sh` を実行してから `hdiutil` で `build/DictApp-0.1.0-alpha.dmg` を作成します。いずれもリポジトリのルートから `bash scripts/build_app.sh` / `bash scripts/make_dmg.sh` の形で実行できます。
