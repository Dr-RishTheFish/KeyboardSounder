#!/usr/bin/env python3
"""Physical-modeling synthesizer for KeyboardSounder built-in keyboard & mouse sound packs.

Generates 48 kHz, 16-bit mono PCM WAV files and pack.json manifests under:
  Sources/Resources/SoundPacks/Keyboard/<id>/
  Sources/Resources/SoundPacks/Mouse/<id>/

Pure Python standard library implementation (zero third-party dependencies).
"""

from __future__ import annotations

import json
import math
import os
import random
import struct
import wave
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

SAMPLE_RATE = 48_000
MAX_PEAK_LIMIT = 0.85
INT16_MAX = 32_767


# ---------------------------------------------------------------------------
# Pure-stdlib Biquad & Modal DSP Primitives
# ---------------------------------------------------------------------------

def _biquad_process(
    samples: Sequence[float],
    b0: float,
    b1: float,
    b2: float,
    a0: float,
    a1: float,
    a2: float,
) -> list[float]:
    inv_a0 = 1.0 / a0
    nb0 = b0 * inv_a0
    nb1 = b1 * inv_a0
    nb2 = b2 * inv_a0
    na1 = a1 * inv_a0
    na2 = a2 * inv_a0

    z1 = 0.0
    z2 = 0.0
    out: list[float] = []
    append = out.append
    for x in samples:
        y = nb0 * x + z1
        z1 = nb1 * x - na1 * y + z2
        z2 = nb2 * x - na2 * y
        append(y)
    return out


def bandpass_filter(samples: Sequence[float], freq_hz: float, q: float) -> list[float]:
    f0 = max(25.0, min(freq_hz, SAMPLE_RATE * 0.45))
    q_clamped = max(0.35, q)
    w0 = 2.0 * math.pi * f0 / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q_clamped)
    return _biquad_process(
        samples,
        b0=alpha,
        b1=0.0,
        b2=-alpha,
        a0=1.0 + alpha,
        a1=-2.0 * cos_w0,
        a2=1.0 - alpha,
    )


def lowpass_filter(samples: Sequence[float], freq_hz: float, q: float = 0.707) -> list[float]:
    f0 = max(30.0, min(freq_hz, SAMPLE_RATE * 0.46))
    q_clamped = max(0.35, q)
    w0 = 2.0 * math.pi * f0 / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q_clamped)
    return _biquad_process(
        samples,
        b0=(1.0 - cos_w0) * 0.5,
        b1=1.0 - cos_w0,
        b2=(1.0 - cos_w0) * 0.5,
        a0=1.0 + alpha,
        a1=-2.0 * cos_w0,
        a2=1.0 - alpha,
    )


def highpass_filter(samples: Sequence[float], freq_hz: float, q: float = 0.707) -> list[float]:
    f0 = max(20.0, min(freq_hz, SAMPLE_RATE * 0.45))
    q_clamped = max(0.35, q)
    w0 = 2.0 * math.pi * f0 / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q_clamped)
    return _biquad_process(
        samples,
        b0=(1.0 + cos_w0) * 0.5,
        b1=-(1.0 + cos_w0),
        b2=(1.0 + cos_w0) * 0.5,
        a0=1.0 + alpha,
        a1=-2.0 * cos_w0,
        a2=1.0 - alpha,
    )


def add_scaled(dst: list[float], src: Sequence[float], gain: float) -> None:
    if gain == 0.0:
        return
    n = min(len(dst), len(src))
    for i in range(n):
        dst[i] += src[i] * gain


def add_damped_mode(
    dst: list[float],
    onset_ms: float,
    freq_hz: float,
    decay_ms: float,
    gain: float,
    pitch_drop_ratio: float = 0.0,
    pitch_drop_ms: float = 2.5,
    phase: float = 0.0,
) -> None:
    """Adds an exponentially damped cavity/spring mode with optional initial impact pitch-drop."""
    if gain == 0.0:
        return
    n = len(dst)
    onset_idx = max(0, int(onset_ms * SAMPLE_RATE / 1000.0))
    if onset_idx >= n:
        return

    tau = max(0.25, decay_ms) * 0.001
    tau_drop = max(0.4, pitch_drop_ms) * 0.001
    attack_sec = 0.00035
    two_pi = 2.0 * math.pi
    cur_phase = phase

    for i in range(onset_idx, n):
        t = (i - onset_idx) / SAMPLE_RATE
        env = math.exp(-t / tau)
        if t < attack_sec:
            env *= 0.5 * (1.0 - math.cos(math.pi * t / attack_sec))
        if env < 1e-6 and t > attack_sec:
            break
        inst_freq = freq_hz * (1.0 + pitch_drop_ratio * math.exp(-t / tau_drop))
        cur_phase += two_pi * inst_freq / SAMPLE_RATE
        dst[i] += gain * env * math.sin(cur_phase)


