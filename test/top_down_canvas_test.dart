import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:projection3d/projection3d.dart';
import 'package:projection3d/road_tile_fetcher.dart';
import 'package:projection3d/top_down_canvas.dart';
import 'package:projection3d/top_down_pic_generator.dart';
import 'package:projection3d/top_down_svg_generator.dart';

/// Offline mock HTTP client returning a multi-layer MVT protobuf payload with water, buildings, roads, and road names
class _MockMultiLayerTileClient extends http.BaseClient {
  int requestCount = 0;

  // Synthesize an MVT protobuf with:
  // Layer "roads" with road name "中山路" (LineString)
  // Layer "water" (Polygon)
  // Layer "buildings" (Polygon)
  // Layer "landuse" (Polygon)
  static final Uint8List _sampleMultiLayerBytes = _buildTestMvt();

  static Uint8List _buildTestMvt() {
    final bytes = <int>[];

    void writeVarint(int value) {
      int v = value;
      while ((v & ~0x7F) != 0) {
        bytes.add((v & 0x7F) | 0x80);
        v >>= 7;
      }
      bytes.add(v & 0x7F);
    }

    // Helper to build a layer payload
    Uint8List buildLayer(String name, int geomType, List<int> geometry, List<String> keys, List<String> values, List<int> tags) {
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

      // name (field 1)
      lb.add((1 << 3) | 2);
      lWriteString(name);

      // Feature (field 2)
      final fb = <int>[];
      void fWriteVarint(int v) {
        int val = v;
        while ((val & ~0x7F) != 0) {
          fb.add((val & 0x7F) | 0x80);
          val >>= 7;
        }
        fb.add(val & 0x7F);
      }
      // tags (field 2, packed)
      if (tags.isNotEmpty) {
        fb.add((2 << 3) | 2);
        final tb = <int>[];
        for (final t in tags) {
          int tv = t;
          while ((tv & ~0x7F) != 0) {
            tb.add((tv & 0x7F) | 0x80);
            tv >>= 7;
          }
          tb.add(tv & 0x7F);
        }
        fWriteVarint(tb.length);
        fb.addAll(tb);
      }
      // geomType (field 3)
      fb.add((3 << 3) | 0);
      fWriteVarint(geomType);
      // geometry (field 4, packed)
      if (geometry.isNotEmpty) {
        fb.add((4 << 3) | 2);
        final gb = <int>[];
        for (final g in geometry) {
          int gv = g;
          while ((gv & ~0x7F) != 0) {
            gb.add((gv & 0x7F) | 0x80);
            gv >>= 7;
          }
          gb.add(gv & 0x7F);
        }
        fWriteVarint(gb.length);
        fb.addAll(gb);
      }

      // write feature to layer
      lb.add((2 << 3) | 2);
      lWriteVarint(fb.length);
      lb.addAll(fb);

      // keys (field 3)
      for (final k in keys) {
        lb.add((3 << 3) | 2);
        lWriteString(k);
      }

      // values (field 4)
      for (final v in values) {
        lb.add((4 << 3) | 2);
        final vb = <int>[];
        // string_value (field 1 in Value)
        vb.add((1 << 3) | 2);
        final strB = utf8.encode(v);
        int sl = strB.length;
        while ((sl & ~0x7F) != 0) {
          vb.add((sl & 0x7F) | 0x80);
          sl >>= 7;
        }
        vb.add(sl & 0x7F);
        vb.addAll(strB);

        lWriteVarint(vb.length);
        lb.addAll(vb);
      }

      // extent = 4096 (field 5)
      lb.add((5 << 3) | 0);
      lWriteVarint(4096);

      return Uint8List.fromList(lb);
    }

    // Layer 1: roads (LineString with name: "Zhongshan Rd", kind: "major_road")
    // geometry: MoveTo (count 1: cmd 1 -> 9), LineTo (count 1: cmd 2 -> 10)
    final roadGeom = [
      (1 << 3) | 1, 2000, 2000, // MoveTo (1000, 1000)
      (1 << 3) | 2, 2000, 2000, // LineTo (+1000, +1000) -> (2000, 2000)
    ];
    final roadLayer = buildLayer('roads', 2, roadGeom, ['name', 'kind'], ['中山北路', 'major_road'], [0, 0, 1, 1]);

    // Layer 2: water (Polygon)
    // geometry: MoveTo (count 1: cmd 1 -> 9), LineTo (count 2: cmd 2 -> 18), ClosePath (count 1: cmd 7 -> 15)
    final waterGeom = [
      (1 << 3) | 1, 1000, 1000,
      (2 << 3) | 2, 1000, 0, 0, 1000,
      (1 << 3) | 7,
    ];
    final waterLayer = buildLayer('water', 3, waterGeom, ['kind'], ['lake'], [0, 0]);

    // Layer 3: buildings (Polygon)
    final buildingGeom = [
      (1 << 3) | 1, 1500, 1500,
      (2 << 3) | 2, 600, 0, 0, 600,
      (1 << 3) | 7,
    ];
    final buildingLayer = buildLayer('buildings', 3, buildingGeom, ['kind'], ['commercial'], [0, 0]);

    // Assemble Tile message
    // field 3 (repeated Layer)
    for (final l in [roadLayer, waterLayer, buildingLayer]) {
      bytes.add((3 << 3) | 2);
      writeVarint(l.length);
      bytes.addAll(l);
    }

    return Uint8List.fromList(bytes);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    return http.StreamedResponse(
      Stream.value(_sampleMultiLayerBytes),
      200,
      headers: {'content-type': 'application/x-protobuf'},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _MockMultiLayerTileClient mockClient;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('top_down_test_');
    RoadTileFetcher.cacheDirectoryOverride = tempDir;
    mockClient = _MockMultiLayerTileClient();
    RoadTileFetcher.httpClientOverride = mockClient;
    RoadTileFetcher.clearMemoryCache();
  });

