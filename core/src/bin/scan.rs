use dictcore::scan_books;

fn main() {
    let root = std::env::args().nth(1).unwrap_or_else(|| {
        std::env::var("HOME").unwrap() + "/Dictionaries/epwing"
    });
    dictcore::init().ok();
    let paths = scan_books(&root);
    println!("books found: {}", paths.len());
    let mut ok = 0;
    for p in paths.iter().take(5) {
        let title = dictcore::Book::open(p)
            .map(|b| b.subbooks().join(" / "))
            .unwrap_or_else(|e| format!("ERR {e}"));
        println!("  {} => {}", p.rsplit('/').next().unwrap_or(p), title);
    }
    // count how many open successfully
    for p in &paths {
        if dictcore::Book::open(p).is_ok() {
            ok += 1;
        }
    }
    println!("opened OK: {}/{}", ok, paths.len());
}
