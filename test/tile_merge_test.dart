import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:projection3d/offline_tile_archive.dart';
import 'package:projection3d/projection3d.dart';
import 'package:projection3d/road_tile_fetcher.dart';
import 'package:projection3d/tile_merge.dart';

// ── Minimal MVT writer ─────────────────────────────────────────────────────

void _varint(List<int> out, int value) {
  var v = value;
  while ((v & ~0x7F) != 0) {
    out.add((v & 0x7F) | 0x80);
    v >>= 7;
  }
  out.add(v & 0x7F);
}

void _string(List<int> out, String s) {
  final b = utf8.encode(s);
  _varint(out, b.length);
  out.addAll(b);
}

int _zigzag(int v) => (v << 1) ^ (v >> 63);

/// Geometry commands for one line: MoveTo first point, LineTo the rest (tile units).
List<int> _lineCmds(List<(int, int)> pts) {
  final cmds = <int>[
    (1 & 0x7) | (1 << 3),
    _zigzag(pts.first.$1),
    _zigzag(pts.first.$2)
  ];
  cmds.add((2 & 0x7) | ((pts.length - 1) << 3));
  for (int i = 1; i < pts.length; i++) {
    cmds.add(_zigzag(pts[i].$1 - pts[i - 1].$1));
    cmds.add(_zigzag(pts[i].$2 - pts[i - 1].$2));
  }
  return cmds;
}

/// Geometry commands for one closed ring.
List<int> _ringCmds(List<(int, int)> pts) =>
    [..._lineCmds(pts), (7 & 0x7) | (1 << 3)];

class _Feature {
  final int geomType; // 2 = line, 3 = polygon
  final List<int> cmds;
  final Map<String, String> tags;
  const _Feature(this.geomType, this.cmds, this.tags);
}

_Feature _road(List<(int, int)> pts, {String? name, String kind = 'primary'}) =>
    _Feature(
        2, _lineCmds(pts), {'class': kind, if (name != null) 'name': name});

_Feature _polygon(List<(int, int)> ring,
        {String kind = 'residential', String? name}) =>
    _Feature(
        3, _ringCmds(ring), {'class': kind, if (name != null) 'name': name});

Uint8List _layer(String layerName, List<_Feature> features) {
  final keys = <String>[];
  final values = <String>[];
  int idx(List<String> list, String v) {
    final i = list.indexOf(v);
    if (i >= 0) return i;
    list.add(v);
    return list.length - 1;
  }

  final lb = <int>[];
  lb.add((1 << 3) | 2);
  _string(lb, layerName);

  for (final f in features) {
    final tagIdx = <int>[];
    f.tags.forEach((k, v) {
      tagIdx.add(idx(keys, k));
      tagIdx.add(idx(values, v));
    });
    final fb = <int>[];
    if (tagIdx.isNotEmpty) {
      final tb = <int>[];
      for (final t in tagIdx) {
        _varint(tb, t);
      }
      fb.add((2 << 3) | 2);
      _varint(fb, tb.length);
      fb.addAll(tb);
    }
    fb.add((3 << 3) | 0);
    _varint(fb, f.geomType);
    final gb = <int>[];
    for (final c in f.cmds) {
      _varint(gb, c);
    }
    fb.add((4 << 3) | 2);
    _varint(fb, gb.length);
    fb.addAll(gb);
    lb.add((2 << 3) | 2);
    _varint(lb, fb.length);
    lb.addAll(fb);
  }
  for (final k in keys) {
    lb.add((3 << 3) | 2);
    _string(lb, k);
  }
  for (final v in values) {
    final vb = <int>[(1 << 3) | 2];
    _string(vb, v);
    lb.add((4 << 3) | 2);
    _varint(lb, vb.length);
    lb.addAll(vb);
  }
  lb.add((5 << 3) | 0);
  _varint(lb, 4096);
  lb.add((15 << 3) | 0);
  _varint(lb, 2);

  final out = <int>[(3 << 3) | 2];
  _varint(out, lb.length);
  out.addAll(lb);
  return Uint8List.fromList(out);
}

Uint8List _tile({
  List<_Feature> roads = const [],
  List<_Feature> water = const [],
  List<_Feature> buildings = const [],
}) {
  return Uint8List.fromList([
    if (roads.isNotEmpty) ..._layer('transportation', roads),
    if (water.isNotEmpty) ..._layer('water', water),
    if (buildings.isNotEmpty) ..._layer('building', buildings),
  ]);
}

// ── Helpers to inspect the result ──────────────────────────────────────────

