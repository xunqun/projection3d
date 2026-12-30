import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'offline_tile_archive.dart';
import 'projection3d.dart';
import 'tile_merge.dart';

/// 圖資來源模式 (Tile Data Source Mode)
enum TileSourceMode {
  /// 100% 純離線模式：僅從本地離線圖磚庫 (Offline Tile Archive) 讀取，絕不發送網路請求
  offlineOnly,

  /// 雲端連線模式：僅透過 HERE Map Tile API 發送 HTTP 請求 (包含本機 L2 檔案快取)
  onlineHereOnly,

  /// 混合雙軌模式 (預設最佳化)：優先讀取本地離線圖磚庫，若無該圖磚則自動向 HERE 雲端 API 請求
  hybrid,
}

/// 表示一個多邊形面特徵（例如水域、建築物、綠地）。
/// [rings] 第一個元素為外環多邊形頂點，後續元素為內環（洞）頂點。
class MapFeaturePolygon {
  final List<List<GeoPoint>> rings;
  final String? kind;
  final String? name;

  const MapFeaturePolygon({
    required this.rings,
    this.kind,
    this.name,
  });
}

/// 表示一條道路特徵，包含幾何座標點與路名、道路等級屬性。
class RoadFeature {
  final List<GeoPoint> points;
  final String? name;
  final String? kind;
  final int sortKey;

  const RoadFeature({
    required this.points,
    this.name,
    this.kind,
    this.sortKey = 0,
  });
}

/// 結構化的向量圖磚資料集，包含路網、水文、建築與土地利用。
class MapTileData {
  final List<MapFeaturePolygon> waterPolygons;
  final List<List<GeoPoint>> waterLines;
  final List<MapFeaturePolygon> buildingPolygons;
  final List<MapFeaturePolygon> landusePolygons;
  final List<RoadFeature> roads;

  const MapTileData({
    this.waterPolygons = const [],
    this.waterLines = const [],
    this.buildingPolygons = const [],
    this.landusePolygons = const [],
    this.roads = const [],
  });

  bool get isEmpty =>
      waterPolygons.isEmpty &&
      waterLines.isEmpty &&
      buildingPolygons.isEmpty &&
      landusePolygons.isEmpty &&
      roads.isEmpty;

  MapTileData merge(MapTileData other) {
    return MapTileData(
      waterPolygons: [...waterPolygons, ...other.waterPolygons],
      waterLines: [...waterLines, ...other.waterLines],
      buildingPolygons: [...buildingPolygons, ...other.buildingPolygons],
      landusePolygons: [...landusePolygons, ...other.landusePolygons],
      roads: [...roads, ...other.roads],
    );
  }
}

/// Fetches nearby road and environment geometries from Offline Archive and/or HERE Mapbox Vector Tiles.
/// Results are cached in memory and persistent disk cache by tile key.
class RoadTileFetcher {
  static const String _apiKey =
      'ZjbkQ0Gcs3felzVZFzwoO1P7UPaClnauivumM0HZ5ZQ';
  static const int _defaultZoom = 16;

  /// 全域預設圖資來源模式（預設為 hybrid 優先檢索離線庫，未命中則請求雲端）
  static TileSourceMode defaultTileSourceMode = TileSourceMode.hybrid;

  /// 本地離線向量圖磚庫（如 CompactMvtArchive 或 MemoryMvtTileArchive）
  static OfflineTileArchive? offlineArchive;

  /// 設定本地離線向量圖磚庫實例
  static void setOfflineArchive(OfflineTileArchive? archive) {
    offlineArchive = archive;
    _cacheGeneration++;
  }

  /// Bumped whenever the archive in use changes or the memory cache is cleared. A tile read that
  /// started under an older generation (for example while the installed map files were being
  /// swapped) may still return its result to its caller, but it is not stored in the cache: the
  /// data may come from files that are no longer in use.
  static int _cacheGeneration = 0;

  // Memory cache for structured tile data: "$z/$x/$y" → _CachedTile (tracks canonical sourceKey for overzoom deduplication)
  static final Map<String, _CachedTile> _tileDataCache = {};
  static final List<String> _cacheKeys = [];
  static const int _maxCacheSize = 50;

  /// For unit testing only. If set, this directory will be used instead of [getTemporaryDirectory].
  static Directory? cacheDirectoryOverride;

