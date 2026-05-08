# ML Evaluation Report Engine - Specification v7

## Changes from v6

1. **Correction -- Regression analysis metric ordering in Markdown:** In v3-v6, the regression analysis table in the compare command's Markdown output listed metrics in alphabetical order (using `sort.Strings`). This was an oversight. Starting in v7, the regression analysis table lists metrics in the **standard metric order** for the task type (the same order used in the evaluate output). For example, for regression tasks: `mse`, `rmse`, `mae`, `r_squared`, `smape`. For binary classification: `accuracy`, `precision`, `recall`, `f1`, `auc_roc`, `log_loss`. Only metrics that appear in the regression analysis are listed, but they follow the standard order rather than alphabetical. This change only affects Markdown output; JSON output uses object keys where order is not significant.

2. **Extension -- `--json` flag for `summary` command:** A new `--json` flag has been added to the `summary` command. When `--json` is present, the command outputs a JSON object to stdout instead of the text summary line. The JSON structure includes model information, split count, and primary metric values (averaged across splits, rounded to 4 decimal places). When `--json` is not present, behavior is unchanged (text line to stdout).

---

## 1. Overview

`mlreport` is a command-line tool that processes raw ML model evaluation data, computes
classification and regression metrics, generates structured reports, and detects
performance regressions between model versions.

All computation rules, input/output schemas, and CLI semantics are defined in this
document. The engine must support three task types: **binary classification**,
**multiclass classification**, and **regression**.

---

## 2. Data Model

### 2.1 Evaluation Manifest

An evaluation manifest is a JSON file with the following structure:

```json
{
  "model": {
    "name": "<string>",
    "version": "<string>",
    "task_type": "<binary_classification | multiclass_classification | regression>"
  },
  "evaluations": [
    {
      "split": "<string>",
      "dataset": "<string>",
      "predictions": [
        {
          "id": "<string>",
          "actual": "<label_string_or_number>",
          "predicted": "<label_string_or_number>",
          "probabilities": { "<class_label>": <float>, ... }
        }
      ]
    }
  ]
}
```

Field semantics:

- `model.name`: Model identifier (alphanumeric + hyphens).
- `model.version`: Semantic version string.
- `model.task_type`: One of `binary_classification`, `multiclass_classification`, `regression`.
- `evaluations`: Array of evaluation runs, one per dataset split.
- `evaluations[].split`: Split name (e.g., `"test"`, `"validation"`).
- `evaluations[].dataset`: Dataset identifier.
- `evaluations[].predictions`: Array of individual predictions.
- `predictions[].id`: Unique sample identifier within the split.
- `predictions[].actual`: Ground truth label (string for classification, number for regression).
- `predictions[].predicted`: Model prediction (string for classification, number for regression).
- `predictions[].probabilities`: Class probability distribution (classification only). Keys are class labels, values are floats in [0,1] summing to ~1.0. Must be present for all classification predictions.

**Validation rules:**
- All required fields must be present.
- `task_type` must be one of the three valid values.
- For classification: `actual` and `predicted` must be strings; `probabilities` must be present.
- For regression: `actual` and `predicted` must be numbers; `probabilities` must be absent or null.
- Each split must have at least one prediction.
- Prediction IDs must be unique within a split.

### 2.2 Regression Configuration

Used with the `compare` command to define regression thresholds and rules:

```json
{
  "thresholds": {
    "<metric_name>": {
      "max_delta": <float>,
      "max_relative_delta": <float>,
      "severity": "<critical | warning | info>"
    }
  },
  "rules": {
    "max_critical_regressions": <int>,
    "max_warning_regressions": <int>
  }
}
```

Field semantics:

