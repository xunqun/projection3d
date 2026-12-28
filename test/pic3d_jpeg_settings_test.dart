import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:projection3d/pic3d_generator.dart';
import 'package:projection3d/projection3d.dart';

/// Reads the JPEG markers (ITU-T T.81 B.2): the first luminance quantization
/// value from DQT, and the luminance sampling factors from SOF0.
({int firstLumaQuant, int lumaSampling}) jpegHeader(Uint8List b) {
  int? quant, sampling;
  var i = 2; // after SOI
  while (i + 4 <= b.length && (quant == null || sampling == null)) {
    final marker = b[i + 1];
    final len = (b[i + 2] << 8) | b[i + 3];
    if (marker == 0xDB && quant == null) {
      // Pq/Tq, then 64 values in zigzag order; table 0 is luminance.
      if ((b[i + 4] & 0x0F) == 0) quant = b[i + 5];
    } else if (marker == 0xC0) {
      // P, Y, X, Nf, then per component: id, H<<4|V, Tq.
      sampling = b[i + 11];
    }
    i += 2 + len;
  }
  return (firstLumaQuant: quant!, lumaSampling: sampling!);
}

GeoPoint offset(double lat, double lon, double north, double east,
    [double alt = 0]) {
  const metersPerDegree = 111320.0;
  return GeoPoint(lat + north / metersPerDegree,
      lon + east / (metersPerDegree * cos(lat * pi / 180)), alt);
}

Future<Uint8List> render(Size size) {
  const lat = 25.0, lon = 121.5;
  final pos = GeoPoint(lat, lon);
  final route = [
    for (var m = -40.0; m <= 200; m += 20) offset(lat, lon, m, 0),
  ];
  final got = Completer<Uint8List>();
  Pic3DGenerator.get().setBitmapListener((Uint8List b) {
    if (!got.isCompleted) got.complete(b);
  });
  Pic3DGenerator.get().update(route, offset(lat, lon, -10, 0, 60),
      offset(lat, lon, 30, 0), pos, size);
  return got.future.timeout(const Duration(seconds: 20));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Oracle: IJG quality scaling (libjpeg jcparam.c), applied to the first
  // value of the standard luminance table (16): quality 100 -> 1,
  // quality 60 -> (16 * 80 + 50) ~/ 100 = 13. Sampling 0x11 is 4:4:4 and
  // 0x22 is 4:2:0.
  tearDown(() {
    final g = Pic3DGenerator.get();
    g.jpegQuality = null;
    g.jpegChroma = null;
  });

  test('without settings the pictures keep quality 100 and 4:4:4', () async {
    final h = jpegHeader(await render(const Size(432, 272)));
    expect(h.firstLumaQuant, 1);
    expect(h.lumaSampling, 0x11);
  });

  test('without settings other sizes keep quality 80 and 4:4:4', () async {
    // IJG scaling at quality 80: (16 * 40 + 50) ~/ 100 = 6.
    final h = jpegHeader(await render(const Size(320, 240)));
    expect(h.firstLumaQuant, 6);
    expect(h.lumaSampling, 0x11);
  });

  test('the quality and chroma settings are applied', () async {
    final g = Pic3DGenerator.get();
    g.jpegQuality = 60;
    g.jpegChroma = img.JpegChroma.yuv420;
    final h = jpegHeader(await render(const Size(432, 272)));
    expect(h.firstLumaQuant, 13);
    expect(h.lumaSampling, 0x22);
  });
}
