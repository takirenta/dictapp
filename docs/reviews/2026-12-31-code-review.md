# Quirel READ-ONLY コードレビュー

Swift 17ファイル、Rust core／CLI、C shim、CEBP、既存テストを静的に追跡しました。ファイル変更、ビルド、テスト実行、GUI 起動、git commit は行っていません。テスト件数は宣言数であり、実行結果ではありません。

**総評:** まずはファイル分割より、①永続データを壊す経路、②全文索引の完成品保証、③検索 Task／結果の所有権を整理すべきです。現行 Swift production 経路では、直接 libeb 呼出し、`BookHandleCache`、gaiji 取得まで `DictModel.ebLock` で覆われており、lock 漏れは確認しませんでした（`app/Sources/DictApp/DictModel.swift:107-108,633-668,1008-1027,1105-1127,1161-1207`）。問題は core API、SQLite のファイル寿命、MainActor 上の lock 待ちです。

同じ重大度内では、おおむね修正価値／工数順です。

---

## 1. Correctness bugs

### 高

1. **別ウィンドウのキーイベントが、メイン画面のお気に入りやノートを変更する**
   - `app/Sources/DictApp/Components.swift:513-522` の local monitor は `event.window` と自分の `window` を照合していません。
   - `app/Sources/DictApp/ContentView.swift:257-289` にも window guard がなく、設定・辞書順・Palette 使用中でも `⌘D`、`⌘⇧N`、`⌘⇧C` が main の `currentHit` に対して実行されます。
   - お気に入りは `app/Sources/DictApp/Stores.swift:94-100` で永続化されます。スクロールも `ContentView.swift:224-240` を通り、別窓から「戻る」が発火し得ます。
   - **最小修正:** monitor 側で `event.window === self.window` 以外は処理せず event を返す。

2. **ノートファイル名の正規化衝突で、別の語のノートを上書きする**
   - `app/Sources/DictApp/NoteWriter.swift:237-257` は記号を `_` に変え、80文字で切り詰めます。例えば `A/B` と `A:C` はどちらも `A_B.md` です。
   - `NoteWriter.swift:306-318` は既存ファイルの見出しを検証せず開き、同一辞書なら `NoteWriter.swift:275-289` が旧セクションを置換します。共通80文字 prefix を持つ語も同じ問題です。
   - **修正:** 可読名に正規化前見出しの短い安定 hash を付けるか、見出し不一致の既存ファイルを衝突エラーにする。

3. **辞書種別判定が case-sensitive で、`.MDX` を検索不能にし、UserDict を全文索引対象にする**
   - Rust scanner は拡張子を case-insensitive に受けます：`core/src/mdict.rs:657-666`。
   - 一方、`app/Sources/DictApp/Models.swift:39` と `DictModel.swift:442,553,599,834,1093,1150` は `hasSuffix(".mdx")` です。発見された `.MDX` が libeb の `book_open` に送られ、「開けません」になります。
   - `DictModel.swift:743-749,832-838` は `.usrdict` も拒否しないため、plain text を EPWING 索引化しようとして失敗し、後述の空 DB 問題につながります。
   - **修正:** case-insensitive な `DictionaryKind` と `supportsFullTextIndexing` へ一元化。

4. **複数のノート保存 Task が read-modify-write 競合を起こし、更新を失う**
   - 呼出しごとに新しい detached Task を作り、直列化がありません：`app/Sources/DictApp/ContentView.swift:472-494`。
   - `app/Sources/DictApp/NoteWriter.swift:306-318` は「存在確認→読込→merge→atomic write」を無同期で行います。
   - 同じ語の辞書 A/B を続けて保存し、両者が同じ旧内容を読むと、後の write が先の更新を消します。`atomically: true` は部分書き込みを防ぐだけで、lost update は防げません。
   - **修正:** URL 単位の actor／直列 queue で読込から書込までを一つの操作にする。