  /// For unit testing only. If set, this client will be used for HTTP requests.
  static http.Client? httpClientOverride;

  static void _saveToCache(String key, _CachedTile entry, [int? generation]) {
    if (generation != null && generation != _cacheGeneration) return;
    if (_tileDataCache.containsKey(key)) {
      _cacheKeys.remove(key);
    }
    _tileDataCache[key] = entry;
    _cacheKeys.add(key);
    if (_cacheKeys.length > _maxCacheSize) {
      final oldest = _cacheKeys.removeAt(0);
      _tileDataCache.remove(oldest);
    }
  }

  static void clearMemoryCache() {
    _cacheGeneration++;
    _tileDataCache.clear();
    _cacheKeys.clear();
  }

  /// 回傳 [lat],[lon] 在 [zoom] 下對應的 tile key（格式："z/x/y"）。
  static String tileKeyFor(double lat, double lon, [int zoom = _defaultZoom]) {
    final (tx, ty) = _latLonToTile(lat, lon, zoom);
    return '$zoom/$tx/$ty';
  }

  /// [相容舊版 3D 視角介面]
  /// 回傳 [lat],[lon] 周圍 3x3 tiles 的道路 Polyline 清單。
  static Future<(List<List<GeoPoint>> roads, bool success)> fetchNearbyRoads(
      double lat, double lon,
      {http.Client? client,
      String? apiKey,
      TileSourceMode? sourceMode,
      OfflineTileArchive? customArchive}) async {
    final (tileData, success) = await fetchNearbyTileData(
      lat,
      lon,
      zoom: _defaultZoom,
      client: client,
      apiKey: apiKey,
      sourceMode: sourceMode,
      customArchive: customArchive,
    );
    final roads = tileData.roads.map((r) => r.points).toList();
    return (roads, success);
  }

