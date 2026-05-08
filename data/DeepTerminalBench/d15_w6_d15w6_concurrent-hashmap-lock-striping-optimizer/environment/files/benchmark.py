#!/usr/bin/env python3
"""
benchmark.py -- Benchmark harness for the concurrent hash map cache server.
DO NOT MODIFY THIS FILE.

Runs a configurable workload and measures performance metrics against SLOs.
"""
import argparse
import json
import os
import sys
import time

from server import CacheServer


def run_benchmark(num_threads: int, total_ops: int, total_keys: int,
                  read_ratio: float, output_dir: str) -> dict:
    """Run the benchmark workload and measure performance."""
    os.makedirs(output_dir, exist_ok=True)

    print(f"Initializing cache server with {num_threads} threads...")
    server = CacheServer(
        num_threads=num_threads,
        cache_size=total_keys,
        read_ratio=read_ratio,
    )

    print(f"Running workload: {total_ops} ops, {total_keys} keys, "
          f"{read_ratio:.0%} reads...")

    results = server.run_workload(total_ops=total_ops, total_keys=total_keys)

    print(f"\n{'='*60}")
    print(f"BENCHMARK RESULTS")
    print(f"{'='*60}")
    print(f"Total operations:    {results['total_ops']}")
    print(f"Total time:          {results['total_time_sec']:.3f}s")
    print(f"Throughput:          {results['throughput_ops_per_sec']:.1f} ops/s")
    print(f"Hit rate:            {results['hit_rate']:.4f}")
    print(f"P50 latency:         {results['p50_latency_ms']:.3f}ms")
    print(f"P95 latency:         {results['p95_latency_ms']:.3f}ms")
    print(f"P99 latency:         {results['p99_latency_ms']:.3f}ms")
    print(f"Avg utilization:     {results['avg_worker_utilization']:.3f}")
    print(f"Contention ratio:    {results['contention_ratio']:.3f}")
    print(f"Stats overhead:      {results['stats_overhead_ms']:.3f}ms")
    print(f"Read/Write ratio:    {results['read_write_ratio']:.2f}")
    print(f"Cache size:          {results['cache_size']}")
    print(f"Rehash count:        {results['rehash_count']}")
    print(f"{'='*60}")

    # Check SLOs
    slos = {
        "throughput": results["total_time_sec"] < 4.0,
        "p99_latency": results["p99_latency_ms"] < 500,
        "contention": results["contention_ratio"] < 0.10,
        "utilization": results["avg_worker_utilization"] > 0.75,
        "hit_rate": results["hit_rate"] > 0.30,
        "stats_overhead": results["stats_overhead_ms"] < 5.0,
    }

    results["slo_results"] = slos
    all_passed = all(slos.values())
    results["all_slos_passed"] = all_passed

    print(f"\nSLO Results:")
    for slo, passed in slos.items():
        status = "PASS" if passed else "FAIL"
        print(f"  [{status}] {slo}")
    print(f"\nOverall: {'ALL PASSED' if all_passed else 'SOME FAILED'}")

    # Save results
    results_path = os.path.join(output_dir, "benchmark_results.json")
    with open(results_path, 'w') as f:
        json.dump(results, f, indent=2)
    print(f"\nResults saved to: {results_path}")

    return results


def main():
    parser = argparse.ArgumentParser(description="Cache Benchmark")
    parser.add_argument("--threads", type=int, default=8,
                        help="Number of worker threads (default: 8)")
    parser.add_argument("--ops", type=int, default=50000,
                        help="Total number of operations (default: 50000)")
    parser.add_argument("--keys", type=int, default=5000,
                        help="Total key space size (default: 5000)")
    parser.add_argument("--read-ratio", type=float, default=0.8,
                        help="Read ratio (default: 0.8)")
    parser.add_argument("--output", type=str, default="/app/output",
                        help="Output directory for results")
    args = parser.parse_args()

    results = run_benchmark(
        num_threads=args.threads,
        total_ops=args.ops,
        total_keys=args.keys,
        read_ratio=args.read_ratio,
        output_dir=args.output,
    )
    sys.exit(0 if results.get("all_slos_passed", False) else 1)


if __name__ == "__main__":
    main()
