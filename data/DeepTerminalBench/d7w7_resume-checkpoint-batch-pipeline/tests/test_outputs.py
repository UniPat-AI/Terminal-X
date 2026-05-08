"""Tests for checkpoint-based pipeline recovery task."""
import json
import os
import pytest

OUTPUT_DIR = "/app/output"
PROCESSED_DIR = os.path.join(OUTPUT_DIR, "processed")
ERRORS_DIR = os.path.join(OUTPUT_DIR, "errors")
CHECKPOINTS_DIR = "/app/checkpoints"
SUMMARY_PATH = os.path.join(OUTPUT_DIR, "pipeline_summary.json")


def load_jsonl(path):
    """Load a JSONL file, return list of dicts."""
    records = []
    if not os.path.exists(path):
        return records
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                records.append(json.loads(line))
    return records


def load_json(path):
    with open(path) as f:
        return json.load(f)


# --- Summary Tests ---

class TestPipelineSummary:
    def test_summary_exists(self):
        assert os.path.exists(SUMMARY_PATH), "pipeline_summary.json must exist"

    def test_summary_is_valid_json(self):
        summary = load_json(SUMMARY_PATH)
        assert isinstance(summary, dict)

    def test_summary_has_required_fields(self):
        summary = load_json(SUMMARY_PATH)
        required = ["total_files", "files_resumed", "files_started", "files_skipped",
                     "total_records", "valid_records", "invalid_records", "high_value_count"]
        for field in required:
            assert field in summary, f"Missing field: {field}"

    def test_summary_total_files(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["total_files"] == 3

    def test_summary_files_resumed(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["files_resumed"] == 1

    def test_summary_files_started(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["files_started"] == 1

    def test_summary_files_skipped(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["files_skipped"] == 1

    def test_summary_total_records(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["total_records"] == 8

    def test_summary_valid_records(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["valid_records"] == 8

    def test_summary_invalid_records(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["invalid_records"] == 0

    def test_summary_high_value_count(self):
        summary = load_json(SUMMARY_PATH)
        assert summary["high_value_count"] == 2


# --- Batch 001: Should Be Skipped ---

class TestBatch001Skipped:
    def test_no_new_output_for_batch001(self):
        """batch_001 was already done, should not produce new output"""
        path = os.path.join(PROCESSED_DIR, "batch_001.csv.jsonl")
        assert not os.path.exists(path), "batch_001 should be skipped, no output file expected"

    def test_batch001_checkpoint_unchanged(self):
        ckpt = load_json(os.path.join(CHECKPOINTS_DIR, "batch_001.csv.ckpt"))
        assert ckpt["status"] == "done"
        assert ckpt["records_processed"] == 8


# --- Batch 002: Resumed From Checkpoint ---

class TestBatch002Resumed:
    def test_output_file_exists(self):
        path = os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl")
        assert os.path.exists(path), "batch_002 output must exist"

    def test_correct_record_count(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        assert len(records) == 3, f"Expected 3 records from resume point, got {len(records)}"

    def test_contains_correct_transactions(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        tx_ids = [r["transaction_id"] for r in records]
        assert "TXN104" in tx_ids
        assert "TXN105" in tx_ids
        assert "TXN106" in tx_ids

    def test_no_pre_crash_records(self):
        """Should not contain records that were already processed before crash"""
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        tx_ids = [r["transaction_id"] for r in records]
        assert "TXN101" not in tx_ids, "TXN101 was pre-crash"
        assert "TXN102" not in tx_ids, "TXN102 was pre-crash"
        assert "TXN103" not in tx_ids, "TXN103 was pre-crash invalid"

    def test_txn104_high_value(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        txn104 = [r for r in records if r["transaction_id"] == "TXN104"][0]
        assert txn104.get("high_value") is True, "TXN104 ($45000) should be flagged as high_value"

    def test_txn104_amount_usd(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        txn104 = [r for r in records if r["transaction_id"] == "TXN104"][0]
        assert abs(txn104["amount_usd"] - 45000.0) < 0.01

    def test_txn105_currency_conversion(self):
        """CHF 800 * 1.13 = 904.00 USD"""
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        txn105 = [r for r in records if r["transaction_id"] == "TXN105"][0]
        assert abs(txn105["amount_usd"] - 904.0) < 0.01

    def test_txn106_amount_usd(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        txn106 = [r for r in records if r["transaction_id"] == "TXN106"][0]
        assert abs(txn106["amount_usd"] - 1200.0) < 0.01


# --- Batch 003: Fresh Start ---

class TestBatch003Fresh:
    def test_output_file_exists(self):
        path = os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl")
        assert os.path.exists(path), "batch_003 output must exist"

    def test_correct_record_count(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl"))
        assert len(records) == 5, f"Expected 5 records, got {len(records)}"

    def test_all_records_present(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl"))
        tx_ids = sorted([r["transaction_id"] for r in records])
        assert tx_ids == ["TXN201", "TXN202", "TXN203", "TXN204", "TXN205"]

    def test_txn203_high_value(self):
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl"))
        txn203 = [r for r in records if r["transaction_id"] == "TXN203"][0]
        assert txn203.get("high_value") is True, "TXN203 ($11000) should be flagged as high_value"

    def test_txn202_currency_conversion(self):
        """EUR 300 * 1.08 = 324.00 USD"""
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl"))
        txn202 = [r for r in records if r["transaction_id"] == "TXN202"][0]
        assert abs(txn202["amount_usd"] - 324.0) < 0.01

    def test_txn204_currency_conversion(self):
        """GBP 420 * 1.27 = 533.40 USD"""
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_003.csv.jsonl"))
        txn204 = [r for r in records if r["transaction_id"] == "TXN204"][0]
        assert abs(txn204["amount_usd"] - 533.40) < 0.01


# --- Checkpoint Tests ---

class TestCheckpoints:
    def test_batch002_checkpoint_done(self):
        ckpt = load_json(os.path.join(CHECKPOINTS_DIR, "batch_002.csv.ckpt"))
        assert ckpt["status"] == "done"

    def test_batch003_checkpoint_created(self):
        path = os.path.join(CHECKPOINTS_DIR, "batch_003.csv.ckpt")
        assert os.path.exists(path), "batch_003 checkpoint must be created"

    def test_batch003_checkpoint_done(self):
        ckpt = load_json(os.path.join(CHECKPOINTS_DIR, "batch_003.csv.ckpt"))
        assert ckpt["status"] == "done"


# --- Output Format Tests ---

class TestOutputFormat:
    def test_records_have_required_fields(self):
        for fname in ["batch_002.csv.jsonl", "batch_003.csv.jsonl"]:
            path = os.path.join(PROCESSED_DIR, fname)
            if not os.path.exists(path):
                continue
            records = load_jsonl(path)
            for r in records:
                assert "transaction_id" in r, f"Missing transaction_id in {fname}"
                assert "amount_usd" in r, f"Missing amount_usd in {fname}"
                assert "high_value" in r, f"Missing high_value flag in {fname}"

    def test_amount_usd_is_numeric(self):
        for fname in ["batch_002.csv.jsonl", "batch_003.csv.jsonl"]:
            path = os.path.join(PROCESSED_DIR, fname)
            if not os.path.exists(path):
                continue
            records = load_jsonl(path)
            for r in records:
                assert isinstance(r["amount_usd"], (int, float)), \
                    f"amount_usd should be numeric in {fname}"

    def test_non_high_value_flagged_false(self):
        """Records under $10000 USD should have high_value=false"""
        records = load_jsonl(os.path.join(PROCESSED_DIR, "batch_002.csv.jsonl"))
        txn105 = [r for r in records if r["transaction_id"] == "TXN105"][0]
        assert txn105.get("high_value") is False, "TXN105 ($904) should not be high_value"
