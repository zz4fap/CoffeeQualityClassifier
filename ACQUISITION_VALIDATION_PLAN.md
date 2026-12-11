# v2.0.1 lab acceptance and publication evidence checklist

This is an execution protocol for the first author/Android developer, not a claim of already completed experiments.

## Source/build acceptance

1. Run `python tools/verify_package.py --require-mapping` and `python tools/audit_v201_source.py`.
2. On a machine with the official Flutter/Android SDK, run `flutter pub get`, `flutter analyze`, `flutter test`.
3. Run `build_variants.ps1` or `build_variants.sh`. Confirm APKs exist. Run `tools/verify_apk.py` on both built APKs.
4. Inspect Android Logcat for camera access errors; check permissions on Android 11, Android 14, Android 15. Ensure Camera2 preview actually displays and captures three pictures.
5. For a known image of each class verify the UI label against the checkpoint order `Duro,Mole,RioZona,Riado,Rio`.

## Camera2 telemetry verification

1. Verify rear `camera_id`/`device_name`/`hardware_level`/`preview_width`/`capture_width` in JSON.
2. On a well-lit, stable scene: expect `readiness_source=camera2_capture_result`, `af_ae_converged=true` only if AF and AE were reported stable. On legacy/fixed-focus hardware, confirm honest fallback or `af_supported=false`.
3. Cover the camera, change illumination, and move a specimen to force new AF/AE states; distinguish genuinely converged from timeout fallback. Lock *requested* and lock *reported* are separate fields.
4. Verify minimum **2000 ms** between consecutive capture requests and compare two actual `sensor_timestamp_ns` values. Any exposure gap below 1800 ms must abort the triplet with an explicit logged failure.
5. Inspect images for proper EXIF orientation and color channels; no in-camera JPEG/ISP guarantees are claimed without measurements.

## Quality control

1. Confirm full-resolution source `source_width,source_height` differs from `metric_width,metric_height` (up to 768 wide) and input tensor remains 256x256.
2. Check under/over-exposed, severely blurred, and clipped test images generate separate warnings.
3. With `validated=false`, strict gate must be unavailable in UI; default 0 retakes records warnings without excluding samples.
4. With retries 1/2, verify every attempt, rejection reason, accepted-with-warning status, and retry count appear in JSON.
5. Build a separate quality-calibration/validation dataset, run `tools/calibrate_quality_policy.py`, evaluate false rejections and sensitivity on withheld samples by device. Do not set `validated=true` manually.
6. When a validated gate is activated, verify failure after exhausting retries, no fusion from 1/2 pictures, clear on-screen instructions.

## Scientific field experiment

- Use same coffee lots / independent sensory labels across devices; don't measure camera domain differences using unrelated batches.
- Keep retakes OFF for baseline and paired v2.0 vs v2.0.1 study; report `valid_triplet` coverage and quality warnings.
- Report per-device overall and per-class accuracy, macro-F1, calibration, confidence intervals, failed-capture rate, time/readiness/fallback distributions.
- For any retake/calibrated gate, additionally report **coverage vs. accepted-sample accuracy**; do not compare conditioned accuracy against unconditional without coverage.
- Use a paired statistical test on repeated lots; consider clustered resampling by coffee lot if multiple images per lot.
- Audit camera2 source/phone logs after first device test and document any vendor-specific adjustments.
