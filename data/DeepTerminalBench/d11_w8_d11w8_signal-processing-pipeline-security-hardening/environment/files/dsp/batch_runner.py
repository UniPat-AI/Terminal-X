"""
Batch Runner Module
Batch processes multiple signal files with configurable output paths.
Supports parallel processing of signal files and report generation.
"""

import os
import re
import string
import json
import numpy as np

from . import signal_processor
from . import spectral_analyzer
from . import waveform_io


def batch_process_signals(input_files, output_dir, config):
    """Process multiple signal files according to pipeline configuration.

    Args:
        input_files: List of input file paths.
        output_dir: Directory for output files.
        config: Pipeline configuration dict.

    Returns:
        list of result dicts, one per input file.
    """
    results = []

    for filepath in input_files:
        try:
            result = _process_single_file(filepath, output_dir, config)
            results.append(result)
        except Exception as e:
            results.append({
                'input': filepath,
                'status': 'error',
                'error': str(e),
            })

    return results


def _process_single_file(filepath, output_dir, config):
    """Process a single signal file."""
    ext = os.path.splitext(filepath)[1].lower()

    if ext == '.csv':
        signal_data = waveform_io.load_csv_signal(filepath)
        data = signal_data['amplitude']
        sample_rate = 1.0 / (signal_data['time'][1] - signal_data['time'][0]) if len(signal_data['time']) > 1 else 1000.0
    elif ext == '.wav':
        signal_data = waveform_io.load_wav(filepath)
        data = signal_data['data']
        sample_rate = signal_data['sample_rate']
        if data.ndim > 1:
            data = data[:, 0]
    else:
        signal_data = waveform_io.load_binary_signal(filepath)
        data = signal_data['data']
        sample_rate = signal_data['sample_rate']

    # Apply filtering if configured
    filter_config = config.get('filter', {})
    if filter_config:
        cutoff = filter_config.get('cutoff', sample_rate / 4)
        ftype = filter_config.get('type', 'lowpass')
        coeffs = signal_processor.design_fir_filter(cutoff, sample_rate, filter_type=ftype)
        data = signal_processor.apply_filter(data, coeffs, filter_type='fir')

    # Compute spectral analysis
    fft_result = spectral_analyzer.compute_fft(data, sample_rate)
    peaks = spectral_analyzer.find_peaks(data, sample_rate)

    base_name = os.path.splitext(os.path.basename(filepath))[0]

    return {
        'input': filepath,
        'status': 'success',
        'sample_rate': sample_rate,
        'n_samples': len(data),
        'peak_frequencies': [p['frequency'] for p in peaks[:5]],
        'output_base': base_name,
    }


def convert_output_format(input_path, output_path, target_format):
    """Convert a signal file to a different format.

    Args:
        input_path: Path to the input signal file.
        output_path: Path for the converted output file.
        target_format: Target format string ('csv', 'wav', 'raw').
    """
    # VULNERABILITY: CWE-78 - Command injection via os.system
    # Uses os.system with user-controlled output_path in shell command
    cmd = f"cp {input_path} {output_path} && echo 'Converted to {target_format}'"
    os.system(cmd)


def generate_batch_report(results, report_title_template, params, output_path):
    """Generate a summary report for batch processing results.

    Args:
        results: List of result dicts from batch_process_signals.
        report_title_template: Template string for the report title.
        params: Dict of parameters for title template substitution.
        output_path: Path to save the report file.

    Returns:
        str: The generated report content.
    """
    # VULNERABILITY: CWE-1336 - Template injection via str.format
    # User-controlled template string is passed to .format() allowing
    # attribute access like {params.__class__.__init__.__globals__}
    title = report_title_template.format(**params)

    report_lines = [
        f"# {title}",
        "",
        f"Total files processed: {len(results)}",
        f"Successful: {sum(1 for r in results if r['status'] == 'success')}",
        f"Failed: {sum(1 for r in results if r['status'] == 'error')}",
        "",
        "## File Results",
        "",
    ]

    for result in results:
        status = result['status']
        input_file = result['input']
        report_lines.append(f"- **{os.path.basename(input_file)}**: {status}")

        if status == 'success':
            report_lines.append(f"  - Sample rate: {result.get('sample_rate', 'N/A')} Hz")
            report_lines.append(f"  - Samples: {result.get('n_samples', 'N/A')}")
            peaks = result.get('peak_frequencies', [])
            if peaks:
                report_lines.append(f"  - Top peaks: {', '.join(f'{p:.1f} Hz' for p in peaks)}")
        elif status == 'error':
            report_lines.append(f"  - Error: {result.get('error', 'Unknown')}")

        report_lines.append("")

    report_content = '\n'.join(report_lines)

    os.makedirs(os.path.dirname(output_path) if os.path.dirname(output_path) else '.', exist_ok=True)
    with open(output_path, 'w') as f:
        f.write(report_content)

    return report_content


def list_signal_files(directory, extensions=None):
    """List all signal files in a directory.

    Args:
        directory: Directory to search.
        extensions: List of file extensions to include (default: ['.wav', '.csv', '.bin']).

    Returns:
        list of file paths.
    """
    if extensions is None:
        extensions = ['.wav', '.csv', '.bin']

    files = []
    for entry in os.listdir(directory):
        ext = os.path.splitext(entry)[1].lower()
        if ext in extensions:
            files.append(os.path.join(directory, entry))

    return sorted(files)
