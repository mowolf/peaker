"""The worldwide peak file the app ships: every named peak with its position, name and height.

With it the app finds any peak in search, and matches GPS tracks and Apple Health workouts to summits, also
where no country is downloaded. Sources: OpenStreetMap ``natural=peak|volcano`` nodes of the whole planet (CI
streams the planet file through ``osmium tags-filter``, see .github/workflows/build-world-peaks.yml) and the
GeoNames ``allCountries`` dump, merged like the country packs, every peak with an ID of its own.

The country packs' SQLite schema would take ~250 bytes a peak (~300 MB for the world), so this is a compact
columnar file instead (~55 bytes a peak), memory-mapped by the app (`WorldPeaks.swift`). Format ``PKW1``, all
integers little-endian:

    header   "PKW1", u32 count, u32 cells, u32 names_bytes, u32 search_bytes
    cells    cells × (i16 lat, i16 lon, u32 first): 1°×1° cells (floor of the coordinates), sorted; a cell's
             peaks are first ..< the next cell's first (peaks are sorted by cell, then importance)
    lat, lon count × i32 (microdegrees)
    ele      count × i16 (metres; -32768: unknown)
    kind     count × u8 (0 peak, 1 volcano, 2 mountain, 3 hill)
    rank     count × u8 (importance × 255)
    id_type  count × u8 (0 wd:Q<n>, 1 osm:n<n>, 2 gn:<n>, 3 ll:<lat>,<lon> with "#<n>" when n > 0)
    id_num   count × u64
    name_off (count + 1) × u32 into names; search_off (count + 1) × u32 into search
    names    per peak, UTF-8: the display name, then "\\x1f" + language + "\\x1e" + name per translation
    search   per peak, UTF-8: " " + the folded words of all its names (lowercase, no accents, separated by
             single spaces) + "\\n"; a query word matches where " " + word occurs (word prefix)
"""

from __future__ import annotations

import gzip
import hashlib
import json
import logging
import math
import re
import shutil
import struct
import time
import unicodedata
from datetime import datetime, timezone
from pathlib import Path

from .http import download
from .peaks import geonames, osm
from .peaks.merge import assign_unique_ids, compute_isolation, importance, merge_peaks
from .peaks.model import Peak
from .peaks.names import choose_display_name

log = logging.getLogger(__name__)

GEONAMES_ALL = "https://download.geonames.org/export/dump/allCountries.zip"

# Translations kept besides the display name (the languages the app is most used in, and `int_name`).
NAME_LANGUAGES = ("en", "de", "fr", "it", "es", "pt", "nl", "pl", "cs", "sk", "sl", "ja", "zh", "ko", "ru", "int")
# Alternative names (old, local, GeoNames' alternates) only for search; GeoNames has dozens for famous peaks.
MAX_ALT_NAMES = 4

MAGIC = b"PKW1"
FILE_NAME = "WorldPeaks.bin"
KINDS = {"peak": 0, "volcano": 1, "mountain": 2, "hill": 3}
KIND_NAMES = {v: k for k, v in KINDS.items()}
UNKNOWN_ELE = -32768

_WORD = re.compile(r"[^\W_]+")


def fold(text: str) -> str:
    """Lowercase words without accents, separated by single spaces ("Piz Palü" → "piz palu")."""
    t = unicodedata.normalize("NFKD", text)
    t = "".join(c for c in t if not unicodedata.combining(c)).casefold()
    return " ".join(_WORD.findall(t))


def _split_id(pid: str) -> tuple[int, int]:
    if pid.startswith("wd:Q"):
        return 0, int(pid[4:])
    if pid.startswith("osm:n"):
        return 1, int(pid[5:])
    if pid.startswith("gn:"):
        return 2, int(pid[3:])
    if pid.startswith("ll:"):
        return 3, int(pid.split("#", 1)[1]) if "#" in pid else 0
    raise ValueError(f"unexpected peak id {pid}")


def write_world_file(path: Path | str, peaks: list[Peak]) -> int:
    """Write the ``PKW1`` file; returns the number of peaks. Assigns unique IDs (coordinates rounded first, so
    a coordinate ID reads the same from the file's microdegrees)."""
    for p in peaks:
        p.lat, p.lon = round(p.lat, 6), round(p.lon, 6)
    assign_unique_ids(peaks)
    rows = []
    for p in peaks:
        name, local = choose_display_name(p)
        name = name or p.display_name()
        if not name:
            continue
        names = {k: v for k, v in p.names.items() if k in NAME_LANGUAGES and v and v != name}
        if local and local != name:
            names["local"] = local
        ele = p.ele if p.ele is not None else p.dem_ele
        rows.append((math.floor(p.lat), math.floor(p.lon), importance(p), p, name, names, ele))
    rows.sort(key=lambda r: (r[0], r[1], -r[2], r[3].id))

    cells: list[tuple[int, int, int]] = []
    names_blob, search_blob = bytearray(), bytearray()
    name_off, search_off = [], []
    lat, lon, ele, kind, rank, id_type, id_num = [], [], [], [], [], [], []
    for i, (cl, co, imp, p, name, names, height) in enumerate(rows):
        if not cells or cells[-1][:2] != (cl, co):
            cells.append((cl, co, i))
        lat.append(round(p.lat * 1e6))
        lon.append(round(p.lon * 1e6))
        ele.append(UNKNOWN_ELE if height is None else max(-32767, min(32767, round(height))))
        kind.append(KINDS.get(p.kind, 0))
        rank.append(max(0, min(255, round(imp * 255))))
        t, n = _split_id(p.id)
        id_type.append(t)
        id_num.append(n)
        name_off.append(len(names_blob))
        names_blob += "\x1f".join([name] + [f"{k}\x1e{v}" for k, v in sorted(names.items())]).encode()
        search_off.append(len(search_blob))
        words: list[str] = []
        for n_ in [name, *names.values(), *p.alt_names[:MAX_ALT_NAMES]]:
            for w in fold(n_).split():
                if w not in words:
                    words.append(w)
        search_blob += (" " + " ".join(words) + "\n").encode()
    name_off.append(len(names_blob))
    search_off.append(len(search_blob))

    count = len(rows)
    out = bytearray(MAGIC)
    out += struct.pack("<4I", count, len(cells), len(names_blob), len(search_blob))
    for cl, co, first in cells:
        out += struct.pack("<hhI", cl, co, first)
    out += struct.pack(f"<{count}i", *lat) + struct.pack(f"<{count}i", *lon) + struct.pack(f"<{count}h", *ele)
    out += bytes(kind) + bytes(rank) + bytes(id_type) + struct.pack(f"<{count}Q", *id_num)
    out += struct.pack(f"<{count + 1}I", *name_off) + struct.pack(f"<{count + 1}I", *search_off)
    out += names_blob + search_blob
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(bytes(out))
    return count


