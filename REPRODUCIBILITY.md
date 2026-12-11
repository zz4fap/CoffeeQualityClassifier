# Reproduzir o CoffeeClass v2.0.6

Este repositório contém o código-fonte da versão Android 2.0.6 (build 209), o modelo TFLite, os rótulos, as políticas de qualidade, os arquivos de dependências travados, os testes e os artefatos de referência. A raiz do repositório é o próprio projeto Flutter.

## Ambiente

- Flutter 3.35.7 (Dart incluído; restrição do projeto: `^3.9.2`)
- Java 17
- Android SDK instalado e configurado
- Python 3 para as verificações e utilitários do projeto

## Gerar o APK

Na raiz do repositório, execute:

```bash
bash build_apk.sh
```

O script valida os arquivos e o código, executa os testes Flutter e Python e produz `build/app/outputs/flutter-apk/app-release.apk`. No Windows, use `build_apk.ps1`. O workflow `.github/workflows/build_apk.yml` executa o build no GitHub Actions com Flutter 3.35.7 e Java 17.

A assinatura de release configurada é a chave debug local do Android. Recompilações podem gerar assinaturas e bytes diferentes; compare versão, código, modelo e comportamento, e não apenas o hash do APK.

## Artefatos de referência

`artifacts/` contém o APK fornecido com esta versão, o manual e o guia de testes. O hash SHA-256 do APK está em `artifacts/SHA256SUMS.txt`. O arquivo do APK é acompanhado com Git LFS porque excede o limite de 100 MiB por arquivo do GitHub. Antes de adicionar os arquivos ao Git, instale e inicialize o Git LFS (`git lfs install`).

O APK de referência pode ser instalado diretamente em dispositivos Android compatíveis. A reprodução do build depende do Flutter/Android SDK e Java descritos acima; testes em dispositivos físicos continuam sendo necessários para validar a câmera.
