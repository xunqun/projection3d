import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:projection3d/offline_tile_archive.dart';
import 'package:projection3d/road_tile_fetcher.dart';

/// Offline mock HTTP client tracking request count
class _CountingMockHttpClient extends http.BaseClient {
  int requestCount = 0;
  final Uint8List responseBytes;

  _CountingMockHttpClient(this.responseBytes);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    return http.StreamedResponse(
      Stream.value(responseBytes),
      200,
      headers: {'content-type': 'application/x-protobuf'},
    );
  }
}

/// Counting wrapper around an archive to verify exact getTile call counts
class _CountingArchive implements OfflineTileArchive {
  final OfflineTileArchive inner;
  final Map<String, int> getTileCounts = {};

  _CountingArchive(this.inner);

  @override
  Future<Uint8List?> getTile(int z, int x, int y) {
    final key = '$z/$x/$y';
    getTileCounts[key] = (getTileCounts[key] ?? 0) + 1;
    return inner.getTile(z, x, y);
  }

  @override
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) {
    final key = '$z/$x/$y';
    getTileCounts[key] = (getTileCounts[key] ?? 0) + 1;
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

/// Helper to build an MVT protobuf binary payload with customizable layer name and road features
Uint8List _buildMvtWithRoads({
  String layerName = 'roads',
  required List<Map<String, String>> featuresTags,
}) {
  final bytes = <int>[];

  void writeVarintTo(List<int> out, int value) {
    int v = value;
    while ((v & ~0x7F) != 0) {
      out.add((v & 0x7F) | 0x80);
      v >>= 7;
    }
    out.add(v & 0x7F);
  }

  void writeStringTo(List<int> out, String s) {
    final b = utf8.encode(s);
    writeVarintTo(out, b.length);
    out.addAll(b);
  }

  final lb = <int>[];
  // Layer name (field 1)
  lb.add((1 << 3) | 2);
  writeStringTo(lb, layerName);

  final keys = <String>[];
  final values = <String>[];

  int keyIndex(String k) {
    final idx = keys.indexOf(k);
    if (idx >= 0) return idx;
    keys.add(k);
    return keys.length - 1;
  }

  int valueIndex(String v) {
    final idx = values.indexOf(v);
    if (idx >= 0) return idx;
    values.add(v);
    return values.length - 1;
  }

  // Geometry: MoveTo (1000, 1000), LineTo (+500, +500)
  final geomCmds = [9, 2000, 2000, 10, 1000, 1000];
  final gBytes = <int>[];
  for (final g in geomCmds) {
    writeVarintTo(gBytes, g);
  }

  for (final tagMap in featuresTags) {
    final fb = <int>[];
    final tagIndices = <int>[];
    for (final entry in tagMap.entries) {
      tagIndices.add(keyIndex(entry.key));
      tagIndices.add(valueIndex(entry.value));
    }

    // tags (field 2, packed varint)
    if (tagIndices.isNotEmpty) {
      final tb = <int>[];
      for (final ti in tagIndices) {
        writeVarintTo(tb, ti);
      }
      fb.add((2 << 3) | 2);
      writeVarintTo(fb, tb.length);
      fb.addAll(tb);
    }

    // geomType = 2 (LineString)
    fb.add((3 << 3) | 0);
    writeVarintTo(fb, 2);

    // geometry (field 4)
    fb.add((4 << 3) | 2);
    writeVarintTo(fb, gBytes.length);
    fb.addAll(gBytes);

    lb.add((2 << 3) | 2);
    writeVarintTo(lb, fb.length);
    lb.addAll(fb);
  }

  // keys (field 3)
  for (final k in keys) {
    lb.add((3 << 3) | 2);
    writeStringTo(lb, k);
  }

  // values (field 4)
  for (final v in values) {
    final vb = <int>[];
    vb.add((1 << 3) | 2);
    writeStringTo(vb, v);
    lb.add((4 << 3) | 2);
    writeVarintTo(lb, vb.length);
    lb.addAll(vb);
  }

  // extent = 4096 (field 5)
  lb.add((5 << 3) | 0);
  writeVarintTo(lb, 4096);

  // version = 2 (field 15)
  lb.add((15 << 3) | 0);
  writeVarintTo(lb, 2);

  // Wrap in tile layers (field 3)
  bytes.add((3 << 3) | 2);
  writeVarintTo(bytes, lb.length);
  bytes.addAll(lb);

  return Uint8List.fromList(bytes);
}

Uint8List _buildMinimalMvt({String roadName = '離線測試路'}) {
  return _buildMvtWithRoads(featuresTags: [
    {'name': roadName},
  ]);
}

/// Build an unsorted v1 archive (matching legacy TMS-ordered taiwan_minimal.mvta where XYZ Y is descending)
Uint8List _buildUnsortedV1Archive(List<({int z, int x, int y, Uint8List data})> tiles) {
  const headerSize = 16;
  const entrySize = 17;
  final dataStart = headerSize + tiles.length * entrySize;
  int totalSize = dataStart;
  for (final t in tiles) {
    totalSize += t.data.length;
  }

  final out = Uint8List(totalSize);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, CompactMvtArchive.magic);
  bd.setUint32(4, CompactMvtArchive.version1);
  bd.setUint32(8, tiles.length);
  bd.setUint32(12, headerSize);

  int idxCursor = headerSize;
  int dataCursor = dataStart;
  for (final t in tiles) {
    bd.setUint8(idxCursor, t.z);
    bd.setUint32(idxCursor + 1, t.x);
    bd.setUint32(idxCursor + 5, t.y);
    bd.setUint32(idxCursor + 9, dataCursor);
    bd.setUint32(idxCursor + 13, t.data.length);
    out.setRange(dataCursor, dataCursor + t.data.length, t.data);
    idxCursor += entrySize;
    dataCursor += t.data.length;
  }
  return out;
}