/// Every drawn road segment as "kind|name|a-b" (direction-free), with multiplicity.
List<String> _drawnSegments(MapTileData data) {
  final out = <String>[];
  for (final r in data.roads) {
    for (int i = 0; i + 1 < r.points.length; i++) {
      final a =
          '${r.points[i].lat.toStringAsFixed(7)},${r.points[i].lon.toStringAsFixed(7)}';
      final b =
          '${r.points[i + 1].lat.toStringAsFixed(7)},${r.points[i + 1].lon.toStringAsFixed(7)}';
      out.add('${r.kind}|${r.name}|${a.compareTo(b) <= 0 ? '$a-$b' : '$b-$a'}');
    }
  }
  out.sort();
  return out;
}

void main() {
  late Directory tempDir;
  const z = 14, tx = 14552, ty = 6451;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tile_merge_test_');
    RoadTileFetcher.cacheDirectoryOverride = tempDir;
    RoadTileFetcher.clearMemoryCache();
    RoadTileFetcher.setOfflineArchive(null);
  });

  tearDown(() async {
    RoadTileFetcher.cacheDirectoryOverride = null;
    RoadTileFetcher.clearMemoryCache();
    RoadTileFetcher.setOfflineArchive(null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<CompactMvtArchive> region(
      String file, Map<String, Uint8List> tiles) async {
    final f = File('${tempDir.path}/$file.mvta')
      ..writeAsBytesSync(CompactMvtArchive.buildArchive(tiles,
          formatVersion: CompactMvtArchive.version2));
    return CompactMvtArchive.fromFile(f);
  }

  Future<MapTileData> fetch(List<OfflineTileArchive> archives) async {
    RoadTileFetcher.clearMemoryCache();
    final (data, ok) = await RoadTileFetcher.fetchNearbyTileData(
      35.69,
      139.75,
      zoom: 14,
      sourceMode: TileSourceMode.offlineOnly,
      customArchive: CompositeOfflineTileArchive(archives),
    );
    expect(ok, isTrue);
    return data;
  }

  group('canonicalTileVariants', () {
    test('sorts by content and drops identical and empty variants', () {
      final a = Uint8List.fromList([1, 2, 3]);
      final b = Uint8List.fromList([1, 2, 4]);
      final c = Uint8List.fromList([9]);
      final r1 = canonicalTileVariants([
        b,
        a,
        Uint8List(0),
        Uint8List.fromList([1, 2, 3]),
        c
      ]);
      final r2 = canonicalTileVariants([c, a, b]);
      expect(
          r1.map((e) => e.toList()).toList(),
          equals([
            [9],
            [1, 2, 3],
            [1, 2, 4]
          ]));
      expect(r2.map((e) => e.toList()).toList(),
          equals(r1.map((e) => e.toList()).toList()));
    });
  });

  group('border tile merge', () {
    final shared = _road([(100, 100), (500, 100), (900, 100)], name: '国道1号');
    final onlyWest = _road([(100, 400), (600, 400)], name: '西通り');
    final onlyEast = _road([(1000, 700), (1500, 700)], name: '東通り');

    test('a road that exists in only one file is drawn', () async {
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [shared, onlyWest])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [shared, onlyEast])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      final names = data.roads.map((r) => r.name).toList()..sort();
      expect(names, equals(['国道1号', '東通り', '西通り']));
    });

    test('a road present in both files is drawn once (road and label)',
        () async {
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [shared, onlyWest])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [shared, onlyEast])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      expect(data.roads.where((r) => r.name == '国道1号'), hasLength(1));
      final segments = _drawnSegments(data);
      expect(segments.toSet().length, equals(segments.length),
          reason: 'no segment drawn twice');
    });

    test('overlapping runs of the same road are trimmed to one copy', () async {
      // West has p0..p3, east has p2..p5 of the same road: p2-p3 is in both.
      final p = [
        (100, 900),
        (400, 900),
        (800, 900),
        (1200, 900),
        (1600, 900),
        (2000, 900)
      ];
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [_road(p.sublist(0, 4), name: '長い道')])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [_road(p.sublist(2), name: '長い道')])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      final single = await fetch([
        await region('all', {
          '$z/$tx/$ty': _tile(roads: [_road(p, name: '長い道')])
        })
      ]);
      expect(_drawnSegments(data), equals(_drawnSegments(single)));
      expect(_drawnSegments(data), hasLength(5));
    });

    test('result does not depend on the order of the files', () async {
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [
          shared,
          onlyWest
        ], water: [
          _polygon([(0, 0), (300, 0), (300, 300), (0, 300)],
              kind: 'lake', name: '湖'),
        ])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [
          shared,
          onlyEast
        ], water: [
          _polygon([(0, 0), (300, 0), (300, 300), (0, 300)],
              kind: 'lake', name: '湖'),
        ])
      });
      final third = await region('third', {
        '$z/$tx/$ty': _tile(roads: [
          _road([(100, 100), (500, 100)], name: '国道1号'),
          _road([(1000, 1000), (1100, 1000)], name: '南通り'),
        ])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
        await third.close();
      });

      final orders = <List<OfflineTileArchive>>[
        [west, east, third],
        [east, west, third],
        [third, east, west],
        [west, third, east],
      ];
      List<String>? expected;
      for (final order in orders) {
        final data = await fetch(order);
        final segments = _drawnSegments(data);
        expected ??= segments;
        expect(segments, equals(expected));
        expect(data.waterPolygons, hasLength(1));
        expect(segments.toSet().length, equals(segments.length));
      }
    });

    test(
        'identical polygons and water lines are drawn once, different ones are kept',
        () async {
      final lake = _polygon([(0, 0), (300, 0), (300, 300), (0, 300)],
          kind: 'lake', name: '湖');
      final pond = _polygon([(600, 600), (700, 600), (700, 700), (600, 700)],
          kind: 'pond');
      final house = _polygon([(900, 900), (950, 900), (950, 950), (900, 950)],
          kind: 'house');
      final west = await region('west', {
        '$z/$tx/$ty': _tile(water: [lake], buildings: [house])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(water: [lake, pond], buildings: [house])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      expect(data.waterPolygons, hasLength(2));
      expect(data.buildingPolygons, hasLength(1));
    });

    test(
        'same geometry with a different name or class is not treated as a duplicate',
        () async {
      final pts = [(100, 100), (800, 100)];
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [_road(pts, name: 'A通り')])
      });
      final east = await region('east', {
        '$z/$tx/$ty':
            _tile(roads: [_road(pts, name: 'B通り'), _road(pts, kind: 'trunk')])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      expect(data.roads, hasLength(3));
    });

    test('features inside one file are never trimmed against each other',
        () async {
      final pts = [(100, 100), (800, 100)];
      final west = await region('west', {
        '$z/$tx/$ty':
            _tile(roads: [_road(pts, name: 'A'), _road(pts, name: 'A')])
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [
          _road([(100, 300), (800, 300)], name: 'B')
        ])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      expect(data.roads.where((r) => r.name == 'A'), hasLength(2));
    });

    test(
        'the same road simplified one tile unit apart in the two files is drawn once',
        () async {
      // Each file simplifies its own geometry, so a shared road can differ by one
      // tile unit (about 0.6 m at z14).
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [
          _road([(100, 100), (500, 100), (900, 100)], name: '県道')
        ]),
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [
          _road([(101, 101), (501, 99), (901, 100)], name: '県道')
        ]),
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      expect(data.roads.where((r) => r.name == '県道'), hasLength(1));
    });

    test(
        'a parallel road a few metres away and a short stub on a long road are kept',
        () async {
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [
          _road([(100, 100), (900, 100)], name: '県道'),
        ]),
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [
          // 10 tile units (about 6 m) away: a separate carriageway, not the same road
          _road([(100, 110), (900, 110)], name: '県道'),
          // tiny segment whose midpoint sits on the long road's midpoint
          _road([(498, 100), (502, 100)], name: '県道'),
        ]),
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final data = await fetch([west, east]);
      // the parallel road is kept whole, the stub lies on the long road and is not a new road
      expect(data.roads.where((r) => r.name == '県道').length,
          greaterThanOrEqualTo(2));
      final long = data.roads.where((r) =>
          r.points.length == 2 &&
          (r.points.last.lon - r.points.first.lon).abs() > 0.001);
      expect(long.length, equals(2), reason: 'both long roads stay');
    });

    test('identical tiles in two files merge to a single copy', () async {
      final tile = _tile(roads: [shared, onlyWest]);
      final a = await region('a', {'$z/$tx/$ty': tile});
      final b = await region('b', {'$z/$tx/$ty': tile});
      addTearDown(() async {
        await a.close();
        await b.close();
      });

      final data = await fetch([a, b]);
      expect(data.roads, hasLength(2));
    });

    test('a tile in one file only is read once, and a merged tile is cached',
        () async {
      final west = await region('west', {
        '$z/$tx/$ty': _tile(roads: [shared]),
        '$z/${tx + 1}/$ty': _tile(roads: [onlyWest]),
      });
      final east = await region('east', {
        '$z/$tx/$ty': _tile(roads: [onlyEast])
      });
      addTearDown(() async {
        await west.close();
        await east.close();
      });

      final counting =
          _CountingArchive(CompositeOfflineTileArchive([west, east]));
      RoadTileFetcher.clearMemoryCache();
      final first = await RoadTileFetcher.fetchNearbyTileData(35.69, 139.75,
          zoom: 14,
          sourceMode: TileSourceMode.offlineOnly,
          customArchive: counting);
      final readsAfterFirst = counting.variantCalls;
      expect(readsAfterFirst, equals(2),
          reason: 'two stored tiles in the 3x3 window, each read once');
      final second = await RoadTileFetcher.fetchNearbyTileData(35.69, 139.75,
          zoom: 14,
          sourceMode: TileSourceMode.offlineOnly,
          customArchive: counting);

      expect(first.$1.roads.length, equals(second.$1.roads.length));
      expect(counting.variantCalls, equals(readsAfterFirst),
          reason: 'warm cache must not read the archives again');
    });
  });

  group('swapping the archive while a tile is being read', () {
    test('a read that started before the swap is not cached', () async {
      final oldRoad = _road([(100, 100), (900, 100)], name: '旧道');
      final newRoad = _road([(100, 500), (900, 500)], name: '新道');
      final oldFile = await region('old', {
        '$z/$tx/$ty': _tile(roads: [oldRoad])
      });
      final newFile = await region('new', {
        '$z/$tx/$ty': _tile(roads: [newRoad])
      });
      addTearDown(() async {
        await oldFile.close();
        await newFile.close();
      });

      final gate = Completer<void>();
      final slowOld = _GatedArchive(oldFile, gate.future);
      RoadTileFetcher.setOfflineArchive(slowOld);

      // a read from the old files is in flight ...
      final inFlight = RoadTileFetcher.fetchNearbyTileData(35.69, 139.75,
          zoom: 14, sourceMode: TileSourceMode.offlineOnly);
      await Future<void>.delayed(Duration.zero);
      expect(slowOld.waiting, isTrue, reason: 'the read must be in flight');

      // ... while the files are swapped (what the map store does on import, delete and reload)
      RoadTileFetcher.setOfflineArchive(newFile);
      RoadTileFetcher.clearMemoryCache();
      gate.complete();
      final stale = await inFlight;
      expect(stale.$1.roads.map((r) => r.name), contains('旧道'),
          reason: 'its own caller still gets what it read');

      // the next draw uses the new files and must not see the old tile from the cache
      final fresh = await RoadTileFetcher.fetchNearbyTileData(35.69, 139.75,
          zoom: 14, sourceMode: TileSourceMode.offlineOnly);
      expect(fresh.$1.roads.map((r) => r.name).toList(), equals(['新道']));
    });
  });

  group('mergeTileSources', () {
    test('a single source is returned unchanged, none gives an empty tile', () {
      const empty = MapTileData();
      expect(mergeTileSources(const []).isEmpty, isTrue);
      expect(identical(mergeTileSources([empty]), empty), isTrue);
    });

    test(
        'trims only the covered segments and keeps the rest as separate polylines',
        () {
      GeoPoint g(double lat, double lon) => GeoPoint(lat, lon);
      final a = MapTileData(roads: [
        RoadFeature(points: [g(1, 1), g(1, 2), g(1, 3)], name: 'R', kind: 'k'),
      ]);
      final b = MapTileData(roads: [
        // covered segment in the middle (reversed direction), uncovered on both sides
        RoadFeature(
            points: [g(1, 0), g(1, 1), g(1, 2), g(1, 3), g(1, 4)],
            name: 'R',
            kind: 'k'),
      ]);
      final merged = mergeTileSources([a, b]);
      expect(merged.roads, hasLength(3));
      expect(merged.roads[1].points.map((p) => p.lon).toList(),
          equals([0.0, 1.0]));
      expect(merged.roads[2].points.map((p) => p.lon).toList(),
          equals([3.0, 4.0]));
    });
  });
}

