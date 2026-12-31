//! Rust wrapper over the C shim for libeb (EPWING).

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::sync::atomic::{AtomicU64, Ordering};

use rusqlite::{params, params_from_iter, types::Value, Connection, OpenFlags};

pub mod mdict;

static COUNTER: AtomicU64 = AtomicU64::new(0);

mod ffi {
    use super::*;
    extern "C" {
        pub fn dict_init() -> c_int;
        pub fn book_open(path: *const c_char) -> *mut c_void;
        pub fn book_subbook_count(h: *mut c_void) -> c_int;
        pub fn book_subbook_title(h: *mut c_void, idx: c_int, out: *mut c_char, outsz: c_int) -> c_int;
        pub fn book_select(h: *mut c_void, idx: c_int) -> c_int;
        pub fn book_search(h: *mut c_void, method: c_int, word: *const c_char, max: c_int) -> c_int;
        pub fn book_hit_heading(h: *mut c_void, i: c_int, out: *mut c_char, outsz: c_int) -> c_int;
        pub fn book_hit_text(h: *mut c_void, i: c_int, out: *mut c_char, outsz: c_int) -> c_int;
        pub fn book_foreach_entry(
            h: *mut c_void,
            cb: Option<unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char) -> c_int>,
            ctx: *mut c_void,
        ) -> c_int;
        pub fn gaiji_png(h: *mut c_void, wide: c_int, code: c_int, out: *mut c_char, outsz: c_int) -> c_int;
        pub fn gaiji_font_list(h: *mut c_void, out: *mut c_int, max: c_int) -> c_int;
        pub fn gaiji_png_font(h: *mut c_void, font_code: c_int, wide: c_int, code: c_int, out: *mut c_char, outsz: c_int) -> c_int;
        pub fn book_close(h: *mut c_void);
    }
}

pub fn init() -> Result<(), String> {
    unsafe {
        if ffi::dict_init() != 0 {
            return Err("eb_initialize_library failed".into());
        }
    }
    Ok(())
}

pub struct Book {
    h: *mut c_void,
}

const ENTRY_STOP_ERR: c_int = 1;
const ENTRY_STOP_PANIC: c_int = 2;

struct EntryCtx<'a> {
    f: &'a mut dyn FnMut(&str, &str) -> Result<(), String>,
    err: Option<String>,
}

fn panic_payload_message(payload: Box<dyn std::any::Any + Send>) -> String {
    if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else {
        "<non-string panic>".to_string()
    }
}

unsafe extern "C" fn entry_trampoline(
    ctx: *mut c_void,
    heading: *const c_char,
    text: *const c_char,
) -> c_int {
    let ctx = &mut *(ctx as *mut EntryCtx<'_>);
    let h = if heading.is_null() {
        String::new()
    } else {
        CStr::from_ptr(heading).to_string_lossy().into_owned()
    };
    let t = if text.is_null() {
        String::new()
    } else {
        CStr::from_ptr(text).to_string_lossy().into_owned()
    };
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| (ctx.f)(&h, &t))) {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            ctx.err = Some(e);
            ENTRY_STOP_ERR
        }
        Err(payload) => {
            ctx.err = Some(panic_payload_message(payload));
            ENTRY_STOP_PANIC
        }
    }
}

impl Book {
    pub fn open(path: &str) -> Result<Book, String> {
        let c = CString::new(path).map_err(|_| "bad path".to_string())?;
        let h = unsafe { ffi::book_open(c.as_ptr()) };
        if h.is_null() {
            return Err(format!("cannot open book: {path}"));
        }
        Ok(Book { h })
    }

    pub fn subbooks(&self) -> Vec<String> {
        let n = unsafe { ffi::book_subbook_count(self.h) };
        let mut out = Vec::new();
        for i in 0..n.max(0) {
            let mut buf = [0u8; 256];
            let rc = unsafe {
                ffi::book_subbook_title(self.h, i, buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
            };
            if rc == 0 {
                let s = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
                out.push(s.to_string_lossy().to_string());
            }
        }
        out
    }

    pub fn select(&self, idx: usize) -> Result<(), String> {
        let rc = unsafe { ffi::book_select(self.h, idx as c_int) };
        if rc != 0 { Err("select failed".into()) } else { Ok(()) }
    }

    /// method: 0=word(前方), 1=endword(後方), 2=exactword(完全)
    ///
    /// Hits borrow the book, so they cannot outlive it:
    ///
    /// ```compile_fail
    /// let hit = {
    ///     let book = dictcore::Book::open("somebook").unwrap();
    ///     book.search(0, "word", 1).unwrap().remove(0)
    /// }; // `book` is dropped here while `hit` still borrows it
    /// let _ = hit.heading();
    /// ```
    pub fn search(&self, method: i32, word: &str, max: i32) -> Result<Vec<Hit<'_>>, String> {
        let c = CString::new(word).map_err(|_| "bad word".to_string())?;
        let n = unsafe { ffi::book_search(self.h, method, c.as_ptr(), max) };
        if n < 0 {
            return Err(format!("search failed: {n}"));
        }
        Ok((0..n).map(|i| Hit { book: self, idx: i }).collect())
    }

