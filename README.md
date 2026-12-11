# CoffeeClass v2.0.6

Android APK with optional Enhanced inference and per-camera profiles for luminance, white balance, and ColorChecker color correction. The Camera2 acquisition, YOLO11m model, history and JSON export are inherited from v2.0.1. See [TESTING_STATUS.txt](TESTING_STATUS.txt) for validation.

## Captura no Android

A versão 2.0.6 associa o prazo de oito segundos a cada foto do Camera2.
O prazo termina ao concluir ou cancelar aquela captura. O app confere a
correspondência entre JPEG e metadados pelo timestamp do sensor quando
disponível. O diagnóstico registra separadamente a chegada de cada parte.
Se a captura expirar, perder o JPEG ou for interrompida pelo Camera2, o app
reabre a sessão para a próxima tentativa. A sequência interrompida deve ser
repetida com o mesmo lote.

O teste nativo de regressão pode ser executado com
`./gradlew :app:testReleaseUnitTest` na pasta `android`.

## Agregação das três fotos

Depois de uma captura bem-sucedida, selecione **Método de agregação das 3
fotos** no menu acima dos cartões. A mudança é imediata e usa as mesmas fotos
em todos os perfis exibidos.

| Método | Como a classe é escolhida |
|---|---|
| Média de probabilidades (padrão) | Faz a média dos escores de cada classe nas três fotos. |
| Votação por maioria | Cada foto vota em sua classe mais provável. Dois ou três votos elegem a classe. Com três votos diferentes, vale a média das probabilidades. O escore exibido é a probabilidade média da classe escolhida. |
| Peso pela qualidade da foto | Usa todos os escores. Fotos com alertas heurísticos recebem metade do peso inicial antes de normalizar os pesos. |
| Maior score individual (histórico) | Usa o maior escore registrado em uma única foto. |
| Peso por entropia (não calibrado) | Favorece previsões mais concentradas e reduz o peso de fotos com alertas heurísticos. |

O histórico JSON salva os cinco resultados de agregação por perfil disponível.
O avaliador aceita `--fusion majorityVote` e `--fusion qualityWeighted`.
Ao escolher esses métodos, o avaliador informa quantos registros antigos foram
ignorados. A calibração da câmera continua baseada na média de probabilidades.

## Compare profiles in one app

Enhanced starts off. Enter the lot ID and tap **Classificar 3 fotos** to run
Baseline alone. Tap **Ativar Enhanced** after a successful capture to run
Enhanced on those same three photographs, reusing the Baseline input and
without recapturing or running Baseline again. Turning the switch off hides
the comparison; turning it back on displays the saved result for that triplet.
You can also turn it on before taking a new triplet.

A delayed comparison is available for the latest successful triplet in the
current app session, until another capture starts or the app process ends.
The JSON keeps the processed results and updates the original acquisition.
The evaluator reports Baseline only, paired acquisition and delayed Enhanced
separately. The original nearest resize and diagnostic brightness measurement
are preserved.

## Calibração da câmera

Abra **Calibrar câmera** e selecione **Tipo de calibração**. O app mantém uma
sessão por tipo, câmera e modelo de classificação. Os registros de luminosidade
da v2.0.4 são carregados ao atualizar o APK.

### Luminosidade

1. Ative **Calibrar câmera**. Informe um ID único para o lote físico e a classe
   confirmada previamente (Duro, Mole, RioZona, Riado ou Rio). Toque em
   **Registrar lote (3 fotos)** uma vez. A coleta não mostra as predições.
2. Repita com pelo menos cinco lotes físicos distintos por classe. Pressione
   **Congelar ajuste e iniciar validação**. Separe os conjuntos de lotes antes
   de começar e mantenha o mesmo protocolo de captura.
3. Registre pelo menos cinco **novos** lotes por classe para validação. Um
   mesmo lote não pode entrar nos dois conjuntos, mesmo quando fotografado
   novamente. Conclua a validação uma vez, com o conjunto planejado completo.
4. Se o perfil for aprovado, saia da calibração e ative **Usar perfil calibrado**.
   O ajuste aparece junto do Baseline a partir da próxima trinca. O Enhanced
   continua disponível para comparar na mesma trinca, inclusive após a captura.