def add_noise_burst(
    dst: list[float],
    rng: random.Random,
    onset_ms: float,
    decay_ms: float,
    center_hz: float,
    q: float,
    gain: float,
    attack_ms: float = 0.25,
) -> None:
    """Adds a shaped, bandpass-filtered impact noise burst."""
    if gain == 0.0:
        return
    n = len(dst)
    onset_idx = max(0, int(onset_ms * SAMPLE_RATE / 1000.0))
    if onset_idx >= n:
        return

    raw = [0.0] * n
    tau = max(0.2, decay_ms) * 0.001
    att = max(0.05, attack_ms) * 0.001
    for i in range(onset_idx, n):
        t = (i - onset_idx) / SAMPLE_RATE
        env = math.exp(-t / tau)
        if t < att:
            env *= 0.5 * (1.0 - math.cos(math.pi * t / att))
        if env < 1e-5 and t > att:
            break
        raw[i] = rng.uniform(-1.0, 1.0) * env

    filtered = bandpass_filter(raw, center_hz, q)
    # Normalize filter gain roughly by sqrt(q) so energy stays predictable across Q values
    norm = gain * min(2.4, math.sqrt(max(0.5, q)))
    add_scaled(dst, filtered, norm)


def add_impulse_click(
    dst: list[float],
    onset_ms: float,
    center_hz: float,
    q: float,
    gain: float,
    pulse_ms: float = 0.35,
) -> None:
    """Adds a sharp micro-mechanical click transient via a frequency-matched hammer pulse."""
    if gain == 0.0:
        return
    n = len(dst)
    onset_idx = max(0, int(onset_ms * SAMPLE_RATE / 1000.0))
    # Half-sine pulse of width ~1/(2*f0) puts peak spectral energy right on center_hz without spectral nulls.
    matched_ms = min(pulse_ms, max(0.08, 500.0 / max(400.0, center_hz)))
    pulse_len = max(3, int(round(matched_ms * SAMPLE_RATE / 1000.0)))
    if onset_idx >= n:
        return

    raw = [0.0] * n
    end_idx = min(n, onset_idx + pulse_len)
    span = max(1, end_idx - onset_idx - 1)
    area = 0.0
    for i in range(onset_idx, end_idx):
        u = (i - onset_idx) / span
        val = math.sin(math.pi * u)
        raw[i] = val
        area += val

    if area <= 0.0:
        return

    filtered = bandpass_filter(raw, center_hz, q)
    # Normalize by pulse area and scale for bandpass energy so click level is consistent across frequencies
    norm_gain = gain * (4.0 / area) * min(2.0, math.sqrt(max(0.5, q)))
    add_scaled(dst, filtered, norm_gain)


