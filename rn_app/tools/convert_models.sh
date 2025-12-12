#!/usr/bin/env bash
set -euo pipefail

# Wrapper to convert existing ONNX models in ../models to CoreML using the Python helper.
# Must run on macOS with coremltools installed.

SRC_DIR="../models"
OUT_DIR="../ios/Models"
mkdir -p "$OUT_DIR"

for f in "$SRC_DIR"/*.onnx; do
  [ -e "$f" ] || continue
  name=$(basename "$f" .onnx)
  out="$OUT_DIR/${name}.mlmodel"
  echo "Converting $f -> $out"
  python3 tools/convert_onnx_to_coreml.py -i "$f" -o "$out"
done

echo "Done. Copy the .mlmodel files into the Xcode project and add to target."
