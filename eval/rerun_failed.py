#!/usr/bin/env python3
"""
Re-run failed tasks for a given model (Pass@1 retry).

Reads per-task results, finds tasks where the latest trial scored < 0.5 reward
(or has no result), and re-runs only those tasks via Harbor multi.sh with a
filtered task config.

Usage:
    python eval/rerun_failed.sh <dataset_dir> <model_nickname>

Honors the same MODEL_REGISTRY format as run_pass1.sh.
"""
import argparse, json, os, glob, subprocess, sys, tempfile, re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
RUN_SCRIPT = REPO_ROOT / "eval" / "run_pass1.sh"


def parse_registry():
    """Extract MODEL_REGISTRY entries from run_pass1.sh."""
    txt = RUN_SCRIPT.read_text()
    in_reg = False
    entries = {}
    for line in txt.splitlines():
        if "MODEL_REGISTRY=(" in line:
            in_reg = True; continue
        if in_reg and line.strip().startswith(")"): break
        if in_reg and "|" in line:
            stripped = line.strip().strip('"')
            if not stripped or stripped.startswith("#"): continue
            parts = [p.strip() for p in stripped.split("|")]
            if len(parts) >= 3:
                nick, prov, model = parts[0], parts[1], parts[2]
                kwargs = parts[3] if len(parts) > 3 else ""
                entries[nick] = (prov, model, kwargs)
    return entries


def find_failed_tasks(tasks_dir: Path, sub: str):
    failed = []
    for t in sorted(tasks_dir.iterdir()):
        if not t.is_dir() or t.name.startswith('.'): continue
        if not (t / "instruction.md").is_file(): continue
        base = t / "harbor_jobs" / sub
        if not base.exists():
            failed.append(t.name); continue
        ts_dirs = sorted([p for p in base.iterdir() if p.is_dir()],
                         key=lambda p: p.stat().st_mtime, reverse=True)
        if not ts_dirs:
            failed.append(t.name); continue
        rj = ts_dirs[0] / "result.json"
        if not rj.exists():
            failed.append(t.name); continue
        try:
            d = json.load(open(rj))
            evals = d.get("stats", {}).get("evals", {})
            if not evals: failed.append(t.name); continue
            m = next(iter(evals.values())).get("metrics", [{}])[0].get("mean")
            if m is None or m < 0.5:
                failed.append(t.name)
        except Exception:
            failed.append(t.name)
    return failed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dataset_dir")
    ap.add_argument("model_nickname")
    args = ap.parse_args()

    tasks_dir = Path(args.dataset_dir).resolve()
    nick = args.model_nickname

    reg = parse_registry()
    if nick not in reg:
        print(f"ERR: model '{nick}' not in MODEL_REGISTRY of {RUN_SCRIPT}", file=sys.stderr)
        print(f"Available: {', '.join(reg.keys())}", file=sys.stderr)
        sys.exit(1)
    prov, model, kwargs = reg[nick]
    sub = model.split("/")[-1]

    failed = find_failed_tasks(tasks_dir, sub)
    print(f"Model:    {nick} ({model})")
    print(f"Failed:   {len(failed)} tasks to re-run")
    if not failed:
        print("Nothing to do."); return

    # Write conf file
    with tempfile.NamedTemporaryFile("w", delete=False, suffix=".conf") as f:
        f.write("\n".join(failed) + "\n")
        conf = f.name
    print(f"Task list: {conf}")

    harbor = os.environ.get("HARBOR_REPO")
    if not harbor:
        sys.exit("ERROR: Set HARBOR_REPO to your Harbor checkout path.")
    multi = f"{harbor}/run_harbor_test_multiple.sh"
    cmd = [
        "env",
        f"API_PROVIDER={prov}",
        f"AGENT_MODEL={model}",
        f"HARBOR_AGENT_KWARGS={kwargs}",
        "AGENT_ATTEMPTS=1",
        "HARBOR_N_CONCURRENT=1",
        "HARBOR_DELETE=true",
        "SKIP_EXISTING=false",
        "TASK_TIMEOUT=5400",
        multi, str(tasks_dir), "agent", "-c", conf, "-j", "8",
    ]
    print("Running:", " ".join(cmd))
    rc = subprocess.call(cmd)
    sys.exit(rc)


if __name__ == "__main__":
    main()
