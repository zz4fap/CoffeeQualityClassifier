# Coffee Quality Classifier

CoffeeClass is an Android research app for classifying coffee beans from camera images. Version **2.0.6 (build 209)** includes Baseline and optional Enhanced inference, per-camera calibration profiles, quality diagnostics, JSON history export, and native Android Camera2 acquisition telemetry.

The app uses the YOLO11m TensorFlow Lite model included in [`assets/model.tflite`](assets/model.tflite). The model and class mapping are unchanged from v2.0.1. See [`TESTING_STATUS.txt`](TESTING_STATUS.txt) for the recorded validation status and remaining device checks.

## Download the APK

To download the published release, open this repository's **Releases** page, select the v2.0.6 release, and download **`CoffeeClass-v2.0.6.apk`** from its Assets section. If no release is listed yet, the APK is also stored at [`artifacts/CoffeeClass-v2.0.6.apk`](artifacts/CoffeeClass-v2.0.6.apk) and is tracked with Git LFS. Download it from the file page or clone the repository after installing Git LFS:

```bash
git lfs install
git clone <repository-url>
```

Verify the downloaded APK against [`artifacts/SHA256SUMS.txt`](artifacts/SHA256SUMS.txt). To install it, transfer the APK to an Android device and open it; Android may ask you to allow installation from that source. The APK is signed with a local debug key.

## Build from source

Requirements:

- Flutter 3.35.7 (Dart `^3.9.2`)
- Java 17
- Android SDK
- Python 3

From the repository root, run:

```bash
bash build_apk.sh
```

On Windows, run `build_apk.ps1`. The script verifies the model and source mapping, runs Python and Flutter checks, and builds the release APK at `build/app/outputs/flutter-apk/app-release.apk`. The GitHub Actions workflow at [`.github/workflows/build_apk.yml`](.github/workflows/build_apk.yml) runs the Android build with Flutter 3.35.7 and Java 17. See [`REPRODUCIBILITY.md`](REPRODUCIBILITY.md) for setup details. Rebuilt APK files may differ byte-for-byte because of build and signing metadata.

## Main features

### Camera acquisition

On Android, native Camera2 manages the preview and still-image capture in one camera session. The app records AF/AE states and sensor timestamps when the device provides them. It waits for readiness before capture and records timeout fallback states instead of treating a delay or a lock request as confirmed focus or exposure convergence. A timed-out, missing, or interrupted capture causes the session to reopen before the triplet is retried.

The app enforces a minimum 2-second interval between capture requests. Image-quality diagnostics are computed from the oriented source image before the final 256 × 256 classifier resize. Logged metrics include luminance, clipping, saturation clipping, and Laplacian variance.

### Three-photo aggregation

After a successful capture, choose an aggregation method from the menu above the result cards. The selected method applies to the same three photos across the displayed profiles:

| Method | Selection rule |
|---|---|
| Mean probabilities (default) | Average each class probability across all three photos. |
| Majority vote | Choose the class receiving two or three per-photo top-class votes. If all three votes differ, fall back to mean probabilities. |
| Quality-weighted | Use every probability vector and reduce the initial weight of photos with heuristic quality warnings by half. |
| Maximum individual score (legacy) | Use the highest single-photo score. |
| Entropy-weighted (uncalibrated) | Give more weight to concentrated predictions and reduce weights for photos with heuristic warnings. |

The JSON history stores the available aggregation results. The evaluator supports `--fusion majorityVote` and `--fusion qualityWeighted`; older log entries that cannot support a requested method are reported as skipped. Camera calibration continues to use mean probabilities.

### Baseline and Enhanced profiles

Enhanced inference is off by default. After classifying a triplet with Baseline, enable Enhanced to process those same photos without recapturing or rerunning Baseline. You can also enable it before capture. The latest successful triplet can be compared later in the current app session until another capture starts or the app process ends. The exported JSON updates the original acquisition with the paired results.

### Camera calibration

Calibration sessions are kept separately by calibration type, camera, and model. Approved calibration profiles are stored locally on the device and remain off until the operator enables them.

