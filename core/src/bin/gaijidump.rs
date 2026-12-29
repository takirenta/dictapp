//! Dump gaiji bitmaps (PNG) for a book. Reads "wide:code" lines from stdin.
//! usage: gaijidump <book_path> [out_dir]
use dictcore::{init, Book};
use std::io::{BufRead, Write};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 {
        eprintln!("usage: gaijidump <book_path> [out_dir]   (stdin: wide:code per line)");
        std::process::exit(2);
    }
    let out_dir = args.get(2).cloned().unwrap_or_else(|| "/tmp/gaijidump".into());
    std::fs::create_dir_all(&out_dir).ok();
    init().expect("init");
    let book = Book::open(&args[1]).expect("open book");
    book.select(0).expect("select subbook 0");
    let font_env: Option<i32> = std::env::var("GAIJI_FONT").ok().and_then(|v| v.parse().ok());
    if font_env.is_some() || std::env::var("GAIJI_FONTS").is_ok() {
        eprintln!("fonts available: {:?}", book.fonts());
    }
    let stdin = std::io::stdin();
    let stdout = std::io::stdout();
    let mut out = stdout.lock();
    for line in stdin.lock().lines().map_while(Result::ok) {
        let line = line.trim().to_string();
        if line.is_empty() {
            continue;
        }
        let mut it = line.split(':');
        let wide = it.next() == Some("1");
        let code: u32 = match it.next().and_then(|s| s.parse().ok()) {
            Some(c) => c,
            None => continue,
        };
        let w = if wide { 1 } else { 0 };
        let res = match font_env {
            Some(fc) => book.gaiji_png_font(fc, wide, code),
            None => book.gaiji_png(wide, code),
        };
        match res {
            Ok(png) => {
                let suffix = match font_env { Some(fc) => format!("_f{}", fc), None => String::new() };
                let path = format!("{}/{}_{}{}.png", out_dir, w, code, suffix);
                let _ = std::fs::write(&path, &png);
                writeln!(out, "ok {} {} {} {:?}", w, code, png.len(), &png[..png.len().min(4)]).ok();
            }
            Err(e) => {
                writeln!(out, "err {} {} {}", w, code, e).ok();
            }
        }
    }
}
