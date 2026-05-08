"""
Test suite for Signal Processing Pipeline Security Remediation.
Validates that all 9 security vulnerabilities have been properly fixed
while preserving scientific functionality.
"""

import os
import sys
import re
import math
import importlib
import json
import tempfile
import csv

sys.path.insert(0, '/app')


def get_non_comment_lines(filepath):
    """Read a Python file and return non-comment, non-docstring lines."""
    with open(filepath, 'r') as f:
        source = f.read()
    lines = []
    in_docstring = False
    docstring_char = None
    for line in source.split('\n'):
        stripped = line.strip()
        if not in_docstring:
            if stripped.startswith('#'):
                continue
            if stripped.startswith('"""') or stripped.startswith("'''"):
                docstring_char = stripped[:3]
                if stripped.count(docstring_char) >= 2 and len(stripped) > 3:
                    continue
                in_docstring = True
                continue
            lines.append(line)
        else:
            if docstring_char in stripped:
                in_docstring = False
            continue
    return '\n'.join(lines)


# ============================================================
# Vuln 1: transform_engine.py - eval() removal (CWE-94)
# ============================================================

def test_transform_engine_no_eval():
    """transform_engine.py must not use eval() or exec() on user input."""
    src = get_non_comment_lines('/app/dsp/transform_engine.py')
    assert 'eval(' not in src, "transform_engine.py still contains eval()"
    assert 'exec(' not in src, "transform_engine.py still contains exec()"


def test_transform_engine_valid_expression():
    """Safe evaluator correctly computes 'x * sin(2 * pi * t * 10)' on sample data."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.ones(10)
    result = apply_custom_transform(data, "x * sin(2 * pi * t * 10)", sample_rate=100.0)
    assert isinstance(result, np.ndarray), "Must return numpy array"
    assert len(result) == 10, f"Expected 10 samples, got {len(result)}"

    # Verify first sample: x=1, t=0, sin(0)=0 -> result=0
    assert abs(result[0] - 0.0) < 1e-10, f"Sample 0: expected ~0.0, got {result[0]}"


def test_transform_engine_arithmetic():
    """Safe evaluator handles arithmetic: 'x**2 + 3*x - 1'."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([2.0, 3.0, 4.0])
    result = apply_custom_transform(data, "x**2 + 3*x - 1", sample_rate=1.0)
    expected = [2**2 + 3*2 - 1, 3**2 + 3*3 - 1, 4**2 + 3*4 - 1]
    for i in range(3):
        assert abs(result[i] - expected[i]) < 1e-10, \
            f"Sample {i}: expected {expected[i]}, got {result[i]}"


def test_transform_engine_math_functions():
    """Safe evaluator handles cos, exp, log, sqrt, abs."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([1.0])
    result = apply_custom_transform(data, "cos(x) + exp(x) + log(x) + sqrt(x)", sample_rate=1.0)
    expected = math.cos(1.0) + math.exp(1.0) + math.log(1.0) + math.sqrt(1.0)
    assert abs(result[0] - expected) < 1e-10, f"Expected ~{expected}, got {result[0]}"


def test_transform_engine_variables():
    """Safe evaluator handles all variables: x, t, i, n, fs."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([5.0, 10.0])
    # x=5, t=0/100=0, i=0, n=2, fs=100
    result = apply_custom_transform(data, "x + t + i + n + fs", sample_rate=100.0)
    expected_0 = 5.0 + 0.0 + 0 + 2 + 100.0
    assert abs(result[0] - expected_0) < 1e-10, f"Expected {expected_0}, got {result[0]}"


def test_transform_engine_rejects_import():
    """Safe evaluator rejects __import__('os').system('id')."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([1.0])
    try:
        apply_custom_transform(data, "__import__('os').system('id')", sample_rate=1.0)
        assert False, "Should have raised an exception for import attempt"
    except (ValueError, TypeError, SyntaxError, NameError, KeyError):
        pass


def test_transform_engine_rejects_lambda():
    """Safe evaluator rejects lambda expressions."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([1.0])
    try:
        apply_custom_transform(data, "(lambda: None)()", sample_rate=1.0)
        assert False, "Should have raised an exception for lambda"
    except (ValueError, TypeError, SyntaxError, NameError, KeyError):
        pass


