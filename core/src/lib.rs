//! Rust wrapper over the C shim for libeb (EPWING).

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};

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
        pub fn gaiji_png(h: *mut c_void, wide: c_int, code: c_int, out: *mut c_char, outsz: c_int) -> c_int;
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
    pub fn search(&self, method: i32, word: &str, max: i32) -> Result<Vec<Hit>, String> {
        let c = CString::new(word).map_err(|_| "bad word".to_string())?;
        let n = unsafe { ffi::book_search(self.h, method, c.as_ptr(), max) };
        if n < 0 {
            return Err(format!("search failed: {n}"));
        }
        Ok((0..n).map(|i| Hit { book: self as *const Book, idx: i }).collect())
    }

    fn hit_heading(&self, i: i32) -> String {
        let mut buf = vec![0u8; 4096];
        let rc = unsafe {
            ffi::book_hit_heading(self.h, i, buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
        };
        if rc != 0 { return String::new(); }
        unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) }.to_string_lossy().to_string()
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

    fn hit_text(&self, i: i32) -> String {
        let mut buf = vec![0u8; 65536];
        let rc = unsafe {
            ffi::book_hit_text(self.h, i, buf.as_mut_ptr() as *mut c_char, buf.len() as c_int)
        };
        if rc != 0 { return String::new(); }
        unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) }.to_string_lossy().to_string()
    }
}

pub struct Hit {
    book: *const Book,
    idx: i32,
}

impl Hit {
    pub fn heading(&self) -> String { unsafe { (*self.book).hit_heading(self.idx) } }
    pub fn text(&self) -> String { unsafe { (*self.book).hit_text(self.idx) } }
}

impl Drop for Book {
    fn drop(&mut self) {
        unsafe { ffi::book_close(self.h) }
    }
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

/// C entry for Swift: writes "path\ttitle\n" lines (UTF-8) into out; returns book count.
#[no_mangle]
pub extern "C" fn scan_books_c(root: *const c_char, out: *mut c_char, outsz: c_int) -> c_int {
    let Ok(root) = (unsafe { CStr::from_ptr(root) }).to_str() else { return -1 };
    init().ok();
    let paths = scan_books(root);
    let mut buf = String::new();
    let mut count = 0;
    for p in paths {
        let title = Book::open(&p).map(|b| b.subbooks().into_iter().next().unwrap_or_default()).unwrap_or_default();
        if title.is_empty() { continue; }
        buf.push_str(&format!("{p}\t{title}\n"));
        count += 1;
    }
    let bytes = buf.as_bytes();
    let n = bytes.len().min(outsz.max(0) as usize);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, n);
        *out.add(n as usize) = 0;
    }
    count
}
