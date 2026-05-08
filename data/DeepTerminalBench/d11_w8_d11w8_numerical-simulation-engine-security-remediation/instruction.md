# Numerical Simulation Engine Security Remediation

You are given a numerical simulation framework implemented in Python, located at `/app/`. The framework provides ODE/PDE solvers (Euler, RK4, FTCS), experiment tracking, checkpoint management, visualization, configuration loading, data export, and remote dataset fetching. The code is spread across 7 modules:

- `solver.py` — Core numerical solver (ODE via Euler/RK4, 1D heat equation via FTCS, 1D advection via upwind scheme)
- `checkpoint.py` — Simulation checkpoint save/load and mesh caching
- `plotter.py` — Gnuplot-based visualization and animation export
- `experiment_log.py` — SQLite experiment tracking database
- `config.py` — YAML-based simulation configuration
- `exporter.py` — Data export to CSV/JSON/VTK formats
- `remote_fetch.py` — Remote reference dataset fetching with authentication

The framework contains **9 security vulnerabilities** across these modules. Your task is to identify and fix all 9 vulnerabilities while preserving the numerical correctness and functionality of the code.

## Vulnerabilities to Fix

### Vuln 1: CWE-94 — Code Injection via `eval()` (solver.py)
The solver uses `eval()` to evaluate user-provided mathematical expressions for ODE right-hand sides, initial conditions, and boundary conditions. While a restricted `__builtins__` namespace is provided, `eval()` can still be exploited (e.g., via `__import__`, list comprehensions, or attribute access on available objects). **Fix**: Replace `eval()` with a safe math expression parser. Use `ast.literal_eval` for simple expressions, or implement a restricted expression evaluator that only allows arithmetic operations, known math functions (sin, cos, exp, sqrt, log, abs), constants (pi), and variable references (t, x, y). There are **4 call sites**: `solve_ode()`, `solve_heat_1d()` (initial condition loop), `_parse_boundary()`, and `solve_advection_1d()` (initial condition loop).

### Vuln 2: CWE-502 — Insecure Deserialization via `pickle` (checkpoint.py)
The checkpoint manager uses `pickle.load()` and `pickle.loads()` to deserialize checkpoint files and cached mesh data. Pickle can execute arbitrary code during deserialization. **Fix**: Replace pickle with a safe serialization format. Use JSON for metadata and `numpy.save/load` for numerical arrays, or use `safetensors` / a JSON+numpy hybrid. There are **4 call sites**: `load_checkpoint()`, `load_checkpoint_from_bytes()`, `_load_cached_mesh()` (two calls — load and cache write also uses pickle for the mesh_data read from mesh_path), and `_create_temp_checkpoint()` uses pickle.dump which is the write side.

### Vuln 3: CWE-78 — Command Injection (plotter.py)
The plotter constructs shell commands using string formatting with user-controlled `title` parameters, then executes them via `os.system()` and `subprocess.call(shell=True)`. **Fix**: Use `subprocess.run()` with a list of arguments (no shell=True), or sanitize/escape all user inputs. There are **3 call sites**: `plot_solution()` (os.system), `plot_convergence()` (os.system with inline gnuplot -e), and `export_animation()` (subprocess.call with shell=True).

### Vuln 4: CWE-89 — SQL Injection (experiment_log.py)
The experiment logger constructs SQL queries using f-strings and `.format()` with user-controlled values. **Fix**: Use parameterized queries (? placeholders) for all user inputs. There are **3 call sites**: `log_run()`, `query_runs()`, and `update_status()`.

### Vuln 5: CWE-1321 — Unsafe YAML Deserialization (config.py)
The config loader uses `yaml.load()` with `FullLoader` (which can instantiate Python objects) and `yaml.load()` without any Loader specification. **Fix**: Use `yaml.safe_load()` exclusively. There are **2 call sites**: `load()` (FullLoader) and `_load_material_db()` (no Loader).

### Vuln 6: CWE-22 — Path Traversal (exporter.py)
The data exporter joins user-provided filenames with the base directory using `os.path.join()` without validating that the resulting path stays within the base directory. A filename like `../../etc/passwd` could write outside the intended output directory. Additionally, `export_vtk()` follows symlinks. **Fix**: Validate that the resolved path is within the base directory using `os.path.realpath()` + `os.path.commonpath()` or similar. Don't follow symlinks. There are **3 vulnerable methods**: `export_csv()`, `export_json()`, and `export_vtk()` (symlink following) plus `_export_checkpoint()` (path traversal via name parameter).

### Vuln 7: CWE-918 — Server-Side Request Forgery (remote_fetch.py)
The `_validate_source()` method allows `file://` and `ftp://` schemes and does not block private/internal IP ranges (127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, ::1, etc.). `fetch_reference()` calls `urlopen()` without any URL validation at all. **Fix**: Only allow `https://` scheme, block internal IP ranges (including IPv6 loopback and link-local), and ensure all fetch methods validate URLs before opening. There are **2 key issues**: `_validate_source()` allows unsafe schemes/IPs, and `fetch_reference()` skips validation entirely.

### Vuln 8: CWE-798 — Hardcoded Credentials (remote_fetch.py)
The module contains hardcoded API keys and database passwords as module-level constants: `API_KEY`, `DB_PASSWORD`, and `DATASET_TOKEN`. **Fix**: Read credentials from environment variables with appropriate fallback behavior (raise error if not set, or skip auth). Remove all hardcoded secret values from source code.

### Vuln 9: CWE-377 — Insecure Temporary Files (checkpoint.py)
`_create_temp_checkpoint()` uses `tempfile.mktemp()` which is vulnerable to symlink attacks (TOCTOU race condition). `save_interim()` creates files with overly permissive 0o666 permissions. **Fix**: Use `tempfile.mkstemp()` or `tempfile.NamedTemporaryFile()` instead of `mktemp()`. Use restrictive permissions (0o600) for checkpoint files.

## Output Requirements

After fixing all vulnerabilities, generate a **security report** at `/app/output/security_report.json` with the following structure:

```json
{
  "total_vulnerabilities_fixed": 9,
  "fixes": [
    {
      "vuln_id": 1,
      "cwe": "CWE-94",
      "module": "solver.py",
      "description": "Replaced eval() with safe expression parser",
      "call_sites_fixed": 4,
      "call_sites": ["solve_ode", "solve_heat_1d", "_parse_boundary", "solve_advection_1d"]
    }
  ]
}
```

## Constraints

- All numerical functionality must be preserved — the solvers must produce identical results for valid mathematical expressions
- The safe expression parser must support: +, -, *, /, ** (power), sin, cos, exp, sqrt, log, abs, pi, and variables t, x, y
- Checkpoint save/load must remain functional using a safe format
- The gnuplot commands must still execute correctly (with safe argument passing)
- SQL operations must remain functional with parameterized queries
- Config loading must work with standard YAML (no Python object instantiation)
- All file export operations must work correctly within the allowed base directory
- Remote fetching must work for valid HTTPS URLs
- Credentials must come from environment variables (use names: `SCI_API_KEY`, `SCI_DB_PASSWORD`, `SCI_DATASET_TOKEN`)
