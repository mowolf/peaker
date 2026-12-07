"""Build Peaker's offline named-range index from GMBA Mountain Inventory v2 (CC BY 4.0).

Input: https://data.earthenv.org/mountains/standard/GMBA_Inventory_v2.0_standard.zip
Citation: Snethlage et al., GMBA-EarthEnv, https://doi.org/10.48601/earthenv-t9k2-1407

Little-endian PKMR: magic, u32 uncompressed byte count and raw DEFLATE payload.
The payload starts with a u16 record count, ordered most specific first. Each
record has four u16-length UTF-8 names (en, de, es, fr) and a u32 ring count.
Each ring has a u32 point count, then signed i16 delta pairs in hundredths of a
degree (longitude, latitude); the first point's deltas are relative to (0, 0).
"""

from __future__ import annotations

import argparse
import struct
import zlib
from pathlib import Path

from .outlines import rings

FEATURES = {"Mountain range with well-recognized name", "Geographically-defined sub-range", "Highland or plateau"}
TOLERANCE = 0.008


def encode(archive: Path) -> bytes:
    import pyogrio
    from shapely import from_wkb

    columns = ["MapName", "Name_EN", "Name_DE", "Name_ES", "Name_FR", "Feature", "Hier_Lvl", "Area"]
    meta, _, geometry, arrays = pyogrio.raw.read(f"/vsizip/{archive.resolve()}", columns=columns)
    fields = dict(zip(meta["fields"], arrays))
    order = sorted(
        (i for i, feature in enumerate(fields["Feature"]) if feature in FEATURES and geometry[i] is not None),
        key=lambda i: (-int(fields["Hier_Lvl"][i]), float(fields["Area"][i])),
    )
    body = bytearray()
    count = 0
    for i in order:
        name = fields["Name_EN"][i] or fields["MapName"][i]
        if not name:
            continue
        shapes = rings(from_wkb(geometry[i]), TOLERANCE)
        if not shapes:
            continue
        names = (name, *(fields[key][i] or "" for key in ("Name_DE", "Name_ES", "Name_FR")))
        for label in names:
            text = label.strip().encode("utf-8")
            body += struct.pack("<H", len(text)) + text
        body += struct.pack("<I", len(shapes))
        for ring in shapes:
            body += struct.pack("<I", len(ring))
            deltas = []
            x = y = 0
            for lon, lat in ring:
                nx, ny = round(lon * 100), round(lat * 100)
                deltas.extend(((nx - x + 32768) % 65536 - 32768, ny - y))
                x, y = nx, ny
            body += struct.pack(f"<{len(deltas)}h", *deltas)
        count += 1
    payload = struct.pack("<H", count) + body
    compressor = zlib.compressobj(level=9, wbits=-15)
    return b"PKMR" + struct.pack("<I", len(payload)) + compressor.compress(payload) + compressor.flush()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="GMBA Inventory v2 standard shapefile ZIP")
    parser.add_argument("output", type=Path, help="path to MountainRanges.bin")
    args = parser.parse_args()
    args.output.write_bytes(encode(args.archive))
