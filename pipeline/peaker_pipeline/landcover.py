"""Land cover tiles (forest, rock, snow, water, …) for the map, from ESA WorldCover 2021 (10 m, CC BY 4.0).

The elevation tiles say how high the ground is; these say what it is, so the app's map can paint forests,
scree and glaciers instead of colouring by height alone. Format: docs/landcover-format.md.

One file per 1°×1° tile, like the elevation tiles, at two levels:

- ``90``: ~93 m cells (1200 rows), for every tile of a pack (~0.2 MB each);
- ``30``: ~37 m cells (3000 rows), only where the pack has 30 m elevation tiles (mountains, ~0.9 MB each).

Each cell holds the most common WorldCover class of the 10 m pixels it covers (mode, not the centre pixel: the
centre pixel would make forest edges and scree fields noisy). Columns shrink with latitude like the Copernicus
tiles (decision F-2), so cells stay roughly square.
"""

from __future__ import annotations

import logging
import os
import struct
import zlib
from collections import defaultdict
from pathlib import Path

import numpy as np
import requests

from .http import download
from .tiles import TileId

log = logging.getLogger(__name__)

# Class index in the files (0 = no data) ← WorldCover value. Keep in sync with `LandCoverClass` (PeakerKit).
WORLDCOVER_CLASSES = {
    10: 1,   # tree cover
    20: 2,   # shrubland
    30: 3,   # grassland
    40: 4,   # cropland
    50: 5,   # built-up
    60: 6,   # bare / sparse vegetation (rock, scree, sand)
    70: 7,   # snow and ice (glaciers)
    80: 8,   # permanent water bodies
    90: 9,   # herbaceous wetland
    95: 10,  # mangroves
    100: 11,  # moss and lichen
}
CLASS_NAMES = ["none", "tree", "shrub", "grass", "crop", "built", "bare", "snow", "water", "wetland", "mangrove", "moss"]
NUM_CLASSES = len(CLASS_NAMES)
_LUT = np.zeros(256, dtype=np.uint8)
for _value, _index in WORLDCOVER_CLASSES.items():
    _LUT[_value] = _index

# 10 m source pixels per cell north-south (12000 per degree), per level. Must divide 12000, also multiplied by
# the column factors (1.5, 2, 3, 5, 10) at high latitudes.
LEVELS = {"90": 10, "30": 4}
SOURCE_PER_DEGREE = 12_000
SOURCE_CELL = 3  # WorldCover files are 3°×3°

MAGIC = b"PKL1"
CODEC_DEFLATE = 1
SCHEME_WORLDCOVER_V1 = 1
# magic, south lat, west lon, rows, cols, codec, scheme, reserved (u16), payload length
HEADER = struct.Struct("<4shhHHBBHI")

ATTRIBUTION = {
    "name": "ESA WorldCover",
    "text": "Land cover: © ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021) "
            "processed by ESA WorldCover consortium, CC BY 4.0",
    "url": "https://esa-worldcover.org",
}


def column_factor(lat: int) -> float:
    """How much wider (in degrees) a cell is than tall at this latitude: the Copernicus bands."""
    a = abs(lat + 0.5)
    for limit, factor in ((50, 1.0), (60, 1.5), (70, 2.0), (80, 3.0), (85, 5.0)):
        if a < limit:
            return factor
    return 10.0


def grid_shape(tile: TileId, level: str) -> tuple[int, int, int, int]:
    """(rows, cols, source pixels per cell north-south, east-west)."""
    kr = LEVELS[level]
    kc = int(round(kr * column_factor(tile.lat)))
    return SOURCE_PER_DEGREE // kr, SOURCE_PER_DEGREE // kc, kr, kc


def mode_downsample(classes: np.ndarray, kr: int, kc: int) -> np.ndarray:
    """Most common non-zero class in each ``kr``×``kc`` block (0 where the block has no data; ties: lower class)."""
    h, w = classes.shape
    rows, cols = h // kr, w // kc
    classes = classes[: rows * kr, : cols * kc]
    best = np.zeros((rows, cols), dtype=np.uint8)
    best_count = np.zeros((rows, cols), dtype=np.uint16)
    present = np.flatnonzero(np.bincount(classes.ravel(), minlength=NUM_CLASSES))
    hit = np.empty(classes.shape, dtype=np.bool_)
    for k in present:
        if k == 0:
            continue
        np.equal(classes, k, out=hit)
        # Rows first (contiguous), then columns.
        count = hit.reshape(rows, kr, cols * kc).sum(axis=1, dtype=np.uint16).reshape(rows, cols, kc).sum(
            axis=2, dtype=np.uint16)
        better = count > best_count
        best[better] = k
        best_count[better] = count[better]
    return best


def pack_landcover(lat: int, lon: int, grid: np.ndarray) -> bytes:
    """``.pkl`` file: header + raw DEFLATE of the class bytes (row 0 = north)."""
    grid = np.ascontiguousarray(grid, dtype=np.uint8)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    payload = c.compress(grid.tobytes()) + c.flush()
    rows, cols = grid.shape
    return HEADER.pack(MAGIC, lat, lon, rows, cols, CODEC_DEFLATE, SCHEME_WORLDCOVER_V1, 0, len(payload)) + payload


def unpack_landcover(data: bytes) -> tuple[int, int, np.ndarray]:
    """(lat, lon, classes) of a ``.pkl`` file."""
    magic, lat, lon, rows, cols, codec, scheme, _, length = HEADER.unpack_from(data)
    if magic != MAGIC or codec != CODEC_DEFLATE or scheme != SCHEME_WORLDCOVER_V1:
        raise ValueError("not a PKL1 land cover tile")
    raw = zlib.decompress(data[HEADER.size : HEADER.size + length], -15)
    return lat, lon, np.frombuffer(raw, dtype=np.uint8).reshape(rows, cols)


