#!/bin/bash
# Optional local conversion. Neither upstream code nor weights ship in the repository.
set -euo pipefail
source "$(dirname "$0")/tools.sh"
cd "$FRISCO_CACHE"
fetch meyelens.whl https://files.pythonhosted.org/packages/16/5e/c56800e0838efcc9fd8df6cc4f92c47ba0fb711ce50bb7315b1c690318ca/meyelens-2.0.2-py3-none-any.whl 5cc903cee4bfd24471f7ad49b969eaeebbb3667d219665b52e1f433613f885ba
tmp=$(mktemp -d "$FRISCO_CACHE/pupil.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
unzip -q meyelens.whl meyelens/models/meye_default.pt -d "$tmp"
cd "$tmp"
uv run --python 3.11 --with torch==2.7.0 --with transformers==4.57.6 --with coremltools==9.0 --with numpy==1.26.4 "$root/tracking/convert_model.py"
xcrun coremlcompiler compile Pupil.mlpackage "$tmp"
dest="$HOME/Library/Application Support/Frisco/Detectors"
mkdir -p "$dest"
if [[ -e "$dest/Pupil.mlmodelc" ]]; then mv "$dest/Pupil.mlmodelc" "$tmp/previous"; fi
mv Pupil.mlmodelc "$dest/"