    fn hit_heading(&self, i: i32) -> String {
        let mut buf = vec![0u8; 4096];
        let rc = unsafe {
            ffi::book_hit_heading(self.h, i, buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
        };
        if rc != 0 { return String::new(); }
        unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) }.to_string_lossy().to_string()
    }

    /// Enumerate all entries of the selected subbook, calling `f(heading, body)`.
    /// Returns the number of entries delivered. Stops early if `f` returns an error.
    pub fn foreach_entry<F>(&self, mut f: F) -> Result<usize, String>
    where
        F: FnMut(&str, &str) -> Result<(), String>,
    {
        let mut ctx = EntryCtx { f: &mut f, err: None };
        let rc = unsafe {
            ffi::book_foreach_entry(
                self.h,
                Some(entry_trampoline),
                &mut ctx as *mut EntryCtx<'_> as *mut c_void,
            )
        };
        if let Some(e) = ctx.err {
            return Err(e);
        }
        if rc < 0 {
            return Err(format!("entry enumeration failed: {rc}"));
        }
        Ok(rc as usize)
    }

    /// Fetch an external character glyph as PNG bytes.
    /// `wide` selects the wide (1) or narrow (0) font; `code` is the glyph code.
    pub fn gaiji_png(&self, wide: bool, code: u32) -> Result<Vec<u8>, String> {
        let mut buf = vec![0u8; 4096];
        let n = unsafe {
            ffi::gaiji_png(
                self.h,
                if wide { 1 } else { 0 },
                code as c_int,
                buf.as_mut_ptr() as *mut c_char,
                buf.len() as c_int,
            )
        };
        if n < 0 {
            return Err(format!("gaiji_png failed: {n}"));
        }
        buf.truncate(n as usize);
        Ok(buf)
    }

    /// Available EB font codes (0=16px, 1=24px, 2=30px, 3=48px).
    pub fn fonts(&self) -> Vec<i32> {
        let mut buf = [0i32; 8];
        let n = unsafe { ffi::gaiji_font_list(self.h, buf.as_mut_ptr(), 8) };
        if n <= 0 { return vec![]; }
        buf[..n as usize].to_vec()
    }

    /// Gaiji glyph PNG using a specific EB font code.
    pub fn gaiji_png_font(&self, font_code: i32, wide: bool, code: u32) -> Result<Vec<u8>, String> {
        let mut buf = vec![0u8; 4096];
        let n = unsafe {
            ffi::gaiji_png_font(self.h, font_code, if wide { 1 } else { 0 }, code as c_int,
                                buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
        };
        if n < 0 { return Err(format!("gaiji_png_font failed: {n}")); }
        buf.truncate(n as usize);
        Ok(buf)
    }

    fn hit_text(&self, i: i32) -> String {
        let mut buf = vec![0u8; 65536];
        let rc = unsafe {
            ffi::book_hit_text(self.h, i, buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
        };
        if rc != 0 { return String::new(); }
        unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) }.to_string_lossy().to_string()
    }
}

pub struct Hit<'a> {
    book: &'a Book,
    idx: i32,
}

impl Hit<'_> {
    pub fn heading(&self) -> String { self.book.hit_heading(self.idx) }
    pub fn text(&self) -> String { self.book.hit_text(self.idx) }
}

impl Drop for Book {
    fn drop(&mut self) {
        unsafe { ffi::book_close(self.h) }
    }
}


fn flush_insert_batch(
    tx: &rusqlite::Transaction<'_>,
    batch: &mut Vec<(String, String)>,
) -> Result<(), String> {
    if batch.is_empty() {
        return Ok(());
    }
    let mut sql = String::from("INSERT INTO entries(heading, body) VALUES ");
    for i in 0..batch.len() {
        if i > 0 {
            sql.push(',');
        }
        sql.push_str("(?,?)");
    }
    let mut vals: Vec<Value> = Vec::with_capacity(batch.len() * 2);
    for (h, b) in batch.iter() {
        vals.push(Value::Text(h.clone()));
        vals.push(Value::Text(b.clone()));
    }
    tx.execute(&sql, params_from_iter(vals.iter()))
        .map_err(|e| format!("insert entries: {e}"))?;
    batch.clear();
    Ok(())
}

fn ft_remove_db_files(path: &str) {
    let _ = std::fs::remove_file(path);
    for suffix in ["-wal", "-shm", "-journal"] {
        let _ = std::fs::remove_file(format!("{path}{suffix}"));
    }
}

fn ft_open_read_only(db_path: &str) -> Result<Connection, String> {
    Connection::open_with_flags(db_path, OpenFlags::SQLITE_OPEN_READ_ONLY)
        .map_err(|e| format!("open db: {e}"))
}

