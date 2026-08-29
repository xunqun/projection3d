import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'canvas3d_widget.dart';
import 'offline_tile_archive.dart';
import 'projection3d.dart';
import 'road_tile_fetcher.dart';
import 'top_down_canvas.dart';
import 'top_down_pic_generator.dart';
import 'top_down_svg_generator.dart';
import 'top_down_widget.dart';

void main() {
  runApp(const Projection3dDemoApp());
}

typedef MyApp = Projection3dDemoApp;

class Projection3dDemoApp extends StatelessWidget {
  const Projection3dDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Projection3D & TopDown Map Preview',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFEA580C),
          brightness: Brightness.dark,
          surface: const Color(0xFF1C1917),
          primary: const Color(0xFFEA580C),
          secondary: const Color(0xFFD97706),
        ),
        scaffoldBackgroundColor: const Color(0xFF0C0A09),
      ),
      home: const MapPreviewPage(),
    );
  }
}

class MapPreviewPage extends StatefulWidget {
  const MapPreviewPage({super.key});

  @override
  State<MapPreviewPage> createState() => _MapPreviewPageState();
}

enum ViewMode { perspective3d, topDown2d }

class _MapPreviewPageState extends State<MapPreviewPage> {
  int _counter = 0;
  ViewMode _viewMode = ViewMode.topDown2d;

  // 導航路線與相機/車輛起點
  final GeoPoint _camera = GeoPoint(22.963207, 120.219099, 50);
  final GeoPoint _lookAt = GeoPoint(22.9632, 120.21989, 0);

  final List<GeoPoint> _polyline = [
    GeoPoint(22.963207, 120.219099),
    GeoPoint(22.9632, 120.21989),
    GeoPoint(22.96474, 120.21985),
    GeoPoint(22.96474, 120.22016),
    GeoPoint(22.96475, 120.22077),
    GeoPoint(22.96476, 120.22104),
    GeoPoint(22.96476, 120.22128),
    GeoPoint(22.96477, 120.22205),
    GeoPoint(22.96479, 120.2228),
    GeoPoint(22.96479, 120.22316),
  ];

  // 3D 舊版道路資料
  List<List<GeoPoint>> _nearbyRoads = [];

  // 2D 俯視完整結構化圖資
  MapTileData _tileData = const MapTileData();
  bool _isLoading = false;
  String _statusMessage = '載入中...';

  // 2D 控制選項
  int _selectedZoom = 14;
  MapThemeMode _selectedTheme = MapThemeMode.dark;
  TileSourceMode _selectedSourceMode = TileSourceMode.offlineOnly;
  double _heading = 90.0;
  bool _autoHeading = true;
  bool _showWater = true;
  bool _showBuildings = true;
  bool _showLanduse = true;
  bool _showRoadNames = true;
  bool _showGuidance = true;

  NaviGuidanceInfo get _mockGuidanceInfo => const NaviGuidanceInfo(
        turnDistance: '70 公尺',
        roadName: '大同路二段',
        remainingTime: '17 分',
        destinationDistance: '6.9公里',
        eta: '13 : 28',
      );

  // 匯出測試結果
  String _exportStats = '';

  @override
  void initState() {
    super.initState();
    _initOfflineArchiveAndLoad();
  }

  Future<void> _initOfflineArchiveAndLoad() async {
    try {
      final byteData = await rootBundle.load('assets/maps/taiwan_minimal.mvta');
      final bytes = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final archive = CompactMvtArchive.fromBytes(bytes);
      RoadTileFetcher.setOfflineArchive(archive);
      print('RoadTileFetcher: successfully loaded embedded offline archive with ${archive.tileCount} tiles');
    } catch (e) {
      print('RoadTileFetcher: no embedded offline archive in assets ($e)');
    }
    await _loadTileData();
  }

