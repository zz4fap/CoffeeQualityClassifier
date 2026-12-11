#!/usr/bin/env python3
"""Paired analysis of CoffeeClass exported experimental JSON.

Usage:
    python evaluation/evaluate_phone_logs.py --truth truth.csv \
        --logs android11.json android14.json android15.json

For LEGACY logs lacking event.device_id, add exactly one explicit --device-ids
value per input file, in file order. Camera names must never identify devices.
Separate reports are printed for each version, schema and acquisition policy.
Entries without version information are reported as unversioned legacy data.

Failed/partial acquisition events contribute to the reported coverage but NOT
classification accuracy. Cancellation caused by app backgrounding deliberately
produces no event and must be tracked separately in the acquisition protocol.
"""
import argparse
import csv
import hashlib
import json
import math
import random
from collections import Counter, defaultdict
from pathlib import Path

LABELS = ['Duro', 'Mole', 'RioZona', 'Riado', 'Rio']
MODEL_SHA = '734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b'


def exact_mcnemar(before, after):
    b = sum(a and not z for a, z in zip(before, after))
    c = sum(not a and z for a, z in zip(before, after))
    n = b + c
    if not n:
        return b, c, 1.0
    # Integer power of two avoids float overflow for n >= 1024.
    p = min(1.0, (2 * sum(math.comb(n, i) for i in range(min(b, c) + 1))) / (1 << n))
    return b, c, p


def accuracy(data):
    return sum(y == p for y, p in data) / len(data) if data else float('nan')


def macro_f1(data):
    if not data:
        return float('nan')
    scores = []
    for label in LABELS:
        tp = sum(y == label and p == label for y, p in data)
        fp = sum(y != label and p == label for y, p in data)
        fn = sum(y == label and p != label for y, p in data)
        scores.append(2 * tp / (2 * tp + fp + fn) if (2 * tp + fp + fn) else 0)
    return sum(scores) / len(scores)


def bootstrap_delta(paired, repeats=2500, seed=2026):
    rng = random.Random(seed)
    n = len(paired)
    if not n:
        return float('nan'), float('nan')
    deltas = []
    for _ in range(repeats):
        sample = [paired[rng.randrange(n)] for _ in range(n)]
        deltas.append(sum((truth == enh) - (truth == raw)
                          for truth, raw, enh in sample) / n)
    deltas.sort()
    return deltas[int(.025 * repeats)], deltas[int(.975 * repeats) - 1]


def load_log(path):
    data = json.loads(path.read_text(encoding='utf-8-sig'))
    if isinstance(data, dict):
        data = [data]
    if not isinstance(data, list):
        raise ValueError(f'{path}: expected a JSON array or single object')
    if any(not isinstance(event, dict) for event in data):
        raise ValueError(f'{path}: log contains an invalid event')
    return data


def read_truth(path):
    with path.open(newline='', encoding='utf-8-sig') as f:
        rows = list(csv.DictReader(f))
    truth = {}
    for row in rows:
        sid, label = row['sample_id'].strip(), row['label'].strip()
        if not sid or sid in truth:
            raise ValueError(f'Duplicate/blank ground-truth sample_id: {sid!r}')
        if label not in LABELS:
            raise ValueError(f'Unknown ground-truth label for {sid}: {label}')
        truth[sid] = label
    return truth


def protocol_key(event):
    """Return the protocol identity, using recorded settings rather than device names."""
    version = event.get('version') or 'legacy-unversioned'
    schema = event.get('schema') or 'legacy-no-schema'
    policy = {
        key: event[key]
        for key in ('auto_retake_enabled', 'strict_rejection_enabled',
                    'max_retakes_per_frame', 'thresholds_externally_validated',
                    'quality_policy', 'normalization')
        if key in event
    }
    profiles = event.get('preprocessing_profiles', ['baseline', 'enhanced'])
    if profiles not in (['baseline'], ['baseline', 'enhanced'],
                        ['baseline', 'calibrated'], ['baseline', 'enhanced', 'calibrated']):
        raise ValueError(f'Unknown preprocessing profiles: {profiles!r}')
    policy['preprocessing_profiles'] = profiles
    if 'calibrated' in profiles:
        profile = event.get('calibration_profile')
        if not isinstance(profile, dict) or not profile.get('id'):
            raise ValueError('Missing calibration profile identity')
        policy['calibration_profile_id'] = profile['id']
        policy['calibration_strength'] = profile.get('strength')
    if 'enhanced_execution' in event:
        policy['enhanced_execution'] = event['enhanced_execution']
    return str(version), str(schema), json.dumps(policy, sort_keys=True, separators=(',', ':'))


