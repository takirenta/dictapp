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

fn find_tag_end(b: &[u8], start: usize) -> Option<usize> {
    let mut i = start;
    let mut quote: Option<u8> = None;
    while i < b.len() {
        let c = b[i];
        match quote {
            Some(q) => {
                if c == q {
                    quote = None;
                }
            }
            None => {
                if c == b'\'' || c == b'"' {
                    quote = Some(c);
                } else if c == b'>' {
                    return Some(i);
                }
            }
        }
        i += 1;
    }
    None
}

/// Extract the raw `src` attribute value from an `<img ...>` tag body.
fn img_src(tag: &str) -> Option<&str> {
    let t = tag.trim_start();
    if t.starts_with('/') {
        return None;
    }
    let name_end = t
        .find(|c: char| c.is_ascii_whitespace() || c == '/')
        .unwrap_or(t.len());
    if !t[..name_end].eq_ignore_ascii_case("img") {
        return None;
    }
    let b = t.as_bytes();
    let mut i = name_end;
    while i < b.len() {
        while i < b.len() && (b[i].is_ascii_whitespace() || b[i] == b'/') {
            i += 1;
        }
        if i >= b.len() {
            break;
        }
        let attr_start = i;
        while i < b.len()
            && !b[i].is_ascii_whitespace()
            && b[i] != b'='
            && b[i] != b'/'
            && b[i] != b'>'
        {
            i += 1;
        }
        let attr = &t[attr_start..i];
        while i < b.len() && b[i].is_ascii_whitespace() {
            i += 1;
        }
        let mut value: Option<&str> = None;
        if i < b.len() && b[i] == b'=' {
            i += 1;
            while i < b.len() && b[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < b.len() && (b[i] == b'\'' || b[i] == b'"') {
                let q = b[i];
                let value_start = i + 1;
                i += 1;
                while i < b.len() && b[i] != q {
                    i += 1;
                }
                value = Some(&t[value_start..i]);
                if i < b.len() {
                    i += 1;
                }
            } else {
                let value_start = i;
                while i < b.len() && !b[i].is_ascii_whitespace() && b[i] != b'>' {
                    i += 1;
                }
                value = Some(&t[value_start..i]);
            }
        }
        if attr.eq_ignore_ascii_case("src") {
            if let Some(v) = value {
                return Some(v);
            }
        }
    }
    None
}

fn tags_to_newlines_and_text(html: &str) -> String {
    let b = html.as_bytes();
    let mut out = String::with_capacity(html.len());
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            if let Some(gt) = find_tag_end(b, i + 1) {
                let tag = &html[i + 1..gt];
                if let Some(src) = img_src(tag) {
                    out.push_str("[[I:");
                    out.push_str(src);
                    out.push_str("]]");
                } else if is_newline_tag(tag) {
                    out.push('\n');
                }
                i = gt + 1;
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
    while !rest.is_empty() {
        let marker_pos = rest.find("[[I:");
        let amp_pos = rest.find('&');
        match (marker_pos, amp_pos) {
            (Some(m), a) if a.is_none_or(|p| m < p) => {
                out.push_str(&rest[..m]);
                let marker = &rest[m..];
                if let Some(rel) = marker[4..].find("]]") {
                    let close = 4 + rel + 2;
                    out.push_str(&marker[..close]);
                    rest = &marker[close..];
                } else {
                    out.push_str(marker);
                    rest = "";
                }
            }
            (_, Some(pos)) => {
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
            (Some(_), None) | (None, None) => {
                out.push_str(rest);
                break;
            }
        }
    }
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

static PARSED_CACHE: OnceLock<Mutex<HashMap<String, Arc<MdxDictionary>>>> = OnceLock::new();

/// An opened MDX dictionary parsed into owned bytes.
pub enum OpenedDictionary {
    Parsed(Arc<MdxDictionary>),
}

impl OpenedDictionary {
    pub fn entries_len(&self) -> usize {
        match self {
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
            Self::Parsed(d) => search_in(d.as_ref(), query, method, limit),
        }
    }
}

fn load_resource(resources: &wodix::Resources, name: &str) -> Result<Vec<u8>, String> {
    let stripped = name
        .strip_prefix('/')
        .or_else(|| name.strip_prefix('\\'))
        .unwrap_or(name);
    let swapped: String = name
        .chars()
        .map(|c| match c {
            '/' => '\\',
            '\\' => '/',
            other => other,
        })
        .collect();
    let bases = [name, stripped, swapped.as_str()];
    let mut candidates: Vec<String> = Vec::new();
    for base in bases {
        if !candidates.iter().any(|c| c == base) {
            candidates.push(base.to_string());
        }
    }
    for base in bases {
        let lower = base.to_lowercase();
        if !candidates.iter().any(|c| c == &lower) {
            candidates.push(lower);
        }
    }
    for candidate in candidates {
        if let Ok(bytes) = resources.load(&candidate) {
            return Ok(bytes.as_ref().to_vec());
        }
    }
    Err("resource not found".to_string())
}

fn opened(path: &str) -> Result<OpenedDictionary, String> {
    {
        let cache = PARSED_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
        let guard = cache
            .lock()
            .map_err(|_| "mdict cache lock poisoned".to_string())?;
        if let Some(d) = guard.get(path) {
            return Ok(OpenedDictionary::Parsed(Arc::clone(d)));
        }
    }

    // ponytail: each MDX is now held fully in RAM (largest local file ~50MB,
    // ~260MB for all). Memory-lean upgrade path: immutable snapshot copy + mmap.
    let bytes = std::fs::read(path).map_err(|e| format!("read {path}: {e}"))?;
    let fallback = Path::new(path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("mdx");
    let dictionary = Mdx::parse(bytes, fallback).map_err(|e| format!("parse {path}: {e}"))?;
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
/// `method`: 0 = prefix, 1 = suffix (case-insensitive linear scan), 2 = exact,
/// 3 = headword contains, 4 = body contains, 5 = auto union.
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
            let ids = dictionary.index().exact(query);
            if ids.is_empty() {
                // No index ids available: fall back to resolved articles with
                // the query string as the heading.
                let articles = dictionary
                    .lookup(query)
                    .map_err(|e| format!("exact lookup failed: {e}"))?;
                for article in articles.into_iter().take(max_results) {
                    results.push((
                        query.to_string(),
                        cap_chars(html_to_text(&article), 1200),
                    ));
                }
            } else {
                let reader = dictionary.reader();
                for &id in ids.iter().take(max_results) {
                    let body = reader
                        .text(id)
                        .map(|raw| html_to_text(&raw))
                        .unwrap_or_default();
                    let heading = reader
                        .entries()
                        .get(id)
                        .map(|entry| entry.headword.clone())
                        .unwrap_or_else(|| query.to_string());
                    results.push((heading, cap_chars(body, 1200)));
                }
            }
        }
        3 => {
            // cross-word: heading contains the query anywhere
            let reader = dictionary.reader();
            let needle = query.to_lowercase();
            for (id, entry) in reader.entries().iter().enumerate() {
                if results.len() >= max_results {
                    break;
                }
                if entry.headword.to_lowercase().contains(&needle) {
                    let body = reader
                        .text(id)
                        .map(|raw| html_to_text(&raw))
                        .unwrap_or_default();
                    results.push((entry.headword.clone(), cap_chars(body, 1200)));
                }
            }
        }
        4 => {
            // keyword/body contains: linear scan over entry bodies, headword-independent
            let reader = dictionary.reader();
            let needle = query.to_lowercase();
            for (id, entry) in reader.entries().iter().enumerate() {
                if results.len() >= max_results {
                    break;
                }
                let body = reader
                    .text(id)
                    .map(|raw| html_to_text(&raw))
                    .unwrap_or_default();
                if body.to_lowercase().contains(&needle) {
                    results.push((entry.headword.clone(), cap_chars(body, 1200)));
                }
            }
        }
        5 => {
            // auto: prefix + exact via the index (cheap), then one scan for contains/suffix
            // ("contains" already covers suffix hits, so a second pass is unnecessary).
            let mut seen = std::collections::HashSet::new();
            for m in [0, 2] {
                if results.len() >= max_results {
                    break;
                }
                if let Ok(rs) = search_in(dictionary, query, m, limit) {
                    for (h, b) in rs {
                        if seen.insert(h.clone()) {
                            results.push((h, b));
                        }
                        if results.len() >= max_results {
                            break;
                        }
                    }
                }
            }
            if results.len() < max_results {
                let reader = dictionary.reader();
                let needle = query.to_lowercase();
                for (id, entry) in reader.entries().iter().enumerate() {
                    if results.len() >= max_results {
                        break;
                    }
                    if !entry.headword.to_lowercase().contains(&needle) {
                        continue;
                    }
                    let heading = entry.headword.clone();
                    if !seen.insert(heading.clone()) {
                        continue;
                    }
                    let body = reader
                        .text(id)
                        .map(|raw| html_to_text(&raw))
                        .unwrap_or_default();
                    results.push((heading, cap_chars(body, 1200)));
                }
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

/// Load a binary resource (from a neighboring `.mdd`) associated with an MDX file.
pub fn resource(path: &str, name: &str) -> Result<Vec<u8>, String> {
    // Residual: the unsafe open is one-shot per resource call (window = call
    // duration), not a long-lived mapping cached for the process lifetime.
    let resources = unsafe { wodix::Resources::discover_with(Path::new(path), wodix::Limits::default()) }
        .map_err(|e| format!("discover resources for {path}: {e}"))?;
    load_resource(&resources, name)
}

/// Number of entries in a cached-opened MDX dictionary.
pub fn cached_entry_count(path: &str) -> Result<usize, String> {
    Ok(opened(path)?.entries_len())
}


/// Extract the Title attribute from an MDX header (UTF-16LE or UTF-8 XML).
fn header_title(path: &Path) -> Option<String> {
    use std::io::Read as _;
    let mut f = std::fs::File::open(path).ok()?;
    let mut size_buf = [0u8; 4];
    f.read_exact(&mut size_buf).ok()?;
    let size = u32::from_be_bytes(size_buf) as usize;
    if size == 0 || size > (1 << 20) {
        return None;
    }
    let mut buf = vec![0u8; size];
    f.read_exact(&mut buf).ok()?;
    let text = if buf.len() >= 2 && buf.len().is_multiple_of(2) {
        let units: Vec<u16> = buf.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        String::from_utf16(&units).ok().filter(|s| s.contains("Dictionary"))
    } else {
        None
    }
    .or_else(|| std::str::from_utf8(&buf).ok().map(|s| s.to_string()))?;
    let start = text.find("Title=\"")? + 7;
    let rest = &text[start..];
    let end = rest.find('"')?;
    let mut t = rest[..end].to_string();
    // strip simple tags and entities often embedded in MDX titles
    while let (Some(a), Some(b)) = (t.find('<'), t.find('>')) {
        if b < a { break; }
        t.replace_range(a..=b, "");
    }
    t = t.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'").replace("&apos;", "'");
    let t = t.trim().to_string();
    if t.is_empty() || t == "Title (No HTML code allowed)" { None } else { Some(t) }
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
            let title = header_title(&p).unwrap_or_else(|| {
                p.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string()
            });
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

    fn adler32(data: &[u8]) -> u32 {
        let mut a = 1u32;
        let mut b = 0u32;
        for &byte in data {
            a = (a + u32::from(byte)) % 65521;
            b = (b + a) % 65521;
        }
        (b << 16) | a
    }

    fn raw_block(data: &[u8]) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(8 + data.len());
        bytes.extend_from_slice(&0u32.to_be_bytes());
        bytes.extend_from_slice(&adler32(data).to_be_bytes());
        bytes.extend_from_slice(data);
        bytes
    }

    /// Build a tiny uncompressed MDX v2.0 fixture from `(headword, html)` pairs.
    fn tiny_mdx(entries: &[(&str, &str)]) -> MdxDictionary {
        assert!(!entries.is_empty());
        let xml = r#"<Dictionary GeneratedByEngineVersion="2.0" Encoding="UTF-8" Encrypted="0" Title="Fixture" />"#;
        let header: Vec<u8> = xml.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let mut data = Vec::new();
        data.extend_from_slice(&(header.len() as u32).to_be_bytes());
        data.extend_from_slice(&header);
        data.extend_from_slice(&adler32(&header).to_le_bytes());

        let key_header = data.len();
        let mut keys = Vec::new();
        let mut records = Vec::new();
        for (headword, body) in entries {
            let offset = records.len() as u64;
            keys.extend_from_slice(&offset.to_be_bytes());
            keys.extend_from_slice(headword.as_bytes());
            keys.push(0);
            records.extend_from_slice(body.as_bytes());
            records.push(0);
        }
        let key_block = raw_block(&keys);
        let mut key_info = Vec::new();
        key_info.extend_from_slice(&(entries.len() as u64).to_be_bytes());
        for word in [entries[0].0, entries[entries.len() - 1].0] {
            key_info.extend_from_slice(&(word.len() as u16).to_be_bytes());
            key_info.extend_from_slice(word.as_bytes());
            key_info.push(0);
        }
        key_info.extend_from_slice(&(key_block.len() as u64).to_be_bytes());
        key_info.extend_from_slice(&(keys.len() as u64).to_be_bytes());
        let encoded_info = raw_block(&key_info);
        for value in [
            1u64,
            entries.len() as u64,
            key_info.len() as u64,
            encoded_info.len() as u64,
            key_block.len() as u64,
        ] {
            data.extend_from_slice(&value.to_be_bytes());
        }
        data.extend_from_slice(&adler32(&data[key_header..]).to_be_bytes());
        data.extend_from_slice(&encoded_info);
        data.extend_from_slice(&key_block);

        let record_block = raw_block(&records);
        let mut directory = Vec::new();
        directory.extend_from_slice(&(record_block.len() as u64).to_be_bytes());
        directory.extend_from_slice(&(records.len() as u64).to_be_bytes());
        for value in [
            1u64,
            entries.len() as u64,
            directory.len() as u64,
            record_block.len() as u64,
        ] {
            data.extend_from_slice(&value.to_be_bytes());
        }
        data.extend_from_slice(&directory);
        data.extend_from_slice(&record_block);
        Mdx::parse(data, "fixture").expect("parse tiny mdx fixture")
    }

    #[test]
    fn search_method_4_matches_entry_bodies_case_insensitively() {
        let dict = tiny_mdx(&[
            ("Apple", "<p>A red fruit with a Hidden KEYWORD.</p>"),
            ("KeywordHeadwordOnly", "<p>Nothing relevant here.</p>"),
            ("本文", "<p>本文にキーワードがある</p>"),
            ("Another", "<p>keyword appears again</p>"),
        ]);
        let hits = search_in(&dict, "keyword", 4, 10).unwrap();
        assert_eq!(
            hits.iter().map(|(h, _)| h.as_str()).collect::<Vec<_>>(),
            vec!["Apple", "Another"]
        );
        assert!(hits[0].1.contains("Hidden KEYWORD"));

        let limited = search_in(&dict, "keyword", 4, 1).unwrap();
        assert_eq!(limited.len(), 1);
        assert_eq!(limited[0].0, "Apple");

        let jp = search_in(&dict, "キーワード", 4, 10).unwrap();
        assert_eq!(jp.len(), 1);
        assert_eq!(jp[0].0, "本文");

        let none = search_in(&dict, "missing-token", 4, 10).unwrap();
        assert!(none.is_empty());
    }

    #[test]
    fn search_method_2_reports_stored_headword() {
        let dict = tiny_mdx(&[
            ("Apple", "<p>A fruit.</p>"),
            ("Café", "<p>A cafe.</p>"),
        ]);
        let hits = search_in(&dict, "apple", 2, 10).unwrap();
        assert_eq!(hits, vec![("Apple".to_string(), "A fruit.".to_string())]);

        let hits = search_in(&dict, "CAFÉ", 2, 10).unwrap();
        assert_eq!(hits, vec![("Café".to_string(), "A cafe.".to_string())]);

        let miss = search_in(&dict, "banana", 2, 10).unwrap();
        assert!(miss.is_empty());
    }

    #[test]
    fn search_method_2_resolves_headwords_from_index_ids_despite_dedupe() {
        // `Apple2` and `APPLE2` both fold to the same exact index key and have
        // byte-identical bodies, so `lookup` dedupes them into one article.
        // Method 2 must still report each index id's own stored headword.
        let dict = tiny_mdx(&[
            ("Apple1", "<p>Unique apple1 body.</p>"),
            ("Apple2", "<p>Shared identical visible text.</p>"),
            ("APPLE2", "<p>Shared identical visible text.</p>"),
        ]);
        let hits = search_in(&dict, "apple2", 2, 10).unwrap();
        assert_eq!(
            hits,
            vec![
                (
                    "Apple2".to_string(),
                    "Shared identical visible text.".to_string()
                ),
                (
                    "APPLE2".to_string(),
                    "Shared identical visible text.".to_string()
                ),
            ]
        );
        let hits = search_in(&dict, "apple1", 2, 10).unwrap();
        assert_eq!(
            hits,
            vec![(
                "Apple1".to_string(),
                "Unique apple1 body.".to_string()
            )]
        );
    }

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

    #[test]
    fn html_to_text_keeps_img_markers() {
        let html = "<p>A<img src=\"img/one.png?v=1&amp;x=2\">B\
                    <img alt='x' src='pic/two.jpg?q=a&b=c'/><br>C</p>";
        let text = html_to_text(html);
        assert!(text.contains("[[I:img/one.png?v=1&amp;x=2]]"), "{text}");
        assert!(text.contains("[[I:pic/two.jpg?q=a&b=c]]"), "{text}");
        assert!(text.contains("A[[I:"));
        assert!(text.contains("B[[I:"));
    }

    #[test]
    fn html_to_text_japanese_br_and_nested_tags() {
        let text = html_to_text("<b>民主</b>主義<br>テスト");
        assert!(text.contains("民主主義\nテスト"), "{text}");
    }

    #[test]
    fn html_to_text_decodes_entities() {
        assert_eq!(html_to_text("A &amp; B"), "A & B");
        assert_eq!(html_to_text("&#1234;"), "\u{4d2}");
        assert_eq!(html_to_text("&lt;tag&gt;"), "<tag>");
    }

    #[test]
    fn html_to_text_img_script_and_nesting() {
        let text = html_to_text(
            "<div><p>第一<b> 太字 <i>斜体</i></b></p>\
             <script>var secret = 42;</script>\
             <style>.hidden { color: red; }</style>\
             <p><img src=\"abc.png\"></p></div>",
        );
        assert!(text.contains("第一 太字 斜体"), "{text}");
        assert!(text.contains("[[I:abc.png]]"), "{text}");
        assert!(!text.contains("secret"), "{text}");
        assert!(!text.contains("hidden"), "{text}");
        assert!(text.contains("\n"), "{text}");
        assert!(!text.contains("  \n"), "{text}");
    }

    #[test]
    fn html_to_text_div_newlines() {
        assert_eq!(html_to_text("<div>one</div><div>two</div>"), "one\ntwo");
        assert_eq!(
            html_to_text("<div><span>alpha</span></div><div><b>beta</b></div>"),
            "alpha\nbeta"
        );
    }

    #[test]
    fn html_to_text_edge_cases() {
        assert_eq!(html_to_text(""), "");
        assert_eq!(html_to_text("no tags at all"), "no tags at all");
        assert_eq!(html_to_text("  <b>plain</b>  "), "plain");
        assert_eq!(html_to_text("a < b"), "a < b");
    }
}