  Future<void> _loadTileData({bool forceRefresh = false}) async {
    setState(() {
      _isLoading = true;
      _statusMessage = '正在請求 Zoom $_selectedZoom 圖磚 [${_sourceModeLabel(_selectedSourceMode)}]...';
    });

    final (tileData, success) = await RoadTileFetcher.fetchNearbyTileData(
      _camera.lat,
      _camera.lon,
      zoom: _selectedZoom,
      sourceMode: _selectedSourceMode,
      forceRefresh: forceRefresh,
    );

    if (mounted) {
      setState(() {
        _isLoading = false;
        _tileData = tileData;
        _nearbyRoads = tileData.roads.map((r) => r.points).toList();
        _statusMessage = success
            ? '已載入 ${tileData.roads.length} 條道路、${tileData.buildingPolygons.length} 棟建築、${tileData.waterPolygons.length} 處水文 (Zoom $_selectedZoom | ${_sourceModeLabel(_selectedSourceMode)})'
            : '圖磚載入失敗，已顯示快取/空資料';
      });
    }
  }

  String _sourceModeLabel(TileSourceMode mode) {
    switch (mode) {
      case TileSourceMode.hybrid:
        return '⚡ 混合模式';
      case TileSourceMode.offlineOnly:
        return '📦 本地離線';
      case TileSourceMode.onlineHereOnly:
        return '☁️ HERE 雲端';
    }
  }

  void _incrementCounter() {
    setState(() {
      _counter++;
    });
  }

