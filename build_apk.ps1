# Build the single APK with the in-app Enhanced switch.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
python .\tools\verify_package.py --require-mapping
if ($LASTEXITCODE -ne 0) { throw 'Invalid model/model mapping' }
python .\tools\audit_v206_source.py
if ($LASTEXITCODE -ne 0) { throw 'v2.0.6 source audit failed' }
python -m unittest discover -s tools -p test_*.py
if ($LASTEXITCODE -ne 0) { throw 'Quality-calibrator tests failed' }
python -m unittest discover -s evaluation -p test_*.py
if ($LASTEXITCODE -ne 0) { throw 'Evaluator tests failed' }
flutter pub get
if ($LASTEXITCODE -ne 0) { throw 'Dependency resolution failed' }
flutter analyze
if ($LASTEXITCODE -ne 0) { throw 'Flutter analysis failed' }
flutter test
if ($LASTEXITCODE -ne 0) { throw 'Flutter tests failed' }
flutter build apk --release --build-name=2.0.6 --build-number=209
if ($LASTEXITCODE -ne 0) { throw 'Compilation failed' }
python .\tools\verify_apk.py .\build\app\outputs\flutter-apk\app-release.apk
if ($LASTEXITCODE -ne 0) { throw 'APK validation failed' }
Write-Host 'APK created: build\app\outputs\flutter-apk\app-release.apk'