  tearDown(() async {
    RoadTileFetcher.cacheDirectoryOverride = null;
    RoadTileFetcher.httpClientOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('TopDown TileFetcher decodes water, buildings, roads with names', () async {
    final lat = 25.033964;
    final lon = 121.564468;

    final (tileData, success) = await RoadTileFetcher.fetchNearbyTileData(lat, lon, zoom: 16);

    expect(success, isTrue);
    expect(tileData.roads.isNotEmpty, isTrue);
    expect(tileData.roads.first.name, equals('中山北路'));
    expect(tileData.roads.first.kind, equals('major_road'));

    expect(tileData.waterPolygons.isNotEmpty, isTrue);
    expect(tileData.waterPolygons.first.kind, equals('lake'));

    expect(tileData.buildingPolygons.isNotEmpty, isTrue);
    expect(tileData.buildingPolygons.first.kind, equals('commercial'));
  });

  test('TopDownCanvas Heading-Up screen coordinate transformation & bottom-center anchor', () {
    final curPos = GeoPoint(25.033964, 121.564468);
    final lookAt = GeoPoint(25.034964, 121.564468); // Due North
    const screenSize = Size(400, 400);

    final canvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: lookAt,
      screenSize: screenSize,
      zoom: 16,
      anchorYRatio: 0.85,
    );

    // 1. Current position should be mapped exactly to bottom-center
    final curScreen = canvas.toScreen(curPos);
    expect(curScreen, isNotNull);
    expect(curScreen!.dx, closeTo(200.0, 0.01));
    expect(curScreen.dy, closeTo(340.0, 0.01)); // 400 * 0.85 = 340

    // 2. LookAt point (Due North) should be ahead on screen (screen Y < 340, screen X == 200)
    final lookScreen = canvas.toScreen(lookAt);
    expect(lookScreen, isNotNull);
    expect(lookScreen!.dx, closeTo(200.0, 0.1));
    expect(lookScreen.dy < curScreen.dy, isTrue); // Higher on screen (smaller Y)
  });

  test('TopDownCanvas renders to SVG with all layers without error', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    final canvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: GeoPoint(25.0350, 121.5645),
      polyline: [curPos, GeoPoint(25.0350, 121.5645)],
      tileData: tileData,
      screenSize: const Size(300, 300),
      zoom: 16,
    );

    final svg = canvas.toSvg();
    expect(svg.startsWith('<svg'), isTrue);
    expect(svg.contains('</svg>'), isTrue);
    expect(svg.contains('#EA580C'), isTrue); // Amber route
    expect(svg.contains('viewBox="0 0 300.0 300.0"'), isTrue);
  });

  test('TopDownSvgGenerator outputs valid SVG bytes stream and callback', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    Uint8List? receivedBytes;
    final svgGen = TopDownSvgGenerator.get();
    svgGen.setOutputListener((bytes) {
      receivedBytes = bytes;
    });

    svgGen.update(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      size: const Size(200, 200),
    );

    expect(receivedBytes, isNotNull);
    expect(receivedBytes!.isNotEmpty, isTrue);
  });

  test('TopDownPicGenerator generates JPG bytes via listener', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    Uint8List? receivedJpg;
    final picGen = TopDownPicGenerator.get();
    picGen.setBitmapListener((bytes) {
      receivedJpg = bytes;
    });

    picGen.update(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      size: const Size(100, 100),
    );

    // Allow async toImage & encodeJpg to complete
    await Future.delayed(const Duration(milliseconds: 300));

    expect(receivedJpg, isNotNull);
    expect(receivedJpg!.isNotEmpty, isTrue);
  });

  test('TopDownCanvas renders correctly under dark and light theme modes', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    // Dark Mode SVG
    final darkCanvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      screenSize: const Size(300, 300),
      themeMode: MapThemeMode.dark,
    );
    final darkSvg = darkCanvas.toSvg();
    expect(darkSvg, contains('fill="#000000"'));

    // Light Mode SVG
    final lightCanvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      screenSize: const Size(300, 300),
      themeMode: MapThemeMode.light,
    );
    final lightSvg = lightCanvas.toSvg();
    expect(lightSvg, contains('fill="#F5F3EF"'));
    expect(lightSvg, contains('stroke="#FFFFFF"'));
  });

  test('TopDownCanvas paints with NaviGuidanceInfo without error', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    const guidance = NaviGuidanceInfo(
      turnDistance: '70 公尺',
      roadName: '大同路二段',
      remainingTime: '17 分',
      destinationDistance: '6.9公里',
      eta: '13 : 28',
    );

    final canvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      screenSize: const Size(432, 272),
      guidanceInfo: guidance,
    );

    final recorder = PictureRecorder();
    final flutterCanvas = Canvas(recorder);
    canvas.paint(flutterCanvas, const Size(432, 272));
    final picture = recorder.endRecording();
    final image = await picture.toImage(432, 272);
    expect(image.width, equals(432));
    expect(image.height, equals(272));
  });

  test('TopDownCanvas paints with extra long road name without crashing or throwing', () async {
    final curPos = GeoPoint(25.033964, 121.564468);
    final (tileData, _) = await RoadTileFetcher.fetchNearbyTileData(curPos.lat, curPos.lon);

    const longRoadGuidance = NaviGuidanceInfo(
      turnDistance: '150 公尺',
      roadName: '新北市汐止區大同路二段五百六十七巷八十九弄十二號特二號快速道路出口聯絡道',
      remainingTime: '1 時 25 分',
      destinationDistance: '45.2公里',
      eta: '18 : 30',
    );

    final canvas = TopDownCanvas(
      currentPosition: curPos,
      lookAt: GeoPoint(25.035, 121.564),
      polyline: [curPos, GeoPoint(25.035, 121.564)],
      tileData: tileData,
      screenSize: const Size(320, 240),
      guidanceInfo: longRoadGuidance,
    );

    final recorder = PictureRecorder();
    final flutterCanvas = Canvas(recorder);
    canvas.paint(flutterCanvas, const Size(320, 240));
    final picture = recorder.endRecording();
    final image = await picture.toImage(320, 240);
    expect(image.width, equals(320));
    expect(image.height, equals(240));
  });
}
