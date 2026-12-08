"""Rivers and streams from OpenStreetMap, drawn as blue lines on the map (docs/pack-format.md, "Waterways").

Ways tagged ``waterway=river|canal`` (kind ``RIVER``) and ``waterway=stream`` (kind ``STREAM``); parts in a
tunnel or culvert are left out. Each way is simplified (Douglas–Peucker, ``TOLERANCE_M``), its points rounded to
1e-5° (~1 m), and split into pieces per 1°×1° tile: a piece holds the segments that touch its tile, so drawing a
tile's pieces covers every line through it. Data © OpenStreetMap contributors, ODbL.

Blob per tile (table ``waterways``, all integers little-endian varints, signed ones zigzag-encoded):

    repeated: kind (1 byte), point count n (varint), then n points: the first as (lon, lat) in 1e-5° from the
    tile's south-west corner (signed), each next one as the difference to the one before (signed)
"""

from __future__ import annotations

import gzip
import json
import math
from array import array
from dataclasses import dataclass
from pathlib import Path

from ..tiles import TileId

RIVER = 0  # river, canal
STREAM = 1

KINDS = {"river": RIVER, "canal": RIVER, "stream": STREAM}
FILTERS = [("waterway", k) for k in KINDS]

# Douglas–Peucker tolerance: the map's finest texture pixels are ~30 m.
TOLERANCE_M = 8.0
SCALE = 100_000  # 1e-5 degrees


@dataclass
class Waterway:
    osm_id: int
    kind: int
    points: list[tuple[int, int]]  # (lon, lat) in 1e-5 degrees

    def to_list(self) -> list:
        return [self.osm_id, self.kind, [c for p in self.points for c in p]]

    @classmethod
    def from_list(cls, row: list) -> Waterway:
        flat = row[2]
        return cls(row[0], row[1], list(zip(flat[0::2], flat[1::2])))


def kind_of(tags: dict[str, str]) -> int | None:
    kind = KINDS.get(tags.get("waterway", ""))
    if kind is None or tags.get("tunnel", "no") != "no":
        return None
    return kind


def simplify(points: list[tuple[float, float]], tolerance_m: float = TOLERANCE_M) -> list[tuple[int, int]]:
    """Douglas–Peucker on (lon, lat) in metres around the line, then rounded to 1e-5°; repeated points dropped."""
    if len(points) < 2:
        return []
    from shapely.geometry import LineString

    k = math.cos(math.radians(points[0][1]))
    line = LineString([(lon * k * 111_320, lat * 111_320) for lon, lat in points])
    out: list[tuple[int, int]] = []
    for x, y in line.simplify(tolerance_m, preserve_topology=False).coords:
        p = (round(x / (k * 111_320) * SCALE), round(y / 111_320 * SCALE))
        if not out or out[-1] != p:
            out.append(p)
    return out if len(out) >= 2 else []


def read_osm_waterways(path: Path | str) -> list[Waterway]:
    """Rivers, canals and streams in an OSM file (.osm.pbf or .osm XML), simplified.

    Two passes filtered in C++ by pyosmium: the tagged ways (their node IDs), then the locations of just those
    nodes, kept in sorted numpy arrays (millions of stream nodes in large countries).
    """
    import numpy as np
    import osmium

    ways: list[tuple[int, int, np.ndarray]] = []
    fp = osmium.FileProcessor(str(path), osmium.osm.WAY).with_filter(osmium.filter.TagFilter(*FILTERS))
    for way in fp:
        kind = kind_of({t.k: t.v for t in way.tags})
        if kind is not None and len(way.nodes) >= 2:
            ways.append((way.id, kind, np.fromiter((n.ref for n in way.nodes), dtype=np.int64, count=len(way.nodes))))
    if not ways:
        return []
    ids = np.unique(np.concatenate([refs for _, _, refs in ways]))
    lon = np.full(len(ids), np.nan)
    lat = np.full(len(ids), np.nan)
    # Compact buffers: tens of millions of stream nodes in large countries. The filter takes the numpy array as it
    # is (a list of Python ints would cost ~36 bytes per node, over a GB for Germany or France).
    found_ids, found_lon, found_lat = array("q"), array("d"), array("d")
    fp = osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(osmium.filter.IdFilter(ids))
    for node in fp:
        if node.location.valid():
            found_ids.append(node.id)
            found_lon.append(node.location.lon)
            found_lat.append(node.location.lat)
    if found_ids:
        at = np.searchsorted(ids, np.frombuffer(found_ids, dtype=np.int64))
        lon[at] = np.frombuffer(found_lon)
        lat[at] = np.frombuffer(found_lat)
    out: list[Waterway] = []
    for way_id, kind, refs in ways:
        at = np.searchsorted(ids, refs)
        x, y = lon[at], lat[at]
        ok = ~np.isnan(x)
        pts = simplify(list(zip(x[ok].tolist(), y[ok].tolist())))
        if pts:
            out.append(Waterway(way_id, kind, pts))
    return out


