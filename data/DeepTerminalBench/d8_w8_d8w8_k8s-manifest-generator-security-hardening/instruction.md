# Kubernetes Manifest Generator Security Hardening

You have a Python-based Kubernetes deployment manifest generation and validation toolkit in `/app/`. It loads YAML templates, injects secrets, applies security policies, validates manifests, and can apply them via kubectl/Helm. The codebase has **9 known security vulnerabilities** across 7 modules that need to be fixed.

## Repository Structure

```
/app/
├── manifest_generator.py   # Core manifest generation orchestrator
├── template_loader.py      # YAML template loading and caching
├── secret_injector.py      # Secret injection into manifests
├── security_policy.py      # Security context and policy application
├── manifest_validator.py   # Manifest schema validation
├── manifest_writer.py      # Manifest serialization and staging
├── helm_helper.py          # Helm CLI wrapper for chart operations
└── sample_deployment.yaml  # Sample deployment template
```

## Security Vulnerabilities to Fix

Here are the 9 vulnerabilities, spanning these CWE categories:

1. **CWE-78: OS Command Injection** (`manifest_generator.py` and `helm_helper.py`) — The `apply_manifests()` method in `manifest_generator.py` constructs kubectl commands using f-strings with user-supplied namespace and filepath values, then passes them to `subprocess.run(cmd, shell=True)`. Similarly, `helm_helper.py`'s `template_chart()` method builds Helm commands by string concatenation with user-supplied release names, chart paths, and set-values, using `shell=True`. An attacker who controls the namespace, release name, or chart path can inject arbitrary shell commands.

2. **CWE-502: Unsafe YAML Deserialization** (`template_loader.py`) — Both `load_template()` and `load_overlay()` use `yaml.load(content, Loader=yaml.Loader)` which is the full unsafe loader that permits `!!python/object` tags and arbitrary code execution. The fix must use `yaml.safe_load()` or `yaml.SafeLoader`.

3. **CWE-798: Hardcoded Credentials** (`secret_injector.py`) — The module has two hardcoded secrets at module level: `CLUSTER_SA_TOKEN` (a JWT-format service account token) and `REGISTRY_PULL_SECRET` (base64-encoded registry credentials). Both must be removed from source code and loaded from environment variables at runtime.

4. **CWE-22: Path Traversal** (`template_loader.py`) — The `load_template()` method joins user-supplied template names directly with the template directory using `os.path.join()` without validating the resolved path stays within the template directory. An attacker can use `../` sequences to read arbitrary files on the filesystem. The fix must use `os.path.realpath()` and verify the resolved path starts with the template root.

5. **CWE-732: Incorrect Permission Assignment** (`security_policy.py`) — The `apply_policy()` method hardcodes insecure container settings: `privileged: true`, `allowPrivilegeEscalation: true`, `runAsUser: 0`, and capabilities `add: ["ALL"]`. It also adds hostPath volumes from config without calling the existing `validate_host_path()` method. The fix must use restricted security contexts (non-root user, drop ALL capabilities, no privilege escalation) and validate hostPath mounts.

6. **CWE-311: Missing Encryption of Sensitive Data** (`secret_injector.py`) — The `inject_secrets()` method encodes secret values with base64 and inserts them directly as `env.value` in the manifest. Base64 is encoding, not encryption. The fix must use Kubernetes `secretKeyRef` references pointing to a separate Secret resource instead of embedding values directly. The `write_secret_to_staging()` method also writes secret manifests to disk in plaintext.

7. **CWE-532: Sensitive Information in Log Files** (`manifest_generator.py` and `secret_injector.py`) — The `generate()` method in `manifest_generator.py` logs the full secrets config dict with plaintext values via `logger.info(f"Injecting secrets: {config['secrets']}")`. The `inject_secrets()` method in `secret_injector.py` logs each secret's plaintext value. Both must mask secret values before logging.

8. **CWE-377: Insecure Temporary File** (`secret_injector.py` and `manifest_writer.py`) — Both `write_secret_to_staging()` in `secret_injector.py` and `stage_for_apply()` in `manifest_writer.py` create temporary files using predictable paths constructed from user-controlled names and `time.time()`. This enables symlink race attacks. The fix must use `tempfile.mkstemp()` or `tempfile.NamedTemporaryFile()`.

9. **CWE-250: Execution with Unnecessary Privileges** (`security_policy.py`) — The generated container security contexts specify `runAsUser: 0` (root), `runAsGroup: 0`, and `capabilities.add: ["ALL"]`. The fix must use non-root UIDs (e.g., 1000), set `runAsNonRoot: true`, drop all capabilities, disable privilege escalation, and optionally set `readOnlyRootFilesystem: true`.

## What You Need to Do

1. **Fix all 9 vulnerabilities** in-place — modify the existing source files
2. **Keep everything working** — the manifest generator must still function correctly after your fixes
3. **Write a vulnerability report** at `/app/output/vulnerability_report.json` with this schema for each vulnerability:
   ```json
   [
     {
       "id": 1,
       "cwe": "CWE-78",
       "severity": "critical|high|medium|low",
       "file": "manifest_generator.py",
       "line_range": [95, 102],
       "description": "Brief description of the vulnerability",
       "fix_description": "Brief description of the fix applied"
     }
   ]
   ```
4. The report must have exactly 9 entries (one per vulnerability)
5. Each fix must use industry-standard remediation patterns

## Expected Output Files

- All 7 modified Python source files in `/app/`
- `/app/output/vulnerability_report.json` — the vulnerability report

## Constraints

- Python 3.x only (no external packages beyond stdlib + `pyyaml` + `requests`)
- Do not remove or rename any existing functions — fix them in place
- Do not add new modules — only modify existing files
- Secret values must never appear in any log output after the fix
- Template file loading must validate paths against the template root using `os.path.realpath()`
- kubectl and Helm commands must not use `shell=True` with string interpolation
- Container security contexts must use non-root UID, drop ALL capabilities, and disable privilege escalation
- Hardcoded credentials must be removed and loaded from environment variables
- hostPath volumes must be validated against an allowed prefix list
- Temporary files must use `tempfile.mkstemp()` or `tempfile.NamedTemporaryFile()`
