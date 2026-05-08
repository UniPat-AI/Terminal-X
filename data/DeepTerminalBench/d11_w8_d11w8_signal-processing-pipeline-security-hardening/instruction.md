# Signal Processing Pipeline Security Remediation

The team's signal processing pipeline at `/app/` just got flagged in a security scan. There are **9 confirmed vulnerabilities** spread across 7 modules — the pipeline does digital signal filtering (FIR/IIR), FFT spectral analysis, waveform I/O, mathematical transforms, batch processing, and remote calibration data fetching.

Fix all 9 issues listed below without breaking the DSP functionality. All function signatures and numerical outputs need to stay the same.

## Codebase Structure

```
/app/
├── dsp/
│   ├── __init__.py
│   ├── signal_processor.py       # Digital signal filtering (FIR/IIR)
│   ├── spectral_analyzer.py      # FFT-based spectral analysis and PSD
│   ├── waveform_io.py            # Loads/saves waveform data (WAV, CSV, binary)
│   ├── transform_engine.py       # Mathematical transforms (Fourier, wavelet, Hilbert)
│   ├── pipeline_config.py        # Pipeline configuration from YAML files
│   ├── batch_runner.py           # Batch processing of multiple signal files
│   └── remote_calibration.py     # Fetches calibration data from remote servers
├── config/
│   └── default_config.yaml       # Default pipeline parameters
├── data/
│   └── sample_signal.csv         # Sample signal data
└── main.py                       # CLI entry point
```

## Module Descriptions

### 1. `signal_processor.py`
Provides digital signal filtering capabilities including FIR and IIR filter design (Butterworth, Chebyshev, Bessel) and application. Contains a cloud DSP service integration for advanced operations.

### 2. `spectral_analyzer.py`
Provides FFT-based spectral analysis, power spectral density via Welch's method, spectrogram generation, noise floor estimation with bootstrap resampling, peak detection, and THD computation.

### 3. `waveform_io.py`
Handles loading and saving waveform data in WAV, CSV, and raw binary formats. Supports cached spectrogram loading and flexible waveform export.

### 4. `transform_engine.py`
Applies mathematical transforms to signals: discrete Fourier transform, inverse FFT, Hilbert transform for analytic signal computation, user-defined custom transforms, continuous wavelet transform, and envelope spectrum analysis.

### 5. `pipeline_config.py`
Loads processing pipeline configuration from YAML files. Supports environment variable interpolation, configuration inheritance via includes, and parameter validation.

### 6. `batch_runner.py`
Batch processes multiple signal files with configurable output paths. Includes file format conversion, summary report generation, and signal file discovery.

### 7. `remote_calibration.py`
Fetches calibration data from remote instrument servers. Downloads calibration curves, frequency response data, and instrument metadata.

## The 9 Vulnerabilities

Each vulnerability falls under a well-known CWE category. You must fix **all 9**:

| # | Module | Vulnerability Type | CWE |
|---|--------|--------------------|-----|
| 1 | transform_engine.py | **Code Injection via `eval()`** | CWE-94 |
| 2 | waveform_io.py | **Unsafe Deserialization (pickle)** | CWE-502 |
| 3 | waveform_io.py | **Path Traversal** in waveform export path | CWE-22 |
| 4 | pipeline_config.py | **Unsafe YAML Loading** (`yaml.load` without SafeLoader) | CWE-502 |
| 5 | spectral_analyzer.py | **Insecure Random** for noise floor bootstrap seed | CWE-330 |
| 6 | batch_runner.py | **Command Injection** in file format conversion | CWE-78 |
| 7 | batch_runner.py | **Template Injection** in batch report title formatting | CWE-1336 |
| 8 | remote_calibration.py | **SSRF** via unrestricted URL fetching | CWE-918 |
| 9 | signal_processor.py | **Hardcoded Credentials** (API key for cloud DSP service) | CWE-798 |

## Detailed Vulnerability Descriptions and Fix Requirements

### Vuln 1: Code Injection via `eval()` in `transform_engine.py`
The `apply_custom_transform(data, expression_str, sample_rate)` function uses `eval()` to execute user-supplied mathematical expressions for signal processing. An attacker could pass `"__import__('os').system('rm -rf /')"` as an expression.

**Required Fix**: Replace `eval()` with a safe AST-based expression evaluator. Use `ast.parse()` in 'eval' mode and implement a restricted evaluator that only allows:
- Arithmetic operators: `+`, `-`, `*`, `/`, `**`, `%`
- Math functions: `sin`, `cos`, `tan`, `exp`, `log`, `sqrt`, `abs`
- Constants: `pi`, `e`
- Variables: `x` (sample value), `t` (time), `i` (index), `n` (total samples), `fs` (sample rate)
- Numeric constants

