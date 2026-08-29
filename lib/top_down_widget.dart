import 'package:flutter/material.dart';
import 'navi_guidance_info.dart';
import 'projection3d.dart';
import 'road_tile_fetcher.dart';
import 'top_down_canvas.dart';

/// 2D 俯視導航地圖預覽元件 (Top-Down Map Widget)
class TopDownMapWidget extends StatelessWidget {
  final GeoPoint currentPosition;
  final GeoPoint? lookAt;
  final double? heading;
  final List<GeoPoint> polyline;
  final MapTileData tileData;
  final Size size;
  final int zoom;
  final double? meterRange;
  final double anchorYRatio;
  final double thickness;
  final bool showRoadNames;
  final bool showWater;
  final bool showBuildings;
  final bool showLanduse;
  final MapThemeMode themeMode;
  final TopDownMapTheme? customTheme;
  final NaviGuidanceInfo? guidanceInfo;

  const TopDownMapWidget({
    super.key,
    required this.currentPosition,
    this.lookAt,
    this.heading,
    this.polyline = const [],
    this.tileData = const MapTileData(),
    required this.size,
    this.zoom = 16,
    this.meterRange,
    this.anchorYRatio = 0.85,
    this.thickness = 10.0,
    this.showRoadNames = true,
    this.showWater = true,
    this.showBuildings = true,
    this.showLanduse = true,
    this.themeMode = MapThemeMode.dark,
    this.customTheme,
    this.guidanceInfo,
  });

  @override
  Widget build(BuildContext context) {
    final painter = _TopDownPainter(
      canvasCore: TopDownCanvas(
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
      ),
    );

    return CustomPaint(
      size: size,
      painter: painter,
    );
  }
}

class _TopDownPainter extends CustomPainter {
  final TopDownCanvas canvasCore;
  _TopDownPainter({required this.canvasCore});

  @override
  void paint(Canvas canvas, Size size) {
    canvasCore.paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _TopDownPainter oldDelegate) => true;
}
