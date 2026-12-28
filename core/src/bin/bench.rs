use dictcore::{scan_books, Book};
use std::time::Instant;

fn main() {
    let root = std::env::var("HOME").unwrap() + "/Dictionaries/epwing";
    let word = std::env::args().nth(1).unwrap_or_else(|| "民主主義".to_string());
    dictcore::init().unwrap();
    let paths = scan_books(&root);
    let t0 = Instant::now();
    let mut books_with = 0;
    let mut total = 0;
    for p in &paths {
        if let Ok(b) = Book::open(p) {
            if b.select(0).is_ok() {
                if let Ok(hits) = b.search(0, &word, 5) {
                    if !hits.is_empty() {
                        books_with += 1;
                        total += hits.len();
                    }
                }
            }
        }
    }
    println!(
        "{} books, {} have hits, word={}, total hits={} in {:?}",
        paths.len(),
        books_with,
        word,
        total,
        t0.elapsed()
    );
}
