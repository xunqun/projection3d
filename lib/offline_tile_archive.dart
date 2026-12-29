import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// 離線向量圖磚封裝庫抽象介面 (Offline Tile Archive Interface)
abstract class OfflineTileArchive {
  /// 依據 (z, x, y) 讀取對應的 MVT Protobuf 二進位資料（已解壓）
  Future<Uint8List?> getTile(int z, int x, int y);

  /// 回傳收錄該圖磚的所有版本（已解壓）。單一檔案至多一筆；
  /// 聚合多個區域檔時，兩個檔都收錄的圖磚（區域交界）會回傳多筆，
  /// 呼叫端應合併而非只取其中一筆。沒有任何檔案收錄時回傳空清單。
  Future<List<Uint8List>> getTileVariants(int z, int x, int y);

  /// 檢查是否包含該圖磚
  bool containsTile(int z, int x, int y);

  /// 包含的圖磚總數
  int get tileCount;

  /// 取得所有收錄之圖磚 Key 清單 ("$z/$x/$y")
  List<String> get allTileKeys;

  /// 釋放底層資源（例如開啟中的檔案控制代碼）
  Future<void> close();
}

/// 單筆圖磚索引項目中繼資料
class TileIndexEntry {
  final int z;
  final int x;
  final int y;
  final int offset;
  final int length;
  final int flags;

  const TileIndexEntry({
    required this.z,
    required this.x,
    required this.y,
    required this.offset,
    required this.length,
    this.flags = 0,
  });

  bool get isGzipCompressed => (flags & CompactMvtArchive.flagGzip) != 0;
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
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) async {
    final bytes = _tiles['$z/$x/$y'];
    return bytes == null ? const <Uint8List>[] : <Uint8List>[bytes];
  }

  @override
  bool containsTile(int z, int x, int y) => _tiles.containsKey('$z/$x/$y');

  @override
  int get tileCount => _tiles.length;

  @override
  List<String> get allTileKeys => _tiles.keys.toList();

  @override
  Future<void> close() async {}
}

/// 單一二進位極簡 MVT 離線圖資庫 (Compact MVT Archive)
///
/// 檔案格式規格 (Magic: MVTA v1 / v2):
/// ┌────────────────────────────────────────────────────────┐
/// │ Header (16 Bytes, Big-Endian)                          │
/// │ - Magic: 'MVTA' (4 Bytes: 0x4D, 0x56, 0x54, 0x41)       │
/// │ - Version: uint32 (4 Bytes: 1 或 2)                    │
/// │ - Tile Count: uint32 (4 Bytes)                         │
/// │ - Index Offset: uint32 (4 Bytes, default 16)           │
/// ├────────────────────────────────────────────────────────┤
/// │ v1 Index Table (Tile Count * 17 Bytes)                 │
/// │ - z: uint8 (1B), x: uint32 (4B), y: uint32 (4B)        │
/// │ - dataOffset: uint32 (4B), dataLength: uint32 (4B)     │
/// ├────────────────────────────────────────────────────────┤
/// │ v2 Index Table (Tile Count * 22 Bytes, 依 z/x/y 排序)   │
/// │ - z: uint8 (1B), x: uint32 (4B), y: uint32 (4B)        │
/// │ - dataOffset: uint64 (8B), dataLength: uint32 (4B)     │
/// │ - flags: uint8 (1B; bit0 = 1 表示單磚 gzip 壓縮)        │
/// ├────────────────────────────────────────────────────────┤
/// │ MVT Data Payload (v1 原始 protobuf；v2 依 flags 解壓)   │
/// └────────────────────────────────────────────────────────┘
class CompactMvtArchive implements OfflineTileArchive {
  static const int magic = 0x4D565441; // 'MVTA'
  static const int headerSize = 16;
  static const int version1 = 1;
  static const int version2 = 2;
  static const int indexEntrySizeV1 = 17;
  static const int indexEntrySizeV2 = 22;
  static const int flagGzip = 0x01;

  final int formatVersion;
  final Uint8List? _buffer;
  final RandomAccessFile? _raf;
  final int _totalLength;
  final _TileIndexTable _table;
  bool _closed = false;
  Future<void> _ioQueue = Future<void>.value();

  CompactMvtArchive._memory({
    required this.formatVersion,
    required Uint8List buffer,
    required _TileIndexTable table,
  })  : _buffer = buffer,
        _raf = null,
        _totalLength = buffer.length,
        _table = table;

