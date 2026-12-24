"""Fetch and verify the pinned detection and segmentation assets."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE=Path(__file__).resolve().parent
LOCK=json.loads((HERE/'weights.lock.json').read_text())

def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream,'sha256').hexdigest()

def reviewed(path,size,digest):
    return path.is_file() and path.stat().st_size==size and sha(path)==digest

def models(base,*,fetch=False):
    for key,model in LOCK.items():
        directory=base/'weights'/key
        for name,(size,digest) in model['files'].items():
            if Path(name).name!=name or not name.endswith(('.json','.safetensors','.txt')):
                raise ValueError('Unexpected asset name')
            path=directory/name
            if not reviewed(path,size,digest):
                if path.exists():
                    raise ValueError(f'The file {path} differs from the recorded version. Use a clean cache.')
                if not fetch:
                    raise ValueError(f'Missing {path}. Use --fetch to download the pinned weights.')
                url='https://huggingface.co/{repository}/resolve/{revision}/'.format(**model)+name
                if size > 10_000_000:
                    print(f'Fetching {key}/{name} ({size // 1_000_000} MB)', flush=True)
                path.parent.mkdir(exist_ok=True,parents=True)
                with tempfile.TemporaryDirectory(dir=directory) as work:
                    target=Path(work)/name
                    subprocess.run(['curl','-q','-fsSL','--retry','2','--proto','=https',
                                    '--proto-redir','=https','--output',str(target),url],check=True)
                    if not reviewed(target,size,digest):
                        raise ValueError(f'Verification failed for {path.name}.')
                    target.replace(path)
        print(key,model['revision'],'verified',flush=True)
