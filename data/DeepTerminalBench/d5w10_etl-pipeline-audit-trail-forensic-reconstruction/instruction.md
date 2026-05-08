A 5-stage ETL pipeline (extract → deduplicate → transform → validate → load) crashed mid-run last night. The pipeline processes customer transaction records from 3 upstream sources (POS terminals, e-commerce API, mobile app) and loads them into a target warehouse table.

The crash left behind partial artifacts scattered across /app/evidence/:

- extraction_log.jsonl — JSONL extraction records with timestamps, source IDs, and record hashes (some entries are truncated mid-JSON due to buffered I/O not flushing). Each valid line is a JSON object with keys: record_id, source, timestamp (microseconds since epoch), hash (SHA-256 of raw record content), amount, currency.
- dedup_checkpoint.bin — Binary checkpoint file from the dedup stage. Format: 4-byte magic (0xDEDB as little-endian uint32), 4-byte version (always 0x0002 LE uint32), 4-byte record count (LE uint32), then repeated entries of [32-byte SHA-256 hash | 8-byte timestamp (LE int64 microseconds since epoch) | 1-byte status (0=unique, 1=duplicate, 2=conflict) | 3 bytes padding (always 0x00)]. Note: the dedup stage works on content hashes, NOT record IDs. To map dedup entries back to record IDs you must cross-reference with the extraction log's hash field. Some records share the same hash (genuine cross-source duplicates).
- dedup_index.bin — Binary hash-to-record-ID index. Format: 4-byte magic (0x1DEE LE uint32), 4-byte entry count (LE uint32), then entries of [32-byte SHA-256 hash | 2-byte record_id length (LE uint16) | variable-length record_id string (UTF-8, no null terminator)]. WARNING: This file was written asynchronously and may be incomplete — the last few entries might be truncated.
- transform_audit.csv — CSV with columns: record_id, source, transform_type, input_hash, output_hash, status, error_msg. Some rows have mangled quoting (embedded commas and newlines in error_msg). The input_hash corresponds to the record's hash at dedup stage; output_hash is the post-transform hash.
- validation_syslog.txt — syslog-formatted validation stage output (RFC 3164), mixed with unrelated system messages from kernel, sshd, cron, and NetworkManager. Relevant entries have facility/tag 'etl-validate' and format: VALIDATE record_id=<id> source=<src> input_hash=<hash> status=<pass|fail> [reason=<reason>] [amount=<amt>]. The input_hash here should match the output_hash from the transform stage — unless the record was tampered with between stages.
- load_receipt.json — Partial JSON (file truncated due to crash, not valid JSON). Contains a top-level object with key 'loaded_records' (array of objects with record_id, source, loaded_at, final_hash) and 'total_loaded'. You must extract all complete record entries before the truncation point.
- manifest.toml — Pipeline run manifest declaring expected record counts per source and per stage. Contains [sources] section with pos=312, ecommerce=298, mobile=237, total=847.
- quarantine/ directory — Contains individual JSON files for records quarantined at any stage. Filename format: {record_id}_{stage}_{reason}.json. Each file contains: record_id, source, amount, stage, reason, quarantined_at.

Write a Python tool /app/audit_reconstruct.py that performs the complete forensic audit:

1. Parse ALL evidence sources, handling: truncated JSONL lines (skip or partial-recover), binary format with padding bytes, truncated binary index, malformed CSV with embedded delimiters, truncated JSON (extract complete records before truncation), and syslog tag filtering.

2. Build a per-record lineage map. For each of the 847 expected records, trace its journey through all 5 stages. The dedup stage requires cross-referencing hashes (from dedup_checkpoint.bin) with record IDs (from extraction_log.jsonl and/or dedup_index.bin). When a hash maps to multiple record IDs (cross-source duplicates), the record marked as status=1 (duplicate) in the dedup checkpoint is the one eliminated.

3. Classify each record's final disposition as exactly one of: 'loaded' (present in load receipt), 'quarantined' (has a quarantine file), 'lost' (expected but not accounted for in any terminal state), 'duplicate' (eliminated during dedup).

4. Detect data poisoning: some ecommerce-source records had their data modified between transform and validate stages. For these records, the output_hash in transform_audit.csv does NOT match the input_hash in validation_syslog.txt. Identify ALL poisoned record IDs.

5. Generate gap analysis: for each of the 4 stage transitions (extract→dedup, dedup→transform, transform→validate, validate→load), list the record IDs that entered the earlier stage but did not appear in the later stage (excluding records properly moved to quarantine or marked duplicate).

6. Compute cross-source deduplication statistics: count genuine duplicates for each pair of sources (pos-ecommerce, pos-mobile, ecommerce-mobile). A genuine duplicate is two records from different sources that share the same content hash.

7. Verify temporal consistency: for each record that passes through multiple stages, ensure timestamps are monotonically increasing. Flag any records where a later stage has an earlier timestamp than a previous stage.

Output files:

/app/output/audit_report.json — JSON object with keys:
  - summary: {total_expected, total_accounted, sources: {pos, ecommerce, mobile}}
  - per_record_lineage: dict of record_id → list of {stage, status, timestamp, hash}
  - gap_analysis: dict of stage_transition → list of lost record IDs
  - poisoned_records: sorted list of poisoned record IDs
  - dedup_stats: {"pos-ecommerce": N, "pos-mobile": N, "ecommerce-mobile": N}
  - disposition_summary: {"loaded": N, "quarantined": N, "lost": N, "duplicate": N}
  - temporal_anomalies: list of {record_id, stage_a, timestamp_a, stage_b, timestamp_b}

/app/output/lineage.csv — Flat CSV, one row per record, columns: record_id, source, stage_1_status, stage_2_status, stage_3_status, stage_4_status, stage_5_status, final_disposition, is_poisoned

/app/output/recovery_plan.json — JSON array, one entry per 'lost' record: {record_id, source, amount, last_known_stage, stage_to_rerun_from, data_available_for_recovery: list of available evidence files for this record, priority: 'critical' if amount > 10000 else 'normal'}

The tool must account for every single one of the 847 expected records. Python 3 only, standard library only.
