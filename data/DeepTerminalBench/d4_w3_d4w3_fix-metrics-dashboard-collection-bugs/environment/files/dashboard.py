"""Dashboard builder: renders text-based sparklines, status widgets, top-N tables."""

from typing import List, Dict, Any, Optional, Tuple


def render_sparkline(values: List[float], width: int = 40,
                     height: int = 10) -> List[str]:
    """Render a text-based sparkline chart.

    Args:
        values: List of numeric values to chart
        width: Chart width in characters
        height: Chart height in lines

    Returns:
        List of strings representing chart rows (top to bottom)
    """
    if not values:
        return [" " * width for _ in range(height)]

    # Resample values to fit width
    if len(values) > width:
        step = len(values) / width
        sampled = [values[int(i * step)] for i in range(width)]
    else:
        sampled = values

    min_val = min(sampled)
    max_val = max(sampled)

    # BUG 8: When all values are the same, max_val == min_val,
    # causing division by zero in scaling.
    val_range = max_val - min_val

    rows = []
    for row in range(height, 0, -1):
        line = ""
        threshold = row / height
        for v in sampled:
            scaled = (v - min_val) / val_range
            if scaled >= threshold:
                line += "#"
            else:
                line += " "
        rows.append(line)
    return rows


def render_status_widget(name: str, value: float,
                         thresholds: Dict[str, float]) -> str:
    """Render a status widget showing metric health.

    Args:
        name: Metric name
        value: Current value
        thresholds: Dict with keys 'warning' and 'critical'

    Returns:
        Formatted status string
    """
    warn = thresholds.get("warning", 80)
    crit = thresholds.get("critical", 95)

    if value >= crit:
        status = "CRITICAL"
        indicator = "[!!!]"
    elif value >= warn:
        status = "WARNING"
        indicator = "[!! ]"
    else:
        status = "OK"
        indicator = "[   ]"

    return f"{indicator} {name}: {value:.2f} ({status})"


def render_top_n_table(items: List[Tuple[str, float]], n: int = 10,
                       title: str = "Top Metrics") -> List[str]:
    """Render a top-N table sorted by value descending.

    Args:
        items: List of (name, value) tuples
        n: Number of items to show
        title: Table title

    Returns:
        List of formatted table lines
    """
    sorted_items = sorted(items, key=lambda x: x[1], reverse=True)[:n]

    if not sorted_items:
        return [title, "=" * len(title), "(no data)"]

    max_name_len = max(len(name) for name, _ in sorted_items)
    max_name_len = max(max_name_len, 6)  # minimum column width

    lines = []
    lines.append(title)
    lines.append("=" * (max_name_len + 20))
    lines.append(f"{'Rank':<5} {'Name':<{max_name_len}} {'Value':>12}")
    lines.append("-" * (max_name_len + 20))

    for i, (name, value) in enumerate(sorted_items, 1):
        lines.append(f"{i:<5} {name:<{max_name_len}} {value:>12.4f}")

    return lines


class DashboardBuilder:
    """Builds a complete text dashboard from metric data."""

    def __init__(self, store, aggregator):
        self.store = store
        self.aggregator = aggregator

    def build(self, panels: List[dict]) -> str:
        """Build a dashboard from panel definitions.

        Args:
            panels: List of panel dicts with keys:
                    type (sparkline|status|topn), metric, title, ...

        Returns:
            Complete dashboard as a string
        """
        sections = []
        for panel in panels:
            panel_type = panel.get("type", "status")
            title = panel.get("title", "Untitled")

            if panel_type == "sparkline":
                section = self._build_sparkline_panel(panel, title)
            elif panel_type == "status":
                section = self._build_status_panel(panel, title)
            elif panel_type == "topn":
                section = self._build_topn_panel(panel, title)
            else:
                section = f"[Unknown panel type: {panel_type}]"

            sections.append(section)

        return "\n\n".join(sections)

    def _build_sparkline_panel(self, panel: dict, title: str) -> str:
        metric = panel.get("metric", "")
        label_key = panel.get("label_key", "")
        series = self.store.get_series(metric, label_key)
        values = [v for _, v in series]
        width = panel.get("width", 40)
        height = panel.get("height", 8)
        chart_lines = render_sparkline(values, width, height)
        return f"--- {title} ---\n" + "\n".join(chart_lines)

    def _build_status_panel(self, panel: dict, title: str) -> str:
        metrics = panel.get("metrics", [])
        thresholds = panel.get("thresholds", {"warning": 80, "critical": 95})
        lines = [f"--- {title} ---"]
        for m in metrics:
            name = m if isinstance(m, str) else m.get("name", "")
            stats = self.aggregator.aggregate(name)
            value = stats.get("avg", 0.0)
            lines.append(render_status_widget(name, value, thresholds))
        return "\n".join(lines)

    def _build_topn_panel(self, panel: dict, title: str) -> str:
        metric_prefix = panel.get("metric_prefix", "")
        n = panel.get("n", 10)
        items = []
        for (name, lk) in self.store.list_metrics():
            if name.startswith(metric_prefix):
                stats = self.aggregator.aggregate(name, lk)
                display = f"{name}({lk})" if lk else name
                items.append((display, stats.get("avg", 0.0)))
        table_lines = render_top_n_table(items, n, title)
        return "\n".join(table_lines)
