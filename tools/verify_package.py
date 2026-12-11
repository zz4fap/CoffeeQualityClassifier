#!/usr/bin/env python3
"""Inspect source assets without TensorFlow, Flutter or third-party Python libs.

Usage:
  python tools/verify_package.py
  python tools/verify_package.py --require-mapping  # for field-ready builds
"""
import argparse
import hashlib
import json
import pathlib
import re
import struct
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODEL = ROOT / 'assets' / 'model.tflite'
LABELS = ROOT / 'assets' / 'labels.txt'
AUTHOR_MAPPING = ROOT / 'CLASS_MAPPING_VERIFIED.json'
EXPECTED_ORDER = ['Duro', 'Mole', 'RioZona', 'Riado', 'Rio']


def inspect_model(path):
    data = path.read_bytes()
    if data[4:8] != b'TFL3':
        raise ValueError('Invalid TFL3 FlatBuffer identifier')

    def u32(at):
        return struct.unpack_from('<I', data, at)[0]
    def i32(at):
        return struct.unpack_from('<i', data, at)[0]
    def u16(at):
        return struct.unpack_from('<H', data, at)[0]
    def field(table, index):
        vtable = table - i32(table)
        item = 4 + 2 * index
        if item >= u16(vtable):
            return None
        offset = u16(vtable + item)
        return table + offset if offset else None
    def indirect(at):
        return at + u32(at)
    def vector(loc):
        start = indirect(loc)
        return [start + 4 + i * 4 for i in range(u32(start))]
    def tables(loc):
        return [indirect(item) for item in vector(loc)]
    def integers(loc):
        return [i32(item) for item in vector(loc)]

    model = u32(0)
    graphs = tables(field(model, 2))
    if len(graphs) != 1:
        raise ValueError('Expected exactly one TFLite subgraph')
    graph = graphs[0]
    tensors = tables(field(graph, 0))
    inputs = integers(field(graph, 1))
    outputs = integers(field(graph, 2))
    if len(inputs) != 1 or len(outputs) != 1:
        raise ValueError('Expected exactly one model input and output')

    def tensor_info(index):
        tensor = tensors[index]
        shape = integers(field(tensor, 0))
        type_field = field(tensor, 1)
        type_enum = data[type_field] if type_field is not None else 0
        return {'shape': shape, 'type': type_enum}

    input_info = tensor_info(inputs[0])
    output_info = tensor_info(outputs[0])
    with zipfile.ZipFile(path) as archive:
        metadata = json.loads(archive.read('metadata.json').decode('utf-8'))
    operator_codes = tables(field(model, 1))
    operators = tables(field(graph, 3))
    last = operators[-1]
    opcode = u32(field(last, 0)) if field(last, 0) is not None else 0
    code = operator_codes[opcode]
    builtin_loc = field(code, 3)
    built_in = i32(builtin_loc) if builtin_loc is not None else (
        data[field(code, 0)] if field(code, 0) is not None else 0)
    return input_info, output_info, metadata, built_in


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--require-mapping', action='store_true')
    args = parser.parse_args()
    input_info, output_info, metadata, last_op = inspect_model(MODEL)
    labels = [line.strip() for line in LABELS.read_text(encoding='utf-8').splitlines()
              if line.strip()]
    digest = hashlib.sha256(MODEL.read_bytes()).hexdigest()

    print('Model:', metadata['description'])
    print('SHA-256:', digest)
    print('Input:', input_info, 'output:', output_info)
    print('Last builtin TFLite operator:', last_op, '(25=SOFTMAX)')
    print('Labels:', labels)
    print('Model embedded numeric names:', metadata['names'])

    if not AUTHOR_MAPPING.is_file():
        raise ValueError('Missing CLASS_MAPPING_VERIFIED.json')
    named = json.loads(AUTHOR_MAPPING.read_text(encoding='utf-8'))
    expected = [named.get(str(i)) for i in range(5)]
    if expected != EXPECTED_ORDER:
        raise ValueError('Author-provided mapping differs from this verified build')
    if labels != expected:
        raise ValueError('Model label asset does not match author-provided indices')

    if input_info != {'shape': [1, 3, 256, 256], 'type': 0}:
        raise ValueError('Model input is NOT expected Float32 NCHW [1,3,256,256]')
    if output_info != {'shape': [1, 5], 'type': 0}:
        raise ValueError('Model output is NOT Float32 [1,5]')
    if 'YOLO11m-cls' not in metadata.get('description', ''):
        raise ValueError('Wrong model architecture (not YOLO11m-cls)')
    if last_op != 25:
        raise ValueError('Output does not end in SOFTMAX, code must change')
    if len(labels) != 5 or len(set(labels)) != 5:
        raise ValueError('labels.txt must have 5 unique nonempty lines')
    if re.search(r'(confirmar|unverified|unknown|classe\s*[0-9])', '\n'.join(labels), re.I):
        print('WARNING: semantic class mapping has NOT been verified.')
        if args.require_mapping:
            raise ValueError('Cannot release field-ready APK without verified labels')
    if args.require_mapping:
        normalised = {label.casefold().replace(' ', '').replace('-', '')
                      for label in labels}
        aliases = {'soft': 'mole', 'hard': 'duro'}
        normalised = {aliases.get(label, label) for label in normalised}
        if normalised != {'mole', 'duro', 'riado', 'rio', 'riozona'}:
            raise ValueError('Field build needs five semantic coffee-quality labels')
    print('PASS: model/tensor structure and labels count are consistent.')
    if args.require_mapping:
        print('NOTE: check semantic label ORDER against actual training class indices.')


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        print('FAIL:', exc, file=sys.stderr)
        sys.exit(1)