/// Build an FTS5 trigram full-text index of a book's selected subbook (subbook 0).
/// Builds into a temporary file in the same directory and atomically replaces
/// `db_path` on success; on failure the previous `db_path` is left untouched.
/// Returns the number of indexed entries.
pub fn ft_build(book_path: &str, db_path: &str) -> Result<usize, String> {
    init()?;
    let tmp_path = format!(
        "{db_path}.tmp.{}.{}",
        std::process::id(),
        COUNTER.fetch_add(1, Ordering::Relaxed)
    );
    ft_remove_db_files(&tmp_path);

    let built = (|| -> Result<usize, String> {
        let mut conn = Connection::open(&tmp_path).map_err(|e| format!("open db: {e}"))?;
        conn.execute_batch(
            "CREATE VIRTUAL TABLE entries USING fts5(heading, body, tokenize='trigram');
             CREATE TABLE meta(book TEXT, title TEXT);",
        )
        .map_err(|e| format!("create schema: {e}"))?;

        let book = Book::open(book_path)?;
        book.select(0)?;
        let title = book.subbooks().into_iter().next().unwrap_or_default();

        let tx = conn.transaction().map_err(|e| format!("begin: {e}"))?;
        tx.execute(
            "INSERT INTO meta(book, title) VALUES (?1, ?2)",
            params![book_path, title],
        )
        .map_err(|e| format!("insert meta: {e}"))?;

        let mut batch: Vec<(String, String)> = Vec::with_capacity(1000);
        let mut total = 0usize;
        book.foreach_entry(|heading, body| {
            batch.push((heading.to_string(), body.to_string()));
            total += 1;
            if batch.len() >= 1000 {
                flush_insert_batch(&tx, &mut batch)?;
            }
            Ok(())
        })?;
        flush_insert_batch(&tx, &mut batch)?;
        tx.commit().map_err(|e| format!("commit: {e}"))?;
        drop(conn);
        for suffix in ["-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{tmp_path}{suffix}"));
        }
        Ok(total)
    })();

    match built {
        Ok(total) => {
            if let Err(e) = std::fs::rename(&tmp_path, db_path) {
                ft_remove_db_files(&tmp_path);
                return Err(format!("replace db: {e}"));
            }
            // Drop any stale sidecars belonging to the replaced db.
            for suffix in ["-wal", "-shm"] {
                let _ = std::fs::remove_file(format!("{db_path}{suffix}"));
            }
            Ok(total)
        }
        Err(e) => {
            ft_remove_db_files(&tmp_path);
            Err(e)
        }
    }
}

/// Escape SQL LIKE wildcards (`\`, `%`, `_`) so the value matches literally
/// when used with `ESCAPE '\'`.
fn like_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(c);
            }
            _ => out.push(c),
        }
    }
    out
}

/// Search the index. Queries of >= 3 chars use FTS5 MATCH (quoted phrase) ordered
/// by rank; shorter queries fall back to a body LIKE substring scan.
pub fn ft_search(db_path: &str, query: &str, limit: i32) -> Result<Vec<(String, String)>, String> {
    let conn = ft_open_read_only(db_path)?;
    let mut out = Vec::new();
    if query.chars().count() >= 3 {
        let escaped = query.replace('"', "\"\"");
        let match_expr = format!("\"{escaped}\"");
        let mut stmt = conn
            .prepare(
                "SELECT heading, body FROM entries
                 WHERE entries MATCH ?1 ORDER BY rank LIMIT ?2",
            )
            .map_err(|e| format!("prepare: {e}"))?;
        let rows = stmt
            .query_map(params![match_expr, limit], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })
            .map_err(|e| format!("query: {e}"))?;
        for row in rows {
            out.push(row.map_err(|e| format!("row: {e}"))?);
        }
    } else {
        let escaped = like_escape(query);
        let mut stmt = conn
            .prepare(
                "SELECT heading, body FROM entries
                 WHERE heading LIKE '%'||?1||'%' ESCAPE '\\'
                    OR body LIKE '%'||?1||'%' ESCAPE '\\' LIMIT ?2",
            )
            .map_err(|e| format!("prepare: {e}"))?;
        let rows = stmt
            .query_map(params![escaped, limit], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })
            .map_err(|e| format!("query: {e}"))?;
        for row in rows {
            out.push(row.map_err(|e| format!("row: {e}"))?);
        }
    }
    Ok(out)
}


/// Heading-only FTS lookup (trigram phrase on the `heading` column, LIKE for short queries).
pub fn ft_heading_search(db_path: &str, query: &str, limit: i32) -> Result<Vec<String>, String> {
    let conn = ft_open_read_only(db_path)?;
    let mut out = Vec::new();
    if query.chars().count() >= 3 {
        let escaped = query.replace('"', "\"\"");
        let match_expr = format!("heading : \"{escaped}\"");
        let mut stmt = conn
            .prepare("SELECT heading FROM entries WHERE entries MATCH ?1 LIMIT ?2")
            .map_err(|e| format!("prepare: {e}"))?;
        let rows = stmt
            .query_map(params![match_expr, limit], |row| row.get::<_, String>(0))
            .map_err(|e| format!("query: {e}"))?;
        for row in rows {
            out.push(row.map_err(|e| format!("row: {e}"))?);
        }
    } else {
        let escaped = like_escape(query);
        let mut stmt = conn
            .prepare(
                "SELECT heading FROM entries
                 WHERE heading LIKE '%'||?1||'%' ESCAPE '\\' LIMIT ?2",
            )
            .map_err(|e| format!("prepare: {e}"))?;
        let rows = stmt
            .query_map(params![escaped, limit], |row| row.get::<_, String>(0))
            .map_err(|e| format!("query: {e}"))?;
        for row in rows {
            out.push(row.map_err(|e| format!("row: {e}"))?);
        }
    }
    Ok(out)
}

/// C entry for Swift: write heading-only matches, one per line (sanitized).
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn ft_heading_search_c(
    db_path: *const c_char,
    query: *const c_char,
    limit: c_int,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(db), Some(q)) = (ft_c_str(db_path), ft_c_str(query)) else {
        return -1;
    };
    let hits = match ft_heading_search(&db, &q, limit) {
        Ok(h) => h,
        Err(_) => return -1,
    };
    let mut buf = String::new();
    for heading in &hits {
        buf.push_str(&ft_sanitize_field(heading));
        buf.push('\n');
    }
    if !out.is_null() && outsz > 0 {
        let cap = (outsz as usize).saturating_sub(1);
        let mut end = 0usize;
        for line in buf.split_inclusive('\n') {
            if end + line.len() > cap {
                break;
            }
            end += line.len();
        }
        unsafe {
            std::ptr::copy_nonoverlapping(buf.as_ptr(), out as *mut u8, end);
            *out.add(end) = 0;
        }
    }
    hits.len() as c_int
}

