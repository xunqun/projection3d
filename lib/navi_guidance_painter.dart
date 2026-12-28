import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'navi_guidance_info.dart';

/// 導航指引 Canvas 繪製器 (Navigation Guidance Painter)
///
/// 負責將導航轉彎圖示、距離、路名及抵達預估資訊疊加繪製於 2D/3D 影像上方。
class NaviGuidancePainter {
  /// 繪製導航指引疊加卡片
  static void drawNaviGuidance(
    Canvas canvas,
    Size size,
    NaviGuidanceInfo info, {
    bool isDarkTheme = true,
  }) {
    if (size.width <= 0 || size.height <= 0) return;

    // 1. 卡片佈局幾何計算 (自適應縮放)
    final double marginH = max(6.0, size.width * 0.025);
    final double marginT = max(6.0, size.height * 0.025);
    final double cardWidth = size.width - marginH * 2;
    
    // 依螢幕高度微調卡片高度 (預設約 50 ~ 58px)
    final double cardHeight = min(62.0, max(46.0, size.height * 0.20));
    final double cardLeft = marginH;
    final double cardTop = marginT;
    final double cardRight = cardLeft + cardWidth;
    final double cardBottom = cardTop + cardHeight;

    final cardRect = Rect.fromLTRB(cardLeft, cardTop, cardRight, cardBottom);
    final cardRRect = RRect.fromRectAndRadius(cardRect, const Radius.circular(8.0));

    // 2. 繪製半透明背景卡片與邊框
    final bgPaint = Paint()
      ..color = isDarkTheme
          ? const Color(0xE61A1614) // 暖深灰半透明
          : const Color(0xF2FFFFFF) // 暖白半透明
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = isDarkTheme
          ? const Color(0x33E7E5E4) // 微細暖灰邊框
          : const Color(0xFFE2E8F0) // 淺灰邊框
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    canvas.drawRRect(cardRRect, bgPaint);
    canvas.drawRRect(cardRRect, borderPaint);

    // 3. 左側獨立欄 (Left Icon Column) - 圖示垂直與水平居中
    final double iconColWidth = min(54.0, max(44.0, cardHeight * 0.90));
    final double iconSize = min(32.0, max(24.0, cardHeight * 0.55));
    final double iconLeft = cardLeft + (iconColWidth - iconSize) / 2.0;
    final double iconTop = cardTop + (cardHeight - iconSize) / 2.0;
    final iconRect = Rect.fromLTWH(iconLeft, iconTop, iconSize, iconSize);

    // 文字與品牌色彩定義
    final primaryTextColor = isDarkTheme ? const Color(0xFFFFFBF8) : const Color(0xFF1C1917);
    final secondaryTextColor = isDarkTheme ? const Color(0xFFA3968F) : const Color(0xFF57534E);
    final accentColor = isDarkTheme ? const Color(0xFFEAB308) : const Color(0xFFD97706);

    // 抗強光微陰影 (提升日光直射下的文字邊緣銳利度)
    final textShadows = isDarkTheme
        ? const [Shadow(color: Color(0x80000000), offset: Offset(0, 1), blurRadius: 2.0)]
        : const [Shadow(color: Color(0x26000000), offset: Offset(0, 0.5), blurRadius: 1.0)];

    // 繪製微細垂直分隔線 (左欄圖示與右欄文字區隔)
    final dividerPaint = Paint()
      ..color = isDarkTheme ? const Color(0x26E7E5E4) : const Color(0x26000000)
      ..strokeWidth = 1.0;
    final double dividerX = cardLeft + iconColWidth;
    canvas.drawLine(
      Offset(dividerX, cardTop + 8.0),
      Offset(dividerX, cardBottom - 8.0),
      dividerPaint,
    );

    // 繪製導航圖示 (使用品牌琥珀主色建立視覺錨點)
    if (info.iconPicture != null) {
      canvas.saveLayer(
        iconRect.inflate(2.0),
        Paint()..colorFilter = ColorFilter.mode(accentColor, BlendMode.srcIn),
      );
      canvas.translate(iconRect.left, iconRect.top);
      // SVG 通常以 80x80 為基準 viewBox，進行等比例縮放
      const double baseSvgSize = 80.0;
      final double scale = iconSize / baseSvgSize;
      canvas.scale(scale, scale);
      canvas.drawPicture(info.iconPicture!);
      canvas.restore();
    } else if (info.iconImage != null) {
      final src = Rect.fromLTWH(
        0,
        0,
        info.iconImage!.width.toDouble(),
        info.iconImage!.height.toDouble(),
      );
      canvas.drawImageRect(info.iconImage!, src, iconRect, Paint()..isAntiAlias = true);
    } else {
      // Fallback: 若尚未取得 Picture 則繪製幾何導航箭頭 (琥珀色)
      final arrowPaint = Paint()
        ..color = accentColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final arrowPath = Path();
      final cx = iconRect.center.dx;
      final top = iconRect.top + 2.0;
      final bottom = iconRect.bottom - 2.0;
      final left = iconRect.left + 3.0;
      final right = iconRect.right - 3.0;
      final midY = (top + bottom) / 2.0;

      arrowPath.moveTo(cx, top);
      arrowPath.lineTo(right, midY);
      arrowPath.lineTo(cx + 2.5, midY);
      arrowPath.lineTo(cx + 2.5, bottom);
      arrowPath.lineTo(cx - 2.5, bottom);
      arrowPath.lineTo(cx - 2.5, midY);
      arrowPath.lineTo(left, midY);
      arrowPath.close();

      canvas.drawPath(arrowPath, arrowPaint);
    }

    // 4. 右側資訊區域 (Right Text Column)
    final double rightColLeft = dividerX + 10.0;
    final double rightColRight = cardRight - 10.0;
    final double rightColWidth = max(20.0, rightColRight - rightColLeft);

    // ── 第一列 (Row 1: 轉彎距離 + 路名) ──
    final double distanceFontSize = max(13.0, min(16.0, cardHeight * 0.30));
    final distanceStyle = TextStyle(
      color: primaryTextColor,
      fontSize: distanceFontSize,
      fontWeight: FontWeight.w800, // 特粗強調
      fontFamily: 'sans-serif',
      shadows: textShadows,
      fontFeatures: const [ui.FontFeature.tabularFigures()], // 平穩等寬數字
    );

    final distancePainter = TextPainter(
      text: TextSpan(text: info.turnDistance, style: distanceStyle),
      textDirection: TextDirection.ltr,
    );
    distancePainter.layout();

    final double maxRoadWidth = max(
      20.0,
      rightColWidth - (info.turnDistance.isNotEmpty ? (distancePainter.width + 10.0) : 0.0),
    );

    double roadFontSize = distanceFontSize;
    TextPainter roadPainter = _createRoadPainter(
      info.roadName,
      primaryTextColor,
      roadFontSize,
      maxRoadWidth,
      textShadows,
    );

    // 若字級較大且溢出，嘗試微調降一級字級
    if (roadPainter.didExceedMaxLines && roadFontSize > 13.0) {
      roadFontSize = 13.0;
      roadPainter = _createRoadPainter(
        info.roadName,
        primaryTextColor,
        roadFontSize,
        maxRoadWidth,
        textShadows,
      );
    }

    final double row1Height = max(distancePainter.height, roadPainter.height);

    // ── 第二列 (Row 2: 旅程狀態 剩餘時間 • 剩餘距離 • ETA) ──
    final bottomText = info.bottomInfoText;
    TextPainter? bottomPainter;
    double row2Height = 0.0;
    if (bottomText.isNotEmpty) {
      final double bottomFontSize = max(10.5, min(12.5, cardHeight * 0.22));
      final bottomStyle = TextStyle(
        color: secondaryTextColor,
        fontSize: bottomFontSize,
        fontWeight: FontWeight.w500,
        fontFamily: 'sans-serif',
        shadows: textShadows,
        fontFeatures: const [ui.FontFeature.tabularFigures()], // 平穩等寬數字
      );

      bottomPainter = TextPainter(
        text: TextSpan(text: bottomText, style: bottomStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '...',
      );
      bottomPainter.layout(maxWidth: rightColWidth);
      row2Height = bottomPainter.height;
    }

    // ── 垂直整體居中對齊計算 ──
    const double rowSpacing = 3.0;
    final double totalTextHeight = row1Height + (bottomPainter != null ? (rowSpacing + row2Height) : 0.0);
    final double contentStartY = cardTop + (cardHeight - totalTextHeight) / 2.0;

    // 繪製第一列 (Row 1)
    final double row1Y = contentStartY;
    if (info.turnDistance.isNotEmpty) {
      final double distY = row1Y + (row1Height - distancePainter.height) / 2.0;
      distancePainter.paint(canvas, Offset(rightColLeft, distY));
    }

    final double roadX = rightColLeft + (info.turnDistance.isNotEmpty ? (distancePainter.width + 10.0) : 0.0);
    final double roadY = row1Y + (row1Height - roadPainter.height) / 2.0;
    roadPainter.paint(canvas, Offset(roadX, roadY));

    // 繪製第二列 (Row 2)
    if (bottomPainter != null) {
      final double row2Y = row1Y + row1Height + rowSpacing;
      bottomPainter.paint(canvas, Offset(rightColLeft, row2Y));
    }
  }

  static TextPainter _createRoadPainter(
    String roadName,
    Color color,
    double fontSize,
    double maxWidth,
    List<Shadow> shadows,
  ) {
    final style = TextStyle(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600, // 中粗清晰
      fontFamily: 'sans-serif',
      shadows: shadows,
    );

    final painter = TextPainter(
      text: TextSpan(text: roadName, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    );
    painter.layout(maxWidth: maxWidth);
    return painter;
  }
}
