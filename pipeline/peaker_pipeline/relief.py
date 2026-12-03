"""The world relief the app ships: heights of the whole Earth on a coarse grid (~5 km), for the globe and for
the map beyond the downloaded countries (drawn there in grey).

Source: ETOPO 2022, 60 arc-second surface elevation (NOAA NCEI, public domain). Averaged over each cell; the
sea and land below sea level are stored as 0 (the app takes sea and lakes from the country outlines).

Binary, little-endian::

    b"PKR1"  u16 width  u16 height  u32 payload length  u8 codec (1)  3 bytes reserved
    payload  raw DEFLATE of the heights (metres, u16) as differences to the western neighbour in each row
             (mod 2^16, the first column to 0), split into two byte planes: all low bytes, then all high bytes

Cell (row, col) is centred on latitude 90 - (row + 0.5) * 180 / height and longitude
-180 + (col + 0.5) * 360 / width (row 0 in the north).
"""

from __future__ import annotations

import logging
import struct
import zlib
from pathlib import Path

import numpy as np

from .http import download

log = logging.getLogger(__name__)

ETOPO_URL = ("https://www.ngdc.noaa.gov/mgg/global/relief/ETOPO2022/data/60s/60s_surface_elev_gtif/"
             "ETOPO_2022_v1_60s_N90W180_surface.tif")
MAGIC = b"PKR1"
HEADER = struct.Struct("<4sHHIB3x")
MAX_HEIGHT = 9000


def downsample(source: np.ndarray, width: int) -> np.ndarray:
    """Mean of the source cells in each of the width × width/2 output cells (source: north row first, covering
    the whole Earth), rounded to metres, clamped to 0…9000 (sea and depressions 0)."""
    height = width // 2
    src_h, src_w = source.shape
    a = np.where(np.isfinite(source) & (source > -20000), source, 0).astype(np.float64)
    # Output cell edges in whole source cells; sums per cell from a summed-area table.
    ys = np.round(np.linspace(0, src_h, height + 1)).astype(int)
    xs = np.round(np.linspace(0, src_w, width + 1)).astype(int)
    c = np.zeros((src_h + 1, src_w + 1))
    c[1:, 1:] = a.cumsum(0).cumsum(1)
    s = c[ys[1:]][:, xs[1:]] - c[ys[:-1]][:, xs[1:]] - c[ys[1:]][:, xs[:-1]] + c[ys[:-1]][:, xs[:-1]]
    n = np.outer(np.diff(ys), np.diff(xs))
    return np.clip(np.round(s / n), 0, MAX_HEIGHT).astype(np.uint16)


def encode(heights: np.ndarray) -> bytes:
    h, w = heights.shape
    v = heights.astype(np.int32)
    d = (np.diff(v, axis=1, prepend=0) & 0xFFFF).astype(np.uint16)
    planes = np.concatenate([(d & 0xFF).astype(np.uint8).ravel(), (d >> 8).astype(np.uint8).ravel()])
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    payload = z.compress(planes.tobytes()) + z.flush()
    return HEADER.pack(MAGIC, w, h, len(payload), 1) + payload


def decode(data: bytes) -> np.ndarray:
    magic, w, h, length, codec = HEADER.unpack_from(data)
    assert magic == MAGIC and codec == 1
    raw = zlib.decompress(data[HEADER.size:HEADER.size + length], -15)
    planes = np.frombuffer(raw, np.uint8)
    d = planes[:w * h].astype(np.uint16) | (planes[w * h:].astype(np.uint16) << 8)
    return (np.cumsum(d.reshape(h, w).astype(np.uint32), axis=1) & 0xFFFF).astype(np.uint16)


def write_relief(cache: Path, dest: Path, width: int = 8192, source: Path | None = None) -> dict:
    import rasterio

    src = source or download(ETOPO_URL, Path(cache) / "etopo" / "ETOPO_2022_v1_60s_surface.tif", timeout=1800)
    with rasterio.open(src) as ds:
        a = ds.read(1).astype(np.float32)
        if ds.nodata is not None:
            a[a == ds.nodata] = 0
    data = encode(downsample(a, width))
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)
    log.info("world relief: %d × %d, %.1f MB", width, width // 2, len(data) / 1e6)
    return {"dest": str(dest), "width": width, "height": width // 2, "bytes": len(data)}
