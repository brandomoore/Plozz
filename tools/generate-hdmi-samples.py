"""Render the listening-room score with NumPy and FFmpeg. See docs/playback-engines.md for DTS-HD."""

from pathlib import Path
import subprocess

import numpy as np


RATE = 48000
OUTPUT = Path(__file__).resolve().parents[1] / "App/Resources/HDMITests"
# FFmpeg 5.1(side): left, right, center, low frequency, left surround, right surround.
ORDER = [0, 2, 1, 5, 4, 3]
FORMATS = {
    "ac3": ["-c:a", "ac3", "-b:a", "448k"],
    "eac3": ["-c:a", "eac3", "-b:a", "640k"],
    "truehd": ["-c:a", "truehd", "-strict", "-2"],
    "dts": ["-af", "apad=pad_dur=1", "-frames:a", "1875", "-c:a", "dca", "-strict", "-2", "-b:a", "768k"],
}


def note(channel, start, pitch, length, gain, pad=False):
    """Felt keys, soft strings and a short bass bloom, with no sharp attacks."""
    t = np.arange(round(length * RATE)) / RATE
    frequency = 440 * 2 ** ((pitch - 69) / 12)
    phase = 2 * np.pi * frequency * t
    if channel == 3:
        voice = np.sin(phase)
        attack, decay = .09, 1.1
    elif pad:
        voice = .55 * np.sin(phase * .998) + .45 * np.sin(phase * 1.002) + .13 * np.sin(2 * phase)
        attack, decay = .34, .28
    else:
        voice = np.sin(phase + .35 * np.sin(2 * phase) * np.exp(-5 * t))
        voice += .28 * np.sin(phase * 2.002) * np.exp(-2 * t) + .09 * np.sin(phase * 4.008) * np.exp(-4 * t)
        attack, decay = .018, 2.3
    envelope = (1 - np.exp(-t / attack)) * np.exp(-decay * t)
    envelope *= np.sin(np.pi / 2 * np.clip((length - t) / .32, 0, 1)) ** 2
    first = round(start * RATE)
    score[first:first + len(t), channel] += gain * envelope * voice


score = np.zeros((20 * RATE, 6))
for start, chord in [(0, [50, 57, 64, 66, 69]), (16, [43, 55, 59, 62, 69])]:
    for i, pitch in enumerate(chord):
        note(ORDER[i], start, pitch, 4, .31, pad=True)
        note(ORDER[i], start + .25 + .5 * i, pitch + 12, 1.6, .44)
    note(3, start + .12, 31, 3.7, .16)

for i, phrase in enumerate([(62, 69, 73), (66, 71, 74), (69, 76, 78), (76, 74, 69), (66, 62, 57)]):
    start = 4 + 2 * i
    note(ORDER[i], start, phrase[0] - (12 if i < 3 else 0), 2, .34, pad=True)
    for beat, pitch, gain in zip([0, .50, .875], phrase, [.73, .47, .56]):
        note(ORDER[i], start + beat, pitch, 2 - beat, gain)
note(3, 14, 33, 1.1, .35)
note(3, 15, 31, 1, .31)
gain = .21 / np.max(np.abs(score))
score *= gain
pcm = np.rint(score * 32767).astype("<i2").tobytes()

OUTPUT.mkdir(parents=True, exist_ok=True)


def write_envelope(path, audio):
    """20 ms RMS windows, smoothed attack/release. Never tap encoded HDMI data."""
    samples = audio.astype(np.float64)
    padded = np.pad(samples, ((0, -len(samples) % 960), (0, 0)))
    rms = np.sqrt(np.mean(padded.reshape(-1, 960 * audio.shape[1]) ** 2, axis=1))
    envelope = np.zeros_like(rms)
    previous = 0
    for i, value in enumerate(rms):
        previous += (value - previous) * (.42 if value > previous else .13)
        envelope[i] = previous
    path.with_suffix(".rms").write_bytes(np.rint(envelope * (255 / envelope.max())).astype("u1").tobytes())