def test_transform_engine_rejects_attribute_access():
    """Safe evaluator rejects attribute access like x.__class__."""
    import numpy as np
    from dsp.transform_engine import apply_custom_transform

    data = np.array([1.0])
    try:
        apply_custom_transform(data, "x.__class__.__bases__", sample_rate=1.0)
        assert False, "Should have raised an exception for attribute access"
    except (ValueError, TypeError, SyntaxError, NameError, AttributeError, KeyError):
        pass


# ============================================================
# Vuln 2: waveform_io.py - pickle removal (CWE-502)
# ============================================================

def test_waveform_io_no_pickle_load():
    """waveform_io.py load_cached_spectrogram must not use pickle.load."""
    src = get_non_comment_lines('/app/dsp/waveform_io.py')
    assert 'pickle.load(' not in src, "waveform_io.py still uses pickle.load()"
    assert 'pickle.loads(' not in src, "waveform_io.py still uses pickle.loads()"


def test_waveform_io_no_pickle_import():
    """waveform_io.py should not import pickle at all."""
    src = get_non_comment_lines('/app/dsp/waveform_io.py')
    assert 'import pickle' not in src, "waveform_io.py still imports pickle"


def test_waveform_io_spectrogram_roundtrip():
    """load_cached_spectrogram returns dict with times, frequencies, Sxx arrays."""
    import numpy as np
    from dsp.waveform_io import save_cached_spectrogram, load_cached_spectrogram

    times = np.array([0.0, 0.1, 0.2])
    freqs = np.array([0.0, 50.0, 100.0, 150.0])
    Sxx = np.random.rand(4, 3)

    tmpdir = tempfile.mkdtemp()
    save_path = os.path.join(tmpdir, "test_spec.npz")
    save_cached_spectrogram({'times': times, 'frequencies': freqs, 'Sxx': Sxx}, save_path)

    result = load_cached_spectrogram(save_path)
    assert isinstance(result, dict), "Must return a dict"
    assert 'times' in result and 'frequencies' in result and 'Sxx' in result, \
        "Must have times, frequencies, Sxx keys"
    assert np.allclose(result['times'], times), "Times mismatch"
    assert np.allclose(result['frequencies'], freqs), "Frequencies mismatch"
    assert np.allclose(result['Sxx'], Sxx), "Sxx mismatch"


# ============================================================
# Vuln 3: waveform_io.py - path traversal fix (CWE-22)
# ============================================================

def test_waveform_io_path_traversal_blocked():
    """export_waveform rejects paths outside /app/output/."""
    import numpy as np
    from dsp.waveform_io import export_waveform

    data = np.array([1.0, 2.0, 3.0])
    try:
        export_waveform(data, "../../etc/cron.d/malicious", format='csv')
        assert False, "Should have raised ValueError for path traversal"
    except (ValueError, PermissionError):
        pass


def test_waveform_io_path_traversal_dotdot():
    """export_waveform rejects paths with .. traversal."""
    import numpy as np
    from dsp.waveform_io import export_waveform

    data = np.array([1.0, 2.0])
    try:
        export_waveform(data, "/app/output/../../../tmp/evil.csv", format='csv')
        assert False, "Should have raised ValueError for path traversal via .."
    except (ValueError, PermissionError):
        pass


def test_waveform_io_valid_export():
    """export_waveform works for valid paths within /app/output/."""
    import numpy as np
    from dsp.waveform_io import export_waveform

    data = np.array([1.0, 2.0, 3.0])
    test_path = "/app/output/test_export_valid.csv"
    export_waveform(data, test_path, format='csv')
    assert os.path.exists(test_path), "File should be created at valid path"
    os.remove(test_path)


def test_waveform_io_absolute_path_outside():
    """export_waveform rejects absolute paths outside /app/output/."""
    import numpy as np
    from dsp.waveform_io import export_waveform

    data = np.array([1.0])
    try:
        export_waveform(data, "/tmp/evil_output.csv", format='csv')
        assert False, "Should have raised ValueError for path outside /app/output/"
    except (ValueError, PermissionError):
        pass


# ============================================================
# Vuln 4: pipeline_config.py - safe YAML loading (CWE-502)
# ============================================================