5. **全文索引に「正常に完成した一つの snapshot」という保証がない**
   - `core/src/lib.rs:253-296` は既存 DB/WAL/SHM を先に削除し、正式 path に schema を作ってから book open・列挙・commit します。失敗すると旧索引を失い、空／不完全 DB が残ります。
   - `app/Sources/DictApp/DictModel.swift:743-749` は `fileExists` だけで batch 対象から外すため、失敗残骸を retry しません。`ContentView.swift:1190-1224` も存在だけで「索引あり」と判断します。
   - 読取側も `core/src/lib.rs:303,344,501,629` は作成可能な `Connection::open` です。特に通常検索の stub 展開 `DictModel.swift:1281-1289` は存在確認なしに `ft_marker_segment_c` を呼ぶため、親 directory がある未索引 book に 0-byte DB を作り、以後「索引あり」と誤認し得ます。
   - `core/csrc/shim.c:288-303,316-318` は all-search／`eb_hit_list` の失敗を無視し、`348-358` は heading を skip、body を空にします。それでも `core/src/lib.rs:287-297` が commit し、不完全索引を成功返却します。
   - SQLite 検索は `DictModel.swift:1001-1009` で `ebLock` 外なので、再構築の unlink/recreate と競合し、エラーが「0件」になり得ます。
   - **修正:** 同一 directory の temp DB に完全構築→commit/close/検証→atomic replace。読取は `READ_ONLY`。libeb 列挙エラーは build 失敗へ伝える。

6. **「全文＋全辞書」で、索引済み book の subbook 1以降の見出し結果が消える**
   - 索引は subbook 0 だけです：`core/src/lib.rs:249-276`。
   - `app/Sources/DictApp/DictModel.swift:684-710` は索引済み book を通常見出し検索の `headingOnly` から除外します。
   - 通常の全辞書検索は全 subbook を回ります：`DictModel.swift:1164-1207`。したがって subbook 1以降にだけある見出しは、全文 ON で見出し fallback にも現れません。`DictModel.swift:687-688` の “never loses heading-only hits” はこの経路で不成立です。
   - 先頭 subbook のみの全文索引自体は既知の制限ですが、非先頭 subbook の**通常見出し結果まで失う**のは別問題です。
   - **短期修正:** 索引済み book にも全 subbook 見出し検索を行い、FT 結果と merge/dedup する。

7. **debounce 中に旧検索結果を受理でき、Palette では旧語の引用をコピーできる**
   - Main は query 変更時に `scheduleSearch()` だけを呼び（`DictModel.swift:43-54`）、generation は 250ms 後の `search()` 開始まで進みません（`DictModel.swift:251-258,539-543`）。この間に旧検索が完了すると、`568-578,585-594,713-719` の guard を通って旧 hits/status を新 query 下に publish できます。
   - Palette も同じ構造です：`app/Sources/DictApp/Palette.swift:100-102,126-143,173-203`。
   - Palette は旧 candidates も残し、preview は searching より currentCandidate を優先します（`Palette.swift:650-677`）。Return は query/generation を確認せず currentHit をコピーします（`Palette.swift:238-244,567-571`）。
   - **修正:** 入力時点で token を進め、結果に query/token を持たせ、旧結果の表示だけでなく submit も無効化する。A→B→A に備え query 比較だけでなく token が必要です。

8. **同一辞書セクション内の手書き内容を、通常のノート保存で削除する**
   - `app/Sources/DictApp/NoteWriter.swift:275-289` は既存 `## 辞書名` から次の `## ` 直前までを全て生成 block に置換します。`自分のメモ` や子見出しも残りません。
   - README の「追加または置換」（`README.md:59`）という仕様ではありますが、生成領域とユーザー追記を区別しない不可逆削除です。
   - 開始行は trim して認識する一方、終端は `hasPrefix("## ")` です（`NoteWriter.swift:275-280`）。字下げされた後続 `  ## 次の節` を認識せず、後続セクションまで消えます。
   - **修正:** 生成領域を marker で限定するか、手書き差分がある場合は上書きせず競合を返す。開始・終端の見出し判定は共通化する。

