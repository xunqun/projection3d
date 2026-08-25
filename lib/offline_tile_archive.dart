import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 離線向量圖磚封裝庫抽象介面 (Offline Tile Archive Interface)
abstract class OfflineTileArchive {
  /// 依據 (z, x, y) 讀取對應的 MVT Protobuf 二進位資料
  Future<Uint8List?> getTile(int z, int x, int y);

  /// 檢查是否包含該圖磚
  bool containsTile(int z, int x, int y);

  /// 包含的圖磚總數
  int get tileCount;

  /// 取得所有收錄之圖磚 Key 清單 ("$z/$x/$y")
  List<String> get allTileKeys;
}

/// 記憶體內部 MVT 圖磚庫實作（適用於 Mock 測試、動態快取與內嵌資源）
class MemoryMvtTileArchive implements OfflineTileArchive {
  final Map<String, Uint8List> _tiles = {};

  MemoryMvtTileArchive([Map<String, Uint8List>? initialTiles]) {
    if (initialTiles != null) {
      _tiles.addAll(initialTiles);
    }
  }

  void addTile(int z, int x, int y, Uint8List bytes) {
    _tiles['$z/$x/$y'] = bytes;
  }

  void removeTile(int z, int x, int y) {
    _tiles.remove('$z/$x/$y');
  }

  @override
  Future<Uint8List?> getTile(int z, int x, int y) async {
    return _tiles['$z/$x/$y'];
  }

  @override
  bool containsTile(int z, int x, int y) => _tiles.containsKey('$z/$x/$y');

  @override
  int get tileCount => _tiles.length;

  @override
  List<String> get allTileKeys => _tiles.keys.toList();
}

/// 單一二進位極簡 MVT 離線圖資庫 (Compact MVT Archive)
///
/// 檔案格式規格 (Magic: MVTA v1):
/// ┌────────────────────────────────────────────────────────┐
/// │ Header (16 Bytes)                                      │
/// │ - Magic: 'MVTA' (4 Bytes: 0x4D, 0x56, 0x54, 0x41)       │
/// │ - Version: uint32 (4 Bytes, default 1)                 │
/// │ - Tile Count: uint32 (4 Bytes)                         │
/// │ - Index Offset: uint32 (4 Bytes)                       │
/// ├────────────────────────────────────────────────────────┤
/// │ Index Table (Tile Count * 17 Bytes)                    │
/// │ - z: uint8 (1 Byte)                                    │
/// │ - x: uint32 (4 Bytes, big endian)                      │
/// │ - y: uint32 (4 Bytes, big endian)                      │
/// │ - dataOffset: uint32 (4 Bytes, big endian)             │
/// │ - dataLength: uint32 (4 Bytes, big endian)             │
/// ├────────────────────────────────────────────────────────┤
/// │ Raw MVT Data Payload (Contiguous byte chunks)          │
/// └────────────────────────────────────────────────────────┘
class CompactMvtArchive implements OfflineTileArchive {
  static const int magic = 0x4D565441; // 'MVTA'
  static const int version = 1;
  static const int indexEntrySize = 17;

  final Uint8List _buffer;
  final Map<String, _TileEntry> _index = {};

  CompactMvtArchive._(this._buffer, Map<String, _TileEntry> index) {
    _index.addAll(index);
  }

