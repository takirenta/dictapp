use std::env;

fn find_marker(path: &str) -> Option<String> {
    for query in ["the", "あ"] {
        let Ok(hits) = dictcore::mdict::search(path, query, 0, 20) else {
            continue;
        };
        for (_, body) in hits {
            if let Some(pos) = body.find("[[I:") {
                let rest = &body[pos + 4..];
                if let Some(end) = rest.find("]]") {
                    return Some(rest[..end].to_string());
                }
            }
        }
    }
    None
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: mdictres <mdx_path> <resource_name|--find>");
        std::process::exit(2);
    }
    let path = &args[1];
    let name = &args[2];

    if name == "--find" {
        match find_marker(path) {
            Some(src) => println!("{src}"),
            None => println!("not found"),
        }
        return;
    }

    match dictcore::mdict::resource(path, name) {
        Ok(bytes) => {
            let magic: String = bytes
                .iter()
                .take(8)
                .map(|b| format!("{b:02x}"))
                .collect();
            println!("found {} bytes, magic: {}", bytes.len(), magic);
        }
        Err(e) if e == "resource not found" => println!("not found"),
        Err(e) => {
            eprintln!("mdictres error: {e}");
            std::process::exit(1);
        }
    }
}