9. **MDX の `unsafe Mdx::open` が要求するファイル不変性を、呼出側が保証していない**
   - `core/src/mdict.rs:423` で unsafe open し、`332-333,403-449` は path 文字列だけを key に無期限 cache します。file identity、更新防止、invalidation がありません。
   - 使用中の wodix 0.1.0（`core/Cargo.toml:8`）は、MDX/MDD が object lifetime 中 unmodified/untruncated であることを unsafe 契約としています（`wodix-0.1.0/src/dict.rs:64-72,85-89`）。
   - 同 path 更新・truncate はこの前提を破ります。少なくとも stale 結果となり、メモリマップ領域の truncate は crash リスクです。
   - **修正:** owned-byte／owned-MDD 経路、または不変 snapshot を実際に保証する層が必要です。mtime 確認だけでは lifetime 中の変更は防げません。

### 中

1. **1〜2文字の全文検索で `%`／`_` が literal ではなく SQL LIKE wildcard になる**
   - `core/src/lib.rs:322-337,358-368` は query をそのまま `'%'||?1||'%'` に bind します。例えば `_` は任意1文字を含む行に一致します。SQL injection ではありません。
   - **修正:** `%`, `_`, escape 文字を escape した `LIKE ... ESCAPE`。ASCII case-insensitive 挙動を変えてよいなら `instr` も簡単です。

2. **候補順と実際の操作対象が一致しない**
   - `app/Sources/DictApp/DictModel.swift:175-196` の rank はコメントにある body-only 優先度を見ておらず、`Hit.fromBody` を使っていません。body-only exact heading が heading prefix hit より先に来て、`ContentView.swift:160-166,192-208` がそれを初期選択し得ます。
   - shortcut は `selectedDict` を優先（`ContentView.swift:168-175`）しますが、画面のコピー／お気に入り／ノートは `candidate.hits.first` 固定です（`ContentView.swift:1122-1124,1147-1180`）。
   - `.standard` は hits を整列するのに `.kana` は元順を使い（`DictModel.swift:193-205`）、並び替え後の選択同期もありません（`ContentView.swift:1386-1402`）。
   - **修正:** 候補 rank と canonical action hit を一つの純粋関数にし、kana でも `sortedHits` を通す。

3. **索引構築の完了結果が、選択変更後の別辞書へ適用される**
   - bookPath は capture していますが（`app/Sources/DictApp/DictModel.swift:832-855`）、完了時は現在の選択を確認せず `fullText=true`、`searchNow()` します（`DictModel.swift:856-865`）。
   - A 構築中に B を選ぶと、A 完了時に B の全文モードを切り替え、B の検索結果で A の status を上書きできます。
   - 単発と batch は独立した guard（`DictModel.swift:741-778,832-855`）なので、同じ path を二重 queue できます。ただし `buildFullTextIndexSync` の `ebLock`（`896-907`）により `ft_build` 同時実行ではなく、**直列の二回構築**です。
   - **修正:** path 単位の構築予約を共有し、完了時は `selected == bookPath` の場合だけ自動検索する。

4. **URL の生成と window 解決が不正**
   - `app/Sources/DictApp/ContentView.swift:32-36` は `.urlQueryAllowed` でエンコードして手連結します。`&` は残るため、例えば `AT&T` は受側の `URLComponents.queryItems`（`ContentView.swift:1133-1139`）で `q=AT` と別 parameter に分かれます。
   - 外部検索は `openWindow(id: "main")` を呼ばず、`NSApp.mainWindow ?? 可視window ?? NSApp.windows.first` を選びます（`ContentView.swift:1403-1405,1443-1449`）。辞書順 window を前面化したり、main が閉じている場合に正しく復帰できません。
   - **修正:** `URLComponents`／`URLQueryItem` で生成し、App レベルの URL coordinator から main scene を開く。

