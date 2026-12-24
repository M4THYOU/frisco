# Component licenses

[Apache 2.0](LICENSE) covers Frisco's original software. The following components retain their own terms. This repository contains source and hardware files. The build also downloads tools, libraries and model assets. Review their upstream terms before redistributing a built app or model pack.

## Included here

- The [binocular plate](hardware/binocular-frame.stl) adapts [MEYELens hardware](https://github.com/raffaelemazziotti/MEYElens/tree/main/3d_print_files) under [CERN-OHL-P-2.0](hardware/LICENSE-HARDWARE). See the [hardware guide](hardware/README.md) for attribution and modifications.
- [AprilTag](https://github.com/AprilRobotics/apriltag) material in the tracker carries the [upstream notice](tracking/LICENSE-AprilTag).
- [Lucide](https://lucide.dev/) icons carry the [included license](app/icons/LICENSE).
- IBM Carbon theme material and IBM Plex Sans carry the [theme license](app/preview/carbon/themes-LICENSE.txt) and [font license](app/preview/carbon/ibm-plex-sans-LICENSE.txt).

## Optional pupil model

The full setup and `./setup pupil` download the [MEYELens 2.0.2 wheel](https://pypi.org/project/meyelens/2.0.2/), verify its checksum, extract the pretrained checkpoint and convert it locally. The [upstream project](https://github.com/raffaelemazziotti/MEYElens) identifies its software as GPL-3.0. We haven't verified a separate license for the checkpoint. Frisco makes no Apache license grant for those weights or the converted model. Neither is committed here.

Use `./setup build` for the independent contrast detector. See [detector selection](SETUP.md#choose-a-pupil-detector) for selecting a different implementation or model.

## Downloaded during setup

- The engine and native bindings use [Godot](app/native/LICENSE-Godot) and [godot-cpp](https://github.com/godotengine/godot-cpp/blob/godot-4.5-stable/LICENSE.md). See [Godot's third-party notices](https://github.com/godotengine/godot/blob/4.7.2-stable/COPYRIGHT.txt).
- The preview uses [Electron and Chromium](https://github.com/electron/electron/blob/main/LICENSE), [Node.js](https://github.com/nodejs/node/blob/main/LICENSE), [Acorn and Acorn JSX](https://github.com/acornjs/acorn), [PDF.js](https://github.com/mozilla/pdf.js/blob/master/LICENSE), [Marked](https://github.com/markedjs/marked), [parse5](https://github.com/inikulin/parse5), [entities](https://github.com/fb55/entities) and [SheetJS](https://git.sheetjs.com/sheetjs/sheetjs). Preserve the accompanying component notices, including those for codecs, fonts and character maps.
- Local scans use [Grounding DINO](https://huggingface.co/IDEA-Research/grounding-dino-tiny), [SAM 2.1](https://huggingface.co/facebook/sam2.1-hiera-tiny), a [DINO configuration](https://huggingface.co/facebook/dino-vitb16), [TripoSR code](https://github.com/VAST-AI-Research/TripoSR) and [TripoSR weights](https://huggingface.co/stabilityai/TripoSR). See the [asset manifest](scanning/weights.lock.json), [reconstruction manifest](scanning/neural.lock.json), [installer](scanning/install_look.py) and [Python packages](scanning/requirements.txt).
- Tool and package versions are specified in the [bootstrap](scripts/tools.sh), [native build](app/native/build.sh), [parser lockfile](app/preview/package-lock.json) and [pupil installer](scripts/pupil.sh). They include uv, Python, SCons, PyTorch, Transformers and Core ML Tools.
