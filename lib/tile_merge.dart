import 'dart:typed_data';

import 'projection3d.dart';
import 'road_tile_fetcher.dart';

/// 區域交界圖磚的合併工具。
///
/// 區域檔以多邊形裁切，同一個 (z, x, y) 圖磚可能同時存在於兩個檔案，
/// 且各自只含自己那一側的道路。合併時必須：
///  * 一條只存在於其中一個檔的道路要被畫出來；
///  * 兩個檔都有的道路與標註只畫一次；
///  * 結果不得依檔案的傳入順序而變；
///  * 成本與圖磚大小成線性，且只在多檔都收錄時才發生。

/// 把同一圖磚的多個版本排成與檔案順序無關的固定順序，並移除內容完全相同的版本。
///
/// 排序依序比較長度與位元組內容，因此只取決於圖磚內容。
List<Uint8List> canonicalTileVariants(Iterable<Uint8List> variants) {
  final sorted = variants.where((v) => v.isNotEmpty).toList();
  sorted.sort(_compareBytes);
  final result = <Uint8List>[];
  for (final v in sorted) {
    if (result.isEmpty || _compareBytes(result.last, v) != 0) result.add(v);
  }
  return result;
}

int _compareBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return a.length - b.length;
  for (int i = 0; i < a.length; i++) {
    final d = a[i] - b[i];
    if (d != 0) return d;
  }
  return 0;
}

/// 合併同一圖磚的多份已解析資料（[sources] 必須已是固定順序，見 [canonicalTileVariants]）。
///
/// 第一份資料完整保留；之後每一份只保留「先前各份沒有」的部分：
///  * 道路依 (kind, name, sortKey) 分類，以線段（兩端點座標，與方向無關）比對，
///    被先前資料覆蓋的線段被剪掉，剩下連續的線段保留成較短的折線。
///    兩個檔案各自簡化出的幾何可能差一個圖磚座標單位（約 0.6 m），因此端點完全相同，
///    或中點相距在約 1 m 內、方向幾乎平行且長度相近的線段，都視為同一段；
///  * 面與水線以完整幾何（類別、名稱、座標）比對，完全相同者視為重複。
/// 同一份資料內部的特徵一律不動，因此不會改變單一檔案原有的繪製結果。
MapTileData mergeTileSources(List<MapTileData> sources) {
  if (sources.isEmpty) return const MapTileData();
  if (sources.length == 1) return sources.first;

  final seenSegments = <_RoadClass, _SegmentIndex>{};
  final seenPolygons = <_PolygonClass, Set<String>>{
    _PolygonClass.water: <String>{},
    _PolygonClass.building: <String>{},
    _PolygonClass.landuse: <String>{},
  };
  final seenWaterLines = <String>{};

  final roads = <RoadFeature>[];
  final waterPolygons = <MapFeaturePolygon>[];
  final waterLines = <List<GeoPoint>>[];
  final buildingPolygons = <MapFeaturePolygon>[];
  final landusePolygons = <MapFeaturePolygon>[];

  for (int index = 0; index < sources.length; index++) {
    final source = sources[index];
    final isFirst = index == 0;

    // 本份資料新增的線段／幾何先暫存，整份處理完才併入「已見」集合，
    // 這樣同一份資料內部的重複特徵不會被誤剪。
    final pendingSegments = <_RoadClass, List<_Segment>>{};
    for (final road in source.roads) {
      final cls = _RoadClass(road.kind, road.name, road.sortKey);
      final seen = seenSegments[cls];
      final pending = pendingSegments.putIfAbsent(cls, () => <_Segment>[]);
      for (int i = 0; i + 1 < road.points.length; i++) {
        pending.add(_Segment.of(road.points[i], road.points[i + 1]));
      }
      if (isFirst || seen == null) {
        roads.add(road);
      } else {
        roads.addAll(_trimRoad(road, seen));
      }
    }
    pendingSegments.forEach((cls, segs) {
      final index = seenSegments.putIfAbsent(cls, _SegmentIndex.new);
      for (final seg in segs) {
        index.add(seg);
      }
    });

    _addNewPolygons(source.waterPolygons, seenPolygons[_PolygonClass.water]!,
        waterPolygons, isFirst);
    _addNewPolygons(source.buildingPolygons,
        seenPolygons[_PolygonClass.building]!, buildingPolygons, isFirst);
    _addNewPolygons(source.landusePolygons,
        seenPolygons[_PolygonClass.landuse]!, landusePolygons, isFirst);

    final pendingLines = <String>{};
    for (final line in source.waterLines) {
      final key = _pointsKey(line, canonicalDirection: true);
      pendingLines.add(key);
      if (isFirst || !seenWaterLines.contains(key)) waterLines.add(line);
    }
    seenWaterLines.addAll(pendingLines);
  }

  return MapTileData(
    waterPolygons: waterPolygons,
    waterLines: waterLines,
    buildingPolygons: buildingPolygons,
    landusePolygons: landusePolygons,
    roads: roads,
  );
}

void _addNewPolygons(
  List<MapFeaturePolygon> source,
  Set<String> seen,
  List<MapFeaturePolygon> out,
  bool isFirst,
) {
  final pending = <String>{};
  for (final polygon in source) {
    final key = _polygonKey(polygon);
    pending.add(key);
    if (isFirst || !seen.contains(key)) out.add(polygon);
  }
  seen.addAll(pending);
}