/// Counts getTileVariants calls for tiles the archives hold (those cause disk reads).
class _CountingArchive implements OfflineTileArchive {
  final OfflineTileArchive inner;
  int variantCalls = 0;
  _CountingArchive(this.inner);

  @override
  Future<Uint8List?> getTile(int z, int x, int y) => inner.getTile(z, x, y);

  @override
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) {
    if (inner.containsTile(z, x, y)) variantCalls++;
    return inner.getTileVariants(z, x, y);
  }

  @override
  bool containsTile(int z, int x, int y) => inner.containsTile(z, x, y);

  @override
  int get tileCount => inner.tileCount;

  @override
  List<String> get allTileKeys => inner.allTileKeys;

  @override
  Future<void> close() => inner.close();
}

/// Holds every tile read until [gate] completes (a read that is still running during a swap).
class _GatedArchive implements OfflineTileArchive {
  final OfflineTileArchive inner;
  final Future<void> gate;
  bool waiting = false;
  _GatedArchive(this.inner, this.gate);

  @override
  Future<Uint8List?> getTile(int z, int x, int y) => inner.getTile(z, x, y);

  @override
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) async {
    waiting = true;
    await gate;
    return inner.getTileVariants(z, x, y);
  }

  @override
  bool containsTile(int z, int x, int y) => inner.containsTile(z, x, y);

  @override
  int get tileCount => inner.tileCount;

  @override
  List<String> get allTileKeys => inner.allTileKeys;

  @override
  Future<void> close() => inner.close();
}
