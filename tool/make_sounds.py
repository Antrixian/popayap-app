"""Makes the PopaYap notification sounds (original tones, no license needed).

Run: python3 tool/make_sounds.py  -> writes assets/sounds/*.wav
"""
import math, struct, wave, os

RATE = 44100

def note(freq, dur, vol=0.35, attack=0.008, release=0.12):
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, t / attack) * (math.exp(-t / release) if release else 1.0)
        # Sine with a soft 2nd harmonic for a bell-like tone.
        s = math.sin(2 * math.pi * freq * t) + 0.25 * math.sin(4 * math.pi * freq * t)
        out.append(vol * env * s / 1.25)
    return out

def seq(*parts, gap=0.0):
    out = []
    for p in parts:
        out += p + [0.0] * int(RATE * gap)
    return out

def mix(a, b, offset):
    o = int(RATE * offset)
    out = a + [0.0] * max(0, o + len(b) - len(a))
    for i, v in enumerate(b):
        out[o + i] += v
    return out

def write(name, samples):
    path = os.path.join(os.path.dirname(__file__), '..', 'assets', 'sounds', name)
    peak = max(1e-9, max(abs(s) for s in samples))
    scale = min(1.0, 0.9 / peak)
    with wave.open(path, 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(b''.join(struct.pack('<h', int(s * scale * 32767)) for s in samples))

C5, E5, G5, A5, C6, E6 = 523.25, 659.25, 783.99, 880.0, 1046.5, 1318.5
A3, F4, D4 = 220.0, 349.23, 293.66

# New message: two soft notes up.
write('message.wav', mix(note(E5, 0.35, 0.3), note(A5, 0.45, 0.3), 0.09))
# Needs your answer (file offer, pairing): three rising notes.
write('attention.wav', mix(mix(note(C5, 0.4), note(E5, 0.4), 0.12), note(G5, 0.6), 0.24))
# File received: bright chord.
write('received.wav', mix(mix(note(C6, 0.7, 0.25, release=0.25), note(E6, 0.7, 0.2, release=0.25), 0.05), note(G5, 0.7, 0.2, release=0.25), 0.1))
# All files sent: one short rising pair.
write('sent.wav', mix(note(G5, 0.25, 0.25, release=0.08), note(C6, 0.35, 0.25, release=0.12), 0.07))
# Failed / declined / no space: two low notes down.
write('error.wav', mix(note(F4, 0.35, 0.35, release=0.15), note(D4, 0.5, 0.35, release=0.2), 0.16))