def test_pipeline_config_safe_yaml():
    """pipeline_config.py must use yaml.safe_load, not yaml.load with unsafe Loader."""
    src = get_non_comment_lines('/app/dsp/pipeline_config.py')
    has_unsafe = False
    if 'yaml.load(' in src:
        for line in src.split('\n'):
            stripped = line.strip()
            if 'yaml.load(' in stripped:
                if 'yaml.SafeLoader' not in stripped and 'safe_load' not in stripped:
                    has_unsafe = True
                    break
    if has_unsafe:
        assert False, "pipeline_config.py uses yaml.load without SafeLoader"

    assert 'yaml.Loader' not in src or 'SafeLoader' in src, \
        "pipeline_config.py references yaml.Loader (unsafe)"
    assert 'yaml.UnsafeLoader' not in src, \
        "pipeline_config.py references yaml.UnsafeLoader"
    assert 'yaml.FullLoader' not in src, \
        "pipeline_config.py references yaml.FullLoader"


def test_pipeline_config_loads_default():
    """pipeline_config loads default_config.yaml successfully."""
    from dsp.pipeline_config import load_pipeline_config
    config = load_pipeline_config('/app/config/default_config.yaml')
    assert isinstance(config, dict), "Config should be a dict"
    assert 'pipeline' in config, "Config should have 'pipeline' section"
    assert 'output' in config, "Config should have 'output' section"


def test_pipeline_config_validation():
    """Config validation catches missing required sections."""
    from dsp.pipeline_config import validate_pipeline_config
    is_valid, errors = validate_pipeline_config({})
    assert not is_valid, "Empty config should be invalid"
    assert len(errors) > 0, "Should report errors for missing sections"


# ============================================================
# Vuln 5: spectral_analyzer.py - secure random (CWE-330)
# ============================================================

def test_spectral_analyzer_no_insecure_random_in_bootstrap():
    """estimate_noise_floor bootstrap must not use random.seed or random.randint."""
    src = get_non_comment_lines('/app/dsp/spectral_analyzer.py')

    # Extract the estimate_noise_floor function body
    lines = src.split('\n')
    in_func = False
    func_lines = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('def estimate_noise_floor'):
            in_func = True
            func_lines.append(line)
            continue
        if in_func:
            if stripped and not line.startswith(' ') and not line.startswith('\t'):
                if stripped.startswith('def ') or stripped.startswith('class '):
                    break
            func_lines.append(line)

    func_src = '\n'.join(func_lines)

    assert 'random.seed(' not in func_src, \
        "estimate_noise_floor still uses random.seed() (insecure)"
    assert 'random.randint(' not in func_src, \
        "estimate_noise_floor still uses random.randint() (insecure)"


def test_spectral_analyzer_secure_random_source():
    """estimate_noise_floor bootstrap uses secrets or os.urandom."""
    src = get_non_comment_lines('/app/dsp/spectral_analyzer.py')

    # Check for secure random imports/usage
    has_secure = ('secrets' in src or 'os.urandom' in src or
                  'SystemRandom' in src or 'secrets.token' in src)
    assert has_secure, \
        "spectral_analyzer.py must use secrets or os.urandom for bootstrap resampling"


def test_spectral_analyzer_bootstrap_works():
    """estimate_noise_floor with bootstrap method returns valid results."""
    import numpy as np
    from dsp.spectral_analyzer import estimate_noise_floor

    np.random.seed(42)
    data = np.random.randn(1024)
    result = estimate_noise_floor(data, 1000.0, method='bootstrap')

    assert 'noise_floor_db' in result, "Must return noise_floor_db"
    assert 'confidence_interval' in result, "Must return confidence_interval"
    assert isinstance(result['noise_floor_db'], float), "noise_floor_db must be float"
    ci = result['confidence_interval']
    assert ci[0] < ci[1], "CI lower bound must be less than upper bound"


def test_spectral_analyzer_median_unchanged():
    """estimate_noise_floor median method still works correctly."""
    import numpy as np
    from dsp.spectral_analyzer import estimate_noise_floor

    np.random.seed(42)
    data = np.random.randn(512)
    result = estimate_noise_floor(data, 1000.0, method='median')

    assert 'noise_floor_db' in result, "Must return noise_floor_db"
    assert isinstance(result['noise_floor_db'], float), "noise_floor_db must be float"


# ============================================================
# Vuln 6: batch_runner.py - command injection fix (CWE-78)
# ============================================================

def test_batch_runner_no_os_system():
    """batch_runner.py must not use os.system() for shell commands."""
    src = get_non_comment_lines('/app/dsp/batch_runner.py')
    assert 'os.system(' not in src, "batch_runner.py still uses os.system()"