5. **実検索はキャンセルされず、MainActor が libeb I/O と lock 待ちを行う**
   - `searchTask` は debounce 専用です（`app/Sources/DictApp/DictModel.swift:251-258`）。実検索は局所変数の detached Task で、所有・キャンセルされません（`568-578,585-594,607-616,621-630,698-719`）。
   - 全辞書ループ `DictModel.swift:1134-1211` にも cancellation check はありません。generation は結果適用を防ぐだけで、旧 I/O・CPU・lock 使用は継続します。
   - `scan`、subbook reload、単一 EPWING 検索は MainActor 上で同期実行です（`DictModel.swift:318-387,437-468,633-678`）。索引構築が `ebLock` を保持している間は UI thread が lock 待ちになり得ます。
   - suggestion も panel 消失時の detached work キャンセルがなく、`DictModel.suggestions` は prefix 間でしか cancellation を見ません（`ContentView.swift:1275-1293`, `DictModel.swift:1237-1260`）。

6. **kana-trim 参照ジャンプが固定 sleep と共有 hits で誤分岐し、「戻る」履歴も消す**
   - `app/Sources/DictApp/DictModel.swift:512-536` は 700ms／350ms 後に `query` と `hits.isEmpty` だけを見ます。
   - 旧 hits が残っていれば新検索未完でも fallback を中止し、旧 hits が空なら元検索の正しい結果を待たず variant 検索で generation を進めて結果を破棄します。
   - variant への query 変更は通常入力と区別されず、`app/Sources/DictApp/ContentView.swift:1389-1399` が `navStack` を消します。jump 開始時の snapshot（`ContentView.swift:964-983`）が無効になります。
   - **修正:** 時刻ではなく、その jump の search generation 完了を await し、内部 retry をユーザー query 変更として公開しない。

7. **MDict backend の検索・記事・resource  semantics が他 backend と一致しない**
   - UI は method 4/5 を選べますが（`app/Sources/DictApp/ContentView.swift:612-618`）、`core/src/mdict.rs:479-577` に method 4 はなく、auto 5 も prefix/exact/heading contains だけで本文を統合していません。EPWING auto は `[0,1,3,4]` です（`DictModel.swift:115-117`）。
   - prefix は複数 article の `.first()` だけを返し、decode 失敗も空本文にします（`core/src/mdict.rs:485-492`）。suffix/contains/auto も同様です（`503-506,528-531,569-572`）。exact は全 article を返す一方、実 headword ではなく query を heading にします（`512-517`）。
   - parsed fallback は `Mdx::parse` を使い（`core/src/mdict.rs:435-449`）、parsed 側も `d.resources()` を呼びます（`361-365`）。wodix の parse は resource collection を空にするため、この fallback では MDD/local resource を取得できません（`wodix-0.1.0/src/dict.rs:105-110,153-159`）。

8. **表記ゆれ retry の scope が backend と全辞書／単一辞書で異なり、結果が辞書順に依存する**
   - 単一 EPWING は method ごとに retry します：`app/Sources/DictApp/DictModel.swift:637-667`。
   - 全辞書 EPWING pass は原 query だけを実行し、全体が0件のときだけ外側で retry／bridge します（`DictModel.swift:1057-1071,1134-1207`）。book A が原表記に hit すると、book B が variant でしか hit しない結果を拾えません。
   - 一方、MDict/UserDict は file 内でも retry します（`DictModel.swift:1031-1038`, `UserDict.swift:160-167`）。そのため、原 query の結果と variant の結果が混在するかどうかが backend と辞書順で変わります。
   - **修正:** retry を backend ごとの暗黙処理ではなく、検索 coordinator の明示的な policy にする。

