import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'navi_guidance_info.dart';
import 'navi_guidance_painter.dart';
import 'projection3d.dart';
import 'road_tile_fetcher.dart';

/// 2D 俯視導航地圖畫布核心 (Top-Down Heading-Up Map Canvas)
///
/// 特性：
/// 1. 2D 俯視視角（非 3D 透視相機）。
/// 2. 導航朝向 (Heading) 始終朝向圖片正上方 (Heading-Up)。
/// 3. 目前自車位置固定置於圖片中下方 ([anchorYRatio]，預設 0.85)。
/// 4. 支援渲染水文 (Water)、建築 (Buildings)、土地利用 (Landuse)、周遭路網與導航路線。
/// 5. 支援無重疊路名文字排版（距離自車越近優先權越高，重疊時自動捨棄避讓）。
/// 2D 俯視地圖配色主題模式
enum MapThemeMode {
  dark,
  light,
}

/// 2D 俯視地圖主題配色配置
class TopDownMapTheme {
  final Color backgroundColor;
  final Color landuseFill;
  final Color waterFill;
  final Color waterLine;
  final Color buildingFill;
  final Color buildingBorder;
  final Color roadMinor;
  final Color roadMajor;
  final Color routeOuter;
  final Color routeInner;
  final Color labelBg;
  final Color labelBorder;
  final Color labelText;
  final Color markerOuter;
  final Color markerInner;

  // Hex strings for SVG export
  final String svgBgHex;
  final String svgLanduseHex;
  final String svgWaterHex;
  final String svgWaterLineHex;
  final String svgBuildingFillHex;
  final String svgBuildingBorderHex;
  final String svgRoadMinorHex;
  final String svgRoadMajorHex;
  final String svgRouteOuterHex;
  final String svgRouteInnerHex;
  final String svgLabelBgHex;
  final double svgLabelBgOpacity;
  final String svgLabelBorderHex;
  final String svgLabelTextHex;
  final String svgMarkerOuterHex;
  final String svgMarkerInnerHex;

  const TopDownMapTheme({
    required this.backgroundColor,
    required this.landuseFill,
    required this.waterFill,
    required this.waterLine,
    required this.buildingFill,
    required this.buildingBorder,
    required this.roadMinor,
    required this.roadMajor,
    required this.routeOuter,
    required this.routeInner,
    required this.labelBg,
    required this.labelBorder,
    required this.labelText,
    required this.markerOuter,
    required this.markerInner,
    required this.svgBgHex,
    required this.svgLanduseHex,
    required this.svgWaterHex,
    required this.svgWaterLineHex,
    required this.svgBuildingFillHex,
    required this.svgBuildingBorderHex,
    required this.svgRoadMinorHex,
    required this.svgRoadMajorHex,
    required this.svgRouteOuterHex,
    required this.svgRouteInnerHex,
    required this.svgLabelBgHex,
    required this.svgLabelBgOpacity,
    required this.svgLabelBorderHex,
    required this.svgLabelTextHex,
    required this.svgMarkerOuterHex,
    required this.svgMarkerInnerHex,
  });

  /// 🌙 暗色 HUD 主題 (Dark HUD Theme)
  static const TopDownMapTheme dark = TopDownMapTheme(
    backgroundColor: Color(0xFF000000),
    landuseFill: Color(0xFF141F16),
    waterFill: Color(0xFF132230),
    waterLine: Color(0xFF1B3652),
    buildingFill: Color(0xFF1E1B19),
    buildingBorder: Color(0xFF2E2925),
    roadMinor: Color(0xFF332E2A),
    roadMajor: Color(0xFF524C46),
    routeOuter: Color(0xFFEA580C),
    routeInner: Color(0xFFFFFBF8),
    labelBg: Color(0xE61C1917),
    labelBorder: Color(0xFF57534E),
    labelText: Color(0xFFF5EDE8),
    markerOuter: Color(0xFFEF4444),
    markerInner: Color(0xFFEF4444),
    svgBgHex: '#000000',
    svgLanduseHex: '#141F16',
    svgWaterHex: '#132230',
    svgWaterLineHex: '#1B3652',
    svgBuildingFillHex: '#1E1B19',
    svgBuildingBorderHex: '#2E2925',
    svgRoadMinorHex: '#332E2A',
    svgRoadMajorHex: '#524C46',
    svgRouteOuterHex: '#EA580C',
    svgRouteInnerHex: '#FFFBF8',
    svgLabelBgHex: '#1C1917',
    svgLabelBgOpacity: 0.9,
    svgLabelBorderHex: '#57534E',
    svgLabelTextHex: '#F5EDE8',
    svgMarkerOuterHex: '#EF4444',
    svgMarkerInnerHex: '#EF4444',
  );