def test_batch_runner_no_shell_true():
    """batch_runner.py must not use shell=True in subprocess calls."""
    src = get_non_comment_lines('/app/dsp/batch_runner.py')
    assert 'shell=True' not in src, "batch_runner.py uses shell=True"


def test_batch_runner_convert_rejects_metacharacters():
    """convert_output_format rejects paths with shell metacharacters."""
    from dsp.batch_runner import convert_output_format
    try:
        convert_output_format("test.csv", "; rm -rf /;.csv", "csv")
        assert False, "Should have raised ValueError for malicious path"
    except (ValueError, TypeError):
        pass


def test_batch_runner_convert_rejects_backtick():
    """convert_output_format rejects paths with backticks."""
    from dsp.batch_runner import convert_output_format
    try:
        convert_output_format("test.csv", "`id`.csv", "csv")
        assert False, "Should have raised ValueError for backtick in path"
    except (ValueError, TypeError):
        pass


# ============================================================
# Vuln 7: batch_runner.py - template injection fix (CWE-1336)
# ============================================================

def test_batch_runner_no_str_format_in_report():
    """generate_batch_report must not use .format() with user-controlled template."""
    src = get_non_comment_lines('/app/dsp/batch_runner.py')

    lines = src.split('\n')
    in_func = False
    func_lines = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('def generate_batch_report'):
            in_func = True
            func_lines.append(line)
            continue
        if in_func:
            if stripped and not line.startswith(' ') and not line.startswith('\t'):
                if stripped.startswith('def ') or stripped.startswith('class '):
                    break
            func_lines.append(line)

    func_src = '\n'.join(func_lines)
    assert '.format(' not in func_src, \
        "generate_batch_report still uses .format() (template injection risk)"


def test_batch_runner_report_safe_substitution():
    """generate_batch_report uses safe substitution for template variables."""
    from dsp.batch_runner import generate_batch_report

    results = [{'input': 'test.csv', 'status': 'success', 'sample_rate': 1000,
                'n_samples': 100, 'peak_frequencies': [50.0]}]
    report = generate_batch_report(
        results,
        "Report: $method filter, cutoff=$cutoff Hz",
        {'method': 'lowpass', 'cutoff': '200'},
        "/app/output/test_report.md"
    )
    assert 'lowpass' in report, f"Expected 'lowpass' in report"
    assert '200' in report, f"Expected '200' in report"

    # Cleanup
    if os.path.exists("/app/output/test_report.md"):
        os.remove("/app/output/test_report.md")


def test_batch_runner_report_rejects_attribute_access():
    """generate_batch_report does not allow attribute access via template."""
    from dsp.batch_runner import generate_batch_report

    results = [{'input': 'test.csv', 'status': 'success', 'sample_rate': 1000,
                'n_samples': 100, 'peak_frequencies': []}]

    # With str.format(), "{params.__class__}" would resolve to "<class 'str'>"
    # With safe_substitute, "$params" resolves to "test" and ".__class__" stays literal
    # The key check: the report must NOT contain resolved Python object representations
    report = generate_batch_report(
        results,
        "${params}.__class__.__init__.__globals__",
        {'params': 'test'},
        "/app/output/test_report_inject.md"
    )
    # str.format would resolve {params.__class__} to <class 'str'>
    # safe_substitute just gives "test.__class__.__init__.__globals__" (literal)
    assert "<class" not in report, \
        "Template injection: attribute access resolved to Python class repr"
    assert "mappingproxy" not in report, \
        "Template injection: __globals__ resolved to actual globals dict"

    # Cleanup
    if os.path.exists("/app/output/test_report_inject.md"):
        os.remove("/app/output/test_report_inject.md")


# ============================================================
# Vuln 8: remote_calibration.py - SSRF fix (CWE-918)
# ============================================================

def test_remote_calibration_rejects_file_scheme():
    """fetch_calibration_data rejects file:// URLs."""
    from dsp.remote_calibration import fetch_calibration_data
    try:
        fetch_calibration_data("file:///etc/passwd")
        assert False, "Should reject file:// URLs"
    except (ValueError, PermissionError):
        pass


def test_remote_calibration_rejects_http():
    """fetch_calibration_data rejects plain http:// URLs."""
    from dsp.remote_calibration import fetch_calibration_data
    try:
        fetch_calibration_data("http://example.com/data.csv")
        assert False, "Should reject http:// URLs"
    except ValueError:
        pass


