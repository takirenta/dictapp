use dictcore::{init, Book};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let path = args.get(1).cloned().unwrap_or_else(|| {
        std::env::var("HOME").unwrap() + "/Dictionaries/epwing/1.Kokugo/Kojien"
    });
    let word = args.get(2).cloned().unwrap_or_else(|| "民主主義".to_string());

    init().unwrap();
    let book = Book::open(&path).expect("open");
    let subs = book.subbooks();
    println!("subbooks: {:?}", subs);
    book.select(0).unwrap();
    let hits = book.search(0, &word, 5).expect("search");
    println!("hits: {}", hits.len());
    for (i, h) in hits.iter().enumerate() {
        println!("--- hit {} : {}", i, h.heading());
        let t = h.text();
        println!("{}", t.chars().take(2000).collect::<String>());
    }
}
