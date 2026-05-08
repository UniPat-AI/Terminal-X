#!/usr/bin/env python3
"""Tests for WAL Compaction & Checkpoint Optimization Analyzer."""
import json
import os
import csv
import sys
from collections import defaultdict

OUTPUT_DIR = "/app/output"
DATA_DIR = "/app"
TOLERANCE = 0.02  # 2% tolerance for float comparisons


def load_json(path):
    with open(path) as f:
        return json.load(f)


def load_wal_records():
    """Load all WAL records from segment files."""
    records = []
    seg_dir = os.path.join(DATA_DIR, "wal_segments")
    for fname in sorted(os.listdir(seg_dir)):
        if not fname.endswith(".wal"):
            continue
        seg_id = int(fname.split("_")[1].split(".")[0])
        with open(os.path.join(seg_dir, fname)) as f:
            for line in f:
                line = line.strip()
                if line.startswith("LSN:"):
                    parts = line.split()
                    rec = {}
                    for p in parts:
                        k, v = p.split(":", 1)
                        rec[k] = v
                    rec["lsn"] = int(rec["LSN"])
                    rec["txn_id"] = rec["TXN"]
                    rec["ts"] = int(rec["TS"])
                    rec["op"] = rec["OP"]
                    rec["page_id"] = rec["PAGE"]
                    rec["table"] = rec["TABLE"]
                    rec["size"] = int(rec["SIZE"])
                    rec["segment_id"] = seg_id
                    records.append(rec)
    return records


def load_transactions():
    """Load transaction manifest."""
    txns = {}
    with open(os.path.join(DATA_DIR, "transaction_manifest.csv")) as f:
        reader = csv.DictReader(f)
        for row in reader:
            txns[row["txn_id"]] = row
    return txns


def load_checkpoints():
    with open(os.path.join(DATA_DIR, "checkpoint_history.json")) as f:
        return json.load(f)


def load_config():
    with open(os.path.join(DATA_DIR, "db_config.json")) as f:
        return json.load(f)


def load_page_stats():
    with open(os.path.join(DATA_DIR, "page_stats.json")) as f:
        return json.load(f)


def approx_eq(a, b, tol=TOLERANCE):
    if b == 0:
        return abs(a) < tol
    return abs(a - b) / max(abs(b), 1e-10) < tol


# ============================================================
# WAL Analysis Tests
# ============================================================

def test_wal_analysis_exists():
    """Output file wal_analysis.json must exist."""
    path = os.path.join(OUTPUT_DIR, "wal_analysis.json")
    assert os.path.isfile(path), f"Missing {path}"

def test_wal_analysis_valid_json():
    """wal_analysis.json must be valid JSON."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    assert isinstance(data, dict)

def test_wal_analysis_required_keys():
    """wal_analysis.json must contain all required top-level keys."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    required = ["total_records", "total_segments", "committed_records", "aborted_records",
                "unique_pages_written", "redundant_writes", "redundancy_ratio",
                "tables", "hot_pages", "segment_stats"]
    for k in required:
        assert k in data, f"Missing key: {k}"

def test_total_records():
    """total_records must match actual WAL record count."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    assert data["total_records"] == len(records), \
        f"Expected {len(records)}, got {data['total_records']}"

def test_total_segments():
    """total_segments must be 8."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    assert data["total_segments"] == 8, f"Expected 8, got {data['total_segments']}"

def test_committed_records_count():
    """committed_records must count only COMMITTED transaction records."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    expected = sum(1 for r in records if r["txn_id"] in committed_ids)
    assert data["committed_records"] == expected, \
        f"Expected {expected}, got {data['committed_records']}"

def test_aborted_records_count():
    """aborted_records must count only ABORTED transaction records."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    aborted_ids = {tid for tid, t in txns.items() if t["status"] == "ABORTED"}
    expected = sum(1 for r in records if r["txn_id"] in aborted_ids)
    assert data["aborted_records"] == expected, \
        f"Expected {expected}, got {data['aborted_records']}"