- `thresholds.<metric>`: Defines the acceptable change for a specific metric.
- `max_delta`: Maximum acceptable absolute change in the regression direction. This is always a non-negative number representing how much worse the metric can get. For higher-is-better metrics: the metric regresses if `baseline - candidate > max_delta`. For lower-is-better metrics: the metric regresses if `candidate - baseline > max_delta`.
- `max_relative_delta`: Maximum acceptable relative change in the regression direction as a non-negative fraction. For higher-is-better: `(baseline - candidate) / |baseline| > max_relative_delta`. For lower-is-better: `(candidate - baseline) / |baseline| > max_relative_delta`. When `|baseline| < 1e-10`, the relative check is skipped.
- `severity`: How critical this metric is.
- A metric is considered **regressed** if its actual change violates **either** the absolute **or** relative threshold (whichever is stricter).
- `rules.max_critical_regressions`: Maximum number of critical-severity metrics that can regress. Exceeding this count -> overall FAIL.
- `rules.max_warning_regressions`: Maximum number of warning-severity metrics that can regress. Exceeding this count -> overall FAIL.
- Info-severity regressions are reported but never cause overall FAIL.
- If a metric appears in evaluation results but not in `thresholds`, it is ignored for regression purposes.
- If a metric appears in `thresholds` but not in evaluation results, it is ignored.

**Backward compatibility for config files:** If a threshold entry uses the old field names `min_absolute_delta` and `min_relative_delta` (from v2), they should be treated as follows: `max_delta = -min_absolute_delta` and `max_relative_delta = -min_relative_delta`. The tool must accept both old and new field names. If both old and new field names are present for the same threshold, the new names (`max_delta`, `max_relative_delta`) take precedence.

### 2.3 Metric Direction Classification

Metrics are classified by direction:

| Direction | Metrics |
|-----------|---------|
| Higher-is-better | `accuracy`, `precision`, `recall`, `f1`, `auc_roc`, `r_squared`, `precision_micro`, `recall_micro`, `f1_micro`, `precision_macro`, `recall_macro`, `f1_macro`, `precision_weighted`, `recall_weighted`, `f1_weighted` |
| Lower-is-better | `mse`, `rmse`, `mae`, `log_loss`, `smape` |

### 2.4 Per-Metric Regression Evaluation

For each split in both baseline and candidate manifests:

1. Compute all metrics for both baseline and candidate on that split.
2. For each metric defined in `thresholds`:
   a. Determine the metric's direction (Section 2.3).
   b. For **higher-is-better** metrics:
      - `regression_delta = baseline_value - candidate_value` (positive means candidate is worse)
      - The metric is regressed if `regression_delta > max_delta` OR `regression_delta / |baseline_value| > max_relative_delta` (when `|baseline_value| > 1e-10`).
   c. For **lower-is-better** metrics:
      - `regression_delta = candidate_value - baseline_value` (positive means candidate is worse)
      - The metric is regressed if `regression_delta > max_delta` OR `regression_delta / |baseline_value| > max_relative_delta` (when `|baseline_value| > 1e-10`).
3. A metric is counted toward the severity bucket if it regresses on **any** split.
4. Each metric counts at most once toward its severity bucket regardless of how many splits it regresses on.

**When `--split` is used with compare:** Only the specified splits are checked for regression. Splits not in the `--split` list are ignored for regression detection purposes.

**Comparison report deltas:** In the performance delta table and JSON output, the `absolute_delta` field is always `candidate - baseline` (unchanged from v2). The `relative_delta` is `(candidate - baseline) / |baseline|` (unchanged from v2). The direction awareness only affects the *regression detection logic*, not the delta display.

---

## 3. Metric Computation

### 3.1 Binary Classification

**Positive class convention:** The positive class is the class label that comes **last** in case-insensitive lexicographic order. For example, between `"negative"` and `"positive"`, `"positive"` is the positive class. Between `"benign"` and `"malignant"`, `"malignant"` is positive.

**Confusion matrix** from raw predictions using the `predicted` field:
- TP: `actual == positive_class AND predicted == positive_class`
- FP: `actual == negative_class AND predicted == positive_class`
- FN: `actual == positive_class AND predicted == negative_class`
- TN: `actual == negative_class AND predicted == negative_class`

**Metrics** (all rounded to 6 decimal places in output):