O ajuste testa as intensidades 0, 0,25, 0,5, 0,75 e 1 da correção de luminância
existente. 0 reaproveita Baseline e 0,5 corresponde ao Enhanced. O ganho de
cada foto é limitado a 0,88–1,12. A seleção minimiza a média da perda
logarítmica da classe conhecida, com peso igual por classe e fusão uniforme
por lote. O modelo usa o mesmo redimensionamento nearest e as medidas de
luminância continuam sendo feitas antes do resize de entrada do modelo.

Para liberar o ajuste, o F1 macro deve subir, a acurácia não pode cair e
nenhuma classe pode perder recall em relação a cada referência. O teste
pareado unilateral exato de McNemar exige p ≤ 0,025 contra cada referência.
Cinco lotes por classe por fase são um mínimo operacional. Um resultado
inconclusivo deixa o perfil indisponível. O relatório mostra F1 macro, acurácia
e recall por classe. Ao repetir o estudo, use um novo conjunto independente
para validação.

O histórico de calibração é local à instalação e separado por câmera, hash do
modelo e revisão do protocolo. O perfil aprovado fica disponível após
reiniciar o app, com uso desligado até o operador ativá-lo. O JSON das capturas
com perfil inclui sua identidade, intensidade e métricas de validação.
Use `--comparison calibrated` no avaliador para compará-lo com o Baseline.
A coleta rotulada não entra no histórico de classificação.

### Balanço de branco e cores com ColorChecker

1. Selecione o tipo desejado. Coloque o painel **ColorChecker Classic de 24
   quadrados** sob a luz usada para os grãos. Alinhe a fileira cinza embaixo, com
   o branco à esquerda, e deixe o cartão bem visível sem sombras ou reflexos.
2. Toque em **Fotografar ColorChecker** para usar a mesma câmera e o mesmo modo
   de captura do CoffeeClass. **Abrir foto do ColorChecker** permite usar uma
   imagem já feita com essa câmera e iluminação.
3. Escolha a edição do painel **antes de novembro de 2014** ou **de novembro de
   2014 em diante**, informe um nome para a iluminação e toque no centro dos
   quatro quadrados dos cantos, em ordem horária a partir do canto superior
   esquerdo. Toque em **Medir e congelar ajuste**.
4. Colete pelo menos cinco lotes físicos por classe (25 no total) com classes
   confirmadas por prova de xícara. Use a iluminação do cartão. O painel pode
   ficar fora da foto dos grãos. Toque em **Concluir validação** para comparar
   o perfil com Baseline e Enhanced sobre as mesmas trincas. Os critérios de
   aprovação são os mesmos da luminosidade.
5. Saia de **Calibrar câmera**, selecione **Tipo de perfil calibrado** e ative
   **Usar perfil calibrado** quando o perfil estiver aprovado. Confira o nome
   da iluminação exibido pelo app. A opção **Reiniciar calibração** remove
   o ajuste e a coleta do tipo selecionado.

O **Balanço de branco** calcula três ganhos a partir dos quatro cinzas internos,
preservando aproximadamente a luminosidade dos neutros. **Cores com
ColorChecker** usa os 24 quadrados para ajustar uma matriz RGB 3×3 regularizada
em RGB linear. A referência Lab D50 é adaptada para D65 e convertida para sRGB.
A correção é aplicada às imagens JPEG no pré-processamento do CoffeeClass.
O erro RGB do cartão é registrado como diagnóstico. A liberação depende da
validação de classificação dos lotes, por tipo e por câmera. Há um ajuste ativo
por tipo e câmera, identificado pela iluminação informada. Mudanças na luz
exigem medir e validar um novo ajuste.

