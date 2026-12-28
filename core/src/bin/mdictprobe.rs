use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: mdictprobe <mdx_path> <query> [method]");
        std::process::exit(2);
    }
    let path = &args[1];
    let query = &args[2];
    let method: i32 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(0);
    let limit = 10;

    let cold_start = Instant::now();
    let hits = match dictcore::mdict::search(path, query, method, limit) {
        Ok(h) => h,
        Err(e) => {
            eprintln!("mdictprobe search failed: {e}");
            std::process::exit(1);
        }
    };
    let cold = cold_start.elapsed();

    let entries = match dictcore::mdict::cached_entry_count(path) {
        Ok(n) => n,
        Err(e) => {
            eprintln!("mdictprobe entry count failed: {e}");
            std::process::exit(1);
        }
    };

    let warm_start = Instant::now();
    let warm_hits = match dictcore::mdict::search(path, query, method, limit) {
        Ok(h) => h,
        Err(e) => {
            eprintln!("mdictprobe warm search failed: {e}");
            std::process::exit(1);
        }
    };
    let warm = warm_start.elapsed();

    println!("entries: {entries}");
    println!("cold: {cold:?}");
    println!("warm: {warm:?}");
    println!("hits: {} (warm: {})", hits.len(), warm_hits.len());
    for (i, (heading, body)) in hits.iter().enumerate() {
        println!("--- hit {i}: {heading}");
        let preview: String = body.chars().take(80).collect();
        println!("{preview}");
    }
    if hits.is_empty() {
        std::process::exit(1);
    }
}
