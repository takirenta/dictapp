//! MDict (`.mdx`) search helpers built on `wodix`.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

use wodix::{Index, Lookup, Mdx, Read, Reader};

pub type MdxDictionary = Mdx<Reader<Vec<u8>>, Index>;

/// Remove `<script ...>...</script>` and `<style ...>...</style>` blocks,
/// matching tag names case-insensitively.
fn strip_raw_blocks(html: &str) -> String {
    let b = html.as_bytes();
    let mut out = String::with_capacity(html.len());
    let mut i = 0usize;
    let mut seg_start = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            let mut matched = false;
            for name in [b"script".as_slice(), b"style".as_slice()] {
                if b.len() >= i + 1 + name.len()
                    && b[i + 1..i + 1 + name.len()].eq_ignore_ascii_case(name)
                    && (i + 1 + name.len() == b.len() || {
                        let c = b[i + 1 + name.len()];
                        c == b'>' || c == b'/' || c.is_ascii_whitespace()
                    })
                {
                    out.push_str(&html[seg_start..i]);
                    if let Some(gt) = html[i..].find('>') {
                        let content_start = i + gt + 1;
                        if let Some(end) = find_close_tag_end(html, content_start, name) {
                            i = end;
                        } else {
                            i = b.len();
                        }
                    } else {
                        i = b.len();
                    }
                    seg_start = i;
                    matched = true;
                    break;
                }
            }
            if matched {
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&html[seg_start..]);
    out
}

fn find_close_tag_end(html: &str, from: usize, name: &[u8]) -> Option<usize> {
    let b = html.as_bytes();
    let mut i = from;
    while i + 2 + name.len() <= b.len() {
        if b[i] == b'<' && b[i + 1] == b'/'
            && b[i + 2..i + 2 + name.len()].eq_ignore_ascii_case(name)
            && (i + 2 + name.len() == b.len() || {
                let c = b[i + 2 + name.len()];
                c == b'>' || c == b'/' || c.is_ascii_whitespace()
            })
        {
            if let Some(gt) = html[i..].find('>') {
                return Some(i + gt + 1);
            }
            return Some(b.len());
        }
        i += 1;
    }
    None
}

fn is_newline_tag(tag: &str) -> bool {
    let t = tag.trim();
    let (closing, rest) = if let Some(r) = t.strip_prefix('/') {
        (true, r.trim_start())
    } else {
        (false, t)
    };
    let name: String = rest
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric())
        .collect();
    if name.eq_ignore_ascii_case("br") {
        return true;
    }
    if !closing {
        return false;
    }
    matches!(
        name.to_ascii_lowercase().as_str(),
        "p" | "div" | "li" | "tr" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6"
    )
}

fn tags_to_newlines_and_text(html: &str) -> String {
    let b = html.as_bytes();
    let mut out = String::with_capacity(html.len());
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            if let Some(rel) = html[i..].find('>') {
                let tag = &html[i + 1..i + rel];
                if is_newline_tag(tag) {
                    out.push('\n');
                }
                i += rel + 1;
                continue;
            }
            out.push('<');
            i += 1;
            continue;
        }
        let ch = html[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn decode_entity_body(body: &str) -> Option<char> {
    match body {
        "amp" => return Some('&'),
        "lt" => return Some('<'),
        "gt" => return Some('>'),
        "quot" => return Some('"'),
        "apos" => return Some('\''),
        "nbsp" => return Some(' '),
        _ => {}
    }
    let num = body.strip_prefix('#')?;
    let code = if let Some(hex) = num.strip_prefix('x').or_else(|| num.strip_prefix('X')) {
        u32::from_str_radix(hex, 16).ok()?
    } else {
        num.parse::<u32>().ok()?
    };
    if code == 0 {
        return None;
    }
    char::from_u32(code)
}

fn decode_entities(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        let after = &rest[pos..];
        let semi = after
            .char_indices()
            .take(32)
            .find(|&(_, c)| c == ';')
            .map(|(i, _)| i);
        if let Some(semi) = semi {
            if let Some(ch) = decode_entity_body(&after[1..semi]) {
                out.push(ch);
                rest = &after[semi + 1..];
                continue;
            }
        }
        out.push('&');
        rest = &after[1..];
    }
    out.push_str(rest);
    out
}

