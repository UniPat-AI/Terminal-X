#!/usr/bin/env python3
"""
Build a Terminal-X leaderboard from a finished evaluation run.

Reads each model's per-task `harbor_jobs/<model_subdir>/<timestamp>/result.json`
under the dataset directory, and outputs a TSV + Markdown leaderboard with
Pass@1, average agent turns (n_episodes), and average output token usage.

Usage:
    python eval/build_leaderboard.py <dataset_dir> [--out <out_dir>]

Examples:
    python eval/build_leaderboard.py data/DeepTerminalBench
    python eval/build_leaderboard.py data/DeepTerminalBench --out reports/dtb
"""
import argparse, json, os, glob, statistics
from pathlib import Path
from datetime import datetime, timezone


def latest_trial_metrics(task_dir: Path, sub: str, after: datetime | None = None):
    """Return (reward, n_episodes, n_output_tokens) from the latest trial timestamp.
    None if no on-disk data after the optional cutoff.
    """
    base = task_dir / "harbor_jobs" / sub
    if not base.exists():
        return None
    ts_dirs = sorted([p for p in base.iterdir() if p.is_dir()],
                     key=lambda p: p.stat().st_mtime, reverse=True)
    if after:
        ts_dirs = [p for p in ts_dirs
                   if datetime.fromtimestamp(p.stat().st_mtime, tz=timezone.utc) >= after]
    for ts in ts_dirs:
        inner = [p for p in ts.iterdir() if p.is_dir()]
        if not inner: continue
        trial = inner[0]
        rj = trial / "result.json"
        if not rj.exists(): continue
        try:
            d = json.load(open(rj))
        except Exception:
            continue
        ver = d.get("verifier_result") or {}
        reward = (ver.get("rewards") or {}).get("reward")
        ar = d.get("agent_result") or {}
        meta = ar.get("metadata") or {}
        return (reward, meta.get("n_episodes"), ar.get("n_output_tokens"))
    return None


def discover_models(tasks_dir: Path):
    """Walk all task dirs and find every model subdir under harbor_jobs/."""
    subs = set()
    for t in tasks_dir.iterdir():
        if not t.is_dir(): continue
        if t.name.startswith('.'): continue
        hj = t / "harbor_jobs"
        if not hj.exists(): continue
        for m in hj.iterdir():
            if m.is_dir():
                subs.add(m.name)
    return sorted(subs)


def main():
    ap = argparse.ArgumentParser(description="Build Terminal-X leaderboard")
    ap.add_argument("dataset_dir", help="path to dataset (e.g. data/DeepTerminalBench)")
    ap.add_argument("--out", default=None, help="output directory (default: <dataset>/.runs/<timestamp>)")
    ap.add_argument("--after", default=None, help="ISO datetime; only use trials newer than this")
    ap.add_argument("--model-name-map", default=None,
                    help="JSON file mapping harbor model_subdir -> display nickname")
    args = ap.parse_args()

    tasks_dir = Path(args.dataset_dir).resolve()
    assert tasks_dir.exists(), f"dataset not found: {tasks_dir}"

    all_tasks = sorted([d.name for d in tasks_dir.iterdir()
                        if d.is_dir() and not d.name.startswith('.') and (d / "instruction.md").is_file()])
    n_total = len(all_tasks)
    assert n_total > 0, f"no tasks under {tasks_dir}"

    cutoff = None
    if args.after:
        cutoff = datetime.fromisoformat(args.after.replace("Z","+00:00"))

    name_map = {}
    if args.model_name_map and Path(args.model_name_map).exists():
        name_map = json.load(open(args.model_name_map))

    model_subs = discover_models(tasks_dir)
    print(f"Dataset:  {tasks_dir}")
    print(f"Tasks:    {n_total}")
    print(f"Models:   {len(model_subs)} ({', '.join(model_subs)})")
    print()

    rows = []
    for sub in model_subs:
        n_pass = n_fail = 0
        eps, tok = [], []
        for t in all_tasks:
            m = latest_trial_metrics(tasks_dir / t, sub, after=cutoff)
            if m is None:
                n_fail += 1; continue
            r, n_ep, ntok = m
            if r is None or r < 0.5:
                n_fail += 1
            else:
                n_pass += 1
            if n_ep  is not None: eps.append(n_ep)
            if ntok is not None: tok.append(ntok)
        score = n_pass / n_total
        rows.append({
            "model_subdir": sub,
            "display": name_map.get(sub, sub),
            "pass_at_1": score,
            "n_pass": n_pass,
            "n_fail": n_fail,
            "n_total": n_total,
            "avg_turns":  (sum(eps)/len(eps)) if eps else None,
            "avg_out_tok_k": (sum(tok)/len(tok)/1000) if tok else None,
        })
    rows.sort(key=lambda r: -r["pass_at_1"])

    # Console
    print(f"{'Rank':<5} {'Model':<28} {'Pass@1':>8} {'P/F':>8} {'AvgTurns':>9} {'OutTokK':>8}")
    print("-"*80)
    for i, r in enumerate(rows, 1):
        et = f"{r['avg_turns']:.1f}" if r['avg_turns'] is not None else "—"
        ot = f"{r['avg_out_tok_k']:.1f}" if r['avg_out_tok_k'] is not None else "—"
        print(f"{i:<5} {r['display']:<28} {r['pass_at_1']*100:>7.2f}% {r['n_pass']:>3}/{r['n_fail']:<3} {et:>9} {ot:>8}")

    # Output
    out_dir = Path(args.out) if args.out else tasks_dir / ".runs" / f"leaderboard_{datetime.utcnow().strftime('%Y%m%d_%H%M%S')}"
    out_dir.mkdir(parents=True, exist_ok=True)

    with open(out_dir / "leaderboard.tsv", "w") as f:
        f.write("rank\tmodel_subdir\tdisplay\tpass@1\tn_pass\tn_fail\tn_total\tavg_turns\tavg_out_tok_k\n")
        for i, r in enumerate(rows, 1):
            et = f"{r['avg_turns']:.2f}" if r['avg_turns'] is not None else ""
            ot = f"{r['avg_out_tok_k']:.2f}" if r['avg_out_tok_k'] is not None else ""
            f.write(f"{i}\t{r['model_subdir']}\t{r['display']}\t{r['pass_at_1']:.4f}\t"
                    f"{r['n_pass']}\t{r['n_fail']}\t{r['n_total']}\t{et}\t{ot}\n")

    with open(out_dir / "leaderboard.md", "w") as f:
        f.write(f"# Terminal-X Leaderboard\n\n")
        f.write(f"**Dataset**: `{tasks_dir.name}`  |  **Tasks**: {n_total}  |  "
                f"**Mode**: Pass@1 (single trial)  |  **Date**: {datetime.utcnow().strftime('%Y-%m-%d')}\n\n")
        f.write("| Rank | Model | Pass@1 | Pass / Fail | Avg Turns | Output Tok. (K) |\n")
        f.write("|---:|:--|---:|:--:|---:|---:|\n")
        for i, r in enumerate(rows, 1):
            et = f"{r['avg_turns']:.1f}" if r['avg_turns'] is not None else "—"
            ot = f"{r['avg_out_tok_k']:.1f}" if r['avg_out_tok_k'] is not None else "—"
            f.write(f"| {i} | {r['display']} | **{r['pass_at_1']*100:.2f}%** | "
                    f"{r['n_pass']}/{r['n_fail']} | {et} | {ot} |\n")

    print(f"\nTSV: {out_dir/'leaderboard.tsv'}")
    print(f"MD:  {out_dir/'leaderboard.md'}")


if __name__ == "__main__":
    main()