| Metric | Formula | Division-by-zero handling |
|--------|---------|--------------------------|
| `accuracy` | `(TP + TN) / (TP + TN + FP + FN)` | Return 0.0 if denominator is 0 |
| `precision` | `TP / (TP + FP)` | Return 0.0 if denominator is 0 |
| `recall` | `TP / (TP + FN)` | Return 0.0 if denominator is 0 |
| `f1` | `2 * precision * recall / (precision + recall)` | Return 0.0 if denominator is 0 |
| `auc_roc` | Trapezoidal AUC over ROC curve (see below) | Requires at least one positive and one negative sample; return 0.0 otherwise |
| `log_loss` | `-1/N * sum(y*ln(p) + (1-y)*ln(1-p))` | Clip probabilities to `[1e-15, 1-1e-15]` before log |

**AUC-ROC computation:**

1. Let `p_i` be the probability of the positive class for sample `i`.
2. Sort all samples by `p_i` in **descending** order. Break ties by placing actual-positive samples before actual-negative samples (this ensures a consistent curve).
3. Walk through sorted samples, tracking cumulative TP and FP counts.
4. At each sample, compute `TPR = cumulative_TP / total_positives` and `FPR = cumulative_FP / total_negatives`.
5. Compute AUC using the trapezoidal rule: `AUC = sum over consecutive points: (FPR_{i+1} - FPR_i) * (TPR_{i+1} + TPR_i) / 2`.
6. Include the origin point `(0, 0)` at the start.

### 3.2 Multiclass Classification

**Class list:** Collect all unique class labels from `actual` values, sorted in case-insensitive lexicographic order.

**Per-class metrics (one-vs-rest):**
For each class `c`:
- TP_c: `actual == c AND predicted == c`
- FP_c: `actual != c AND predicted == c`
- FN_c: `actual == c AND predicted != c`
- TN_c: `actual != c AND predicted != c`
- Precision_c, Recall_c, F1_c computed as in binary.

**Aggregate metrics:**

| Aggregate | Definition |
|-----------|------------|
| `accuracy` | Total correct predictions / total predictions |
| `precision_micro` | `sum(TP_c) / sum(TP_c + FP_c)` over all classes |
| `recall_micro` | `sum(TP_c) / sum(TP_c + FN_c)` over all classes |
| `f1_micro` | `2 * precision_micro * recall_micro / (precision_micro + recall_micro)` |
| `precision_macro` | Arithmetic mean of per-class precisions |
| `recall_macro` | Arithmetic mean of per-class recalls |
| `f1_macro` | Arithmetic mean of per-class F1 scores |
| `precision_weighted` | Weighted mean of per-class precisions, weighted by class support |
| `recall_weighted` | Weighted mean of per-class recalls, weighted by class support |
| `f1_weighted` | Weighted mean of per-class F1 scores, weighted by class support |

Where **support** for class `c` is the count of samples where `actual == c`.

Division-by-zero: return 0.0 for any metric where the denominator is 0.

### 3.3 Regression Metrics

All metrics computed from arrays of `actual` and `predicted` numeric values:

| Metric | Formula | Notes |
|--------|---------|-------|
| `mse` | `mean((actual_i - predicted_i)^2)` | |
| `rmse` | `sqrt(mse)` | |
| `mae` | `mean(|actual_i - predicted_i|)` | |
| `r_squared` | `1 - SS_res / SS_tot` | `SS_res = sum((actual - predicted)^2)`, `SS_tot = sum((actual - mean(actual))^2)`. Return 0.0 if `SS_tot == 0`. |
| `smape` | `mean(2 * |actual_i - predicted_i| / (|actual_i| + |predicted_i|)) * 100` | Skip samples where `|actual_i| + |predicted_i| < 1e-10`. Return 0.0 if no valid samples. |

### 3.4 Bootstrap Confidence Intervals

Bootstrap confidence intervals provide uncertainty estimates for computed metrics. They are computed using the **percentile bootstrap** method.

**Algorithm:**

1. Let `N` be the number of predictions in a split and `B` be the number of bootstrap iterations (`--bootstrap` flag).
2. Create a single PRNG instance seeded with `--seed` (default 42) using `math/rand`. This single PRNG is shared across all metrics and all splits -- it is **not** reseeded per metric or per split.
3. For each bootstrap iteration `b` in `[0, B)`:
   a. Resample `N` predictions **with replacement** from the split's prediction array using the shared PRNG.
   b. Compute all applicable metrics on the resampled set.