  CompactMvtArchive._file({
    required this.formatVersion,
    required RandomAccessFile raf,
    required int fileLength,
    required _TileIndexTable table,
  })  : _buffer = null,
        _raf = raf,
        _totalLength = fileLength,
        _table = table;

  /// 從完整的二進位記憶體緩衝區載入離線庫（支援 MVTA v1 與 v2）
  factory CompactMvtArchive.fromBytes(Uint8List bytes) {
    if (bytes.length < headerSize) {
      throw const FormatException('CompactMvtArchive: 檔案長度小於 16 Bytes');
    }

    final header = _parseHeader(bytes, bytes.length);
    final indexByteLength = header.count * header.entrySize;
    final indexSlice = Uint8List.sublistView(
      bytes,
      header.indexOffset,
      header.indexOffset + indexByteLength,
    );
    final table = _TileIndexTable.parse(indexSlice, header.count, header.version, bytes.length);

    return CompactMvtArchive._memory(
      formatVersion: header.version,
      buffer: bytes,
      table: table,
    );
  }

  /// 以 RandomAccessFile 從本地檔案開啟離線庫（僅將 Header 與索引表載入記憶體，支援 v1 與 v2）
  static Future<CompactMvtArchive> fromFile(File file) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      final fileLength = await raf.length();
      if (fileLength < headerSize) {
        throw const FormatException('CompactMvtArchive: 檔案長度小於 16 Bytes');
      }

      await raf.setPosition(0);
      final headerBytes = await raf.read(headerSize);
      if (headerBytes.length < headerSize) {
        throw const FormatException('CompactMvtArchive: 無法讀取完整 Header');
      }

      final header = _parseHeader(headerBytes, fileLength);
      final indexByteLength = header.count * header.entrySize;
      final Uint8List indexBytes;
      if (indexByteLength == 0) {
        indexBytes = Uint8List(0);
      } else {
        await raf.setPosition(header.indexOffset);
        indexBytes = await raf.read(indexByteLength);
        if (indexBytes.length < indexByteLength) {
          throw const FormatException('CompactMvtArchive: 索引表不完整');
        }
      }

      final table = _TileIndexTable.parse(indexBytes, header.count, header.version, fileLength);
      return CompactMvtArchive._file(
        formatVersion: header.version,
        raf: raf,
        fileLength: fileLength,
        table: table,
      );
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  /// 工具方法：將一組 (z, x, y) -> MVT Bytes 打包編譯為單一 CompactMvtArchive 二進位檔案。
  ///
  /// [formatVersion] 預設為 1（向下相容）；設為 2 時使用 22-byte 索引（uint64 offset + flags），
  /// 且當 [compress] 為 true 時會將每個圖磚以 gzip 壓縮。
  static Uint8List buildArchive(
    Map<String, Uint8List> tileMap, {
    int formatVersion = version1,
    bool compress = true,
  }) {
    if (formatVersion != version1 && formatVersion != version2) {
      throw ArgumentError.value(formatVersion, 'formatVersion', '僅支援版本 1 或 2');
    }

    final parsedTiles = <({int z, int x, int y, Uint8List data})>[];
    for (final entry in tileMap.entries) {
      final parts = entry.key.split('/');
      if (parts.length != 3) continue;
      parsedTiles.add((
        z: int.parse(parts[0]),
        x: int.parse(parts[1]),
        y: int.parse(parts[2]),
        data: entry.value,
      ));
    }

    parsedTiles.sort((a, b) => _compareCoords(a.z, a.x, a.y, b.z, b.x, b.y));

    final entrySize = formatVersion == version1 ? indexEntrySizeV1 : indexEntrySizeV2;
    const indexOffset = headerSize;
    final indexSize = parsedTiles.length * entrySize;
    final dataStartOffset = indexOffset + indexSize;

    int currentDataOffset = dataStartOffset;
    final entries = <TileIndexEntry>[];
    final dataBuffers = <Uint8List>[];

    for (final tile in parsedTiles) {
      Uint8List payload = tile.data;
      int flags = 0;
      if (formatVersion == version2 && compress) {
        final encoded = gzip.encode(payload);
        payload = encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
        flags = flagGzip;
      }

      if (formatVersion == version1 && currentDataOffset > 0xFFFFFFFF) {
        throw const FormatException('CompactMvtArchive v1: offset 超出 uint32 上限，請改用 v2');
      }

      entries.add(TileIndexEntry(
        z: tile.z,
        x: tile.x,
        y: tile.y,
        offset: currentDataOffset,
        length: payload.length,
        flags: flags,
      ));
      dataBuffers.add(payload);
      currentDataOffset += payload.length;
    }

    final totalSize = currentDataOffset;
    final resultBytes = Uint8List(totalSize);
    final bd = ByteData.sublistView(resultBytes);

    // 1. Write Header
    bd.setUint32(0, magic);
    bd.setUint32(4, formatVersion);
    bd.setUint32(8, entries.length);
    bd.setUint32(12, indexOffset);

    // 2. Write Index
    int indexCursor = indexOffset;
    for (final e in entries) {
      bd.setUint8(indexCursor, e.z);
      bd.setUint32(indexCursor + 1, e.x);
      bd.setUint32(indexCursor + 5, e.y);
      if (formatVersion == version1) {
        bd.setUint32(indexCursor + 9, e.offset);
        bd.setUint32(indexCursor + 13, e.length);
      } else {
        _writeUint64BigEndian(bd, indexCursor + 9, e.offset);
        bd.setUint32(indexCursor + 17, e.length);
        bd.setUint8(indexCursor + 21, e.flags);
      }
      indexCursor += entrySize;
    }

    // 3. Write Data
    for (int i = 0; i < entries.length; i++) {
      final e = entries[i];
      final d = dataBuffers[i];
      resultBytes.setRange(e.offset, e.offset + e.length, d);
    }

    return resultBytes;
  }