O JSON exportado registra, para cada captura com perfil, o tipo, a edição do
cartão, a descrição da luz e a matriz aplicável. Consulte
[os dados de referência X-Rite](https://doi.org/10.5281/zenodo.3245895) e a
[descrição metodológica de Nixon et al.](https://doi.org/10.1371/journal.pone.0230561)
para o contexto de calibração de cor com celulares.

## What changed from v2.0.0

| Revision objective | Implementation | Remaining validation |
|---|---|---|
| Real AF/AE convergence | Native Android Camera2 `CoffeeCamera2.kt` owns preview and still-JPEG session and reads `CONTROL_AF_STATE` / `CONTROL_AE_STATE` from `TotalCaptureResult`. Two consecutive ready preview results are required before capture. Focus/AE metering region centered on the sensor. After a 2700-ms timeout it records `fallback_used=true` with the actual states and attempts AE lock. | Check device-specific Camera2 state handling, permission and lifecycle on all phones. Some low-end phones can return `UNAVAILABLE` metadata. |
| 1.8–2.0-s minimum inter-capture interval, exposure timestamps | The app waits at least **2000 ms between capture requests** using a monotonic `Stopwatch`, including retakes. Each Android still image includes `CaptureResult.SENSOR_TIMESTAMP` (actual sensor exposure start) and `SENSOR_EXPOSURE_TIME`. If consecutive sensor timestamps differ by under 1800 ms, the triplet fails explicitly. | Confirm the field logs show physically valid intervals, using sensor timestamps from the SAME camera session. Do not subtract sensor timestamps from `DateTime` without verifying the timestamp source. |
| Image quality before classifier resizing | Diagnostics run on an aspect-preserving image up to **768 pixels wide** created from the oriented original capture, **before** final 256x256 model input. Metrics include mean luminance, shadow/highlight clipping, RGB-channel clipping, saturated-color clipping, and Laplacian variance. Source and diagnostic resolutions are logged. | Image-content-dependent sharpness thresholds need expert annotations and independent validation. |
| Calibrated thresholds and retakes | `assets/quality_policy.json` holds explicit thresholds and calibration provenance. `tools/calibrate_quality_policy.py` fits on quality-annotated **calibration** images, evaluates an independent **validation** split, and enables strict quality rejection only if its validation criteria pass. UI offers 0/1/2 retakes, default **0** for unbiased primary A/B data. With unvalidated default thresholds, warnings can trigger optional retakes but **strict rejection is disabled**. Failed intervals and validated strict gate exhaustion abort the triplet with an explicit reason. | **No independently validated thresholds have been supplied**. The supplied JSON is deliberately `validated=false`. The code does not imply it is calibrated. |
| Expanded per-attempt JSON | Logs device manufacturer/model, API, camera ID, hardware level, requested JPEG/preview dimensions, fixed-focus and AE-lock capabilities, AF/AE states, timeout/convergence status, camera center-region metering, source JPEG resolution, UTC request/completion timestamps, sensor exposure timestamps/time, ISO, actual inter-request/sensor intervals, per-image quality, attempt count, rejections/retakes, errors, all five probabilities for both preprocessing profiles, fusion outputs, and model hash. | Device identity, timestamp availability, and vendor-specific metadata need on-device verification. |

**Algorithm unchanged:** model SHA-256 `734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b`. Input Float32 `[1,3,256,256]` NCHW and output Float32 `[1,5]` softmax; classes `0=Duro`, `1=Mole`, `2=RioZona`, `3=Riado`, `4=Rio`. The primary experiment uses uniform fusion of **all five** probabilities across three accepted photographs. Both v2.0 baseline/enhanced preprocessing are preserved for **paired evaluation on the same images**.

## Android architecture

`android/app/src/main/kotlin/com/example/coffe_class/CoffeeCamera2.kt` owns **one Camera2 device** with `TextureView` preview and JPEG `ImageReader`. It requests a capped JPEG size (highest available at or below approximately 6 megapixels, with a smaller-size fallback) to reduce memory pressure on Android 11/2 GB devices. It records actual `TotalCaptureResult` states and photo timestamps from the **same** session; it does *not* infer AF/AE state from a delay, nor open a conflicting second camera. `MainActivity.kt` registers an `AndroidView` factory and a `MethodChannel` (`coffee/camera2`). The Dart bridge is `lib/services/native_camera2.dart`. A fixed focus camera may have AF not applicable; JSON includes `af_supported=false`. Successful AF or AE lock requests are **not** equated with confirmed lock, and fallback readiness is not labeled convergence.

On non-Android platforms, the old Flutter camera plugin is retained as a fallback, and the JSON marks Camera2 convergence metadata **unavailable**. Android is the target platform. See TESTING_STATUS.txt for emulator results; physical devices still need testing.

The Android source uses Android `Camera2` directly rather than an external plugin that would need CameraX interop code. This is a nontrivial native change and MUST pass a full Gradle/Flutter build and all three physical devices before journal results are collected.

## Experimental quality policy

`assets/quality_policy.json` contains *UNVALIDATED initial thresholds*. They can warn about gross exposure/clipping/blur only. They are not validated for coffee quality or real-world Android sensors. **Never describe these as validated in the article.** To calibrate, collect per-image quality labels (acceptable/unacceptable) from an observer, separate physical sample IDs into calibration and validation splits, and execute:

```bash
python tools/calibrate_quality_policy.py --csv your_quality_ratings.csv --out calibrated_policy.json
```

Required CSV header (see `evaluation/quality_calibration_example.csv`):

```text
sample_id,device_id,split,quality_ok,mean_y,dark_fraction,bright_fraction,channel_clip_fraction,saturation_clip_fraction,laplacian_variance
```

Use **quality annotations**, not model class errors, to fit image-quality thresholds. Keep the independent journal evaluation photographs out of calibration. Review validation metrics; only use the generated file as `assets/quality_policy.json` (then rebuild APK) if its `validated` field is `true` and device-level false rejection rates are acceptable. Otherwise retain observation mode and report the uncertainty.

## Build locally / GitHub Actions

Use Flutter 3.35.7 (Dart `^3.9.2`), Android SDK and Java 17. From the project root,
run `bash build_apk.sh` (Linux/macOS) or `.\build_apk.ps1` (Windows). See [REPRODUCIBILITY.md](REPRODUCIBILITY.md) for the pinned toolchain and Git LFS setup.
The single research APK is `build/app/outputs/flutter-apk/app-release.apk`,
version 2.0.6, build 209. It is signed with the local debug key. See
[TESTING_STATUS.txt](TESTING_STATUS.txt) for validation performed.

## Export the history on Android

Tap **Salvar histórico JSON** and select a destination in the Android file picker.
The app copies the complete JSON to the selected file, including archived captures
that were restored on startup. Cancelling leaves the history available in the app.

The evaluator reports separate sections for each software version, log schema and
acquisition policy (including quality thresholds, strict rejection and retakes).
The same lot and device may appear under different protocols. Unversioned legacy
records are reported separately.

## Journal protocol (Android 11, 14, 15)

1. Reuse the **same independent coffee lots** with stable `sample_id` across phones and collect exactly three accepted photographs per sample; do not confuse images with independent lots.
2. Use **0 retakes**, strict gate OFF, and **uniform** full-probability fusion for the primary paired accuracy comparison. Record readiness/fallback/quality distributions without excluding failures silently.
3. Record all failed triplets and the per-device acceptance rate. Report full-triplet coverage as a separate endpoint from classification accuracy.
4. Run `evaluation/evaluate_phone_logs.py` with independent `sample_id,label` truth and device JSON exports. Do not combine calibration images and held-out evaluation images.
5. Repeat separately with calibrated quality gating/retakes and evaluate accuracy **conditional on acceptance**, coverage/rejection rate, macro-F1, 95% paired confidence intervals and per-device results. Do not use increased softmax scores as a surrogate for accuracy.
6. Separately evaluate v2.0 vs v2.0.1 with exactly paired samples to isolate acquisition reliability changes from preprocessing; no new learned domain adaptation is present.

Official platform documentation:
- https://developer.android.com/reference/android/hardware/camera2/CaptureResult
- https://developer.android.com/reference/android/hardware/camera2/CameraCaptureSession.CaptureCallback
- https://docs.flutter.dev/deployment/android

## Known limits and risk controls

- Native Camera2 still needs validation on physical target devices. Potential failures include permission prompts, legacy Camera2 capabilities, stream combinations, autofocus/flash support, sensor timestamp availability, vendor JPEG metadata, and lifecycle transitions. Capture failures are recorded, not counted as correct classifications.
- Color is itself a coffee-quality feature; enhanced preprocessing remains conservative and experimental, not validated domain adaptation. No retraining or MixStyle/CORAL has been performed.
- A quality threshold is not scientifically validated merely because it is specified in source code. Independent annotations are required.
- Raw photographs stay in the app's sandbox for the current session and are cleared on new acquisition or app disposal; the JSON log stores metrics/predictions, not image pixels. Check institutional image and research-data governance before field deployment.
