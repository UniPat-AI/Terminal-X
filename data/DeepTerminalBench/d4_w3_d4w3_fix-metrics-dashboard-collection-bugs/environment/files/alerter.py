"""Alert evaluator: checks metric data against alert rules."""

from typing import Dict, List, Any, Optional
import time


class Alert:
    """Represents a triggered alert."""

    def __init__(self, rule_name: str, metric_name: str, severity: str,
                 message: str, value: float, threshold: float):
        self.rule_name = rule_name
        self.metric_name = metric_name
        self.severity = severity
        self.message = message
        self.value = value
        self.threshold = threshold

    def to_dict(self) -> dict:
        return {
            "rule_name": self.rule_name,
            "metric_name": self.metric_name,
            "severity": self.severity,
            "message": self.message,
            "value": self.value,
            "threshold": self.threshold
        }


class AlertEvaluator:
    """Evaluates alert rules against aggregated metric data."""

    def __init__(self):
        # BUG 7: last_seen initialized to 0 (epoch). On first check,
        # current_time - 0 is always > threshold, so all metrics
        # appear absent on first evaluation.
        self._last_seen: Dict[str, float] = {}
        self._default_last_seen = 0

    def evaluate_rules(self, rules: List[dict], aggregated: Dict[str, Dict],
                       current_time: Optional[float] = None) -> List[Alert]:
        """Evaluate a list of alert rules against aggregated metrics.

        Args:
            rules: List of rule dicts with keys:
                   name, metric, type (threshold|rate_change|absent),
                   operator (<, >, <=, >=), value, severity, for_seconds
            aggregated: Dict mapping metric_name -> aggregate stats dict
            current_time: Current timestamp (defaults to time.time())

        Returns:
            List of triggered Alert objects
        """
        if current_time is None:
            current_time = time.time()

        alerts = []
        for rule in rules:
            rule_type = rule.get("type", "threshold")
            metric = rule["metric"]

            if rule_type == "threshold":
                alert = self._check_threshold(rule, aggregated, metric)
            elif rule_type == "rate_change":
                alert = self._check_rate_change(rule, aggregated, metric)
            elif rule_type == "absent":
                alert = self._check_absent(rule, aggregated, metric, current_time)
            else:
                continue

            if alert:
                alerts.append(alert)

        return alerts

    def _check_threshold(self, rule: dict, aggregated: Dict,
                         metric: str) -> Optional[Alert]:
        """Check if a metric value crosses a threshold."""
        stats = aggregated.get(metric)
        if not stats:
            return None

        stat_key = rule.get("stat", "avg")
        actual = stats.get(stat_key, 0.0)
        threshold = rule["value"]
        op = rule.get("operator", ">")

        triggered = False
        if op == ">" and actual > threshold:
            triggered = True
        elif op == ">=" and actual >= threshold:
            triggered = True
        elif op == "<" and actual < threshold:
            triggered = True
        elif op == "<=" and actual <= threshold:
            triggered = True

        if triggered:
            return Alert(
                rule_name=rule["name"],
                metric_name=metric,
                severity=rule.get("severity", "warning"),
                message=f"{metric} {stat_key}={actual:.2f} {op} {threshold}",
                value=actual,
                threshold=threshold
            )
        return None

    def _check_rate_change(self, rule: dict, aggregated: Dict,
                           metric: str) -> Optional[Alert]:
        """Check if rate of change exceeds threshold."""
        stats = aggregated.get(metric)
        if not stats:
            return None

        rate = stats.get("rate", 0.0)
        threshold = rule["value"]
        op = rule.get("operator", ">")

        triggered = False
        if op == ">" and rate > threshold:
            triggered = True
        elif op == "<" and rate < threshold:
            triggered = True

        if triggered:
            return Alert(
                rule_name=rule["name"],
                metric_name=metric,
                severity=rule.get("severity", "warning"),
                message=f"{metric} rate={rate:.4f}/s exceeds {threshold}",
                value=rate,
                threshold=threshold
            )
        return None

    def _check_absent(self, rule: dict, aggregated: Dict,
                      metric: str, current_time: float) -> Optional[Alert]:
        """Check if a metric has not reported recently."""
        stats = aggregated.get(metric)
        for_seconds = rule.get("for_seconds", 300)

        if stats and stats.get("count", 0) > 0:
            self._last_seen[metric] = current_time
            return None

        # BUG 7: Uses self._default_last_seen (0) for unknown metrics,
        # so current_time - 0 is always > for_seconds on first check.
        last = self._last_seen.get(metric, self._default_last_seen)
        elapsed = current_time - last

        if elapsed > for_seconds:
            return Alert(
                rule_name=rule["name"],
                metric_name=metric,
                severity=rule.get("severity", "critical"),
                message=f"{metric} absent for {elapsed:.0f}s (threshold: {for_seconds}s)",
                value=elapsed,
                threshold=for_seconds
            )
        return None

    def update_seen(self, metric: str, timestamp: float):
        """Manually mark a metric as seen at a given timestamp."""
        self._last_seen[metric] = timestamp
