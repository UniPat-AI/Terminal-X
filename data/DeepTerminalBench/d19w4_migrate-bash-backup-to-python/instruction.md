The backup tool at `/app/backup_tool/` is a Bash script that handles file backup operations. It currently uses a hand-crafted argument parser with getopts and manual option handling. The script needs to be rewritten as a Python script while preserving exactly the same CLI interface and behavior.

Current files:
- `/app/backup_tool/backup.sh` — main Bash script with getopts-based CLI
- `/app/backup_tool/excludes.conf` — default exclusion patterns file
- `/app/backup_tool/backup.conf` — default configuration

The existing Bash tool supports these operations:
- `backup.sh create <source_dir> <dest_dir>` — create backup
- `backup.sh restore <backup_file> <dest_dir>` — restore from backup
- `backup.sh list <backup_dir>` — list available backups
- `backup.sh verify <backup_file>` — verify backup integrity

The migration to Python (`backup.py`) must:

1. Produce exactly the same CLI interface: same subcommands, same option names, same short forms.

2. The `create` subcommand options:
   - `-c, --compress` with choices: none, gzip, bz2, xz (default: gzip)
   - `-e, --exclude-from` path to exclusion patterns file (default: /app/backup_tool/excludes.conf)
   - `-i, --incremental` flag — only backup files newer than the last backup manifest
   - `-m, --manifest` path to write the backup manifest (default: `<dest_dir>/manifest.json`)
   - `-n, --dry-run` flag — show what would be backed up without doing it
   - `--max-size` maximum file size to include, with suffixes: K, M, G (e.g., 100M)

3. The `restore` subcommand options:
   - `-f, --force` flag — overwrite existing files
   - `-p, --preserve-permissions` flag
   - `--strip-components N` — strip N leading path components

4. The `list` subcommand options:
   - `-l, --long` flag — show detailed listing with sizes and dates
   - `--sort-by` with choices: name, date, size (default: name)

5. The `verify` subcommand:
   - `--checksum-algo` with choices: md5, sha1, sha256 (default: sha256)

6. Global options (before subcommand):
   - `-v, --verbose` flag
   - `-q, --quiet` flag (mutually exclusive with --verbose)
   - `--log-file` path to log file
   - `--config` path to alternate config file

7. The `--max-size` parser must handle human-readable sizes: 500K = 512000, 10M = 10485760, 1G = 1073741824. Invalid formats must be rejected with exit code 2.

8. The `--exclude-from` file uses glob patterns, one per line. Lines starting with # are comments. Empty lines are ignored.

9. The manifest file (JSON) produced by `create` must contain: timestamp, source_dir, file_count, total_size_bytes, compression, and a files array with path/size/mtime/checksum for each file.

10. The Bash script's exit codes must be preserved: 0=success, 1=runtime error, 2=argument error.

11. The config file (INI format) sets defaults that CLI args override.

Do NOT modify excludes.conf or backup.conf — they are input files.

Language: Python