9. **cold Palette が設定済みの辞書 source を使わず、cache も無効化されない**
   - `app/Sources/DictApp/Palette.swift:145-170` は shared dicts が空なら cache、初回は `~/Dictionaries/epwing` 固定だけを走査します。
   - Main の `DictModel.scan` は configured folders、MDict、UserDict、重複 title 除去を行います（`DictModel.swift:318-380`）。
   - `cachedDicts` には invalidation がなく、shared dicts が空の間は古い配列や空配列を返し続けます。
   - **修正:** Palette に独自 scan を持たせず、同じ `DictionaryCatalog` の snapshot/generation を購読する。

10. **C ABI が encoding 失敗、本文切詰め、検索エラーを区別できない**
    - `core/csrc/shim.c:64-86` は iconv の戻り値と残入出力を検査しません。`134-150` では、変換可能 prefix の後に非 EUC-JP 文字があると、prefix だけの別 query を実行できます。
    - heading/body も EILSEQ/E2BIG を返さず（`shim.c:156-175`）、Rust/Swift は成功として使います（`core/src/lib.rs:97-104,197-204`, `DictModel.swift:651-658`）。C raw body は131072 bytes、Swift/Rust output は65536 bytesなので長文切詰め経路も明確です。
    - `core/src/lib.rs:385-388,764-767,868-870` は詳細 error を `-1` に捨て、Swift は `n <= 0` を全て空配列にします（`DictModel.swift:1003-1007,1043-1047`）。
    - `core/src/lib.rs:714-720,768-773,821-879` は本文の tab/newline を空白化するため、全文検索と MDict では通常経路と異なる段落・コピー結果になります。
    - **修正:** status/error 種別、必要 bytes、truncated を返し、成功時の内容は lossless にする。

11. **backlinks は候補を先に LIMIT するため、実在する参照を返せない**
    - `core/src/lib.rs:497-536` は `max(limit*30,300)` 件の候補だけを取得し、その後 `541-557` で reference 検証します。
    - 例えば先頭300件が term を本文に含むだけで、301件目が実際の `[[R:...]]` なら0件になります。`app/Sources/DictApp/DictModel.swift:276-310` の被リンク表示にも直接影響します。
    - **修正:** 実 hit が limit に達するまで候補を page する。

12. **永続データの読込／移行失敗を「空データ」「移行完了」にする**
    - `app/Sources/DictApp/Stores.swift:115-123` は `[Favorite]` 全体の decode に1件でも失敗すると無言で `items=[]` にします。その状態から toggle すると、`94-100,125-129` が元 JSON を新配列で上書きします。
    - `app/Sources/DictApp/Migration.swift:25-30` は `try? moveItem` の成否に関係なく `didMigrateFromDictApp=true` にするため、一時的な移動失敗を retry できません。newDir 既存時も merge せず完了にします。
    - **修正:** load error を保持し、raw data を退避せずに上書きしない。Migration は成功／移行不要が確認できた場合だけ flag を立てる。

13. **Rust callback の panic が process abort になる**
    - safe な `Book::foreach_entry` は任意の `FnMut` を受け（`core/src/lib.rs:108-115`）、`unsafe extern "C" fn trampoline` がそれを直接呼びます（`116-139`）。
    - `catch_unwind` がないため、safe Rust caller の closure panic を C callback 越えに unwind できず、abort します。
    - **修正:** `catch_unwind(AssertUnwindSafe(...))` で囲み、ctx に error を保存して C へ非0を返す。

### 低

