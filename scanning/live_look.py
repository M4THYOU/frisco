"""One Frisco job. An update can include prior crops and a new look or photos.

Each packet is a little-endian double (seconds), uint32 (size), and one upright
640x480 scene JPEG. The job is private and disposable. No movie name, object
class, camera identifier, conversation, user path or reference model is needed.
"""

from __future__ import annotations

import gc
import json
import os
import re
import struct
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ENGINE = Path.home() / "Library/Application Support/Frisco/Geometry/2"
MAX_BYTES = 49 * 1024 * 1024
START = time.monotonic()


class NoView(ValueError):
    pass


def write(job, value):
    tmp = job / "pending"
    tmp.write_text(json.dumps(value, allow_nan=False))
    tmp.replace(job / "status.json")


def read_look(path, *, sparse=False):
    samples = []
    if not 12 < path.stat().st_size <= MAX_BYTES:
        raise NoView("input")
    with path.open("rb") as stream:
        path.unlink()
        while header := stream.read(12):
            if len(header) != 12:
                raise NoView("input")
            seconds, size = struct.unpack("<dI", header)
            if (not 0 <= seconds <= (86400 if sparse else 20.01)
                    or not 100 < size <= 512 * 1024 or len(samples) >= (32 if sparse else 600)):
                raise NoView("input")
            if samples and (seconds <= samples[-1][0] or (not sparse and seconds - samples[-1][0] > .501)):
                raise NoView("input")
            data = stream.read(size)
            if len(data) != size or not data.startswith(b"\xff\xd8"):
                raise NoView("input")
            samples.append((seconds, data))
    return samples


def subject(text):
    words = re.findall(r"[^\W_]+", text.lower())
    while words and words[0] in ("a", "an", "the", "my", "this", "that"):
        words.pop(0)
    name = " ".join(words[:7])[:64]
    return "" if name in ("this", "it", "thing", "object", "whatever", "auto") else name


class Locator:
    def __init__(self, hint):
        from transformers import AutoModelForZeroShotObjectDetection, AutoProcessor

        path = ENGINE / "weights/detector"
        self.proc = AutoProcessor.from_pretrained(path, local_files_only=True, use_fast=True)
        self.model = (
            AutoModelForZeroShotObjectDetection.from_pretrained(path, local_files_only=True)
            .eval()
            .to("mps")
        )
        self.names = {"object": "an object", "hand": "hand", "person": "person"}
        self.target = None
        if hint:
            self.names["named"] = hint
            self.target = "named"
        self.prompt = ". ".join(self.names.values()) + "."
        self.dot = self.proc.tokenizer.convert_tokens_to_ids(".")

    def locate(self, image):
        import numpy as np
        import torch

        with torch.inference_mode():
            data = self.proc(
                images=image[:, :, ::-1].copy(),
                text=self.prompt,
                size={"shortest_edge": 384, "longest_edge": 512},
                return_tensors="pt",
            ).to("mps")
            out = self.model(**data)
            logits = out.logits[0].sigmoid().cpu().numpy()
            boxes = out.pred_boxes[0].cpu().numpy()
            stops = np.flatnonzero(data.input_ids[0].cpu().numpy() == self.dot)
        # Read the per-phrase scores instead of concatenated text labels.
        if len(stops) != len(self.names):
            raise NoView("target")
        starts = np.r_[1, stops[:-1] + 1]
        scores = {name: logits[:, a:b].max(axis=1) for name, a, b in zip(self.names, starts, stops)}
        x, y, w, h = boxes.T
        main = np.maximum.reduce([v for k, v in scores.items() if k not in ("person", "hand")])
        confidence = scores[self.target] if self.target else main
        # Large enough to fit and near the optical axis. For an explicitly
        # named object, accept a smaller item away from the centre.
        if self.target:
            rank = (
                confidence
                * np.clip(w * h / 0.024, 0, 1)
                * np.exp(-1.25 * ((x - 0.5) ** 2 + (y - 0.5) ** 2))
            )
        else:
            rank = (
                confidence
                * np.clip(w * h / 0.14, 0, 1) ** 0.78
                * np.exp(-4 * ((x - 0.5) ** 2 + (y - 0.5) ** 2))
            )
        rank[(scores["hand"] > main) | (scores["person"] > main) | (w < 0.07) | (h < 0.07)] = 0
        i = int(np.argmax(rank))
        if rank[i] < (0.21 if self.target else 0.095) or confidence[i] < (0.28 if self.target else 0.16):
            return None
        x, y, w, h = boxes[i]
        box = np.clip(
            [(x - w / 2) * 640, (y - h / 2) * 480, (x + w / 2) * 640, (y + h / 2) * 480],
            [0, 0, 0, 0],
            [639, 479, 639, 479],
        ).tolist()
        return {
            "box": box,
            "rank": float(rank[i]),
            "confidence": float(confidence[i]),
            "scores": {k: float(v[i]) for k, v in scores.items()},
        }


