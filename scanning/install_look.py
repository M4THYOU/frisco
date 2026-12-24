"""Install the local reconstruction runtime. No Frisco project or recording is read."""

import argparse
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

import assets

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / "Library/Application Support/Frisco/Geometry/2"


def neural_url(key):
    code = "https://raw.githubusercontent.com/VAST-AI-Research/TripoSR/107cefdc244c39106fa830359024f6a2f1c78871/"
    model = "https://huggingface.co/stabilityai/TripoSR/resolve/5b521936b01fbe1890f6f9baed0254ab6351c04a/"
    if key.startswith("code/tsr/") or key == "code/LICENSE":
        return code + key.removeprefix("code/")
    if key == "tripo/dino.json":
        return "https://huggingface.co/facebook/dino-vitb16/resolve/f205d5d8e640a89a2b8ef0369670dfc37cc07fc2/config.json"
    if key in ("tripo/config.yaml", "tripo/model.ckpt"):
        return model + key.removeprefix("tripo/")
    raise ValueError("Unknown TripoSR file")


def neural_files(source, fetch):
    neural = json.loads((HERE / "neural.lock.json").read_text())
    for key, (size, digest) in neural.items():
        if Path(key).is_absolute() or ".." in Path(key).parts:
            raise ValueError("Invalid model file")
        path = source / "weights" / key
        if fetch and not path.exists():
            if size > 10_000_000:
                print(f"Fetching {key} ({size // 1_000_000} MB)", flush=True)
            path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
                scratch = Path(tmp) / "download"
                subprocess.run(
                    [
                        "curl",
                        "-q",
                        "-fsSL",
                        "--retry",
                        "2",
                        "--proto",
                        "=https",
                        "--proto-redir",
                        "=https",
                        "-o",
                        scratch,
                        neural_url(key),
                    ],
                    check=True,
                )
                if not assets.reviewed(scratch, size, digest):
                    raise ValueError("Verification failed for " + key)
                scratch.replace(path)
        if not assets.reviewed(path, size, digest):
            raise ValueError("Missing or changed TripoSR asset " + key)
        yield Path(key)


def install(source, target, fetch=False):
    if target == source or source in target.parents:
        raise ValueError("Install outside the asset cache.")
    # Verify code and model weights before use. Never install examples or cached fits.
    assets.models(source, fetch=fetch)
    files = [Path(name) / item for name, model in assets.LOCK.items() for item in model["files"]]
    files.extend(neural_files(source, fetch))
    target.mkdir(parents=True, exist_ok=True)
    for key in files:
        src = source / "weights" / key
        dst = target / "weights" / key
        if dst.exists() and assets.sha(dst) == assets.sha(src):
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dst.parent) as work:
            copy = Path(work) / key.name
            # macOS uses copy-on-write when both files are on the same APFS volume.
            if subprocess.run(
                ["/bin/cp", "-c", src, copy], stderr=subprocess.DEVNULL, check=False
            ).returncode:
                shutil.copyfile(src, copy)
            if assets.sha(copy) != assets.sha(src):
                raise ValueError("Copy failed: " + key.name)
            copy.replace(dst)
    print("Verified reconstruction assets. Preparing Python packages.", flush=True)
    python = target / "env/bin/python"
    if not python.exists():
        subprocess.run(["uv", "venv", "--python", "3.12", target / "env"], check=True)
    subprocess.run(
        [
            "uv",
            "pip",
            "install",
            "--python",
            python,
            "-r",
            HERE / "requirements.txt",
            "einops==0.8.2",
            "omegaconf==2.4.0",
        ],
        check=True,
    )
    subprocess.run(
        [
            python,
            "-I",
            "-c",
            "import torch,cv2,transformers,trimesh,einops,omegaconf; assert torch.backends.mps.is_available()",
        ],
        check=True,
    )
    (target / "ready").write_text("1\n")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "assets", type=Path, help="Local cache containing verified detector, SAM and TripoSR weights"
    )
    parser.add_argument(
        "--fetch", action="store_true", help="Download missing verified model assets to the specified cache"
    )
    args = parser.parse_args()
    install(args.assets.expanduser().resolve(), ROOT, fetch=args.fetch)
