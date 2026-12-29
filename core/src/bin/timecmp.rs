#![allow(clippy::needless_range_loop, unused_mut)]
use dictcore::{init, scan_books, Book};
use std::time::Instant;

fn main() {
    let word = std::env::args().nth(1).unwrap_or("民主主義".into());
    init().ok();
    let books = scan_books(&format!("{}/Dictionaries/epwing", std::env::var("HOME").unwrap()));
    for &(m, name) in &[(0i32, "prefix"), (3, "cross"), (4, "keyword")] {
        let mut t_open = 0f64; let mut t_search = 0f64; let mut t_read = 0f64;
        let mut hits_total = 0usize; let mut chars = 0usize;
        for p in &books {
            let t = Instant::now();
            let Ok(mut b) = Book::open(p) else { continue };
            let _ = b.select(0);
            t_open += t.elapsed().as_secs_f64();
            let t = Instant::now();
            let hits = b.search(m, &word, 60).unwrap_or_default();
            t_search += t.elapsed().as_secs_f64();
            let t = Instant::now();
            for h in hits.iter().take(60) {
                let s = h.text();
                chars += s.chars().count();
            }
            t_read += t.elapsed().as_secs_f64();
            hits_total += hits.len();
        }
        println!("{:<8} hits={:<4} open={:.2}s search={:.2}s read={:.2}s chars={}",
                 name, hits_total, t_open, t_search, t_read, chars);
    }
}