class LandCoverSource:
    """ESA WorldCover 2021 (v200) 3°×3° GeoTIFFs from AWS Open Data, with a local download cache."""

    URL = "https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{}_Map.tif"

    def __init__(self, cache_dir: Path | str):
        self.cache_dir = Path(cache_dir) / "worldcover"
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self._missing_file = self.cache_dir / "missing.txt"

    @staticmethod
    def cell_of(tile: TileId) -> TileId:
        """The 3° WorldCover file a tile lies in (named after its south-west corner, like ours)."""
        return TileId(tile.lat // SOURCE_CELL * SOURCE_CELL, tile.lon // SOURCE_CELL * SOURCE_CELL)

    def _path(self, cell: TileId) -> Path:
        return self.cache_dir / f"{cell.name}.tif"

    def _missing(self) -> set[str]:
        return set(self._missing_file.read_text().split()) if self._missing_file.exists() else set()

    def fetch(self, cell: TileId) -> Path | None:
        """Download a 3° file (~80–110 MB) unless cached. None where WorldCover has no file (open sea)."""
        path = self._path(cell)
        if path.exists():
            return path
        if cell.name in self._missing():
            return None
        log.info("downloading WorldCover %s", cell.name)
        try:
            return download(self.URL.format(cell.name), path, timeout=300)
        except requests.HTTPError as e:
            if e.response is not None and e.response.status_code in (403, 404):  # S3: 403 for missing keys
                with open(self._missing_file, "a") as f:
                    f.write(cell.name + "\n")
                return None
            raise

    def drop(self, cell: TileId) -> None:
        self._path(cell).unlink(missing_ok=True)

    def read(self, tile: TileId) -> np.ndarray:
        """Class indices (``WORLDCOVER_CLASSES``) of the tile's 12000×12000 10 m pixels; zeros without a source."""
        cell = self.cell_of(tile)
        path = self.fetch(cell)
        if path is None:
            return np.zeros((SOURCE_PER_DEGREE, SOURCE_PER_DEGREE), dtype=np.uint8)
        import rasterio
        from rasterio.windows import Window

        with rasterio.open(path) as ds:
            col = int(round((tile.lon - ds.bounds.left) / ds.res[0]))
            row = int(round((ds.bounds.top - (tile.lat + 1)) / ds.res[1]))
            a = ds.read(1, window=Window(col, row, SOURCE_PER_DEGREE, SOURCE_PER_DEGREE))
        return _LUT[a]

    def grids(self, tile: TileId, levels: list[str]) -> dict[str, np.ndarray]:
        source = self.read(tile)
        out = {}
        for level in levels:
            _, _, kr, kc = grid_shape(tile, level)
            out[level] = mode_downsample(source, kr, kc)
        return out


def _write(path: Path, data: bytes) -> None:
    tmp = path.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def _build_one(name: str, levels: list[str], out_v: str, cache_dir: str) -> tuple[str, dict[str, int]]:
    tile = TileId.parse(name)
    sizes = {}
    for level, grid in LandCoverSource(cache_dir).grids(tile, levels).items():
        data = pack_landcover(tile.lat, tile.lon, grid)
        _write(Path(out_v) / "landcover" / level / f"{name}.pkl", data)
        sizes[level] = len(data)
    return name, sizes


def build_landcover(wanted: dict[str, list[TileId]], cache_dir: Path, out_v: Path, workers: int = 1,
                    keep_sources: bool = True) -> dict[str, list[dict]]:
    """Build the land cover tiles of each level (``"90"``/``"30"`` → tiles) that aren't built yet.

    Tiles are built per 3° WorldCover file, so each file is downloaded once; ``keep_sources=False`` deletes it
    afterwards (CI: they don't fit the runner's cache). Returns the index entries per level.
    """
    from .packs import update_tile_index

    for level in wanted:
        (out_v / "landcover" / level).mkdir(parents=True, exist_ok=True)
    todo: dict[TileId, list[str]] = defaultdict(list)
    for level, tiles in wanted.items():
        for t in tiles:
            if not (out_v / "landcover" / level / f"{t.name}.pkl").exists():
                todo[t].append(level)
    source = LandCoverSource(cache_dir)
    by_cell: dict[TileId, list[TileId]] = defaultdict(list)
    for t in todo:
        by_cell[source.cell_of(t)].append(t)
    if todo:
        log.info("land cover: %d tiles to build from %d WorldCover files, %d workers", len(todo), len(by_cell),
                 workers)
    done = 0
    pool = None
    if workers > 1 and len(todo) > 1:
        from concurrent.futures import ProcessPoolExecutor

        pool = ProcessPoolExecutor(workers)
    try:
        for cell in sorted(by_cell):
            tiles = sorted(by_cell[cell])
            had_source = source._path(cell).exists()
            source.fetch(cell)  # once, before the workers read it
            args = [(t.name, todo[t], str(out_v), str(cache_dir)) for t in tiles]
            results = pool.map(_build_one, *zip(*args)) if pool else (_build_one(*a) for a in args)
            for name, sizes in results:
                done += 1
                log.info("[%d/%d] land cover %s: %s", done, len(todo), name,
                         ", ".join(f"{lvl}: {b / 1e6:.2f} MB" for lvl, b in sizes.items()))
            if not keep_sources and not had_source:
                source.drop(cell)
    finally:
        if pool:
            pool.shutdown()
    out = {}
    for level, tiles in wanted.items():
        index = update_tile_index(out_v / "landcover" / level, [t.name for t in tiles], ext=".pkl")
        out[level] = [index[t.name] for t in tiles]
    return out
