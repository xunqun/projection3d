#!/usr/bin/env python3
"""
Convert MBTiles (SQLite) into CompactMvtArchive (.mvta)
"""

import gzip
import sqlite3
import struct
import sys
import os

def convert_mbtiles_to_mvta(mbtiles_path: str, mvta_path: str):
    print(f"Opening MBTiles database: {mbtiles_path}")
    conn = sqlite3.connect(mbtiles_path)
    cursor = conn.cursor()

    # Query all tiles
    cursor.execute("SELECT zoom_level, tile_column, tile_row, tile_data FROM tiles ORDER BY zoom_level, tile_column, tile_row")
    rows = cursor.fetchall()
    total_tiles = len(rows)
    print(f"Total tiles found in MBTiles: {total_tiles}")

    if total_tiles == 0:
        print("No tiles found, aborting.")
        return

    # Prepare index entries and data chunks
    # Header: 16 bytes
    # Index table: 17 bytes per tile
    header_size = 16
    index_size = 17 * total_tiles
    data_start_offset = header_size + index_size

    index_entries = []
    data_chunks = []
    current_data_offset = data_start_offset

    processed = 0
    for z, x, tms_y, raw_data in rows:
        # Convert TMS Y to XYZ Y
        y = (1 << z) - 1 - tms_y

        # Check if gzip compressed (0x1f, 0x8b)
        if len(raw_data) >= 2 and raw_data[0] == 0x1F and raw_data[1] == 0x8B:
            try:
                mvt_data = gzip.decompress(raw_data)
            except Exception:
                mvt_data = raw_data
        else:
            mvt_data = raw_data

        length = len(mvt_data)
        index_entries.append((z, x, y, current_data_offset, length))
        data_chunks.append(mvt_data)
        current_data_offset += length

        processed += 1
        if processed % 5000 == 0:
            print(f"  Processed {processed}/{total_tiles} tiles...")

    print(f"Writing to MVTA file: {mvta_path}...")
    with open(mvta_path, "wb") as f:
        # 1. Header (16 bytes: magic, version, count, indexOffset)
        # magic: 0x4D565441 ('MVTA') (4B), version: 1 (4B), count (4B), indexOffset: 16 (4B)
        header = struct.pack(">IIII", 0x4D565441, 1, total_tiles, 16)
        f.write(header)

        # 2. Index Table (17 bytes per tile)
        # z (1B uint8), x (4B uint32), y (4B uint32), offset (4B uint32), length (4B uint32)
        for z, x, y, offset, length in index_entries:
            entry = struct.pack(">BIIII", z, x, y, offset, length)
            f.write(entry)

        # 3. Data Payloads
        for chunk in data_chunks:
            f.write(chunk)

    total_bytes = os.path.getsize(mvta_path)
    print(f"✅ Conversion complete!")
    print(f"   • Output: {mvta_path}")
    print(f"   • Tiles: {total_tiles} tiles")
    print(f"   • File Size: {total_bytes / (1024 * 1024):.2f} MB ({total_bytes} bytes)")
    conn.close()

if __name__ == "__main__":
    src = sys.argv[1] if len(sys.argv) > 1 else "taiwan.mbtiles"
    dst = sys.argv[2] if len(sys.argv) > 2 else "taiwan_minimal.mvta"
    convert_mbtiles_to_mvta(src, dst)
