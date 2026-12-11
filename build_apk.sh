#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
python3 tools/verify_package.py --require-mapping
python3 tools/audit_v206_source.py
python3 -m unittest discover -s tools -p 'test_*.py'
python3 -m unittest discover -s evaluation -p 'test_*.py'
flutter pub get
flutter analyze
flutter test
flutter build apk --release --build-name=2.0.6 --build-number=209
python3 tools/verify_apk.py build/app/outputs/flutter-apk/app-release.apk
printf '%s\n' 'APK: build/app/outputs/flutter-apk/app-release.apk'
