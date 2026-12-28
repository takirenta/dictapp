use dictcore::{init, Book};

fn main() {
    let path = std::env::args().nth(1).unwrap_or_else(|| {
        std::env::var("HOME").unwrap() + "/Dictionaries/epwing/1.Kokugo/Kojien"
    });

    init().unwrap();
    let book = Book::open(&path).expect("open");
    book.select(0).expect("select subbook 0");
    let hits = book.search(0, "民主主義", 5).expect("search");
    if hits.is_empty() {
        eprintln!("no hits for 民主主義");
        std::process::exit(1);
    }
    let text = hits[0].text();
    println!("hit 0 text length: {}", text.len());

    let mut markers: Vec<(bool, u32)> = Vec::new();
    let bytes = text.as_bytes();
    let mut i = 0;
    while i + 4 <= bytes.len() {
        if &bytes[i..i + 4] == b"[[G:" {
            if let Some(end_rel) = text[i..].find("]]") {
                let end = i + end_rel;
                let marker = &text[i..end + 2];
                let inner = &text[i + 4..end];
                let mut parts = inner.split(':');
                if let (Some(w), Some(c)) = (parts.next(), parts.next()) {
                    if let (Ok(wide), Ok(code)) = (w.parse::<i32>(), c.parse::<u32>()) {
                        println!("marker: {}", marker);
                        markers.push((wide != 0, code));
                    }
                }
                i = end + 2;
                continue;
            }
        }
        i += 1;
    }

    if markers.is_empty() {
        eprintln!("no [[G:...]] markers found");
        std::process::exit(1);
    }

    let (wide, code) = markers[0];
    let png = book.gaiji_png(wide, code).expect("gaiji_png");
    std::fs::write("/tmp/gaiji_test.png", &png).expect("write png");
    println!("wrote /tmp/gaiji_test.png: {} bytes", png.len());
    let magic_ok = png.len() >= 8 && png[..8] == [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];
    println!("PNG magic ok: {}", magic_ok);
    if png.is_empty() || !magic_ok {
        std::process::exit(1);
    }
}