4. For each metric, collect the `B` bootstrap values and sort them in ascending order.
5. Compute the lower and upper percentile indices:
   - `lower_index = floor((1 - confidence) / 2 * B)`
   - `upper_index = floor((1 + confidence) / 2 * B) - 1`
   - Clamp both indices to `[0, B-1]`.
6. The confidence interval is `[sorted_values[lower_index], sorted_values[upper_index]]`.

**Applicable metrics for CI computation:**

| Task Type | Metrics with CI |
|-----------|----------------|
| `binary_classification` | `accuracy`, `precision`, `recall`, `f1`, `auc_roc` |
| `multiclass_classification` | `accuracy`, `f1_macro`, `f1_weighted` |
| `regression` | `mse`, `rmse`, `mae`, `r_squared`, `smape` |

Note: `log_loss` does **not** get confidence intervals. Micro and per-class metrics do not get confidence intervals.

**When `--bootstrap 0`:** Skip CI computation entirely. The `confidence_intervals` field must be omitted from the JSON output (not present as null or empty object).

---

## 4. Report Format

### 4.1 Evaluate Command Output

**Markdown report** (`report.md`):

```
# Evaluation Report: <model_name> v<version>

Task type: <task_type>

## Summary

| Metric | <split_1> | <split_2> | ... |
|--------|-----------|-----------|-----|
| <metric> | <value> [<lower>, <upper>] | ... |

(Metrics listed in the order defined for the task type. Values rounded to 6 decimal places. When bootstrap CIs are available for a metric, the value is shown as `<value> [<lower>, <upper>]` where lower and upper are the CI bounds rounded to 6 decimal places. When CIs are not available or bootstrap is disabled, only the value is shown.)

## Split: <split_name>

### Dataset
<dataset_name>

### Metrics

| Metric | Value |
|--------|-------|
| <metric> | <value> |

### Confusion Matrix

(Classification only. Rows are actual, columns are predicted. Classes in lexicographic order.)

|  | Predicted: <class_1> | Predicted: <class_2> | ... |
|--|---------------------|---------------------|-----|
| Actual: <class_1> | <count> | <count> | ... |
| Actual: <class_2> | <count> | <count> | ... |

### Per-Class Metrics

(Multiclass only.)

| Class | Precision | Recall | F1 | Support |
|-------|-----------|--------|----|---------|
| <class> | <value> | <value> | <value> | <count> |

### Confidence Intervals

(Only present when bootstrap is enabled, i.e., --bootstrap > 0. One row per metric that has CI.)

| Metric | Lower | Upper |
|--------|-------|-------|
| <metric> | <lower> | <upper> |

(Repeat "## Split: ..." section for each split, in the order they appear in the manifest. When --split is used, only the selected splits appear.)
```

**JSON report** (`report.json`):

```json
{
  "model": {
    "name": "<string>",
    "version": "<string>",
    "task_type": "<string>"
  },
  "splits": {
    "<split_name>": {
      "dataset": "<string>",
      "metrics": {
        "<metric_name>": <float>
      },
      "confusion_matrix": {
        "classes": ["<class_1>", "<class_2>", ...],
        "matrix": [[<int>, ...], ...]
      },
      "per_class_metrics": {
        "<class>": {
          "precision": <float>,
          "recall": <float>,
          "f1": <float>,
          "support": <int>
        }
      },
      "confidence_intervals": {
        "<metric_name>": {
          "lower": <float>,
          "upper": <float>
        }
      }
    }
  }
}
```

Fields that don't apply to the task type (e.g., `confusion_matrix` for regression, `per_class_metrics` for binary) are omitted from the JSON output entirely (not set to null or empty).

The `confidence_intervals` field is omitted entirely when `--bootstrap 0` is used or when `--bootstrap` is not specified (since the default is 0). When bootstrap is enabled with `--bootstrap N` (N > 0), it contains an entry for each metric that has CI computation (see Section 3.4). Each entry has `lower` and `upper` fields rounded to 6 decimal places.

### 4.2 Compare Command Output

**Markdown report** (`comparison.md`):

