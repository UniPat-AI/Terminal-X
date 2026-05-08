#!/bin/bash
# terminal-bench-canary DO NOT REMOVE

set -e
cd /app

# Copy solution files
cp -r /solution/* /app/ 2>/dev/null || true
chmod +x /app/*.sh 2>/dev/null || true

# ========================================
# Oracle Solution: Rewrite the tar parser
# ========================================

cat > /app/tar/parser.rs << 'RUSTEOF'
use std::env;
use std::fs;
use std::process;

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() != 2 {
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

    match parse_tar(&data) {
        Ok(entries) => {
            print!("{{\"entries\":[");
            for (i, e) in entries.iter().enumerate() {
                if i > 0 {
                    print!(",");
                }
                print!("{}", e.to_json());
            }
            println!("]}}");
        }
        Err(msg) => {
            print_error("parse_error", &msg);
            process::exit(1);
        }
    }
}

struct TarEntry {
    name: String,
    entry_type: String,
    size: u64,
    mode: u64,
    uid: u64,
    gid: u64,
    mtime: u64,
    uname: String,
    gname: String,
    linkname: String,
    checksum_valid: bool,
}

impl TarEntry {
    fn to_json(&self) -> String {
        format!(
            "{{\"name\":\"{}\",\"type\":\"{}\",\"size\":{},\"mode\":{},\"uid\":{},\"gid\":{},\"mtime\":{},\"uname\":\"{}\",\"gname\":\"{}\",\"linkname\":\"{}\",\"checksum_valid\":{}}}",
            escape_json(&self.name),
            self.entry_type,
            self.size,
            self.mode,
            self.uid,
            self.gid,
            self.mtime,
            escape_json(&self.uname),
            escape_json(&self.gname),
            escape_json(&self.linkname),
            self.checksum_valid
        )
    }
}

fn parse_tar(data: &[u8]) -> Result<Vec<TarEntry>, String> {
    let mut entries = Vec::new();
    let mut pos = 0;
    let mut pending_long_name: Option<String> = None;

    while pos + 512 <= data.len() {
        let header = &data[pos..pos + 512];

        // Check for end-of-archive (zero block)
        if header.iter().all(|&b| b == 0) {
            break;
        }

        // Validate minimum header (check for magic "ustar")
        let magic = read_string(header, 257, 6);
        if magic != "ustar" && !magic.starts_with("ustar") {
            // Not a valid ustar header — could be a pre-POSIX tar
            // Try to parse anyway but check if it looks like garbage
            if header[0] == 0 {
                return Err("invalid header: unexpected zero block".to_string());
            }
        }

        // Validate checksum
        let checksum_valid = validate_checksum(header);

        // Parse type flag (byte 156)
        let type_flag = header[156];

        // Handle GNU long name (type 'L')
        if type_flag == b'L' {
            let size = parse_octal(header, 124, 12)?;
            let data_start = pos + 512;
            let data_end = data_start + size as usize;
            if data_end > data.len() {
                return Err("truncated long name data".to_string());
            }
            let long_name = String::from_utf8_lossy(&data[data_start..data_end])
                .trim_end_matches('\0')
                .to_string();
            pending_long_name = Some(long_name);

            // Skip to next header
            let data_blocks = ((size + 511) / 512) as usize;
            pos += 512 + data_blocks * 512;
            continue;
        }

        // Parse file name
        let mut name = read_string(header, 0, 100);

        // Check UStar prefix field (bytes 345..500)
        let prefix = read_string(header, 345, 155);
        if !prefix.is_empty() {
            name = format!("{}/{}", prefix, name);
        }

        // Override with GNU long name if present
        if let Some(long) = pending_long_name.take() {
            name = long;
        }

        // Parse file size (bytes 124..136) - octal
        let size = parse_octal(header, 124, 12)?;

        // Parse file mode (bytes 100..108)
        let mode = parse_octal(header, 100, 8)?;

        // Parse uid/gid
        let uid = parse_octal(header, 108, 8)?;
        let gid = parse_octal(header, 116, 8)?;

        // Parse mtime
        let mtime = parse_octal(header, 136, 12)?;

        // Parse type
        let entry_type = match type_flag {
            b'0' | 0 => "regular",
            b'1' => "hardlink",
            b'2' => "symlink",
            b'3' => "character",
            b'4' => "block",
            b'5' => "directory",
            b'6' => "fifo",
            _ => "unknown",
        };

        // Parse linkname (bytes 157..257)
        let linkname = read_string(header, 157, 100);

        // Parse uname (bytes 265..297) and gname (bytes 297..329)
        let uname = read_string(header, 265, 32);
        let gname = read_string(header, 297, 32);

        entries.push(TarEntry {
            name,
            entry_type: entry_type.to_string(),
            size,
            mode,
            uid,
            gid,
            mtime,
            uname,
            gname,
            linkname,
            checksum_valid,
        });

        // Skip to next header (512-byte aligned)
        let data_blocks = ((size + 511) / 512) as usize;
        pos += 512 + data_blocks * 512;
    }

    Ok(entries)
}

fn read_string(block: &[u8], offset: usize, len: usize) -> String {
    let slice = &block[offset..offset + len];
    let end = slice.iter().position(|&b| b == 0).unwrap_or(len);
    String::from_utf8_lossy(&slice[..end]).trim().to_string()
}

fn parse_octal(header: &[u8], offset: usize, len: usize) -> Result<u64, String> {
    let slice = &header[offset..offset + len];

    // Check for binary encoding (high bit set on first byte)
    if !slice.is_empty() && (slice[0] & 0x80) != 0 {
        // Binary extension for large values
        let mut val: u64 = 0;
        for &b in &slice[1..] {
            val = (val << 8) | b as u64;
        }
        return Ok(val);
    }

    // Standard octal encoding
    let s: String = slice
        .iter()
        .filter(|&&b| b != 0)
        .map(|&b| b as char)
        .collect();
    let trimmed = s.trim();
    if trimmed.is_empty() {
        return Ok(0);
    }
    u64::from_str_radix(trimmed, 8)
        .map_err(|e| format!("invalid octal '{}': {}", trimmed, e))
}

fn validate_checksum(header: &[u8]) -> bool {
    // Read stored checksum (bytes 148..156)
    let chksum_field = &header[148..156];
    let chksum_str: String = chksum_field
        .iter()
        .filter(|&&b| b != 0 && b != b' ')
        .map(|&b| b as char)
        .collect();
    let stored = match u64::from_str_radix(chksum_str.trim(), 8) {
        Ok(v) => v,
        Err(_) => return false,
    };

    // Compute checksum: sum of all bytes, treating checksum field as spaces
    let mut unsigned_sum: u64 = 0;
    let mut signed_sum: i64 = 0;
    for (i, &b) in header.iter().enumerate() {
        if i >= 148 && i < 156 {
            unsigned_sum += b' ' as u64;
            signed_sum += b' ' as i64;
        } else {
            unsigned_sum += b as u64;
            signed_sum += (b as i8) as i64;
        }
    }

    stored == unsigned_sum || stored as i64 == signed_sum
}

fn escape_json(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('"', "\\\"")
        .replace('\n', "\\n")
        .replace('\r', "\\r")
        .replace('\t', "\\t")
}

fn print_error(category: &str, detail: &str) {
    println!("{{\"error\":\"{}: {}\"}}", category, detail);
}
RUSTEOF

# Build the parser
cd /app/tar
cargo build --release

echo "Solution completed"