/// 把 [road] 中已被 [covered] 覆蓋的線段剪掉，回傳剩下的連續折線（可能為空）。
List<RoadFeature> _trimRoad(RoadFeature road, _SegmentIndex covered) {
  final points = road.points;
  if (points.length < 2) return <RoadFeature>[road];

  final keep = List<bool>.generate(
    points.length - 1,
    (i) => !covered.covers(_Segment.of(points[i], points[i + 1])),
  );
  if (!keep.contains(false)) return <RoadFeature>[road];

  final result = <RoadFeature>[];
  int i = 0;
  while (i < keep.length) {
    if (!keep[i]) {
      i++;
      continue;
    }
    int j = i;
    while (j < keep.length && keep[j]) {
      j++;
    }
    result.add(RoadFeature(
      points: points.sublist(i, j + 1),
      name: road.name,
      kind: road.kind,
      sortKey: road.sortKey,
    ));
    i = j;
  }
  return result;
}

/// 座標量化為 1e-7 度（約 1 cm）。相同來源座標解碼後的數值完全相同，量化只是防呆。
int _q(double v) => (v * 1e7).round();

class _RoadClass {
  final String? kind;
  final String? name;
  final int sortKey;
  const _RoadClass(this.kind, this.name, this.sortKey);

  @override
  bool operator ==(Object other) =>
      other is _RoadClass &&
      other.kind == kind &&
      other.name == name &&
      other.sortKey == sortKey;

  @override
  int get hashCode => Object.hash(kind, name, sortKey);
}

/// 與方向無關的線段（兩端點排序後比對）。座標為量化後的整數（1e-7 度）。
class _Segment {
  final int lat1, lon1, lat2, lon2;
  const _Segment._(this.lat1, this.lon1, this.lat2, this.lon2);

  factory _Segment.of(GeoPoint a, GeoPoint b) {
    final alat = _q(a.lat),
        alon = _q(a.lon),
        blat = _q(b.lat),
        blon = _q(b.lon);
    final aFirst = alat < blat || (alat == blat && alon <= blon);
    return aFirst
        ? _Segment._(alat, alon, blat, blon)
        : _Segment._(blat, blon, alat, alon);
  }

  int get midLat => (lat1 + lat2) ~/ 2;
  int get midLon => (lon1 + lon2) ~/ 2;
  int get dLat => lat2 - lat1;
  int get dLon => lon2 - lon1;

  @override
  bool operator ==(Object other) =>
      other is _Segment &&
      other.lat1 == lat1 &&
      other.lon1 == lon1 &&
      other.lat2 == lat2 &&
      other.lon2 == lon2;

  @override
  int get hashCode => Object.hash(lat1, lon1, lat2, lon2);
}

/// 中點容差（量化單位，100 = 1e-5 度，約 1.1 m）。
const int _midpointTolerance = 100;
const int _cellSize = 2 * _midpointTolerance;

/// 已見線段的索引：先比對完全相同的線段，再比對網格內中點相近的線段。
class _SegmentIndex {
  final Set<_Segment> _exact = <_Segment>{};
  final Map<(int, int), List<_Segment>> _grid = <(int, int), List<_Segment>>{};

  void add(_Segment s) {
    if (!_exact.add(s)) return;
    _grid.putIfAbsent(_cell(s.midLat, s.midLon), () => <_Segment>[]).add(s);
  }

  bool covers(_Segment s) {
    if (_exact.contains(s)) return true;
    final (cy, cx) = _cell(s.midLat, s.midLon);
    for (int dy = -1; dy <= 1; dy++) {
      for (int dx = -1; dx <= 1; dx++) {
        final bucket = _grid[(cy + dy, cx + dx)];
        if (bucket == null) continue;
        for (final o in bucket) {
          if (_sameSegment(o, s)) return true;
        }
      }
    }
    return false;
  }

  static (int, int) _cell(int lat, int lon) =>
      ((lat / _cellSize).floor(), (lon / _cellSize).floor());
}

/// 兩線段中點相距在容差內、方向幾乎平行、長度相差不到一倍。
///
/// 長度條件避免「一條很短的線段剛好落在一條長線段中點」而把整條長路剪掉。
bool _sameSegment(_Segment a, _Segment b) {
  if ((a.midLat - b.midLat).abs() > _midpointTolerance ||
      (a.midLon - b.midLon).abs() > _midpointTolerance) {
    return false;
  }
  final la = (a.dLat * a.dLat + a.dLon * a.dLon).toDouble();
  final lb = (b.dLat * b.dLat + b.dLon * b.dLon).toDouble();
  if (la == 0 || lb == 0) return false;
  final ratio = la / lb; // ratio of squared lengths
  if (ratio > 4.0 || ratio < 0.25) return false;
  final cross = (a.dLat * b.dLon - a.dLon * b.dLat).toDouble();
  // sin(angle)^2 < 0.01  (about 5.7 degrees)
  return cross * cross < 0.01 * la * lb;
}

enum _PolygonClass { water, building, landuse }

String _pointsKey(List<GeoPoint> points, {bool canonicalDirection = false}) {
  final coords = <String>[for (final p in points) '${_q(p.lat)},${_q(p.lon)}'];
  if (canonicalDirection && coords.length > 1) {
    final reversed = coords.reversed.toList();
    if (reversed.join(';').compareTo(coords.join(';')) < 0) {
      return reversed.join(';');
    }
  }
  return coords.join(';');
}

String _polygonKey(MapFeaturePolygon polygon) {
  final rings = polygon.rings.map((r) => _pointsKey(r)).join('|');
  return '${polygon.kind}\u0001${polygon.name}\u0001$rings';
}
