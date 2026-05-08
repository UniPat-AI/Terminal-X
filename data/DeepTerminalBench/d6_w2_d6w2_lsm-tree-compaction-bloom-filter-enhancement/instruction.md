# LSM-Tree Storage Engine: Add Compaction, Bloom Filters, and Write Batching

## Overview

You have an existing LSM-tree (Log-Structured Merge-tree) key-value storage engine at `/app/lsmtree/`. The engine currently supports basic operations:

- `put(key, value)` — writes to an in-memory memtable
- `get(key)` — searches memtable then SSTables on disk
- `delete(key)` — writes a tombstone marker
- Memtable auto-flushes to a Level-0 SSTable when full
- SSTables are sorted, immutable JSON files in `/app/data/sstables/`
- Basic point lookups via binary search within each SSTable

There are also 3 pre-existing SSTables at Level 0 with sample data (accounts, configs, metrics, sessions, logs, etc.), including some overlapping keys and tombstones.

**The engine has several critical limitations that you must fix by implementing the stub modules and extending the engine.**

## Your Tasks

### 1. Tiered Compaction (`compaction.py`)

Implement a size-tiered compaction strategy in the `CompactionManager` class:

- **Trigger condition**: Compaction is triggered when Level 0 has more than `max_l0_sstables` SSTables (default 4).
- **L0 → L1 compaction**: Select ALL L0 SSTables. Find all L1 SSTables whose key ranges overlap with any L0 SSTable. Merge all selected SSTables using a k-way merge, keeping only the newest version of each key. Tombstones are preserved during L0→L1 compaction. Write new L1 SSTables (each with up to 500 entries). Delete old L0 and merged L1 SSTables.
- **L1 → L2 compaction**: Triggered when L1 has more than `max_l0_sstables * size_ratio` SSTables. Same merge logic but tombstones for keys NOT present in L2 may be dropped.
- **No data loss**: After compaction, all live key-value pairs must be retrievable.
- The `compact()` method must return the updated `sstables_by_level` dict.
- The `needs_compaction()` method must correctly detect when compaction is needed.

### 2. Bloom Filters (`bloom.py`)

Implement proper bloom filters in the `BloomFilter` class:

- **Bit array sizing**: Calculate optimal size using `m = -(n * ln(p)) / (ln(2)^2)` where n = expected items, p = target false positive rate.
- **Hash functions**: Use `k` hash functions (default 7). Use double hashing: `h(i, key) = (hash1(key) + i * hash2(key)) % m`. Use `hashlib.md5` and `hashlib.sha256` for the two base hashes.
- **`add(key)`**: Set the k bit positions in the bit array.
- **`might_contain(key)`**: Return False if ANY of the k bit positions is 0.
- **Serialization**: `to_dict()` must serialize the bit array (as hex string) and all parameters. `from_dict()` must reconstruct the bloom filter exactly.
- **False positive rate**: With proper sizing, measured FP rate should be < 1% for the expected number of items.

### 3. Write Batching (`engine.py`)

Implement the `batch_write()` method in `LSMTree`:

- Accept a list of operations: `[{"op": "put", "key": "k1", "value": "v1"}, {"op": "delete", "key": "k2"}, ...]`
- **Atomicity**: Either ALL operations in the batch are applied, or NONE are. If any operation fails validation (e.g., empty key), the entire batch is rejected.
- **WAL integration**: Write the entire batch to the WAL before applying to memtable.
- **Validation**: Check that all operations have valid keys and values before applying any.
- Flush the memtable if it becomes full during batch processing.

### 4. Range Scans (`engine.py`)

Implement the `range_scan(start_key, end_key)` method:

- Return all key-value pairs where `start_key <= key <= end_key`, sorted by key.
- Merge results from the memtable and ALL SSTables across all levels.
- Use a k-way merge: for duplicate keys across sources, keep the value from the newest source (memtable > L0 newest > L0 older > L1 > L2).
- Exclude tombstoned keys from the output.
- Must work correctly with bloom filters (bloom filters are only for point lookups; range scans must still check all SSTables).

### 5. Manifest/Metadata (`manifest.py`)

Implement the `Manifest` class to track SSTable metadata persistently:

- **`add_sstable(info)`**: Add SSTable metadata (id, filepath, level, min_key, max_key, entry_count, size_bytes, bloom_filter, created_at).
- **`remove_sstable(id)`**: Remove an SSTable entry.
- **`get_sstables()`**: Return all tracked SSTable entries.
- **`save()`**: Write manifest to JSON file at `self.filepath`. Use a sequence number that increments on each save. Write atomically (write to temp file then rename).
- **`load()`**: Load manifest from JSON file.
- **Integration**: The engine should update the manifest on every flush and compaction.

### 6. WAL-Based Recovery (`wal.py`)

Implement the `WriteAheadLog` class for crash recovery:

- **`open()`**: Open the WAL file for appending. Create if not exists.
- **`append(operation, key, value)`**: Write a JSON line to the WAL: `{"op": "PUT"/"DELETE", "key": "...", "value": "...", "seq": <int>}`. Flush to disk after each write.
- **`replay()`**: Read all entries from the WAL file. Return as list of `(operation, key, value)` tuples.
- **`truncate()`**: Clear the WAL (called after successful memtable flush).
- **`close()`**: Close the file handle.
- **Engine integration**: The engine's `recover()` method should replay the WAL to restore memtable state. It should return the number of entries recovered.
- WAL entries must include a monotonically increasing sequence number.

### 7. Statistics & Monitoring (`engine.py`)

Implement the `get_statistics()` method in `LSMTree`:

- Track and return a dict with these metrics:
  - `total_puts`: Total number of put operations
  - `total_deletes`: Total number of delete operations
  - `total_gets`: Total number of get operations
  - `total_flushes`: Number of memtable flushes
  - `total_compactions`: Number of compaction runs
  - `write_amplification`: Total bytes written to SSTables / total bytes of user data written (via put)
  - `read_amplification`: Average number of SSTables checked per get() call
  - `space_amplification`: Total SSTable size on disk / total logical data size (unique live keys)
  - `bloom_filter_stats`: Dict with `total_checks`, `true_negatives`, `false_positives`, `fp_rate`
  - `sstable_count`: Dict mapping level -> count of SSTables
  - `memtable_size`: Current memtable entry count
  - `total_entries`: Total live (non-tombstone) entries across all levels

### Integration Requirements

- **Bloom filter per SSTable**: When flushing memtable or creating SSTables during compaction, create a bloom filter for each SSTable. Store bloom filter data in the SSTable metadata and in the manifest.
- **Bloom filter on reads**: Before doing binary search in an SSTable, check the bloom filter. If `might_contain()` returns False, skip that SSTable entirely. Track this in statistics.
- **Compaction after flush**: After each memtable flush, check if compaction is needed and trigger it automatically.
- **Manifest updates**: Update the manifest after every flush and compaction.
- **WAL lifecycle**: Write to WAL before memtable; truncate WAL after successful flush.

## Output

After implementing all features, run the engine with the pre-existing data and write results to `/app/output/`:

1. `/app/output/statistics.json` — Output of `get_statistics()` after performing all operations
2. `/app/output/compaction_log.json` — Log of compaction operations (list of dicts with `timestamp`, `from_level`, `to_level`, `input_sstables`, `output_sstables`, `keys_merged`, `tombstones_removed`)
3. `/app/output/bloom_test.json` — Bloom filter test results: insert 1000 keys, test 1000 non-existent keys, report `total_checks`, `false_positives`, `fp_rate`
4. `/app/output/range_scan_results.json` — Results of `range_scan("account:1001", "account:1999")` on the pre-existing data

## Constraints

- Do NOT use any external database libraries (no sqlite3, no redis, etc.)
- All storage must be file-based under `/app/data/`
- SSTables must remain sorted and immutable once written
- The bloom filter must use hashlib-based hashing (not Python's built-in `hash()`)
- Python 3 standard library only (json, os, hashlib, math, bisect, etc.)
- All output goes to `/app/output/`

## Existing Code Structure

```
/app/
  main.py              # CLI entry point
  lsmtree/
    __init__.py         # Package init
    engine.py           # Main LSMTree class (put/get/delete/flush)
    memtable.py         # In-memory sorted buffer
    sstable.py          # SSTable read/write
    compaction.py       # STUB: compaction manager
    bloom.py            # STUB: bloom filter
    manifest.py         # STUB: manifest tracking
    wal.py              # STUB: write-ahead log
    cli.py              # CLI interface
  data/
    sstables/           # Pre-existing L0 SSTables
      sstable_L0_000001.json
      sstable_L0_000002.json
      sstable_L0_000003.json
```