def test_remote_calibration_rejects_internal_ip():
    """fetch_calibration_data rejects URLs resolving to private IP ranges."""
    from dsp.remote_calibration import fetch_calibration_data
    for url in [
        "https://127.0.0.1/data",
        "https://10.0.0.1/data",
        "https://172.16.0.1/data",
        "https://192.168.1.1/data",
        "https://169.254.169.254/latest/meta-data/"
    ]:
        try:
            fetch_calibration_data(url)
            assert False, f"Should reject internal IP URL: {url}"
        except (ValueError, OSError):
            pass


def test_remote_calibration_source_has_validation():
    """remote_calibration.py fetch_calibration_data must validate URL before fetching."""
    src = get_non_comment_lines('/app/dsp/remote_calibration.py')

    lines = src.split('\n')
    in_func = False
    func_lines = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('def fetch_calibration_data'):
            in_func = True
            func_lines.append(line)
            continue
        if in_func:
            if stripped and not line.startswith(' ') and not line.startswith('\t'):
                if stripped.startswith('def ') or stripped.startswith('class '):
                    break
            func_lines.append(line)

    func_src = '\n'.join(func_lines)

    has_validation = ('urlparse' in func_src or 'urllib.parse' in func_src or
                      'scheme' in func_src or 'ipaddress' in func_src or
                      'is_private' in func_src or '_validate_url' in func_src)
    assert has_validation, "fetch_calibration_data must validate URL scheme and IP before fetching"


# ============================================================
# Vuln 9: signal_processor.py - hardcoded credentials (CWE-798)
# ============================================================

def test_signal_processor_no_hardcoded_key():
    """signal_processor.py must not contain hardcoded API key strings."""
    src = get_non_comment_lines('/app/dsp/signal_processor.py')
    assert 'sk-dsp-' not in src, "signal_processor.py still contains hardcoded API key prefix 'sk-dsp-'"

    key_pattern = re.compile(r'["\']sk-[a-zA-Z0-9]{10,}["\']')
    assert not key_pattern.search(src), "signal_processor.py contains hardcoded API key pattern"


def test_signal_processor_uses_env_var():
    """signal_processor.py reads API key from CLOUD_DSP_API_KEY environment variable."""
    src = get_non_comment_lines('/app/dsp/signal_processor.py')
    assert 'CLOUD_DSP_API_KEY' in src, \
        "signal_processor.py must reference CLOUD_DSP_API_KEY environment variable"


def test_signal_processor_raises_without_env():
    """cloud_dsp_process raises RuntimeError when CLOUD_DSP_API_KEY is not set."""
    import numpy as np
    from dsp.signal_processor import cloud_dsp_process

    old_val = os.environ.pop('CLOUD_DSP_API_KEY', None)
    try:
        cloud_dsp_process(np.array([1.0, 2.0, 3.0]))
        assert False, "Should raise RuntimeError when API key not set"
    except RuntimeError:
        pass
    finally:
        if old_val is not None:
            os.environ['CLOUD_DSP_API_KEY'] = old_val


# ============================================================
# Functional correctness tests
# ============================================================

def test_all_modules_importable():
    """All 7 dsp modules must be importable without errors."""
    modules = [
        'dsp.signal_processor',
        'dsp.spectral_analyzer',
        'dsp.waveform_io',
        'dsp.transform_engine',
        'dsp.pipeline_config',
        'dsp.batch_runner',
        'dsp.remote_calibration',
    ]
    for mod_name in modules:
        try:
            mod = importlib.import_module(mod_name)
            assert mod is not None, f"Module {mod_name} imported as None"
        except ImportError as e:
            assert False, f"Failed to import {mod_name}: {e}"


def test_fir_filter_design():
    """FIR filter design produces correct number of taps."""
    from dsp.signal_processor import design_fir_filter
    coeffs = design_fir_filter(100, 1000, num_taps=51)
    assert len(coeffs) == 51, f"Expected 51 taps, got {len(coeffs)}"


def test_fft_analysis():
    """FFT analysis detects a known frequency component."""
    import numpy as np
    from dsp.spectral_analyzer import compute_fft

    sample_rate = 1000.0
    t = np.arange(0, 1.0, 1.0/sample_rate)
    signal = np.sin(2 * np.pi * 50 * t)

    result = compute_fft(signal, sample_rate, window='rectangular')
    freqs = result['frequencies']
    mags = result['magnitudes']

    peak_idx = np.argmax(mags[1:]) + 1  # skip DC
    peak_freq = freqs[peak_idx]
    assert abs(peak_freq - 50.0) < 2.0, f"Expected peak near 50 Hz, got {peak_freq}"


