"""Run a generated builder in a separate, default-deny macOS sandbox.

Only a bounded, numeric triangle stream can leave on stdout. The parent
validates it independently and owns all filesystem and GLB operations.
"""
import ast
import builtins
import ctypes
import math
import random
import resource
import signal
import struct
import sys

import numpy as np
import trimesh as tm


def confine():
    resource.setrlimit(resource.RLIMIT_CPU, (45, 50))
    resource.setrlimit(resource.RLIMIT_FSIZE, (16 << 20, 16 << 20))
    signal.alarm(60)
    # Preload geometry dependencies before denying access to the environment.
    tm.creation.icosphere(subdivisions=1)
    tm.creation.cylinder(radius=1, segment=[[0, 0, 0], [1, 2, 3]])
    lib = ctypes.CDLL("/usr/lib/libsandbox.dylib")
    error = ctypes.c_char_p()
    policy = b"""(version 1)(deny default)(allow sysctl-read)
        (allow file-read* (subpath "/System") (subpath "/usr"))"""
    if lib.sandbox_init(policy, 0, ctypes.byref(error)):
        raise RuntimeError("Cannot secure geometry worker")


def build(code):
    root = ast.parse(code)
    if len(root.body) != 1 or not isinstance(root.body[0], ast.FunctionDef) or root.body[0].name != "build":
        raise ValueError("Expected build()")
    for node in ast.walk(root):
        if isinstance(node, (ast.Import, ast.ImportFrom, ast.ClassDef, ast.Global, ast.With)):
            raise ValueError("Unsupported statement")
        if isinstance(node, ast.Attribute) and (node.attr.startswith("_") or node.attr in {
            "load", "save", "dump", "export", "ctypes", "fromfile", "tofile", "system", "loadtxt"
        }):
            raise ValueError("Unsupported operation")
    safe = """abs all any bool dict enumerate float int isinstance len list map max min pow
        range reversed round set slice sorted str sum tuple zip ValueError Exception filter
        type divmod iter next AssertionError""".split()
    scope = dict(np=np, tm=tm, math=math, random=random,
                 __builtins__={k: getattr(builtins, k) for k in safe})
    random.seed(0)
    np.random.seed(0)
    exec(compile(root, "geometry", "exec"), scope)
    out = sys.stdout.buffer
    for mesh, rgb in scope["build"]():
        if not len(mesh.faces):
            continue
        color = np.asarray(rgb).ravel()[:3]
        if color.max() <= 1:
            color = color * 255
        out.write(struct.pack("<II3B", len(mesh.vertices), len(mesh.faces), *np.rint(color).astype(int)))
        out.write(np.asarray(mesh.vertices, dtype="<f4").tobytes())
        out.write(np.asarray(mesh.faces, dtype="<u4").tobytes())


if __name__ == "__main__":
    confine()
    build(sys.stdin.buffer.read(150001).decode())