  /// [新版 2D 俯視/完整圖資介面]
  /// 回傳 [lat],[lon] 周圍 3x3 tiles 的完整結構化資料（路網、水文、建築、土地利用）。
  static Future<(MapTileData tileData, bool success)> fetchNearbyTileData(
      double lat, double lon,
      {int zoom = _defaultZoom,
      http.Client? client,
      String? apiKey,
      TileSourceMode? sourceMode,
      OfflineTileArchive? customArchive,
      bool forceRefresh = false}) async {
    final (tx, ty) = _latLonToTile(lat, lon, zoom);
    final futures = <Future<_CachedTile?>>[];
    final mode = sourceMode ?? defaultTileSourceMode;
    final archive = customArchive ?? offlineArchive;
    final inFlightOffline = <String, Future<MapTileData?>>{};
    final generation = _cacheGeneration;

    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        futures.add(_fetchSingleTile(
          tx + dx,
          ty + dy,
          zoom,
          client: client ?? httpClientOverride,
          apiKey: apiKey,
          sourceMode: mode,
          archive: archive,
          inFlightOffline: inFlightOffline,
          generation: generation,
          forceRefresh: forceRefresh,
        ));
      }
    }

    final results = await Future.wait(futures);
    bool success = true;
    var mergedData = const MapTileData();
    final seenSourceKeys = <String>{};

    for (final result in results) {
      if (result == null) {
        success = false;
      } else if (seenSourceKeys.add(result.sourceKey) && !result.data.isEmpty) {
        mergedData = mergedData.merge(result.data);
      }
    }
    return (mergedData, success);
  }

  static Future<MapTileData?> _loadOfflineTile(
    OfflineTileArchive archive,
    int z,
    int tx,
    int ty,
    String tileKey,
    Map<String, Future<MapTileData?>> inFlightOffline,
    bool forceRefresh,
    int generation,
  ) {
    if (!forceRefresh) {
      final cached = _tileDataCache[tileKey];
      if (cached != null && cached.sourceKey == tileKey) {
        _cacheKeys.remove(tileKey);
        _cacheKeys.add(tileKey);
        return Future<MapTileData?>.value(cached.data);
      }
    }

    final existing = inFlightOffline[tileKey];
    if (existing != null) return existing;

    final future = () async {
      try {
        // 區域交界的圖磚可能同時存在於多個區域檔：全部讀出並合併（與檔案順序無關、重複只畫一次）
        final variants = canonicalTileVariants(await archive.getTileVariants(z, tx, ty));
        if (variants.isEmpty) return null;
        final data = variants.length == 1
            ? _parseMvt(variants.first, tx, ty, z)
            : mergeTileSources([for (final v in variants) _parseMvt(v, tx, ty, z)]);
        _saveToCache(tileKey, _CachedTile(tileKey, data), generation);
        return data;
      } catch (e) {
        print('RoadTileFetcher: failed reading $tileKey from Offline Archive: $e');
        return null;
      }
    }();
    inFlightOffline[tileKey] = future;
    return future;
  }

  static Future<_CachedTile?> _fetchSingleTile(
      int tx, int ty, int z,
      {http.Client? client,
      String? apiKey,
      TileSourceMode sourceMode = TileSourceMode.hybrid,
      OfflineTileArchive? archive,
      required Map<String, Future<MapTileData?>> inFlightOffline,
      required int generation,
      bool forceRefresh = false}) async {
    final key = '$z/$tx/$ty';

    // 1. 檢查記憶體快取 (Memory Cache)
    if (!forceRefresh && _tileDataCache.containsKey(key)) {
      _cacheKeys.remove(key);
      _cacheKeys.add(key);
      return _tileDataCache[key]!;
    }

    // 2. 若模式包含離線檢索 (hybrid 或 offlineOnly)，優先從本地離線圖磚庫查詢
    if (sourceMode != TileSourceMode.onlineHereOnly && archive != null) {
      // 2.1 精確圖磚查詢
      final exactData = await _loadOfflineTile(
        archive,
        z,
        tx,
        ty,
        key,
        inFlightOffline,
        forceRefresh,
        generation,
      );
      if (exactData != null) {
        print('RoadTileFetcher: loaded $key from Offline Archive (${exactData.roads.length} roads)');
        return _CachedTile(key, exactData);
      }

      // 2.2 超縮放查詢 (Overzooming): 當請求高 Zoom (如 16, 17) 但離線庫僅收錄至 Z14/Z15 時，
      // 自動向上檢索父圖磚向量資料，並以父圖磚 key 作為 canonical sourceKey 以避免 3x3 重複合併
      if (z > 14) {
        for (int parentZ = z - 1; parentZ >= 14; parentZ--) {
          final shift = z - parentZ;
          final ptx = tx >> shift;
          final pty = ty >> shift;
          final parentKey = '$parentZ/$ptx/$pty';

          final parentData = await _loadOfflineTile(
            archive,
            parentZ,
            ptx,
            pty,
            parentKey,
            inFlightOffline,
            forceRefresh,
            generation,
          );
          if (parentData != null) {
            final entry = _CachedTile(parentKey, parentData);
            _saveToCache(key, entry, generation);
            print('RoadTileFetcher: loaded $key via Overzooming from $parentKey (${parentData.roads.length} roads)');
            return entry;
          }
        }
      }

      // 若為 offlineOnly 且離線庫中無該圖磚，直接回傳空資料（不發送網路請求）
      if (sourceMode == TileSourceMode.offlineOnly) {
        print('RoadTileFetcher: $key not found in Offline Archive (offlineOnly mode)');
        return _CachedTile(key, const MapTileData());
      }
    } else if (sourceMode == TileSourceMode.offlineOnly) {
      // offlineOnly 但未設定離線圖資庫
      print('RoadTileFetcher: offlineOnly mode active but no Offline Archive configured');
      return _CachedTile(key, const MapTileData());
    }

    // 3. 檢查持久化本機檔案快取 (Persistent File Cache)
    File? cacheFile;
    try {
      final tempDir = cacheDirectoryOverride ?? await getTemporaryDirectory();
      final roadsCacheDir = Directory('${tempDir.path}/roads_cache');
      if (!await roadsCacheDir.exists()) {
        await roadsCacheDir.create(recursive: true);
      }
      cacheFile = File('${roadsCacheDir.path}/${z}_${tx}_$ty.omv');
    } catch (e) {
      print('RoadTileFetcher: failed to init persistent cache dir: $e');
    }

    if (!forceRefresh && cacheFile != null && await cacheFile.exists()) {
      try {
        final lastModified = await cacheFile.lastModified();
        final age = DateTime.now().difference(lastModified);
        if (age.inDays < 14) {
          final bodyBytes = await cacheFile.readAsBytes();
          final data = _parseMvt(bodyBytes, tx, ty, z);
          final entry = _CachedTile(key, data);
          _saveToCache(key, entry, generation);
          print('RoadTileFetcher: loaded $key from persistent cache (age: ${age.inDays} days)');
          return entry;
        } else {
          print('RoadTileFetcher: persistent cache expired for $key (${age.inDays} days old)');
        }
      } catch (e) {
        print('RoadTileFetcher: failed to read cache file: $e');
      }
    }

    // 4. 快取與離線庫皆未命中，從 HERE 雲端 API 下載
    final keyToUse = apiKey ?? _apiKey;
    final url =
        'https://vector.hereapi.com/v2/vectortiles/base/mc/$z/$tx/$ty/omv'
        '?apikey=$keyToUse';

    try {
      final httpClient = client ?? http.Client();
      final shouldCloseClient = client == null && httpClientOverride == null;
      final response = await httpClient
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      if (shouldCloseClient) {
        httpClient.close();
      }

      if (response.statusCode != 200) {
        print('RoadTileFetcher: HTTP ${response.statusCode} for $key');
        return null;
      }
      final bodyBytes = response.bodyBytes;
      final data = _parseMvt(bodyBytes, tx, ty, z);
      final entry = _CachedTile(key, data);

      // 寫入記憶體與檔案快取
      _saveToCache(key, entry, generation);
      if (cacheFile != null) {
        try {
          await cacheFile.writeAsBytes(bodyBytes);
          print('RoadTileFetcher: saved $key to persistent cache');
        } catch (e) {
          print('RoadTileFetcher: failed to write cache file: $e');
        }
      }

      print('RoadTileFetcher: fetched ${data.roads.length} roads for tile $key from HERE API');
      return entry;
    } catch (e) {
      print('RoadTileFetcher error for $key: $e');
      return null;
    }
  }

  // ── Tile coordinate helpers ──────────────────────────────────────────────

  static (int x, int y) _latLonToTile(double lat, double lon, int z) {
    final n = pow(2, z).toInt();
    final x = ((lon + 180.0) / 360.0 * n).floor().clamp(0, n - 1);
    final latRad = lat * pi / 180.0;
    final y = ((1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / pi) / 2.0 * n)
        .floor()
        .clamp(0, n - 1);
    return (x, y);
  }

  static GeoPoint _tilePixelToGeoPoint(
      double px, double py, int tileX, int tileY, int z, int extent) {
    final n = pow(2, z);
    final lon = (tileX + px / extent) / n * 360.0 - 180.0;
    final latRad =
        atan(_sinh(pi * (1.0 - 2.0 * (tileY + py / extent) / n)));
    return GeoPoint(latRad * 180.0 / pi, lon);
  }

  // ── Mapbox Vector Tile (protobuf) parser ─────────────────────────────────

  static const List<String> _roadNameKeys = [
    'name',
    'name:ja',
    'name:zh',
    'name:zh-Hant',
    'name:zh-TW',
    'name_zh',
    'name:nonlatin',
    'name_int',
    'name:en',
    'name_en',
    'name:latin',
  ];

  static const List<String> _featureNameKeys = [
    'name',
    'name:ja',
    'name:zh',
    'name:zh-Hant',
    'name:zh-TW',
    'name_zh',
    'name:nonlatin',
    'name:en',
  ];

  // 濾除不適宜行車之類別（HERE OMV + OpenMapTiles transportation.class）
  static const Set<String> _nonDrivableKinds = {
    'railway',
    'ferry',
    'runway',
    'taxiway',
    'pier',
    'rail',
    'transit',
    'path',
    'track',
    'raceway',
    'aerialway',
  };

  static const List<String> _roadLayerNames = ['roads', 'transportation', 'transportation_name'];
  static const List<String> _waterLayerNames = ['water', 'waterway', 'ocean'];
  static const List<String> _buildingLayerNames = ['buildings', 'building'];
  static const List<String> _landuseLayerNames = ['landuse', 'earth', 'landuse_a', 'landcover', 'park'];

  static MapTileData _parseMvt(
      Uint8List bytes, int tileX, int tileY, int z) {
    final waterPolygons = <MapFeaturePolygon>[];
    final waterLines = <List<GeoPoint>>[];
    final buildingPolygons = <MapFeaturePolygon>[];
    final landusePolygons = <MapFeaturePolygon>[];
    final roads = <RoadFeature>[];

    final reader = _ProtoReader(bytes);

    while (reader.hasMore) {
      final tag = reader.readVarint();
      final fieldNum = tag >> 3;
      final wireType = tag & 0x7;

      if (fieldNum == 3 && wireType == 2) {
        // Layer
        final layerBytes = reader.readLengthDelimited();
        _parseLayer(
          layerBytes,
          tileX,
          tileY,
          z,
          waterPolygons: waterPolygons,
          waterLines: waterLines,
          buildingPolygons: buildingPolygons,
          landusePolygons: landusePolygons,
          roads: roads,
        );
      } else {
        reader.skipField(wireType);
      }
    }

    return MapTileData(
      waterPolygons: waterPolygons,
      waterLines: waterLines,
      buildingPolygons: buildingPolygons,
      landusePolygons: landusePolygons,
      roads: roads,
    );
  }

  static void _parseLayer(
    Uint8List bytes,
    int tileX,
    int tileY,
    int z, {
    required List<MapFeaturePolygon> waterPolygons,
    required List<List<GeoPoint>> waterLines,
    required List<MapFeaturePolygon> buildingPolygons,
    required List<MapFeaturePolygon> landusePolygons,
    required List<RoadFeature> roads,
  }) {
    String layerName = '';
    int extent = 4096;
    final features = <_RawFeature>[];
    final keys = <String>[];
    final values = <dynamic>[];
    final reader = _ProtoReader(bytes);

    while (reader.hasMore) {
      final tag = reader.readVarint();
      final fieldNum = tag >> 3;
      final wireType = tag & 0x7;

      switch (fieldNum) {
        case 1: // name
          layerName = reader.readString();
          break;
        case 2: // feature
          final featureBytes = reader.readLengthDelimited();
          features.add(_parseFeature(featureBytes));
          break;
        case 3: // keys
          keys.add(reader.readString());
          break;
        case 4: // values (repeated Value)
          final valueBytes = reader.readLengthDelimited();
          values.add(_parseValue(valueBytes));
          break;
        case 5: // extent
          extent = reader.readVarint();
          break;
        default:
          reader.skipField(wireType);
      }
    }

    // 1. 路網圖層 (roads)
    if (_roadLayerNames.contains(layerName)) {
      for (final f in features) {
        if (f.geomType != 2) continue; // LineString only

        final roadKind = _extractTag(f.tags, keys, values, ['kind', 'type', 'class']);
        final roadName = _extractTag(f.tags, keys, values, _roadNameKeys);
        final sortKeyVal = _extractTag(f.tags, keys, values, ['sort_key', 'layer', 'level']);
        final sortKey = sortKeyVal != null ? int.tryParse(sortKeyVal) ?? 0 : 0;

        if (roadKind != null && _nonDrivableKinds.contains(roadKind)) {
          continue;
        }

        final lines = _decodeLines(f.geometry, tileX, tileY, z, extent);
        for (final line in lines) {
          roads.add(RoadFeature(
            points: line,
            name: roadName,
            kind: roadKind,
            sortKey: sortKey,
          ));
        }
      }
      return;
    }

    // 2. 水文圖層 (water / waterway)
    if (_waterLayerNames.contains(layerName)) {
      for (final f in features) {
        final kind = _extractTag(f.tags, keys, values, ['kind', 'type']);
        final name = _extractTag(f.tags, keys, values, _featureNameKeys);

        if (f.geomType == 3) {
          // Polygon
          final polys = _decodePolygons(f.geometry, tileX, tileY, z, extent, kind: kind, name: name);
          waterPolygons.addAll(polys);
        } else if (f.geomType == 2) {
          // LineString
          final lines = _decodeLines(f.geometry, tileX, tileY, z, extent);
          waterLines.addAll(lines);
        }
      }
      return;
    }

    // 3. 建築圖層 (buildings / building)
    if (_buildingLayerNames.contains(layerName)) {
      for (final f in features) {
        if (f.geomType != 3) continue; // Polygon only
        final kind = _extractTag(f.tags, keys, values, ['kind', 'type']);
        final name = _extractTag(f.tags, keys, values, _featureNameKeys);
        final polys = _decodePolygons(f.geometry, tileX, tileY, z, extent, kind: kind, name: name);
        buildingPolygons.addAll(polys);
      }
      return;
    }

    // 4. 土地利用/綠地圖層 (landuse / earth)
    if (_landuseLayerNames.contains(layerName)) {
      for (final f in features) {
        if (f.geomType != 3) continue; // Polygon only
        final kind = _extractTag(f.tags, keys, values, ['kind', 'type']);
        final name = _extractTag(f.tags, keys, values, _featureNameKeys);
        final polys = _decodePolygons(f.geometry, tileX, tileY, z, extent, kind: kind, name: name);
        landusePolygons.addAll(polys);
      }
      return;
    }
  }

  static String? _extractTag(
      List<int> tags, List<String> keys, List<dynamic> values, List<String> targetKeys) {
    // 依據 targetKeys 的優先順序（例如優先取本地 name / name:ja，次之取中文標籤，最後為英文）
    for (final targetKey in targetKeys) {
      for (int i = 0; i < tags.length - 1; i += 2) {
        final keyIdx = tags[i];
        final valIdx = tags[i + 1];
        if (keyIdx < keys.length && valIdx < values.length) {
          if (keys[keyIdx] == targetKey) {
            final val = values[valIdx];
            if (val != null && val.toString().trim().isNotEmpty) {
              return val.toString().trim();
            }
          }
        }
      }
    }
    return null;
  }

  static _RawFeature _parseFeature(Uint8List bytes) {
    int geomType = 0;
    List<int> geometry = [];
    List<int> tags = [];
    final reader = _ProtoReader(bytes);

    while (reader.hasMore) {
      final tag = reader.readVarint();
      final fieldNum = tag >> 3;
      final wireType = tag & 0x7;

      switch (fieldNum) {
        case 2: // tags (packed uint32)
          tags = reader.readPackedVarint();
          break;
        case 3: // type
          geomType = reader.readVarint();
          break;
        case 4: // geometry (packed uint32)
          geometry = reader.readPackedVarint();
          break;
        default:
          reader.skipField(wireType);
      }
    }
    return _RawFeature(geomType, geometry, tags);
  }

  static dynamic _parseValue(Uint8List bytes) {
    final reader = _ProtoReader(bytes);
    while (reader.hasMore) {
      final tag = reader.readVarint();
      final fieldNum = tag >> 3;
      final wireType = tag & 0x7;

      switch (fieldNum) {
        case 1: // string_value
          return reader.readString();
        case 2: // float_value
          reader.skipField(wireType);
          break;
        case 3: // double_value
          reader.skipField(wireType);
          break;
        case 4: // int_value
          return reader.readVarint();
        case 5: // uint_value
          return reader.readVarint();
        case 6: // sint_value
          final v = reader.readVarint();
          return (v >> 1) ^ -(v & 1); // zigzag decode for sint
        case 7: // bool_value
          return reader.readVarint() != 0;
        default:
          reader.skipField(wireType);
      }
    }
    return null;
  }

  // ── Geometry Decoders ───────────────────────────────────────────────────

  static List<List<GeoPoint>> _decodeLines(
      List<int> cmds, int tileX, int tileY, int z, int extent) {
    final lines = <List<GeoPoint>>[];
    List<GeoPoint>? current;
    int cx = 0, cy = 0;
    int i = 0;

    while (i < cmds.length) {
      final cmd = cmds[i++];
      final cmdId = cmd & 0x7;
      final count = cmd >> 3;

      if (cmdId == 1) {
        // MoveTo
        if (current != null && current.length >= 2) lines.add(current);
        current = [];
        for (int j = 0; j < count; j++) {
          if (i + 1 >= cmds.length) break;
          cx += _zigzagDecode(cmds[i++]);
          cy += _zigzagDecode(cmds[i++]);
          current.add(_tilePixelToGeoPoint(
              cx.toDouble(), cy.toDouble(), tileX, tileY, z, extent));
        }
      } else if (cmdId == 2) {
        // LineTo
        for (int j = 0; j < count; j++) {
          if (i + 1 >= cmds.length) break;
          cx += _zigzagDecode(cmds[i++]);
          cy += _zigzagDecode(cmds[i++]);
          current?.add(_tilePixelToGeoPoint(
              cx.toDouble(), cy.toDouble(), tileX, tileY, z, extent));
        }
      } else if (cmdId == 7) {
        // ClosePath
        if (current != null && current.length >= 2) {
          current.add(current.first); // close ring
        }
      } else {
        break; // unknown command, stop
      }
    }
    if (current != null && current.length >= 2) lines.add(current);
    return lines;
  }

  static List<MapFeaturePolygon> _decodePolygons(
      List<int> cmds, int tileX, int tileY, int z, int extent,
      {String? kind, String? name}) {
    final polygons = <MapFeaturePolygon>[];
    final rings = <List<GeoPoint>>[];
    List<GeoPoint>? currentRing;
    int cx = 0, cy = 0;
    int i = 0;

    while (i < cmds.length) {
      final cmd = cmds[i++];
      final cmdId = cmd & 0x7;
      final count = cmd >> 3;

      if (cmdId == 1) {
        // MoveTo
        if (currentRing != null && currentRing.length >= 3) {
          rings.add(currentRing);
        }
        currentRing = [];
        for (int j = 0; j < count; j++) {
          if (i + 1 >= cmds.length) break;
          cx += _zigzagDecode(cmds[i++]);
          cy += _zigzagDecode(cmds[i++]);
          currentRing.add(_tilePixelToGeoPoint(
              cx.toDouble(), cy.toDouble(), tileX, tileY, z, extent));
        }
      } else if (cmdId == 2) {
        // LineTo
        for (int j = 0; j < count; j++) {
          if (i + 1 >= cmds.length) break;
          cx += _zigzagDecode(cmds[i++]);
          cy += _zigzagDecode(cmds[i++]);
          currentRing?.add(_tilePixelToGeoPoint(
              cx.toDouble(), cy.toDouble(), tileX, tileY, z, extent));
        }
      } else if (cmdId == 7) {
        // ClosePath
        if (currentRing != null && currentRing.length >= 2) {
          if (currentRing.first.lat != currentRing.last.lat ||
              currentRing.first.lon != currentRing.last.lon) {
            currentRing.add(currentRing.first);
          }
          rings.add(currentRing);
          currentRing = null;
        }
      } else {
        break;
      }
    }

    if (currentRing != null && currentRing.length >= 3) {
      rings.add(currentRing);
    }

    if (rings.isNotEmpty) {
      polygons.add(MapFeaturePolygon(rings: rings, kind: kind, name: name));
    }
    return polygons;
  }

  static int _zigzagDecode(int n) => (n >> 1) ^ -(n & 1);

  /// dart:math 不含雙曲函數，手動實作 sinh
  static double _sinh(double x) => (exp(x) - exp(-x)) / 2.0;
}