/// Extract the inner text of every `[[R:...]]` span from `body`, honoring
/// nested markers such as `[[G:...]]` inside a reference span.
fn ft_r_spans(body: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let bytes = body.as_bytes();
    let mut search = 0usize;
    while let Some(rel) = body[search..].find("[[R:") {
        let start = search + rel;
        let inner_start = start + 4;
        let mut i = inner_start;
        let mut depth = 1usize;
        let mut end = None;
        while i < bytes.len() {
            if body[i..].starts_with("[[") {
                depth += 1;
                i += 2;
            } else if body[i..].starts_with("]]") {
                depth -= 1;
                if depth == 0 {
                    end = Some(i);
                    break;
                }
                i += 2;
            } else {
                let ch = body[i..].chars().next().unwrap();
                i += ch.len_utf8();
            }
        }
        match end {
            Some(end_idx) => {
                out.push(&body[inner_start..end_idx]);
                search = end_idx + 2;
            }
            None => break,
        }
    }
    out
}

/// Remove nested `[[G:...]]` markers from reference inner text.
fn ft_strip_gaiji(ref_text: &str) -> String {
    let mut out = String::with_capacity(ref_text.len());
    let mut i = 0usize;
    while i < ref_text.len() {
        if ref_text[i..].starts_with("[[G:") {
            if let Some(end_rel) = ref_text[i + 4..].find("]]") {
                i = i + 4 + end_rel + 2;
                continue;
            }
        }
        let ch = ref_text[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// 研究社 EPWING の参照マーカー「ＳＭＣ：Ｅ<見出し>ＳＭＣ：Ｓ」を脱がして中身だけ残す。
fn ft_strip_smc(s: &str) -> String {
    s.replace("ＳＭＣ：Ｅ", "")
        .replace("ＳＭＣ：Ｓ", "")
        .replace("ＳＭＣ:E", "")
        .replace("ＳＭＣ:S", "")
        .replace("SMC:E", "")
        .replace("SMC:S", "")
}

fn ft_clean_ref_text(inner: &str) -> String {
    let stripped = ft_strip_smc(&ft_strip_gaiji(inner));
    let trimmed = stripped.trim();
    let cleaned = trimmed.trim_start_matches(|c: char| {
        c.is_whitespace() || matches!(c, '→' | '⇒' | '⇔' | '➡' | '▶' | '▸')
    });
    cleaned.trim_end().to_string()
}

fn ft_first_bracket_content(s: &str) -> Option<&str> {
    let start = s.find('【')? + '【'.len_utf8();
    let rest = &s[start..];
    let end = rest.find('】')?;
    Some(&rest[..end])
}

/// True when `body` contains a `[[R:...]]` reference matching `term`.
fn ft_backlink_matches(term: &str, body: &str) -> bool {
    for inner in ft_r_spans(body) {
        let cleaned = ft_clean_ref_text(inner);
        if cleaned.contains(term)
            || ft_first_bracket_content(&cleaned).map(|x| x == term).unwrap_or(false)
        {
            return true;
        }
    }
    false
}

/// Find headwords whose body contains a `[[R:...]]` reference to `term`.
/// Long terms (>= 3 chars) use the FTS5 index for candidate rows; shorter
/// terms use a body LIKE scan. Returns deduplicated headings in row order.
pub fn ft_backlinks(db_path: &str, term: &str, limit: i32) -> Result<Vec<String>, String> {
    if limit <= 0 {
        return Ok(Vec::new());
    }
    let conn = ft_open_read_only(db_path)?;
    let page_size = ((limit as i64) * 30).max(300);
    // ponytail: cap total candidate rows scanned at limit * 100 so body-only
    // matches cannot force an unbounded walk through the whole index.
    let max_scanned = (limit as i64) * 100;
    let limit = limit as usize;
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    let mut scanned: i64 = 0;
    let mut offset: i64 = 0;

    if term.chars().count() >= 3 {
        let escaped = term.replace('"', "\"\"");
        let match_expr = format!("\"{escaped}\"");
        let mut stmt = conn
            .prepare(
                "SELECT heading, body FROM entries
                 WHERE entries MATCH ?1 LIMIT ?2 OFFSET ?3",
            )
            .map_err(|e| format!("prepare: {e}"))?;
        while out.len() < limit && scanned < max_scanned {
            let mut page_count = 0usize;
            {
                let mapped = stmt
                    .query_map(params![match_expr, page_size, offset], |row| {
                        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
                    })
                    .map_err(|e| format!("query: {e}"))?;
                for row in mapped {
                    let (heading, body) = row.map_err(|e| format!("row: {e}"))?;
                    page_count += 1;
                    scanned += 1;
                    if ft_backlink_matches(term, &body) && seen.insert(heading.clone()) {
                        out.push(heading);
                        if out.len() >= limit {
                            break;
                        }
                    }
                    if scanned >= max_scanned {
                        break;
                    }
                }
            }
            if page_count < page_size as usize {
                break;
            }
            offset += page_size;
        }
    } else {
        let escaped = like_escape(term);
        let mut stmt = conn
            .prepare(
                "SELECT heading, body FROM entries
                 WHERE body LIKE '%'||?1||'%' ESCAPE '\\' LIMIT ?2 OFFSET ?3",
            )
            .map_err(|e| format!("prepare: {e}"))?;
        while out.len() < limit && scanned < max_scanned {
            let mut page_count = 0usize;
            {
                let mapped = stmt
                    .query_map(params![escaped, page_size, offset], |row| {
                        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
                    })
                    .map_err(|e| format!("query: {e}"))?;
                for row in mapped {
                    let (heading, body) = row.map_err(|e| format!("row: {e}"))?;
                    page_count += 1;
                    scanned += 1;
                    if ft_backlink_matches(term, &body) && seen.insert(heading.clone()) {
                        out.push(heading);
                        if out.len() >= limit {
                            break;
                        }
                    }
                    if scanned >= max_scanned {
                        break;
                    }
                }
            }
            if page_count < page_size as usize {
                break;
            }
            offset += page_size;
        }
    }
    Ok(out)
}

/// Walk `root` (depth <= 4) and collect directories holding a CATALOGS/catalog file.
pub fn scan_books(root: &str) -> Vec<String> {
    fn walk(dir: &std::path::Path, depth: usize, out: &mut Vec<String>) {
        if depth > 4 {
            return;
        }
        if let Ok(rd) = std::fs::read_dir(dir) {
            for e in rd.flatten() {
                let p = e.path();
                let name = e.file_name().to_string_lossy().to_string();
                if name.starts_with('.') || name == "~" {
                    continue;
                }
                if p.is_dir() {
                    if p.join("CATALOGS").is_file() || p.join("catalog").is_file() {
                        out.push(p.to_string_lossy().to_string());
                    }
                    walk(&p, depth + 1, out);
                }
            }
        }
    }
    let mut out = Vec::new();
    let p = std::path::Path::new(root);
    // the root itself may be a book
    if p.join("CATALOGS").is_file() {
        out.push(root.to_string());
    } else {
        walk(p, 1, &mut out);
    }
    out.sort();
    out
}

/// Extract the text after a `◇見出し` line inside `body`, up to the next ◇/¶/blank line.
fn extract_marker_segment(body: &str, marker: &str) -> Option<String> {
    let lines: Vec<&str> = body.split('\n').collect();
    let idx = lines.iter().position(|l| l.trim() == marker)?;
    let mut out: Vec<&str> = Vec::new();
    for l in &lines[idx + 1..] {
        let t = l.trim_start();
        if t.is_empty() || t.starts_with('◇') || t.starts_with('¶') || t.starts_with('◆') || t.starts_with('▲') {
            break;
        }
        out.push(l);
    }
    if out.is_empty() {
        return None;
    }
    Some(out.join("\n").trim_end().to_string())
}

/// Split-entry expansion: dictionaries such as ジーニアス和英 index bare 「◇見出し」 stubs as
/// heading hits while the real text lives inside another block (e.g. みんしゅ[民主]). Search the
/// dictionary's own full-text index for a block containing the marker line and return the text
/// that follows it. Returns bytes written, or -1.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn ft_marker_segment_c(
    db_path: *const c_char,
    marker: *const c_char,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(db), Some(marker)) = (ft_c_str(db_path), ft_c_str(marker)) else {
        return -1;
    };
    let Ok(conn) = ft_open_read_only(&db) else {
        return -1;
    };
    let like = format!("%{}%", like_escape(&marker));
    let Ok(mut stmt) =
        conn.prepare("SELECT body FROM entries WHERE body LIKE ?1 ESCAPE '\\' LIMIT 60")
    else {
        return -1;
    };
    let Ok(rows) = stmt.query_map(params![like], |row| row.get::<_, String>(0)) else {
        return -1;
    };
    for body in rows.flatten() {
        if let Some(seg) = extract_marker_segment(&body, &marker) {
            ft_write_c_string(out, outsz, &seg);
            return seg.len().min(c_int::MAX as usize) as c_int;
        }
    }
    -1
}

/// C entry for Swift: writes "path\ttitle\n" lines (UTF-8) into out; returns book count.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn scan_books_c(root: *const c_char, out: *mut c_char, outsz: c_int) -> c_int {
    let Some(root) = ft_c_str(root) else {
        return -1;
    };
    if out.is_null() || outsz <= 0 {
        return -1;
    }
    init().ok();
    let paths = scan_books(&root);
    let mut buf = String::new();
    for p in paths {
        let title = Book::open(&p).map(|b| b.subbooks().into_iter().next().unwrap_or_default()).unwrap_or_default();
        if title.is_empty() { continue; }
        buf.push_str(&format!("{p}\t{title}\n"));
    }
    write_scan_lines_c(out, outsz, &buf)
}

