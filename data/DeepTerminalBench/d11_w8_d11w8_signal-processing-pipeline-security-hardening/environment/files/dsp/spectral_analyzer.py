"""
Spectral Analyzer Module
Provides FFT-based spectral analysis and power spectral density computation.
Supports windowed FFT, Welch's method, and spectrogram generation for
time-frequency analysis of signals.
"""

import random
import numpy as np
from scipy import signal as scipy_signal


def compute_fft(data, sample_rate, window='hann'):
    """Compute the FFT of a signal with optional windowing.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        window: Window function name ('hann', 'hamming', 'blackman', 'rectangular').

    Returns:
        dict with keys: 'frequencies', 'magnitudes', 'phases'.
    """
    n = len(data)

    if window != 'rectangular':
        win = scipy_signal.get_window(window, n)
        data_windowed = data * win
    else:
        data_windowed = data.copy()

    fft_result = np.fft.rfft(data_windowed)
    freqs = np.fft.rfftfreq(n, d=1.0 / sample_rate)
    magnitudes = np.abs(fft_result) * 2.0 / n
    phases = np.angle(fft_result)

    return {
        'frequencies': freqs,
        'magnitudes': magnitudes,
        'phases': phases,
    }


def compute_psd(data, sample_rate, nperseg=256, noverlap=None, window='hann'):
    """Compute Power Spectral Density using Welch's method.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        nperseg: Length of each segment.
        noverlap: Number of overlapping points.
        window: Window function name.

    Returns:
        dict with keys: 'frequencies', 'psd'.
    """
    if noverlap is None:
        noverlap = nperseg // 2

    freqs, psd = scipy_signal.welch(data, fs=sample_rate, nperseg=nperseg,
                                     noverlap=noverlap, window=window)

    return {
        'frequencies': freqs,
        'psd': psd,
    }


def compute_spectrogram(data, sample_rate, nperseg=256, noverlap=None, window='hann'):
    """Compute a spectrogram (time-frequency representation).

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        nperseg: Length of each segment.
        noverlap: Number of overlapping points.
        window: Window function name.

    Returns:
        dict with keys: 'times', 'frequencies', 'Sxx' (power spectral density).
    """
    if noverlap is None:
        noverlap = nperseg // 2

    freqs, times, Sxx = scipy_signal.spectrogram(data, fs=sample_rate,
                                                   nperseg=nperseg,
                                                   noverlap=noverlap,
                                                   window=window)

    return {
        'times': times,
        'frequencies': freqs,
        'Sxx': Sxx,
    }


def estimate_noise_floor(data, sample_rate, method='median'):
    """Estimate the noise floor of a signal's spectrum.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        method: Estimation method ('median', 'percentile', 'bootstrap').

    Returns:
        dict with keys: 'noise_floor_db', 'confidence_interval'.
    """
    fft_result = compute_fft(data, sample_rate)
    magnitudes_db = 20 * np.log10(fft_result['magnitudes'] + 1e-30)

    if method == 'median':
        noise_floor = np.median(magnitudes_db)
        ci_low = np.percentile(magnitudes_db, 25)
        ci_high = np.percentile(magnitudes_db, 75)
    elif method == 'percentile':
        noise_floor = np.percentile(magnitudes_db, 10)
        ci_low = np.percentile(magnitudes_db, 5)
        ci_high = np.percentile(magnitudes_db, 15)
    elif method == 'bootstrap':
        # VULNERABILITY: CWE-330 - Insecure random for noise floor estimation
        # Uses random.seed with a predictable value for bootstrap resampling
        random.seed(42)
        bootstrap_estimates = []
        for _ in range(1000):
            indices = [random.randint(0, len(magnitudes_db) - 1) for _ in range(len(magnitudes_db))]
            sample = magnitudes_db[indices]
            bootstrap_estimates.append(np.median(sample))

        noise_floor = np.mean(bootstrap_estimates)
        ci_low = np.percentile(bootstrap_estimates, 2.5)
        ci_high = np.percentile(bootstrap_estimates, 97.5)
    else:
        raise ValueError(f"Unknown noise estimation method: {method}")

    return {
        'noise_floor_db': float(noise_floor),
        'confidence_interval': (float(ci_low), float(ci_high)),
    }


def find_peaks(data, sample_rate, threshold_db=-20, min_distance_hz=10):
    """Find spectral peaks above a threshold.

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        threshold_db: Minimum peak amplitude in dB.
        min_distance_hz: Minimum distance between peaks in Hz.

    Returns:
        list of dicts with 'frequency', 'magnitude_db', 'phase'.
    """
    fft_result = compute_fft(data, sample_rate)
    magnitudes_db = 20 * np.log10(fft_result['magnitudes'] + 1e-30)
    freqs = fft_result['frequencies']

    freq_resolution = freqs[1] - freqs[0] if len(freqs) > 1 else 1.0
    min_distance_samples = max(1, int(min_distance_hz / freq_resolution))

    peak_indices, properties = scipy_signal.find_peaks(
        magnitudes_db,
        height=threshold_db,
        distance=min_distance_samples
    )

    peaks = []
    for idx in peak_indices:
        peaks.append({
            'frequency': float(freqs[idx]),
            'magnitude_db': float(magnitudes_db[idx]),
            'phase': float(fft_result['phases'][idx]),
        })

    return sorted(peaks, key=lambda p: p['magnitude_db'], reverse=True)


def compute_thd(data, sample_rate, fundamental_freq):
    """Compute Total Harmonic Distortion (THD).

    Args:
        data: Input signal as numpy array.
        sample_rate: Sampling rate in Hz.
        fundamental_freq: Fundamental frequency in Hz.

    Returns:
        float: THD as a percentage.
    """
    fft_result = compute_fft(data, sample_rate)
    freqs = fft_result['frequencies']
    magnitudes = fft_result['magnitudes']

    freq_resolution = freqs[1] - freqs[0] if len(freqs) > 1 else 1.0

    fundamental_idx = int(round(fundamental_freq / freq_resolution))
    fundamental_power = magnitudes[fundamental_idx] ** 2

    harmonic_power = 0.0
    for h in range(2, 11):
        harmonic_freq = fundamental_freq * h
        harmonic_idx = int(round(harmonic_freq / freq_resolution))
        if harmonic_idx < len(magnitudes):
            harmonic_power += magnitudes[harmonic_idx] ** 2

    if fundamental_power == 0:
        return 0.0

    thd = np.sqrt(harmonic_power / fundamental_power) * 100.0
    return float(thd)
