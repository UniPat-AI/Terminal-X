"""Tests for the Metrics Collection & Dashboard Builder.

Validates all 9 bug fixes across collector, time_series, aggregator,
alerter, dashboard, and exporter modules.
"""

import sys
import os
import json
import csv
import re
import math
import importlib

sys.path.insert(0, "/app")


# ---- Helpers ----

def _skip_comments_and_docstrings(source_lines):
    """Yield (line_number, line) for lines that are NOT comments or docstrings."""
    in_docstring = False
    docstring_char = None
    for i, line in enumerate(source_lines, 1):
        stripped = line.strip()
        if in_docstring:
            if docstring_char in stripped:
                in_docstring = False
            continue
        if stripped.startswith('#'):
            continue
        if stripped.startswith('"""') or stripped.startswith("'''"):
            docstring_char = stripped[:3]
            if stripped.count(docstring_char) >= 2:
                continue  # single-line docstring
            in_docstring = True
            continue
        yield i, line


def _read_source(filename):
    """Read source file and return lines excluding comments/docstrings."""
    filepath = os.path.join("/app", filename)
    with open(filepath, 'r') as f:
        lines = f.readlines()
    return list(_skip_comments_and_docstrings(lines))


# ============================================================
# BUG 1: Counter reset handling in collector.py
# ============================================================