def choose_interval(rows, times, anchor, target):
    """Choose a single continuous presentation, favoring the spoken reference."""
    if not rows:
        return {}

    def label(row):
        return target or max(
            (k for k in row["scores"] if k not in ("hand", "person")), key=row["scores"].get
        )

    def score(i):
        row = rows[i]
        if target:
            return row["confidence"]
        detail = min(1.0, row["detail"] / 5)
        return row["rank"] * (0.35 + 0.65 * detail) / (1 + 0.21 * abs(times[i] - anchor))

    # A sustained target outranks a single false positive. Break at a
    # disappearance or a change of subject, even inside a long history.
    groups = []
    for i in sorted(rows):
        if groups:
            j = groups[-1][-1]
            same = label(rows[i]) == label(rows[j])
            if not same and "object" in (label(rows[i]), label(rows[j])):
                same = rows[i]["scores"].get(label(rows[j]), 0) >= 0.4 * rows[i]["confidence"]
            if same and times[i] - times[j] <= 0.86:
                groups[-1].append(i)
                continue
        groups.append([i])
    group = max(groups, key=lambda g: (sum(sorted(map(score, g), reverse=True)[:3]),
                                      -min(abs(times[i] - anchor) for i in g)))
    best = max(group, key=score)
    return {i: rows[i] for i in group if abs(times[i] - times[best]) <= 3.0}


def ready(rows, times):
    good = [i for i, row in rows.items()
            if row["rank"] >= 0.17 and row["confidence"] >= 0.29 and row["detail"] >= 1.2]
    return len(good) >= 3 and times[good[-1]] - times[good[0]] >= 0.55