```
# Model Comparison Report

Baseline: <name> v<version>
Candidate: <name> v<version>
Task type: <task_type>

## Performance Delta

| Metric | Split | Baseline | Candidate | Delta | Relative Delta |
|--------|-------|----------|-----------|-------|----------------|
| <metric> | <split> | <value> | <value> | <delta> | <rel_delta>% |

(One row per (metric, split) pair. Metrics in standard order, then splits in manifest order. Delta = candidate - baseline. Relative delta = (candidate - baseline) / |baseline| * 100, show "N/A" if baseline is near zero. When --split is used, only the selected splits appear.)

## Regression Analysis

| Metric | Severity | Direction | Regressed Splits | Verdict |
|--------|----------|-----------|-----------------|---------|
| <metric> | <severity> | <higher-is-better | lower-is-better> | <split_1>, <split_2>, ... | PASS / REGRESSED |

(Only metrics defined in the regression config that are not excluded by `--exclude-metric`. Metrics are listed in the standard metric order for the task type (not alphabetical). Direction column shows the metric's direction classification. If a metric did not regress on any split, verdict is PASS. When --split is used, only the specified splits are checked for regression.)

## Overall Verdict

Result: PASS / FAIL
Critical regressions: <count> / <max_allowed>
Warning regressions: <count> / <max_allowed>
```

**JSON report** (`comparison.json`):

```json
{
  "baseline": { "name": "<string>", "version": "<string>" },
  "candidate": { "name": "<string>", "version": "<string>" },
  "task_type": "<string>",
  "deltas": {
    "<split>": {
      "<metric>": {
        "baseline": <float>,
        "candidate": <float>,
        "absolute_delta": <float>,
        "relative_delta": <float_or_null>
      }
    }
  },
  "regression_analysis": {
    "<metric>": {
      "severity": "<string>",
      "direction": "<higher-is-better | lower-is-better>",
      "regressed_splits": ["<split>", ...],
      "verdict": "PASS" | "REGRESSED"
    }
  },
  "overall": {
    "verdict": "PASS" | "FAIL",
    "critical_regressions": <int>,
    "max_critical_regressions": <int>,
    "warning_regressions": <int>,
    "max_warning_regressions": <int>
  }
}
```

Note: Metrics excluded by `--exclude-metric` still appear in the `deltas` section but do not appear in the `regression_analysis` section. When `--split` is used, only the specified splits appear in the `deltas` section.

### 4.3 Summary Command Output

The `summary` command reads a previously generated `report.json` file and outputs a concise summary to stdout.

**Text output format (default, when `--json` is not present):**

```
<model_name> v<version> (<task_type>) — <split_count> split(s): <primary_metric_name>=<value>[, <primary_metric_name>=<value>]
```

**JSON output format (when `--json` is present):**

```json
{
  "model": {
    "name": "<string>",
    "version": "<string>",
    "task_type": "<string>"
  },
  "split_count": <int>,
  "primary_metrics": {
    "<metric_name>": <float_4dp>,
    ...
  }
}
```

Primary metric values in the JSON output are rounded to 4 decimal places (same precision as the text output).

**Primary metrics** per task type (shown in order):

| Task Type | Primary Metrics |
|-----------|----------------|
| `binary_classification` | `accuracy`, `f1`, `auc_roc` |
| `multiclass_classification` | `accuracy`, `f1_macro` |
| `regression` | `rmse`, `mae`, `r_squared` |

For each primary metric, the value shown is the **average across all splits**, rounded to 4 decimal places. If there is only one split, the value is simply that split's value (still rounded to 4 decimal places).

**Example text outputs:**

```
fraud-detector v1.0.0 (binary_classification) — 1 split(s): accuracy=0.7000, f1=0.6667, auc_roc=0.9200
price-model v2.0.0 (regression) — 2 split(s): rmse=12.6491, mae=10.0000, r_squared=0.9500
```

**Example JSON output:**

```json
{
  "model": {
    "name": "fraud-detector",
    "version": "1.0.0",
    "task_type": "binary_classification"
  },
  "split_count": 1,
  "primary_metrics": {
    "accuracy": 0.7,
    "f1": 0.6667,
    "auc_roc": 0.92
  }
}
```

---

## 5. CLI Interface

### 5.1 Evaluate Command