def read_world_file(path: Path | str) -> list[dict]:
    """The peaks of a ``PKW1`` file as dicts (id, name, names, lat, lon, ele, kind, importance, search); for
    tests and inspection."""
    data = Path(path).read_bytes()
    if data[:4] != MAGIC:
        raise ValueError("not a PKW1 file")
    count, ncells, names_len, search_len = struct.unpack_from("<4I", data, 4)
    o = 20 + 8 * ncells

    def take(fmt: str, n: int) -> tuple:
        nonlocal o
        vals = struct.unpack_from(f"<{n}{fmt}", data, o)
        o += struct.calcsize(f"<{n}{fmt}")
        return vals

    lat, lon, ele = take("i", count), take("i", count), take("h", count)
    kind, rank, id_type = take("B", count), take("B", count), take("B", count)
    id_num = take("Q", count)
    name_off, search_off = take("I", count + 1), take("I", count + 1)
    names_blob = data[o:o + names_len]
    search_blob = data[o + names_len:o + names_len + search_len]
    out = []
    for i in range(count):
        fields = names_blob[name_off[i]:name_off[i + 1]].decode().split("\x1f")
        t, n = id_type[i], id_num[i]
        la, lo = lat[i] / 1e6, lon[i] / 1e6
        pid = {0: f"wd:Q{n}", 1: f"osm:n{n}", 2: f"gn:{n}"}.get(t) or \
            f"ll:{la:.5f},{lo:.5f}" + (f"#{n}" if n else "")
        out.append({"id": pid, "name": fields[0], "names": dict(f.split("\x1e", 1) for f in fields[1:]),
                    "lat": la, "lon": lo, "ele": None if ele[i] == UNKNOWN_ELE else ele[i],
                    "kind": KIND_NAMES[kind[i]], "importance": rank[i] / 255,
                    "search": search_blob[search_off[i]:search_off[i + 1]].decode()})
    return out


def build_world(osm_pbfs: list[Path], out: Path, cache_dir: Path, use_geonames: bool = True,
                geonames_zip: Path | None = None) -> dict:
    """Build ``out/v1/world/WorldPeaks.bin.gz`` and its manifest ``peaks.json``; returns the manifest."""
    started = time.time()
    osm_peaks: dict[int, Peak] = {}
    for path in osm_pbfs:
        for p in osm.read_osm_peaks(path):
            osm_peaks.setdefault(p.osm_id, p)
    gn_peaks: list[Peak] = []
    if use_geonames:
        zip_path = geonames_zip or Path(cache_dir) / "geonames" / "allCountries.zip"
        if not zip_path.exists():
            download(GEONAMES_ALL, zip_path, timeout=1800)
        gn_peaks = geonames.read_geonames_peaks(zip_path)
    log.info("world: osm=%d geonames=%d", len(osm_peaks), len(gn_peaks))

    peaks = merge_peaks(list(osm_peaks.values()), [], gn_peaks)
    compute_isolation(peaks)
    log.info("world: %d named peaks after merging", len(peaks))

    raw = out / "build" / FILE_NAME
    count = write_world_file(raw, peaks)
    dest = out / "v1" / "world"
    dest.mkdir(parents=True, exist_ok=True)
    packed = dest / f"{FILE_NAME}.gz"
    with open(raw, "rb") as src, gzip.GzipFile(packed, "wb", compresslevel=9, mtime=0) as dst:
        shutil.copyfileobj(src, dst, 1 << 20)
    manifest = {
        "built_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "format": MAGIC.decode(),
        "peaks": count,
        "sources": {"osm": len(osm_peaks), "geonames": len(gn_peaks)},
        "file": packed.name,
        "bytes": packed.stat().st_size,
        "uncompressed_bytes": raw.stat().st_size,
        "sha256": hashlib.sha256(packed.read_bytes()).hexdigest(),
        "seconds": round(time.time() - started),
    }
    (dest / "peaks.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return manifest
