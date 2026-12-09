#!/usr/bin/env python3
"""Notch's sound family: D major pentatonic, a "felt-glass pluck", signature motif A4 -> D5 -> F#5.
Spec and reasons: _review/2026-12-09-design-research/06-sound-voice.md (SOUND SPEC). Our own design.
Writes 48 kHz mono 16-bit WAVs to Notch/Resources/Sounds/cue-<name>.wav, trimmed at -60 dB.
Usage: python3 assets/sounds/make_sounds.py
"""
import os
import wave

import numpy as np

SR = 48000
HZ = {'D3': 146.83, 'A3': 220.00, 'D4': 293.66, 'A4': 440.00, 'B4': 493.88, 'D5': 587.33,
      'F#5': 739.99, 'A5': 880.00, 'D6': 1174.66}
BRIGHT = ((1, 1.00, 1.00), (2, 0.15, 0.60), (4, 0.10, 0.35))   # (harmonic, amp, decay scale)
DARK = ((1, 1.00, 1.00), (2, 0.12, 0.60))                       # error / cancel: no 4th partial
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'Notch', 'Resources', 'Sounds')


def pluck(f, tau=0.08, attack=0.004, partials=BRIGHT, detune=0.0):
    n = int(SR * (attack + 6 * tau))
    t = np.arange(n) / SR
    y = np.zeros(n)
    for h, a, s in partials:
        env = np.minimum(t / attack, 1.0) * np.exp(-np.maximum(t - attack, 0) / (tau * s))
        y += a * env * np.sin(2 * np.pi * f * h * t)
        if detune and h == 1:                      # gentle shimmer for hero tails
            y += 0.5 * a * env * np.sin(2 * np.pi * (f + detune) * t)
    return y


def lowpass(x, fc):
    a = 1 - np.exp(-2 * np.pi * fc / SR)
    y = np.zeros_like(x)
    z = 0.0
    for i, v in enumerate(x):
        z += a * (v - z)
        y[i] = z
    return y


def tick():                                        # graphite tick for the pointer
    n = int(SR * 0.03)
    t = np.arange(n) / SR
    noise = np.random.default_rng(7).standard_normal(n)
    bp = lowpass(noise, 6000) - lowpass(noise, 2500)
    return bp * np.minimum(t / 0.001, 1) * np.exp(-t / 0.006) + \
        0.3 * np.sin(2 * np.pi * HZ['D6'] * t) * np.exp(-t / 0.015)


def norm(y, peak_dbfs):
    return y / np.max(np.abs(y)) * 10 ** (peak_dbfs / 20)


def cue(notes, peak_dbfs, lp=4500):
    """notes: list of (onset_s, note_name, kwargs)"""
    parts = [(o, pluck(HZ[nm], **kw)) for o, nm, kw in notes]
    out = np.zeros(int(SR * max(o for o, _ in parts)) + max(len(p) for _, p in parts))
    for o, p in parts:
        i = int(SR * o)
        out[i:i + len(p)] += p
    out = lowpass(out, lp)
    fade = int(SR * 0.01)
    out[-fade:] *= np.linspace(1, 0, fade)
    return norm(out, peak_dbfs)


def trim(y, floor_db=-60):
    above = np.nonzero(np.abs(y) > 10 ** (floor_db / 20))[0]
    if len(above) == 0:
        return y
    end = min(len(y), above[-1] + int(SR * 0.005))
    y = y[:end].copy()
    fade = min(int(SR * 0.005), len(y))
    y[-fade:] *= np.linspace(1, 0, fade)
    return y


SPEC = {
    'listen_start':   cue([(0, 'A4', dict(tau=.07)), (.06, 'D5', dict(tau=.07))], -16),
    'listen_stop':    cue([(0, 'D5', dict(tau=.06)), (.06, 'A4', dict(tau=.06))], -20, lp=3500),
    'listen_cancel':  cue([(0, 'A3', dict(tau=.05, partials=DARK))], -22, lp=2000),
    'answer_ready':   cue([(0, 'D5', dict(tau=.09)), (0, 'F#5', dict(tau=.09))], -20),
    'step_done':      cue([(0, 'D5', dict(tau=.06))], -22),
    'agent_done':     cue([(0, 'A4', {}), (.08, 'D5', {}), (.16, 'F#5', dict(tau=.18))], -16),
    'needs_approval': cue([(0, 'A4', {}), (.09, 'B4', dict(tau=.10))], -18),
    'error':          cue([(0, 'D4', dict(tau=.05, partials=DARK)), (.09, 'D4', dict(tau=.07, partials=DARK))], -18, lp=1800),
    'permission_ok':  cue([(0, 'D5', {}), (.07, 'F#5', {}), (.14, 'A5', dict(tau=.15))], -14),
    'timer_done':     cue([(0, 'A4', {}), (.08, 'D5', {}), (.16, 'F#5', {}), (.24, 'D6', dict(tau=.12, detune=2))], -12),
    'focus_start':    cue([(0, 'D4', dict(attack=.015, tau=.14)), (.12, 'A4', dict(attack=.015, tau=.14))], -22),
    'focus_end':      cue([(0, 'A4', {}), (.09, 'D5', {}), (.18, 'F#5', {}), (.27, 'A5', dict(tau=.12))], -16),
    'hatch':          cue([(0, 'D4', {}), (.09, 'A4', {}), (.18, 'D5', {}), (.27, 'F#5', {}), (.36, 'A5', dict(tau=.40, detune=2))], -12),
    'point':          norm(tick(), -28),
}


def write(name, y):
    path = os.path.join(OUT, f'cue-{name}.wav')
    with wave.open(path, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((np.clip(y, -1, 1) * 32767).astype('<i2').tobytes())
    return path


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for k, v in SPEC.items():
        y = trim(v)
        p = write(k, y)
        print(f'{k:15s} {len(y) / SR * 1000:6.0f} ms  peak {20 * np.log10(np.max(np.abs(y))):6.1f} dBFS  {os.path.relpath(p)}')