```
mlreport evaluate --manifest <path> --output-dir <path> [--format md|json|both] [--bootstrap <n>] [--confidence <level>] [--seed <int>] [--split <splits>]
```

- `--manifest` (required): Path to evaluation manifest JSON file.
- `--output-dir` (required): Directory for output files. Created if it does not exist.
- `--format` (optional, default `both`): Output format. `md` for Markdown only, `json` for JSON only, `both` for both.
- `--bootstrap` (optional, default `0`): Number of bootstrap resampling iterations for confidence interval computation. Set to any value greater than `0` to enable CI computation. Default is `0` (CI disabled).
- `--confidence` (optional, default `0.95`): Confidence level for bootstrap intervals. Must be in `(0, 1)`.
- `--seed` (optional, default `42`): Random seed for the bootstrap PRNG.
- `--split` (optional): Comma-separated list of split names to include in the evaluation. Only these splits will be processed and appear in the output. If omitted, all splits in the manifest are processed. If a specified split does not exist in the manifest, exit with code 2 and an error message.

**Output files:**
- `<output-dir>/report.md` (when format is `md` or `both`)
- `<output-dir>/report.json` (when format is `json` or `both`)

**Exit codes:**
- `0`: Success.
- `2`: Error (invalid arguments, missing or malformed files, validation failure).

### 5.2 Compare Command

```
mlreport compare --baseline <path> --candidate <path> --config <path> --output-dir <path> [--format md|json|both] [--exclude-metric <metrics>] [--split <splits>]
```

- `--baseline` (required): Path to baseline evaluation manifest.
- `--candidate` (required): Path to candidate evaluation manifest.
- `--config` (required): Path to regression configuration JSON file.
- `--output-dir` (required): Directory for output files. Created if it does not exist.
- `--format` (optional, default `both`): Output format.
- `--exclude-metric` (optional): Comma-separated list of metric names to exclude from regression analysis. Excluded metrics are still computed and shown in the performance delta table, but they are not checked for regression and do not appear in the regression analysis table or JSON output. If a metric listed here does not exist in the evaluation results or regression config, it is silently ignored.
- `--split` (optional): Comma-separated list of split names to compare. When specified, only these splits are compared between baseline and candidate. The validation is relaxed: only the specified splits need to exist in both manifests. Other splits can differ between baseline and candidate. When omitted, all splits must match exactly between baseline and candidate (existing behavior). If a specified split does not exist in either baseline or candidate, exit with code 2 and an error message.

**Validation:**
- Baseline and candidate must have the same `task_type`.
- When `--split` is NOT specified: Baseline and candidate must have the same set of split names. If validation fails, exit with code 2 and print an error message to stderr.
- When `--split` IS specified: Only the specified splits need to exist in both baseline and candidate. Other splits are ignored for validation purposes.

**Output files:**
- `<output-dir>/comparison.md` (when format is `md` or `both`)
- `<output-dir>/comparison.json` (when format is `json` or `both`)

**Exit codes:**
- `0`: No regression detected (overall PASS).
- `1`: Regression detected (overall FAIL).
- `2`: Error.

### 5.3 Summary Command

```
mlreport summary --report <path> [--json]
```

- `--report` (required): Path to a previously generated `report.json` file (from the `evaluate` command).
- `--json` (optional): When present, output a JSON object to stdout instead of the text summary line. See Section 4.3 for the JSON structure.

**Output:**
- Without `--json`: Prints a single summary line to stdout (see Section 4.3).
- With `--json`: Prints a JSON object to stdout (see Section 4.3).

**Exit codes:**
- `0`: Success.
- `2`: Error (invalid arguments, missing or malformed file).

### 5.4 Error Output

All error messages are printed to stderr. On error, no output files are created.
Error messages should be descriptive and include the file path and the nature of the problem.

---

## 6. Numeric Formatting

- All metric values in reports are rounded to **6 decimal places**.
- Confidence interval bounds are rounded to **6 decimal places**.
- Summary command metric values are rounded to **4 decimal places** (both text and JSON output).
- Relative deltas in comparison reports are shown as percentages rounded to **2 decimal places**.
- Confusion matrix counts are integers (no decimal places).
- Support counts are integers.