void main() {
  late Directory tempDir;
  late Uint8List sampleMvtBytes;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('offline_tile_test_');
    RoadTileFetcher.cacheDirectoryOverride = tempDir;
    RoadTileFetcher.clearMemoryCache();
    RoadTileFetcher.setOfflineArchive(null);
    sampleMvtBytes = _buildMinimalMvt(roadName: '台南健康路二段');
  });

  tearDown(() async {
    RoadTileFetcher.cacheDirectoryOverride = null;
    RoadTileFetcher.httpClientOverride = null;
    RoadTileFetcher.clearMemoryCache();
    RoadTileFetcher.setOfflineArchive(null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('CompactMvtArchive v1 & v2', () {
    test('buildArchive and fromBytes indexing & retrieval (v1)', () async {
      final tileDataMap = <String, Uint8List>{
        '16/54653/28471': sampleMvtBytes,
        '16/54653/28472': sampleMvtBytes,
        '16/54654/28471': sampleMvtBytes,
      };

      final archiveBytes = CompactMvtArchive.buildArchive(tileDataMap);
      expect(archiveBytes.length, greaterThan(16));

      final archive = CompactMvtArchive.fromBytes(archiveBytes);
      expect(archive.formatVersion, equals(1));
      expect(archive.tileCount, equals(3));
      expect(archive.containsTile(16, 54653, 28471), isTrue);
      expect(archive.containsTile(16, 99999, 99999), isFalse);

      final retrieved = await archive.getTile(16, 54653, 28471);
      expect(retrieved, isNotNull);
      expect(retrieved, equals(sampleMvtBytes));
    });

    test('fromFile reads legacy unsorted v1 file via RandomAccessFile including concurrent reads', () async {
      final tileA = _buildMinimalMvt(roadName: '中山北路');
      final tileB = _buildMinimalMvt(roadName: '忠孝東路');
      final tileC = _buildMinimalMvt(roadName: '仁愛路');

      // XYZ Y descending (mirrors legacy mbtiles_to_mvta.py ORDER BY tile_row ASC)
      final v1Bytes = _buildUnsortedV1Archive([
        (z: 16, x: 54654, y: 28472, data: tileC),
        (z: 16, x: 54653, y: 28472, data: tileB),
        (z: 16, x: 54653, y: 28471, data: tileA),
      ]);

      final file = File('${tempDir.path}/taiwan_minimal.mvta');
      await file.writeAsBytes(v1Bytes);

      final archive = await CompactMvtArchive.fromFile(file);
      addTearDown(archive.close);

      expect(archive.formatVersion, equals(1));
      expect(archive.tileCount, equals(3));

      // Trigger concurrent RandomAccessFile reads (simulates 3x3 Future.wait)
      final results = await Future.wait([
        archive.getTile(16, 54653, 28471),
        archive.getTile(16, 54653, 28472),
        archive.getTile(16, 54654, 28472),
        archive.getTile(16, 54653, 28471),
        archive.getTile(16, 54653, 28472),
        archive.getTile(16, 54654, 28472),
      ]);

      expect(results[0], equals(tileA));
      expect(results[1], equals(tileB));
      expect(results[2], equals(tileC));
      expect(results[3], equals(tileA));
      expect(results[4], equals(tileB));
      expect(results[5], equals(tileC));

      await archive.close();
      expect(await archive.getTile(16, 54653, 28471), isNull);
    });

    test('v2 per-tile gzip compression & RandomAccessFile decompression', () async {
      final tokyoTile = _buildMinimalMvt(roadName: '明治通り');
      final osakaTile = _buildMinimalMvt(roadName: '御堂筋');

      final v2Bytes = CompactMvtArchive.buildArchive(
        {
          '14/14552/6451': tokyoTile,
          '14/14358/6506': osakaTile,
        },
        formatVersion: CompactMvtArchive.version2,
        compress: true,
      );

      // Verify in-memory parsing and gzip flag
      final memArchive = CompactMvtArchive.fromBytes(v2Bytes);
      expect(memArchive.formatVersion, equals(2));
      final entry = memArchive.getTileEntry(14, 14552, 6451);
      expect(entry, isNotNull);
      expect(entry!.isGzipCompressed, isTrue);
      // Verify payload stored in archive starts with gzip magic 0x1F 0x8B
      expect(v2Bytes[entry.offset], equals(0x1F));
      expect(v2Bytes[entry.offset + 1], equals(0x8B));
      expect(await memArchive.getTile(14, 14552, 6451), equals(tokyoTile));

      // Verify RandomAccessFile reading from disk
      final file = File('${tempDir.path}/japan_v2.mvta');
      await file.writeAsBytes(v2Bytes);
      final fileArchive = await CompactMvtArchive.fromFile(file);
      addTearDown(fileArchive.close);

      expect(fileArchive.formatVersion, equals(2));
      expect(await fileArchive.getTile(14, 14552, 6451), equals(tokyoTile));
      expect(await fileArchive.getTile(14, 14358, 6506), equals(osakaTile));
      expect(await fileArchive.getTile(14, 1, 1), isNull);
    });

    test('v2 uncompressed mode (flags = 0) works via fromBytes and fromFile', () async {
      final rawTile = _buildMinimalMvt(roadName: '国道1号');
      final v2Raw = CompactMvtArchive.buildArchive(
        {'14/14552/6451': rawTile},
        formatVersion: CompactMvtArchive.version2,
        compress: false,
      );

      final file = File('${tempDir.path}/v2_raw.mvta');
      await file.writeAsBytes(v2Raw);
      final archive = await CompactMvtArchive.fromFile(file);
      addTearDown(archive.close);

      final entry = archive.getTileEntry(14, 14552, 6451);
      expect(entry!.isGzipCompressed, isFalse);
      expect(await archive.getTile(14, 14552, 6451), equals(rawTile));
    });

    test('v2 index supports 64-bit offsets beyond 4 GiB (synthetic buffer & sparse RandomAccessFile)', () async {
      const largeOffset = 0x100001000; // 4 GiB + 4096 = 4,294,971,392
      final originalPayload = _buildMinimalMvt(roadName: '山手通り');
      final gzippedPayload = Uint8List.fromList(gzip.encode(originalPayload));

      // Build 16-byte header + 1 v2 22-byte index entry pointing to >4 GiB offset
      final headerAndIndex = Uint8List(CompactMvtArchive.headerSize + CompactMvtArchive.indexEntrySizeV2);
      final bd = ByteData.sublistView(headerAndIndex);
      bd.setUint32(0, CompactMvtArchive.magic);
      bd.setUint32(4, CompactMvtArchive.version2);
      bd.setUint32(8, 1);
      bd.setUint32(12, CompactMvtArchive.headerSize);

      const pos = CompactMvtArchive.headerSize;
      bd.setUint8(pos, 14);
      bd.setUint32(pos + 1, 14552);
      bd.setUint32(pos + 5, 6451);
      bd.setUint32(pos + 9, largeOffset ~/ 0x100000000); // high 32 bits = 1
      bd.setUint32(pos + 13, largeOffset & 0xFFFFFFFF); // low 32 bits = 4096
      bd.setUint32(pos + 17, gzippedPayload.length);
      bd.setUint8(pos + 21, CompactMvtArchive.flagGzip);

      // 1. Verify synthetic buffer index parsing preserves full 64-bit offset
      final memArchive = CompactMvtArchive.fromBytes(headerAndIndex);
      final entry = memArchive.getTileEntry(14, 14552, 6451);
      expect(entry, isNotNull);
      expect(entry!.offset, equals(largeOffset));
      expect(entry.length, equals(gzippedPayload.length));
      expect(entry.isGzipCompressed, isTrue);

      // 2. Verify actual RandomAccessFile seek & read past 4 GiB using a sparse file
      final sparseFile = File('${tempDir.path}/sparse_over_4gib.mvta');
      final writer = await sparseFile.open(mode: FileMode.write);
      try {
        await writer.writeFrom(headerAndIndex);
        await writer.setPosition(largeOffset);
        await writer.writeFrom(gzippedPayload);
      } finally {
        await writer.close();
      }

      final fileArchive = await CompactMvtArchive.fromFile(sparseFile);
      addTearDown(fileArchive.close);

      expect(fileArchive.getTileEntry(14, 14552, 6451)!.offset, equals(largeOffset));
      final readBack = await fileArchive.getTile(14, 14552, 6451);
      expect(readBack, equals(originalPayload));
    });

    test('rejects invalid magic, unsupported version, and truncated index', () async {
      // Invalid magic
      final badMagic = Uint8List(16);
      expect(() => CompactMvtArchive.fromBytes(badMagic), throwsFormatException);

      // Unsupported version 99
      final badVer = Uint8List(16);
      ByteData.sublistView(badVer)
        ..setUint32(0, CompactMvtArchive.magic)
        ..setUint32(4, 99)
        ..setUint32(8, 0)
        ..setUint32(12, 16);
      expect(() => CompactMvtArchive.fromBytes(badVer), throwsFormatException);

      // Truncated index (claims 5 tiles, only header present)
      final truncated = Uint8List(16);
      ByteData.sublistView(truncated)
        ..setUint32(0, CompactMvtArchive.magic)
        ..setUint32(4, CompactMvtArchive.version2)
        ..setUint32(8, 5)
        ..setUint32(12, 16);
      expect(() => CompactMvtArchive.fromBytes(truncated), throwsFormatException);
    });
  });

  group('CompositeOfflineTileArchive', () {
    test('queries multiple region files seamlessly and respects priority on overlap', () async {
      final taiwanBytes = _buildMinimalMvt(roadName: '忠孝東路');
      final kantoOldBytes = _buildMinimalMvt(roadName: '舊關東路');
      final kantoNewBytes = _buildMinimalMvt(roadName: '明治通り');
      final kansaiBytes = _buildMinimalMvt(roadName: '御堂筋');

      final fTaiwan = File('${tempDir.path}/taiwan.mvta')
        ..writeAsBytesSync(CompactMvtArchive.buildArchive({'14/13724/7013': taiwanBytes}));
      final fKantoNew = File('${tempDir.path}/kanto_new.mvta')
        ..writeAsBytesSync(CompactMvtArchive.buildArchive(
          {'14/14552/6451': kantoNewBytes},
          formatVersion: CompactMvtArchive.version2,
        ));
      final fKantoOld = File('${tempDir.path}/kanto_old.mvta')
        ..writeAsBytesSync(CompactMvtArchive.buildArchive(
          {'14/14552/6451': kantoOldBytes, '14/14553/6451': kantoOldBytes},
          formatVersion: CompactMvtArchive.version2,
        ));
      final fKansai = File('${tempDir.path}/kansai.mvta')
        ..writeAsBytesSync(CompactMvtArchive.buildArchive(
          {'14/14358/6506': kansaiBytes},
          formatVersion: CompactMvtArchive.version2,
        ));

      final composite = CompositeOfflineTileArchive([
        await CompactMvtArchive.fromFile(fKantoNew),
        await CompactMvtArchive.fromFile(fKantoOld),
        await CompactMvtArchive.fromFile(fKansai),
        await CompactMvtArchive.fromFile(fTaiwan),
      ]);
      addTearDown(composite.close);

      expect(composite.archiveCount, equals(4));
      expect(composite.tileCount, equals(5));
      expect(composite.allTileKeys.toSet(), equals({
        '14/14552/6451',
        '14/14553/6451',
        '14/14358/6506',
        '14/13724/7013',
      }));

      // Query Kansai first, then Kanto-old-only tile, then overlapping Kanto tile:
      // higher-priority kantoNew must still win on 14/14552/6451.
      expect(await composite.getTile(14, 14358, 6506), equals(kansaiBytes));
      expect(await composite.getTile(14, 14553, 6451), equals(kantoOldBytes));
      expect(await composite.getTile(14, 14552, 6451), equals(kantoNewBytes));
      expect(await composite.getTile(14, 13724, 7013), equals(taiwanBytes));
      expect(await composite.getTile(14, 9999, 9999), isNull);

      await composite.close();
      expect(await composite.getTile(14, 14552, 6451), isNull);
    });

    test('falls through to an older archive when the newer payload is damaged', () async {
      final healthyTile = _buildMinimalMvt(roadName: '明治通り');
      final damagedBytes = CompactMvtArchive.buildArchive(
        {'14/14552/6451': _buildMinimalMvt(roadName: '外堀通り')},
        formatVersion: CompactMvtArchive.version2,
      );
      final entry = CompactMvtArchive.fromBytes(damagedBytes).getTileEntry(14, 14552, 6451)!;
      damagedBytes.fillRange(entry.offset, entry.offset + entry.length, 0xFF);

      final fNew = File('${tempDir.path}/damaged_new.mvta')..writeAsBytesSync(damagedBytes);
      final fOld = File('${tempDir.path}/healthy_old.mvta')
        ..writeAsBytesSync(CompactMvtArchive.buildArchive(
          {'14/14552/6451': healthyTile},
          formatVersion: CompactMvtArchive.version2,
        ));

      final composite = CompositeOfflineTileArchive([
        await CompactMvtArchive.fromFile(fNew),
        await CompactMvtArchive.fromFile(fOld),
      ]);
      addTearDown(composite.close);

      expect(await composite.getTile(14, 14552, 6451), equals(healthyTile));
    });
  });

  group('RoadTileFetcher overzoom dedup, filters, and road name priority', () {
    test('overzoomed 3x3 fetch deduplicates parent tile reads and merges (cold & warm cache)', () async {
      // Tokyo Station (35.6812, 139.7671):
      // z16 center tile is 16/58211/25806 (check parent z14 = 14/14552/6451).
      // Pick a coordinate strictly inside the middle of z14/14552/6451 so all 9 z16 tiles map to 14/14552/6451.
      // z16 tiles 58209..58211 (>>2 == 14552), 25805..25807 (>>2 == 6451) -> center (58210, 25806).
      final tokyoRoadMvt = _buildMvtWithRoads(
        layerName: 'transportation_name',
        featuresTags: [
          {'class': 'primary', 'name': '丸の内仲通り'},
        ],
      );
      final rawArchive = MemoryMvtTileArchive({'14/14552/6451': tokyoRoadMvt});
      final counting = _CountingArchive(rawArchive);
      RoadTileFetcher.setOfflineArchive(counting);

      // Coordinates near center of z16 tile (58210, 25806) -> all 3x3 z16 tiles belong to 14/14552/6451
      const lat = 35.6850;
      const lon = 139.7570;

      // Cold cache fetch
      final (coldData, coldOk) = await RoadTileFetcher.fetchNearbyTileData(
        lat,
        lon,
        zoom: 16,
        sourceMode: TileSourceMode.offlineOnly,
      );
      expect(coldOk, isTrue);
      expect(counting.getTileCounts['14/14552/6451'], equals(1));
      expect(coldData.roads.length, equals(1));
      expect(coldData.roads.single.name, equals('丸の内仲通り'));

      // Warm cache fetch
      final (warmData, warmOk) = await RoadTileFetcher.fetchNearbyTileData(
        lat,
        lon,
        zoom: 16,
        sourceMode: TileSourceMode.offlineOnly,
      );
      expect(warmOk, isTrue);
      expect(counting.getTileCounts['14/14552/6451'], equals(1));
      expect(warmData.roads.length, equals(1));
      expect(warmData.roads.single.name, equals('丸の内仲通り'));
    });

    test('overzoomed 3x3 fetch across a z14 boundary merges each unique parent tile once', () async {
      final tileWest = _buildMvtWithRoads(
        layerName: 'transportation',
        featuresTags: [
          {'class': 'primary', 'name': '西側通り'},
        ],
      );
      final tileEast = _buildMvtWithRoads(
        layerName: 'transportation',
        featuresTags: [
          {'class': 'primary', 'name': '東側通り'},
        ],
      );
      final counting = _CountingArchive(MemoryMvtTileArchive({
        '14/14552/6451': tileWest,
        '14/14553/6451': tileEast,
      }));
      RoadTileFetcher.setOfflineArchive(counting);

      // Tokyo Station (35.6812, 139.7671) sits at z16 x=58211 (right edge of 14552),
      // so x+1 = 58212 crosses into z14 x=14553!
      final (data, ok) = await RoadTileFetcher.fetchNearbyTileData(
        35.6812,
        139.7671,
        zoom: 16,
        sourceMode: TileSourceMode.offlineOnly,
      );
      expect(ok, isTrue);
      expect(counting.getTileCounts['14/14552/6451'], equals(1));
      expect(counting.getTileCounts['14/14553/6451'], equals(1));
      expect(data.roads.map((r) => r.name).toSet(), equals({'西側通り', '東側通り'}));
      expect(data.roads.length, equals(2));
    });

    test('filters OpenMapTiles and HERE non-drivable transport classes', () async {
      final mvt = _buildMvtWithRoads(
        layerName: 'transportation',
        featuresTags: [
          // OpenMapTiles non-drivable classes (must be filtered)
          {'class': 'rail', 'name': '山手線'},
          {'class': 'transit', 'name': '銀座線'},
          {'class': 'path', 'name': '歩道'},
          {'class': 'track', 'name': '林道'},
          {'class': 'raceway', 'name': 'サーキット'},
          {'class': 'aerialway', 'name': 'ロープウェイ'},
          // HERE non-drivable kinds (must remain filtered)
          {'kind': 'railway', 'name': '台鐵'},
          {'kind': 'ferry', 'name': '渡輪'},
          {'kind': 'runway', 'name': '跑道'},
          {'kind': 'taxiway', 'name': '滑行道'},
          {'kind': 'pier', 'name': '碼頭'},
          // Drivable classes (must be kept)
          {'class': 'motorway', 'name': '首都高速都心環状線'},
          {'class': 'primary', 'name': '青山通り'},
          {'class': 'secondary', 'name': '六本木通り'},
          {'class': 'minor', 'name': '路地'},
        ],
      );

      final archive = MemoryMvtTileArchive({'14/14552/6451': mvt});
      final (data, ok) = await RoadTileFetcher.fetchNearbyTileData(
        35.6850,
        139.7570,
        zoom: 16,
        sourceMode: TileSourceMode.offlineOnly,
        customArchive: archive,
      );

      expect(ok, isTrue);
      expect(data.roads.length, equals(4));
      expect(
        data.roads.map((r) => r.name).toList(),
        equals(['首都高速都心環状線', '青山通り', '六本木通り', '路地']),
      );
    });

    test('road-name priority prefers local name and name:ja before Chinese and English', () async {
      final mvt = _buildMvtWithRoads(
        layerName: 'transportation_name',
        featuresTags: [
          // 1. Japan road with simplified Chinese name:zh -> local name must win
          {'class': 'motorway', 'name:zh': '东名高速公路', 'name': '東名高速道路', 'name:ja': '東名高速道路', 'name:en': 'Tomei Expwy'},
          // 2. No bare name, has name:ja and name:zh -> name:ja must win
          {'class': 'primary', 'name:zh': '国道1号(简)', 'name:ja': '国道1号', 'name:en': 'Route 1'},
          // 3. Only Chinese & English -> name:zh must win
          {'class': 'primary', 'name:zh': '忠孝東路四段', 'name:en': 'Zhongxiao E. Rd.'},
          // 4. Taiwan road with local Traditional Chinese name -> local name preserved
          {'class': 'primary', 'name': '市民大道', 'name:zh': '市民大道', 'name:en': 'Civic Blvd.'},
          // 5. Only English -> name:en fallback works
          {'class': 'minor', 'name:en': 'Main Street'},
        ],
      );

      final archive = MemoryMvtTileArchive({'14/14552/6451': mvt});
      final (data, ok) = await RoadTileFetcher.fetchNearbyTileData(
        35.6850,
        139.7570,
        zoom: 16,
        sourceMode: TileSourceMode.offlineOnly,
        customArchive: archive,
      );

      expect(ok, isTrue);
      expect(
        data.roads.map((r) => r.name).toList(),
        equals(['東名高速道路', '国道1号', '忠孝東路四段', '市民大道', 'Main Street']),
      );
    });
  });

  test('RoadTileFetcher with TileSourceMode.offlineOnly: 0 HTTP requests', () async {
    final mockHttp = _CountingMockHttpClient(sampleMvtBytes);
    RoadTileFetcher.httpClientOverride = mockHttp;

    final archive = MemoryMvtTileArchive({
      '16/54653/28471': sampleMvtBytes,
      '16/54653/28472': sampleMvtBytes,
      '16/54652/28471': sampleMvtBytes,
      '16/54654/28472': sampleMvtBytes,
      '16/54653/28470': sampleMvtBytes,
      '16/54652/28470': sampleMvtBytes,
      '16/54652/28472': sampleMvtBytes,
      '16/54654/28470': sampleMvtBytes,
      '16/54654/28471': sampleMvtBytes,
    });
    RoadTileFetcher.setOfflineArchive(archive);

    const lat = 22.963207;
    const lon = 120.219099;

    final (tileData, success) = await RoadTileFetcher.fetchNearbyTileData(
      lat,
      lon,
      zoom: 16,
      sourceMode: TileSourceMode.offlineOnly,
    );

    expect(success, isTrue);
    expect(tileData.roads.isNotEmpty, isTrue);
    expect(tileData.roads.first.name, equals('台南健康路二段'));
    // Crucial: 0 HTTP requests made
    expect(mockHttp.requestCount, equals(0));
  });

  test('RoadTileFetcher with TileSourceMode.hybrid: fallback to HTTP when tile is missing from offline archive', () async {
    final mockHttp = _CountingMockHttpClient(sampleMvtBytes);
    RoadTileFetcher.httpClientOverride = mockHttp;

    // Archive only has 1 tile out of the 9 tiles needed
    final archive = MemoryMvtTileArchive({
      '16/54653/28471': sampleMvtBytes,
    });
    RoadTileFetcher.setOfflineArchive(archive);

    const lat = 22.963207;
    const lon = 120.219099;

    final (tileData, success) = await RoadTileFetcher.fetchNearbyTileData(
      lat,
      lon,
      zoom: 16,
      sourceMode: TileSourceMode.hybrid,
    );

    expect(success, isTrue);
    // 8 tiles were fetched via HTTP fallback
    expect(mockHttp.requestCount, equals(8));
  });

  test('RoadTileFetcher with TileSourceMode.onlineHereOnly: ignores offline archive and uses HTTP', () async {
    final mockHttp = _CountingMockHttpClient(sampleMvtBytes);
    RoadTileFetcher.httpClientOverride = mockHttp;

    final archive = MemoryMvtTileArchive({
      '16/54653/28471': sampleMvtBytes,
    });
    RoadTileFetcher.setOfflineArchive(archive);

    const lat = 22.963207;
    const lon = 120.219099;

    final (tileData, success) = await RoadTileFetcher.fetchNearbyTileData(
      lat,
      lon,
      zoom: 16,
      sourceMode: TileSourceMode.onlineHereOnly,
    );

    expect(success, isTrue);
    // All 9 tiles fetched via HTTP
    expect(mockHttp.requestCount, equals(9));
  });
}
