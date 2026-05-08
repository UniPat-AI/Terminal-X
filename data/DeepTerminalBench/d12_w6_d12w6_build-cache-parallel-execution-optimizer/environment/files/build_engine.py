#!/usr/bin/env python3
"""Build Engine - Main build orchestrator.

Currently performs sequential full builds without caching or parallelism.
OPTIMIZE THIS: implement caching, parallel execution, and incremental builds.
"""

import argparse
import json
import os
import sys
import time

from build_config import load_build_targets, get_build_time, OUTPUT_DIR, MANIFEST_PATH
from dep_graph import DependencyGraph
from cache_manager import CacheManager
from parallel_executor import ParallelExecutor
from file_hasher import FileHasher


def parse_args():
    parser = argparse.ArgumentParser(description="Build Engine")
    parser.add_argument("--mode", choices=["full", "incremental"], default="full")
    parser.add_argument("--max-workers", type=int, default=4)
    return parser.parse_args()


def build_target(target, hasher):
    """Simulate building a single target."""
    build_time = get_build_time(target["type"])
    time.sleep(build_time)
    # Create output artifact
    output_path = os.path.join(OUTPUT_DIR, f"{target['name']}.artifact")
    with open(output_path, "w") as f:
        f.write(f"Built: {target['name']} at {time.time()}\n")
    return {
        "target": target["name"],
        "build_time": build_time,
        "status": "built"
    }


def main():
    args = parse_args()
    os.makedirs(OUTPUT_DIR, exist_ok=True)

    targets = load_build_targets()
    hasher = FileHasher()
    dep_graph = DependencyGraph(targets)
    cache = CacheManager()
    executor = ParallelExecutor(max_workers=args.max_workers)

    # Get build order (topological sort)
    build_order = dep_graph.get_build_order()

    # Build all targets sequentially (SLOW - needs optimization)
    start_time = time.monotonic()
    results = []
    for target_name in build_order:
        target = targets[target_name]
        result = build_target(target, hasher)
        results.append(result)

    total_time = time.monotonic() - start_time

    # Write minimal output files
    # cache_stats.json
    with open(os.path.join(OUTPUT_DIR, "cache_stats.json"), "w") as f:
        json.dump({
            "total_targets": len(targets),
            "cache_hits": 0,
            "cache_misses": len(targets),
            "cache_hit_rate": 0.0,
            "cache_size_bytes": 0,
            "cached_targets": []
        }, f, indent=2)

    # execution_timeline.json
    timeline = []
    elapsed = 0.0
    for r in results:
        timeline.append({
            "target": r["target"],
            "start_sec": round(elapsed, 6),
            "end_sec": round(elapsed + r["build_time"], 6),
            "worker_id": 0,
            "status": "built"
        })
        elapsed += r["build_time"]

    with open(os.path.join(OUTPUT_DIR, "execution_timeline.json"), "w") as f:
        json.dump({
            "total_wall_clock_sec": round(total_time, 6),
            "sequential_estimate_sec": round(elapsed, 6),
            "speedup_ratio": round(elapsed / max(total_time, 0.001), 4),
            "max_workers": args.max_workers,
            "timeline": timeline
        }, f, indent=2)

    # build_report.json
    with open(os.path.join(OUTPUT_DIR, "build_report.json"), "w") as f:
        json.dump({
            "build_mode": args.mode,
            "total_targets": len(targets),
            "targets_built": len(targets),
            "targets_cached": 0,
            "targets_skipped": 0,
            "build_time_sec": round(total_time, 6),
            "estimated_full_build_sec": round(elapsed, 6),
            "speedup_vs_full": 1.0,
            "changed_files": [],
            "affected_targets": []
        }, f, indent=2)

    # dep_analysis.json
    analysis = dep_graph.analyze()
    with open(os.path.join(OUTPUT_DIR, "dep_analysis.json"), "w") as f:
        json.dump(analysis, f, indent=2)

    # io_stats.json
    io_stats = hasher.get_stats()
    with open(os.path.join(OUTPUT_DIR, "io_stats.json"), "w") as f:
        json.dump(io_stats, f, indent=2)

    # Update manifest
    manifest = {
        "last_build_time": time.time(),
        "target_hashes": {},
        "file_hashes": {}
    }
    with open(MANIFEST_PATH, "w") as f:
        json.dump(manifest, f, indent=2)

    print(f"Build completed in {total_time:.2f}s ({args.mode} mode)")


if __name__ == "__main__":
    main()