- **ノートの読みと merge 形式:** `NoteWriter.reading(for:)` は常に `【` の前方を返すため、`石母田正【いしもだしょう】` の reading が `石母田正` になります（`app/Sources/DictApp/NoteWriter.swift:150-155,207-210`）。Logseq preset は `- ## ...` を生成しますが、merge は standalone `## 辞書名` しか探さず、再保存で形式が混在します（`NoteWriter.swift:34-37,260-303`）。
- **CLI の索引出力先:** `core/src/bin/ftbatch.rs:2,26` は `Application Support/DictApp/ft`、app は `Quirel/ft` です（`DictModel.swift:879-893`）。CLI で構築しても app は参照しません。`core/API.md:123` も旧 path です。
- **Rust Hit の lifecycle:** `core/src/lib.rs:88-95,207-214` は index と Book borrow だけを保持します。旧 Hit を保持したまま再検索／select すると、C の共有 hits 配列（`core/csrc/shim.c:15-16,134-153`）経由で別検索の位置を読みます。owned snapshot または generation 検査が必要です。
- **Favorite ID の衝突:** `dict + "|" + heading` なので、`("a|b","c")` と `("a","b|c")` が同じ ID になり、toggle/remove が別項目を消せます（`app/Sources/DictApp/Models.swift:59-64`, `Stores.swift:94-106`）。
- **走査の不整合:** nested directory は `CATALOGS/catalog` の両方を認めますが、root 自体は大文字だけです（`core/src/lib.rs:575-590`）。
- **テスト文書の陳腐化:** `README.md:70` は Swift 18件／Rust 9件ですが、現行宣言は Swift 25件（`app/Tests/DictAppTests/DictAppTests.swift:6-281`）、Rust 12件（`core/src/lib.rs:945-1029`, `core/src/mdict.rs:685-767`）です。

---

## 2. Refactor priorities

1. **【中】`DictModel` を状態・backend・索引・parser に分ける**
   - `app/Sources/DictApp/DictModel.swift:39-1402` に、UI state、folder scan、検索、索引構築、MDict、backlink、suggestion、marker parser が集中しています。
   - 特に EPWING hit decode は `DictModel.swift:639-667,1111-1126,1183-1205` で三重化しており、gaiji map・limit・body 展開の差分が drift しやすい状態です。
   - 分割先: `SearchSession`、`DictionaryCatalog`、`EPWINGHitReader`、`FullTextIndexStore`、`EntryMarkupParser`。

2. **【中】Main／Palette の候補構築と Task 所有権を共通化する**
   - 検索実行自体は Palette も `DictModel.searchAllBooks` を呼んでいます（`app/Sources/DictApp/Palette.swift:173-195`）。重複しているのは主に debounce/generation/Task 管理と候補 projection です。
   - candidate grouping は `DictModel.swift:162-207` と `Palette.swift:206-230` に重複しています。
   - Main の `CandidateSort`、Palette の30件 cap など意図した差は options に残し、共通 `CandidateBuilder` に寄せるのが安全です。

3. **【中】`ContentView` から navigation／window／選択状態を抽出する**
   - `app/Sources/DictApp/ContentView.swift:82-1451` は、描画だけでなく、nav、key、note/export、URL、toast、suggestion を持ちます。
   - `navStack`／`pendingRestore`／`isNavigating`／選択状態（`ContentView.swift:91-99,160-249,964-994`）を value type の `NavigationState` にすると、fallback・back・途中入力を UI なしでテストできます。
   - View 分割はその後に `Toolbar/Results`（`497-960`）、`Reader`（`996-1188`）、`NoHitPanel`（`1190-1294`）へ行う順が差分を追いやすいです。

4. **【中】libeb と cache の所有権を呼出し規約から型の境界へ移す**
   - 現行 Swift は `ebLock` 下ですが、`BookHandleCache` 自体は lock／close／evict を持ちません（`app/Sources/DictApp/BookHandleCache.swift:4-16`）。folder 削除でも invalidate されません（`DictModel.swift:421-430`）。
   - core 側は `library_ready` が無同期で（`core/csrc/shim.c:19,56-60`）、safe な `init`／`Book::open` にも global lock がありません（`core/src/lib.rs:33-53`）。別々の Book を別 thread で使う safe Rust 呼出を防げません。
   - `EBExecutor` が handle、select/search/hit read、gaiji、close を所有し、複数 C 呼出を一つの session として直列化すべきです。

