import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';
import 'projection3d.dart';
import 'road_tile_fetcher.dart';
import 'top_down_canvas.dart';

/// 2D 俯視 SVG 向量圖生成器 (Top-Down SVG Generator)
///
/// 每次呼叫 [update] 後：
/// 1. 將 [TopDownCanvas] 產生的 SVG 字串編碼為 UTF-8 [Uint8List]。
/// 2. 觸發 [outputCallback]（供 BLE/WiFi 向量傳輸）。
/// 3. 透過 [svgStream] 廣播給 UI 縮圖預覽。
class TopDownSvgGenerator {
  static final TopDownSvgGenerator _instance = TopDownSvgGenerator._();
  static TopDownSvgGenerator get() => _instance;

  TopDownSvgGenerator._();

  void Function(Uint8List svgBytes)? outputCallback;

  final StreamController<Uint8List> _streamController =
      StreamController<Uint8List>.broadcast();

  Stream<Uint8List> get svgStream => _streamController.stream;

  void setOutputListener(void Function(Uint8List) callback) {
    outputCallback = callback;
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
    );

    final svgString = topDownCanvas.toSvg();
    final bytes = Uint8List.fromList(utf8.encode(svgString));

    outputCallback?.call(bytes);

    if (!_streamController.isClosed) {
      _streamController.add(bytes);
    }

    print('TopDownSvgGenerator: SVG size ${bytes.lengthInBytes / 1024} KB');
  }

  void dispose() {
    _streamController.close();
  }
}
