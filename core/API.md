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
