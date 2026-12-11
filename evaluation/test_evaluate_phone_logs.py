"""Run: python -m unittest discover -s evaluation -p 'test_*.py'"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from evaluate_phone_logs import exact_mcnemar

SHA = '734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b'


def event(device_id, sample='lote-a', complete=True):
    result = {
        'sample_id': sample,
        'camera': {'camera_id': '0', 'device_name': 'Camera 0'},
        'model_sha256': SHA,
        'captured_frame_count': 3 if complete else 1,
        'valid_triplet': complete,
        'failure_reason': None if complete else 'quality_gate_failed',
        'discarded_frames': 1 if not complete else 0,
        'fusion': {
            'baseline': {'uniform': {'label': 'Duro'}},
            'enhanced': {'uniform': {'label': 'Mole'}},
        } if complete else None,
    }
    if device_id is not None:
        result['device_id'] = device_id
    return result


class EvaluatorTests(unittest.TestCase):
    def run_evaluator(self, contents, *options):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            ground = base / 'truth.csv'
            ground.write_text('sample_id,label\nlote-a,Duro\n', encoding='utf-8')
            paths = []
            for index, entry in enumerate(contents):
                path = base / f'device-{index}.json'
                events = entry if isinstance(entry, list) else [entry]
                path.write_text(json.dumps(events), encoding='utf-8')
                paths.append(path)
            return subprocess.run(
                [sys.executable, str(Path(__file__).with_name('evaluate_phone_logs.py')),
                 '--truth', str(ground), '--logs', *map(str, paths), *options],
                capture_output=True, text=True,
            )

    def test_same_camera_name_same_sample_two_distinct_devices(self):
        completed = self.run_evaluator([event('phone-a'), event('phone-b')])
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertIn('phone-a | 1/1 |', completed.stdout)
        self.assertIn('phone-b | 1/1 |', completed.stdout)

    def test_legacy_logs_require_explicit_device_ids(self):
        missing = self.run_evaluator([event(None), event(None)])
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn('lacks device_id', missing.stderr)
        supplied = self.run_evaluator([event(None), event(None)],
                                      '--device-ids', 'phone-a', 'phone-b')
        self.assertEqual(supplied.returncode, 0, supplied.stderr)

    def test_same_device_same_sample_still_is_duplicate(self):
        result = self.run_evaluator([event('phone-a'), event('phone-a')])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Duplicate sample ID per device phone-a', result.stderr)

    def test_partial_acquisitions_excluded_and_counted_in_coverage(self):
        result = self.run_evaluator([event('phone-a'), event('phone-a', complete=False)])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('phone-a | 1/2 | 0.500', result.stdout)
        self.assertIn('1 failed/incomplete acquisitions', result.stdout)

    def test_migrated_file_keeps_versions_separate(self):
        old = {**event('phone-a'), 'version': '2.0.0'}
        new = {**event('phone-a'), 'version': '2.0.1', 'schema': 'coffee_acquisition_v201'}
        result = self.run_evaluator([[old, new]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Protocol: 2.0.0 /', result.stdout)
        self.assertIn('Protocol: 2.0.1 /', result.stdout)
        self.assertEqual(result.stdout.count('phone-a | 1/1 |'), 2)
        self.assertNotIn('phone-a | 2/2 |', result.stdout)

    def test_policy_controls_keep_failures_in_their_own_protocol(self):
        default = {**event('phone-a'), 'version': '2.0.1',
                   'max_retakes_per_frame': 0, 'strict_rejection_enabled': False}
        retake = {**default, 'max_retakes_per_frame': 1}
        strict_failure = {**event('phone-a', complete=False), 'version': '2.0.1',
                          'max_retakes_per_frame': 0, 'strict_rejection_enabled': True}
        result = self.run_evaluator([[default, retake, strict_failure]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('Protocol:'), 3)
        self.assertEqual(result.stdout.count('phone-a | 1/1 |'), 2)
        self.assertIn('phone-a | 0/1 | 0.000', result.stdout)
        self.assertIn('retakes=1', result.stdout)
        self.assertIn('strict=True', result.stdout)

    def test_different_quality_thresholds_split_same_version(self):
        first = {**event('phone-a'), 'version': '2.0.1',
                 'quality_policy': {'thresholds': {'min_mean_y': 45}}}
        second = {**first, 'quality_policy': {'thresholds': {'min_mean_y': 60}}}
        result = self.run_evaluator([[first, second]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('Protocol:'), 2)
        self.assertEqual(result.stdout.count('phone-a | 1/1 |'), 2)

    def test_baseline_only_is_valid_and_separate_from_paired_acquisition(self):
        baseline = {**event('phone-a'), 'version': '2.0.2',
                    'schema': 'coffee_acquisition_v202',
                    'preprocessing_profiles': ['baseline'],
                    'enhanced_execution': 'disabled'}
        baseline['fusion'].pop('enhanced')
        paired = {**event('phone-a'), 'version': '2.0.2',
                  'schema': 'coffee_acquisition_v202',
                  'preprocessing_profiles': ['baseline', 'enhanced'],
                  'enhanced_execution': 'after_capture'}
        during = {**paired, 'enhanced_execution': 'during_capture'}
        result = self.run_evaluator([[baseline, paired, during]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('Protocol:'), 3)
        self.assertEqual(result.stdout.count('phone-a | 1/1 |'), 3)
        self.assertIn('1.000 | 1.000 | n/a', result.stdout)
        self.assertIn('enhanced=after_capture', result.stdout)
        self.assertIn('enhanced=during_capture', result.stdout)

    def test_calibrated_profiles_are_compared_and_kept_separate(self):
        first = {**event('phone-a'), 'version': '2.0.3',
                 'preprocessing_profiles': ['baseline', 'enhanced', 'calibrated'],
                 'calibration_profile': {'id': 'profile-first', 'strength': 0.75}}
        first['fusion']['calibrated'] = {'uniform': {'label': 'Duro'}}
        second = {**first, 'calibration_profile': {'id': 'profile-second', 'strength': 1.0}}
        result = self.run_evaluator([[first, second]], '--comparison', 'calibrated')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('Protocol:'), 2)
        self.assertEqual(result.stdout.count('phone-a | 1/1 | 1.000 | 1.000 | 1.000'), 2)
        self.assertIn('calibrated acc', result.stdout)

    def test_new_fusion_methods_work_with_migrated_logs(self):
        old = {**event('phone-a'), 'version': '2.0.3'}
        new = {**event('phone-a'), 'version': '2.0.4'}
        for profile in new['fusion'].values():
            for method in ('majorityVote', 'qualityWeighted'):
                profile[method] = profile['uniform']
        for method in ('majorityVote', 'qualityWeighted'):
            with self.subTest(method=method):
                result = self.run_evaluator([[old, new]], '--fusion', method)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('Skipped 1 archived v2.0.3 acquisitions', result.stdout)
                self.assertIn('phone-a | 1/1 |', result.stdout)
                missing = self.run_evaluator([old], '--fusion', method)
                self.assertNotEqual(missing.returncode, 0)
                self.assertIn('No records available', missing.stderr)

    def test_large_mcnemar_does_not_overflow(self):
        self.assertEqual(exact_mcnemar([True] * 1024, [False] * 1024),
                         (1024, 0, 2 ** -1023))


if __name__ == '__main__':
    unittest.main()
