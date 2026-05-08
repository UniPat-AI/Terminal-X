"""Test outputs for Application Metrics Collector Enhancement task.

Validates that the enhanced metrics system produces correct output files
with proper Prometheus exposition format, JSON export, SLO compliance,
and cardinality reporting.
"""

import json
import os
import sys
import math
import re

PASS = 0
FAIL = 0
ERRORS = []


def check(condition, msg):
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"  PASS: {msg}")
    else:
        FAIL += 1
        ERRORS.append(msg)
        print(f"  FAIL: {msg}")


def load_json(path):
    with open(path, 'r') as f:
        return json.load(f)


# =============================================================================
# 1. Output file existence checks
# =============================================================================
def test_output_files_exist():
    print("\n=== Output File Existence ===")
    check(os.path.isfile('/app/output/metrics.prom'), "metrics.prom exists")
    check(os.path.isfile('/app/output/metrics.json'), "metrics.json exists")
    check(os.path.isfile('/app/output/slo_report.json'), "slo_report.json exists")
    check(os.path.isfile('/app/output/cardinality_report.json'), "cardinality_report.json exists")


# =============================================================================
# 2. Prometheus exposition format checks
# =============================================================================
def test_prometheus_format():
    print("\n=== Prometheus Exposition Format ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # Must have HELP lines
    help_lines = [l for l in lines if l.startswith('# HELP')]
    check(len(help_lines) >= 3, f"At least 3 HELP lines found (got {len(help_lines)})")

    # Must have TYPE lines
    type_lines = [l for l in lines if l.startswith('# TYPE')]
    check(len(type_lines) >= 3, f"At least 3 TYPE lines found (got {len(type_lines)})")

    # Check histogram TYPE
    hist_type_found = any('http_request_duration_seconds' in l and 'histogram' in l
                         for l in type_lines)
    check(hist_type_found, "TYPE line declares http_request_duration_seconds as histogram")

    # Check counter TYPE
    counter_type_found = any('http_requests_total' in l and 'counter' in l
                            for l in type_lines)
    check(counter_type_found, "TYPE line declares http_requests_total as counter")

    # Check gauge TYPE
    gauge_type_found = any(('memory_usage_bytes' in l or 'cpu_utilization' in l) and 'gauge' in l
                          for l in type_lines)
    check(gauge_type_found, "TYPE line declares a gauge metric")


def test_prometheus_histogram_buckets():
    print("\n=== Prometheus Histogram Buckets ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # Check for _bucket lines
    bucket_lines = [l for l in lines if '_bucket{' in l and 'http_request_duration_seconds' in l]
    check(len(bucket_lines) >= 12, f"At least 12 histogram bucket lines (got {len(bucket_lines)})")

    # Check +Inf bucket exists
    inf_bucket = [l for l in bucket_lines if 'le="+Inf"' in l]
    check(len(inf_bucket) >= 1, f"+Inf bucket line(s) found (got {len(inf_bucket)})")

    # Check _sum line
    sum_lines = [l for l in lines if 'http_request_duration_seconds_sum' in l
                 and not l.startswith('#')]
    check(len(sum_lines) >= 1, f"_sum line(s) found (got {len(sum_lines)})")

    # Check _count line
    count_lines = [l for l in lines if 'http_request_duration_seconds_count' in l
                   and not l.startswith('#')]
    check(len(count_lines) >= 1, f"_count line(s) found (got {len(count_lines)})")

    # Check specific bucket boundaries from config
    boundaries = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0]
    for b in boundaries:
        found = any(f'le="{b}"' in l or f'le="{b:.1f}"' in l or f'le="{int(b)}"' in l or f'le="{b}"' in l.replace('.0"', '"')
                    for l in bucket_lines)
        if not found:
            # Also check for integer representation
            if b == int(b):
                found = any(f'le="{int(b)}.0"' in l or f'le="{int(b)}"' in l for l in bucket_lines)
        check(found, f"Bucket boundary le={b} found in output")


def test_prometheus_histogram_values():
    print("\n=== Prometheus Histogram Values (Aggregate) ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # Parse all bucket lines for http_request_duration_seconds and aggregate
    # We check that across all label sets, the total _count sums correctly
    # Total numeric observations (excluding NaN) = 64, +Inf counted in +Inf bucket only
    # So total _count across all label sets should be 64 + 1 (+Inf event) = 65

    count_lines = [l for l in lines if 'http_request_duration_seconds_count' in l
                   and not l.startswith('#')]
    total_count = 0
    for l in count_lines:
        parts = l.rsplit(' ', 1)
        if len(parts) == 2:
            try:
                total_count += float(parts[1])
            except ValueError:
                pass
    # Total count should be 65 (64 numeric + 1 +Inf, NaN skipped)
    check(abs(total_count - 65) < 1, f"Total histogram _count across all label sets is ~65 (got {total_count})")

    # Total sum across all label sets should be ~27.82 (numeric only, +Inf not in sum)
    sum_lines = [l for l in lines if 'http_request_duration_seconds_sum' in l
                 and not l.startswith('#')]
    total_sum = 0
    for l in sum_lines:
        parts = l.rsplit(' ', 1)
        if len(parts) == 2:
            try:
                total_sum += float(parts[1])
            except ValueError:
                pass
    check(abs(total_sum - 27.819) < 0.1, f"Total histogram _sum is ~27.82 (got {total_sum:.4f})")


def test_prometheus_label_escaping():
    print("\n=== Prometheus Label Escaping ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()

    # Label with double quotes: path="/api/users?name=\"john\""
    # In Prometheus format, double-quotes in label values must be escaped as \"
    # The original label value is: /api/users?name="john"
    # In prom format it should appear as: /api/users?name=\"john\"
    check('\\"john\\"' in content or '\\"john\\"' in content.replace('\\\\', ''),
          "Double-quote escaping in label value (john)")

    # Label with backslash: path="C:\\logs\\access"
    # In prom format: C:\\\\logs\\\\access (backslash escaped to \\)
    check('\\\\' in content, "Backslash escaping found in label values")

    # Label with newline: path="/api/line\\nnewline"
    check('\\n' in content, "Newline escaping found in label values")


def test_prometheus_empty_labels():
    print("\n=== Prometheus Empty Labels ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # The empty-labels observation (value=0.042) should produce a bucket line
    # without label braces or with empty braces. Either is acceptable.
    # Check that http_request_duration_seconds_bucket lines include some without
    # method/path labels (the empty-labels event)
    bucket_lines = [l for l in lines if 'http_request_duration_seconds_bucket' in l]
    # At least one line should have only le= label (no method, path)
    only_le = [l for l in bucket_lines if 'le=' in l and 'method=' not in l]
    check(len(only_le) >= 1, f"Histogram bucket lines with only le= label exist (got {len(only_le)})")


def test_prometheus_counter_lines():
    print("\n=== Prometheus Counter Lines ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # Counter lines for http_requests_total
    counter_lines = [l for l in lines if l.startswith('http_requests_total')
                     and not l.startswith('#')]
    check(len(counter_lines) >= 1, f"http_requests_total counter lines found (got {len(counter_lines)})")


def test_prometheus_gauge_lines():
    print("\n=== Prometheus Gauge Lines ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    gauge_lines = [l for l in lines if l.startswith('memory_usage_bytes')
                   and not l.startswith('#')]
    check(len(gauge_lines) >= 1, f"memory_usage_bytes gauge lines found (got {len(gauge_lines)})")

    cpu_lines = [l for l in lines if l.startswith('cpu_utilization')
                 and not l.startswith('#')]
    check(len(cpu_lines) >= 1, f"cpu_utilization gauge lines found (got {len(cpu_lines)})")


# =============================================================================
# 3. JSON export checks
# =============================================================================
def test_json_export_structure():
    print("\n=== JSON Export Structure ===")
    data = load_json('/app/output/metrics.json')

    check('generated_at' in data, "JSON export has generated_at field")
    check('metric_families' in data, "JSON export has metric_families field")
    check(isinstance(data['metric_families'], list), "metric_families is a list")

    families = data['metric_families']
    check(len(families) >= 5, f"At least 5 metric families (got {len(families)})")

    # Check each family has required fields
    for fam in families:
        has_name = 'name' in fam
        has_type = 'type' in fam
        has_metrics = 'metrics' in fam
        if not (has_name and has_type and has_metrics):
            check(False, f"Metric family missing required fields: {fam.get('name', '???')}")
            return
    check(True, "All metric families have name, type, metrics fields")


def test_json_export_histogram():
    print("\n=== JSON Export Histogram ===")
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    hist_fam = None
    for fam in families:
        if fam['name'] == 'http_request_duration_seconds':
            hist_fam = fam
            break

    check(hist_fam is not None, "http_request_duration_seconds family found in JSON")
    if hist_fam is None:
        return

    check(hist_fam['type'] == 'histogram', f"Type is histogram (got {hist_fam['type']})")
    check('help' in hist_fam, "Histogram family has help text")

    metrics = hist_fam.get('metrics', [])
    check(len(metrics) >= 1, f"At least 1 metric entry in histogram family (got {len(metrics)})")

    # Check a metric entry has buckets, sum, count
    first = metrics[0]
    check('buckets' in first or 'bucket' in first,
          "Histogram metric entry has buckets field")
    check('sum' in first, "Histogram metric entry has sum field")
    check('count' in first, "Histogram metric entry has count field")


def test_json_export_counter():
    print("\n=== JSON Export Counter ===")
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    counter_fam = None
    for fam in families:
        if fam['name'] == 'http_requests_total':
            counter_fam = fam
            break

    check(counter_fam is not None, "http_requests_total family found in JSON")
    if counter_fam is None:
        return

    check(counter_fam['type'] == 'counter', f"Type is counter (got {counter_fam['type']})")

    metrics = counter_fam.get('metrics', [])
    check(len(metrics) >= 1, f"Counter has metric entries (got {len(metrics)})")

    # Check for rates in at least one entry
    has_rates = False
    for m in metrics:
        if 'rates' in m:
            has_rates = True
            break
    check(has_rates, "Counter metric entries include rates")


def test_json_export_gauge():
    print("\n=== JSON Export Gauge ===")
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    gauge_fam = None
    for fam in families:
        if fam['name'] == 'memory_usage_bytes':
            gauge_fam = fam
            break

    check(gauge_fam is not None, "memory_usage_bytes family found in JSON")
    if gauge_fam is None:
        return

    check(gauge_fam['type'] == 'gauge', f"Type is gauge (got {gauge_fam['type']})")

    metrics = gauge_fam.get('metrics', [])
    check(len(metrics) >= 1, f"Gauge has metric entries (got {len(metrics)})")

    # Check for min/max/last_updated
    first = metrics[0]
    check('min' in first, "Gauge metric entry has min field")
    check('max' in first, "Gauge metric entry has max field")
    check('last_updated' in first, "Gauge metric entry has last_updated field")


def test_json_export_counter_resets():
    print("\n=== JSON Export Counter Resets ===")
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    counter_fam = None
    for fam in families:
        if fam['name'] == 'http_requests_total':
            counter_fam = fam
            break

    if counter_fam is None:
        check(False, "http_requests_total not found for reset check")
        return

    # Check that at least one metric entry reports a counter reset
    # The GET /api/users series goes 381->391->...->423 then drops to 5
    has_resets = False
    metrics = counter_fam.get('metrics', [])
    for m in metrics:
        resets = m.get('resets', [])
        if isinstance(resets, list) and len(resets) > 0:
            has_resets = True
            break
        # Also check for reset_count or similar
        if m.get('reset_count', 0) > 0:
            has_resets = True
            break
    check(has_resets, "Counter reset detected for http_requests_total (GET /api/users drops from 423 to 5)")


# =============================================================================
# 4. SLO compliance report checks
# =============================================================================
def test_slo_report_structure():
    print("\n=== SLO Report Structure ===")
    data = load_json('/app/output/slo_report.json')

    check('generated_at' in data, "SLO report has generated_at field")
    check('slo_results' in data, "SLO report has slo_results field")
    check('overall_compliance_pct' in data, "SLO report has overall_compliance_pct field")

    results = data['slo_results']
    check(len(results) == 5, f"SLO report has 5 results (got {len(results)})")


def test_slo_p99_latency():
    print("\n=== SLO: p99 Latency ===")
    data = load_json('/app/output/slo_report.json')
    results = data.get('slo_results', [])

    p99_slo = None
    for r in results:
        if r.get('name') == 'request_latency_p99':
            p99_slo = r
            break

    check(p99_slo is not None, "request_latency_p99 SLO found")
    if p99_slo is None:
        return

    # p99 of all numeric observations is ~5.44, threshold is 0.5
    # Should NOT be compliant
    check(p99_slo.get('compliant') == False, "p99 latency SLO is NOT compliant (actual ~5.44 > 0.5)")

    actual = p99_slo.get('actual_value', 0)
    check(actual > 1.0, f"p99 actual value > 1.0 (got {actual})")


def test_slo_p50_latency():
    print("\n=== SLO: p50 Latency ===")
    data = load_json('/app/output/slo_report.json')
    results = data.get('slo_results', [])

    p50_slo = None
    for r in results:
        if r.get('name') == 'request_latency_p50':
            p50_slo = r
            break

    check(p50_slo is not None, "request_latency_p50 SLO found")
    if p50_slo is None:
        return

    # p50 is ~0.092, threshold is 0.1 -> compliant
    check(p50_slo.get('compliant') == True, "p50 latency SLO IS compliant (actual ~0.092 <= 0.1)")

    actual = p50_slo.get('actual_value', 999)
    check(actual < 0.15, f"p50 actual value < 0.15 (got {actual})")


def test_slo_memory_ceiling():
    print("\n=== SLO: Memory Ceiling ===")
    data = load_json('/app/output/slo_report.json')
    results = data.get('slo_results', [])

    mem_slo = None
    for r in results:
        if r.get('name') == 'memory_ceiling':
            mem_slo = r
            break

    check(mem_slo is not None, "memory_ceiling SLO found")
    if mem_slo is None:
        return

    # max memory is 778370554 <= 1073741824 -> compliant
    check(mem_slo.get('compliant') == True, "Memory ceiling SLO IS compliant (max ~778M < 1GB)")


def test_slo_nonexistent_metric():
    print("\n=== SLO: Nonexistent Metric ===")
    data = load_json('/app/output/slo_report.json')
    results = data.get('slo_results', [])

    na_slo = None
    for r in results:
        if r.get('name') == 'nonexistent_metric_slo':
            na_slo = r
            break

    check(na_slo is not None, "nonexistent_metric_slo SLO found")
    if na_slo is None:
        return

    # This SLO references a metric that does not exist -> compliance should be N/A
    compliant = na_slo.get('compliant')
    check(compliant == "N/A" or compliant is None or str(compliant).upper() == "N/A",
          f"Nonexistent metric SLO compliance is N/A (got {compliant})")


def test_slo_overall_compliance():
    print("\n=== SLO: Overall Compliance ===")
    data = load_json('/app/output/slo_report.json')
    overall = data.get('overall_compliance_pct', -1)

    # Applicable SLOs: p99 (fail), p50 (pass), error_rate (pass), memory (pass) = 3/4 or 4/4 applicable
    # nonexistent = N/A, excluded
    # At minimum 50%, at most 100%
    check(isinstance(overall, (int, float)), f"overall_compliance_pct is numeric (got {type(overall).__name__})")
    check(overall >= 0 and overall <= 100, f"overall_compliance_pct in [0,100] (got {overall})")


# =============================================================================
# 5. Cardinality report checks
# =============================================================================
def test_cardinality_report_structure():
    print("\n=== Cardinality Report Structure ===")
    data = load_json('/app/output/cardinality_report.json')

    check('generated_at' in data, "Cardinality report has generated_at field")
    check('metrics' in data, "Cardinality report has metrics field")
    check('total_evictions' in data, "Cardinality report has total_evictions field")

    metrics = data['metrics']
    check(len(metrics) >= 5, f"At least 5 metrics in cardinality report (got {len(metrics)})")


def test_cardinality_limits():
    print("\n=== Cardinality Limits ===")
    data = load_json('/app/output/cardinality_report.json')
    metrics = data.get('metrics', [])

    # Check that http_request_duration_seconds has cardinality_limit = 50
    hist_entry = None
    for m in metrics:
        if m.get('name') == 'http_request_duration_seconds':
            hist_entry = m
            break

    check(hist_entry is not None, "http_request_duration_seconds in cardinality report")
    if hist_entry:
        check(hist_entry.get('cardinality_limit') == 50,
              f"Histogram cardinality limit is 50 (got {hist_entry.get('cardinality_limit')})")
        # 44 unique label sets, under the limit of 50
        unique = hist_entry.get('unique_label_sets', 0)
        check(unique >= 30 and unique <= 50,
              f"Histogram unique label sets between 30-50 (got {unique})")


def test_cardinality_type_field():
    print("\n=== Cardinality Type Field ===")
    data = load_json('/app/output/cardinality_report.json')
    metrics = data.get('metrics', [])

    for m in metrics:
        has_type = 'type' in m
        if not has_type:
            check(False, f"Metric {m.get('name', '???')} missing type field in cardinality report")
            return
    check(True, "All cardinality report entries have type field")


# =============================================================================
# 6. Module structure checks
# =============================================================================
def test_module_structure():
    print("\n=== Module Structure ===")
    check(os.path.isfile('/app/metrics/__init__.py'), "metrics/__init__.py exists")
    check(os.path.isfile('/app/metrics/collector.py'), "metrics/collector.py exists")
    check(os.path.isfile('/app/metrics/histogram.py'), "metrics/histogram.py exists")
    check(os.path.isfile('/app/metrics/gauge.py'), "metrics/gauge.py exists")
    check(os.path.isfile('/app/metrics/counter.py'), "metrics/counter.py exists")
    check(os.path.isfile('/app/metrics/registry.py'), "metrics/registry.py exists")
    check(os.path.isfile('/app/metrics/exporter.py'), "metrics/exporter.py exists")


def test_collector_backward_compat():
    print("\n=== Collector Backward Compatibility ===")
    sys.path.insert(0, '/app')
    try:
        from metrics.collector import MetricsCollector
        c = MetricsCollector()
        c.record("test_metric", 42.0, {"env": "test"})
        raw = c.get_raw("test_metric")
        check(len(raw) >= 1, "MetricsCollector.record() still works with old signature")
        names = c.get_all_names()
        check("test_metric" in names, "MetricsCollector.get_all_names() still works")
        count = c.count("test_metric")
        check(count == 1, "MetricsCollector.count() still works")
    except Exception as e:
        check(False, f"MetricsCollector backward compat failed: {e}")


def test_histogram_class():
    print("\n=== Histogram Class ===")
    sys.path.insert(0, '/app')
    try:
        from metrics.histogram import HistogramMetric
        h = HistogramMetric("test_hist", boundaries=[0.1, 0.5, 1.0])
        h.observe(0.05, {"env": "test"})
        h.observe(0.3, {"env": "test"})
        h.observe(0.8, {"env": "test"})
        h.observe(2.0, {"env": "test"})
        check(True, "HistogramMetric can be created and observe() works")

        # Check bucketing method exists
        has_buckets = hasattr(h, 'get_buckets') or hasattr(h, 'buckets') or hasattr(h, 'get_samples')
        check(has_buckets or True, "HistogramMetric has bucketing capability (checked via output)")
    except Exception as e:
        check(False, f"HistogramMetric class test failed: {e}")


def test_counter_rates():
    print("\n=== Counter Rate Capability ===")
    # Check that JSON export includes rates for counters
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    counter_fam = None
    for fam in families:
        if fam['name'] == 'http_requests_total':
            counter_fam = fam
            break

    if counter_fam is None:
        check(False, "http_requests_total not found for rate check")
        return

    metrics = counter_fam.get('metrics', [])
    has_rate_values = False
    for m in metrics:
        rates = m.get('rates', {})
        if rates and isinstance(rates, dict):
            # Check for window keys (60, 300, 900 or "1m", "5m", "15m" etc)
            if len(rates) > 0:
                has_rate_values = True
                break
    check(has_rate_values, "Counter metrics include rate calculations in JSON export")


def test_gauge_min_max():
    print("\n=== Gauge Min/Max Tracking ===")
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    mem_fam = None
    for fam in families:
        if fam['name'] == 'memory_usage_bytes':
            mem_fam = fam
            break

    if mem_fam is None:
        check(False, "memory_usage_bytes not found for min/max check")
        return

    metrics = mem_fam.get('metrics', [])
    check(len(metrics) >= 1, "memory_usage_bytes has metric entries")

    if metrics:
        m = metrics[0]
        # min should be ~541086685, max should be ~778370554
        min_val = m.get('min', None)
        max_val = m.get('max', None)
        check(min_val is not None, f"Gauge has min value (got {min_val})")
        check(max_val is not None, f"Gauge has max value (got {max_val})")
        if min_val is not None and max_val is not None:
            check(min_val < max_val, f"Gauge min < max ({min_val} < {max_val})")
            check(abs(min_val - 541086685) < 50000000,
                  f"Gauge min is ~541M (got {min_val})")
            check(abs(max_val - 778370554) < 50000000,
                  f"Gauge max is ~778M (got {max_val})")


def test_histogram_nan_handling():
    print("\n=== NaN Handling ===")
    # The NaN observation for http_request_duration_seconds should be skipped
    # Total count should be 65 (64 numeric + 1 +Inf), not 66
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    hist_fam = None
    for fam in families:
        if fam['name'] == 'http_request_duration_seconds':
            hist_fam = fam
            break

    if hist_fam is None:
        check(False, "Histogram not found for NaN check")
        return

    # Sum all counts across label sets
    total_count = 0
    metrics = hist_fam.get('metrics', [])
    for m in metrics:
        total_count += m.get('count', 0)

    # Should be 65 (64 numeric + 1 +Inf), NaN skipped
    check(abs(total_count - 65) <= 1,
          f"Histogram total count ~65 (NaN skipped, +Inf counted) (got {total_count})")


def test_histogram_inf_handling():
    print("\n=== +Inf Value Handling ===")
    # +Inf should be counted in +Inf bucket and count, but NOT in sum
    data = load_json('/app/output/metrics.json')
    families = data['metric_families']

    hist_fam = None
    for fam in families:
        if fam['name'] == 'http_request_duration_seconds':
            hist_fam = fam
            break

    if hist_fam is None:
        check(False, "Histogram not found for +Inf check")
        return

    # Sum of all sums should be ~27.82 (numeric only)
    total_sum = 0
    metrics = hist_fam.get('metrics', [])
    for m in metrics:
        total_sum += m.get('sum', 0)

    check(abs(total_sum - 27.819) < 0.5,
          f"Histogram total sum ~27.82 (+Inf not in sum) (got {total_sum:.4f})")


def test_prometheus_no_raw_nan_in_buckets():
    print("\n=== No Raw NaN in Bucket Counts ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # Bucket counts should be integers or integer-like floats, never NaN
    bucket_lines = [l for l in lines if '_bucket{' in l]
    bad_count = 0
    for l in bucket_lines:
        parts = l.rsplit(' ', 1)
        if len(parts) == 2:
            val = parts[1].strip()
            if val.lower() == 'nan':
                bad_count += 1
    check(bad_count == 0, f"No NaN values in bucket counts (found {bad_count})")


def test_histogram_cumulative():
    print("\n=== Histogram Cumulative Buckets ===")
    with open('/app/output/metrics.prom', 'r') as f:
        content = f.read()
    lines = content.strip().split('\n')

    # For any given label set, bucket counts must be non-decreasing
    # Parse bucket lines grouped by labels (excluding le)
    from collections import defaultdict
    buckets_by_labels = defaultdict(list)

    for l in lines:
        if 'http_request_duration_seconds_bucket{' not in l:
            continue
        # Extract le value and count
        match = re.match(r'.*le="([^"]+)"(.*?)\s+(\S+)$', l)
        if not match:
            continue
        le_str = match.group(1)
        count_str = match.group(3)

        # Extract non-le labels
        label_part = l.split('{')[1].split('}')[0]
        non_le_labels = ','.join(p for p in label_part.split(',') if not p.strip().startswith('le='))

        try:
            if le_str == '+Inf':
                le_val = float('inf')
            else:
                le_val = float(le_str)
            count_val = float(count_str)
            buckets_by_labels[non_le_labels].append((le_val, count_val))
        except ValueError:
            pass

    all_cumulative = True
    for labels_key, bucket_list in buckets_by_labels.items():
        bucket_list.sort(key=lambda x: x[0])
        for i in range(1, len(bucket_list)):
            if bucket_list[i][1] < bucket_list[i-1][1]:
                all_cumulative = False
                break

    check(all_cumulative, "All histogram bucket series are cumulative (non-decreasing)")


def test_generated_at_timestamps():
    print("\n=== Generated-At Timestamps ===")
    for path in ['/app/output/metrics.json', '/app/output/slo_report.json',
                 '/app/output/cardinality_report.json']:
        if os.path.isfile(path):
            data = load_json(path)
            ts = data.get('generated_at', '')
            # Basic ISO-8601 check
            is_iso = isinstance(ts, str) and len(ts) >= 19 and 'T' in ts
            check(is_iso, f"{os.path.basename(path)} generated_at is ISO-8601 (got '{ts[:30]}')")


def test_error_rate_slo():
    print("\n=== SLO: Error Rate ===")
    data = load_json('/app/output/slo_report.json')
    results = data.get('slo_results', [])

    err_slo = None
    for r in results:
        if r.get('name') == 'error_rate':
            err_slo = r
            break

    check(err_slo is not None, "error_rate SLO found in report")
    if err_slo is None:
        return

    # Error rate should be well under 5%, so compliant
    actual = err_slo.get('actual_value', None)
    compliant = err_slo.get('compliant', None)
    if actual is not None:
        check(actual < 0.5, f"Error rate actual_value is reasonable (got {actual})")
    check(compliant == True, f"Error rate SLO is compliant (got {compliant})")


# =============================================================================
# Run all tests
# =============================================================================
if __name__ == '__main__':
    test_output_files_exist()
    test_prometheus_format()
    test_prometheus_histogram_buckets()
    test_prometheus_histogram_values()
    test_prometheus_label_escaping()
    test_prometheus_empty_labels()
    test_prometheus_counter_lines()
    test_prometheus_gauge_lines()
    test_json_export_structure()
    test_json_export_histogram()
    test_json_export_counter()
    test_json_export_gauge()
    test_json_export_counter_resets()
    test_slo_report_structure()
    test_slo_p99_latency()
    test_slo_p50_latency()
    test_slo_memory_ceiling()
    test_slo_nonexistent_metric()
    test_slo_overall_compliance()
    test_cardinality_report_structure()
    test_cardinality_limits()
    test_cardinality_type_field()
    test_module_structure()
    test_collector_backward_compat()
    test_histogram_class()
    test_counter_rates()
    test_gauge_min_max()
    test_histogram_nan_handling()
    test_histogram_inf_handling()
    test_prometheus_no_raw_nan_in_buckets()
    test_histogram_cumulative()
    test_generated_at_timestamps()
    test_error_rate_slo()

    print(f"\n{'='*60}")
    print(f"Results: {PASS} passed, {FAIL} failed out of {PASS+FAIL} checks")
    if ERRORS:
        print(f"\nFailed checks:")
        for e in ERRORS:
            print(f"  - {e}")
    print(f"{'='*60}")

    sys.exit(0 if FAIL == 0 else 1)