for name, options in FORMATS.items():
    path = OUTPUT / f"Room-{name}.mka"
    subprocess.run([
        "ffmpeg", "-nostdin", "-cpuflags", "0", "-y", "-v", "error", "-f", "s16le", "-ar", str(RATE),
        "-ch_layout", "5.1(side)", "-i", "pipe:0", *options, "-threads", "1", "-fflags", "+bitexact",
        "-map_metadata", "-1", str(path)
    ], input=pcm, check=True)
    decoded = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-f", "f32le", "pipe:1"
    ])
    audio = np.frombuffer(decoded, dtype="<f4").reshape(-1, 6)
    if not 19.95 <= len(audio) / RATE <= 20.1 or np.max(np.abs(audio)) > .3:
        raise ValueError(f"{name}: duration or peak out of bounds")
    for i, channel in enumerate(ORDER):
        section = audio[(4 + i * 2) * RATE + 4800:(6 + i * 2) * RATE - 4800]
        rms = np.sqrt(np.mean(section ** 2, axis=0))
        if rms[channel] < .005 or rms[channel] < 30 * np.max(np.delete(rms, channel)):
            raise ValueError(f"{name}: unexpected speaker energy at cue {i}: {rms}")
    write_envelope(path, audio)
    print(f"{name}: {len(audio) / RATE:.2f}s, peak {20*np.log10(np.max(np.abs(audio))):.1f} dBFS, six isolated cues")

# WAVE 7.1 stores the rears before the sides. Insert both rear phrases between
# the two side cues, and include the rear pair in the opening and closing chords.
bed = score
score = np.zeros((24 * RATE, 8))
for begin, end, offset in [(0, 12, 0), (12, 20, 4)]:
    score[(begin + offset)*RATE:(end + offset)*RATE, [0, 1, 2, 3, 6, 7]] = bed[begin*RATE:end*RATE]
for channel, start, phrase in [(5, 12, [73, 71, 69]), (4, 14, [66, 64, 62])]:
    note(channel, start, phrase[0] - 12, 2, .34 * gain, pad=True)
    for beat, pitch, level in zip([0, .50, .875], phrase, [.73, .47, .56]):
        note(channel, start + beat, pitch, 2 - beat, level * gain)
    for bar in [0, 20]:
        note(channel, bar, 62 if channel == 5 else 69, 4, .24 * gain, pad=True)
reference = OUTPUT / "Room-lpcm.wav"
subprocess.run([
    "ffmpeg", "-nostdin", "-y", "-v", "error", "-f", "s16le", "-ar", str(RATE),
    "-ch_layout", "7.1", "-i", "pipe:0", "-c:a", "pcm_s16le", "-fflags", "+bitexact", str(reference)
], input=np.rint(score * 32767).astype("<i2").tobytes(), check=True)
for name, path, channels in [
    ("lpcm", reference, [0, 2, 1, 7, 5, 4, 6, 3]),
    ("dtshd", OUTPUT / "Room-dtshd.mka", ORDER),
]:
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-xerror", "-i", str(path), "-f", "s16le", "pipe:1"])
    if name == "dtshd" and raw != pcm:
        raise ValueError("Re-author DTS-HD from the updated master before shipping")
    audio = np.frombuffer(raw, dtype="<i2").reshape(-1, len(channels))
    for i, channel in enumerate(channels):
        cue = audio[(4 + 2*i)*RATE:(6 + 2*i)*RATE]
        if np.max(np.abs(cue[:, channel])) < 100 or np.any(np.delete(cue, channel, axis=1)):
            raise ValueError(f"{name}: wrong speaker at cue {i}")
    write_envelope(path, audio)
    print(f"{name}: {len(audio) / RATE:.2f}s, {len(channels)} isolated cues")
