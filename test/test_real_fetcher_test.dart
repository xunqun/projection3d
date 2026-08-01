import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:projection3d/projection3d.dart';
import 'package:projection3d/road_tile_fetcher.dart';

/// Offline mock HTTP client returning a minimal valid MVT protobuf payload
class _MockTileClient extends http.BaseClient {
  int requestCount = 0;

  static final Uint8List _sampleMvtBytes = Uint8List.fromList([
    0x1a, 0x17, // Layer field (field 3, length 23)
    0x0a, 0x05, 0x72, 0x6f, 0x61, 0x64, 0x73, // name = "roads"
    0x12, 0x0e, // Feature field (field 2, length 14)
    0x18, 0x02, // geomType = 2 (LineString)
    0x22, 0x0a, 0x09, 0x80, 0x20, 0x80, 0x20, 0x0a, 0x88, 0x07, 0x88, 0x07 // geometry
  ]);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    return http.StreamedResponse(
      Stream.value(_sampleMvtBytes),
      200,
      headers: {'content-type': 'application/x-protobuf'},
    );
  }
}

void main() {
  late Directory tempDir;
  late _MockTileClient mockClient;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('road_tile_fetcher_test_');
    RoadTileFetcher.cacheDirectoryOverride = tempDir;
    mockClient = _MockTileClient();
    RoadTileFetcher.httpClientOverride = mockClient;
  });

  tearDown(() async {
    RoadTileFetcher.cacheDirectoryOverride = null;
    RoadTileFetcher.httpClientOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Verify RoadTileFetcher fetches and decodes roads via mock client, saves to persistent cache, and hits cache offline', () async {
    final lat = 25.033964;
    final lon = 121.564468;

    // Clear memory cache so we don't hit memory cache
    RoadTileFetcher.clearMemoryCache();

    print('Calling RoadTileFetcher.fetchNearbyRoads (First Fetch - Offline Mock Client)...');
    final result1 = await RoadTileFetcher.fetchNearbyRoads(lat, lon);
    final (roads1, success1) = result1;

    print('First Fetch success: $success1');
    print('Total roads fetched: ${roads1.length}');
    print('HTTP requests sent to mock client: ${mockClient.requestCount}');

    expect(success1, isTrue);
    expect(roads1.isNotEmpty, isTrue);
    expect(mockClient.requestCount, equals(9)); // 3x3 tiles = 9 requests

    // Verify files exist in cache directory
    final cacheDir = Directory('${tempDir.path}/roads_cache');
    expect(await cacheDir.exists(), isTrue);
    final files = cacheDir.listSync();
    print('Cache directory files: ${files.map((f) => f.path.split('/').last).toList()}');
    expect(files.isNotEmpty, isTrue);

    // Clear memory cache to force reading from persistent cache
    RoadTileFetcher.clearMemoryCache();
    final initialRequestCount = mockClient.requestCount;

    print('Calling RoadTileFetcher.fetchNearbyRoads (Second Fetch - Persistent Cache hit)...');
    final result2 = await RoadTileFetcher.fetchNearbyRoads(lat, lon);
    final (roads2, success2) = result2;

    print('Second Fetch success: $success2');
    print('Total roads fetched: ${roads2.length}');
    print('HTTP requests sent during persistent cache hit: ${mockClient.requestCount - initialRequestCount}');

    expect(success2, isTrue);
    expect(roads2.isNotEmpty, isTrue);
    expect(roads2.length, equals(roads1.length));
    expect(mockClient.requestCount, equals(initialRequestCount)); // 0 new HTTP requests

    final firstRoadPoint = roads2.first.first;
    final camera = GeoPoint(firstRoadPoint.lat - 0.001, firstRoadPoint.lon - 0.001, 60);
    final lookAt = GeoPoint(firstRoadPoint.lat + 0.001, firstRoadPoint.lon + 0.001, 0);

    final canvas = ThreeDProjectCanvas(
      camera: camera,
      lookAt: lookAt,
      currentPosition: firstRoadPoint,
      polyline: [firstRoadPoint, lookAt],
      nearbyRoads: roads2,
      screenSize: const Size(240, 136),
    );

    final svg = canvas.toSvg();
    final lineCount = RegExp(r'<line').allMatches(svg).length;
    print('Generated SVG lines: $lineCount');
    expect(lineCount > 0, isTrue);
  });
}
