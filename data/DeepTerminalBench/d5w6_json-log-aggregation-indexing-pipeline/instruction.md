

# JSON Log Aggregation and Indexing Pipeline

## Background

You're an on-call engineer at LogHarbor Inc. Our nightly JSON log aggregation pipeline has become a performance bottleneck, and we've decided to rewrite it from scratch in Bash. This document covers the full specification for the replacement.

## Input Format

Application servers write structured JSON log files to `/app/data/logs/`. Filenames follow the pattern `<source>_<date>.log` or `<source>_<date>.log.gz` for gzip-compressed variants. Some examples: `webserver_2024-11-15.log`, `authservice_2024-11-15.log.gz`, `payment_2024-11-16.log`.

Each line is a standalone JSON object with the following schema:

| Field | Type | Description |
|---|---|---|
| `timestamp` | string | ISO-8601 datetime, e.g. `"2024-11-15T08:23:45.123Z"` or `"2024-11-15T08:23:45+05:30"` |
| `source` | string | Originating service name |
| `severity` | string | One of `DEBUG`, `INFO`, `WARN`, `ERROR`, `FATAL` |
| `message` | string | Free-text log message; may contain special characters, Unicode, and embedded JSON |
| `request_id` | string (optional) | A UUID linking related log entries across services |
| `metadata` | object (optional) | Arbitrary key-value pairs with string values |

### Data Quality Considerations

Production log data is predictably messy. The pipeline needs to handle all of the following scenarios without crashing:

- **Malformed JSON** (~3% of lines): Truncated lines, missing closing braces, binary garbage. Count these and skip them.
- **Missing or empty `timestamp`** (~1% of lines): Fall back to the date extracted from the filename, using `00:00:00Z` as the time component.
- **Missing `severity`** (~0.5% of lines): Default to `INFO`.
- **Non-UTC timezone offsets**: Some timestamps include offsets like `+05:30`, `-08:00`, or `+09:00`. All timestamps must be **normalized to UTC** before any indexing or aggregation takes place.
- **Missing `source`** (~2% of lines): Infer from the filename by taking the substring before the first underscore.
- **Control characters in `message`**: Characters in the `\x00`-`\x1f` range (except `\n` and `\t`) must be stripped.
- **Cross-file duplicates** (~1.5% of entries): Same source, same timestamp, same message appearing in multiple files. Deduplicate by computing a SHA-256 hash of `source + "|" + timestamp_utc + "|" + message`. Keep only the first occurrence; break ties by filename sort order, then by line number.

## Pipeline Script

Write a Bash script at `/app/pipeline/aggregate.sh` that processes all log files (both `.log` and `.log.gz`) from a given input directory and produces the outputs described in the following sections.

Invocation:

```
bash /app/pipeline/aggregate.sh /app/data/logs/ /app/output/
```

The first argument is the input log directory; the second is the output directory.

If JSON parsing requires more than basic `jq`/`sed` manipulation, you may call Python helper scripts. However, the top-level orchestration must remain in Bash.

## Output Specification

### 1. Date-Sharded Inverted Index

Under `/app/output/index/`, create a directory structure organized by UTC date:

```
/app/output/index/
  2024-11-15/
    error.idx
    timeout.idx
    ...
  2024-11-16/
    ...
```

Each `.idx` file corresponds to a single lowercase word extracted from log messages. Word extraction rules: split on non-alphanumeric characters, convert to lowercase, discard tokens shorter than 3 characters.

Lines within each `.idx` file are tab-separated:

```
<source>\t<timestamp_utc>\t<line_number_in_original_file>\t<filename>
```

Sort lines within each `.idx` file by timestamp (ascending).

**Incremental behavior:** If `/app/output/index/` already contains data from a previous run, merge new entries into existing `.idx` files rather than overwriting. An entry is a duplicate if its `(source, timestamp_utc, line_number, filename)` tuple already exists. Append only genuinely new entries, then re-sort.

### 2. Aggregation Reports

Generate the following CSV files under `/app/output/reports/`:

**a) `per_source.csv`**

Columns: `source,total_lines,debug_count,info_count,warn_count,error_count,fatal_count,earliest_timestamp,latest_timestamp,duplicate_count`

One row per unique source. `duplicate_count` reflects how many entries were removed during deduplication for that source.

**b) `per_severity.csv`**

Columns: `severity,total_count,percentage`

`percentage` is a float with 2 decimal places representing the share of total **deduplicated** lines.

**c) `per_hour.csv`**

Columns: `date,hour,total_count,error_count,fatal_count`

One row per (date, hour) pair that contains data, sorted by date then hour. All counts are post-deduplication.

**d) `top_words.csv`**

Columns: `word,total_occurrences,file_count`

Top 100 words ranked by `total_occurrences` (descending). `file_count` is the number of distinct original files in which the word appears.

### 3. Summary File

Write `/app/output/summary.json` containing the following fields:

| Field | Type | Description |
|---|---|---|
| `total_files_processed` | int | Number of input files (including `.gz`) |
| `total_lines_read` | int | All lines across all files after decompression |
| `valid_lines` | int | Successfully parsed JSON lines, before dedup |
| `malformed_lines` | int | Unparseable lines |
| `duplicate_lines_removed` | int | Lines removed by dedup |
| `unique_lines` | int | `valid_lines - duplicate_lines_removed` |
| `total_unique_words` | int | Distinct words across all date shards |
| `index_files_created` | int | Total `.idx` files across all shards |
| `date_shards` | int | Number of date subdirectories in `index/` |
| `processing_time_seconds` | float | Wall-clock seconds (2 decimal places) |
| `peak_memory_mb` | float | Peak RSS in MB (1 decimal place) |
| `lines_per_second` | float | Throughput (0 decimal places) |
| `timezone_normalizations` | int | Timestamps converted from non-UTC |
| `missing_timestamp_fallbacks` | int | Lines where filename date was used |
| `missing_severity_defaults` | int | Lines defaulted to `INFO` |
| `missing_source_inferred` | int | Lines where source was inferred from filename |
| `control_chars_stripped` | int | Messages where control chars were removed |
| `gz_files_processed` | int | `.gz` files decompressed |
| `incremental_entries_merged` | int | Entries merged into existing index (0 on first run) |

The following invariants must hold:

- `total_lines_read = valid_lines + malformed_lines`
- `unique_lines = valid_lines - duplicate_lines_removed`

## Performance Requirements

- Wall-clock time must be **under 15 seconds** for approximately 500 MB of input data (measured post-decompression).
- Peak RSS must remain **below 512 MB**.
