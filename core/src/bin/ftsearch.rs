use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: ftsearch <db_path> <query> [limit]");
        std::process::exit(2);
    }
    let db_path = &args[1];
    let query = &args[2];
    let limit: i32 = args
        .get(3)
        .and_then(|s| s.parse().ok())
        .unwrap_or(10);
    let t0 = Instant::now();
    match dictcore::ft_search(db_path, query, limit) {
        Ok(hits) => {
            let elapsed = t0.elapsed();
            println!("hits: {}", hits.len());
            println!("elapsed: {:?}", elapsed);
            for (i, (heading, _body)) in hits.iter().take(3).enumerate() {
                println!("--- hit {}: {}", i, heading);
            }
        }
        Err(e) => {
            eprintln!("ftsearch failed: {}", e);
            std::process::exit(1);
        }
    }
}
