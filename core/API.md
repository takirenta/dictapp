# dictcore C API additions

Header declarations to mirror in `app/Sources/CEBP/include/cebp.h`:

```c
/* Fetch a gaiji (external character) glyph as PNG bytes.
 *
 * vh    : handle returned by book_open()
 * wide  : 1 = wide font (EB_HOOK_WIDE_FONT), 0 = narrow font (EB_HOOK_NARROW_FONT)
 * code  : character code (the decimal value in the [[G:wide:code]] marker)
 * out   : caller-provided output buffer
 * outsz : byte capacity of out
 *
 * Returns the PNG byte length (> 0) on success, or a negative error code:
 *   -1 invalid argument
 *   -2 no usable font (EB_FONT_16 preferred, then first available font)
 *   -3 font width unavailable
 *   -4 font height unavailable
 *   -5 glyph bitmap unavailable
 *   -6 PNG conversion failed
 *   -7 PNG does not fit in out (or empty PNG)
 */
int gaiji_png(void *vh, int wide, int code, char *out, int outsz);
```

The font hooks (`EB_HOOK_NARROW_FONT`, `EB_HOOK_WIDE_FONT`) now write an
ASCII marker into the text stream instead of `*`:

```
[[G:<wide0or1>:<code_decimal>]]
```

For example, a wide glyph with code 0x1234 appears as `[[G:1:4660]]`.
The marker is ASCII and therefore safe in the EUC-JP text stream. The hook
always returns `EB_SUCCESS` so text reading is never aborted by a glyph.

Rust wrapper in `dictcore`:

```rust
impl Book {
    pub fn gaiji_png(&self, wide: bool, code: u32) -> Result<Vec<u8>, String>;
}
```


## Full-text entry enumeration and search

New C shim prototype (`core/csrc/shim.c`):

```c
typedef int (*eb_entry_cb)(void *ctx, const char *heading, const char *text);

/* Enumerate every unique entry in the selected subbook using libeb's
 * all-search APIs (kana + asis + alphabet), deduplicating text positions.
 * `heading` and `text` are UTF-8 (EUC-JP converted; gaiji appear as
 * [[G:wide:code]] markers). Returns the number of entries delivered,
 * 0 if the book has no all-search support, or <0 on error.
 * Stops early if the callback returns non-zero.
 */
int book_foreach_entry(void *vh, eb_entry_cb cb, void *ctx);
```

Rust API in `dictcore` (`core/src/lib.rs`):

```rust
/// Build a new SQLite FTS5 (trigram tokenizer) index for the book's selected
/// subbook 0 at `db_path`, overwriting any existing database file.
/// Schema: `entries` FTS5(heading, body) and `meta(book, title)`.
/// Returns the number of indexed entries, or an error string.
pub fn ft_build(book_path: &str, db_path: &str) -> Result<usize, String>;

/// Query an index built by `ft_build`. Returns (heading, body) pairs.
/// Queries with >= 3 characters use FTS5 MATCH (the query is quoted as a
/// phrase with inner `"` doubled) ordered by rank; shorter queries use
/// `body LIKE '%' || ? || '%'`. `limit` caps the number of results.
pub fn ft_search(db_path: &str, query: &str, limit: i32)
    -> Result<Vec<(String, String)>, String>;

/// Find headwords whose body contains a `[[R:...]]` reference to `term`.
/// Reference spans are parsed with nesting support (e.g. `[[G:...]]` inside
/// `[[R:...]]`); gaiji markers are stripped and leading arrows trimmed.
/// Terms of >= 3 chars use FTS5 MATCH for candidate rows, shorter terms use
/// a body LIKE scan. Returns deduplicated headings in row order, capped by
/// `limit` (empty when nothing matches).
pub fn ft_backlinks(db_path: &str, term: &str, limit: i32)
    -> Result<Vec<String>, String>;
```

## Full-text C ABI exports

Prototypes (also in `app/Sources/CEBP/include/cebp.h`):

```c
/* Build (or rebuild) the FTS5 full-text index for `book_path` at `db_path`.
 * Returns the number of indexed entries (>= 0) on success, or -1 on error,
 * in which case a NUL-terminated error message is written to `err`
 * (truncated cleanly on a UTF-8 character boundary if needed).
 */
