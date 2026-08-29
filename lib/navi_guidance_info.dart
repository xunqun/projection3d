import 'dart:ui' as ui;

/// 導航指引資訊模型 (Navigation Guidance Info)
///
/// 封裝導航進行中需疊加於地圖影像上方的即時指示資訊。
class NaviGuidanceInfo {
  /// 導航轉彎向量圖示 (由 anw_connect 預載之 ui.Picture)
  final ui.Picture? iconPicture;

  /// 導航轉彎點陣圖示 (備用)
  final ui.Image? iconImage;

  /// 距離下一個轉彎點之剩餘距離 (例如: "70 公尺"、"1.2 公里")
  final String turnDistance;

  /// 即將轉入之目標道路名稱 (例如: "大同路二段"、"目的地")
  final String roadName;

  /// 抵達目的地剩餘時間 (例如: "17 分"、"1 時 15 分")
  final String remainingTime;

  /// 抵達目的地剩餘總里程 (例如: "6.9公里")
  final String destinationDistance;

  /// 預計抵達時間 (例如: "13 : 28")
  final String eta;

  /// 自訂底部整行文字 (若未提供則自動組合 remainingTime • destinationDistance • eta)
  final String? customBottomInfo;

  const NaviGuidanceInfo({
    this.iconPicture,
    this.iconImage,
    required this.turnDistance,
    required this.roadName,
    required this.remainingTime,
    required this.destinationDistance,
    required this.eta,
    this.customBottomInfo,
  });

  /// 組合底部輔助資訊字串
  String get bottomInfoText {
    if (customBottomInfo != null && customBottomInfo!.isNotEmpty) {
      return customBottomInfo!;
    }
    final parts = <String>[];
    if (remainingTime.isNotEmpty) parts.add(remainingTime);
    if (destinationDistance.isNotEmpty) parts.add(destinationDistance);
    if (eta.isNotEmpty) parts.add(eta);
    return parts.join(' • ');
  }
}
