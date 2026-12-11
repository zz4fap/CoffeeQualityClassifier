#!/usr/bin/env python3
"""Simulate smartphone ISP/camera variation on TRAIN images only.

This does NOT train a new model and is not domain adaptation by itself.
The application remains YOLO11m original until a new trained checkpoint is
independently validated and exported. NEVER run on validation/test folders.

Usage:
  python training/augment_camera_domains.py --source data/train \
      --destination data/train_camera_aug --copies 2 --seed 2026

Requirements: pip install pillow numpy
"""
import argparse
import csv
import io
import random
from pathlib import Path

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter

ALLOWED = {'.jpg', '.jpeg', '.png', '.webp'}


def perturb(image, rng):
    """Label-preserving perturbations; deliberately mild for color-sensitive task."""
    image = image.convert('RGB')
    a = np.asarray(image).astype(np.float32) / 255.0
    factors = rng.uniform(0.91, 1.09, size=3)
    # Color temperatures are approximated by bounded per-channel gains.
    a *= factors[None, None, :]
    a = np.clip(a, 0.0, 1.0)
    gamma = float(rng.uniform(0.92, 1.08))
    a = np.power(a, gamma)
    sigma = float(rng.uniform(0.0, 0.018))
    if sigma:
        a = np.clip(a + rng.normal(0.0, sigma, a.shape), 0.0, 1.0)
    out = Image.fromarray((255 * a).round().astype('uint8'), 'RGB')
    # Distinguish sensor/ISP shifts from geometric augmentations already trained.
    if rng.random() < 0.40:
        low_scale = float(rng.uniform(0.55, 0.90))
        new_size = (max(32, round(out.width * low_scale)),
                    max(32, round(out.height * low_scale)))
        out = out.resize(new_size, Image.Resampling.BICUBIC)
        out = out.resize(image.size, Image.Resampling.BILINEAR)
    if rng.random() < 0.25:
        out = out.filter(ImageFilter.GaussianBlur(float(rng.uniform(0.2, 0.75))))
    if rng.random() < 0.25:
        out = ImageEnhance.Sharpness(out).enhance(float(rng.uniform(0.7, 1.4)))
    buffer = io.BytesIO()
    out.save(buffer, 'JPEG', quality=int(rng.integers(58, 95)), subsampling=0)
    buffer.seek(0)
    with Image.open(buffer) as decoded:
        return decoded.convert('RGB').copy()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--source', type=Path, required=True, help='ONLY training class folders')
    ap.add_argument('--destination', type=Path, required=True)
    ap.add_argument('--copies', type=int, default=2)
    ap.add_argument('--seed', type=int, default=2026)
    args = ap.parse_args()
    src, dst = args.source.resolve(), args.destination.resolve()
    if dst == src or src in dst.parents or dst in src.parents:
        raise ValueError('Source and destination must be distinct and non-nested directories')
    if any(v in src.parts for v in ('val', 'valid', 'test', 'testing')):
        raise ValueError('Input directory must be a TRAIN subset only')
    if args.copies < 1 or args.copies > 10:
        raise ValueError('Use a controlled number of additional variants (1..10)')
    files = [p for p in sorted(src.glob('*/*')) if p.suffix.lower() in ALLOWED]
    if not files:
        raise RuntimeError(f'No class-folder images under {src}')
    if dst.exists():
        raise FileExistsError(f'Destination already exists: {dst}')
    dst.mkdir(parents=True)
    rng = np.random.default_rng(args.seed)
    records = []
    for path in files:
        class_name = path.parent.name
        out_dir = dst / class_name
        out_dir.mkdir(exist_ok=True)
        with Image.open(path) as read:
            original = read.convert('RGB')
        base_name = path.stem.replace(' ', '_')
        original_output = out_dir / f'{base_name}__original.png'
        original.save(original_output)
        records.append((str(path), str(original_output), class_name, 'original'))
        for i in range(args.copies):
            variant = perturb(original, rng)
            output = out_dir / f'{base_name}__cam_{i+1:02d}.jpg'
            variant.save(output, quality=95)
            records.append((str(path), str(output), class_name, 'camera_aug'))
    with (dst / 'augmentation_manifest.csv').open('w', newline='', encoding='utf-8') as f:
        writer = csv.writer(f)
        writer.writerow(('source_train_image', 'output_image', 'class_folder', 'transform'))
        writer.writerows(records)
    print(f'Saved {len(records)} images from {len(files)} train images into {dst}')
    print('IMPORTANT: Ultralytics class indices may be assigned alphabetically.')
    print('Re-check best.pt model.names before exporting TFLite. This script does NOT preserve numerical indices.')


if __name__ == '__main__':
    main()
