"""Short, silent interaction clips from the same isolated surfaces as feature shots."""

import hashlib
from pathlib import Path
import subprocess
import tempfile
import time


def record(output, execute, steps, run):
    """Sample around each input once. Keep real elapsed time, including blocking probe calls."""
    with tempfile.TemporaryDirectory(dir=output.parent, prefix="frames-") as tmp:
        root = Path(tmp)
        frames = []
        start = time.monotonic()

        def sample(seconds):
            end = None
            while True:
                before = time.monotonic()
                if before - start >= 12 or len(frames) >= 180:
                    raise ValueError("Clip exceeded the review budget; shorten the route")
                result = execute("jpeg")
                path = Path(result["jpeg"])
                if (path.resolve() != path or path.parent != run
                        or not path.stem.isdecimal() or path.suffix not in (".jpg", ".jpeg")):
                    raise ValueError("Unexpected video frame path")
                frame = root / f"{len(frames)}.jpg"
                path.rename(frame)
                frames.append((frame.name, time.monotonic()))
                if end is None:
                    end = frames[-1][1] + seconds
                if time.monotonic() >= end:
                    break
                time.sleep(max(0, before + 1 / 15 - time.monotonic()))

        sample(0.3)
        for command in steps[:-1]:
            execute(command)
            if not command.startswith(("focus ", "wait ", "read ")):
                sample(0.65)
        execute(steps[-1])
        sample(1.2)
        if len(frames) < 2 or frames[-1][1] - start > 12:
            raise ValueError("Incomplete or overlong video capture")
        timeline = root / "frames.txt"
        timeline.write_text("".join(
            f"file {name}\nduration {following - stamp:.6f}\n"
            for (name, stamp), (_, following) in zip(frames, frames[1:])
        ) + f"file {frames[-1][0]}\n")
        subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-n", "-threads", "2",
            "-f", "concat", "-safe", "1", "-i", timeline, "-an", "-filter_threads", "2",
            "-vf", "fps=15,scale=1600:1600:force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p",
            "-c:v", "libx264", "-threads", "2", "-preset", "veryfast", "-crf", "18",
            "-movflags", "+faststart", output,
        ], check=True, timeout=45)
        return {"file": output.name, "samples": len(frames),
                "elapsed_seconds": round(frames[-1][1] - frames[0][1], 3),
                "max_sample_gap_ms": round(max(b[1] - a[1] for a, b in zip(frames, frames[1:])) * 1000, 1),
                "sha256": hashlib.sha256(output.read_bytes()).hexdigest()}
