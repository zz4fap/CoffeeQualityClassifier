#!/usr/bin/env python3
"""Generate assets/labels.txt from verified training-index mapping.

Example JSON structure (DO NOT assume an index order):
{
  "0": "<actual quality for class 0>",
  "1": "<actual quality for class 1>",
  "2": "<actual quality for class 2>",
  "3": "<actual quality for class 3>",
  "4": "<actual quality for class 4>"
}
Use actual class-index-to-quality information from the yolo_fold_5 training.
"""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def normalise(name):
    return name.strip().casefold().replace(' ', '').replace('-', '')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('mapping_json', help='Authoritative JSON export from training indices')
    args = p.parse_args()
    mapping = json.loads(pathlib.Path(args.mapping_json).read_text(encoding='utf-8'))
    if set(mapping) != {'0', '1', '2', '3', '4'}:
        raise ValueError('Expected exactly keys "0",...,"4"')
    names = [mapping[str(i)].strip() for i in range(5)]
    if any(not x for x in names) or len(set(names)) != 5:
        raise ValueError('Five nonempty distinct names required')
    categories = {'mole', 'duro', 'riado', 'rio', 'riozona'}
    alias = {'soft': 'mole', 'hard': 'duro'}
    normalised = {alias.get(normalise(x), normalise(x)) for x in names}
    if normalised != categories:
        raise ValueError('Expected the five quality categories: Mole/Soft, '
                         'Duro/Hard, Riado, Rio, RioZona/Rio Zona')
    output = ROOT / 'assets' / 'labels.txt'
    output.write_text('\n'.join(names) + '\n', encoding='utf-8')
    print('Wrote', output)
    for i, label in enumerate(names):
        print(f'  model output {i} -> {label}')
    print('IMPORTANT: This checks category membership, not whether your '
          'original class-index association is correct. Confirm with training data.')


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        print('FAIL:', exc, file=sys.stderr)
        sys.exit(1)