/// Convert an MDX HTML article into plain text suitable for display/preview.
pub fn html_to_text(html: &str) -> String {
    let stripped = strip_raw_blocks(html);
    let tagged = tags_to_newlines_and_text(&stripped);
    let decoded = decode_entities(&tagged);

    let mut normalized = String::with_capacity(decoded.len());
    let mut chars = decoded.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\r' {
            if chars.peek() == Some(&'\n') {
                chars.next();
            }
            normalized.push('\n');
        } else {
            normalized.push(c);
        }
    }

    let mut collapsed = String::with_capacity(normalized.len());
    let mut newline_run = 0usize;
    for c in normalized.chars() {
        if c == '\n' {
            newline_run += 1;
            if newline_run <= 2 {
                collapsed.push('\n');
            }
        } else {
            newline_run = 0;
            collapsed.push(c);
        }
    }
    collapsed.trim().to_string()
}

fn cap_chars(s: String, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        s
    } else {
        s.chars().take(max_chars).collect()
    }
}

// `Mdx` defaults to `Mdx<Reader<Mmap>, Index>`.
static CACHE: OnceLock<Mutex<HashMap<String, Arc<Mdx>>>> = OnceLock::new();
static PARSED_CACHE: OnceLock<Mutex<HashMap<String, Arc<MdxDictionary>>>> = OnceLock::new();

/// An opened MDX dictionary, either memory-mapped or parsed into owned bytes.
pub enum OpenedDictionary {
    Mapped(Arc<Mdx>),
    Parsed(Arc<MdxDictionary>),
}

impl OpenedDictionary {
    pub fn entries_len(&self) -> usize {
        match self {
            Self::Mapped(d) => d.reader().entries().len(),
            Self::Parsed(d) => d.reader().entries().len(),
        }
    }

    fn search(
        &self,
        query: &str,
        method: i32,
        limit: i32,
    ) -> Result<Vec<(String, String)>, String> {
        match self {
            Self::Mapped(d) => search_in(d.as_ref(), query, method, limit),
            Self::Parsed(d) => search_in(d.as_ref(), query, method, limit),
        }
    }
}

fn opened(path: &str) -> Result<OpenedDictionary, String> {
    {
        let cache = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
        let guard = cache
            .lock()
            .map_err(|_| "mdict cache lock poisoned".to_string())?;
        if let Some(d) = guard.get(path) {
            return Ok(OpenedDictionary::Mapped(Arc::clone(d)));
        }
    }
    {
        let cache = PARSED_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
        let guard = cache
            .lock()
            .map_err(|_| "mdict cache lock poisoned".to_string())?;
        if let Some(d) = guard.get(path) {
            return Ok(OpenedDictionary::Parsed(Arc::clone(d)));
        }
    }

    match unsafe { Mdx::open(Path::new(path)) } {
        Ok(dictionary) => {
            let dictionary = Arc::new(dictionary);
            let cache = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
            let mut guard = cache
                .lock()
                .map_err(|_| "mdict cache lock poisoned".to_string())?;
            let entry = guard
                .entry(path.to_string())
                .or_insert_with(|| Arc::clone(&dictionary));
            Ok(OpenedDictionary::Mapped(Arc::clone(entry)))
        }
        Err(open_err) => {
            let bytes = std::fs::read(path).map_err(|e| {
                format!("open {path}: {open_err}; read {path}: {e}")
            })?;
            let dictionary = Mdx::parse(bytes, "")
                .map_err(|e| format!("open {path}: {open_err}; parse {path}: {e}"))?;
            let dictionary = Arc::new(dictionary);
            let cache = PARSED_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
            let mut guard = cache
                .lock()
                .map_err(|_| "mdict cache lock poisoned".to_string())?;
            let entry = guard
                .entry(path.to_string())
                .or_insert_with(|| Arc::clone(&dictionary));
            Ok(OpenedDictionary::Parsed(Arc::clone(entry)))
        }
    }
}

/// Parse an MDX file into a searchable dictionary.
pub fn open_dictionary(path: &str) -> Result<MdxDictionary, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("read {path}: {e}"))?;
    let fallback = Path::new(path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("mdx");
    Mdx::parse(bytes, fallback).map_err(|e| format!("parse {path}: {e}"))
}