class _CachedTile {
  final String sourceKey;
  final MapTileData data;
  const _CachedTile(this.sourceKey, this.data);
}

class _RawFeature {
  final int geomType;
  final List<int> geometry;
  final List<int> tags;
  _RawFeature(this.geomType, this.geometry, this.tags);
}

// ── Minimal protobuf binary reader ──────────────────────────────────────────

class _ProtoReader {
  final Uint8List _bytes;
  int _pos = 0;

  _ProtoReader(this._bytes);

  bool get hasMore => _pos < _bytes.length;

  int readVarint() {
    int result = 0;
    int shift = 0;
    while (_pos < _bytes.length) {
      final b = _bytes[_pos++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) break;
      shift += 7;
    }
    return result;
  }

  Uint8List readLengthDelimited() {
    final len = readVarint();
    final slice = _bytes.sublist(_pos, _pos + len);
    _pos += len;
    return slice;
  }

  String readString() {
    final bytes = readLengthDelimited();
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return String.fromCharCodes(bytes);
    }
  }

  List<int> readPackedVarint() {
    final bytes = readLengthDelimited();
    final reader = _ProtoReader(bytes);
    final result = <int>[];
    while (reader.hasMore) {
      result.add(reader.readVarint());
    }
    return result;
  }

  void skipField(int wireType) {
    switch (wireType) {
      case 0: // varint
        readVarint();
        break;
      case 1: // 64-bit
        _pos += 8;
        break;
      case 2: // length-delimited
        final len = readVarint();
        _pos += len;
        break;
      case 5: // 32-bit
        _pos += 4;
        break;
      default:
        _pos = _bytes.length; // unknown, abort
    }
  }
}