int ft_build_c(const char *book_path, const char *db_path, char *err, int errsz);

/* Search `db_path` for `query`, returning at most `limit` hits.
 * Writes one `heading\tbody\n` line per hit into `out`, replacing any '\n'
 * or '\t' inside heading/body with a single space, and NUL-terminates `out`.
 * Output is truncated cleanly at a line boundary so a UTF-8 character or a
 * line is never split. Returns the number of hits (>= 0), or -1 on error.
 */
int ft_search_c(const char *db_path, const char *query, int limit,
                char *out, int outsz);

/* Find headwords whose body references `term`, returning at most `limit` hits.
 * Writes one `heading\n` line per hit into `out`, sanitizing newlines inside
 * headings to spaces and NUL-terminating `out`. Output is truncated cleanly
 * at a line boundary so a UTF-8 character or a line is never split.
 * Returns the hit count (>= 0), or -1 on error.
 */
int ft_backlinks_c(const char *db_path, const char *term, int limit,
                   char *out, int outsz);
```

Swift (`DictApp`) helpers:

```swift
// ~/Library/Application Support/DictApp/ft/<16-hex FNV-1a(book_path)>.sqlite
nonisolated static func fullTextIndexURL(for bookPath: String) -> URL;

// Runs ft_build_c off the main thread; used by DictModel.buildFullTextIndex().
// Searches via ft_search_c (limit 100) off the main thread when fullText is on,
// stripping [[G:wide:code]] gaiji markers from body text.
```

## MDict (.mdx) search C ABI exports

Backed by the `wodix` crate (`core/src/mdict.rs`). Search methods:
`0` = prefix (index prefix search), `1` = suffix (case-insensitive linear scan),
`2` = exact lookup. Bodies are converted from HTML to plain text and capped at
~1200 characters.

`mdict_search_c` keeps opened dictionaries cached in-process (memory-mapped via
`wodix::Mdx::open` when possible, with a parsed-bytes fallback), so repeated
searches for the same `mdx_path` do not re-parse or re-index the file.

```c
/* Search the MDX file at `mdx_path` for `query` using `method` (0 prefix,
 * 1 suffix, 2 exact), returning at most `limit` hits.
 * Writes one `heading\tbody\n` line per hit into `out`, replacing any '\n'
 * or '\t' inside heading/body with a single space, and NUL-terminates `out`.
 * Output is truncated cleanly at a line boundary so a UTF-8 character or a
 * line is never split. Returns the number of hits (>= 0), or -1 on error.
 */
int mdict_search_c(const char *mdx_path, const char *query, int method,
                   int limit, char *out, int outsz);

/* Walk `root` (depth <= 6), find all *.mdx files, and write sorted
 * `path\ttitle\n` lines into `out` (title = file stem). Output is
 * NUL-terminated and truncated cleanly at a line boundary. Returns the file
 * count (>= 0), or -1 on error.
 */
int mdict_scan_c(const char *root, char *out, int outsz);
```

MDict images in article bodies are preserved as `[[I:<src>]]` markers in the
plain text returned by `mdict_search_c` (the raw `src` attribute value is kept,
including query strings). Binary resources live in neighboring `.mdd` volume(s)
and can be fetched with `mdict_resource_c`:

```c
/* Load a resource from the MDD volume(s) associated with the MDX file at
 * `mdx_path`. Tries `res_name` and variants (leading slash/backslash
 * stripped, slash direction swapped, lowercase) in order.
 * Copies the raw resource bytes into `out`; the copy is binary safe and a
 * NUL byte is appended when there is room. `outsz` must be >= bytes + 1.
 * Returns the byte count (>= 0) on success, or -1 on error or if the buffer
 * is too small (or `res_name` is not found).
 */
int mdict_resource_c(const char *mdx_path, const char *res_name,
                     char *out, int outsz);
```

Rust wrapper in `dictcore`:

```rust
pub fn resource(path: &str, name: &str) -> Result<Vec<u8>, String>;
```