def test_unique_pages_written():
    """unique_pages_written must count distinct page IDs across all records."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    expected = len(set(r["page_id"] for r in records))
    assert data["unique_pages_written"] == expected, \
        f"Expected {expected}, got {data['unique_pages_written']}"

def test_redundant_writes():
    """redundant_writes: among committed records, writes superseded by later writes to same page."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    page_last_lsn = {}
    for r in committed:
        pid = r["page_id"]
        if pid not in page_last_lsn or r["lsn"] > page_last_lsn[pid]:
            page_last_lsn[pid] = r["lsn"]

    expected = sum(1 for r in committed if r["lsn"] < page_last_lsn[r["page_id"]])
    assert data["redundant_writes"] == expected, \
        f"Expected {expected}, got {data['redundant_writes']}"

def test_redundancy_ratio():
    """redundancy_ratio = redundant_writes / committed_records."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    expected = data["redundant_writes"] / data["committed_records"]
    assert approx_eq(data["redundancy_ratio"], expected, 0.001), \
        f"Expected ~{expected:.4f}, got {data['redundancy_ratio']}"

def test_tables_section_has_all_tables():
    """tables section must include all tables found in committed records."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]
    expected_tables = set(r["table"] for r in committed)
    actual_tables = set(data["tables"].keys())
    assert expected_tables == actual_tables, \
        f"Expected tables {expected_tables}, got {actual_tables}"

def test_tables_record_counts():
    """Per-table record counts must be correct (committed only)."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    expected = defaultdict(int)
    for r in committed:
        expected[r["table"]] += 1

    for table, count in expected.items():
        actual = data["tables"][table]["records"]
        assert actual == count, f"Table {table}: expected {count} records, got {actual}"

def test_tables_unique_pages():
    """Per-table unique_pages must be correct."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    expected = defaultdict(set)
    for r in committed:
        expected[r["table"]].add(r["page_id"])

    for table, pages in expected.items():
        actual = data["tables"][table]["unique_pages"]
        assert actual == len(pages), f"Table {table}: expected {len(pages)} unique pages, got {actual}"

def test_tables_redundant_writes():
    """Per-table redundant write counts must be correct."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    # Per-table last LSN
    table_page_last = defaultdict(dict)
    for r in committed:
        t, pid = r["table"], r["page_id"]
        if pid not in table_page_last[t] or r["lsn"] > table_page_last[t][pid]:
            table_page_last[t][pid] = r["lsn"]

    expected = defaultdict(int)
    for r in committed:
        t, pid = r["table"], r["page_id"]
        if r["lsn"] < table_page_last[t][pid]:
            expected[t] += 1

    for table, count in expected.items():
        actual = data["tables"][table]["redundant_writes"]
        assert actual == count, f"Table {table}: expected {count} redundant, got {actual}"

def test_tables_total_bytes():
    """Per-table total_bytes must be correct."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    expected = defaultdict(int)
    for r in committed:
        expected[r["table"]] += r["size"]

    for table, total in expected.items():
        actual = data["tables"][table]["total_bytes"]
        assert actual == total, f"Table {table}: expected {total} bytes, got {actual}"

def test_hot_pages_count():
    """hot_pages must have exactly 20 entries."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    assert len(data["hot_pages"]) == 20, \
        f"Expected 20 hot pages, got {len(data['hot_pages'])}"

def test_hot_pages_sorted_descending():
    """hot_pages must be sorted by write_count descending."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    counts = [p["write_count"] for p in data["hot_pages"]]
    assert counts == sorted(counts, reverse=True), "hot_pages not sorted descending by write_count"

