"""Report generator for RBAC/ABAC optimization results."""
import json
import os


class ReportGenerator:

    def __init__(self, output_dir="/app/output"):
        self.output_dir = output_dir
        os.makedirs(output_dir, exist_ok=True)

    def generate_optimization_report(self, policy_stats, role_stats, equivalence,
                                      performance, batch_stats, compilation_stats):
        report = {
            "policy_stats": policy_stats,
            "role_stats": role_stats,
            "equivalence": equivalence,
            "performance": performance,
            "batch_stats": batch_stats,
            "compilation_stats": compilation_stats
        }
        path = os.path.join(self.output_dir, "optimization_report.json")
        with open(path, "w") as f:
            json.dump(report, f, indent=2)
        return path

    def generate_performance_comparison(self, performance, policy_stats):
        path = os.path.join(self.output_dir, "performance_comparison.md")
        with open(path, "w") as f:
            f.write("# RBAC/ABAC Policy Engine — Performance Comparison\n\n")
            f.write("## Speedup Summary\n\n")
            f.write(f"The optimized engine achieved a **{performance.get('speedup', 'N/A')}x speedup**.\n\n")
            f.write("## Detailed Metrics\n\n")
            f.write("| Metric | Original | Optimized | Improvement |\n")
            f.write("|--------|----------|-----------|-------------|\n")
            orig = performance.get("original", {})
            opt = performance.get("optimized", {})
            f.write(f"| Total Time (ms) | {orig.get('total_ms', 'N/A')} | {opt.get('total_ms', 'N/A')} | {performance.get('speedup', 'N/A')}x faster |\n")
            f.write(f"| Per Request (us) | {orig.get('per_request_us', 'N/A')} | {opt.get('per_request_us', 'N/A')} | - |\n")
            f.write(f"| Requests/sec | {orig.get('requests_per_sec', 'N/A')} | {opt.get('requests_per_sec', 'N/A')} | - |\n")
            cs = performance.get("cache_stats", {})
            if cs:
                f.write(f"\n## Cache Statistics\n\n")
                f.write(f"- Hits: {cs.get('hits', 0)}\n")
                f.write(f"- Misses: {cs.get('misses', 0)}\n")
                f.write(f"- Hit Rate: {cs.get('hit_rate_pct', 0)}%\n")
        return path

    def generate_equivalence_report(self, equiv_data):
        path = os.path.join(self.output_dir, "equivalence_verification.json")
        with open(path, "w") as f:
            json.dump(equiv_data, f, indent=2)
        return path

    def generate_decision_audit(self, audit_entries):
        path = os.path.join(self.output_dir, "decision_audit.json")
        with open(path, "w") as f:
            json.dump(audit_entries, f, indent=2)
        return path

    def generate_throughput_curve(self, curve_data):
        path = os.path.join(self.output_dir, "throughput_curve.csv")
        with open(path, "w") as f:
            f.write("batch_size,requests_per_sec\n")
            for row in curve_data:
                f.write(f"{row['batch_size']},{row['requests_per_sec']}\n")
        return path