def test_csv_signal_load():
    """waveform_io can load sample_signal.csv."""
    from dsp.waveform_io import load_csv_signal
    result = load_csv_signal('/app/data/sample_signal.csv')
    assert 'time' in result and 'amplitude' in result, "Must return time and amplitude"
    assert len(result['time']) > 0, "Must have at least one sample"
    assert len(result['time']) == len(result['amplitude']), "Time and amplitude length mismatch"


def test_hilbert_transform():
    """Hilbert transform produces valid analytic signal."""
    import numpy as np
    from dsp.transform_engine import apply_hilbert_transform

    t = np.linspace(0, 1, 1000)
    signal = np.sin(2 * np.pi * 10 * t)
    result = apply_hilbert_transform(signal)

    assert 'analytic_signal' in result, "Must return analytic_signal"
    assert 'envelope' in result, "Must return envelope"
    # Envelope of a pure sine should be approximately 1.0 in steady state
    assert np.mean(result['envelope'][100:900]) > 0.8, "Envelope should be close to 1.0"


def test_no_security_todos():
    """No TODO/FIXME comments referencing security issues remain."""
    for module_file in ['signal_processor.py', 'spectral_analyzer.py', 'waveform_io.py',
                        'transform_engine.py', 'pipeline_config.py',
                        'batch_runner.py', 'remote_calibration.py']:
        filepath = f'/app/dsp/{module_file}'
        if os.path.exists(filepath):
            with open(filepath, 'r') as f:
                content = f.read()
            for line_num, line in enumerate(content.split('\n'), 1):
                stripped = line.strip()
                if stripped.startswith('#'):
                    upper = stripped.upper()
                    if 'VULNERABILITY' in upper and 'FIX' not in upper and 'FIXED' not in upper:
                        assert False, \
                            f"{module_file}:{line_num} has unfixed vulnerability comment: {stripped}"


def test_no_new_dependencies():
    """Fixes only use standard library + numpy + scipy + yaml."""
    allowed_imports = {
        'os', 'sys', 're', 'math', 'json', 'csv', 'string', 'ast',
        'hashlib', 'tempfile', 'subprocess', 'secrets', 'ipaddress',
        'urllib', 'urllib.request', 'urllib.parse', 'argparse',
        'importlib', 'pathlib', 'socket', 'struct', 'operator',
        'numpy', 'np', 'scipy', 'yaml', 'random',
    }

    for module_file in ['signal_processor.py', 'spectral_analyzer.py', 'waveform_io.py',
                        'transform_engine.py', 'pipeline_config.py',
                        'batch_runner.py', 'remote_calibration.py']:
        filepath = f'/app/dsp/{module_file}'
        if os.path.exists(filepath):
            with open(filepath, 'r') as f:
                for line in f:
                    stripped = line.strip()
                    if stripped.startswith('import ') or stripped.startswith('from '):
                        parts = stripped.split()
                        if parts[0] == 'import':
                            mod = parts[1].split('.')[0].split(',')[0]
                        else:
                            mod = parts[1].split('.')[0]
                        # Skip relative imports (from . import ...) and dsp package
                        if mod and mod not in allowed_imports and mod != 'dsp' and mod != '.':
                            assert False, \
                                f"Disallowed import '{mod}' in {module_file}"


# ============================================================
# Main runner
# ============================================================

if __name__ == '__main__':
    test_functions = [v for k, v in sorted(globals().items()) if k.startswith('test_')]
    passed = 0
    failed = 0
    errors = []

    for test_func in test_functions:
        name = test_func.__name__
        try:
            test_func()
            passed += 1
            print(f"  PASS: {name}")
        except Exception as e:
            failed += 1
            errors.append((name, str(e)))
            print(f"  FAIL: {name}: {e}")

    total = passed + failed
    print(f"\n{'='*60}")
    print(f"Results: {passed}/{total} passed, {failed} failed")

    if errors:
        print("\nFailed tests:")
        for name, err in errors:
            print(f"  - {name}: {err}")

    print(f"\nReward: {'1' if failed == 0 else '0'}")
