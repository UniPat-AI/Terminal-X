# Tar Archive Parser — Fix and Extend

There's a Rust program at `/app/tar/parser.rs` that reads tar archives and spits out JSON listing the entries. It sort of works for trivial single-file archives, but falls apart on anything real. Here's what's wrong and what needs to happen.

## What's broken

Octal field parsing is fragile — the parser chokes on leading/trailing spaces and NUL terminators in octal fields, which are completely normal in tar headers.

It only recognizes regular files. Directories (type `'5'`), symbolic links (`'2'`), and hard links (`'1'`) all come back as `"unknown"`. The `linkname` field (bytes 157-257) isn't read either, so symlink/hardlink targets are lost.

GNU long file names aren't supported. When a path exceeds 100 characters, GNU tar sticks a special header with type flag `'L'` in front containing the full name. The parser ignores these, so long paths just get truncated.

The UStar prefix field (bytes 345-500) is also ignored. UStar headers store long directory paths there, and it should be prepended to the name field with a `/` separator.

User/group names from the `uname` (bytes 265-297) and `gname` (bytes 297-329) fields? Not parsed at all. And there's no checksum validation — each header has a checksum at bytes 148-156, but the parser never verifies it, so corrupted headers slip through silently.

## What needs to work

Fix all of the above, then make sure the JSON output includes these fields for every entry: `name`, `type`, `size`, `mode`, `uid`, `gid`, `mtime`, `uname`, `gname`, `linkname`, `checksum_valid`.

A few specifics on the expected behavior:

- The `type` field should map to `"regular"`, `"hardlink"`, `"symlink"`, `"directory"`, or other type names as appropriate. Both `'0'` and `'\0'` mean regular file.
- GNU `@LongLink` headers (type `'L'`) should be consumed transparently — use the long name for the *next* entry and don't emit the `@LongLink` header itself as an entry.
- UStar prefix: if the prefix field is non-empty, full path is `prefix + "/" + name`.
- Checksum validation should compare the stored checksum against the computed sum of all header bytes, treating the checksum field itself as spaces. Support both unsigned and signed byte sums for compatibility.
- On fatal errors (truncated archive, unreadable file), exit with code 1 and output `{"error": "<category>: <detail>"}`.
- An empty tar (just zero blocks) should produce `{"entries":[]}`.

## Build and run

```bash
cd /app/tar
cargo build --release
./target/release/parser corpus/single_file.tar
```

Corpus test files live in `/app/tar/corpus/`. Tests run via pytest.
