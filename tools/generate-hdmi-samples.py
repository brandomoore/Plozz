"""Render the listening-room score with NumPy and FFmpeg. See docs/playback-engines.md for DTS-HD."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np


RATE = 48000
parser = argparse.ArgumentParser(description=__doc__)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--envelopes-only", action="store_true", help="Measure existing files without re-encoding")
mode.add_argument("--height-master", type=Path, help="Export the original 5.1.4 WAVE for offline authoring only")
args = parser.parse_args()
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
    power = np.mean(padded.reshape(-1, 960, audio.shape[1]) ** 2, axis=1)
    # Each record is the mix followed by L, C, R, SL, SR, RL, RR, LFE in stage order.
    if audio.shape[1] == 6:
        power = np.pad(power, ((0, 0), (0, 2)))[:, [0, 2, 1, 4, 5, 6, 7, 3]]
    elif audio.shape[1] == 8:
        power = power[:, [0, 2, 1, 6, 7, 4, 5, 3]]
    elif audio.shape[1] == 10:
        # Keep the two unused rear slots dark. Append TFL, TFR, TBL, TBR.
        power = np.pad(power, ((0, 0), (0, 2)))[:, [0, 2, 1, 4, 5, 10, 11, 3, 6, 7, 8, 9]]
    else:
        raise ValueError(f"Unexpected channel count for {path.name}")
    rms = np.sqrt(np.column_stack((power.sum(axis=1) / audio.shape[1], power)))
    envelope = np.zeros_like(rms)
    previous = np.zeros(rms.shape[1])
    for i, value in enumerate(rms):
        previous += (value - previous) * np.where(value > previous, .42, .13)
        envelope[i] = previous
    peaks = np.maximum(envelope.max(axis=0), 1e-9)
    path.with_suffix(".rms").write_bytes(np.rint(envelope * (255 / peaks)).astype("u1").tobytes())


def encode(path, samples, layout, options):
    if args.envelopes_only:
        return
    with tempfile.TemporaryDirectory(dir=OUTPUT) as staging:
        output = Path(staging) / path.name
        subprocess.run([
            "ffmpeg", "-nostdin", "-cpuflags", "0", "-v", "error", "-f", "s16le", "-ar", str(RATE),
            "-ch_layout", layout, "-i", "pipe:0", *options, "-threads", "1", "-fflags", "+bitexact",
            "-map_metadata", "-1", str(output)
        ], input=samples, check=True)
        output.replace(path)


bed = score
score = np.zeros((28 * RATE, 10))
score[:14*RATE, :6] = bed[:14*RATE]
score[22*RATE:, :6] = bed[14*RATE:]
heights = [(6, [69, 73, 76]), (7, [78, 76, 73]), (9, [74, 71, 69]), (8, [66, 64, 62])]
for i, (channel, phrase) in enumerate(heights):
    start = 14 + i * 2
    note(channel, start, phrase[0] - 12, 2, .32 * gain, pad=True)
    for beat, pitch, level in zip([0, .50, .875], phrase, [.70, .46, .53]):
        note(channel, start + beat, pitch, 2 - beat, level * gain)
    for bar, chord in [(0, [69, 73, 76, 78]), (24, [67, 71, 74, 81])]:
        note(channel, bar, chord[i], 4, .21 * gain, pad=True)
        note(channel, bar + 2.5 + i * .25, chord[i], 1.5 - i * .25, .32 * gain)
height_pcm = np.rint(score * 32767).astype("<i2").tobytes()
if args.height_master:
    encode(args.height_master, height_pcm, "5.1.4", ["-c:a", "pcm_s16le"])
    raise SystemExit

for name, options in FORMATS.items():
    path = OUTPUT / f"Room-{name}.mka"
    encode(path, pcm, "5.1(side)", options)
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
score = np.zeros((24 * RATE, 8))
for begin, end, offset in [(0, 12, 0), (12, 20, 4)]:
    score[(begin + offset)*RATE:(end + offset)*RATE, [0, 1, 2, 3, 6, 7]] = bed[begin*RATE:end*RATE]
for channel, start, phrase in [(5, 12, [73, 71, 69]), (4, 14, [66, 64, 62])]:
    note(channel, start, phrase[0] - 12, 2, .34 * gain, pad=True)
    for beat, pitch, level in zip([0, .50, .875], phrase, [.73, .47, .56]):
        note(channel, start + beat, pitch, 2 - beat, level * gain)
    for bar in [0, 20]:
        note(channel, bar, 62 if channel == 5 else 69, 4, .24 * gain, pad=True)
reference = OUTPUT / "Room-lpcm.flac"
surround_pcm = np.rint(score * 32767).astype("<i2").tobytes()
encode(reference, surround_pcm, "7.1", ["-c:a", "flac", "-compression_level", "8"])
surround_order = [0, 2, 1, 7, 5, 4, 6, 3]
for name, path, channels in [
    ("lpcm", reference, surround_order),
    ("dtshd", OUTPUT / "Room-dtshd.mka", ORDER),
    ("dtshd71", OUTPUT / "Room-dtshd71.mka", surround_order),
    ("height", OUTPUT / "Room-height.mka", [0, 2, 1, 5, 4, 6, 7, 9, 8, 3]),
]:
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-xerror", "-i", str(path), "-f", "s16le", "pipe:1"])
    if name == "lpcm" and raw != surround_pcm:
        raise ValueError("The surround reference must decode to the exact 7.1 master")
    if name == "dtshd" and raw != pcm:
        raise ValueError("Re-author DTS-HD from the updated master before shipping")
    if name in ("height", "dtshd71"):
        layout, master, rate, header = (
            ("7.1", surround_pcm, 768000, "72f81f4e1104") if name == "dtshd71"
            else ("5.1.4", height_pcm, 192000, "72f81f4e1102")
        )
        metadata = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-show_entries", "stream=profile,channel_layout,sample_rate",
            "-of", "json", str(path),
        ]))
        if metadata["streams"] != [{"profile": "DTS-HD MA", "channel_layout": layout, "sample_rate": "48000"}] or raw != master:
            raise ValueError(f"{name}: must decode to the exact {layout} master")
        bursts = subprocess.check_output([
            "ffmpeg", "-v", "error", "-xerror", "-i", str(path), "-c:a", "copy",
            "-dtshd_rate", str(rate), "-dtshd_fallback_time", "0", "-f", "spdif", "pipe:1",
        ])
        original = subprocess.check_output([
            "ffmpeg", "-v", "error", "-xerror", "-i", str(path), "-c:a", "copy", "-f", "dts", "pipe:1",
        ])
        # FFmpeg expresses the carrier rate in stereo frames, including for HBR.
        burst_bytes = 512 * rate * 4 // RATE
        recovered = bytearray()
        for i in range(0, len(bursts), burst_bytes):
            burst = bursts[i:i+burst_bytes]
            if burst[:6] != bytes.fromhex(header):
                raise ValueError("Expected a DTS-HD type IV burst")
            size = int.from_bytes(burst[18:20], "little")
            recovered.extend(np.frombuffer(burst, dtype="<u2", count=size // 2, offset=20).byteswap().tobytes())
        if len(bursts) != len(master) // (2 * len(channels)) * rate * 4 // RATE or recovered != original:
            raise ValueError(f"{name}: DTS-HD extension lost in HDMI transport")
    audio = np.frombuffer(raw, dtype="<i2").reshape(-1, len(channels))
    for i, channel in enumerate(channels):
        cue = audio[(4 + 2*i)*RATE:(6 + 2*i)*RATE]
        if np.max(np.abs(cue[:, channel])) < 100 or np.any(np.delete(cue, channel, axis=1)):
            raise ValueError(f"{name}: wrong speaker at cue {i}")
    write_envelope(path, audio)
    print(f"{name}: {len(audio) / RATE:.2f}s, {len(channels)} isolated cues")