fn write_scan_lines_c(out: *mut c_char, outsz: c_int, buf: &str) -> c_int {
    if out.is_null() || outsz <= 0 {
        return -1;
    }
    let cap = (outsz as usize).saturating_sub(1);
    let mut end = 0usize;
    let mut count = 0usize;
    for line in buf.split_inclusive('\n') {
        if end + line.len() > cap {
            break;
        }
        end += line.len();
        count += 1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf.as_ptr(), out as *mut u8, end);
        *out.add(end) = 0;
    }
    count.min(c_int::MAX as usize) as c_int
}

fn ft_c_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    Some(unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned())
}

/// Write `text` into a caller buffer as a NUL-terminated C string, truncating
/// on a UTF-8 character boundary.
fn ft_write_c_string(out: *mut c_char, outsz: c_int, text: &str) {
    if out.is_null() || outsz <= 0 {
        return;
    }
    let cap = (outsz as usize).saturating_sub(1);
    let mut end = text.len().min(cap);
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(text.as_ptr(), out as *mut u8, end);
        *out.add(end) = 0;
    }
}

fn ft_sanitize_field(s: &str) -> String {
    if !s.contains('\n') && !s.contains('\t') {
        return s.to_string();
    }
    s.chars()
        .map(|c| if c == '\n' || c == '\t' { ' ' } else { c })
        .collect()
}