5. **【低】小さな重複と dead code を消す**
   - `Candidate`／`PaletteCandidate` は同構造です：`app/Sources/DictApp/Models.swift:26-32,67-73`。
   - 引用行変換は `NoteWriter.swift:222-228,329-332` と `ContentView.swift:421-424` に重複しています。
   - `DictModel.pickFolder()`（`DictModel.swift:433-435`）に caller はなく、`markerClose`（`1295-1315`）は test 専用です。`NoteWriter.isKanaOnly`（`NoteWriter.swift:157-166`）も現状未使用です。
   - C ABI の行 writer は `core/src/lib.rs:394-407,669-688,775-788,833-849` に重複し、truncation 時の count 仕様も不統一です。
   - `app/Package.swift:4-5,20-24` の絶対 path と `core/src/bin/ftbatch.rs:8-15,26` の hash/path 重複も、共通設定へ寄せる価値があります。

---

## 3. Refactor を unsafe にする test gaps

1. **【高】非同期検索・window・navigation の決定論テストがない**
   - 既存 query 関連は pure variant test（`app/Tests/DictAppTests/DictAppTests.swift:93-99`）だけです。
   - 唯一の EPWING 統合 test は実機の大辞林と既存 DB がなければ skip されます（`DictAppTests.swift:207-219`）。
   - 必要: gated fake backend による A→B 入力・逆順完了・cancel、Palette submit、別 window event、fallback、back、A索引構築中のB選択。sleep ではなく expectation/actor gate を使う。

2. **【高】`NoteWriter.save`／`mergedSection`／filename のテストがない**
   - 既存は template 展開だけです（`DictAppTests.swift:55-73`）。
   - 必要: A/B 同時保存、手書き・字下げ後続 section、A/B と A:C の filename 衝突、80文字衝突、invalid UTF-8、Logseq 再保存、kanji-first／kana-first reading。
   - `UserDict.append` の逐次 test はあります（`110-157`）が、現行 UI 呼出しは同期（`ContentView.swift:324-329`）なので、NoteWriter の detached race と混同しない方がよいです。

3. **【高】FTS 再構築と C shim の失敗経路が無カバー**
   - Rust は backlink 基本形と scan writer 3件（`core/src/lib.rs:945-1029`）、MDict HTML 変換（`core/src/mdict.rs:685-767`）だけです。
   - 必要: 旧 DB 保全、失敗残骸を作らない、missing file を作らない、列挙失敗、検索中再構築、subbook 1、iconv、長文、UTF-8境界、canary、null/0/負数、301件目 backlink。

4. **【高】backend matrix と Main／Palette parity がない**
   - 既存は dictionary block sort（`DictAppTests.swift:159-179`）のみで、`rebuildCandidates`、Palette、MDict `search_in`、UserDict method、variant scope の test がありません。
   - 必要: tiny EPWING／MDX／usrdict fixture で method 0…5、limit、fromBody、unsupported error、複数 article、`.MDX`、cold Palette、candidate cap/order を表で固定する。

5. **【中】永続化と lock 規約の test がない**
   - Stores、Migration、folder round-trip、BookHandleCache の invalidation が未検証です。
   - 既存 test は global `UserDefaults.standard` を変更しています（`DictAppTests.swift:159-179`）。まず injectable suite へ移し、並列実行による汚染を防ぐべきです。
   - libeb には instrumented shim で active call 数・handle/subbook を記録し、検索・索引・gaiji 同時実行の `maxActive == 1` を検証する価値があります。

---

## 4. 小さく behavior-preserving な refactor 手順

**原則:** 正常系の検索順・保存 bytes・公開 ABI を変える修正と、抽出を同じ commit にしません。上記 bug fix は対応する抽出の直後に、回帰テスト付きの独立 commit とします。

