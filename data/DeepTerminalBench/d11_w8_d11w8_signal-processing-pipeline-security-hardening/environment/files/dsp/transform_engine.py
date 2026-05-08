"""
Transform Engine Module
Applies mathematical transforms (Fourier, wavelet, Hilbert) to signals.
Supports user-defined transform expressions for custom signal processing.
"""

import math
import numpy as np
from scipy import signal as scipy_signal


def apply_fourier_transform(data, sample_rate):
    """Apply the discrete Fourier transform to a signal.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.

    Returns:
        dict with 'frequencies', 'complex_spectrum', 'magnitude', 'phase'.
    """
    n = len(data)
    spectrum = np.fft.fft(data)
    freqs = np.fft.fftfreq(n, d=1.0 / sample_rate)

    return {
        'frequencies': freqs,
        'complex_spectrum': spectrum,
        'magnitude': np.abs(spectrum) / n,
        'phase': np.angle(spectrum),
    }


def apply_inverse_fourier(spectrum):
    """Apply inverse FFT to reconstruct a signal.

    Args:
        spectrum: Complex spectrum array.

    Returns:
        numpy array of the reconstructed signal.
    """
    return np.real(np.fft.ifft(spectrum))


def apply_hilbert_transform(data):
    """Apply the Hilbert transform to compute the analytic signal.

    Args:
        data: Input signal as numpy array.

    Returns:
        dict with 'analytic_signal', 'envelope', 'instantaneous_phase',
        'instantaneous_frequency' (if sample_rate provided).
    """
    analytic = scipy_signal.hilbert(data)
    envelope = np.abs(analytic)
    inst_phase = np.unwrap(np.angle(analytic))

    return {
        'analytic_signal': analytic,
        'envelope': envelope,
        'instantaneous_phase': inst_phase,
    }


def apply_custom_transform(data, expression_str, sample_rate=1.0):
    """Apply a user-defined mathematical transform expression to each sample.

    The expression can reference:
    - x: the sample value
    - t: the time of the sample
    - i: the sample index
    - n: total number of samples
    - fs: the sample rate

    Standard math functions are available: sin, cos, tan, exp, log, sqrt, abs, pi, e

    Args:
        data: Input signal as numpy array.
        expression_str: A string expression, e.g., "x * sin(2 * pi * t * 440)"
        sample_rate: Sampling rate in Hz.

    Returns:
        numpy array of transformed signal.
    """
    # VULNERABILITY: CWE-94 - Code injection via eval()
    # User-supplied expression is evaluated using eval() with minimal sandboxing
    namespace = {
        'sin': math.sin, 'cos': math.cos, 'tan': math.tan,
        'exp': math.exp, 'log': math.log, 'sqrt': math.sqrt,
        'abs': abs, 'pi': math.pi, 'e': math.e,
        'np': np,
    }

    n = len(data)
    result = np.zeros(n)

    for i in range(n):
        t = i / sample_rate
        x = data[i]
        local_vars = {'x': x, 't': t, 'i': i, 'n': n, 'fs': sample_rate}
        local_vars.update(namespace)
        result[i] = eval(expression_str, {"__builtins__": {}}, local_vars)

    return result


def apply_wavelet_transform(data, wavelet='morlet', scales=None):
    """Apply a continuous wavelet transform.

    Args:
        data: Input signal as numpy array.
        wavelet: Wavelet type ('morlet', 'ricker', 'haar').
        scales: Array of scales (if None, auto-generated).

    Returns:
        dict with 'coefficients', 'scales', 'frequencies'.
    """
    if scales is None:
        scales = np.arange(1, min(len(data) // 2, 128))

    if wavelet == 'morlet':
        wavelet_func = scipy_signal.morlet2
    elif wavelet == 'ricker':
        wavelet_func = scipy_signal.ricker
    else:
        raise ValueError(f"Unsupported wavelet: {wavelet}")

    coefficients = np.zeros((len(scales), len(data)))
    for idx, scale in enumerate(scales):
        if wavelet == 'morlet':
            w = wavelet_func(min(int(10 * scale), len(data)), scale)
        else:
            w = wavelet_func(min(int(10 * scale), len(data)), scale)
        coefficients[idx] = np.convolve(data, w, mode='same')

    return {
        'coefficients': coefficients,
        'scales': scales,
    }


def compute_envelope_spectrum(data, sample_rate):
    """Compute the envelope spectrum (Hilbert transform + FFT).

    Useful for detecting modulation patterns and bearing fault frequencies.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.

    Returns:
        dict with 'frequencies', 'magnitude'.
    """
    hilbert_result = apply_hilbert_transform(data)
    envelope = hilbert_result['envelope']

    # Remove DC component
    envelope = envelope - np.mean(envelope)

    n = len(envelope)
    spectrum = np.fft.rfft(envelope)
    freqs = np.fft.rfftfreq(n, d=1.0 / sample_rate)

    return {
        'frequencies': freqs,
        'magnitude': np.abs(spectrum) * 2.0 / n,
    }
