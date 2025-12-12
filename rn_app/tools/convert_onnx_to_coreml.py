"""
Simple ONNX -> CoreML conversion helper.

Note: `coremltools` requires macOS Python environment. Run this on a Mac with
`pip install coremltools onnx`.

Usage:
  python convert_onnx_to_coreml.py --input ../models/rtmpose-t_simcc-body7_pt-body7_420e-256x192-026a1439_20230504.onnx --output rtm_pose.mlmodel

This script attempts to load an ONNX model and convert with coremltools.
"""
import argparse
import sys

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--input', '-i', required=True, help='Path to ONNX model')
    parser.add_argument('--output', '-o', required=True, help='Output CoreML .mlmodel path')
    args = parser.parse_args()

    try:
        import onnx
        import coremltools as ct
    except Exception as e:
        print('Missing dependencies: run on macOS and install `onnx` and `coremltools`', file=sys.stderr)
        print(e, file=sys.stderr)
        sys.exit(2)

    print(f'Loading ONNX model from {args.input} ...')
    onnx_model = onnx.load(args.input)

    print('Converting to CoreML (this may take a while) ...')
    try:
        mlmodel = ct.converters.onnx.convert(onnx_model)
        mlmodel.save(args.output)
        print('Saved CoreML model to', args.output)
    except Exception as e:
        print('Conversion failed:', e, file=sys.stderr)
        sys.exit(3)

if __name__ == '__main__':
    main()