  /// 從完整的二進位記憶體緩衝區載入離線庫
  factory CompactMvtArchive.fromBytes(Uint8List bytes) {
    if (bytes.length < 16) {
      throw FormatException('CompactMvtArchive: 檔案長度小於 16 Bytes');
    }

    final bd = ByteData.sublistView(bytes);
    final fileMagic = bd.getUint32(0);
    if (fileMagic != magic) {
      throw FormatException('CompactMvtArchive: 無效的 Magic 標頭 (0x${fileMagic.toRadixString(16)})');
    }

    final fileVersion = bd.getUint32(4);
    if (fileVersion != version) {
      throw FormatException('CompactMvtArchive: 不支援的格式版本 ($fileVersion)');
    }

    final count = bd.getUint32(8);
    final indexOffset = bd.getUint32(12);

    final index = <String, _TileEntry>{};
    int cursor = indexOffset;

    for (int i = 0; i < count; i++) {
      if (cursor + indexEntrySize > bytes.length) break;
      final z = bd.getUint8(cursor);
      final x = bd.getUint32(cursor + 1);
      final y = bd.getUint32(cursor + 5);
      final offset = bd.getUint32(cursor + 9);
      final length = bd.getUint32(cursor + 13);

      index['$z/$x/$y'] = _TileEntry(
        z: z,
        x: x,
        y: y,
        offset: offset,
        length: length,
      );
      cursor += indexEntrySize;
    }

    return CompactMvtArchive._(bytes, index);
  }

  /// 從本地檔案非同步載入離線庫
  static Future<CompactMvtArchive> fromFile(File file) async {
    final bytes = await file.readAsBytes();
    return CompactMvtArchive.fromBytes(bytes);
  }

  /// 工具方法：將一組 (z, x, y) -> MVT Bytes 打包編譯為單一 CompactMvtArchive 二進位檔案
  static Uint8List buildArchive(Map<String, Uint8List> tileMap) {
    final count = tileMap.length;
    final indexOffset = 16;
    final indexSize = count * indexEntrySize;
    final dataStartOffset = indexOffset + indexSize;

    // 計算總大小並配置各圖磚 offset
    int currentDataOffset = dataStartOffset;
    final entries = <_TileEntry>[];
    final dataBuffers = <Uint8List>[];

    for (final entry in tileMap.entries) {
      final parts = entry.key.split('/');
      if (parts.length != 3) continue;
      final z = int.parse(parts[0]);
      final x = int.parse(parts[1]);
      final y = int.parse(parts[2]);
      final data = entry.value;

      entries.add(_TileEntry(
        z: z,
        x: x,
        y: y,
        offset: currentDataOffset,
        length: data.length,
      ));
      dataBuffers.add(data);
      currentDataOffset += data.length;
    }

    final totalSize = currentDataOffset;
    final resultBytes = Uint8List(totalSize);
    final bd = ByteData.sublistView(resultBytes);

    // 1. Write Header
    bd.setUint32(0, magic);
    bd.setUint32(4, version);
    bd.setUint32(8, entries.length);
    bd.setUint32(12, indexOffset);

    // 2. Write Index
    int indexCursor = indexOffset;
    for (final e in entries) {
      bd.setUint8(indexCursor, e.z);
      bd.setUint32(indexCursor + 1, e.x);
      bd.setUint32(indexCursor + 5, e.y);
      bd.setUint32(indexCursor + 9, e.offset);
      bd.setUint32(indexCursor + 13, e.length);
      indexCursor += indexEntrySize;
    }

    // 3. Write Data
    for (int i = 0; i < entries.length; i++) {
      final e = entries[i];
      final d = dataBuffers[i];
      resultBytes.setRange(e.offset, e.offset + e.length, d);
    }

    return resultBytes;
  }

  @override
  Future<Uint8List?> getTile(int z, int x, int y) async {
    final entry = _index['$z/$x/$y'];
    if (entry == null) return null;
    if (entry.offset + entry.length > _buffer.length) return null;
    return Uint8List.sublistView(_buffer, entry.offset, entry.offset + entry.length);
  }

  @override
  bool containsTile(int z, int x, int y) => _index.containsKey('$z/$x/$y');

  @override
  int get tileCount => _index.length;

  @override
  List<String> get allTileKeys => _index.keys.toList();
}

class _TileEntry {
  final int z;
  final int x;
  final int y;
  final int offset;
  final int length;

  const _TileEntry({
    required this.z,
    required this.x,
    required this.y,
    required this.offset,
    required this.length,
  });
}