class Look:
    def __init__(self, samples, job):
        import numpy as np

        self.times = np.array([s for s, _ in samples])
        self.n = len(samples)
        self.root = job / "work"
        self.path = job / "look"
        self.raw = samples
        self.photos = False
        self.images = {}
        self.masks = {}
        self.rows = {}

    def image(self, i):
        import cv2 as cv
        import numpy as np

        if i not in self.images:
            decoded = cv.imdecode(np.frombuffer(self.raw[i][1], np.uint8), cv.IMREAD_COLOR)
            if decoded is None:
                raise NoView("input")
            if self.photos:
                h, w = decoded.shape[:2]
                scale = min(640 / w, 480 / h)
                w, h = max(1, round(w*scale)), max(1, round(h*scale))
                x, y = (640-w)//2, (480-h)//2
                frame = np.full((480, 640, 3), 98, np.uint8)
                frame[y:y+h, x:x+w] = cv.resize(decoded, (w, h), interpolation=cv.INTER_AREA)
                decoded = frame
            elif decoded.shape != (480, 640, 3):
                raise NoView("input")
            self.images[i] = decoded
        return self.images[i]

    def matte(self, i):
        return self.masks[i]

    def receive(self, sequence, *, guided=False):
        import numpy as np

        job = self.root.parent
        write(job, {"phase": "sampling", "sequence": sequence})
        while not self.path.exists():
            if time.monotonic() - START > 95:
                raise NoView("input")
            time.sleep(0.03)
        timing = json.loads((job / "timing").read_text())
        samples = read_look(self.path, sparse=guided and timing.get("guided") is True)
        if not samples or samples[:self.n] != self.raw:
            raise NoView("input")
        self.raw = samples
        self.times = np.array([s for s, _ in samples])
        self.n = len(samples)
        self.anchor = float(timing["anchor"])
        return timing["final"]

    def survey(self, hint):
        import cv2 as cv
        import numpy as np
        import torch
        from foreground import Segmenter

        locator = Locator(hint)
        seen = set()
        sequence = 0
        # Ask for the newest exposures after loading the detector. The app
        # keeps collecting during transcription, routing and model startup.
        while True:
            final = self.receive(sequence)
            # Probe by timestamp. Reuse inferences when a later batch arrives.
            # Short glimpses get more samples per second than long histories.
            step = min(0.40, max(0.13, self.times[-1] / 6))
            targets = np.arange(0, self.times[-1], step)
            indices = np.unique(np.searchsorted(self.times, np.r_[targets, self.times[-1]])).tolist()
            for i in indices:
                if i in seen or any(abs(self.times[i]-self.times[j]) < step * 0.45 for j in seen):
                    continue
                seen.add(i)
                image = self.image(i)
                small = cv.cvtColor(image[::4, ::4], cv.COLOR_BGR2GRAY)
                if small.std() < 4:
                    continue
                row = locator.locate(image)
                if row:
                    x, y, right, bottom = map(int, row["box"])
                    crop = image[y:bottom, x:right]
                    if not crop.size:
                        continue
                    focus = np.abs(cv.Laplacian(cv.cvtColor(crop, cv.COLOR_BGR2GRAY), cv.CV_32F))
                    row["detail"] = float(focus.clip(0, 60).mean())
                    self.rows[i] = row
            selected = choose_interval(self.rows, self.times, self.anchor, locator.target)
            if final or (not hint and ready(selected, self.times)):
                self.rows = selected
                break
            sequence += 1
        self.examined = len(seen)
        if not self.rows:
            raise NoView("target" if hint else "empty")
        if hint and len(seen) >= 4 and len(self.rows) < 2:
            raise NoView("target")
        del locator
        gc.collect()
        torch.mps.empty_cache()
        write(self.root.parent, {"phase": "separating"})
        segment = Segmenter()
        for i, d in list(self.rows.items()):
            im = self.image(i)
            mask = segment.run(im, [d["box"]])[0]
            y, x = np.nonzero(mask)
            if (
                len(x) < (1800 if hint else 4500)
                or len(x) > 480 * 640 * 0.96
                or np.ptp(x) < 28
                or np.ptp(y) < 28
            ):
                del self.rows[i]
                continue
            edge = ((x < 2) | (x > 637) | (y < 2) | (y > 477)).sum() / len(x) ** 0.5
            sharp = cv.Laplacian(cv.cvtColor(im, cv.COLOR_BGR2GRAY), cv.CV_32F)
            focus = np.abs(sharp[mask > 127]).clip(0, 60).mean()
            if focus < 0.62:
                del self.rows[i]
                continue
            d.update(
                focus=float(focus),
                area=len(x),
                edge=float(edge),
                quality=float(d["rank"] ** 0.62 * min(focus / 8, 1.2) ** 0.45 / (1 + edge * 0.55)),
            )
            self.masks[i] = mask
        if not self.rows:
            raise NoView("target" if hint else "empty")
        self.best = max(self.rows, key=lambda i: self.rows[i]["quality"])


def preview_view(job, index, frame, mask):
    """Publish a masked view only after encoding. A missing preview never blocks the scan."""
    import cv2 as cv
    import numpy as np

    try:
        x, y, w, h = cv.boundingRect(mask)
        if not w or not h:
            return
        crop = np.dstack((frame, mask))[y:y+h, x:x+w]
        crop[crop[:, :, 3] == 0] = 0
        if max(w, h) > 448:
            scale = 448 / max(w, h)
            crop = cv.resize(crop, (max(1, round(w*scale)), max(1, round(h*scale))), interpolation=cv.INTER_AREA)
        pending = job / "pending.png"
        if cv.imwrite(str(pending), crop, [cv.IMWRITE_PNG_COMPRESSION, 1]):
            pending.replace(job / f"view-{index}.png")
    except (OSError, cv.error):
        pass