/// C entry for Swift: build the FTS5 full-text index for `book_path` at
/// `db_path`. Returns the number of indexed entries (>= 0), or -1 on error
/// with a NUL-terminated message written to `err`.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn ft_build_c(
    book_path: *const c_char,
    db_path: *const c_char,
    err: *mut c_char,
    errsz: c_int,
) -> c_int {
    let result = (|| -> Result<usize, String> {
        let book = ft_c_str(book_path).ok_or_else(|| "null book_path".to_string())?;
        let db = ft_c_str(db_path).ok_or_else(|| "null db_path".to_string())?;
        ft_build(&book, &db)
    })();
    match result {
        Ok(n) => n.min(c_int::MAX as usize) as c_int,
        Err(e) => {
            ft_write_c_string(err, errsz, &e);
            -1
        }
    }
}

/// C entry for Swift: query an index and write `heading\tbody\n` lines into
/// `out`. Tabs/newlines inside fields become spaces; output is NUL-terminated
/// and truncated only at a complete line boundary. Returns the hit count
/// (>= 0), or -1 on error.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn ft_search_c(
    db_path: *const c_char,
    query: *const c_char,
    limit: c_int,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(db), Some(q)) = (ft_c_str(db_path), ft_c_str(query)) else {
        return -1;
    };
    let hits = match ft_search(&db, &q, limit) {
        Ok(h) => h,
        Err(_) => return -1,
    };
    let mut buf = String::new();
    for (heading, body) in &hits {
        buf.push_str(&ft_sanitize_field(heading));
        buf.push('\t');
        buf.push_str(&ft_sanitize_field(body));
        buf.push('\n');
    }
    if !out.is_null() && outsz > 0 {
        let cap = (outsz as usize).saturating_sub(1);
        let mut end = 0usize;
        for line in buf.split_inclusive('\n') {
            if end + line.len() > cap {
                break;
            }
            end += line.len();
        }
        unsafe {
            std::ptr::copy_nonoverlapping(buf.as_ptr(), out as *mut u8, end);
            *out.add(end) = 0;
        }
    }
    hits.len().min(c_int::MAX as usize) as c_int
}

/// C entry for Swift: find headwords whose body references `term`, writing
/// one `heading\n` line per hit into `out`. Output is NUL-terminated and
/// truncated only at a complete line boundary. Returns the hit count (>= 0),
/// or -1 on error.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn ft_backlinks_c(
    db_path: *const c_char,
    term: *const c_char,
    limit: c_int,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(db), Some(t)) = (ft_c_str(db_path), ft_c_str(term)) else {
        return -1;
    };
    let hits = match ft_backlinks(&db, &t, limit) {
        Ok(h) => h,
        Err(_) => return -1,
    };
    let mut buf = String::new();
    for heading in &hits {
        buf.push_str(&ft_sanitize_field(heading));
        buf.push('\n');
    }
    mdict_write_lines(out, outsz, &buf);
    hits.len().min(c_int::MAX as usize) as c_int
}

fn mdict_sanitize_field(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c == '\n' || c == '\t' || c == '\r' {
                ' '
            } else {
                c
            }
        })
        .collect()
}

fn mdict_write_lines(out: *mut c_char, outsz: c_int, buf: &str) {
    if out.is_null() || outsz <= 0 {
        return;
    }
    let cap = (outsz as usize).saturating_sub(1);
    let mut end = 0usize;
    for line in buf.split_inclusive('\n') {
        if end + line.len() > cap {
            break;
        }
        end += line.len();
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf.as_ptr(), out as *mut u8, end);
        *out.add(end) = 0;
    }
}

/// C entry for Swift: search an MDX file and write `heading\tbody\n` lines into
/// `out`. Tabs/newlines inside fields become spaces; output is NUL-terminated
/// and truncated only at a complete line boundary. Returns the hit count
/// (>= 0), or -1 on error.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn mdict_search_c(
    mdx_path: *const c_char,
    query: *const c_char,
    method: c_int,
    limit: c_int,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(path), Some(q)) = (ft_c_str(mdx_path), ft_c_str(query)) else {
        return -1;
    };
    let hits = match mdict::search(&path, &q, method, limit) {
        Ok(h) => h,
        Err(_) => return -1,
    };
    let mut buf = String::new();
    for (heading, body) in &hits {
        buf.push_str(&mdict_sanitize_field(heading));
        buf.push('\t');
        buf.push_str(&mdict_sanitize_field(body));
        buf.push('\n');
    }
    mdict_write_lines(out, outsz, &buf);
    hits.len().min(c_int::MAX as usize) as c_int
}