/// Search an already-opened dictionary.
///
/// `method`: 0 = prefix, 1 = suffix (case-insensitive linear scan), 2 = exact.
/// Returns `(headword, plain_text)` pairs with each body capped at ~1200 chars.
pub fn search_in<R: Read, I: Lookup>(
    dictionary: &Mdx<R, I>,
    query: &str,
    method: i32,
    limit: i32,
) -> Result<Vec<(String, String)>, String> {
    let max_results = limit.max(0) as usize;
    if max_results == 0 {
        return Ok(Vec::new());
    }
    let mut results: Vec<(String, String)> = Vec::new();
    match method {
        0 => {
            let heads = dictionary
                .prefix(query, max_results)
                .map_err(|e| format!("prefix search failed: {e}"))?;
            for head in heads {
                let body = match dictionary.lookup(head) {
                    Ok(articles) => articles
                        .first()
                        .map(|a| html_to_text(a))
                        .unwrap_or_default(),
                    Err(_) => String::new(),
                };
                results.push((head.to_string(), cap_chars(body, 1200)));
            }
        }
        1 => {
            let reader = dictionary.reader();
            let needle = query.to_lowercase();
            for (id, entry) in reader.entries().iter().enumerate() {
                if results.len() >= max_results {
                    break;
                }
                if entry.headword.to_lowercase().ends_with(&needle) {
                    let body = reader
                        .text(id)
                        .map(|raw| html_to_text(&raw))
                        .unwrap_or_default();
                    results.push((entry.headword.clone(), cap_chars(body, 1200)));
                }
            }
        }
        2 => {
            let articles = dictionary
                .lookup(query)
                .map_err(|e| format!("exact lookup failed: {e}"))?;
            for article in articles.into_iter().take(max_results) {
                results.push((query.to_string(), cap_chars(html_to_text(&article), 1200)));
            }
        }
        _ => return Err(format!("unsupported search method: {method}")),
    }
    Ok(results)
}

/// Search an MDX file. See [`search_in`] for method and result semantics.
pub fn search(
    path: &str,
    query: &str,
    method: i32,
    limit: i32,
) -> Result<Vec<(String, String)>, String> {
    let dictionary = opened(path)?;
    dictionary.search(query, method, limit)
}

/// Number of entries in a cached-opened MDX dictionary.
pub fn cached_entry_count(path: &str) -> Result<usize, String> {
    Ok(opened(path)?.entries_len())
}

fn walk_mdx(dir: &Path, depth: usize, out: &mut Vec<(String, String)>) {
    if depth > 6 {
        return;
    }
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    let mut entries: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
    entries.sort();
    for p in entries {
        let name = p
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        if name.starts_with('.') || name == "~" {
            continue;
        }
        if p.is_dir() {
            walk_mdx(&p, depth + 1, out);
        } else if p.is_file()
            && p.extension()
                .and_then(|s| s.to_str())
                .map(|s| s.eq_ignore_ascii_case("mdx"))
                .unwrap_or(false)
        {
            let title = p
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_string();
            out.push((p.to_string_lossy().to_string(), title));
        }
    }
}

/// Walk `root` (depth <= 6) and return `(path, title)` pairs for all `.mdx`
/// files, sorted by path.
pub(crate) fn scan_mdx_files(root: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    walk_mdx(Path::new(root), 0, &mut out);
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out
}

/// Convenience helper: sorted file-stem titles of `.mdx` files under `root`.
pub fn list_titles(root: &str) -> Vec<String> {
    scan_mdx_files(root).into_iter().map(|(_, t)| t).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn html_to_text_basic() {
        let html = "<html><head><style>body { color: red; }</style>\
                    <SCRIPT type=\"x\">alert(1)</SCRIPT></head>\
                    <body><p>Hello &amp; <b>world</b>.<br/>Line 2</p>\
                    <div>A&#1234;&#x1F600;&nbsp;&lt;tag&gt;&quot;&#39;&apos;</div>\
                    <BR>tail</body></html>";
        let text = html_to_text(html);
        assert!(!text.contains("alert"));
        assert!(!text.contains("color"));
        assert!(text.contains("Hello & world."));
        assert!(text.contains("Line 2"));
        assert!(text.contains("A\u{4d2}\u{1F600} <tag>\"''"));
        assert!(text.contains("tail"));
    }

    #[test]
    fn html_to_text_collapses_newlines_and_trims() {
        let text = html_to_text("  <p>a</p>\n\n\n\n<p>b</p>  ");
        assert_eq!(text, "a\n\nb");
    }
}
