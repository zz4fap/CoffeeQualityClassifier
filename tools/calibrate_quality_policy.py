#!/usr/bin/env python3
"""Fit AND independently validate camera-quality thresholds; never use class labels.

CSV columns (one row per IMAGE, not per repeated crop):
  sample_id,device_id,split,quality_ok,mean_y,dark_fraction,
  bright_fraction,channel_clip_fraction,saturation_clip_fraction,laplacian_variance

split must be 'calibration' or 'validation'. quality_ok is an independent
human judgement about IMAGE USABILITY (1 or 0), not the coffee class.
Images for a physical sample must not span calibration and validation sets.
Do not calibrate on your final paired device/classification evaluation set.
"""
import argparse
import csv
import datetime
import json
import math
from collections import Counter, defaultdict
from pathlib import Path

FIELDS = ['mean_y', 'dark_fraction', 'bright_fraction',
          'channel_clip_fraction', 'saturation_clip_fraction', 'laplacian_variance']


def quantile(values, q):
    seq = sorted(float(v) for v in values)
    if not seq:
        raise ValueError('No valid-image measurements for percentile')
    t = (len(seq) - 1) * q
    lower = int(math.floor(t))
    upper = int(math.ceil(t))
    if lower == upper:
        return seq[lower]
    return seq[lower] * (upper - t) + seq[upper] * (t - lower)


def classify(row, t):
    return any((
        row['mean_y'] < t['min_mean_y'],
        row['mean_y'] > t['max_mean_y'],
        row['dark_fraction'] > t['max_dark_fraction'],
        row['bright_fraction'] > t['max_bright_fraction'],
        row['channel_clip_fraction'] > t['max_channel_clip_fraction'],
        row['saturation_clip_fraction'] > t['max_saturation_clip_fraction'],
        row['laplacian_variance'] < t['min_laplacian_variance'],
    ))


def score(rows, thresholds):
    good = [r for r in rows if r['quality_ok'] == 1]
    bad = [r for r in rows if r['quality_ok'] == 0]
    false_reject = sum(classify(r, thresholds) for r in good)
    true_reject = sum(classify(r, thresholds) for r in bad)
    return {
        'n': len(rows), 'acceptable': len(good), 'unacceptable': len(bad),
        'false_rejections': false_reject, 'true_rejections': true_reject,
        'false_reject_rate': false_reject / len(good) if good else None,
        'bad_image_detection_rate': true_reject / len(bad) if bad else None,
    }


def compute_thresholds(good, q):
    return {
        'min_mean_y': quantile((r['mean_y'] for r in good), q),
        'max_mean_y': quantile((r['mean_y'] for r in good), 1-q),
        'max_dark_fraction': quantile((r['dark_fraction'] for r in good), 1-q),
        'max_bright_fraction': quantile((r['bright_fraction'] for r in good), 1-q),
        'max_channel_clip_fraction': quantile((r['channel_clip_fraction'] for r in good), 1-q),
        'max_saturation_clip_fraction': quantile((r['saturation_clip_fraction'] for r in good), 1-q),
        'min_laplacian_variance': quantile((r['laplacian_variance'] for r in good), q),
    }


def read_data(path):
    rows = []
    with open(path, newline='', encoding='utf-8') as file:
        for line in csv.DictReader(file):
            row = {field: float(line[field]) for field in FIELDS}
            row.update({
                'sample_id': line['sample_id'].strip(),
                'device_id': line['device_id'].strip(),
                'split': line['split'].strip().lower(),
                'quality_ok': int(line['quality_ok']),
            })
            if not row['sample_id'] or not row['device_id']:
                raise ValueError('Blank sample_id or device_id')
            if row['split'] not in {'calibration', 'validation'} or row['quality_ok'] not in {0, 1}:
                raise ValueError('Invalid split or quality_ok')
            rows.append(row)
    if not rows:
        raise ValueError('Input CSV is empty')
    seen = defaultdict(set)
    for row in rows:
        seen[row['sample_id']].add(row['split'])
    leaks = [sample for sample, splits in seen.items() if len(splits) > 1]
    if leaks:
        raise ValueError(f'Physical samples appear in both splits: {leaks[:6]}')
    return rows


def calibrate(rows):
    calib = [r for r in rows if r['split'] == 'calibration']
    val = [r for r in rows if r['split'] == 'validation']
    good = [r for r in calib if r['quality_ok'] == 1]
    bad = [r for r in calib if r['quality_ok'] == 0]
    if len(good) < 20 or len(bad) < 10:
        raise ValueError('Calibration requires >=20 acceptable and >=10 unacceptable images')
    if len(val) < 30:
        raise ValueError('Independent validation needs at least 30 images')
    candidates = []
    for q in [0.001, 0.005, 0.01, 0.02, 0.04, 0.06, 0.08, 0.10]:
        t = compute_thresholds(good, q)
        s = score(calib, t)
        if s['false_reject_rate'] <= 0.10:
            candidates.append((s['bad_image_detection_rate'], -s['false_reject_rate'], -q, t))
    if not candidates:
        raise ValueError('No candidate satisfies <=10% false rejection on calibration data')
    thresholds = max(candidates, key=lambda x: x[:3])[3]
    calibration = score(calib, thresholds)
    validation = score(val, thresholds)
    per_device = {device: score([r for r in val if r['device_id'] == device], thresholds)
                  for device in sorted({r['device_id'] for r in val})}
    fully_validated = (
        validation['n'] >= 60 and validation['acceptable'] >= 20 and
        validation['unacceptable'] >= 20 and
        validation['false_reject_rate'] <= 0.10 and
        validation['bad_image_detection_rate'] >= 0.40 and
        all(item['acceptable'] >= 10 and item['false_reject_rate'] <= 0.20
            for item in per_device.values())
    )
    return {
        'schema': 'coffee_quality_policy_v1',
        'validated': fully_validated,
        'calibration_source': 'independently_quality_annotated_device_images',
        'thresholds': thresholds,
        'validation': {
            'id': f'QA-{datetime.datetime.now(datetime.timezone.utc):%Y%m%dT%H%M%SZ}',
            'independent_sample_count': validation['n'],
            'selection_rule': 'best bad-image detection at <=10% calibration false rejection',
            'calibration_metrics': calibration,
            'independent_metrics': validation,
            'independent_metrics_by_device': per_device,
            'accepted': fully_validated,
            'label_kind': 'image_quality_only_not_coffee_class',
        },
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--csv', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    args = p.parse_args()
    result = calibrate(read_data(args.csv))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('Generated:', args.out)
    print('Independently validated:', result['validated'])
    print('Validation summary:', result['validation']['independent_metrics'])
    if not result['validated']:
        print('WARNING: quality gating remains OBSERVATION ONLY; collect more/better data.')


if __name__ == '__main__':
    main()