  /// 是否有圖磚資料超出檔案長度（檔案下載或傳輸不完整）
  bool get isTruncated => _table.isTruncated;

  /// 查詢指定圖磚的索引項目中繼資料（若不存在回傳 null）
  TileIndexEntry? getTileEntry(int z, int x, int y) {
    final idx = _table.find(z, x, y);
    if (idx < 0) return null;
    return TileIndexEntry(
      z: _table.zs[idx],
      x: _table.xs[idx],
      y: _table.ys[idx],
      offset: _table.offsets[idx],
      length: _table.lengths[idx],
      flags: _table.flags[idx],
    );
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _ioQueue = _ioQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  @override
  Future<Uint8List?> getTile(int z, int x, int y) async {
    if (_closed) return null;
    final idx = _table.find(z, x, y);
    if (idx < 0) return null;

    final offset = _table.offsets[idx];
    final length = _table.lengths[idx];
    final flags = _table.flags[idx];

    if (offset < 0 || offset > _totalLength || length > _totalLength - offset) {
      return null;
    }
    if (length == 0) {
      return Uint8List(0);
    }

    final Uint8List? rawBytes;
    if (_buffer != null) {
      rawBytes = Uint8List.sublistView(_buffer, offset, offset + length);
    } else {
      rawBytes = await _synchronized(() async {
        if (_closed || _raf == null) return null;
        await _raf.setPosition(offset);
        final data = await _raf.read(length);
        if (data.length < length) return null;
        return data;
      });
    }

    if (rawBytes == null) return null;
    if ((flags & flagGzip) != 0) {
      final decoded = gzip.decode(rawBytes);
      return decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
    }
    return rawBytes;
  }

  @override
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) async {
    final bytes = await getTile(z, x, y);
    return bytes == null ? const <Uint8List>[] : <Uint8List>[bytes];
  }

  @override
  bool containsTile(int z, int x, int y) => !_closed && _table.find(z, x, y) >= 0;

  @override
  int get tileCount => _table.count;

  @override
  List<String> get allTileKeys => _table.allTileKeys();

  @override
  Future<void> close() {
    if (_raf == null) {
      _closed = true;
      return Future<void>.value();
    }
    return _synchronized(() async {
      if (_closed) return;
      _closed = true;
      await _raf.close();
    });
  }