def test_hot_pages_top_page():
    """Top hot page must have the highest committed write count."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    page_counts = defaultdict(int)
    for r in committed:
        page_counts[r["page_id"]] += 1

    max_page = max(page_counts, key=page_counts.get)
    max_count = page_counts[max_page]
    # The top entry must have this count
    assert data["hot_pages"][0]["write_count"] == max_count, \
        f"Top hot page should have {max_count} writes, got {data['hot_pages'][0]['write_count']}"

def test_hot_pages_committed_only():
    """hot_pages write counts should be from committed transactions only."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()
    txns = load_transactions()
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}
    committed = [r for r in records if r["txn_id"] in committed_ids]

    page_counts = defaultdict(int)
    for r in committed:
        page_counts[r["page_id"]] += 1

    for hp in data["hot_pages"]:
        pid = hp["page_id"]
        expected = page_counts.get(pid, 0)
        assert hp["write_count"] == expected, \
            f"Page {pid}: expected {expected} committed writes, got {hp['write_count']}"

def test_segment_stats_count():
    """segment_stats must have 8 entries."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    assert len(data["segment_stats"]) == 8, \
        f"Expected 8 segment stats, got {len(data['segment_stats'])}"

def test_segment_stats_record_counts():
    """Each segment's record_count must match actual segment file."""
    data = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    records = load_wal_records()

    seg_counts = defaultdict(int)
    for r in records:
        seg_counts[r["segment_id"]] += 1

    for ss in data["segment_stats"]:
        sid = ss["segment_id"]
        expected = seg_counts[sid]
        assert ss["record_count"] == expected, \
            f"Segment {sid}: expected {expected} records, got {ss['record_count']}"


# ============================================================
# Compaction Plan Tests
# ============================================================

def test_compaction_plan_exists():
    """compaction_plan.json must exist."""
    path = os.path.join(OUTPUT_DIR, "compaction_plan.json")
    assert os.path.isfile(path), f"Missing {path}"

def test_compaction_plan_valid_json():
    """compaction_plan.json must be valid JSON with required keys."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    required = ["compactable_segments", "total_original_records", "total_after_compaction",
                "total_space_savings_bytes", "compaction_ratio", "estimated_compaction_time_sec",
                "safe_to_compact_before_lsn"]
    for k in required:
        assert k in data, f"Missing key: {k}"

def test_safe_to_compact_lsn():
    """safe_to_compact_before_lsn must equal latest checkpoint's lsn_end."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    checkpoints = load_checkpoints()
    expected = checkpoints[-1]["lsn_end"]
    assert data["safe_to_compact_before_lsn"] == expected, \
        f"Expected {expected}, got {data['safe_to_compact_before_lsn']}"

