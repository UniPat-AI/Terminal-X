"""
Tests for sorting algorithm trace forensics task.
"""
import json
import csv
import os

REPORT_PATH = "/app/output/trace_analysis.json"
CSV_PATH = "/app/output/algorithm_signatures.csv"

EXPECTED = {
    "trace_1": {"classification": "correct", "actual_algorithm": None, "replay_sorted": True, "compare_count": 1225, "swap_count": 539},
    "trace_2": {"classification": "wrong_algorithm", "actual_algorithm": "insertion_sort", "replay_sorted": True, "compare_count": 631, "swap_count": 585},
    "trace_3": {"classification": "correct", "actual_algorithm": None, "replay_sorted": True, "compare_count": 622, "swap_count": 577},
    "trace_4": {"classification": "wrong_algorithm", "actual_algorithm": "bubble_sort", "replay_sorted": True, "compare_count": 1225, "swap_count": 580},
    "trace_5": {"classification": "corrupted", "actual_algorithm": None, "replay_sorted": False, "compare_count": 236, "swap_count": 627},
}


def load_report():
    with open(REPORT_PATH, "r") as f:
        return json.load(f)


def test_report_exists_valid_json():
    assert os.path.isfile(REPORT_PATH), f"{REPORT_PATH} not found"
    data = load_report()
    assert isinstance(data, dict)


def test_traces_array_count():
    report = load_report()
    assert len(report.get("traces", [])) == 5


def test_trace_entry_keys():
    report = load_report()
    required = {"trace_id", "claimed_algorithm", "replay_result_sorted", "classification",
                "actual_algorithm", "comparison_count", "swap_count", "discrepancies"}
    for t in report["traces"]:
        missing = required - set(t.keys())
        assert not missing, f"{t.get('trace_id','?')}: missing keys {missing}"


def test_correct_classifications():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid, exp in EXPECTED.items():
        assert trace_map[tid]["classification"] == exp["classification"], \
            f"{tid}: expected {exp['classification']}, got {trace_map[tid]['classification']}"


def test_wrong_algorithm_actual():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid in ["trace_2", "trace_4"]:
        exp_algo = EXPECTED[tid]["actual_algorithm"]
        actual = trace_map[tid].get("actual_algorithm")
        assert actual == exp_algo, f"{tid}: expected actual_algorithm={exp_algo}, got {actual}"


def test_corrupted_no_actual():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    t5 = trace_map["trace_5"]
    assert t5["actual_algorithm"] is None, "corrupted trace should have actual_algorithm=null"


def test_replay_sorted_flags():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid, exp in EXPECTED.items():
        assert trace_map[tid]["replay_result_sorted"] == exp["replay_sorted"], \
            f"{tid}: replay_result_sorted should be {exp['replay_sorted']}"


def test_comparison_counts():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid, exp in EXPECTED.items():
        assert trace_map[tid]["comparison_count"] == exp["compare_count"], \
            f"{tid}: comparison_count expected {exp['compare_count']}, got {trace_map[tid]['comparison_count']}"


def test_swap_counts():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid, exp in EXPECTED.items():
        assert trace_map[tid]["swap_count"] == exp["swap_count"], \
            f"{tid}: swap_count expected {exp['swap_count']}, got {trace_map[tid]['swap_count']}"


def test_summary_keys():
    report = load_report()
    summary = report.get("summary", {})
    for key in ["correct_count", "wrong_algorithm_count", "corrupted_count", "total_comparisons", "total_swaps"]:
        assert key in summary, f"summary missing key: {key}"


def test_summary_counts():
    report = load_report()
    summary = report["summary"]
    assert summary["correct_count"] == 2
    assert summary["wrong_algorithm_count"] == 2
    assert summary["corrupted_count"] == 1


def test_summary_total_comparisons():
    report = load_report()
    expected_total = sum(exp["compare_count"] for exp in EXPECTED.values())
    assert report["summary"]["total_comparisons"] == expected_total


def test_summary_total_swaps():
    report = load_report()
    expected_total = sum(exp["swap_count"] for exp in EXPECTED.values())
    assert report["summary"]["total_swaps"] == expected_total


def test_csv_exists_header():
    assert os.path.isfile(CSV_PATH), f"{CSV_PATH} not found"
    with open(CSV_PATH, "r") as f:
        reader = csv.reader(f)
        header = next(reader)
    assert header == ["trace_id", "claimed", "actual", "comparison_count", "swap_count", "classification"]


def test_csv_row_count():
    with open(CSV_PATH, "r") as f:
        reader = csv.DictReader(f)
        rows = list(reader)
    assert len(rows) == 5


def test_discrepancies_for_wrong_algorithm():
    report = load_report()
    trace_map = {t["trace_id"]: t for t in report["traces"]}
    for tid in ["trace_2", "trace_4"]:
        discs = trace_map[tid].get("discrepancies", [])
        assert len(discs) > 0, f"{tid}: wrong_algorithm should have non-empty discrepancies"


def test_report_content_size():
    with open(REPORT_PATH, "r") as f:
        content = f.read()
    assert len(content) > 200, "trace_analysis.json seems too small"