  static _MvtaHeader _parseHeader(Uint8List headerBytes, int totalLength) {
    final bd = ByteData.sublistView(headerBytes);
    final fileMagic = bd.getUint32(0);
    if (fileMagic != magic) {
      throw FormatException(
        'CompactMvtArchive: 無效的 Magic 標頭 (0x${fileMagic.toRadixString(16)})',
      );
    }

    final fileVersion = bd.getUint32(4);
    if (fileVersion != version1 && fileVersion != version2) {
      throw FormatException('CompactMvtArchive: 不支援的格式版本 ($fileVersion)');
    }

    final count = bd.getUint32(8);
    final indexOffset = bd.getUint32(12);
    final entrySize = fileVersion == version1 ? indexEntrySizeV1 : indexEntrySizeV2;

    if (indexOffset < headerSize || indexOffset > totalLength) {
      throw FormatException('CompactMvtArchive: 無效的索引表位移 ($indexOffset)');
    }

    final available = totalLength - indexOffset;
    if (count > available ~/ entrySize) {
      throw const FormatException('CompactMvtArchive: 索引表不完整或已截斷');
    }

    return _MvtaHeader(
      version: fileVersion,
      count: count,
      indexOffset: indexOffset,
      entrySize: entrySize,
    );
  }
}

/// 聚合多個離線圖磚庫，支援同時查詢多個區域檔案（例如台灣＋日本關東＋日本關西）。
///
/// 對每個 [CompactMvtArchive] 以 O(log N) 二分搜尋定位圖磚，僅在命中時才觸發磁碟隨機讀取。
/// 區域交界的圖磚可能同時存在於兩個檔案、且各自只含自己那一側的道路：
/// [getTileVariants] 回傳所有版本供呼叫端合併；[getTile] 只回傳依傳入順序
/// 第一個命中的版本（舊行為，僅供不需要合併的呼叫端使用）。
class CompositeOfflineTileArchive implements OfflineTileArchive {
  final List<OfflineTileArchive> _archives;

  CompositeOfflineTileArchive(Iterable<OfflineTileArchive> archives)
      : _archives = List<OfflineTileArchive>.unmodifiable(archives);

  List<OfflineTileArchive> get archives => _archives;

  int get archiveCount => _archives.length;

  @override
  Future<Uint8List?> getTile(int z, int x, int y) async {
    for (final archive in _archives) {
      if (!archive.containsTile(z, x, y)) continue;
      try {
        final bytes = await archive.getTile(z, x, y);
        if (bytes != null) return bytes;
      } catch (e) {
        print('CompositeOfflineTileArchive: failed reading $z/$x/$y, trying next archive: $e');
      }
    }
    return null;
  }

  @override
  Future<List<Uint8List>> getTileVariants(int z, int x, int y) async {
    final variants = <Uint8List>[];
    for (final archive in _archives) {
      if (!archive.containsTile(z, x, y)) continue;
      try {
        variants.addAll(await archive.getTileVariants(z, x, y));
      } catch (e) {
        print('CompositeOfflineTileArchive: failed reading $z/$x/$y from one archive, skipping it: $e');
      }
    }
    return variants;
  }

  @override
  bool containsTile(int z, int x, int y) {
    for (final archive in _archives) {
      if (archive.containsTile(z, x, y)) return true;
    }
    return false;
  }

  @override
  int get tileCount => _archives.fold(0, (sum, a) => sum + a.tileCount);

  @override
  List<String> get allTileKeys => {
        for (final archive in _archives) ...archive.allTileKeys,
      }.toList();