/// C entry for Swift: walk `root` (depth <= 6) for `*.mdx` files and write
/// `path\ttitle\n` lines (title = file stem), sorted by path. Output is
/// NUL-terminated and truncated only at a complete line boundary. Returns the
/// file count (>= 0), or -1 on error.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn mdict_scan_c(
    root: *const c_char,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let Some(root) = ft_c_str(root) else {
        return -1;
    };
    let files = mdict::scan_mdx_files(&root);
    let mut buf = String::new();
    for (path, title) in &files {
        buf.push_str(&mdict_sanitize_field(path));
        buf.push('\t');
        buf.push_str(&mdict_sanitize_field(title));
        buf.push('\n');
    }
    mdict_write_lines(out, outsz, &buf);
    files.len().min(c_int::MAX as usize) as c_int
}

/// C entry for Swift: load a binary resource from the MDD volume(s) associated
/// with an MDX file. Copies the raw bytes into `out` (binary safe; a NUL byte is
/// appended when room exists). `outsz` must be at least bytes + 1, otherwise
/// -1 is returned. Returns the byte count (>= 0), or -1 on error / too-small
/// buffer.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn mdict_resource_c(
    mdx_path: *const c_char,
    res_name: *const c_char,
    out: *mut c_char,
    outsz: c_int,
) -> c_int {
    let (Some(path), Some(name)) = (ft_c_str(mdx_path), ft_c_str(res_name)) else {
        return -1;
    };
    if out.is_null() || outsz < 0 {
        return -1;
    }
    let bytes = match mdict::resource(&path, &name) {
        Ok(b) => b,
        Err(_) => return -1,
    };
    let Some(needed) = bytes.len().checked_add(1) else {
        return -1;
    };
    if needed > outsz as usize {
        return -1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, bytes.len());
        *out.add(bytes.len()) = 0;
    }
    bytes.len().min(c_int::MAX as usize) as c_int
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ft_backlinks_finds_reverse_references() {
        let mut path = std::env::temp_dir();
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        path.push(format!("dictcore_backlinks_{}_{}.sqlite", std::process::id(), nanos));
        let db = path.to_string_lossy().to_string();
        {
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch(
                "CREATE VIRTUAL TABLE entries USING fts5(heading, body, tokenize='trigram');
                 CREATE TABLE meta(book TEXT, title TEXT);",
            )
            .unwrap();
            // Fill more than one page (page size is at least 300) with rows that
            // match the FTS query only in the body, pushing the real reference
            // into a later page of candidates.
            for i in 0..350 {
                conn.execute(
                    "INSERT INTO entries(heading, body) VALUES (?1, ?2)",
                    params![format!("ダミー{i}"), "…民主主義についての本文のみ…"],
                )
                .unwrap();
            }
            let rows = [
                ("直接民主主義", "…[[R:みんしゅ‐しゅぎ【民主主義】]]…"),
                ("アテネ", "…[[R:[[G:1:46677]]みん‐しゅ【民主】]]…"),
                ("無関係", "…本文…"),
            ];
            for (heading, body) in rows {
                conn.execute(
                    "INSERT INTO entries(heading, body) VALUES (?1, ?2)",
                    params![heading, body],
                )
                .unwrap();
            }
        }
        assert_eq!(
            ft_backlinks(&db, "民主主義", 10).unwrap(),
            vec!["直接民主主義".to_string()]
        );
        let dem = ft_backlinks(&db, "民主", 10).unwrap();
        assert!(dem.contains(&"アテネ".to_string()));
        assert!(!dem.contains(&"無関係".to_string()));
        let _ = std::fs::remove_file(&path);
        for suffix in ["-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{db}{suffix}"));
        }
    }

    #[test]
    fn write_scan_lines_exact_fit_does_not_overrun() {
        let buf = "a\tb\nc\td\n";
        let outsz = buf.len() + 1;
        let mut storage = vec![0x55u8; outsz + 1];
        storage[outsz] = 0xAA; // canary at out[outsz]
        let count = write_scan_lines_c(storage.as_mut_ptr() as *mut c_char, outsz as c_int, buf);
        assert_eq!(count, 2);
        assert_eq!(&storage[..buf.len()], buf.as_bytes());
        assert_eq!(storage[buf.len()], 0);
        assert_eq!(storage[outsz], 0xAA);
    }

    #[test]
    fn write_scan_lines_truncates_at_line_boundary() {
        let buf = "a\tb\nc\td\ne\tf\n";
        let outsz = 10; // cap = 9, fits two 4-byte lines but not the third
        let mut storage = vec![0x55u8; outsz + 1];
        storage[outsz] = 0xAA; // canary at out[outsz]
        let count = write_scan_lines_c(storage.as_mut_ptr() as *mut c_char, outsz as c_int, buf);
        assert_eq!(count, 2);
        assert_eq!(&storage[..8], b"a\tb\nc\td\n");
        assert_eq!(storage[8], 0);
        assert_eq!(storage[9], 0x55); // unwritten slot before canary
        assert_eq!(storage[outsz], 0xAA);
    }

    #[test]
    fn write_scan_lines_size_one_writes_only_nul() {
        let buf = "a\tb\n";
        let outsz = 1;
        let mut storage = vec![0x55u8; outsz + 1];
        storage[outsz] = 0xAA; // canary at out[outsz]
        let count = write_scan_lines_c(storage.as_mut_ptr() as *mut c_char, outsz as c_int, buf);
        assert_eq!(count, 0);
        assert_eq!(storage[0], 0);
        assert_eq!(storage[outsz], 0xAA);
    }

    fn temp_db_path(tag: &str) -> String {
        let mut path = std::env::temp_dir();
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        path.push(format!(
            "dictcore_{tag}_{}_{}.sqlite",
            std::process::id(),
            nanos
        ));
        path.to_string_lossy().to_string()
    }

    #[test]
    fn read_paths_error_on_missing_db_without_creating_it() {
        let db = temp_db_path("missing");
        assert!(ft_search(&db, "テスト", 10).is_err());
        assert!(ft_heading_search(&db, "テスト", 10).is_err());
        assert!(ft_backlinks(&db, "テスト", 10).is_err());
        assert!(!std::path::Path::new(&db).exists());

        let c_db = CString::new(db.clone()).unwrap();
        let c_marker = CString::new("◇見出し").unwrap();
        let mut out = vec![0u8; 64];
        let rc = ft_marker_segment_c(
            c_db.as_ptr(),
            c_marker.as_ptr(),
            out.as_mut_ptr() as *mut c_char,
            out.len() as c_int,
        );
        assert_eq!(rc, -1);
        assert!(!std::path::Path::new(&db).exists());
    }

    #[test]
    fn failed_build_keeps_existing_db_unchanged() {
        let db = temp_db_path("replace");
        {
            let conn = Connection::open(&db).unwrap();
            conn.execute_batch(
                "CREATE VIRTUAL TABLE entries USING fts5(heading, body, tokenize='trigram');
                 CREATE TABLE meta(book TEXT, title TEXT);",
            )
            .unwrap();
            conn.execute(
                "INSERT INTO entries(heading, body) VALUES (?1, ?2)",
                params!["既存見出し", "既存の本文テスト"],
            )
            .unwrap();
        }
        let before = std::fs::read(&db).unwrap();
        let missing_book = temp_db_path("nonexistent_book");
        let res = ft_build(&missing_book, &db);
        assert!(res.is_err());
        assert_eq!(std::fs::read(&db).unwrap(), before);
        let tmp = format!("{db}.tmp.{}", std::process::id());
        assert!(!std::path::Path::new(&tmp).exists());
        for suffix in ["-wal", "-shm", "-journal"] {
            assert!(!std::path::Path::new(&format!("{tmp}{suffix}")).exists());
        }
        let hits = ft_search(&db, "テスト", 10).unwrap();
        assert_eq!(
            hits,
            vec![("既存見出し".to_string(), "既存の本文テスト".to_string())]
        );
        let headings = ft_heading_search(&db, "見出し", 10).unwrap();
        assert_eq!(headings, vec!["既存見出し".to_string()]);
        let _ = std::fs::remove_file(&db);
    }

    #[test]
    fn like_escape_treats_wildcards_literally() {
        assert_eq!(like_escape("100%"), "100\\%");
        assert_eq!(like_escape("a_b\\c"), "a\\_b\\\\c");

        let db = temp_db_path("like_escape");
        {
            let conn = Connection::open(&db).unwrap();
            conn.execute_batch(
                "CREATE VIRTUAL TABLE entries USING fts5(heading, body, tokenize='trigram');
                 CREATE TABLE meta(book TEXT, title TEXT);",
            )
            .unwrap();
            conn.execute(
                "INSERT INTO entries(heading, body) VALUES (?1, ?2)",
                params!["100%の見出し", "本文に100%を含む"],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO entries(heading, body) VALUES (?1, ?2)",
                params!["100x00の見出し", "本文に100x00を含む"],
            )
            .unwrap();
        }
        let hits = ft_search(&db, "100%", 10).unwrap();
        assert_eq!(
            hits,
            vec![("100%の見出し".to_string(), "本文に100%を含む".to_string())]
        );
        let decoy = ft_search(&db, "100x00", 10).unwrap();
        assert_eq!(
            decoy,
            vec![("100x00の見出し".to_string(), "本文に100x00を含む".to_string())]
        );
        let headings = ft_heading_search(&db, "100%", 10).unwrap();
        assert_eq!(headings, vec!["100%の見出し".to_string()]);
        // Short queries take the LIKE scan; `%` and `_` must match literally.
        let short = ft_search(&db, "0%", 10).unwrap();
        assert_eq!(
            short,
            vec![("100%の見出し".to_string(), "本文に100%を含む".to_string())]
        );
        assert!(ft_search(&db, "0_", 10).unwrap().is_empty());
        assert_eq!(
            ft_heading_search(&db, "%の", 10).unwrap(),
            vec!["100%の見出し".to_string()]
        );
        assert!(ft_heading_search(&db, "_の", 10).unwrap().is_empty());
        let _ = std::fs::remove_file(&db);
        for suffix in ["-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{db}{suffix}"));
        }
    }

    #[test]
    fn entry_callback_panic_is_contained() {
        let mut f = |_h: &str, _t: &str| -> Result<(), String> {
            panic!("callback exploded");
        };
        let mut ctx = EntryCtx { f: &mut f, err: None };
        let heading = CString::new("heading").unwrap();
        let text = CString::new("body").unwrap();
        let rc = unsafe {
            entry_trampoline(
                &mut ctx as *mut EntryCtx<'_> as *mut c_void,
                heading.as_ptr(),
                text.as_ptr(),
            )
        };
        assert_eq!(rc, ENTRY_STOP_PANIC);
        assert_ne!(rc, ENTRY_STOP_ERR);
        assert!(ctx.err.as_deref().unwrap().contains("callback exploded"));
    }
}