- **Luminance:** tests correction strengths 0, 0.25, 0.5, 0.75, and 1. Per-photo gain is limited to 0.88–1.12. Validation uses independent physical coffee lots.
- **White balance:** estimates three channel gains from the four inner gray patches of a ColorChecker Classic.
- **Color correction:** fits a regularized 3 × 3 RGB matrix from all 24 ColorChecker patches in linear RGB. The reference Lab D50 values are adapted to D65 and converted to sRGB.

ColorChecker calibration uses the same camera and capture path as the coffee images. The user records the chart edition and lighting description, then validates the profile against Baseline and Enhanced on the same photo triplets. A change in lighting requires a new measurement and validation. See the in-app calibration instructions and [`ON_DEVICE_VALIDATION_PLAN.md`](ON_DEVICE_VALIDATION_PLAN.md).

Calibration approval requires improved macro F1, no decrease in accuracy or class recall against each reference, and a one-sided exact paired McNemar test with *p* ≤ 0.025 against each reference. Five physical lots per class per phase is only an operational minimum; inconclusive profiles remain unavailable. Calibration captures are not added to the classification history.

### Quality policy and evaluation

The initial thresholds in [`assets/quality_policy.json`](assets/quality_policy.json) are **not independently validated**. They can warn about gross exposure, clipping, or blur; they must not be presented as validated coffee-quality gates. Calibration tools require observer quality labels and separate physical lots for calibration and validation. See [`evaluation/quality_calibration_example.csv`](evaluation/quality_calibration_example.csv) and [`ACQUISITION_VALIDATION_PLAN.md`](ACQUISITION_VALIDATION_PLAN.md).

The primary model input is Float32 NCHW `[1, 3, 256, 256]`; output is a five-class softmax. Class indices are `0=Duro`, `1=Mole`, `2=RioZona`, `3=Riado`, `4=Rio`. For primary paired evaluation, average all five probabilities uniformly across the three accepted photos. Use [`evaluation/evaluate_phone_logs.py`](evaluation/evaluate_phone_logs.py) with independent `sample_id,label` truth data and device JSON exports.

## Research and device validation notes

- Physical-device Camera2 behavior still needs validation, including permissions, stream combinations, autofocus/flash capabilities, sensor timestamp availability, vendor metadata, and lifecycle transitions. Emulator validation does not replace testing on target phones.
- The quality thresholds are unvalidated unless independently calibrated and validated with labeled images.
- Enhanced preprocessing is experimental; no model retraining or MixStyle/CORAL domain adaptation has been performed.
- Capture failures should be recorded and reported as coverage outcomes, not silently counted as correct classifications.
- Raw photographs remain in the app sandbox for the current session and are cleared on a new acquisition or app disposal. The JSON history stores measurements and predictions, not image pixels.

For a study, keep independent coffee lots disjoint between calibration and held-out evaluation, use the same lots across phones for paired comparisons, record failed triplets and device-level acceptance rates, and report accuracy alongside coverage. See [`ON_DEVICE_VALIDATION_PLAN.md`](ON_DEVICE_VALIDATION_PLAN.md), [`TESTING_STATUS.txt`](TESTING_STATUS.txt), and [`Guia-de-Testes-CoffeeClass-v2.0.6.pdf`](artifacts/Guia-de-Testes-CoffeeClass-v2.0.6.pdf).

## Export history

In the app, tap **Save JSON history** and choose a destination in the Android file picker. The export contains the complete history, including archived captures restored at startup. Cancelling the picker leaves the history available in the app.

## References

- [X-Rite ColorChecker reference data](https://doi.org/10.5281/zenodo.3245895)
- [Nixon et al., mobile-camera color calibration methodology](https://doi.org/10.1371/journal.pone.0230561)
- [Android Camera2 `CaptureResult`](https://developer.android.com/reference/android/hardware/camera2/CaptureResult)
- [Flutter Android deployment](https://docs.flutter.dev/deployment/android)
