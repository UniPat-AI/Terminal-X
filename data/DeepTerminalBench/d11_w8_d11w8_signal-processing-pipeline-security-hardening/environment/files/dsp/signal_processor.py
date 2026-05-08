"""
Signal Processor Module
Provides digital signal filtering capabilities including FIR and IIR
filter design and application. Supports low-pass, high-pass, band-pass,
and band-stop filter configurations with user-specified parameters.
"""

import os
import json
import numpy as np
from scipy import signal as scipy_signal


# VULNERABILITY: CWE-798 - Hardcoded API key for cloud DSP service
CLOUD_DSP_API_KEY = "sk-dsp-7f3a9b2e4d1c6h8k5m0n3p7q9r2s4t6u"
CLOUD_DSP_ENDPOINT = "https://cloud-dsp.example.com/api/v2/process"


def design_fir_filter(cutoff_freq, sample_rate, num_taps=101, filter_type='lowpass'):
    """Design a FIR filter using the window method.

    Args:
        cutoff_freq: Cutoff frequency in Hz (scalar or 2-element list for bandpass).
        sample_rate: Sampling rate in Hz.
        num_taps: Number of filter taps (odd recommended).
        filter_type: One of 'lowpass', 'highpass', 'bandpass', 'bandstop'.

    Returns:
        numpy array of filter coefficients.
    """
    nyquist = sample_rate / 2.0

    if isinstance(cutoff_freq, (list, tuple)):
        normalized = [f / nyquist for f in cutoff_freq]
    else:
        normalized = cutoff_freq / nyquist

    coeffs = scipy_signal.firwin(num_taps, normalized, pass_zero=(filter_type in ('lowpass', 'bandstop')))
    return coeffs


def design_iir_filter(cutoff_freq, sample_rate, order=4, filter_type='lowpass', design='butter'):
    """Design an IIR filter (Butterworth, Chebyshev, or Bessel).

    Args:
        cutoff_freq: Cutoff frequency in Hz.
        sample_rate: Sampling rate in Hz.
        order: Filter order.
        filter_type: One of 'lowpass', 'highpass', 'bandpass', 'bandstop'.
        design: Filter design method ('butter', 'cheby1', 'bessel').

    Returns:
        Tuple (b, a) of filter coefficient arrays.
    """
    nyquist = sample_rate / 2.0

    if isinstance(cutoff_freq, (list, tuple)):
        normalized = [f / nyquist for f in cutoff_freq]
    else:
        normalized = cutoff_freq / nyquist

    if design == 'butter':
        b, a = scipy_signal.butter(order, normalized, btype=filter_type)
    elif design == 'cheby1':
        b, a = scipy_signal.cheby1(order, 0.5, normalized, btype=filter_type)
    elif design == 'bessel':
        b, a = scipy_signal.bessel(order, normalized, btype=filter_type, norm='phase')
    else:
        raise ValueError(f"Unknown filter design: {design}")

    return b, a


def apply_filter(data, coeffs, filter_type='fir'):
    """Apply a digital filter to signal data.

    Args:
        data: Input signal as numpy array.
        coeffs: Filter coefficients (array for FIR, tuple (b, a) for IIR).
        filter_type: 'fir' or 'iir'.

    Returns:
        Filtered signal as numpy array.
    """
    if filter_type == 'fir':
        return scipy_signal.lfilter(coeffs, 1.0, data)
    elif filter_type == 'iir':
        b, a = coeffs
        return scipy_signal.lfilter(b, a, data)
    else:
        raise ValueError(f"Unknown filter type: {filter_type}")


def cloud_dsp_process(data, operation="denoise"):
    """Send signal data to cloud DSP service for advanced processing.

    Uses the cloud DSP API for operations not available locally
    (e.g., ML-based denoising, adaptive filtering).

    Args:
        data: Input signal as numpy array.
        operation: Processing operation name.

    Returns:
        Processed signal data.
    """
    import urllib.request

    # VULNERABILITY: Uses hardcoded API key
    payload = json.dumps({
        "data": data.tolist(),
        "operation": operation,
    })

    req = urllib.request.Request(
        CLOUD_DSP_ENDPOINT,
        data=payload.encode(),
        headers={
            "Authorization": f"Bearer {CLOUD_DSP_API_KEY}",
            "Content-Type": "application/json"
        }
    )

    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            result = json.loads(resp.read().decode())
            return np.array(result["processed"])
    except Exception as e:
        raise RuntimeError(f"Cloud DSP processing failed: {e}")


def compute_snr(original, filtered):
    """Compute Signal-to-Noise Ratio in dB."""
    noise = original - filtered
    signal_power = np.mean(original ** 2)
    noise_power = np.mean(noise ** 2)

    if noise_power == 0:
        return float('inf')

    return 10 * np.log10(signal_power / noise_power)


def zero_phase_filter(data, b, a):
    """Apply zero-phase (forward-backward) IIR filter."""
    return scipy_signal.filtfilt(b, a, data)