The safe evaluator must reject any other AST node types (function calls to non-whitelisted functions, attribute access, imports, lambda, etc.).

### Vuln 2: Unsafe Deserialization in `waveform_io.py`
The `load_cached_spectrogram(filepath)` function uses `pickle.load()` to load cached spectrograms. Malicious `.dat` files can execute arbitrary code during unpickling.

**Required Fix**: Replace `pickle` with `numpy.load()` using `allow_pickle=False`. The function must return a dict with keys `'times'`, `'frequencies'`, `'Sxx'` containing numpy arrays (matching the output format of `save_cached_spectrogram`).

### Vuln 3: Path Traversal in `waveform_io.py`
The `export_waveform(data, output_path, format)` function writes waveform data to `output_path` without any path validation. An attacker could specify `"../../etc/cron.d/malicious"` as the path.

**Required Fix**: Validate that the resolved absolute path of `output_path` is within the allowed output directory (`/app/output/`). Use `os.path.realpath()` to resolve symlinks before checking. Raise `ValueError` if the path escapes the allowed directory.

### Vuln 4: Unsafe YAML Loading in `pipeline_config.py`
The `load_pipeline_config(config_path)` function uses `yaml.load(f, Loader=yaml.Loader)` which supports arbitrary Python object instantiation via `!!python/object` tags.

**Required Fix**: Use `yaml.safe_load()` instead. Ensure all configuration values remain parseable under SafeLoader.

### Vuln 5: Insecure Random in `spectral_analyzer.py`
The `estimate_noise_floor()` function's bootstrap method uses `random.seed(42)` with `random.randint()` for resampling. For security-sensitive noise floor estimation (e.g., cryptographic signal analysis), this is predictable.

**Required Fix**: Use `secrets.SystemRandom()` or `os.urandom`-based random for the bootstrap resampling. The bootstrap method must use a cryptographically secure random source. Keep the function signature and return type identical.

### Vuln 6: Command Injection in `batch_runner.py`
The `convert_output_format(input_path, output_path, target_format)` function uses `os.system()` to execute a shell command with user-controlled paths, allowing command injection.

**Required Fix**: Replace `os.system()` with `subprocess.run()` using a list of arguments (no `shell=True`). Validate that `input_path` and `output_path` contain only safe characters (alphanumeric, hyphens, underscores, dots, forward slashes). Raise `ValueError` for paths with shell metacharacters.

### Vuln 7: Template Injection in `batch_runner.py`
The `generate_batch_report()` function uses Python's `str.format()` with user-controlled `report_title_template`. An attacker could use `"{params.__class__.__init__.__globals__}"` to access internal Python objects and leak sensitive data.

**Required Fix**: Replace `str.format()` with `string.Template.safe_substitute()` which only supports `$variable` substitution and does not allow attribute access or arbitrary Python expressions.

### Vuln 8: SSRF in `remote_calibration.py`
The `fetch_calibration_data(url)` function uses `urllib.request.urlopen(url)` without any URL validation, allowing `file:///etc/passwd` or access to internal network addresses.

**Required Fix**: Implement URL validation:
- Only allow `https://` scheme (reject `http://`, `file://`, `ftp://`, etc.)
- Resolve hostname and reject private/internal IP ranges (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8, 169.254.0.0/16) using the `ipaddress` module
- Raise `ValueError` for disallowed URLs

### Vuln 9: Hardcoded Credentials in `signal_processor.py`
The module contains a hardcoded API key `CLOUD_DSP_API_KEY = "sk-dsp-7f3a9b2e4d1c6h8k5m0n3p7q9r2s4t6u"` used in `cloud_dsp_process()` to authenticate with a cloud DSP service.

**Required Fix**: Read the API key from environment variable `CLOUD_DSP_API_KEY` using `os.environ.get()`. If the variable is not set, raise a descriptive `RuntimeError` instead of using a hardcoded value. Remove the hardcoded key string entirely from the source code.

## Constraints

- All fixes must preserve the module's scientific functionality (function signatures, return types, numerical correctness)
- Do not rename functions or change the module structure
- Each module must remain importable without errors after fixes
- The `main.py` CLI must still work: `python3 /app/main.py --config /app/config/default_config.yaml`
- The safe expression evaluator must produce numerically identical results to the original `eval()` for valid mathematical expressions
- Waveform I/O must remain compatible with existing CSV and binary formats
- Spectral analysis functions must produce identical results for non-bootstrap methods
- Only use Python standard library modules plus numpy, scipy, and yaml (already present)
