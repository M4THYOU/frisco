#!/bin/bash
# Package only runtime modules. Models are installed per user.
set -euo pipefail
cd "$(dirname "$0")"
dst="${1:?supply the absolute resource directory}"
mkdir -p "$dst"
cp {astra_scan,mesh_worker,live_look,look_models,foreground,single}.py "$dst/"
