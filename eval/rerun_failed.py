#!/usr/bin/env python3
"""
Re-run failed tasks for a given model (Pass@1 retry).

Reads per-task results, finds tasks where the latest trial scored < 0.5 reward
(or has no result), and re-runs only those tasks via Harbor multi.sh with a
filtered task config.

Usage:
    python eval/rerun_failed.py <dataset_dir> <model_nickname>

Honors the same MODEL_REGISTRY format as run_pass1.sh.
"""
import argparse, json, os, glob, subprocess, sys, re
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

    harbor = os.environ.get("HARBOR_REPO")
    if not harbor:
        sys.exit("ERROR: Set HARBOR_REPO to your Harbor checkout path.")
    harbor = str(Path(harbor).resolve())

    # Provider → env mapping
    provider_map = {
        "qiniu":      ("QINIU_API_KEY",      "QINIU_API_BASE",      "https://api.qnaigc.com"),
        "mindra":     ("MINDRACODE_API_KEY",  "MINDRACODE_API_BASE", "https://api.mindracode.com"),
        "sufy":       ("SUFY_API_KEY",        "SUFY_API_BASE",       "https://openai.sufy.com/v1"),
        "openrouter": ("OPENROUTER_API_KEY",  "OPENROUTER_API_BASE", "https://openrouter.ai/api/v1"),
    }
    env = os.environ.copy()
    if prov in provider_map:
        key_var, base_var, default_base = provider_map[prov]
        env["OPENAI_API_KEY"] = os.environ.get(key_var, "")
        base = os.environ.get(base_var, default_base)
        env["OPENAI_API_BASE"] = base if base.endswith("/v1") else f"{base}/v1"

    kwarg_args = []
    if kwargs:
        for kv in kwargs.split(","):
            kv = kv.strip()
            if kv:
                kwarg_args += ["--agent-kwarg", kv]

    # Re-run each failed task
    rc = 0
    for i, task_name in enumerate(failed, 1):
        task_path = str(tasks_dir / task_name)
        model_short = model.split("/")[-1]
        jobs_dir = str(tasks_dir / task_name / "harbor_jobs" / model_short)
        os.makedirs(jobs_dir, exist_ok=True)
        cmd = [
            "uv", "--directory", harbor, "run", "harbor", "run",
            "--path", task_path,
            "--agent", "terminus-2",
            "--model", model,
            "--n-attempts", "1",
            "--n-concurrent", "1",
            "--delete",
            "--jobs-dir", jobs_dir,
        ] + kwarg_args
        print(f"[{i}/{len(failed)}] {task_name}: {' '.join(cmd)}")
        ret = subprocess.call(cmd, env=env)
        if ret != 0:
            rc = 1
    sys.exit(rc)


if __name__ == "__main__":
    main()