  @override
  Future<void> close() async {
    Object? firstError;
    StackTrace? firstStack;
    for (final archive in _archives) {
      try {
        await archive.close();
      } catch (e, st) {
        firstError ??= e;
        firstStack ??= st;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}

class _MvtaHeader {
  final int version;
  final int count;
  final int indexOffset;
  final int entrySize;

  const _MvtaHeader({
    required this.version,
    required this.count,
    required this.indexOffset,
    required this.entrySize,
  });
}

class _TileIndexTable {
  final int count;
  final Uint8List zs;
  final Uint32List xs;
  final Uint32List ys;
  final Int64List offsets;
  final Uint32List lengths;
  final Uint8List flags;
  final bool isTruncated;

  const _TileIndexTable({
    required this.count,
    required this.zs,
    required this.xs,
    required this.ys,
    required this.offsets,
    required this.lengths,
    required this.flags,
    required this.isTruncated,
  });

  factory _TileIndexTable.parse(Uint8List indexBytes, int count, int version, int totalLength) {
    final zs = Uint8List(count);
    final xs = Uint32List(count);
    final ys = Uint32List(count);
    final offsets = Int64List(count);
    final lengths = Uint32List(count);
    final flags = Uint8List(count);

    final entrySize = version == CompactMvtArchive.version1
        ? CompactMvtArchive.indexEntrySizeV1
        : CompactMvtArchive.indexEntrySizeV2;
    final bd = ByteData.sublistView(indexBytes);

    bool isSorted = true;
    bool isTruncated = false;
    int prevZ = -1;
    int prevX = -1;
    int prevY = -1;

    int cursor = 0;
    for (int i = 0; i < count; i++) {
      final z = bd.getUint8(cursor);
      final x = bd.getUint32(cursor + 1);
      final y = bd.getUint32(cursor + 5);
      final int offset;
      final int length;
      final int entryFlags;

      if (version == CompactMvtArchive.version1) {
        offset = bd.getUint32(cursor + 9);
        length = bd.getUint32(cursor + 13);
        entryFlags = 0;
      } else {
        offset = _readUint64BigEndian(bd, cursor + 9);
        length = bd.getUint32(cursor + 17);
        entryFlags = bd.getUint8(cursor + 21);
      }

      zs[i] = z;
      xs[i] = x;
      ys[i] = y;
      offsets[i] = offset;
      lengths[i] = length;
      flags[i] = entryFlags;

      if (offset > totalLength || length > totalLength - offset) {
        isTruncated = true;
      }

      if (i > 0 && _compareCoords(prevZ, prevX, prevY, z, x, y) > 0) {
        isSorted = false;
      }
      prevZ = z;
      prevX = x;
      prevY = y;

      cursor += entrySize;
    }

    if (isSorted || count <= 1) {
      return _TileIndexTable(
        count: count,
        zs: zs,
        xs: xs,
        ys: ys,
        offsets: offsets,
        lengths: lengths,
        flags: flags,
        isTruncated: isTruncated,
      );
    }

    // 既有 v1 檔（例如依 TMS Y 升冪寫入的 taiwan_minimal.mvta）在 XYZ Y 上可能非升冪，
    // 載入時整理成排序平行陣列以維持 O(log N) 二分搜尋。
    final order = List<int>.generate(count, (i) => i);
    order.sort((a, b) => _compareCoords(zs[a], xs[a], ys[a], zs[b], xs[b], ys[b]));

    final sortedZs = Uint8List(count);
    final sortedXs = Uint32List(count);
    final sortedYs = Uint32List(count);
    final sortedOffsets = Int64List(count);
    final sortedLengths = Uint32List(count);
    final sortedFlags = Uint8List(count);

    for (int i = 0; i < count; i++) {
      final src = order[i];
      sortedZs[i] = zs[src];
      sortedXs[i] = xs[src];
      sortedYs[i] = ys[src];
      sortedOffsets[i] = offsets[src];
      sortedLengths[i] = lengths[src];
      sortedFlags[i] = flags[src];
    }

    return _TileIndexTable(
      count: count,
      zs: sortedZs,
      xs: sortedXs,
      ys: sortedYs,
      offsets: sortedOffsets,
      lengths: sortedLengths,
      flags: sortedFlags,
      isTruncated: isTruncated,
    );
  }

  int find(int z, int x, int y) {
    int lo = 0;
    int hi = count - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >>> 1;
      final cmp = _compareCoords(zs[mid], xs[mid], ys[mid], z, x, y);
      if (cmp == 0) return mid;
      if (cmp < 0) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return -1;
  }

  List<String> allTileKeys() => List<String>.generate(
        count,
        (i) => '${zs[i]}/${xs[i]}/${ys[i]}',
      );
}

int _compareCoords(int z1, int x1, int y1, int z2, int x2, int y2) {
  if (z1 != z2) return z1 - z2;
  if (x1 != x2) return x1 - x2;
  return y1 - y2;
}

int _readUint64BigEndian(ByteData bd, int byteOffset) {
  final hi = bd.getUint32(byteOffset, Endian.big);
  final lo = bd.getUint32(byteOffset + 4, Endian.big);
  if (hi >= 0x80000000) {
    throw const FormatException('CompactMvtArchive: offset 超出 63-bit 支援範圍');
  }
  return (hi * 0x100000000) + lo;
}

void _writeUint64BigEndian(ByteData bd, int byteOffset, int value) {
  if (value < 0) {
    throw ArgumentError.value(value, 'value', 'offset 不可為負數');
  }
  final hi = value ~/ 0x100000000;
  final lo = value & 0xFFFFFFFF;
  bd.setUint32(byteOffset, hi, Endian.big);
  bd.setUint32(byteOffset + 4, lo, Endian.big);
}
