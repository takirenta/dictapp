use std::time::Instant;
use wodix::Read;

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

    let t0 = Instant::now();
    let dictionary = match dictcore::mdict::open_dictionary(path) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("mdictprobe failed: {e}");
            std::process::exit(1);
        }
    };
    let entries = dictionary.reader().entries().len();
    let hits = match dictcore::mdict::search_in(&dictionary, query, method, limit) {
        Ok(h) => h,
        Err(e) => {
            eprintln!("mdictprobe search failed: {e}");
            std::process::exit(1);
        }
    };
    let elapsed = t0.elapsed();
    println!("entries: {entries}");
    println!("elapsed: {elapsed:?}");
    println!("hits: {}", hits.len());
    for (i, (heading, body)) in hits.iter().enumerate() {
        println!("--- hit {i}: {heading}");
        let preview: String = body.chars().take(80).collect();
        println!("{preview}");
    }
    if hits.is_empty() {
        std::process::exit(1);
    }
}