def finalize_pcm(
    samples: list[float],
    target_peak: float,
    fade_in_ms: float = 0.25,
    fade_out_ms: float = 14.0,
    highpass_hz: float = 42.0,
) -> list[int]:
    """Removes sub-sonic bias, applies smooth endpoint fades, enforces zero DC offset, and normalizes."""
    n = len(samples)
    if n < 16:
        raise ValueError("Sample buffer too short")

    # 1. Remove sub-bass drift & DC offset before windowing
    cleaned = highpass_filter(samples, highpass_hz, q=0.707)

    # 2. Construct smooth boundary fade window (exact 0.0 at sample 0 and sample n-1)
    fade_in_n = max(4, min(n // 8, int(fade_in_ms * SAMPLE_RATE / 1000.0)))
    fade_out_n = max(16, min(n // 2, int(fade_out_ms * SAMPLE_RATE / 1000.0)))

    window = [1.0] * n
    for i in range(fade_in_n):
        window[i] = 0.5 * (1.0 - math.cos(math.pi * i / (fade_in_n - 1)))
    window[0] = 0.0

    start_out = n - fade_out_n
    for k in range(fade_out_n):
        idx = start_out + k
        window[idx] *= 0.5 * (1.0 + math.cos(math.pi * k / (fade_out_n - 1)))
    window[-1] = 0.0

    windowed = [s * w for s, w in zip(cleaned, window)]

    # 3. Exact endpoint-preserving DC removal: subtracting (mean * w / mean(w)) keeps endpoints == 0.0
    w_sum = sum(window)
    if w_sum > 0.0:
        dc_scale = sum(windowed) / w_sum
        windowed = [s - dc_scale * w for s, w in zip(windowed, window)]

    # 4. Safe normalization within target peak (strictly <= MAX_PEAK_LIMIT)
    clamped_target = min(MAX_PEAK_LIMIT - 0.01, max(0.15, target_peak))
    peak = max(abs(s) for s in windowed)
    if peak < 1e-9:
        raise ValueError("Synthesized buffer is silent")

    scale = clamped_target / peak
    normalized = [s * scale for s in windowed]

    # 5. Quantize symmetrically to 16-bit signed PCM without clipping
    pcm = [max(-INT16_MAX, min(INT16_MAX, int(round(s * INT16_MAX)))) for s in normalized]
    pcm[0] = 0
    pcm[-1] = 0
    return pcm


def write_wav_mono_16(path: Path, pcm: Sequence[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = struct.pack(f"<{len(pcm)}h", *pcm)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        wf.writeframes(data)


# ---------------------------------------------------------------------------
# Keyboard Switch Profiles
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class SwitchProfile:
    id: str
    name: str
    subtitle: str
    accent_hex: str
    # Pre-travel / tactile / click-jacket layer
    pre_onset_ms: float
    pre_freq_hz: float
    pre_q: float
    pre_gain: float
    dual_click: bool
    dual_click_gap_ms: float
    dual_click_freq_hz: float
    dual_click_gain: float
    # Stem bottom-out noise burst
    stem_onset_ms: float
    stem_center_hz: float
    stem_q: float
    stem_decay_ms: float
    stem_gain: float
    # 3 damped housing / plate / keycap cavity resonances: (freq_hz, decay_ms, gain, pitch_drop)
    cavity_modes: tuple[tuple[float, float, float, float], ...]
    # Spring ping tail: (freq1, freq2, decay_ms, gain)
    spring_ping: tuple[float, float, float, float]
    # Upstroke character
    up_freq_mult: float
    up_gain_ratio: float
    up_decay_mult: float
    up_dome_pop: float  # Extra mid-pop on upstroke (distinctive on Topre EC)
    # Normalization & duration
    down_peak: float
    up_peak: float
    base_duration_ms: float
    # Optional lowpass polish to tame harshness
    tone_lowpass_hz: float


KEYBOARD_PROFILES: tuple[SwitchProfile, ...] = (
    SwitchProfile(
        id="crystal_purple",
        name="Crystal Purple",
        subtitle="Tactile • Crisp",
        accent_hex="#9B6BFF",
        pre_onset_ms=0.35,
        pre_freq_hz=3150.0,
        pre_q=2.6,
        pre_gain=0.46,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=1.15,
        stem_center_hz=2450.0,
        stem_q=1.35,
        stem_decay_ms=3.6,
        stem_gain=0.72,
        cavity_modes=(
            (310.0, 15.0, 0.56, 0.10),
            (1180.0, 9.5, 0.44, 0.05),
            (3350.0, 5.2, 0.36, 0.02),
        ),
        spring_ping=(4350.0, 5600.0, 34.0, 0.022),
        up_freq_mult=1.32,
        up_gain_ratio=0.72,
        up_decay_mult=0.74,
        up_dome_pop=0.0,
        down_peak=0.78,
        up_peak=0.54,
        base_duration_ms=62.0,
        tone_lowpass_hz=11500.0,
    ),
    SwitchProfile(
        id="oreo",
        name="Oreo",
        subtitle="Tactile • Deep Thock",
        accent_hex="#D4D4D8",
        pre_onset_ms=0.40,
        pre_freq_hz=1550.0,
        pre_q=1.9,
        pre_gain=0.34,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=1.20,
        stem_center_hz=820.0,
        stem_q=1.15,
        stem_decay_ms=4.8,
        stem_gain=0.76,
        cavity_modes=(
            (188.0, 21.0, 0.88, 0.16),
            (510.0, 13.0, 0.56, 0.06),
            (1680.0, 5.8, 0.20, 0.02),
        ),
        spring_ping=(3200.0, 4100.0, 24.0, 0.008),
        up_freq_mult=1.26,
        up_gain_ratio=0.68,
        up_decay_mult=0.72,
        up_dome_pop=0.05,
        down_peak=0.81,
        up_peak=0.55,
        base_duration_ms=72.0,
        tone_lowpass_hz=6800.0,
    ),
    SwitchProfile(
        id="nk_cream",
        name="Cream",
        subtitle="Linear • Clacky",
        accent_hex="#F5E6C8",
        pre_onset_ms=0.30,
        pre_freq_hz=2100.0,
        pre_q=1.2,
        pre_gain=0.14,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=0.75,
        stem_center_hz=2850.0,
        stem_q=1.45,
        stem_decay_ms=3.2,
        stem_gain=0.84,
        cavity_modes=(
            (345.0, 13.5, 0.45, 0.09),
            (1320.0, 8.2, 0.48, 0.04),
            (3050.0, 6.2, 0.50, 0.03),
        ),
        spring_ping=(4700.0, 6100.0, 32.0, 0.018),
        up_freq_mult=1.28,
        up_gain_ratio=0.74,
        up_decay_mult=0.76,
        up_dome_pop=0.0,
        down_peak=0.78,
        up_peak=0.56,
        base_duration_ms=58.0,
        tone_lowpass_hz=12800.0,
    ),
    SwitchProfile(
        id="milky_yellow",
        name="Milky Yellow",
        subtitle="Linear • Creamy",
        accent_hex="#FACC15",
        pre_onset_ms=0.30,
        pre_freq_hz=1300.0,
        pre_q=1.1,
        pre_gain=0.12,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=0.80,
        stem_center_hz=1280.0,
        stem_q=1.1,
        stem_decay_ms=4.4,
        stem_gain=0.74,
        cavity_modes=(
            (245.0, 17.5, 0.72, 0.11),
            (790.0, 11.5, 0.56, 0.05),
            (1720.0, 6.0, 0.24, 0.02),
        ),
        spring_ping=(3450.0, 4400.0, 26.0, 0.010),
        up_freq_mult=1.24,
        up_gain_ratio=0.68,
        up_decay_mult=0.75,
        up_dome_pop=0.0,
        down_peak=0.74,
        up_peak=0.50,
        base_duration_ms=64.0,
        tone_lowpass_hz=7600.0,
    ),
    SwitchProfile(
        id="mx_blue",
        name="Clicky Blue",
        subtitle="Clicky • Sharp",
        accent_hex="#38BDF8",
        pre_onset_ms=0.35,
        pre_freq_hz=4850.0,
        pre_q=4.2,
        pre_gain=0.92,
        dual_click=True,
        dual_click_gap_ms=2.15,
        dual_click_freq_hz=3750.0,
        dual_click_gain=0.78,
        stem_onset_ms=2.30,
        stem_center_hz=3400.0,
        stem_q=1.6,
        stem_decay_ms=3.0,
        stem_gain=0.68,
        cavity_modes=(
            (410.0, 12.0, 0.36, 0.07),
            (1750.0, 7.5, 0.40, 0.04),
            (4350.0, 5.5, 0.44, 0.02),
        ),
        spring_ping=(5100.0, 6500.0, 42.0, 0.036),
        up_freq_mult=1.22,
        up_gain_ratio=0.65,
        up_decay_mult=0.68,
        up_dome_pop=0.0,
        down_peak=0.80,
        up_peak=0.56,
        base_duration_ms=68.0,
        tone_lowpass_hz=14500.0,
    ),
    SwitchProfile(
        id="mx_brown",
        name="Soft Brown",
        subtitle="Tactile • Muted",
        accent_hex="#B45309",
        pre_onset_ms=0.45,
        pre_freq_hz=1750.0,
        pre_q=1.8,
        pre_gain=0.28,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=1.15,
        stem_center_hz=1380.0,
        stem_q=1.05,
        stem_decay_ms=4.0,
        stem_gain=0.64,
        cavity_modes=(
            (265.0, 14.0, 0.56, 0.08),
            (920.0, 9.0, 0.38, 0.04),
            (2050.0, 4.8, 0.20, 0.02),
        ),
        spring_ping=(3600.0, 4600.0, 26.0, 0.015),
        up_freq_mult=1.25,
        up_gain_ratio=0.68,
        up_decay_mult=0.72,
        up_dome_pop=0.0,
        down_peak=0.64,
        up_peak=0.45,
        base_duration_ms=56.0,
        tone_lowpass_hz=6400.0,
    ),
    SwitchProfile(
        id="topre_ec",
        name="Electro-Capacitive",
        subtitle="Tactile • Poppy",
        accent_hex="#6366F1",
        pre_onset_ms=0.35,
        pre_freq_hz=1180.0,
        pre_q=1.6,
        pre_gain=0.32,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=1.05,
        stem_center_hz=760.0,
        stem_q=1.25,
        stem_decay_ms=4.6,
        stem_gain=0.72,
        cavity_modes=(
            (235.0, 17.5, 0.82, 0.18),
            (690.0, 11.0, 0.62, 0.10),
            (1920.0, 5.5, 0.26, 0.03),
        ),
        spring_ping=(2900.0, 3850.0, 20.0, 0.006),
        up_freq_mult=1.36,
        up_gain_ratio=0.82,
        up_decay_mult=0.80,
        up_dome_pop=0.58,
        down_peak=0.78,
        up_peak=0.62,
        base_duration_ms=66.0,
        tone_lowpass_hz=7200.0,
    ),
    SwitchProfile(
        id="japanese_black",
        name="Japanese Black",
        subtitle="Linear • Tight",
        accent_hex="#52525B",
        pre_onset_ms=0.25,
        pre_freq_hz=1450.0,
        pre_q=1.2,
        pre_gain=0.10,
        dual_click=False,
        dual_click_gap_ms=0.0,
        dual_click_freq_hz=0.0,
        dual_click_gain=0.0,
        stem_onset_ms=0.65,
        stem_center_hz=1020.0,
        stem_q=1.30,
        stem_decay_ms=3.1,
        stem_gain=0.80,
        cavity_modes=(
            (225.0, 12.5, 0.74, 0.11),
            (720.0, 7.2, 0.46, 0.05),
            (1580.0, 4.2, 0.24, 0.02),
        ),
        spring_ping=(3400.0, 4300.0, 18.0, 0.005),
        up_freq_mult=1.28,
        up_gain_ratio=0.68,
        up_decay_mult=0.70,
        up_dome_pop=0.0,
        down_peak=0.75,
        up_peak=0.52,
        base_duration_ms=52.0,
        tone_lowpass_hz=7400.0,
    ),
)

# Category acoustic multipliers:
# (cavity_pitch_mult, low_body_boost, duration_mult, stab_strength, peak_mult, variations)
CATEGORY_SPECS: dict[str, tuple[float, float, float, float, float, int]] = {
    "alpha": (1.00, 1.00, 1.00, 0.00, 1.00, 4),
    "space": (0.68, 1.38, 1.48, 1.00, 1.04, 2),
    "enter": (0.80, 1.22, 1.26, 0.68, 1.02, 2),
    "backspace": (0.84, 1.15, 1.18, 0.62, 1.00, 2),
    "modifier": (0.90, 1.12, 1.08, 0.00, 0.96, 2),
    "capslock": (0.87, 1.16, 1.14, 0.18, 0.98, 2),
}


def synthesize_keyboard_stroke(
    profile: SwitchProfile,
    category: str,
    phase: str,
    variation_idx: int,
) -> list[int]:
    seed_str = f"{profile.id}:{category}:{phase}:{variation_idx}"
    rng = random.Random(seed_str)

    cat_pitch, cat_body, cat_dur, stab_strength, cat_peak_mult, _ = CATEGORY_SPECS[category]

    is_up = phase == "up"
    pitch_jitter = rng.uniform(0.955, 1.048)
    time_jitter = rng.uniform(-0.12, 0.15)
    decay_jitter = rng.uniform(0.92, 1.09)

    freq_scale = cat_pitch * (profile.up_freq_mult if is_up else 1.0) * pitch_jitter
    decay_scale = cat_dur * (profile.up_decay_mult if is_up else 1.0) * decay_jitter

    duration_ms = profile.base_duration_ms * cat_dur * (0.78 if is_up else 1.0)
    duration_ms = max(34.0, min(115.0, duration_ms))
    n = int(duration_ms * SAMPLE_RATE / 1000.0)
    buf = [0.0] * n

    # Layer 1: Pre-travel / tactile bump / click-jacket transient (0-4 ms)
    if not is_up:
        pre_onset = max(0.25, profile.pre_onset_ms + time_jitter)
        add_impulse_click(
            buf,
            onset_ms=pre_onset,
            center_hz=profile.pre_freq_hz * pitch_jitter,
            q=profile.pre_q,
            gain=profile.pre_gain * rng.uniform(0.9, 1.1),
            pulse_ms=0.32,
        )
        if profile.dual_click:
            second_onset = pre_onset + profile.dual_click_gap_ms * rng.uniform(0.92, 1.10)
            add_impulse_click(
                buf,
                onset_ms=second_onset,
                center_hz=profile.dual_click_freq_hz * pitch_jitter,
                q=3.2,
                gain=profile.dual_click_gain,
                pulse_ms=0.35,
            )
    else:
        # Lighter return click / top-housing snap
        up_pre_gain = profile.pre_gain * (0.52 if profile.dual_click else 0.35)
        add_impulse_click(
            buf,
            onset_ms=0.35 + max(0.0, time_jitter),
            center_hz=profile.pre_freq_hz * 1.18 * pitch_jitter,
            q=max(1.4, profile.pre_q * 0.85),
            gain=up_pre_gain,
            pulse_ms=0.26,
        )

    # Layer 2: Stem bottom-out (or top-out on up) noise burst + hammer impulse
    stem_onset = (0.60 if is_up else profile.stem_onset_ms) + max(-0.1, time_jitter)
    stem_hz = profile.stem_center_hz * freq_scale
    stem_gain = profile.stem_gain * (profile.up_gain_ratio if is_up else 1.0)
    add_noise_burst(
        buf,
        rng=rng,
        onset_ms=stem_onset,
        decay_ms=profile.stem_decay_ms * (0.72 if is_up else 1.0) * decay_jitter,
        center_hz=stem_hz,
        q=profile.stem_q,
        gain=stem_gain,
        attack_ms=0.20,
    )
    add_impulse_click(
        buf,
        onset_ms=stem_onset,
        center_hz=stem_hz * 1.08,
        q=1.6,
        gain=stem_gain * 0.42,
        pulse_ms=0.38,
    )

    # Layer 3: 3 damped housing / plate / keycap cavity resonances
    for mode_idx, (m_freq, m_decay, m_gain, m_drop) in enumerate(profile.cavity_modes):
        mode_freq = m_freq * freq_scale * rng.uniform(0.97, 1.03)
        mode_decay = m_decay * decay_scale
        # Attenuate low body mode slightly on key-up so upstrokes sound crisp and lifted
        up_mode_scale = (0.45 if mode_idx == 0 else (0.78 if mode_idx == 1 else 0.92)) if is_up else 1.0
        body_scale = cat_body if mode_idx == 0 else (1.0 + (cat_body - 1.0) * 0.35 if mode_idx == 1 else 1.0)
        eff_gain = m_gain * body_scale * up_mode_scale * rng.uniform(0.92, 1.08)
        add_damped_mode(
            buf,
            onset_ms=stem_onset,
            freq_hz=mode_freq,
            decay_ms=mode_decay,
            gain=eff_gain,
            pitch_drop_ratio=m_drop,
            pitch_drop_ms=2.8,
            phase=rng.uniform(-0.25, 0.25),
        )

    # Topre-style iconic PBT cap upstroke pop
    if is_up and profile.up_dome_pop > 0.0:
        add_damped_mode(
            buf,
            onset_ms=stem_onset + 0.15,
            freq_hz=780.0 * cat_pitch * pitch_jitter,
            decay_ms=8.5 * cat_dur,
            gain=profile.up_dome_pop,
            pitch_drop_ratio=0.14,
            pitch_drop_ms=2.2,
        )

    # Layer 4: Subtle spring ping tail
    sp_f1, sp_f2, sp_decay, sp_gain = profile.spring_ping
    eff_sp_gain = sp_gain * (0.55 if is_up else 1.0) * rng.uniform(0.85, 1.15)
    add_damped_mode(
        buf,
        onset_ms=stem_onset + 0.3,
        freq_hz=sp_f1 * rng.uniform(0.96, 1.04),
        decay_ms=sp_decay,
        gain=eff_sp_gain,
        phase=rng.uniform(0.0, math.pi),
    )
    add_damped_mode(
        buf,
        onset_ms=stem_onset + 0.5,
        freq_hz=sp_f2 * rng.uniform(0.96, 1.04),
        decay_ms=sp_decay * 0.85,
        gain=eff_sp_gain * 0.72,
        phase=rng.uniform(0.0, math.pi),
    )

    # Layer 5: Stabilizer wire transient on space / enter / backspace (and subtle capslock)
    if stab_strength > 0.0:
        stab_scale = stab_strength * (0.58 if is_up else 1.0)
        wire_delay = rng.uniform(1.5, 2.7) if not is_up else rng.uniform(1.1, 2.1)
        # Primary wire-tick micro-impulse
        add_impulse_click(
            buf,
            onset_ms=stem_onset + wire_delay,
            center_hz=(2350.0 if not is_up else 2750.0) * rng.uniform(0.93, 1.07),
            q=2.8,
            gain=0.22 * stab_scale,
            pulse_ms=0.24,
        )
        # Secondary wire settle bounce
        add_impulse_click(
            buf,
            onset_ms=stem_onset + wire_delay + rng.uniform(1.4, 2.5),
            center_hz=1850.0 * rng.uniform(0.92, 1.08),
            q=2.3,
            gain=0.12 * stab_scale,
            pulse_ms=0.22,
        )
        # Wire/keycap low-mid body rattle resonance
        add_damped_mode(
            buf,
            onset_ms=stem_onset + wire_delay * 0.7,
            freq_hz=1120.0 * cat_pitch * rng.uniform(0.95, 1.05),
            decay_ms=11.0 * cat_dur,
            gain=0.16 * stab_scale,
            pitch_drop_ratio=0.04,
        )

    # Final tonal lowpass shaping to match switch housing material
    lp_hz = profile.tone_lowpass_hz * (1.12 if is_up else 1.0)
    buf = lowpass_filter(buf, lp_hz, q=0.707)

    base_peak = profile.up_peak if is_up else profile.down_peak
    target_peak = min(0.83, base_peak * cat_peak_mult * rng.uniform(0.96, 1.03))
    return finalize_pcm(buf, target_peak=target_peak, fade_in_ms=0.22, fade_out_ms=14.0)


# ---------------------------------------------------------------------------
# Mouse Microswitch Profiles
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class MouseProfile:
    id: str
    name: str
    subtitle: str
    snap_freq_hz: float
    snap_q: float
    snap_gain: float
    shell_freq_hz: float
    shell_decay_ms: float
    shell_gain: float
    body_freq_hz: float
    body_decay_ms: float
    body_gain: float
    noise_hz: float
    noise_decay_ms: float
    noise_gain: float
    down_peak: float
    up_peak: float
    duration_ms: float
    tone_lowpass_hz: float


MOUSE_PROFILES: tuple[MouseProfile, ...] = (
    MouseProfile(
        id="omron_d2f",
        name="Omron D2F",
        subtitle="Crisp Microswitch",
        snap_freq_hz=4650.0,
        snap_q=3.6,
        snap_gain=0.92,
        shell_freq_hz=1750.0,
        shell_decay_ms=6.5,
        shell_gain=0.44,
        body_freq_hz=420.0,
        body_decay_ms=10.0,
        body_gain=0.34,
        noise_hz=3200.0,
        noise_decay_ms=2.2,
        noise_gain=0.46,
        down_peak=0.76,
        up_peak=0.52,
        duration_ms=38.0,
        tone_lowpass_hz=13500.0,
    ),
    MouseProfile(
        id="kailh_gm8",
        name="Kailh GM 8.0",
        subtitle="Snappy Tactile",
        snap_freq_hz=3850.0,
        snap_q=3.2,
        snap_gain=0.90,
        shell_freq_hz=1320.0,
        shell_decay_ms=7.8,
        shell_gain=0.54,
        body_freq_hz=340.0,
        body_decay_ms=11.5,
        body_gain=0.48,
        noise_hz=2600.0,
        noise_decay_ms=2.6,
        noise_gain=0.52,
        down_peak=0.79,
        up_peak=0.55,
        duration_ms=42.0,
        tone_lowpass_hz=11800.0,
    ),
    MouseProfile(
        id="silent_tactile",
        name="Silent Tactile",
        subtitle="Muted Soft Click",
        snap_freq_hz=1450.0,
        snap_q=1.6,
        snap_gain=0.40,
        shell_freq_hz=760.0,
        shell_decay_ms=6.2,
        shell_gain=0.52,
        body_freq_hz=250.0,
        body_decay_ms=9.5,
        body_gain=0.56,
        noise_hz=1050.0,
        noise_decay_ms=2.8,
        noise_gain=0.36,
        down_peak=0.46,
        up_peak=0.32,
        duration_ms=34.0,
        tone_lowpass_hz=4800.0,
    ),
)

MOUSE_BUTTON_SPECS: dict[str, tuple[float, float]] = {
    "left": (1.00, 1.00),
    "right": (1.07, 0.96),
    "other": (0.82, 0.94),
}


def synthesize_mouse_click(
    profile: MouseProfile,
    button: str,
    phase: str,
) -> list[int]:
    rng = random.Random(f"mouse:{profile.id}:{button}:{phase}")
    btn_pitch, btn_gain = MOUSE_BUTTON_SPECS[button]
    is_up = phase == "up"

    freq_scale = btn_pitch * (1.22 if is_up else 1.0) * rng.uniform(0.98, 1.02)
    duration_ms = profile.duration_ms * (0.82 if is_up else 1.0)
    n = int(duration_ms * SAMPLE_RATE / 1000.0)
    buf = [0.0] * n

    onset = 0.28
    # Leaf snap transient
    add_impulse_click(
        buf,
        onset_ms=onset,
        center_hz=profile.snap_freq_hz * freq_scale,
        q=profile.snap_q,
        gain=profile.snap_gain * (0.68 if is_up else 1.0),
        pulse_ms=0.24,
    )
    # Secondary leaf rebound micro-tick (barely perceptible crispness on down)
    if not is_up and profile.id != "silent_tactile":
        add_impulse_click(
            buf,
            onset_ms=onset + 0.95,
            center_hz=profile.snap_freq_hz * 0.85 * freq_scale,
            q=2.6,
            gain=profile.snap_gain * 0.25,
            pulse_ms=0.20,
        )

    # Microswitch noise burst
    add_noise_burst(
        buf,
        rng=rng,
        onset_ms=onset + 0.05,
        decay_ms=profile.noise_decay_ms * (0.75 if is_up else 1.0),
        center_hz=profile.noise_hz * freq_scale,
        q=1.3,
        gain=profile.noise_gain * (0.65 if is_up else 1.0),
        attack_ms=0.14,
    )

    # Mouse shell & body cavity modes
    add_damped_mode(
        buf,
        onset_ms=onset,
        freq_hz=profile.shell_freq_hz * freq_scale,
        decay_ms=profile.shell_decay_ms * (0.78 if is_up else 1.0),
        gain=profile.shell_gain * (0.72 if is_up else 1.0),
        pitch_drop_ratio=0.06,
    )
    add_damped_mode(
        buf,
        onset_ms=onset,
        freq_hz=profile.body_freq_hz * btn_pitch,
        decay_ms=profile.body_decay_ms * (0.72 if is_up else 1.0),
        gain=profile.body_gain * (0.48 if is_up else 1.0),
        pitch_drop_ratio=0.10,
    )

    buf = lowpass_filter(buf, profile.tone_lowpass_hz * (1.1 if is_up else 1.0), q=0.707)
    target_peak = (profile.up_peak if is_up else profile.down_peak) * btn_gain
    return finalize_pcm(buf, target_peak=target_peak, fade_in_ms=0.18, fade_out_ms=10.0)


# ---------------------------------------------------------------------------
# Pack Generation Orchestrator
# ---------------------------------------------------------------------------

def generate_all(output_root: Path) -> tuple[int, int, int]:
    keyboard_root = output_root / "Keyboard"
    mouse_root = output_root / "Mouse"
    wav_count = 0

    for profile in KEYBOARD_PROFILES:
        pack_dir = keyboard_root / profile.id
        pack_dir.mkdir(parents=True, exist_ok=True)
        categories_manifest: dict[str, dict[str, list[str]]] = {}

        for category, (_, _, _, _, _, count) in CATEGORY_SPECS.items():
            down_files: list[str] = []
            up_files: list[str] = []
            for idx in range(count):
                down_name = f"{category}_down_{idx}.wav"
                up_name = f"{category}_up_{idx}.wav"

                down_pcm = synthesize_keyboard_stroke(profile, category, "down", idx)
                write_wav_mono_16(pack_dir / down_name, down_pcm)
                down_files.append(down_name)
                wav_count += 1

                up_pcm = synthesize_keyboard_stroke(profile, category, "up", idx)
                write_wav_mono_16(pack_dir / up_name, up_pcm)
                up_files.append(up_name)
                wav_count += 1

            categories_manifest[category] = {
                "down": down_files,
                "up": up_files,
            }

        manifest = {
            "id": profile.id,
            "name": profile.name,
            "subtitle": profile.subtitle,
            "accentHex": profile.accent_hex,
            "kind": "keyboard",
            "categories": categories_manifest,
            "keyOverrides": {},
        }
        (pack_dir / "pack.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    for mprofile in MOUSE_PROFILES:
        pack_dir = mouse_root / mprofile.id
        pack_dir.mkdir(parents=True, exist_ok=True)
        buttons_manifest: dict[str, dict[str, list[str]]] = {}

        for button in ("left", "right", "other"):
            down_name = f"{button}_down.wav"
            up_name = f"{button}_up.wav"

            down_pcm = synthesize_mouse_click(mprofile, button, "down")
            write_wav_mono_16(pack_dir / down_name, down_pcm)
            wav_count += 1

            up_pcm = synthesize_mouse_click(mprofile, button, "up")
            write_wav_mono_16(pack_dir / up_name, up_pcm)
            wav_count += 1

            buttons_manifest[button] = {
                "down": [down_name],
                "up": [up_name],
            }

        manifest = {
            "id": mprofile.id,
            "name": mprofile.name,
            "subtitle": mprofile.subtitle,
            "kind": "mouse",
            "buttons": buttons_manifest,
        }
        (pack_dir / "pack.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    gitkeep = output_root / ".gitkeep"
    if gitkeep.exists():
        os.remove(gitkeep)

    return len(KEYBOARD_PROFILES), len(MOUSE_PROFILES), wav_count


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    sound_packs_dir = repo_root / "Sources" / "Resources" / "SoundPacks"
    kb_count, mouse_count, wav_count = generate_all(sound_packs_dir)
    print(
        f"Generated {kb_count} keyboard packs and {mouse_count} mouse packs "
        f"({wav_count} WAV files) in {sound_packs_dir}"
    )


if __name__ == "__main__":
    main()