def test_compaction_no_in_progress():
    """No removable records should be from IN_PROGRESS transactions."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    records = load_wal_records()
    txns = load_transactions()
    in_progress_ids = {tid for tid, t in txns.items() if t["status"] == "IN_PROGRESS"}

    lsn_to_txn = {r["lsn"]: r["txn_id"] for r in records}

    for seg in data["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            lsn = rr["lsn"]
            txn_id = lsn_to_txn.get(lsn)
            assert txn_id not in in_progress_ids, \
                f"LSN {lsn} from IN_PROGRESS txn {txn_id} should not be compactable"

def test_compaction_committed_before_checkpoint():
    """Committed removable records must have LSN <= latest checkpoint lsn_end."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    records = load_wal_records()
    txns = load_transactions()
    checkpoints = load_checkpoints()
    latest_lsn_end = checkpoints[-1]["lsn_end"]
    committed_ids = {tid for tid, t in txns.items() if t["status"] == "COMMITTED"}

    lsn_to_txn = {r["lsn"]: r["txn_id"] for r in records}

    for seg in data["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            lsn = rr["lsn"]
            txn_id = lsn_to_txn.get(lsn)
            if txn_id in committed_ids:
                assert lsn <= latest_lsn_end, \
                    f"Committed LSN {lsn} > checkpoint boundary {latest_lsn_end}"

def test_compaction_aborted_records():
    """All aborted transaction records should be compactable."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    records = load_wal_records()
    txns = load_transactions()
    aborted_ids = {tid for tid, t in txns.items() if t["status"] == "ABORTED"}

    aborted_lsns = {r["lsn"] for r in records if r["txn_id"] in aborted_ids}

    removable_lsns = set()
    for seg in data["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            removable_lsns.add(rr["lsn"])

    missing = aborted_lsns - removable_lsns
    assert len(missing) == 0, \
        f"{len(missing)} aborted records not in compaction plan (e.g., LSN {next(iter(missing))})"

def test_compaction_total_records():
    """total_original_records must match total WAL records."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    records = load_wal_records()
    assert data["total_original_records"] == len(records), \
        f"Expected {len(records)}, got {data['total_original_records']}"

def test_compaction_after_count():
    """total_after_compaction = total_original - total removable."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    total_removable = sum(
        len(seg.get("removable_records", []))
        for seg in data["compactable_segments"]
    )
    expected = data["total_original_records"] - total_removable
    assert data["total_after_compaction"] == expected, \
        f"Expected {expected}, got {data['total_after_compaction']}"

def test_compaction_savings_positive():
    """total_space_savings_bytes must be > 0."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    assert data["total_space_savings_bytes"] > 0, "Expected positive space savings"

def test_compaction_ratio_range():
    """compaction_ratio must be between 0 and 1."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    assert 0 < data["compaction_ratio"] < 1, \
        f"compaction_ratio {data['compaction_ratio']} not in (0, 1)"

def test_compaction_time_calculation():
    """estimated_compaction_time_sec = savings / (bandwidth * 1024 * 1024)."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    config = load_config()
    expected = data["total_space_savings_bytes"] / (config["io_bandwidth_mbps"] * 1024 * 1024)
    assert approx_eq(data["estimated_compaction_time_sec"], expected, 0.01), \
        f"Expected ~{expected:.6f}, got {data['estimated_compaction_time_sec']}"

def test_compaction_removable_reason_format():
    """Removable records must have reason in expected format."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    for seg in data["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            reason = rr["reason"]
            assert reason.startswith("superseded_by_lsn_") or reason == "aborted_transaction", \
                f"Invalid reason: {reason}"

def test_compaction_superseded_valid_lsn():
    """For superseded records, the later LSN must actually exist and be for same page."""
    data = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))
    records = load_wal_records()
    lsn_to_page = {r["lsn"]: r["page_id"] for r in records}

    for seg in data["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            reason = rr["reason"]
            if reason.startswith("superseded_by_lsn_"):
                later_lsn = int(reason.split("_")[-1])
                assert later_lsn in lsn_to_page, f"Later LSN {later_lsn} not found in records"
                assert lsn_to_page[rr["lsn"]] == lsn_to_page[later_lsn], \
                    f"LSN {rr['lsn']} (page {lsn_to_page[rr['lsn']]}) superseded by LSN {later_lsn} (page {lsn_to_page[later_lsn]}) - different pages!"


# ============================================================
# Checkpoint Optimization Tests
# ============================================================

def test_checkpoint_optimization_exists():
    """checkpoint_optimization.json must exist."""
    path = os.path.join(OUTPUT_DIR, "checkpoint_optimization.json")
    assert os.path.isfile(path), f"Missing {path}"

def test_checkpoint_optimization_structure():
    """checkpoint_optimization.json must have required structure."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    assert "current_analysis" in data
    assert "optimized_schedule" in data
    assert "reasoning" in data

    current_keys = ["avg_checkpoint_interval_sec", "avg_checkpoint_duration_ms",
                    "avg_dirty_pages_at_checkpoint", "avg_io_per_checkpoint_bytes",
                    "checkpoint_efficiency", "estimated_recovery_time_sec"]
    for k in current_keys:
        assert k in data["current_analysis"], f"Missing current_analysis.{k}"

    opt_keys = ["recommended_interval_sec", "estimated_dirty_pages",
                "estimated_io_per_checkpoint_bytes", "estimated_checkpoint_duration_ms",
                "estimated_recovery_time_sec", "io_reduction_percent"]
    for k in opt_keys:
        assert k in data["optimized_schedule"], f"Missing optimized_schedule.{k}"

def test_avg_checkpoint_interval():
    """avg_checkpoint_interval_sec computed from checkpoint timestamps."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    checkpoints = load_checkpoints()
    intervals = [checkpoints[i]["timestamp"] - checkpoints[i-1]["timestamp"]
                 for i in range(1, len(checkpoints))]
    expected = sum(intervals) / len(intervals)
    actual = data["current_analysis"]["avg_checkpoint_interval_sec"]
    assert approx_eq(actual, expected), \
        f"Expected {expected}, got {actual}"

def test_avg_checkpoint_duration():
    """avg_checkpoint_duration_ms is average of all checkpoint durations."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    checkpoints = load_checkpoints()
    expected = sum(c["duration_ms"] for c in checkpoints) / len(checkpoints)
    actual = data["current_analysis"]["avg_checkpoint_duration_ms"]
    assert approx_eq(actual, expected), \
        f"Expected {expected}, got {actual}"

def test_checkpoint_efficiency():
    """checkpoint_efficiency = avg(pages_flushed / dirty_pages)."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    checkpoints = load_checkpoints()
    efficiencies = [c["pages_flushed"] / c["dirty_pages"] for c in checkpoints]
    expected = sum(efficiencies) / len(efficiencies)
    actual = data["current_analysis"]["checkpoint_efficiency"]
    assert approx_eq(actual, expected, 0.01), \
        f"Expected ~{expected:.4f}, got {actual}"

def test_recovery_time_constraint():
    """recommended_interval must produce recovery_time <= target_recovery_time_sec."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    config = load_config()
    est_recovery = data["optimized_schedule"]["estimated_recovery_time_sec"]
    assert est_recovery <= config["target_recovery_time_sec"] * 1.1, \
        f"Recovery time {est_recovery} exceeds target {config['target_recovery_time_sec']}"

def test_reasoning_not_empty():
    """reasoning field must contain meaningful text."""
    data = load_json(os.path.join(OUTPUT_DIR, "checkpoint_optimization.json"))
    assert len(data["reasoning"]) > 20, "Reasoning too short"


# ============================================================
# Page Hotspot Report Tests
# ============================================================

def test_hotspot_report_exists():
    """page_hotspot_report.json must exist."""
    path = os.path.join(OUTPUT_DIR, "page_hotspot_report.json")
    assert os.path.isfile(path), f"Missing {path}"

def test_hotspot_report_structure():
    """page_hotspot_report.json must have required structure."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    assert "page_classifications" in data
    assert "classification_thresholds" in data
    assert "table_hotspot_summary" in data
    assert "recommendations" in data
    assert "hot" in data["page_classifications"]
    assert "warm" in data["page_classifications"]
    assert "cold" in data["page_classifications"]

def test_hotspot_classification_counts():
    """Page classification counts should account for all pages in page_stats."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()
    total_classified = (len(data["page_classifications"]["hot"]) +
                       len(data["page_classifications"]["warm"]) +
                       len(data["page_classifications"]["cold"]))
    assert total_classified == len(page_stats), \
        f"Expected {len(page_stats)} pages classified, got {total_classified}"

def test_hotspot_hot_percentage():
    """Hot pages should be approximately top 10% of pages with writes."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()
    pages_with_writes = sum(1 for ps in page_stats.values() if ps["writes"] > 0)
    expected_hot = max(1, int(pages_with_writes * 0.1))
    actual_hot = len(data["page_classifications"]["hot"])
    assert abs(actual_hot - expected_hot) <= 2, \
        f"Expected ~{expected_hot} hot pages, got {actual_hot}"

def test_hotspot_cold_includes_zero_writes():
    """Pages with 0 writes must be classified as cold."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()
    zero_write_pages = {pid for pid, ps in page_stats.items() if ps["writes"] == 0}

    cold_pids = {p["page_id"] for p in data["page_classifications"]["cold"]}
    missing = zero_write_pages - cold_pids
    assert len(missing) == 0, \
        f"{len(missing)} zero-write pages not in cold category"

def test_hotspot_write_frequency():
    """write_frequency should be writes per second over WAL time span."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    records = load_wal_records()
    page_stats = load_page_stats()

    all_timestamps = [r["ts"] for r in records]
    time_span = max(all_timestamps) - min(all_timestamps)

    # Check a hot page's frequency
    if data["page_classifications"]["hot"]:
        hp = data["page_classifications"]["hot"][0]
        pid = hp["page_id"]
        expected_freq = page_stats[pid]["writes"] / time_span
        assert approx_eq(hp["write_frequency"], expected_freq, 0.05), \
            f"Page {pid}: expected freq ~{expected_freq:.6f}, got {hp['write_frequency']}"

def test_hotspot_read_write_ratio():
    """read_write_ratio = reads / (reads + writes)."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()

    for category in ["hot", "warm"]:
        for p in data["page_classifications"][category][:3]:
            pid = p["page_id"]
            ps = page_stats[pid]
            total = ps["reads"] + ps["writes"]
            expected = ps["reads"] / total if total > 0 else 0.0
            assert approx_eq(p["read_write_ratio"], expected, 0.01), \
                f"Page {pid}: expected rw_ratio ~{expected:.4f}, got {p['read_write_ratio']}"

def test_hotspot_table_summary_all_tables():
    """table_hotspot_summary must include all tables."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()
    expected_tables = set(ps["table"] for ps in page_stats.values())
    actual_tables = set(data["table_hotspot_summary"].keys())
    assert expected_tables == actual_tables, \
        f"Expected tables {expected_tables}, got {actual_tables}"

def test_hotspot_table_summary_counts():
    """Per-table hot+warm+cold counts must sum to total pages for that table."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    page_stats = load_page_stats()

    table_page_count = defaultdict(int)
    for ps in page_stats.values():
        table_page_count[ps["table"]] += 1

    for table, summary in data["table_hotspot_summary"].items():
        total = summary["hot_pages"] + summary["warm_pages"] + summary["cold_pages"]
        expected = table_page_count[table]
        assert total == expected, \
            f"Table {table}: {total} classified != {expected} total pages"

def test_hotspot_recommendations_count():
    """Must have at least 3 recommendations."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    assert len(data["recommendations"]) >= 3, \
        f"Expected >= 3 recommendations, got {len(data['recommendations'])}"

def test_hotspot_recommendations_not_empty():
    """Each recommendation must be a non-empty string."""
    data = load_json(os.path.join(OUTPUT_DIR, "page_hotspot_report.json"))
    for i, rec in enumerate(data["recommendations"]):
        assert isinstance(rec, str) and len(rec) > 10, \
            f"Recommendation {i} is too short or not a string"


# ============================================================
# Optimization Summary Tests
# ============================================================

def test_summary_exists():
    """optimization_summary.md must exist."""
    path = os.path.join(OUTPUT_DIR, "optimization_summary.md")
    assert os.path.isfile(path), f"Missing {path}"

def test_summary_has_sections():
    """optimization_summary.md must have key sections."""
    with open(os.path.join(OUTPUT_DIR, "optimization_summary.md")) as f:
        content = f.read().lower()
    sections = ["wal", "compaction", "checkpoint", "hotspot", "reduction"]
    found = sum(1 for s in sections if s in content)
    assert found >= 4, \
        f"Only found {found}/5 expected section keywords"

def test_summary_has_numbers():
    """optimization_summary.md must contain actual numeric values."""
    import re
    with open(os.path.join(OUTPUT_DIR, "optimization_summary.md")) as f:
        content = f.read()
    numbers = re.findall(r'\d+\.?\d*', content)
    assert len(numbers) >= 5, \
        f"Expected at least 5 numeric values in summary, found {len(numbers)}"

def test_summary_min_length():
    """optimization_summary.md must have meaningful content."""
    with open(os.path.join(OUTPUT_DIR, "optimization_summary.md")) as f:
        content = f.read()
    assert len(content) > 500, \
        f"Summary too short: {len(content)} chars"


# ============================================================
# Cross-file Consistency Tests
# ============================================================

def test_wal_analysis_compaction_consistency():
    """redundant_writes in wal_analysis should be >= compactable committed records in compaction plan."""
    wal = load_json(os.path.join(OUTPUT_DIR, "wal_analysis.json"))
    comp = load_json(os.path.join(OUTPUT_DIR, "compaction_plan.json"))

    # Compactable committed = total removable - aborted
    records = load_wal_records()
    txns = load_transactions()
    aborted_ids = {tid for tid, t in txns.items() if t["status"] == "ABORTED"}
    lsn_to_txn = {r["lsn"]: r["txn_id"] for r in records}

    total_removable = 0
    aborted_removable = 0
    for seg in comp["compactable_segments"]:
        for rr in seg.get("removable_records", []):
            total_removable += 1
            if lsn_to_txn.get(rr["lsn"]) in aborted_ids:
                aborted_removable += 1

    committed_compactable = total_removable - aborted_removable
    # committed_compactable <= redundant_writes (compaction only applies before checkpoint)
    assert committed_compactable <= wal["redundant_writes"], \
        f"Compactable committed ({committed_compactable}) > redundant writes ({wal['redundant_writes']})"

def test_all_output_files_exist():
    """All 5 required output files must exist."""
    files = ["wal_analysis.json", "compaction_plan.json", "checkpoint_optimization.json",
             "page_hotspot_report.json", "optimization_summary.md"]
    for f in files:
        path = os.path.join(OUTPUT_DIR, f)
        assert os.path.isfile(path), f"Missing output file: {f}"

def test_json_float_precision():
    """Float values in JSON files should be rounded to 4 decimal places."""
    def check_precision(obj, path=""):
        if isinstance(obj, float):
            s = f"{obj:.10f}"
            # After 4 decimal places, remaining should be zeros
            decimal_part = s.split(".")[1] if "." in s else ""
            if len(decimal_part) > 4:
                remainder = decimal_part[4:].rstrip("0")
                assert len(remainder) == 0, \
                    f"Float at {path} = {obj} has more than 4 decimal places"
        elif isinstance(obj, dict):
            for k, v in obj.items():
                check_precision(v, f"{path}.{k}")
        elif isinstance(obj, list):
            for i, v in enumerate(obj):
                check_precision(v, f"{path}[{i}]")

    for fname in ["wal_analysis.json", "compaction_plan.json",
                   "checkpoint_optimization.json", "page_hotspot_report.json"]:
        data = load_json(os.path.join(OUTPUT_DIR, fname))
        check_precision(data, fname)


# ============================================================
# Main runner
# ============================================================

def run_tests():
    test_functions = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    passed = 0
    failed = 0
    errors = []

    for test_fn in test_functions:
        name = test_fn.__name__
        try:
            test_fn()
            passed += 1
            print(f"  PASS: {name}")
        except AssertionError as e:
            failed += 1
            errors.append((name, str(e)))
            print(f"  FAIL: {name}: {e}")
        except Exception as e:
            failed += 1
            errors.append((name, f"ERROR: {e}"))
            print(f"  ERROR: {name}: {e}")

    print(f"\nResults: {passed} passed, {failed} failed out of {passed + failed} tests")

    if errors:
        print("\nFailed tests:")
        for name, msg in errors:
            print(f"  - {name}: {msg}")

    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(run_tests())
