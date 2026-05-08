use std::env;
use std::fs;
use std::process;

// Buggy tar archive parser - handles only basic regular files

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() != 2 {
        eprintln!("Usage: parser <tarfile>");
        print_error("bad_args", "expected exactly one argument");
        process::exit(1);
    }

    let data = match fs::read(&args[1]) {
        Ok(d) => d,
        Err(e) => {
            print_error("io_error", &format!("cannot read file: {}", e));
            process::exit(1);
        }
    };

    let mut entries = Vec::new();
    let mut pos = 0;

    while pos + 512 <= data.len() {
        let header = &data[pos..pos + 512];

        // Check for end-of-archive (zero block)
        if header.iter().all(|&b| b == 0) {
            break;
        }

        // Parse file name (bytes 0..100)
        let name = read_string(header, 0, 100);


        // Parse file size (bytes 124..136) - octal
        let size_str = read_string(header, 124, 12);
        let size = parse_octal_strict(&size_str);

        // Parse file mode (bytes 100..108)
        let mode_str = read_string(header, 100, 8);
        let mode = parse_octal_strict(&mode_str);

        // Parse uid/gid
        let uid_str = read_string(header, 108, 8);
        let uid = parse_octal_strict(&uid_str);
        let gid_str = read_string(header, 116, 8);
        let gid = parse_octal_strict(&gid_str);

        // Parse mtime
        let mtime_str = read_string(header, 136, 12);
        let mtime = parse_octal_strict(&mtime_str);

        // Parse type flag (byte 156)
        let type_flag = header[156] as char;

        // Does not handle: directories ('5'), symlinks ('2'), hardlinks ('1'),
        // GNU long names ('L'), PAX headers ('x'/'g')
        let file_type = match type_flag {
            '0' | '\0' => "regular",
            _ => "unknown",
        };


        let entry = format!(
            r#"{{"name":"{}","type":"{}","size":{},"mode":{},"uid":{},"gid":{},"mtime":{}}}"#,
            escape_json(&name),
            file_type,
            size,
            mode,
            uid,
            gid,
            mtime
        );
        entries.push(entry);

        // Skip to next header (512-byte aligned)
        let data_blocks = (size + 511) / 512;
        pos += 512 + (data_blocks as usize) * 512;
    }

    println!("{{\"entries\":[{}]}}", entries.join(","));
}

fn read_string(block: &[u8], offset: usize, len: usize) -> String {
    let slice = &block[offset..offset + len];
    let end = slice.iter().position(|&b| b == 0).unwrap_or(len);
    String::from_utf8_lossy(&slice[..end]).trim().to_string()
}

fn parse_octal_strict(s: &str) -> u64 {
    if s.is_empty() {
        return 0;
    }
    u64::from_str_radix(s, 8).unwrap_or(0)
}

fn escape_json(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('"', "\\\"")
        .replace('\n', "\\n")
        .replace('\r', "\\r")
        .replace('\t', "\\t")
}

fn print_error(category: &str, detail: &str) {
    println!(r#"{{"error":"{}: {}"}}"#, category, detail);
}
