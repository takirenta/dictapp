//! Batch-build full-text indexes for every EPWING book that doesn't have one yet.
//! Mirrors the app: db path = <Application Support>/DictApp/ft/<fnv1a64(book_path) as 16-hex>.sqlite
//! Usage: ftbatch [root] [--dry]

use std::io::Write;
use std::time::Instant;

fn fnv1a64(s: &str) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in s.as_bytes() {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let dry = args.iter().any(|a| a == "--dry");
    let home = std::env::var("HOME").unwrap_or_default();
    let root = args
        .get(1)
        .filter(|a| !a.starts_with("--"))
        .cloned()
        .unwrap_or_else(|| format!("{home}/Dictionaries/epwing"));
    let dir = std::path::PathBuf::from(&home).join("Library/Application Support/DictApp/ft");
    std::fs::create_dir_all(&dir).ok();

    let books = dictcore::scan_books(&root);
    let mut pending: Vec<(String, String)> = Vec::new();
    for b in &books {
        let db = dir.join(format!("{:016x}.sqlite", fnv1a64(b)));
        if !db.exists() {
            pending.push((b.clone(), db.to_string_lossy().to_string()));
        }
    }
    println!(
        "root={root} books={} pending={} (indexed already: {})",
        books.len(),
        pending.len(),
        books.len() - pending.len()
    );
    let _ = std::io::stdout().flush();
    if dry {
        for (b, _) in pending.iter().take(20) {
            println!("  would build: {b}");
        }
        return;
    }
    let total = pending.len();
    let mut ok = 0usize;
    let mut fail = 0usize;
    let started = Instant::now();
    for (i, (book, db)) in pending.iter().enumerate() {
        let t = Instant::now();
        let title = std::path::Path::new(book)
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        match dictcore::ft_build(book, db) {
            Ok(n) => {
                ok += 1;
                println!(
                    "[{}/{}] {n} entries in {:.1}s  {title}",
                    i + 1,
                    total,
                    t.elapsed().as_secs_f64()
                );
            }
            Err(e) => {
                fail += 1;
                println!("[{}/{}] FAIL {title}: {e}", i + 1, total);
            }
        }
        let _ = std::io::stdout().flush();
    }
    println!(
        "done: ok={ok} fail={fail} total={total} elapsed={:.0}s",
        started.elapsed().as_secs_f64()
    );
}