class TestBug1CounterReset:

    def test_counter_reset_no_negative_delta(self):
        """Counter resets should produce positive deltas."""
        from collector import MetricsCollector
        c = MetricsCollector()
        # Simulate: counter goes 100, 200, 50 (reset), 150
        data = {
            "service": "test",
            "metrics": [{
                "name": "test_counter",
                "type": "counter",
                "labels": {},
                "samples": [
                    {"timestamp": 1000, "value": 100},
                    {"timestamp": 2000, "value": 200},
                    {"timestamp": 3000, "value": 50},
                    {"timestamp": 4000, "value": 150}
                ]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        deltas = [p.value for p in points]
        # No delta should be negative
        for d in deltas:
            assert d >= 0, f"Counter delta should not be negative: {d}"

    def test_counter_reset_correct_delta_value(self):
        """After counter reset, delta should be the new counter value."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "reset_test",
                "type": "counter",
                "labels": {},
                "samples": [
                    {"timestamp": 1000, "value": 500},
                    {"timestamp": 2000, "value": 100}
                ]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        # First delta=500 (initial), second delta should be 100 (reset)
        assert len(points) == 2
        assert points[1].value == 100, f"After reset from 500 to 100, delta should be 100, got {points[1].value}"

    def test_counter_normal_increment(self):
        """Normal counter increments should still work correctly."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "normal_counter",
                "type": "counter",
                "labels": {},
                "samples": [
                    {"timestamp": 1000, "value": 10},
                    {"timestamp": 2000, "value": 30},
                    {"timestamp": 3000, "value": 55}
                ]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        assert points[0].value == 10  # first sample
        assert points[1].value == 20  # 30 - 10
        assert points[2].value == 25  # 55 - 30

    def test_source_counter_reset_check(self):
        """Source code should handle the case where new value < previous value."""
        lines = _read_source("collector.py")
        source = "".join(line for _, line in lines)
        # Should check for reset condition (new < prev)
        has_reset_check = False
        for _, line in lines:
            if ("raw_value" in line or "delta" in line) and ("<" in line or "< 0" in line or "reset" in line.lower()):
                has_reset_check = True
                break
        # Alternative: look for conditional on delta or comparison
        if not has_reset_check:
            for _, line in lines:
                if re.search(r'if\s+.*(?:delta|raw_value|prev).*<', line):
                    has_reset_check = True
                    break
        assert has_reset_check, "collector.py should have counter reset detection logic"


# ============================================================
# BUG 2: Histogram bucket ordering in collector.py
# ============================================================

class TestBug2HistogramBuckets:

    def test_histogram_small_value_correct_bucket(self):
        """A value of 5.2 should land in bucket 0-10, not 500-1000."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "latency",
                "type": "histogram",
                "labels": {},
                "samples": [{"timestamp": 1000, "value": 5.2}]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        bucket = points[0].labels.get("bucket", "")
        assert bucket == "0-10", f"Value 5.2 should be in bucket 0-10, got {bucket}"

    def test_histogram_mid_value_correct_bucket(self):
        """A value of 15 should land in bucket 10-25."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "latency",
                "type": "histogram",
                "labels": {},
                "samples": [{"timestamp": 1000, "value": 15}]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        bucket = points[0].labels.get("bucket", "")
        assert bucket == "10-25", f"Value 15 should be in bucket 10-25, got {bucket}"

    def test_histogram_large_value_correct_bucket(self):
        """A value of 750 should land in bucket 500-1000."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "latency",
                "type": "histogram",
                "labels": {},
                "samples": [{"timestamp": 1000, "value": 750}]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        bucket = points[0].labels.get("bucket", "")
        assert bucket == "500-1000", f"Value 750 should be in bucket 500-1000, got {bucket}"

    def test_histogram_boundary_value(self):
        """A value of exactly 10 should land in bucket 0-10."""
        from collector import MetricsCollector
        c = MetricsCollector()
        data = {
            "service": "test",
            "metrics": [{
                "name": "latency",
                "type": "histogram",
                "labels": {},
                "samples": [{"timestamp": 1000, "value": 10}]
            }]
        }
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
            json.dump(data, f)
            f.flush()
            points = c.collect_from_file(f.name)
        os.unlink(f.name)

        bucket = points[0].labels.get("bucket", "")
        assert bucket == "0-10", f"Value 10 should be in bucket 0-10, got {bucket}"


# ============================================================
# BUG 3: Range query end bound in time_series.py
# ============================================================

class TestBug3RangeQuery:

    def test_range_query_includes_end_timestamp(self):
        """Range query should include the end timestamp (inclusive)."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        store.insert("m", "", 100, 1.0)
        store.insert("m", "", 200, 2.0)
        store.insert("m", "", 300, 3.0)

        result = store.range_query("m", "", 100, 300)
        values = [v for _, v in result]
        assert 3.0 in values, f"End timestamp 300 should be included, got values {values}"
        assert len(result) == 3, f"Expected 3 points, got {len(result)}"

    def test_range_query_single_point(self):
        """Querying a range matching exactly one point should return it."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        store.insert("m", "", 500, 42.0)

        result = store.range_query("m", "", 500, 500)
        assert len(result) == 1, f"Expected 1 point for exact match, got {len(result)}"
        assert result[0][1] == 42.0

    def test_range_query_includes_both_bounds(self):
        """Both start and end should be included."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        for ts in [10, 20, 30, 40, 50]:
            store.insert("m", "", ts, float(ts))

        result = store.range_query("m", "", 20, 40)
        timestamps = [ts for ts, _ in result]
        assert 20 in timestamps, "Start bound should be included"
        assert 40 in timestamps, "End bound should be included"
        assert len(result) == 3

    def test_source_range_query_inclusive(self):
        """Source code should use <= for end bound, not <."""
        lines = _read_source("time_series.py")
        found_inclusive = False
        for _, line in lines:
            # Check for <= end pattern in range query logic
            if "ts" in line and "<=" in line and ("end" in line or "stop" in line):
                found_inclusive = True
                break
            # Also accept if the line has both start and end with <=
            if re.search(r'start\s*<=\s*ts\s*<=\s*end', line):
                found_inclusive = True
                break
            if re.search(r'ts\s*<=\s*end', line):
                found_inclusive = True
                break
        assert found_inclusive, "time_series.py range_query should use inclusive end bound (<=)"


# ============================================================
# BUG 4: Downsampling average in time_series.py
# ============================================================

class TestBug4Downsampling:

    def test_downsample_correct_average(self):
        """Downsampled average should be mean of values, not sum/window_size."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        # 3 values in one window: 50, 60, 70 -> avg should be 60
        store.insert("m", "", 100, 50.0)
        store.insert("m", "", 150, 60.0)
        store.insert("m", "", 190, 70.0)

        result = store.downsample("m", "", 200)
        assert len(result) == 1, f"Expected 1 window, got {len(result)}"
        _, avg = result[0]
        assert abs(avg - 60.0) < 0.01, f"Average should be 60.0, got {avg}"

    def test_downsample_single_value_window(self):
        """Window with one value should return that value as average."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        store.insert("m", "", 100, 42.0)

        result = store.downsample("m", "", 200)
        assert len(result) == 1
        _, avg = result[0]
        assert abs(avg - 42.0) < 0.01, f"Single value avg should be 42.0, got {avg}"

    def test_downsample_multiple_windows(self):
        """Multiple windows should each have correct averages."""
        from time_series import TimeSeriesStore
        store = TimeSeriesStore()
        # Window 1: ts 0-99 -> values 10, 20 -> avg 15
        store.insert("m", "", 10, 10.0)
        store.insert("m", "", 50, 20.0)
        # Window 2: ts 100-199 -> values 30, 40 -> avg 35
        store.insert("m", "", 110, 30.0)
        store.insert("m", "", 150, 40.0)

        result = store.downsample("m", "", 100)
        assert len(result) == 2, f"Expected 2 windows, got {len(result)}"
        avgs = [avg for _, avg in result]
        assert abs(avgs[0] - 15.0) < 0.01, f"Window 1 avg should be 15.0, got {avgs[0]}"
        assert abs(avgs[1] - 35.0) < 0.01, f"Window 2 avg should be 35.0, got {avgs[1]}"

    def test_source_downsample_divides_by_len(self):
        """Source should divide by len(values), not window_size."""
        lines = _read_source("time_series.py")
        found_correct_divisor = False
        for _, line in lines:
            if "len(values)" in line and "/" in line:
                found_correct_divisor = True
                break
            if re.search(r'sum\(.*\)\s*/\s*len\(', line):
                found_correct_divisor = True
                break
        assert found_correct_divisor, "time_series.py downsample should divide by len(values)"


# ============================================================
# BUG 5: Percentile calculation in aggregator.py
# ============================================================

class TestBug5Percentile:

    def test_p50_correct(self):
        """p50 of [1,2,3,4,5] should be 3.0."""
        from aggregator import compute_percentile
        result = compute_percentile([1, 2, 3, 4, 5], 50)
        assert abs(result - 3.0) < 0.01, f"p50 of [1..5] should be 3.0, got {result}"

    def test_p95_within_range(self):
        """p95 should be within the data range."""
        from aggregator import compute_percentile
        values = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
        result = compute_percentile(values, 95)
        assert 10 <= result <= 100, f"p95 should be in [10,100], got {result}"
        # p95 of [10..100] with linear interp: idx=0.95*9=8.55
        # lerp(90, 100, 0.55) = 95.5
        assert abs(result - 95.5) < 0.1, f"p95 should be ~95.5, got {result}"

    def test_p99_no_crash(self):
        """p99 should not crash with IndexError."""
        from aggregator import compute_percentile
        values = [45.2, 52.8, 48.1, 67.3, 55.0]
        try:
            result = compute_percentile(values, 99)
        except IndexError:
            assert False, "compute_percentile(values, 99) raised IndexError"
        # Should be within data range
        assert min(values) <= result <= max(values), f"p99 out of range: {result}"

    def test_p0_returns_minimum(self):
        """p0 should return the minimum value."""
        from aggregator import compute_percentile
        result = compute_percentile([5, 10, 15, 20], 0)
        assert abs(result - 5.0) < 0.01, f"p0 should be 5.0, got {result}"

    def test_p100_returns_maximum(self):
        """p100 should return the maximum value."""
        from aggregator import compute_percentile
        result = compute_percentile([5, 10, 15, 20], 100)
        assert abs(result - 20.0) < 0.01, f"p100 should be 20.0, got {result}"


# ============================================================
# BUG 6: Rate calculation in aggregator.py
# ============================================================

class TestBug6Rate:

    def test_rate_per_second(self):
        """Rate should be (delta_value / delta_time), not (delta_value / count)."""
        from aggregator import compute_rate
        # Value goes from 100 to 500 over 400 seconds
        series = [(1000, 100), (1100, 200), (1200, 300), (1300, 400), (1400, 500)]
        rate = compute_rate(series)
        # Expected: (500-100)/(1400-1000) = 400/400 = 1.0 per second
        assert abs(rate - 1.0) < 0.01, f"Rate should be 1.0/s, got {rate}"

    def test_rate_two_points(self):
        """Rate with exactly two points."""
        from aggregator import compute_rate
        series = [(0, 0), (10, 50)]
        rate = compute_rate(series)
        # 50/10 = 5.0 per second
        assert abs(rate - 5.0) < 0.01, f"Rate should be 5.0/s, got {rate}"

    def test_rate_uneven_spacing(self):
        """Rate should use time difference, not sample count."""
        from aggregator import compute_rate
        series = [(0, 0), (1, 10), (2, 20), (100, 1000)]
        rate = compute_rate(series)
        # (1000-0)/(100-0) = 10.0 per second
        assert abs(rate - 10.0) < 0.01, f"Rate should be 10.0/s, got {rate}"

    def test_source_rate_uses_time(self):
        """Source should divide by time difference, not count."""
        lines = _read_source("aggregator.py")
        found_time_diff = False
        for _, line in lines:
            # Should reference last_ts - first_ts or similar
            if re.search(r'last_ts\s*-\s*first_ts', line):
                found_time_diff = True
                break
            if re.search(r'series\s*\[\s*-1\s*\]\s*\[\s*0\s*\].*series\s*\[\s*0\s*\]\s*\[\s*0\s*\]', line):
                found_time_diff = True
                break
            if "time_diff" in line or "time_delta" in line or "duration" in line or "elapsed" in line:
                found_time_diff = True
                break
        assert found_time_diff, "aggregator.py rate should use time difference in denominator"


# ============================================================
# BUG 7: Absent metric alert on startup in alerter.py
# ============================================================

class TestBug7AbsentAlert:

    def test_absent_alert_not_immediate(self):
        """A never-seen metric should NOT trigger absent alert on first check."""
        from alerter import AlertEvaluator
        evaluator = AlertEvaluator()
        rules = [{
            "name": "missing_check",
            "metric": "nonexistent_metric",
            "type": "absent",
            "for_seconds": 300,
            "severity": "critical"
        }]
        # First evaluation at time 1700000000
        alerts = evaluator.evaluate_rules(rules, {}, current_time=1700000000)
        assert len(alerts) == 0, f"Absent alert should not fire on first check, got {len(alerts)} alerts"

    def test_absent_alert_fires_after_threshold(self):
        """Absent alert should fire after metric has been missing for > threshold."""
        from alerter import AlertEvaluator
        evaluator = AlertEvaluator()
        rules = [{
            "name": "missing_check",
            "metric": "test_metric",
            "type": "absent",
            "for_seconds": 60,
            "severity": "critical"
        }]
        # First check: metric present
        aggregated = {"test_metric": {"count": 5, "avg": 10.0}}
        evaluator.evaluate_rules(rules, aggregated, current_time=1000)

        # Second check 120 seconds later: metric absent
        alerts = evaluator.evaluate_rules(rules, {}, current_time=1120)
        assert len(alerts) == 1, f"Absent alert should fire after 120s > 60s threshold"

    def test_absent_alert_no_fire_within_threshold(self):
        """Absent alert should NOT fire if within threshold period."""
        from alerter import AlertEvaluator
        evaluator = AlertEvaluator()
        rules = [{
            "name": "missing_check",
            "metric": "test_metric",
            "type": "absent",
            "for_seconds": 300,
            "severity": "critical"
        }]
        # First check: metric present
        aggregated = {"test_metric": {"count": 5, "avg": 10.0}}
        evaluator.evaluate_rules(rules, aggregated, current_time=1000)

        # Second check 100 seconds later: metric absent but within threshold
        alerts = evaluator.evaluate_rules(rules, {}, current_time=1100)
        assert len(alerts) == 0, "Absent alert should not fire within threshold"

    def test_source_no_epoch_default(self):
        """Source should not default last_seen to 0 (epoch)."""
        lines = _read_source("alerter.py")
        has_epoch_default = False
        for _, line in lines:
            # Check for patterns like: _default_last_seen = 0 or get(metric, 0)
            if re.search(r'_default_last_seen\s*=\s*0\b', line):
                has_epoch_default = True
                break
        assert not has_epoch_default, "alerter.py should not use 0 as default last_seen"


# ============================================================
# BUG 8: Sparkline division by zero in dashboard.py
# ============================================================

class TestBug8Sparkline:

    def test_sparkline_constant_values_no_crash(self):
        """Sparkline should not crash when all values are the same."""
        from dashboard import render_sparkline
        try:
            result = render_sparkline([100, 100, 100, 100, 100], width=10, height=5)
        except ZeroDivisionError:
            assert False, "render_sparkline crashed with ZeroDivisionError on constant values"
        assert isinstance(result, list)
        assert len(result) == 5

    def test_sparkline_constant_values_renders(self):
        """Sparkline with constant values should render something reasonable."""
        from dashboard import render_sparkline
        result = render_sparkline([50, 50, 50, 50], width=4, height=4)
        # Should have some non-empty content (not all blank)
        all_text = "".join(result)
        assert "#" in all_text or len(all_text.strip()) > 0, \
            "Constant value sparkline should render visible bars"

    def test_sparkline_normal_values(self):
        """Sparkline with varying values should still work correctly."""
        from dashboard import render_sparkline
        result = render_sparkline([10, 50, 30, 90, 20], width=5, height=5)
        assert isinstance(result, list)
        assert len(result) == 5
        # The highest value (90) should have bars in top rows
        # The lowest value (10) should have bars only in bottom rows

    def test_source_handles_zero_range(self):
        """Source should handle the case where max == min."""
        lines = _read_source("dashboard.py")
        has_zero_check = False
        for _, line in lines:
            if re.search(r'(val_range|max_val\s*==\s*min_val|max_val\s*-\s*min_val\s*==\s*0|val_range\s*==\s*0)', line):
                has_zero_check = True
                break
            if re.search(r'if.*(?:range|max.*min).*(?:==\s*0|<=\s*0|is\s+0)', line):
                has_zero_check = True
                break
        assert has_zero_check, "dashboard.py should handle zero range (constant values)"


# ============================================================
# BUG 9: CSV column order in exporter.py
# ============================================================

class TestBug9CsvExport:

    def test_csv_column_order(self):
        """CSV data columns should match header: timestamp,metric,labels,value."""
        from time_series import TimeSeriesStore
        from exporter import MetricsExporter
        import tempfile

        store = TimeSeriesStore()
        store.insert("test_metric", "env=prod", 1700000100, 42.5)
        store.insert("test_metric", "env=prod", 1700000200, 55.0)

        with tempfile.TemporaryDirectory() as tmpdir:
            exporter = MetricsExporter(store, tmpdir)
            filepath = exporter.export_csv()

            with open(filepath, 'r') as f:
                reader = csv.reader(f)
                header = next(reader)
                first_row = next(reader)

            assert header[0] == "timestamp"
            assert header[1] == "metric"
            assert header[2] == "labels"
            assert header[3] == "value"

            # First column (timestamp) should be an ISO timestamp string
            assert "T" in first_row[0], \
                f"First column should be ISO timestamp, got '{first_row[0]}'"
            # Second column should be metric name
            assert first_row[1] == "test_metric", \
                f"Second column should be metric name, got '{first_row[1]}'"
            # Fourth column (value) should be numeric
            try:
                float(first_row[3])
            except ValueError:
                assert False, f"Fourth column should be numeric value, got '{first_row[3]}'"

    def test_csv_value_is_number(self):
        """The value column in CSV should contain actual numeric values."""
        from time_series import TimeSeriesStore
        from exporter import MetricsExporter
        import tempfile

        store = TimeSeriesStore()
        store.insert("cpu", "", 1700000100, 45.2)

        with tempfile.TemporaryDirectory() as tmpdir:
            exporter = MetricsExporter(store, tmpdir)
            filepath = exporter.export_csv()

            with open(filepath, 'r') as f:
                reader = csv.DictReader(f)
                row = next(reader)

            val = float(row["value"])
            assert abs(val - 45.2) < 0.01, f"Value should be 45.2, got {val}"

    def test_csv_timestamp_is_iso(self):
        """The timestamp column should be ISO format, not a metric name or value."""
        from time_series import TimeSeriesStore
        from exporter import MetricsExporter
        import tempfile

        store = TimeSeriesStore()
        store.insert("cpu", "", 1700000100, 45.2)

        with tempfile.TemporaryDirectory() as tmpdir:
            exporter = MetricsExporter(store, tmpdir)
            filepath = exporter.export_csv()

            with open(filepath, 'r') as f:
                reader = csv.DictReader(f)
                row = next(reader)

            ts = row["timestamp"]
            assert "T" in ts, f"Timestamp should be ISO format, got '{ts}'"
            # Should NOT be a float/int (epoch seconds)
            assert not ts.replace('.', '').replace('-', '').isdigit(), \
                f"Timestamp should be ISO format, not epoch: '{ts}'"


# ============================================================
# Integration tests
# ============================================================

class TestIntegration:

    def test_pipeline_runs_without_error(self):
        """The full pipeline should run without crashing."""
        # Need to reimport to pick up fixes
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from pipeline import run_pipeline
        import tempfile

        with tempfile.TemporaryDirectory() as tmpdir:
            result = run_pipeline(
                config_path="/app/config.json",
                metrics_dir="/app/metrics_data",
                output_dir=tmpdir
            )
            assert result["points_collected"] > 0
            assert result["series_stored"] > 0

    def test_output_files_exist(self):
        """Pipeline should produce all expected output files."""
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from pipeline import run_pipeline
        import tempfile

        with tempfile.TemporaryDirectory() as tmpdir:
            run_pipeline(
                config_path="/app/config.json",
                metrics_dir="/app/metrics_data",
                output_dir=tmpdir
            )
            expected_files = [
                "metrics_export.json",
                "metrics_export.csv",
                "dashboard.txt",
                "alerts.json",
                "summary.json"
            ]
            for fname in expected_files:
                fpath = os.path.join(tmpdir, fname)
                assert os.path.exists(fpath), f"Missing output file: {fname}"

    def test_csv_export_has_data(self):
        """CSV export should contain actual metric data rows."""
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from pipeline import run_pipeline
        import tempfile

        with tempfile.TemporaryDirectory() as tmpdir:
            run_pipeline(
                config_path="/app/config.json",
                metrics_dir="/app/metrics_data",
                output_dir=tmpdir
            )
            csv_path = os.path.join(tmpdir, "metrics_export.csv")
            with open(csv_path, 'r') as f:
                reader = csv.reader(f)
                rows = list(reader)
            # Header + at least some data rows
            assert len(rows) > 5, f"CSV should have data rows, got {len(rows)} total"

    def test_dashboard_no_crash(self):
        """Dashboard output should exist and not be empty."""
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from pipeline import run_pipeline
        import tempfile

        with tempfile.TemporaryDirectory() as tmpdir:
            run_pipeline(
                config_path="/app/config.json",
                metrics_dir="/app/metrics_data",
                output_dir=tmpdir
            )
            dash_path = os.path.join(tmpdir, "dashboard.txt")
            with open(dash_path, 'r') as f:
                content = f.read()
            assert len(content) > 50, "Dashboard should have substantial content"

    def test_summary_percentiles_valid(self):
        """Summary should have valid percentile values within data range."""
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from pipeline import run_pipeline
        import tempfile

        with tempfile.TemporaryDirectory() as tmpdir:
            run_pipeline(
                config_path="/app/config.json",
                metrics_dir="/app/metrics_data",
                output_dir=tmpdir
            )
            summary_path = os.path.join(tmpdir, "summary.json")
            with open(summary_path, 'r') as f:
                summary = json.load(f)

            # Check that at least one metric has valid percentiles
            for key, stats in summary.items():
                if stats.get("count", 0) > 0:
                    p50 = stats.get("p50", 0)
                    p95 = stats.get("p95", 0)
                    p99 = stats.get("p99", 0)
                    vmin = stats.get("min", 0)
                    vmax = stats.get("max", 0)
                    # Percentiles should be within [min, max]
                    assert vmin <= p50 <= vmax, \
                        f"{key}: p50={p50} outside [{vmin},{vmax}]"
                    assert vmin <= p95 <= vmax, \
                        f"{key}: p95={p95} outside [{vmin},{vmax}]"
                    assert vmin <= p99 <= vmax, \
                        f"{key}: p99={p99} outside [{vmin},{vmax}]"

    def test_no_negative_counter_deltas_in_service_c(self):
        """service_c.json has a counter reset; pipeline should handle it."""
        if 'pipeline' in sys.modules:
            importlib.reload(sys.modules['pipeline'])
        from collector import MetricsCollector
        c = MetricsCollector()
        points = c.collect_from_file("/app/metrics_data/service_c.json")
        counter_points = [p for p in points if p.metric_type == "counter"]
        for p in counter_points:
            assert p.value >= 0, \
                f"Counter delta should not be negative: {p.name}={p.value}"

    def test_bug_report_exists(self):
        """Bug report should exist at /app/output/bug_report.json."""
        path = "/app/output/bug_report.json"
        assert os.path.exists(path), f"Bug report not found at {path}"
        with open(path, 'r') as f:
            report = json.load(f)
        assert isinstance(report, list), "Bug report should be a JSON array"
        assert len(report) >= 9, f"Bug report should have at least 9 entries, got {len(report)}"
        for entry in report:
            assert "bug_id" in entry, "Each bug entry needs bug_id"
            assert "file" in entry, "Each bug entry needs file"
            assert "root_cause" in entry, "Each bug entry needs root_cause"
            assert len(entry.get("root_cause", "")) > 10, \
                f"Bug {entry.get('bug_id')}: root_cause too short"
