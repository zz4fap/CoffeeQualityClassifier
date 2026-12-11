import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import 'services/color_calibration.dart';
import 'services/colorchecker_reference.dart';

typedef _Preview = ({Uint8List bytes, int width, int height});

img.Image _decodeChart(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('Imagem do cartão inválida.');
  }
  return img
      .bakeOrientation(decoded)
      .convert(format: img.Format.uint8, numChannels: 3);
}

_Preview _preparePreview(Uint8List bytes) {
  final image = _decodeChart(bytes);
  final longest = image.width > image.height ? image.width : image.height;
  final preview = longest <= 1200
      ? image
      : img.copyResize(
          image,
          width: image.width >= image.height ? 1200 : null,
          height: image.height > image.width ? 1200 : null,
          interpolation: img.Interpolation.average,
        );
  return (
    bytes: img.encodeJpg(preview, quality: 95),
    width: preview.width,
    height: preview.height,
  );
}

ChartCorrection _measureChart(
  (Uint8List, List<ChartPoint>, CalibrationType, ColorCheckerReference, String)
  request,
) {
  final (bytes, corners, type, reference, light) = request;
  return fitColorChecker(
    type: type,
    reference: reference,
    light: light,
    measured: sampleColorChecker(_decodeChart(bytes), corners),
  );
}

class ColorCheckerScreen extends StatefulWidget {
  const ColorCheckerScreen({
    super.key,
    required this.bytes,
    required this.type,
  });
  final Uint8List bytes;
  final CalibrationType type;

  @override
  State<ColorCheckerScreen> createState() => _ColorCheckerScreenState();
}

class _ColorCheckerScreenState extends State<ColorCheckerScreen> {
  late final _preview = compute(_preparePreview, widget.bytes);
  final _light = TextEditingController();
  final _points = <ChartPoint>[];
  ColorCheckerReference? _reference;
  bool _working = false;
  String? _error;

  static const _corners = [
    'superior esquerdo',
    'superior direito',
    'inferior direito',
    'inferior esquerdo',
  ];

  Future<void> _measure() async {
    final reference = _reference;
    final light = _light.text.trim();
    if (reference == null ||
        light.isEmpty ||
        _points.length != _corners.length) {
      setState(
        () => _error =
            'Escolha a edição, informe a iluminação e marque os quatro centros.',
      );
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final correction = await compute(_measureChart, (
        widget.bytes,
        _points.toList(),
        widget.type,
        reference,
        light,
      ), debugLabel: 'coffee-colorchecker');
      if (mounted) Navigator.pop(context, correction);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Não foi possível medir a imagem. Tente outra foto.',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  void dispose() {
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Medir ColorChecker')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(widget.type.label, style: Theme.of(context).textTheme.titleMedium),
        const Text(
          'Use o painel Classic de 24 quadrados, com a fileira de cinzas embaixo e o branco à esquerda.',
        ),
        const SizedBox(height: 8),
        DropdownButton<ColorCheckerReference>(
          isExpanded: true,
          value: _reference,
          hint: const Text('Edição do ColorChecker Classic'),
          items: [
            for (final reference in ColorCheckerReference.values)
              DropdownMenuItem(value: reference, child: Text(reference.label)),
          ],
          onChanged: _working
              ? null
              : (reference) => setState(() => _reference = reference),
        ),
        TextField(
          controller: _light,
          enabled: !_working,
          maxLength: 80,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: 'Nome da iluminação',
            hintText: 'Ex.: LED difuso da bancada',
            border: OutlineInputBorder(),
          ),
        ),
        FutureBuilder<_Preview>(
          future: _preview,
          builder: (context, state) {
            if (state.hasError) {
              return const Text(
                'Não foi possível abrir a foto. Volte e use outra imagem.',
              );
            }
            final preview = state.data;
            if (preview == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _points.length == 4
                      ? 'Quatro centros marcados.'
                      : 'Toque no centro do quadrado ${_corners[_points.length]}.',
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    final height = width * preview.height / preview.width;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: _working || _points.length == 4
                          ? null
                          : (event) {
                              final p = event.localPosition;
                              setState(() {
                                _points.add((
                                  x: p.dx / width,
                                  y: p.dy / height,
                                ));
                                _error = null;
                              });
                            },
                      child: SizedBox(
                        height: height,
                        child: Stack(
                          clipBehavior: Clip.hardEdge,
                          fit: StackFit.expand,
                          children: [
                            Image.memory(preview.bytes, fit: BoxFit.fill),
                            for (var i = 0; i < _points.length; i++)
                              Positioned(
                                left: _points[i].x * width - 11,
                                top: _points[i].y * height - 11,
                                child: CircleAvatar(
                                  radius: 11,
                                  child: Text(
                                    '${i + 1}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                TextButton(
                  onPressed: _working || _points.isEmpty
                      ? null
                      : () => setState(() {
                          _points.removeLast();
                          _error = null;
                        }),
                  child: const Text('Desfazer última marcação'),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                FilledButton(
                  onPressed: _working ? null : _measure,
                  child: Text(
                    _working ? 'Medindo cartão...' : 'Medir e congelar ajuste',
                  ),
                ),
              ],
            );
          },
        ),
      ],
    ),
  );
}