def write_cache(path: Path, ways: list[Waterway]) -> None:
    from ..http import write_atomic

    write_atomic(path, gzip.compress(json.dumps([w.to_list() for w in ways], separators=(",", ":")).encode()))


def read_cache(path: Path) -> list[Waterway]:
    return [Waterway.from_list(r) for r in json.loads(gzip.decompress(path.read_bytes()))]


def unique_waterways(ways: list[Waterway]) -> list[Waterway]:
    """One per OSM way (neighbouring extracts overlap at the border)."""
    by_id: dict[int, Waterway] = {}
    for w in ways:
        by_id.setdefault(w.osm_id, w)
    return list(by_id.values())


def _tiles_of_segment(a: tuple[int, int], b: tuple[int, int]) -> set[tuple[int, int]]:
    """(lat, lon) of the tiles the segment's bounding box touches (segments are short: at most a few)."""
    lon0, lon1 = sorted((a[0], b[0]))
    lat0, lat1 = sorted((a[1], b[1]))
    return {(la, lo) for la in range(lat0 // SCALE, lat1 // SCALE + 1)
            for lo in range(lon0 // SCALE, lon1 // SCALE + 1)}


def split_by_tile(ways: list[Waterway]) -> dict[TileId, list[tuple[int, list[tuple[int, int]]]]]:
    """Pieces per tile: runs of consecutive segments that touch the tile."""
    out: dict[TileId, list[tuple[int, list[tuple[int, int]]]]] = {}
    for w in ways:
        open_pieces: dict[tuple[int, int], list[tuple[int, int]]] = {}
        for a, b in zip(w.points, w.points[1:]):
            tiles = _tiles_of_segment(a, b)
            for key in list(open_pieces):
                if key not in tiles:
                    _close(out, key, w.kind, open_pieces.pop(key))
            for key in tiles:
                piece = open_pieces.get(key)
                if piece is None:
                    open_pieces[key] = [a, b]
                else:
                    piece.append(b)
        for key, piece in open_pieces.items():
            _close(out, key, w.kind, piece)
    return out


def _close(out: dict, key: tuple[int, int], kind: int, piece: list[tuple[int, int]]) -> None:
    lat, lon = key
    if -90 <= lat <= 89 and -180 <= lon <= 179:
        out.setdefault(TileId(lat, lon), []).append((kind, piece))


def _varint(v: int, buf: bytearray) -> None:
    while True:
        byte = v & 0x7F
        v >>= 7
        if v:
            buf.append(byte | 0x80)
        else:
            buf.append(byte)
            return


def _zigzag(v: int) -> int:
    return (-v << 1) - 1 if v < 0 else v << 1


def encode_tile(tile: TileId, pieces: list[tuple[int, list[tuple[int, int]]]]) -> bytes:
    buf = bytearray()
    ox, oy = tile.lon * SCALE, tile.lat * SCALE
    for kind, points in pieces:
        buf.append(kind)
        _varint(len(points), buf)
        px, py = ox, oy
        for x, y in points:
            _varint(_zigzag(x - px), buf)
            _varint(_zigzag(y - py), buf)
            px, py = x, y
    return bytes(buf)


def decode_tile(tile: TileId, data: bytes) -> list[tuple[int, list[tuple[int, int]]]]:
    """Inverse of ``encode_tile`` (tests; the app has its own decoder)."""
    pos = 0

    def varint() -> int:
        nonlocal pos
        v = shift = 0
        while True:
            byte = data[pos]
            pos += 1
            v |= (byte & 0x7F) << shift
            shift += 7
            if byte < 0x80:
                return v

    def signed() -> int:
        v = varint()
        return (v >> 1) ^ -(v & 1)

    out = []
    while pos < len(data):
        kind = data[pos]
        pos += 1
        n = varint()
        x, y = tile.lon * SCALE, tile.lat * SCALE
        points = []
        for _ in range(n):
            x += signed()
            y += signed()
            points.append((x, y))
        out.append((kind, points))
    return out


def encode_tiles(ways: list[Waterway], area: set[TileId]) -> dict[TileId, bytes]:
    """Blob per tile of the pack area (tiles without waterways are left out)."""
    return {t: encode_tile(t, pieces) for t, pieces in split_by_tile(ways).items() if t in area}