  Future<Uint8List> _generateJpg({Size size = const Size(800, 800)}) async {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    final topDownCanvas = TopDownCanvas(
      currentPosition: _camera,
      lookAt: _autoHeading ? _lookAt : null,
      heading: _autoHeading ? null : _heading,
      polyline: _polyline,
      tileData: _tileData,
      screenSize: size,
      zoom: _selectedZoom,
      showRoadNames: _showRoadNames,
      showWater: _showWater,
      showBuildings: _showBuildings,
      showLanduse: _showLanduse,
      themeMode: _selectedTheme,
      guidanceInfo: _showGuidance ? _mockGuidanceInfo : null,
    );
    topDownCanvas.paint(canvas, size);
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.width.toInt(), size.height.toInt());
    final byteData = await image.toByteData(format: ImageByteFormat.png);
    if (byteData == null) throw Exception('無法產生 PNG 點陣資料');
    final decoded = img.decodeImage(byteData.buffer.asUint8List());
    if (decoded == null) throw Exception('無法解碼點陣圖');
    return Uint8List.fromList(img.encodeJpg(decoded, quality: 85));
  }

  String _generateSvg({Size size = const Size(800, 800)}) {
    final topDownCanvas = TopDownCanvas(
      currentPosition: _camera,
      lookAt: _autoHeading ? _lookAt : null,
      heading: _autoHeading ? null : _heading,
      polyline: _polyline,
      tileData: _tileData,
      screenSize: size,
      zoom: _selectedZoom,
      showRoadNames: _showRoadNames,
      showWater: _showWater,
      showBuildings: _showBuildings,
      showLanduse: _showLanduse,
      themeMode: _selectedTheme,
      guidanceInfo: _showGuidance ? _mockGuidanceInfo : null,
    );
    return topDownCanvas.toSvg();
  }

  void _openShareOptions() {
    final themeName = _selectedTheme == MapThemeMode.dark ? '🌙 暗色 HUD' : '☀️ 亮色暖沙';
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1C1917),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.share, color: Color(0xFFEA580C)),
                    const SizedBox(width: 8),
                    Text(
                      '選擇匯出與分享方式',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFFFAFAF9),
                          ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '2D 俯視導航地圖 ($themeName, Zoom $_selectedZoom)',
                  style: const TextStyle(color: Color(0xFFA8A29E), fontSize: 13),
                ),
                const SizedBox(height: 16),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF292524),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.image, color: Color(0xFFEA580C)),
                  ),
                  title: const Text('分享 JPG 點陣圖 (.jpg)', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('適用於車載 HUD、藍牙串流與相簿檢視', style: TextStyle(color: Color(0xFFA8A29E), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _shareFiles(shareJpg: true, shareSvg: false);
                  },
                ),
                const Divider(color: Color(0xFF44403C), height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF292524),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.polyline, color: Color(0xFFD97706)),
                  ),
                  title: const Text('分享 SVG 向量圖 (.svg)', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('無損向量格式，文字與幾何線條清晰銳利', style: TextStyle(color: Color(0xFFA8A29E), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _shareFiles(shareJpg: false, shareSvg: true);
                  },
                ),
                const Divider(color: Color(0xFF44403C), height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF292524),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.folder_zip_outlined, color: Color(0xFFF97316)),
                  ),
                  title: const Text('全部打包分享 (JPG + SVG)', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('同時分享點陣與向量兩種檔案', style: TextStyle(color: Color(0xFFA8A29E), fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _shareFiles(shareJpg: true, shareSvg: true);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _shareFiles({required bool shareJpg, required bool shareSvg}) async {
    try {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Row(
            children: [
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
              SizedBox(width: 12),
              Text('正在產生並匯出地圖檔案...'),
            ],
          ),
          duration: Duration(milliseconds: 1500),
        ),
      );

      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final filesToShare = <XFile>[];

      if (shareJpg) {
        final jpgBytes = await _generateJpg(size: const Size(600, 600));
        final jpgPath = '${tempDir.path}/topdown_map_z${_selectedZoom}_$timestamp.jpg';
        final file = File(jpgPath);
        await file.writeAsBytes(jpgBytes);
        filesToShare.add(XFile(jpgPath, mimeType: 'image/jpeg', name: 'topdown_map_z$_selectedZoom.jpg'));
      }

      if (shareSvg) {
        final svgStr = _generateSvg(size: const Size(600, 600));
        final svgPath = '${tempDir.path}/topdown_map_z${_selectedZoom}_$timestamp.svg';
        final file = File(svgPath);
        await file.writeAsString(svgStr);
        filesToShare.add(XFile(svgPath, mimeType: 'image/svg+xml', name: 'topdown_map_z$_selectedZoom.svg'));
      }

      if (filesToShare.isNotEmpty && mounted) {
        final result = await Share.shareXFiles(
          filesToShare,
          text: 'Projection3D 2D 俯視導航地圖 (Zoom $_selectedZoom, 經緯度: ${_camera.lat.toStringAsFixed(4)}, ${_camera.lon.toStringAsFixed(4)})',
          subject: 'Projection3D 導航地圖匯出',
        );
        if (mounted) {
          setState(() {
            _exportStats = '已觸發分享：共 ${filesToShare.length} 個檔案 (${result.status.name})';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('匯出分享失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  GeoPoint? _closestPointOnPolyline(List<GeoPoint> polyline, GeoPoint camera) {
    double minDist = double.infinity;
    GeoPoint? closest;
    List<double> cam = camera.toECEF();
    for (int i = 0; i < polyline.length - 1; i++) {
      List<double> a = polyline[i].toECEF();
      List<double> b = polyline[i + 1].toECEF();
      List<double> ab = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
      List<double> ac = [cam[0] - a[0], cam[1] - a[1], cam[2] - a[2]];
      double abLen2 = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
      double t = abLen2 == 0 ? 0 : (ab[0] * ac[0] + ab[1] * ac[1] + ab[2] * ac[2]) / abLen2;
      t = t.clamp(0, 1);
      List<double> proj = [a[0] + ab[0] * t, a[1] + ab[1] * t, a[2] + ab[2] * t];
      double dist = sqrt(pow(cam[0] - proj[0], 2) + pow(cam[1] - proj[1], 2) + pow(cam[2] - proj[2], 2));
      if (dist < minDist) {
        minDist = dist;
        closest = GeoPoint(
          polyline[i].lat + (polyline[i + 1].lat - polyline[i].lat) * t,
          polyline[i].lon + (polyline[i + 1].lon - polyline[i].lon) * t,
          polyline[i].alt + (polyline[i + 1].alt - polyline[i].alt) * t,
        );
      }
    }
    return closest;
  }

  @override
  Widget build(BuildContext context) {
    final closest = _closestPointOnPolyline(_polyline, _camera);
    int startIdx = 0;
    for (int i = 0; i < _polyline.length - 1; i++) {
      if (closest != null &&
          ((_polyline[i].lat - closest.lat) * (_polyline[i + 1].lat - closest.lat) <= 0) &&
          ((_polyline[i].lon - closest.lon) * (_polyline[i + 1].lon - closest.lon) <= 0)) {
        startIdx = i + 1;
        break;
      }
    }
    final filteredPolyline = [
      if (closest != null) closest,
      ..._polyline.sublist(startIdx),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Projection3D & TopDown 預覽'),
        backgroundColor: const Color(0xFF1C1917),
        actions: [
          IconButton(
            tooltip: '強制重新抓取 API (忽略快取)',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : () => _loadTileData(forceRefresh: true),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 1. 視角切換器 (3D vs 2D 俯視)
              SegmentedButton<ViewMode>(
                segments: const [
                  ButtonSegment(
                    value: ViewMode.perspective3d,
                    label: Text('3D 透視視角'),
                    icon: Icon(Icons.view_in_ar),
                  ),
                  ButtonSegment(
                    value: ViewMode.topDown2d,
                    label: Text('2D 俯視地圖'),
                    icon: Icon(Icons.map_outlined),
                  ),
                ],
                selected: {_viewMode},
                onSelectionChanged: (set) {
                  setState(() {
                    _viewMode = set.first;
                  });
                },
              ),
              const SizedBox(height: 12),

              // 狀態文字
              Text(
                _statusMessage,
                style: TextStyle(
                  color: _isLoading ? const Color(0xFFEA580C) : const Color(0xFFA8A29E),
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 12),

              // 2. 核心繪製畫布 (依配色主題顯示底色與邊框)
              Container(
                width: 360,
                height: 360,
                decoration: BoxDecoration(
                  color: _viewMode == ViewMode.topDown2d && _selectedTheme == MapThemeMode.light
                      ? const Color(0xFFF5F3EF)
                      : Colors.black,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _viewMode == ViewMode.topDown2d && _selectedTheme == MapThemeMode.light
                        ? const Color(0xFFD6D3D1)
                        : const Color(0xFF44403C),
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFEA580C).withValues(alpha: 0.15),
                      blurRadius: 16,
                      spreadRadius: 2,
                    )
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: _viewMode == ViewMode.perspective3d
                    ? Canvas3dWidget(
                        polyline: filteredPolyline,
                        camera: _camera,
                        lookAt: _lookAt,
                        currentPosition: _lookAt,
                        nearbyRoads: _nearbyRoads,
                        size: const Size(360, 360),
                        guidanceInfo: _showGuidance ? _mockGuidanceInfo : null,
                      )
                    : TopDownMapWidget(
                        currentPosition: _camera,
                        lookAt: _autoHeading ? _lookAt : null,
                        heading: _autoHeading ? null : _heading,
                        polyline: filteredPolyline,
                        tileData: _tileData,
                        size: const Size(360, 360),
                        zoom: _selectedZoom,
                        showWater: _showWater,
                        showBuildings: _showBuildings,
                        showLanduse: _showLanduse,
                        showRoadNames: _showRoadNames,
                        themeMode: _selectedTheme,
                        guidanceInfo: _showGuidance ? _mockGuidanceInfo : null,
                      ),
              ),
              const SizedBox(height: 12),

              // 導航指引 (HUD Overlay) 切換開關
              FilterChip(
                label: const Text('導航指引 (HUD Overlay)'),
                selected: _showGuidance,
                onSelected: (val) => setState(() => _showGuidance = val),
              ),
              const SizedBox(height: 12),

              // 3. 控制面板 (依視角顯示不同參數)
              if (_viewMode == ViewMode.topDown2d) ...[
                // 圖資來源選擇器 (混合 vs 離線 vs 雲端)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    const Text('圖資來源：', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    SegmentedButton<TileSourceMode>(
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: const [
                        ButtonSegment(
                          value: TileSourceMode.hybrid,
                          label: Text('⚡ 混合 (Hybrid)'),
                        ),
                        ButtonSegment(
                          value: TileSourceMode.offlineOnly,
                          label: Text('📦 本地離線'),
                        ),
                        ButtonSegment(
                          value: TileSourceMode.onlineHereOnly,
                          label: Text('☁️ HERE 雲端'),
                        ),
                      ],
                      selected: {_selectedSourceMode},
                      onSelectionChanged: (set) {
                        setState(() {
                          _selectedSourceMode = set.first;
                        });
                        _loadTileData();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // 主題配色選擇器 (暗色 HUD vs 亮色暖沙)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    const Text('地圖配色：', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    SegmentedButton<MapThemeMode>(
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: const [
                        ButtonSegment(
                          value: MapThemeMode.dark,
                          label: Text('🌙 暗色 HUD'),
                        ),
                        ButtonSegment(
                          value: MapThemeMode.light,
                          label: Text('☀️ 亮色暖沙'),
                        ),
                      ],
                      selected: {_selectedTheme},
                      onSelectionChanged: (set) {
                        setState(() {
                          _selectedTheme = set.first;
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Zoom 選擇
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    const Text('Zoom 等級：', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    ...[14, 15, 16, 17].map((z) {
                      final isSelected = _selectedZoom == z;
                      return ChoiceChip(
                        label: Text('Z$z'),
                        visualDensity: VisualDensity.compact,
                        selected: isSelected,
                        onSelected: (val) {
                          if (val && _selectedZoom != z) {
                            setState(() {
                              _selectedZoom = z;
                            });
                            _loadTileData();
                          }
                        },
                      );
                    }),
                  ],
                ),
                const SizedBox(height: 8),

                // 導航朝向 (Heading) 滑桿
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text('朝向 (Heading):', style: TextStyle(fontSize: 12)),
                    Switch(
                      value: _autoHeading,
                      onChanged: (val) {
                        setState(() {
                          _autoHeading = val;
                        });
                      },
                    ),
                    Text(_autoHeading ? '自動沿路徑' : '${_heading.toInt()}°', style: const TextStyle(fontSize: 12)),
                  ],
                ),
                if (!_autoHeading)
                  Slider(
                    min: 0,
                    max: 360,
                    value: _heading,
                    divisions: 36,
                    label: '${_heading.toInt()}°',
                    onChanged: (val) {
                      setState(() {
                        _heading = val;
                      });
                    },
                  ),

                // 圖層開關 Checkboxes
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  alignment: WrapAlignment.center,
                  children: [
                    FilterChip(
                      label: const Text('水文 (Water)'),
                      selected: _showWater,
                      onSelected: (val) => setState(() => _showWater = val),
                    ),
                    FilterChip(
                      label: const Text('建築 (Buildings)'),
                      selected: _showBuildings,
                      onSelected: (val) => setState(() => _showBuildings = val),
                    ),
                    FilterChip(
                      label: const Text('綠地 (Landuse)'),
                      selected: _showLanduse,
                      onSelected: (val) => setState(() => _showLanduse = val),
                    ),
                    FilterChip(
                      label: const Text('路名 (Road Names)'),
                      selected: _showRoadNames,
                      onSelected: (val) => setState(() => _showRoadNames = val),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 匯出與分享按鈕
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFEA580C),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.share),
                  label: const Text('匯出與分享地圖 (Share)', style: TextStyle(fontWeight: FontWeight.bold)),
                  onPressed: _openShareOptions,
                ),
                if (_exportStats.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(_exportStats, style: const TextStyle(color: Color(0xFF22C55E), fontSize: 12)),
                ],
              ] else ...[
                // 3D 視角原有按鍵
                Text('點擊次數：$_counter', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  onPressed: _incrementCounter,
                  icon: const Icon(Icons.touch_app),
                  label: const Text('點擊測試計數'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
