# CoffeeClass v2.0.1 - integracao das correcoes da v2.0

Data: 19 de novembro de 2026. Versao do app: `2.0.1+203` (baseline: build 203, enhanced: build 204).

## Fonte das correcoes

Foram inspecionados os arquivos fornecidos em `CoffeeClass_v2_0_corrigido_revisao_codigo.zip` e comparados com a versao 2.0.1 anterior. O ZIP corrigido se refere a v2.0 (Flutter CameraController), ao passo que a v2.0.1 usa Camera2 nativo (Kotlin). As modificacoes foram integradas seletivamente para nao perder a telemetria real AF/AE e os timestamps de exposicao.

## Problema 1 - compilacao TFLite

`lib/services/classifier_service.dart`: a API instalada `tflite_flutter 0.11.0` espera `TensorType.float32` (nao `TfLiteType.float32`). A comparacao de tipos foi substituida para tensor de entrada e saida. Adicionalmente, `QualityPolicy.toJson()` aceita valores nulos em seu mapa tipado para evitar erro de nulidade. `flutter analyze` ainda deve ser executado no SDK local: esta revisao nao foi compilada aqui.

## Problema 2 - perda de historico

`lib/services/experiment_log.dart` (novo na 2.0.1): le o JSON existente ao iniciar, grava novos eventos via arquivo temporario e rename atomico, mantem o `device_id` aleatorio por instalacao e preserva registros antigos. Mantem `coffee_class_v201_experiment.json` e migra a versao anterior `coffee_class_v2_experiment.json` na primeira abertura quando nao ha historico v201. Nao sobrescreve historico invalido: se o JSON estiver corrompido, exibe erro em vez de resetar silenciosamente. O botao de copia do historico funciona mesmo apos abrir o app, sem nova captura.

## Problema 3 - agrupamento de dispositivos

Cada evento registra `device_id` anonimo e estavel separado de `camera_id`/`camera.device_name`. `evaluation/evaluate_phone_logs.py` agrupa por ID, nao pelo nome da camera, oferece `--device-ids` para logs legados, rejeita duplicatas da mesma amostra no MESMO aparelho e preserva a exclusao dos eventos de trinca incompleta. Calcula cobertura de aquisicoes e nao infla a acuracia com capturas rejeitadas. A opcao `--device-ids` precisa de um ID por arquivo em `--logs` na mesma ordem.

## Problema 4 - interrupcao no segundo plano

`lib/services/acquisition_guard.dart` e `lib/main.dart`: a entrada nos estados inactive/hidden/paused/detached cancela a espera pela operacao de captura, invalida a prontidao da camera e solicita `release()` imediatamente, inclusive quando `_busy == true`. Operacoes tardias nao devem recuperar um resultado ja cancelado. JPEGs temporarios aceitos e retornados atrasados sao apagados. A captura interrompida NAO gera um registro parcial no JSON. Ao retornar para `resumed`, uma nova inicializacao camera2 e solicitada.

`android/app/src/main/kotlin/com/example/coffe_class/CoffeeCamera2.kt`: `releaseCamera()` agora falha de forma explicita todas as respostas pendentes (initialize, prepare e capture), impede reabertura por callbacks onOpened/onConfigured obsoletos e impede abertura sem uma inicializacao de primeiro plano. A implementacao usa a mesma sessao Camera2 para preview e dados reais de AF/AE.

## O que NAO foi copiado literalmente da v2.0

* A v2.0 corrigida mede qualidade no quadro 256x256. A v2.0.1 manteve a mensuracao ANTES desse redimensionamento, com imagem de diagnostico de ate 768 pixels de largura, como exigido para estudo de nitidez/exposicao.
* O avaliador antigo aceitaria uma trinca parcial e depois tentaria acessar `fusion` mesmo quando fosse nulo. A v2.0.1 exclui trincas incompletas e informa sua frequencia separadamente.
* O gerenciamento Flutter `CameraController` nao pode substituir o Camera2 Kotlin, pois faria perder o monitoramento real de AF/AE e os timestamps `SENSOR_TIMESTAMP`.

## Recursos v2.0.1 preservados

* Modelo YOLO11m-cls TFLite: SHA-256 `734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b`; entrada NCHW Float32 `[1,3,256,256]`, saida `[1,5]`.
* Classes: `0 Duro`, `1 Mole`, `2 RioZona`, `3 Riado`, `4 Rio`.
* Captura Camera2 com estados AF/AE reais, fallback identificado, exposicao e ISO, separacao minima de 2000 ms entre solicitacoes e diagnostico de intervalos reais.
* Comparacao A/B de pre-processamentos nas mesmas tres imagens; fusao por media das cinco probabilidades; metodo de maior score e fusao por entropia como ablacões.
* Politica de rejeicao estrita bloqueada ate validacao externa dos limiares.
* Exportacao do log e analise pareada por dispositivo.

## Verificacoes realizadas nesta geracao

* Auditoria estrutural offline, hash do modelo, ordem das classes, sintaxe Python e testes automatizados Python.
* Testes Dart adicionados para persistencia/migracao do log e cancelamento de operacoes, mas NAO executados aqui.
* NAO executados: `flutter pub get`, `flutter analyze`, `flutter test`, compilacao Gradle/Kotlin, assinatura, emulador ou testes com fotos reais. SDK Flutter e Android ausentes neste ambiente.

## Roteiro minimo de validacao no laboratorio

1. Compile um APK com `build_variants.ps1` (Windows) ou `build_variants.sh` (Linux/macOS) e CONFIRME que o `flutter analyze`, `flutter test` e `verify_apk.py` finalizaram com sucesso.
2. Instale no Android 14; tire tres fotos do lote A, copie o log, feche e reabra o app, tire tres fotos do lote B, confira ambos no JSON e o mesmo `device_id`.
3. Inicie uma captura e coloque o app em segundo plano durante o preparo AF/AE; retorne. O botao deve reabilitar, a camera deve abrir e nenhuma trinca parcial de pausa deve ser gravada.
4. Repita a interrupcao durante a foto 2/3, verificando remocao de JPEGs temporarios. Em seguida faca uma nova captura de tres fotos sem reiniciar o app.
5. Exportar JSON dos tres aparelhos. Avalie os mesmos `sample_id` em tres `device_id` distintos e veja se as metricas sao calculadas sem confundir nomes de camera iguais.
6. Nao interprete aumento do score de confianca como aumento de acuracia; use rotulos independentes e reporte cobertura, taxa de rejeicao, macro-F1 e acuracia por aparelho.

## Compilacao e instalacao

Dentro de `coffe_class/`:

- Windows PowerShell: `./build_variants.ps1`
- Linux/macOS: `bash build_variants.sh`
- APK enhanced unico: `./build_apk.ps1` ou `bash build_apk.sh`

Os dois APKs compartilham `applicationId`. Um substitui o outro; se a chave de assinatura mudar, Android pode exigir desinstalacao previa. ANTES de desinstalar, exporte o historico, pois os dados locais poderao ser perdidos.

**AVISO:** compilar ou instalar nao prova maior acuracia no Android 11. Isso exige validacao fisica e dataset rotulado independente.
