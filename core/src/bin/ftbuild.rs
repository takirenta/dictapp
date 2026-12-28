use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: ftbuild <book_path> <db_path>");
        std::process::exit(2);
    }
    let book_path = &args[1];
    let db_path = &args[2];
    let t0 = Instant::now();
    match dictcore::ft_build(book_path, db_path) {
        Ok(count) => {
            let elapsed = t0.elapsed();
            let size = std::fs::metadata(db_path).map(|m| m.len()).unwrap_or(0);
            println!("entries: {}", count);
            println!("elapsed: {:?}", elapsed);
            println!("db size: {} bytes", size);
        }
        Err(e) => {
            eprintln!("ftbuild failed: {}", e);
            std::process::exit(1);
        }
    }
}