1. **正常系の characterization を先に固定する**
   - marker、heading、candidate grouping、引用、Note merge、FT query、C writer の現行正常出力を test 化。
   - `markerClose` の test は production の `markerCloseIndex` に向け直す。
   - 検証:
     ```sh
     cd core && cargo test --release -- --test-threads=1
     cd ../app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

2. **純粋型と重複処理を抽出する**
   - `DictionaryKind`、`CandidateBuilder`（Main/Palette の現行 policy を options で保持）、`CitationFormatter`、`EPWINGHitReader` を導入。
   - 現行の hit 順、30件 cap、引用 bytes、gaiji 引数差は変えない。
   - 検証:
     ```sh
     cd app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter CandidateBuilderTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

3. **`NoteWriter` を pure section codec と `NoteStore` に分ける**
   - View から file I/O を除き、逐次保存の入出力を変えずに URL 単位の coordinator へ移す。
   - filename hash、手書き保護、外部変更検出は別の bug-fix commit。
   - 検証:
     ```sh
     cd app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter NoteStoreTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter NoteTemplateTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

4. **Rust の `IndexWriter`／read opener／行 writer を抽出し、Swift 側に `FullTextIndexStore` を置く**
   - まず現行の正式 path・ABI・正常検索結果を保ったまま移動する。
   - temp→atomic replace、`READ_ONLY`、schema/meta 検証、列挙 error 伝播は次の独立修正。
   - 検証:
     ```sh
     cd core && cargo test --release index_store -- --test-threads=1
     cargo test --release c_abi -- --test-threads=1
     cargo test --release -- --test-threads=1
     cargo build --release
     cd ../app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

5. **backend protocol と `EBExecutor` を導入する**
   - EPWING／MDict／UserDict を protocol 化し、BookHandleCache と lock を executor 内へ移す。
   - この段階では現行の検索順、lock 範囲、retry policy を変えない。
   - 検証:
     ```sh
     cd core && cargo test --release -- --test-threads=1 && cargo build --release
     cd ../app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter EBExecutorTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

6. **`SearchSession` を抽出し、Main／Palette に適用する**
   - debounce、worker handle、generation、status を一箇所に集約。最初は現行 timing を保ち、その後に即時 invalidation・cancel・MainActor offload を別修正にする。
   - 検証:
     ```sh
     cd app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter SearchSessionTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter PaletteModelTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

7. **`NavigationState`／`MainWindowCoordinator` を抽出してから View を分割し、dead code を消す**
   - 純粋遷移を先に同じ結果で抽出し、その後に window guard・URL 修正・View 分割を行う。
   - 最後に `pickFolder`、legacy parser、未使用 model 重複を削除する。
   - 検証:
     ```sh
     cd app && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter NavigationStateTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel --filter MainWindowCoordinatorTests
     DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
     ```

---

## 最初に行う3つの refactor

1. **`NoteWriter` → pure codec ＋ `NoteStore`**
   - 範囲が小さく独立していて、filename 衝突、lost update、手書き領域という実ユーザーデータの損失を直接止められます。逐次保存 bytes の golden test を足場に、最も低リスクで効果を出せます。

2. **全文索引処理 → Rust `IndexWriter` ＋ Swift `FullTextIndexStore`**
   - 非 atomic 再構築、0-byte DB、列挙失敗、fileExists 判定、subbook 欠落が同じ所有権の不明確さから起きています。ここを一つの store にすると、UI・CLI・検索が同じ完成品契約を使えます。

3. **検索処理 → `SearchSession` ＋ backend protocol／`EBExecutor`**
   - 最大の構造的杠杆です。Main／Palette の stale 結果、cancel 不能、MainActor 上の lock 待ち、retry の drift、DictModel の god object を同じ境界で整理でき、その後の `ContentView` 分割も安全になります。