  /// ☀️ 亮色暖沙主題 (Light Warm Stone & Amber Theme)
  static const TopDownMapTheme light = TopDownMapTheme(
    backgroundColor: Color(0xFFF5F3EF),
    landuseFill: Color(0xFFE2EBE4),
    waterFill: Color(0xFFD0E1ED),
    waterLine: Color(0xFF9EC0DB),
    buildingFill: Color(0xFFE5E0DA),
    buildingBorder: Color(0xFFD3CCC3),
    roadMinor: Color(0xFFFFFFFF),
    roadMajor: Color(0xFFF4E2D0),
    routeOuter: Color(0xFFEA580C),
    routeInner: Color(0xFFFFFFFF),
    labelBg: Color(0xF2FFFFFF),
    labelBorder: Color(0xFFD6D3D1),
    labelText: Color(0xFF1C1917),
    markerOuter: Color(0xFFEF4444),
    markerInner: Color(0xFFEF4444),
    svgBgHex: '#F5F3EF',
    svgLanduseHex: '#E2EBE4',
    svgWaterHex: '#D0E1ED',
    svgWaterLineHex: '#9EC0DB',
    svgBuildingFillHex: '#E5E0DA',
    svgBuildingBorderHex: '#D3CCC3',
    svgRoadMinorHex: '#FFFFFF',
    svgRoadMajorHex: '#F4E2D0',
    svgRouteOuterHex: '#EA580C',
    svgRouteInnerHex: '#FFFFFF',
    svgLabelBgHex: '#FFFFFF',
    svgLabelBgOpacity: 0.95,
    svgLabelBorderHex: '#D6D3D1',
    svgLabelTextHex: '#1C1917',
    svgMarkerOuterHex: '#EF4444',
    svgMarkerInnerHex: '#EF4444',
  );

  static TopDownMapTheme fromMode(MapThemeMode mode) {
    switch (mode) {
      case MapThemeMode.light:
        return light;
      case MapThemeMode.dark:
        return dark;
    }
  }
}

/// 2D 俯視導航地圖畫布核心 (Top-Down Heading-Up Map Canvas)
class TopDownCanvas {
  final GeoPoint currentPosition;
  final GeoPoint? lookAt;
  final double? heading; // 朝向角度（度數，0°=北，90°=東，180°=南，270°=西）
  final List<GeoPoint> polyline;
  final MapTileData tileData;
  final Size screenSize;
  final int zoom;
  final double meterRange;
  final double anchorYRatio;
  final double thickness;
  final bool showRoadNames;
  final bool showWater;
  final bool showBuildings;
  final bool showLanduse;
  final MapThemeMode themeMode;
  final TopDownMapTheme theme;
  final NaviGuidanceInfo? guidanceInfo;

  TopDownCanvas({
    required this.currentPosition,
    this.lookAt,
    this.heading,
    this.polyline = const [],
    this.tileData = const MapTileData(),
    required this.screenSize,
    this.zoom = 16,
    double? meterRange,
    this.anchorYRatio = 0.85,
    this.thickness = 10.0,
    this.showRoadNames = true,
    this.showWater = true,
    this.showBuildings = true,
    this.showLanduse = true,
    this.themeMode = MapThemeMode.dark,
    TopDownMapTheme? customTheme,
    this.guidanceInfo,
  })  : theme = customTheme ?? TopDownMapTheme.fromMode(themeMode),
        meterRange = meterRange ?? (250.0 * pow(2, 16 - zoom).toDouble());

  static int _debugSeq = 0;
  static int getAndIncrementDebugSeq() {
    final val = _debugSeq;
    _debugSeq = (_debugSeq + 1) % 100;
    return val;
  }

