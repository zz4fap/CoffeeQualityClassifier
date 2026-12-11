import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('cal', Path(__file__).with_name('calibrate_quality_policy.py'))
cal = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cal)


class CalibrationTests(unittest.TestCase):
    def test_quantile_boundaries(self):
        self.assertEqual(cal.quantile([1, 2, 3], 0), 1)
        self.assertEqual(cal.quantile([1, 2, 3], 1), 3)
        self.assertEqual(cal.quantile([1, 2, 3], 0.5), 2)

    def test_separate_calibration_and_validation(self):
        # SYNTHETIC QA labels; not device data and not sufficient to claim accuracy.
        data = []
        for split, n in [('calibration', 120), ('validation', 90)]:
            for index in range(n):
                good = (index % 3 != 0)
                data.append({
                    'sample_id': f'{split}_{index}',
                    'split': split,
                    'device_id': 'simulated_A' if index % 2 else 'simulated_B',
                    'quality_ok': int(good),
                    'mean_y': 120.0 if good else 10.0,
                    'dark_fraction': 0.01 if good else 0.85,
                    'bright_fraction': 0.01 if good else 0.00,
                    'channel_clip_fraction': 0.02 if good else 0.95,
                    'saturation_clip_fraction': 0.00,
                    'laplacian_variance': 200.0 if good else 1.0,
                })
        result = cal.calibrate(data)
        self.assertTrue(result['validated'])
        self.assertEqual(result['validation']['independent_sample_count'], 90)
        self.assertEqual(result['validation']['label_kind'], 'image_quality_only_not_coffee_class')


if __name__ == '__main__':
    unittest.main()
