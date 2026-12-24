# Sourced by the build and setup scripts. Keep tools private to this checkout.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export FRISCO_CACHE="$root/.build"
export PATH="$FRISCO_CACHE/uv:$FRISCO_CACHE/node/bin:$PATH"
export UV_CACHE_DIR="$FRISCO_CACHE/uv-cache" UV_PYTHON_INSTALL_DIR="$HOME/Library/Application Support/Frisco/Python" UV_MANAGED_PYTHON=1
export NATIVE_BUILD_DIR="$FRISCO_CACHE/native"
export GODOT="$FRISCO_CACHE/Godot.app/Contents/MacOS/Godot"
mkdir -p "$FRISCO_CACHE"
fetch() {
  local dest="$1" url="$2" sha="$3"
  if [[ -f "$dest" ]] && echo "$sha  $dest" | shasum -a 256 -c -s; then return; fi
  echo "Fetching ${dest##*/}"
  curl -q -fLsS --retry 3 --proto '=https' "$url" -o "$dest.part"
  echo "$sha  $dest.part" | shasum -a 256 -c -
  mv "$dest.part" "$dest"
}
tools() {
  local base=https://github.com/godotengine/godot-builds/releases/download/4.7.2-stable/Godot_v4.7.2-stable
  cd "$FRISCO_CACHE"
  if [[ ! -x uv/uv ]]; then
    fetch uv.tgz https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz 9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1
    mkdir -p uv
    tar xzf uv.tgz --strip-components 1 -C uv
  fi
  if [[ ${1:-all} == scans || ${1:-all} == pupil ]]; then cd "$root"; return; fi
  if [[ ! -x node/bin/node ]]; then
    fetch node.tgz https://nodejs.org/dist/v24.22.3/node-v24.22.3-darwin-arm64.tar.gz ff6e17d4874b76d272212b908cc020d6e815fba5a6c7eaaa06add725840307fd
    mkdir -p node
    tar xzf node.tgz --strip-components 1 -C node
  fi
  if [[ ! -x "$GODOT" ]]; then
    fetch godot.zip "${base}_macos.universal.zip" c58a24e31d720be9d62f60cb5627c4e695fb72f21b0cfe1bc9ccaa9a3b3ba63e
    ditto -xk godot.zip .
  fi
  if [[ ! -s macos.zip ]]; then
    echo "Downloading Godot export templates (about 1.2 GB)"
    fetch templates.tpz "${base}_export_templates.tpz" f298490b8d44d934be425a5a65a51bf15f422428b229a06a6e11d9ffea248011
    unzip -p templates.tpz templates/macos.zip > macos.part
    mv macos.part macos.zip
  fi
  cd "$root"
}