  /// 計算當前導航朝向角度（度數，以正北為 0°，順時針旋轉）
  double get currentHeadingDeg {
    if (heading != null) {
      return (heading! % 360 + 360) % 360;
    }
    if (lookAt != null) {
      return _computeBearing(currentPosition, lookAt!);
    }
    if (polyline.length >= 2) {
      return _computeBearing(polyline[0], polyline[1]);
    }
    return 0.0;
  }

  /// 計算兩經緯度點間的大圓前向方位角 (Forward Azimuth)
  static double _computeBearing(GeoPoint from, GeoPoint to) {
    final dLon = (to.lon - from.lon) * pi / 180.0;
    final lat1 = from.lat * pi / 180.0;
    final lat2 = to.lat * pi / 180.0;

    final y = sin(dLon) * cos(lat2);
    final x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon);
    final rad = atan2(y, x);
    return (rad * 180.0 / pi + 360.0) % 360.0;
  }

  /// 將地理座標 [pt] 轉換為 2D 螢幕像素座標 (Heading-Up 模式)
  Offset? toScreen(GeoPoint pt) {
    const double r = 6378137.0; // 地球半徑 (公尺)
    final dLonRad = (pt.lon - currentPosition.lon) * pi / 180.0;
    final dLatRad = (pt.lat - currentPosition.lat) * pi / 180.0;
    final latCenterRad = currentPosition.lat * pi / 180.0;

    // 平面正等角/等距投影局部差值 (公尺)
    final dx = r * dLonRad * cos(latCenterRad); // 東向 (+)
    final dy = r * dLatRad; // 北向 (+)

    // 依導航朝向旋轉 (-heading 旋轉，使 heading 指向螢幕正上方 +Y)
    final headingRad = currentHeadingDeg * pi / 180.0;
    final xRel = dx * cos(headingRad) - dy * sin(headingRad); // 螢幕右向 (+)
    final yRel = dx * sin(headingRad) + dy * cos(headingRad); // 螢幕前進方向 (+)

    // 映射至螢幕像素
    final pixelsPerMeter = (screenSize.height * anchorYRatio) / meterRange;
    final screenX = screenSize.width / 2.0 + xRel * pixelsPerMeter;
    final screenY = screenSize.height * anchorYRatio - yRel * pixelsPerMeter;

    if (screenX.isNaN || screenY.isNaN) return null;
    return Offset(screenX, screenY);
  }

  // ── Public Canvas Rendering Methods ──────────────────────────────────────

  /// 繪製完整的 2D 俯視地圖圖層
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height));

    // 1. 底色 (依主題配色)
    final bgPaint = Paint()
      ..color = theme.backgroundColor
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), bgPaint);

    // 2. 土地利用/綠地多邊形
    if (showLanduse && tileData.landusePolygons.isNotEmpty) {
      drawLanduse(canvas);
    }

    // 3. 水文多邊形與水系線條
    if (showWater && (tileData.waterPolygons.isNotEmpty || tileData.waterLines.isNotEmpty)) {
      drawWater(canvas);
    }

    // 4. 建築物輪廓多邊形
    if (showBuildings && tileData.buildingPolygons.isNotEmpty) {
      drawBuildings(canvas);
    }

    // 5. 周遭路網
    if (tileData.roads.isNotEmpty) {
      drawRoads(canvas);
    }

    // 6. 導航路線 (雙層 Amber Orange 暖沙琥珀風格)
    if (polyline.length >= 2) {
      drawPolyline(canvas);
    }

    // 7. 路名標籤排版 (無衝突 Bounding Box 排版)
    if (showRoadNames && tileData.roads.isNotEmpty) {
      drawRoadNames(canvas);
    }

    // 8. 自車位置標記 (置於底部中央正指向正上方之立體箭頭)
    drawMarker(canvas);

    // 9. 導航指引卡片 (置於頂部，若有導航資訊則繪製)
    if (guidanceInfo != null) {
      NaviGuidancePainter.drawNaviGuidance(
        canvas,
        size,
        guidanceInfo!,
        isDarkTheme: themeMode == MapThemeMode.dark,
      );
    }

    // 10. Debug 序號
    drawDebugSeq(canvas);

    canvas.restore();
  }

  /// 繪製土地利用/綠地
  void drawLanduse(Canvas canvas) {
    final fillPaint = Paint()
      ..color = theme.landuseFill
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (final poly in tileData.landusePolygons) {
      final path = _buildPolygonPath(poly.rings);
      if (path != null) {
        canvas.drawPath(path, fillPaint);
      }
    }
  }

  /// 繪製水文 (湖泊/海洋多邊形與河流線條)
  void drawWater(Canvas canvas) {
    final fillPaint = Paint()
      ..color = theme.waterFill
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (final poly in tileData.waterPolygons) {
      final path = _buildPolygonPath(poly.rings);
      if (path != null) {
        canvas.drawPath(path, fillPaint);
      }
    }

    final linePaint = Paint()
      ..color = theme.waterLine
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    for (final line in tileData.waterLines) {
      final path = _buildLinePath(line);
      if (path != null) {
        canvas.drawPath(path, linePaint);
      }
    }
  }

  /// 繪製建築物多邊形
  void drawBuildings(Canvas canvas) {
    final fillPaint = Paint()
      ..color = theme.buildingFill
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final borderPaint = Paint()
      ..color = theme.buildingBorder
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    for (final poly in tileData.buildingPolygons) {
      final path = _buildPolygonPath(poly.rings);
      if (path != null) {
        canvas.drawPath(path, fillPaint);
        canvas.drawPath(path, borderPaint);
      }
    }
  }

  /// 繪製路網
  void drawRoads(Canvas canvas) {
    final isLight = themeMode == MapThemeMode.light;

    // 亮色模式下繪製底邊描邊以提升白路在淺色背景上的對比度
    if (isLight) {
      final minorOutline = Paint()
        ..color = const Color(0xFFE2DDD5)
        ..strokeWidth = 3.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..isAntiAlias = true;

      for (final road in tileData.roads) {
        final isMajor = road.kind == 'highway' ||
            road.kind == 'major_road' ||
            road.kind == 'motorway' ||
            road.kind == 'trunk' ||
            road.kind == 'primary';
        if (!isMajor) {
          final path = _buildLinePath(road.points);
          if (path != null) canvas.drawPath(path, minorOutline);
        }
      }

      final majorOutline = Paint()
        ..color = const Color(0xFFD4B896)
        ..strokeWidth = 5.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..isAntiAlias = true;

      for (final road in tileData.roads) {
        final isMajor = road.kind == 'highway' ||
            road.kind == 'major_road' ||
            road.kind == 'motorway' ||
            road.kind == 'trunk' ||
            road.kind == 'primary';
        if (isMajor) {
          final path = _buildLinePath(road.points);
          if (path != null) canvas.drawPath(path, majorOutline);
        }
      }
    }

    final minorPaint = Paint()
      ..color = theme.roadMinor
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    final majorPaint = Paint()
      ..color = theme.roadMajor
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    // 先畫一般道路，再疊加主幹道
    for (final road in tileData.roads) {
      final isMajor = road.kind == 'highway' ||
          road.kind == 'major_road' ||
          road.kind == 'motorway' ||
          road.kind == 'trunk' ||
          road.kind == 'primary';
      if (!isMajor) {
        final path = _buildLinePath(road.points);
        if (path != null) canvas.drawPath(path, minorPaint);
      }
    }

    for (final road in tileData.roads) {
      final isMajor = road.kind == 'highway' ||
          road.kind == 'major_road' ||
          road.kind == 'motorway' ||
          road.kind == 'trunk' ||
          road.kind == 'primary';
      if (isMajor) {
        final path = _buildLinePath(road.points);
        if (path != null) canvas.drawPath(path, majorPaint);
      }
    }
  }

  /// 繪製主導航路線 (Orange AI 雙層琥珀橘路徑)
  void drawPolyline(Canvas canvas, {double? thicknessOverride}) {
    if (polyline.length < 2) return;
    final path = _buildLinePath(polyline);
    if (path == null) return;

    final t = thicknessOverride ?? thickness;

    // 外層：深琥珀橘
    final outerPaint = Paint()
      ..color = theme.routeOuter
      ..strokeWidth = t
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;
    canvas.drawPath(path, outerPaint);

    // 內層：溫暖白
    final innerPaint = Paint()
      ..color = theme.routeInner
      ..strokeWidth = t * 0.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;
    canvas.drawPath(path, innerPaint);
  }

  /// 繪製無重疊路名標籤
  void drawRoadNames(Canvas canvas) {
    final vehicleScreen = Offset(
      screenSize.width / 2.0,
      screenSize.height * anchorYRatio,
    );

    // 1. 產生路名候選清單
    final candidates = <_RoadLabelCandidate>[];
    final screenBounds = Rect.fromLTWH(0, 0, screenSize.width, screenSize.height);

    for (final road in tileData.roads) {
      if (road.name == null || road.name!.trim().isEmpty) continue;
      final screenPts = road.points
          .map((p) => toScreen(p))
          .whereType<Offset>()
          .toList();
      if (screenPts.length < 2) continue;

      // 尋找在螢幕範圍內的所有線段中點候選
      for (int i = 0; i < screenPts.length - 1; i++) {
        final p1 = screenPts[i];
        final p2 = screenPts[i + 1];
        final segRect = Rect.fromPoints(p1, p2);
        if (!screenBounds.overlaps(segRect)) continue;

        final mid = Offset((p1.dx + p2.dx) / 2.0, (p1.dy + p2.dy) / 2.0);
        if (!screenBounds.contains(mid)) continue;

        // 計算至自車距離（越小優先級越高）
        final dist = (mid - vehicleScreen).distance;
        candidates.add(_RoadLabelCandidate(
          name: road.name!.trim(),
          screenPos: mid,
          distanceToVehicle: dist,
        ));
      }
    }

    // 2. 按距離排序：越靠近車輛越優先繪製
    candidates.sort((a, b) => a.distanceToVehicle.compareTo(b.distanceToVehicle));

    // 3. 碰撞檢測與繪製 (預先將自車標記與頂部 HUD 卡片納入避讓區域)
    final vehicleObstacle = Rect.fromCenter(
      center: vehicleScreen,
      width: 48.0, // 自車三角形箭頭標記避讓安全寬度
      height: 48.0, // 自車三角形箭頭標記避讓安全高度
    );
    final placedBoxes = <Rect>[vehicleObstacle];

    if (guidanceInfo != null) {
      final double marginH = max(6.0, screenSize.width * 0.025);
      final double marginT = max(6.0, screenSize.height * 0.025);
      final double cardWidth = screenSize.width - marginH * 2;
      final double cardHeight = min(64.0, max(48.0, screenSize.height * 0.22));
      final hudCardObstacle = Rect.fromLTWH(
        marginH - 2.0,
        marginT - 2.0,
        cardWidth + 4.0,
        cardHeight + 4.0,
      );
      placedBoxes.add(hudCardObstacle);
    }

    final placedRoadNames = <String>{};

    final textStyle = TextStyle(
      color: theme.labelText,
      fontSize: 13,
      fontWeight: FontWeight.bold,
      fontFamily: 'sans-serif',
    );

    final bgPaint = Paint()
      ..color = theme.labelBg
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = theme.labelBorder
      ..strokeWidth = 0.8
      ..style = PaintingStyle.stroke;

    for (final cand in candidates) {
      // 避免同名道路重複放置多個標籤
      if (placedRoadNames.contains(cand.name)) continue;

      final textPainter = TextPainter(
        text: TextSpan(text: cand.name, style: textStyle),
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();

      final boxWidth = textPainter.width + 12.0;
      final boxHeight = textPainter.height + 6.0;
      final boxRect = Rect.fromCenter(
        center: cand.screenPos,
        width: boxWidth,
        height: boxHeight,
      );

      // 檢查是否超出螢幕安全邊界
      if (boxRect.left < 4 ||
          boxRect.right > screenSize.width - 4 ||
          boxRect.top < 4 ||
          boxRect.bottom > screenSize.height - 4) {
        continue;
      }

      // 檢查是否與已放置的路名、自車箭頭標記或頂部 HUD 碰撞 (外擴 4px 保留間距)
      final collision = placedBoxes.any((b) => b.overlaps(boxRect.inflate(4.0)));
      if (collision) continue;

      // 繪製背景膠囊
      final rrect = RRect.fromRectAndRadius(boxRect, const Radius.circular(4.0));
      canvas.drawRRect(rrect, bgPaint);
      canvas.drawRRect(rrect, borderPaint);

      // 繪製文字
      textPainter.paint(
        canvas,
        Offset(boxRect.left + 6.0, boxRect.top + 3.0),
      );

      placedBoxes.add(boxRect);
      placedRoadNames.add(cand.name);
    }
  }

  /// 繪製自車位置標記（紅色填滿之幾何箭頭標記）
  void drawMarker(Canvas canvas) {
    final center = Offset(
      screenSize.width / 2.0,
      screenSize.height * anchorYRatio,
    );

    const double size = 15.0;
    final tip = Offset(center.dx, center.dy - size * 0.9);
    final left = Offset(center.dx - size * 0.65, center.dy + size * 0.65);
    final right = Offset(center.dx + size * 0.65, center.dy + size * 0.65);
    final notch = Offset(center.dx, center.dy + size * 0.25);

    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(right.dx, right.dy)
      ..lineTo(notch.dx, notch.dy)
      ..lineTo(left.dx, left.dy)
      ..close();

    final paint = Paint()
      ..color = const Color(0xFFEF4444) // 紅色填滿
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawPath(path, paint);
  }

  /// 繪製 Debug 序號
  void drawDebugSeq(Canvas canvas) {
    if (kDebugMode) {
      final seqStr = getAndIncrementDebugSeq().toString().padLeft(2, '0');
      final bgPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.6)
        ..style = PaintingStyle.fill;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(5, 5, 34, 22),
          const Radius.circular(3),
        ),
        bgPaint,
      );

      final textSpan = TextSpan(
        text: seqStr,
        style: const TextStyle(
          color: Color(0xFF00FF00),
          fontSize: 16,
          fontWeight: FontWeight.bold,
          fontFamily: 'monospace',
        ),
      );
      final textPainter = TextPainter(
        text: textSpan,
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();
      textPainter.paint(canvas, const Offset(8, 7));
    }
  }

  // ── SVG Output ───────────────────────────────────────────────────────────

  /// 產生完整的 SVG 向量字串
  String toSvg() {
    final w = screenSize.width;
    final h = screenSize.height;
    final buf = StringBuffer();

    buf.write('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h">');
    buf.write('<rect width="$w" height="$h" fill="${theme.svgBgHex}"/>');
    buf.write('<clipPath id="vp"><rect width="$w" height="$h"/></clipPath>');
    buf.write('<g clip-path="url(#vp)">');

    // 1. 土地利用
    if (showLanduse && tileData.landusePolygons.isNotEmpty) {
      buf.write('<g fill="${theme.svgLanduseHex}">');
      for (final poly in tileData.landusePolygons) {
        final ptsStr = _svgPolygonPoints(poly.rings.first);
        if (ptsStr.isNotEmpty) buf.write('<polygon points="$ptsStr"/>');
      }
      buf.write('</g>');
    }

    // 2. 水文
    if (showWater) {
      if (tileData.waterPolygons.isNotEmpty) {
        buf.write('<g fill="${theme.svgWaterHex}">');
        for (final poly in tileData.waterPolygons) {
          final ptsStr = _svgPolygonPoints(poly.rings.first);
          if (ptsStr.isNotEmpty) buf.write('<polygon points="$ptsStr"/>');
        }
        buf.write('</g>');
      }
      if (tileData.waterLines.isNotEmpty) {
        buf.write('<g stroke="${theme.svgWaterLineHex}" stroke-width="2.0" fill="none">');
        for (final line in tileData.waterLines) {
          final ptsStr = _svgPolygonPoints(line);
          if (ptsStr.isNotEmpty) buf.write('<polyline points="$ptsStr"/>');
        }
        buf.write('</g>');
      }
    }

    // 3. 建築物
    if (showBuildings && tileData.buildingPolygons.isNotEmpty) {
      buf.write('<g fill="${theme.svgBuildingFillHex}" stroke="${theme.svgBuildingBorderHex}" stroke-width="1.0">');
      for (final poly in tileData.buildingPolygons) {
        final ptsStr = _svgPolygonPoints(poly.rings.first);
        if (ptsStr.isNotEmpty) buf.write('<polygon points="$ptsStr"/>');
      }
      buf.write('</g>');
    }

    // 4. 路網
    if (tileData.roads.isNotEmpty) {
      buf.write('<g stroke="${theme.svgRoadMinorHex}" stroke-width="2.2" stroke-linecap="round" fill="none">');
      for (final road in tileData.roads) {
        final isMajor = road.kind == 'highway' || road.kind == 'major_road';
        if (!isMajor) {
          final ptsStr = _svgPolygonPoints(road.points);
          if (ptsStr.isNotEmpty) buf.write('<polyline points="$ptsStr"/>');
        }
      }
      buf.write('</g>');

      buf.write('<g stroke="${theme.svgRoadMajorHex}" stroke-width="4.0" stroke-linecap="round" fill="none">');
      for (final road in tileData.roads) {
        final isMajor = road.kind == 'highway' || road.kind == 'major_road';
        if (isMajor) {
          final ptsStr = _svgPolygonPoints(road.points);
          if (ptsStr.isNotEmpty) buf.write('<polyline points="$ptsStr"/>');
        }
      }
      buf.write('</g>');
    }

    // 5. 導航路線
    if (polyline.length >= 2) {
      final ptsStr = _svgPolygonPoints(polyline);
      if (ptsStr.isNotEmpty) {
        buf.write('<polyline points="$ptsStr" stroke="${theme.svgRouteOuterHex}" stroke-width="$thickness" stroke-linecap="round" stroke-linejoin="round" fill="none"/>');
        buf.write('<polyline points="$ptsStr" stroke="${theme.svgRouteInnerHex}" stroke-width="${thickness * 0.65}" stroke-linecap="round" stroke-linejoin="round" fill="none"/>');
      }
    }

    // 6. 路名標籤排版 (SVG 向量版)
    if (showRoadNames && tileData.roads.isNotEmpty) {
      _svgRoadNames(buf);
    }

    // 7. 自車箭頭 (紅色填滿)
    final cx = w / 2.0;
    final cy = h * anchorYRatio;
    final f = _fmt;
    buf.write('<g fill="${theme.svgMarkerOuterHex}"><polygon points="${f(cx)},${f(cy - 13.5)} ${f(cx + 9.75)},${f(cy + 9.75)} ${f(cx)},${f(cy + 3.75)} ${f(cx - 9.75)},${f(cy + 9.75)}"/></g>');

    if (kDebugMode) {
      final seqStr = getAndIncrementDebugSeq().toString().padLeft(2, '0');
      buf.write('<rect x="5" y="5" width="34" height="22" rx="3" fill="black" fill-opacity="0.6"/>');
      buf.write('<text x="8" y="21" fill="#00FF00" font-size="16" font-family="monospace" font-weight="bold">$seqStr</text>');
    }

    buf.write('</g></svg>');
    return buf.toString();
  }

  /// SVG 版無重疊路名標籤排版
  void _svgRoadNames(StringBuffer buf) {
    final vehicleScreen = Offset(
      screenSize.width / 2.0,
      screenSize.height * anchorYRatio,
    );

    final candidates = <_RoadLabelCandidate>[];
    final screenBounds = Rect.fromLTWH(0, 0, screenSize.width, screenSize.height);

    for (final road in tileData.roads) {
      if (road.name == null || road.name!.trim().isEmpty) continue;
      final screenPts = road.points
          .map((p) => toScreen(p))
          .whereType<Offset>()
          .toList();
      if (screenPts.length < 2) continue;

      for (int i = 0; i < screenPts.length - 1; i++) {
        final p1 = screenPts[i];
        final p2 = screenPts[i + 1];
        final segRect = Rect.fromPoints(p1, p2);
        if (!screenBounds.overlaps(segRect)) continue;

        final mid = Offset((p1.dx + p2.dx) / 2.0, (p1.dy + p2.dy) / 2.0);
        if (!screenBounds.contains(mid)) continue;

        final dist = (mid - vehicleScreen).distance;
        candidates.add(_RoadLabelCandidate(
          name: road.name!.trim(),
          screenPos: mid,
          distanceToVehicle: dist,
        ));
      }
    }

    candidates.sort((a, b) => a.distanceToVehicle.compareTo(b.distanceToVehicle));

    final vehicleObstacle = Rect.fromCenter(
      center: vehicleScreen,
      width: 48.0,
      height: 48.0,
    );
    final placedBoxes = <Rect>[vehicleObstacle];

    if (guidanceInfo != null) {
      final double marginH = max(6.0, screenSize.width * 0.025);
      final double marginT = max(6.0, screenSize.height * 0.025);
      final double cardWidth = screenSize.width - marginH * 2;
      final double cardHeight = min(64.0, max(48.0, screenSize.height * 0.22));
      final hudCardObstacle = Rect.fromLTWH(
        marginH - 2.0,
        marginT - 2.0,
        cardWidth + 4.0,
        cardHeight + 4.0,
      );
      placedBoxes.add(hudCardObstacle);
    }

    final placedRoadNames = <String>{};
    final f = _fmt;

    for (final cand in candidates) {
      if (placedRoadNames.contains(cand.name)) continue;

      final text = cand.name;
      double estimatedWidth = 12.0;
      for (final rune in text.runes) {
        estimatedWidth += rune > 255 ? 13.0 : 8.0;
      }
      final boxWidth = estimatedWidth;
      const boxHeight = 20.0;
      final boxRect = Rect.fromCenter(
        center: cand.screenPos,
        width: boxWidth,
        height: boxHeight,
      );

      if (boxRect.left < 4 ||
          boxRect.right > screenSize.width - 4 ||
          boxRect.top < 4 ||
          boxRect.bottom > screenSize.height - 4) {
        continue;
      }

      final collision = placedBoxes.any((b) => b.overlaps(boxRect.inflate(4.0)));
      if (collision) continue;

      placedBoxes.add(boxRect);
      placedRoadNames.add(cand.name);

      buf.write(
        '<rect x="${f(boxRect.left)}" y="${f(boxRect.top)}" width="${f(boxRect.width)}" height="${f(boxRect.height)}" rx="4" fill="${theme.svgLabelBgHex}" fill-opacity="${theme.svgLabelBgOpacity}" stroke="${theme.svgLabelBorderHex}" stroke-width="0.8"/>',
      );
      final escapedText = text
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;');
      buf.write(
        '<text x="${f(boxRect.center.dx)}" y="${f(boxRect.center.dy + 4.5)}" fill="${theme.svgLabelTextHex}" font-size="13" font-family="sans-serif" font-weight="bold" text-anchor="middle">$escapedText</text>',
      );
    }
  }

  // ── Internal Helpers ─────────────────────────────────────────────────────

  Path? _buildLinePath(List<GeoPoint> points) {
    if (points.length < 2) return null;
    Path? path;
    for (final pt in points) {
      final sc = toScreen(pt);
      if (sc == null) continue;
      if (path == null) {
        path = Path()..moveTo(sc.dx, sc.dy);
      } else {
        path.lineTo(sc.dx, sc.dy);
      }
    }
    return path;
  }

  Path? _buildPolygonPath(List<List<GeoPoint>> rings) {
    if (rings.isEmpty || rings.first.length < 3) return null;
    final path = Path()..fillType = PathFillType.evenOdd;

    for (final ring in rings) {
      bool first = true;
      for (final pt in ring) {
        final sc = toScreen(pt);
        if (sc == null) continue;
        if (first) {
          path.moveTo(sc.dx, sc.dy);
          first = false;
        } else {
          path.lineTo(sc.dx, sc.dy);
        }
      }
      path.close();
    }
    return path;
  }

  String _svgPolygonPoints(List<GeoPoint> points) {
    final f = _fmt;
    return points
        .map((p) => toScreen(p))
        .whereType<Offset>()
        .map((o) => '${f(o.dx)},${f(o.dy)}')
        .join(' ');
  }

  String Function(double) get _fmt => (double v) =>
      v.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
}

class _RoadLabelCandidate {
  final String name;
  final Offset screenPos;
  final double distanceToVehicle;

  _RoadLabelCandidate({
    required this.name,
    required this.screenPos,
    required this.distanceToVehicle,
  });
}
