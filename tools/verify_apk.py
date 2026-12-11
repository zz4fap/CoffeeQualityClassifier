#!/usr/bin/env python3
"""Compare the APK's actual Flutter assets with the reviewed source assets."""
import argparse
import hashlib
import pathlib
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODEL = ROOT / 'assets' / 'model.tflite'
LABELS = ROOT / 'assets' / 'labels.txt'
POLICY = ROOT / 'assets' / 'quality_policy.json'


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('apk', type=pathlib.Path,
                   help='Path to build/app/outputs/flutter-apk/app-release.apk')
    args = p.parse_args()
    with zipfile.ZipFile(args.apk) as z:
        actual_model = z.read('assets/flutter_assets/assets/model.tflite')
        actual_labels = z.read('assets/flutter_assets/assets/labels.txt')
        actual_policy = z.read('assets/flutter_assets/assets/quality_policy.json')
    expected_model = MODEL.read_bytes()
    expected_labels = LABELS.read_bytes()
    print('Source model SHA:', digest(expected_model))
    print('APK model SHA:   ', digest(actual_model))
    print('Source labels:', expected_labels.decode('utf-8').splitlines())
    print('APK labels:   ', actual_labels.decode('utf-8').splitlines())
    if digest(expected_model) != digest(actual_model):
        raise ValueError('APK model differs from new YOLO11m-cls source asset!')
    if actual_labels != expected_labels:
        raise ValueError('APK label mapping differs from source assets/labels.txt!')
    if actual_policy != POLICY.read_bytes():
        raise ValueError('APK quality policy differs from source asset!')
    print('PASS: APK embeds exactly the source model, labels and quality policy.')


if __name__ == '__main__':
    try:
        main()
    except Exception as ex:
        print('FAIL:', ex, file=sys.stderr)
        sys.exit(1)