def review(job):
    # Keep the interactive path independent of torch, segmentation and mesh generation.
    sys.path.insert(0, str(HERE))
    import astra_scan
    key = sys.stdin.buffer.readline(4096).decode().strip()
    try:
        prior = astra_scan.load_views(job / "previous.json")
        timing = json.loads((job / "timing").read_text())
        look = Look(read_look(job / "look", sparse=True), job)
        write(job, astra_scan.guide(look, (job / "subject").read_text(), key, prior,
                                    timing["retained"], timing.get("manual") is True))
    except astra_scan.ScanError as exc:
        raise NoView(str(exc)) from None


def run(job, astra=False):
    write(job, {"phase": "finding"})
    instruction = (job / "subject").read_text()
    (job / "subject").unlink()
    (job / "work").mkdir()
    os.environ.update(
        LAB=str(job),
        LOOK_ASSETS=str(ENGINE / "weights"),
        HF_HUB_OFFLINE="1",
        TRANSFORMERS_OFFLINE="1",
        TOKENIZERS_PARALLELISM="false",
        DEVICE="mps",
    )
    sys.path.insert(0, str(HERE))
    import torch

    torch.set_num_threads(3)

    look = Look([], job)
    if astra:
        import astra_scan
        try:
            from foreground import Segmenter
            key = sys.stdin.buffer.readline(4096).decode().strip()
            prior = astra_scan.load_views(job / "previous.json")
            photos = sorted(job.glob("photo-*.img"))
            if photos and prior[1]:
                look = Look([(i, p.read_bytes()) for i, p in enumerate(photos)], job)
                look.photos = True
                look.anchor = 0
            elif not look.receive(0, guided=True):
                raise NoView("input")
            write(job, {"phase": "selecting"})
            name, boxes, title = astra_scan.select(look, instruction, key, prior)
            look.examined = min(32 - len(prior[1]), look.n)
            look.rows = [i for i in boxes if i >= 0]
            write(job, {"phase": "separating"})
            crops = []

            def collect(i, frame, mask):
                crops.append((frame, mask))
                preview_view(job, i, frame, mask)

            pairs = astra_scan.paired_views(look, boxes, Segmenter(), collect, prior[1])
            astra_scan.save_views(job / "views.json", name, crops)
            write(job, {"phase": "generating", "views": len(pairs)})
            look.raw.clear()
            look.images.clear()
            look.masks.clear()
            code = astra_scan.generate(pairs, key, instruction, name)
            write(job, {"phase": "fitting"})
            astra_scan.build(code, job / "model.glb")
        except astra_scan.ScanError as exc:
            raise NoView(str(exc)) from None
        result = dict(kind="object", astra=True, indices=list(pairs), partial=len(pairs)<4,
                      title=title, observation=name, yaw=22, pitch=14)
    else:
        look.survey(subject(instruction[:96]))
        gc.collect()
        torch.mps.empty_cache()
        preview_view(job, 0, look.image(look.best), look.matte(look.best))
        from look_models import reconstruct
        write(job, {"phase": "fitting"})
        result = reconstruct(look, job / "model.glb")
    result.update(
        phase="done",
        received=look.n,
        seconds=round(float(look.times[-1]), 3),
        elapsed=round(time.monotonic() - START, 2),
        inspected=list(look.rows),
        examined=look.examined,
        reference=look.anchor,
        selected=[round(float(look.times[i]), 3) for i in look.rows],
    )
    write(job, result)


if __name__ == "__main__":
    os.umask(0o077)
    folder = Path(sys.argv[1]).resolve(strict=True)
    try:
        if sys.argv[2:] == ["--guide"]:
            review(folder)
        else:
            run(folder, sys.argv[2:] == ["--astra"])
    except NoView as exc:
        write(folder, {"phase": "error", "reason": str(exc)})
    except Exception:
        write(folder, {"phase": "error", "reason": "engine"})
        raise
