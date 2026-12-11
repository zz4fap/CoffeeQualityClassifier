# v2.0.1 validation plan

See [ACQUISITION_VALIDATION_PLAN.md](ACQUISITION_VALIDATION_PLAN.md) for the current lab protocol.


## Regressao v2.0.1 apos integracao das correcoes do v2.0

- Captura lote A -> fechar/reabrir -> capturar lote B -> exportar o JSON; os dois eventos devem persistir com `device_id` igual.
- Iniciar a captura e alternar para segundo plano durante AF/AE e durante foto 2/3. Apos voltar, deve ser possivel fazer uma trinca nova; nenhuma trinca interrompida deve surgir no JSON.
- Em cada aparelho verificar `camera.camera_id`, `device_id`, `readiness` e `attempts[*].capture_metadata.sensor_timestamp_ns`; valores ausentes devem ser identificados, nunca inventados.
- Executar testes Python com logs de dois aparelhos que usem o nome `Camera 0` e o mesmo `sample_id`. A avaliacao deve distinguir os aparelhos pelos IDs anonimos.
- O programa de analise exclui falhas normais de aquisicao e as contabiliza em cobertura; cancelamentos do app nao geram evento e devem ser anotados separadamente em formulario de campo.
