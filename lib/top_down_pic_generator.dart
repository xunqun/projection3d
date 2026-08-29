import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';
import 'package:image/image.dart' as img;
import 'navi_guidance_info.dart';
import 'projection3d.dart';
import 'road_tile_fetcher.dart';
import 'top_down_canvas.dart';

/// 2D 俯視點陣圖生成器 (Top-Down Bitmap JPG Generator)
///
/// 每次呼叫 [update] 後：
/// 1. 透過 Flutter [PictureRecorder] 離屏繪製 2D Heading-Up 地圖。
/// 2. 轉為 PNG 後壓縮為 JPG 格式之 [Uint8List]。
/// 3. 觸發 [drawCallback]（供 BLE/WiFi 串流傳輸至車載系統）。
/// 4. 透過 [bitmapStream] 廣播給 App UI 縮圖預覽。
class TopDownPicGenerator {
  static final TopDownPicGenerator _instance = TopDownPicGenerator._();
  static TopDownPicGenerator get() => _instance;

  TopDownPicGenerator._();

  void Function(Uint8List jpgBytes)? drawCallback;

  final StreamController<Uint8List> _streamController =
      StreamController<Uint8List>.broadcast();

  Stream<Uint8List> get bitmapStream => _streamController.stream;

  void setBitmapListener(void Function(Uint8List) callback) {
    drawCallback = callback;
  }

  void update({
    required GeoPoint currentPosition,
    GeoPoint? lookAt,
    double? heading,
    List<GeoPoint> polyline = const [],
    MapTileData tileData = const MapTileData(),
    required Size size,
    int zoom = 16,
    double? meterRange,
    double anchorYRatio = 0.85,
    double thickness = 10.0,
    bool showRoadNames = true,
    bool showWater = true,
    bool showBuildings = true,
    bool showLanduse = true,
    MapThemeMode themeMode = MapThemeMode.dark,
    TopDownMapTheme? customTheme,
    NaviGuidanceInfo? guidanceInfo,
  }) {
    final topDownCanvas = TopDownCanvas(
      currentPosition: currentPosition,
      lookAt: lookAt,
      heading: heading,
      polyline: polyline,
      tileData: tileData,
      screenSize: size,
      zoom: zoom,
      meterRange: meterRange,
      anchorYRatio: anchorYRatio,
      thickness: thickness,
      showRoadNames: showRoadNames,
      showWater: showWater,
      showBuildings: showBuildings,
      showLanduse: showLanduse,
      themeMode: themeMode,
      customTheme: customTheme,
      guidanceInfo: guidanceInfo,
    );

    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);

    topDownCanvas.paint(canvas, size);

    final picture = recorder.endRecording();
    final imgFuture = picture.toImage(size.width.toInt(), size.height.toInt());

    imgFuture.then((image) {
      image.toByteData(format: ImageByteFormat.png).then((byteData) async {
        if (byteData == null) return;
        final rawPngBytes = byteData.buffer.asUint8List();
        final decodedImg = img.decodeImage(rawPngBytes);
        if (decodedImg == null) return;

        final int w = size.width.toInt();
        final int h = size.height.toInt();
        // 當解析度為 432x272 時不壓縮 JPG 品質（品質設為 100）
        final int quality = (w == 432 && h == 272) ? 100 : 80;
        final jpgBytes = Uint8List.fromList(img.encodeJpg(decodedImg, quality: quality));

        // 1. 外部傳輸 callback (BLE / WiFi)
        drawCallback?.call(jpgBytes);

        // 2. UI 廣播 stream
        if (!_streamController.isClosed) {
          _streamController.add(jpgBytes);
        }

        print('TopDownPicGenerator: JPG size ${jpgBytes.lengthInBytes / 1024} KB');
      });
    });
  }

  void dispose() {
    _streamController.close();
  }
}
