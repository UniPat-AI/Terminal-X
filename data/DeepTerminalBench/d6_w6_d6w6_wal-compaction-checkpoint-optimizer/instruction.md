# WAL Compaction & Checkpoint Tuning

We've got a storage engine dumping WAL segments and checkpoint metadata into `/app/`. The goal: figure out what can be compacted, how to schedule checkpoints better, and where the write hotspots are.

## What's in `/app/`

**`wal_segments/`** — 8 segment files (`segment_000.wal` .. `segment_007.wal`). Format:

```
SEGMENT <id>
LSN:<lsn> TXN:<txn_id> TS:<timestamp> OP:<INSERT|UPDATE|DELETE> PAGE:<page_id> TABLE:<table> SIZE:<bytes>
...
END_SEGMENT
```

Each line is a write to a data page. Same page can appear many times — that's where compaction comes in.

**`transaction_manifest.csv`** — columns: `txn_id,start_ts,commit_ts,status,table_name,operation_count`. Status is one of `COMMITTED`, `ABORTED`, `IN_PROGRESS`.

**`checkpoint_history.json`** — array of checkpoint records, each with `checkpoint_id`, `timestamp`, `lsn_start`, `lsn_end`, `duration_ms`, `pages_flushed`, `dirty_pages`, `io_bytes`.

**`page_stats.json`** — per-page stats: `reads`, `writes`, `last_access_ts`, `size_bytes`, `table`.

**`db_config.json`** — engine config including `page_size_bytes`, `io_bandwidth_mbps`, `target_recovery_time_sec`, etc.

## What to produce (all under `/app/output/`)

### `wal_analysis.json`

```json
{
  "total_records": <int>,
  "total_segments": <int>,
  "committed_records": <int>,
  "aborted_records": <int>,
  "unique_pages_written": <int>,
  "redundant_writes": <int>,
  "redundancy_ratio": <float>,
  "tables": {
    "<name>": {
      "records": <int>,
      "unique_pages": <int>,
      "redundant_writes": <int>,
      "total_bytes": <int>
    }
  },
  "hot_pages": [
    {"page_id": "<id>", "write_count": <int>, "table": "<name>"}
  ],
  "segment_stats": [
    {"segment_id": <int>, "record_count": <int>, "unique_pages": <int>, "time_span_sec": <float>}
  ]
}
```

Details:
- `hot_pages`: top 20 by write count, committed txns only, sorted descending
- `redundancy_ratio` = redundant_writes / committed_records. A write is redundant when a later committed write hits the same page.
- `tables` section uses committed records only
- `segment_stats` uses all records regardless of txn status

### `compaction_plan.json`

```json
{
  "compactable_segments": [
    {
      "segment_id": <int>,
      "original_records": <int>,
      "after_compaction": <int>,
      "space_savings_bytes": <int>,
      "removable_records": [
        {"lsn": <int>, "reason": "superseded_by_lsn_<X>"}
      ]
    }
  ],
  "total_original_records": <int>,
  "total_after_compaction": <int>,
  "total_space_savings_bytes": <int>,
  "compaction_ratio": <float>,
  "estimated_compaction_time_sec": <float>,
  "safe_to_compact_before_lsn": <int>
}
```

Compaction rules:
- A committed record can go if (a) another committed write to the same page exists later, and (b) its LSN <= the latest checkpoint's `lsn_end`. Reason: `"superseded_by_lsn_<X>"` where X is the next committed write's LSN for that page.
- ABORTED txn records are always removable. Reason: `"aborted_transaction"`.
- IN_PROGRESS records: hands off, never touch these.
- `safe_to_compact_before_lsn` = latest checkpoint's lsn_end
- `compaction_ratio` = total_space_savings_bytes / total_original_bytes (sum of all record sizes)
- `estimated_compaction_time_sec` = total_space_savings_bytes / (io_bandwidth_mbps * 1024 * 1024)

### `checkpoint_optimization.json`

```json
{
  "current_analysis": {
    "avg_checkpoint_interval_sec": <float>,
    "avg_checkpoint_duration_ms": <float>,
    "avg_dirty_pages_at_checkpoint": <float>,
    "avg_io_per_checkpoint_bytes": <float>,
    "checkpoint_efficiency": <float>,
    "estimated_recovery_time_sec": <float>
  },
  "optimized_schedule": {
    "recommended_interval_sec": <int>,
    "estimated_dirty_pages": <int>,
    "estimated_io_per_checkpoint_bytes": <int>,
    "estimated_checkpoint_duration_ms": <int>,
    "estimated_recovery_time_sec": <float>,
    "io_reduction_percent": <float>
  },
  "reasoning": "<string>"
}
```

How to compute:
- `checkpoint_efficiency` = mean of (pages_flushed / dirty_pages) across checkpoints
- `avg_checkpoint_interval_sec` = average gap between consecutive checkpoint timestamps
- Current `estimated_recovery_time_sec` = (bytes in WAL after last checkpoint lsn_end) / (io_bandwidth_mbps * 1024 * 1024)
- `recommended_interval_sec` = floor(target_recovery_time_sec * io_bandwidth_mbps * 1024 * 1024 / write_rate_bytes_per_sec), where write_rate = total WAL bytes / WAL time span
- `io_reduction_percent`: if recommended > current interval, it's (1 - current/recommended)*100; otherwise (1 - recommended/current)*100. Longer intervals mean fewer checkpoints and less I/O.

### `page_hotspot_report.json`

```json
{
  "page_classifications": {
    "hot": [{"page_id": "<id>", "write_frequency": <float>, "read_write_ratio": <float>}],
    "warm": [...],
    "cold": [...]
  },
  "classification_thresholds": {
    "hot_min_writes": <int>,
    "warm_min_writes": <int>
  },
  "table_hotspot_summary": {
    "<table>": {"hot_pages": <int>, "warm_pages": <int>, "cold_pages": <int>, "avg_write_frequency": <float>}
  },
  "recommendations": ["<string>", ...]
}
```

Classification rules (using page_stats.json write counts):
- Among pages with writes > 0, sort by write count descending. Top 10% = hot, bottom 50% = cold, rest = warm.
- Pages with 0 writes go straight to cold.
- `write_frequency` = writes / WAL_time_span_seconds
- `read_write_ratio` = reads / (reads + writes). Zero-total → 0.0
- At least 3 recommendations required.

### `optimization_summary.md`

Markdown report covering:
- WAL stats overview
- Compaction savings
- Checkpoint tuning rationale
- Hotspot breakdown
- Overall I/O reduction estimate

Should include actual numbers, not just hand-wavy descriptions.

## Rules

1. Never compact IN_PROGRESS transaction records
2. Committed records only compactable when LSN <= latest checkpoint lsn_end
3. Recommended checkpoint interval must keep recovery time within `target_recovery_time_sec`
4. For each page, only the last committed write survives — everything before it is redundant
5. Cross-txn: if T1 (committed) writes page P at LSN 100 and T2 (committed) writes P at LSN 200, T1's write is superseded
6. ABORTED records: always compactable, no checkpoint constraint
7. Use `io_bandwidth_mbps` from config for all I/O time math
8. Round all floats to 4 decimal places in JSON output
