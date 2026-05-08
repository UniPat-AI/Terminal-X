# Binary Log Replay Determinism Validator

You are given a Python implementation of a custom binary log format toolkit used for structured event logging and state reconstruction via replay. The toolkit includes a writer, reader, replayer, merger, and checksum module.

The implementation has **8 nondeterminism bugs** that cause the toolkit to produce different binary output, different replayed state, or different checksums across multiple runs or across processes with different `PYTHONHASHSEED` values. Your task is to identify all 8 bugs, fix them, and produce a reproducibility verification report.

## Repository Structure

```
/app/
├── log_toolkit/
│   ├── __init__.py
│   ├── log_format.py      # Format constants, record types, enums (contains bug 8)
│   ├── writer.py           # Log writer/encoder (contains bugs 1, 2)
│   ├── reader.py           # Log reader/decoder (contains bug 3)
│   ├── replayer.py         # State reconstruction replay engine (contains bugs 4, 5)
│   ├── merger.py           # Multi-log merge utility (contains bug 6)
│   └── checksum.py         # Segment checksum computation (contains bug 7)
├── test_data/
│   ├── app_events.blog     # Application event log (60 records)
│   ├── metrics.blog        # System metrics log (55 records)
│   └── audit_trail.blog    # Security audit trail (52 records)
├── verify_determinism.py   # Determinism verification script
└── generate_test_data.py   # Test data generator (reference)
```

## Binary Log Format

### File Header (12 bytes)
```
[Magic: 4 bytes = 0x424C4F47 "BLOG"] [Version: 2 bytes big-endian] [Segment Count: 4 bytes big-endian] [Flags: 2 bytes big-endian]
```

### Segment Structure
```
[Segment ID: 4 bytes big-endian] [Record Count: 4 bytes big-endian] [Records...] [Segment Checksum: 4 bytes CRC32]
```

### Record Structure
```
[Timestamp: 8 bytes big-endian unsigned nanoseconds] [Key Length: 2 bytes big-endian] [Key: UTF-8 bytes] [Value Length: 4 bytes big-endian] [Value: raw bytes] [Record Type: 1 byte]
```

### Record Types
- `1`: INSERT — add key-value pair to state
- `2`: UPDATE — modify existing key's value
- `3`: DELETE — remove key from state
- `4`: SNAPSHOT — replace entire state
- `5`: CHECKPOINT — save replay progress marker
- `6`: METADATA — store log metadata

### Determinism Rules
- Records within a segment MUST preserve insertion order (no dedup)
- Timestamps MUST be exact nanosecond integers (no floating-point intermediaries)
- Concurrent updates (same timestamp) MUST be applied in key-sorted order
- Checkpoints MUST be ordered by (timestamp, key), not by memory address
- Multi-log merges MUST use (timestamp, key, record_type) as sort key, not hash()
- Segment checksums MUST use CRC32 (zlib.crc32), not Python hash()
- Enum fallback for unknown types MUST use numeric value comparison with deterministic tiebreaker

## The 8 Nondeterminism Bugs

1. **writer.py -- Record ordering**: Uses `set()` to deduplicate records before writing, destroying insertion order. The binary log format requires all records to be preserved in their original order with no deduplication.

2. **writer.py -- Timestamp encoding**: Encodes nanosecond timestamps through a `float` intermediate (`timestamp / 1e9` then `int(... * 1e9)`), causing precision loss for timestamps > 2^53 nanoseconds. Must encode timestamps directly as integers.

3. **reader.py -- Field deserialization**: Uses `set()` to collect parsed fields as tuples, then converts to `dict()`. Since `set()` has nondeterministic iteration order, the dict construction can produce incorrect field values when tuple ordering affects which value gets assigned.

4. **replayer.py -- State merge**: Merges concurrent updates (records with the same timestamp) by sorting records using `hash(record.key)` as the sort key. Python's `hash()` is randomized by PYTHONHASHSEED, so concurrent update ordering is nondeterministic.

5. **replayer.py -- Checkpoint ID generation**: Sorts checkpoints by `id(obj_ref)` — the memory address of the record object, which varies between process runs. Must sort by `(timestamp, key)` instead.

6. **merger.py -- Multi-log merge**: Uses `hash(record)` as tiebreaker in `heapq` when merging records from multiple log files. When records have the same timestamp, `hash()` produces different orderings across processes. Must use `(key, record_type)` as deterministic tiebreaker.

7. **checksum.py -- Segment checksum**: Uses Python's `hash()` function to compute per-segment checksums by XOR-ing hash values of 64-byte chunks. `hash()` is randomized by PYTHONHASHSEED. Must use `zlib.crc32()` instead.

8. **log_format.py -- Enum serialization**: When resolving unknown record type values, collects known enum members using `set()` iteration. When two members are equidistant from the unknown value, the tie is broken by set iteration order (nondeterministic). Must use `sorted()` on member values for deterministic tiebreaker.

## Required Outputs

### 1. Fixed source files in `log_toolkit/`

Apply fixes in-place to the 6 source files. Do not rewrite modules from scratch.

### 2. `/app/reproducibility_report.md`

A Markdown report documenting each of the 8 bugs:
- Bug number (1-8)
- File and function/method
- Root cause explanation (in terms of Python semantics)
- The fix applied
- Before/after behavior

### 3. `/app/verification_results.json`

Run `python3 verify_determinism.py` after fixing. Expected format:
```json
{
  "determinism_check": {
    "app_events": {"identical": true, "runs": 10},
    "metrics": {"identical": true, "runs": 10},
    "audit_trail": {"identical": true, "runs": 10}
  },
  "roundtrip_check": {
    "app_events": {"identical": true, "trips": 5},
    "metrics": {"identical": true, "trips": 5},
    "audit_trail": {"identical": true, "trips": 5}
  },
  "checksum_check": {
    "app_events": {"valid": true},
    "metrics": {"valid": true},
    "audit_trail": {"valid": true}
  },
  "cross_process_check": {
    "app_events": {"identical": true},
    "metrics": {"identical": true},
    "audit_trail": {"identical": true}
  },
  "bugs_fixed": 8,
  "all_passed": true
}
```

### 4. `/app/checksums.txt`

SHA-256 checksums of the re-encoded output for each log file:
```
<hex_digest>  app_events.blog
<hex_digest>  metrics.blog
<hex_digest>  audit_trail.blog
```

### 5. `/app/replayed_state/` directory

JSON files with the deterministically replayed state for each log:
- `app_events_state.json`
- `metrics_state.json`
- `audit_trail_state.json`

## Constraints

- Python 3 only, no external libraries (only stdlib)
- Must fix bugs in-place (targeted changes, not full rewrites)
- All 8 bugs must be individually identified in the report
- `verify_determinism.py` must pass with all checks green
- Encoded output must be byte-identical across 10 consecutive runs
- Round-trip (read-write-read-write) must produce identical bytes
- Cross-process encoding (different PYTHONHASHSEED) must produce identical bytes
- Segment checksums must be deterministic and verifiable
