#![allow(clippy::needless_range_loop, unused_mut)]
use dictcore::{init, scan_books, Book};
use std::collections::HashSet;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let word = args.get(1).cloned().unwrap_or_else(|| "民主主義".to_string());
    init().ok();
    let books = scan_books(&format!("{}/Dictionaries/epwing", std::env::var("HOME").unwrap()));
    let mut tot = [0usize; 5];
    let mut dicts_with = [0usize; 5];
    let mut extra_from_union = 0usize;
    println!("query={} books={}", word, books.len());
    for path in &books {
        let Ok(mut book) = Book::open(path) else { continue };
        if book.select(0).is_err() { continue; }
        let title = book.subbooks().first().cloned().unwrap_or_default();
        let mut union: HashSet<String> = HashSet::new();
        let mut counts = [0usize; 5];
        for m in 0..5usize {
            if let Ok(hits) = book.search(m as i32, &word, 256) {
                counts[m] = hits.len();
                for h in &hits { union.insert(h.heading()); }
            }
        }
        for m in 0..5usize { if counts[m] > 0 { tot[m] += counts[m]; dicts_with[m] += 1; } }
        let prefix_heads: HashSet<String> = book.search(0, &word, 256).map(|hs| hs.iter().map(|h| h.heading()).collect()).unwrap_or_default();
        let extra = union.len().saturating_sub(prefix_heads.len());
        if extra > 0 {
            extra_from_union += extra;
            println!("{:>4} {} | prefix={} cross={} keyword={} union={} (+{})", extra, title, counts[0], counts[3], counts[4], union.len(), extra);
        }
    }
    println!("TOTAL hits by method: prefix={} end={} exact={} cross={} keyword={}", tot[0], tot[1], tot[2], tot[3], tot[4]);
    println!("dicts with hits: prefix={} cross={} keyword={}", dicts_with[0], dicts_with[3], dicts_with[4]);
    println!("extra unique headings from union(non-prefix) = {}", extra_from_union);
}
