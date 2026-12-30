import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'navi_guidance_info.dart';
import 'navi_guidance_painter.dart';
import 'projection3d.dart';
import 'package:image/image.dart' as img;

class Pic3DGenerator {
  static Pic3DGenerator _instance = Pic3DGenerator._();

  void Function(Uint8List)? drawCallback;

  /// JPEG quality (1-100) of the generated pictures. Null keeps the default
  /// (100 at 432x272, 80 otherwise).
  int? jpegQuality;

  /// JPEG chroma subsampling of the generated pictures. Null keeps the
  /// default (4:4:4).
  img.JpegChroma? jpegChroma;

  /// Broadcast stream — UI 元件可訂閱此 stream 取得最新圖片，
  /// 不影響 drawCallback（BLE 傳輸用）。
  final StreamController<Uint8List> _streamController =
      StreamController<Uint8List>.broadcast();

  Stream<Uint8List> get bitmapStream => _streamController.stream;

  Pic3DGenerator._();

  setBitmapListener(Function(Uint8List) callback) {
    drawCallback = callback;
  }

  static get() {
    return _instance;
  }

  void update(
    List<GeoPoint> polyline,
    GeoPoint camera,
    GeoPoint lookAt,
    GeoPoint currentPosition,
    Size size, {
    List<List<GeoPoint>> nearbyRoads = const [],
    NaviGuidanceInfo? guidanceInfo,
  }) {
    final painter = _MyPainter(
      projectCanvas: ThreeDProjectCanvas(
        camera: camera,
        lookAt: lookAt,
        currentPosition: currentPosition,
        polyline: polyline,
        nearbyRoads: nearbyRoads,
        screenSize: size,
      ),
      guidanceInfo: guidanceInfo,
    );

    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);

    painter.paint(canvas, size);

    final picture = recorder.endRecording();
    final imgFuture = picture.toImage(size.width.toInt(), size.height.toInt());

    imgFuture.then((image) {
      image.toByteData(format: ImageByteFormat.png).then((byteData) async {
        if (byteData == null) return;
        final jpgBytes = await painter.encodeJpgFromPng(
          byteData.buffer.asUint8List(),
          width: size.width.toInt(),
          height: size.height.toInt(),
          quality: jpegQuality,
          chroma: jpegChroma,
        );

        // 1. BLE callback（原有邏輯）
        drawCallback?.call(jpgBytes);

        // 2. Broadcast stream（UI 縮圖用）
        if (!_streamController.isClosed) {
          _streamController.add(jpgBytes);
        }

        print('JPG size: ${jpgBytes.lengthInBytes / 1024} KB');
      });
    });
  }

  void dispose() {
    _streamController.close();
  }
}

class _MyPainter extends CustomPainter {
  final ThreeDProjectCanvas projectCanvas;
  final NaviGuidanceInfo? guidanceInfo;
  _MyPainter({
    required this.projectCanvas,
    this.guidanceInfo,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height));

    // 黑色底色 (HUD 投影透明底色，維持純黑)
    final backgroundPaint = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), backgroundPaint);

    // 1. 附近道路（暖沙暗灰色線段）
    final roadPaint = Paint()
      ..color = const Color(0xFF9C9C9C)
      ..isAntiAlias = true
      ..strokeWidth = 3.0
      ..style = PaintingStyle.stroke;
    projectCanvas.drawRoads(canvas, roadPaint);

    // 2. 導航路線（雙層繪製，塑造琥珀橘描邊效果）
    // 2.1 外層：深琥珀橘 (#D97706)
    final navPaintOuter = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;
    projectCanvas.draw(canvas, navPaintOuter, thicknessOverride: projectCanvas.thickness * 1);

    // 2.2 內層：溫暖白 (#FFFBF8)
    final navPaintInner = Paint()
      ..color = Colors.red
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;
    projectCanvas.draw(canvas, navPaintInner, thicknessOverride: projectCanvas.thickness * 0.9);

    // 3. 目前位置（雙層箭頭已在 drawMarker 內部實現，此處傳入基準 Paint）
    final markerPaint = Paint()
      ..isAntiAlias = true;
    projectCanvas.drawMarker(canvas, markerPaint);

    // 4. 導航指引卡片 (置於頂部，若有導航資訊則繪製)
    if (guidanceInfo != null) {
      NaviGuidancePainter.drawNaviGuidance(
        canvas,
        size,
        guidanceInfo!,
        isDarkTheme: true, // 3D HUD 固定為 Dark 配色
      );
    }

    // 5. Debug 序號文字
    projectCanvas.drawDebugSeq(canvas);

    canvas.restore();
  }

  Future<Uint8List> encodeJpgFromPng(Uint8List pngBytes,
      {int? width, int? height, int? quality, img.JpegChroma? chroma}) async {
    final image = img.decodeImage(pngBytes)!;
    // 當解析度為 432x272 時不壓縮 JPG 品質（品質設為 100）；
    // 有設定 jpegQuality / jpegChroma 時以設定為準
    final int defaultQuality = (width == 432 && height == 272) ? 100 : 80;
    return Uint8List.fromList(img.encodeJpg(image,
        quality: quality ?? defaultQuality,
        chroma: chroma ?? img.JpegChroma.yuv444));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