def protocol_label(protocol):
    version, schema, policy_json = protocol
    policy = json.loads(policy_json)
    options = ['profiles=' + '+'.join(policy['preprocessing_profiles'])]
    if 'enhanced_execution' in policy:
        options.append('enhanced=' + str(policy['enhanced_execution']))
    if 'max_retakes_per_frame' in policy:
        options.append(f'retakes={policy["max_retakes_per_frame"]}')
    if 'strict_rejection_enabled' in policy:
        options.append(f'strict={policy["strict_rejection_enabled"]}')
    if 'auto_retake_enabled' in policy:
        options.append(f'auto_retake={policy["auto_retake_enabled"]}')
    digest = hashlib.sha256(policy_json.encode('utf-8')).hexdigest()[:12]
    options.append(f'policy={digest}')
    return f'{version} / {schema} / {", ".join(options)}'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--truth', type=Path, required=True)
    parser.add_argument('--logs', type=Path, nargs='+', required=True)
    parser.add_argument('--device-ids', nargs='+',
                        help='One anonymous device ID per legacy file, in --logs order')
    parser.add_argument('--fusion',
                        choices=['uniform', 'highestConfidence', 'entropyWeighted',
                                 'majorityVote', 'qualityWeighted'],
                        default='uniform')
    parser.add_argument('--comparison', choices=['enhanced', 'calibrated'],
                        default='enhanced', help='Profile to compare with Baseline')
    args = parser.parse_args()
    comparison = args.comparison
    if args.device_ids and len(args.device_ids) != len(args.logs):
        parser.error('--device-ids requires one ID per log file')
    fallback_ids = args.device_ids or [None] * len(args.logs)
    truth = read_truth(args.truth)
    groups = defaultdict(list)
    failures = Counter()
    total = Counter()
    discarded = Counter()
    legacy_fusion_versions = {None, 'unversioned', '2.0', '2.0.0', '2.0.1', '2.0.2', '2.0.3'}
    skipped_versions = Counter()
    for path, fallback_id in zip(args.logs, fallback_ids):
        for event in load_log(path):
            version = event.get('version')
            if (args.fusion in ('majorityVote', 'qualityWeighted') and
                    version in legacy_fusion_versions):
                skipped_versions[version or 'unversioned'] += 1
                continue
            device = event.get('device_id') or fallback_id
            if not isinstance(device, str) or not device.strip():
                parser.error(f'{path} lacks device_id. Supply --device-ids for legacy logs.')
            device = device.strip()
            sid = event.get('sample_id')
            if not isinstance(sid, str) or not sid.strip():
                raise ValueError(f'Blank sample_id in {path}')
            sid = sid.strip()
            if sid not in truth:
                raise ValueError(f'Unknown sample_id {sid} in {path}')
            if event.get('model_sha256') != MODEL_SHA:
                raise ValueError(f'Mixed/unverified model version in {path}, {sid}')
            key = (protocol_key(event), device)
            total[key] += 1
            discarded[key] += int(event.get('discarded_frames') or 0)
            if (event.get('captured_frame_count') != 3 or
                event.get('valid_triplet') is False or
                event.get('fusion') is None or
                event.get('failure_reason')):
                failures[key] += 1
                print(f'Excluded failed/partial triplet: {device}, {sid}; '
                      f'reason={event.get("failure_reason")}; protocol={protocol_label(key[0])}')
                continue
            has_comparison = comparison in json.loads(key[0][2])['preprocessing_profiles']
            try:
                baseline = event['fusion']['baseline'][args.fusion]['label']
                compared = (
                    event['fusion'][comparison][args.fusion]['label']
                    if has_comparison
                    else None
                )
            except (KeyError, TypeError) as exc:
                raise ValueError(f'Invalid fusion record in {path}, {sid}') from exc
            if baseline not in LABELS or (has_comparison and compared not in LABELS):
                raise ValueError(f'Unknown predicted class in {path}, {sid}')
            groups[key].append((sid, truth[sid], baseline, compared))
    print('Fusion:', args.fusion, '(model scores are NOT temperature-calibrated)')
    for version, count in sorted(skipped_versions.items()):
        print(f'Skipped {count} archived v{version} acquisitions: '
              f'{args.fusion} was introduced in v2.0.4.')
    if skipped_versions and not total:
        parser.error(f'No records available for {args.fusion}')
    active_protocol = None
    for protocol, device in sorted(total):
        if active_protocol != protocol:
            active_protocol = protocol
            print('Protocol:', protocol_label(protocol))
            print(f'device_id | N valid/attempted | coverage | baseline acc | {comparison} acc | '
                  f'baseline macro-F1 | {comparison} macro-F1 | 95% paired delta CI | '
                  'McNemar exact p (b/c) | discarded frames')
        key = protocol, device
        rows = groups[key]
        sids = [row[0] for row in rows]
        if len(set(sids)) != len(sids):
            raise ValueError(f'Duplicate sample ID per device {device} in '
                             f'{protocol_label(protocol)}; select one trial per physical sample')
        baseline = [(truth, predicted) for _, truth, predicted, _ in rows]
        if comparison in json.loads(protocol[2])['preprocessing_profiles']:
            paired = [(t, b, e) for _, t, b, e in rows]
            compared = [(t, e) for _, t, _, e in rows]
            ci = bootstrap_delta(paired)
            b, c, p = exact_mcnemar([t == x for t, x in baseline],
                                    [t == x for t, x in compared])
            compared_accuracy = f'{accuracy(compared):.3f}'
            compared_f1 = f'{macro_f1(compared):.3f}'
            paired_metrics = f'[{ci[0]:+.3f}, {ci[1]:+.3f}] | {p:.4g} ({b}/{c})'
        else:
            compared_accuracy = compared_f1 = 'n/a'
            paired_metrics = 'n/a | n/a'
        print(f'{device} | {len(rows)}/{total[key]} | '
              f'{len(rows)/total[key]:.3f} | '
              f'{accuracy(baseline):.3f} | {compared_accuracy} | '
              f'{macro_f1(baseline):.3f} | {compared_f1} | '
              f'{paired_metrics} | {discarded[key]}')
        if failures[key]:
            print(f'  {device}: {failures[key]} failed/incomplete acquisitions '
                  'excluded from accuracy; counted in coverage.')
    print('CAUTION: clustered lots/correlated images require lot-level inference.')
    print('App lifecycle cancellations produce no acquisition entry by design; '
          'count them separately in field protocol.')


if __name__ == '__main__':
    main()
