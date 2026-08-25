import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:projection3d/offline_tile_archive.dart';
import 'package:projection3d/projection3d.dart';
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

/// Helper to build a minimal MVT protobuf binary payload for testing
Uint8List _buildMinimalMvt({String roadName = '離線測試路'}) {
  final bytes = <int>[];

  void writeVarint(int value) {
    int v = value;
    while ((v & ~0x7F) != 0) {
      bytes.add((v & 0x7F) | 0x80);
      v >>= 7;
    }
    bytes.add(v & 0x7F);
  }

  final lb = <int>[];
  void lWriteVarint(int v) {
    int val = v;
    while ((val & ~0x7F) != 0) {
      lb.add((val & 0x7F) | 0x80);
      val >>= 7;
    }
    lb.add(val & 0x7F);
  }
  void lWriteString(String s) {
    final b = utf8.encode(s);
    lWriteVarint(b.length);
    lb.addAll(b);
  }

  // Layer name = "roads"
  lb.add((1 << 3) | 2);
  lWriteString('roads');

  // Feature
  final fb = <int>[];
  void fWriteVarint(int v) {
    int val = v;
    while ((val & ~0x7F) != 0) {
      fb.add((val & 0x7F) | 0x80);
      val >>= 7;
    }
    fb.add(val & 0x7F);
  }

  // tags: key 0 ("name"), val 0 (roadName)
  fb.add((2 << 3) | 2);
  final tb = [0, 0];
  fWriteVarint(tb.length);
  fb.addAll(tb);

  // geomType = 2 (LineString)
  fb.add((3 << 3) | 0);
  fWriteVarint(2);

  // geometry: MoveTo (1000, 1000), LineTo (+500, +500)
  // MoveTo: cmd 1, count 1 -> (1 & 7) | (1 << 3) = 9
  // zigzag(1000) = 2000
  // LineTo: cmd 2, count 1 -> (2 & 7) | (1 << 3) = 10
  // zigzag(500) = 1000
  fb.add((4 << 3) | 2);
  final gb = [9, 2000, 2000, 10, 1000, 1000];
  final gBytes = <int>[];
  for (final g in gb) {
    int gv = g;
    while ((gv & ~0x7F) != 0) {
      gBytes.add((gv & 0x7F) | 0x80);
      gv >>= 7;
    }
    gBytes.add(gv & 0x7F);
  }
  fWriteVarint(gBytes.length);
  fb.addAll(gBytes);

  lb.add((2 << 3) | 2);
  lWriteVarint(fb.length);
  lb.addAll(fb);

  // keys: ["name"]
  lb.add((3 << 3) | 2);
  lWriteString('name');

  // values: [string_value = roadName]
  final vb = <int>[];
  vb.add((1 << 3) | 2);
  final nameUtf8 = utf8.encode(roadName);
  int nLen = nameUtf8.length;
  while ((nLen & ~0x7F) != 0) {
    vb.add((nLen & 0x7F) | 0x80);
    nLen >>= 7;
  }
  vb.add(nLen & 0x7F);
  vb.addAll(nameUtf8);

  lb.add((4 << 3) | 2);
  lWriteVarint(vb.length);
  lb.addAll(vb);

  // extent = 4096
  lb.add((5 << 3) | 0);
  lWriteVarint(4096);

  // version = 2
  lb.add((15 << 3) | 0);
  lWriteVarint(2);

  // Wrap in tile layers (field 3)
  bytes.add((3 << 3) | 2);
  writeVarint(lb.length);
  bytes.addAll(lb);

  return Uint8List.fromList(bytes);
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

  test('CompactMvtArchive: buildArchive and fromBytes indexing & retrieval', () async {
    final tileDataMap = <String, Uint8List>{
      '16/54653/28471': sampleMvtBytes,
      '16/54653/28472': sampleMvtBytes,
      '16/54654/28471': sampleMvtBytes,
    };

    // Pack into binary archive
    final archiveBytes = CompactMvtArchive.buildArchive(tileDataMap);
    expect(archiveBytes.length, greaterThan(16));

    // Load from bytes
    final archive = CompactMvtArchive.fromBytes(archiveBytes);
    expect(archive.tileCount, equals(3));
    expect(archive.containsTile(16, 54653, 28471), isTrue);
    expect(archive.containsTile(16, 99999, 99999), isFalse);

    // Retrieve single tile
    final retrieved = await archive.getTile(16, 54653, 28471);
    expect(retrieved, isNotNull);
    expect(retrieved!.length, equals(sampleMvtBytes.length));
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
