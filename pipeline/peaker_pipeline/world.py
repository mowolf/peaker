"""The worldwide peak file the app ships: every named peak with its position, name and height.

With it the app finds any peak in search, and matches GPS tracks and Apple Health workouts to summits, also
where no country is downloaded. Sources: OpenStreetMap ``natural=peak|volcano`` nodes of the whole planet (CI
streams the planet file through ``osmium tags-filter``, see .github/workflows/build-world-peaks.yml) and the
GeoNames ``allCountries`` dump, merged like the country packs, every peak with an ID of its own.

The country packs' SQLite schema would take ~250 bytes a peak (~300 MB for the world), so this is a compact
columnar file instead (~48 bytes a peak), memory-mapped by the app (`WorldPeaks.swift`). Positions are offsets
inside their 1° cell (2 bytes each, ~1.7 m), IDs 5 bytes, names and search words share one text per peak.
Format ``PKW2``, all integers little-endian:

    header   "PKW2", u32 count, u32 cells, u32 text_bytes
    cells    cells × (i16 lat, i16 lon, u32 first): 1°×1° cells (floor of the coordinates), sorted; a cell's
             peaks are first ..< the next cell's first (peaks are sorted by cell, then importance)
    dlat     count × u16: (lat - cell lat) × 65536, likewise dlon
    ele      count × i16 (metres; -32768: unknown)
    kind     count × u8 (0 peak, 1 volcano, 2 mountain, 3 hill)
    rank     count × u8 (importance × 255)
    id_type  count × u8 (0 wd:Q<n>, 1 osm:n<n>, 2 gn:<n>, 3 ll:<lat>,<lon> with "#<n>" when n > 0)
    id_num   count × u40
    text_off (count + 1) × u32 into text
    text     per peak, UTF-8: the display name, then "\x1f" + language + "\x1e" + name per translation, then
             "\x1d" and the folded words of all its names, each after a space (lowercase, no accents); a
             query word matches where " " + word occurs (a word prefix)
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

MAGIC = b"PKW2"
SCALE = 65536  # cell offsets: 1/65536°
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


def _quantise(v: float) -> float:
    """The value as the file stores it (cell + offset in 1/65536°)."""
    cell = math.floor(v)
    return cell + min(SCALE - 1, round((v - cell) * SCALE)) / SCALE


def write_world_file(path: Path | str, peaks: list[Peak]) -> int:
    """Write the ``PKW2`` file; returns the number of peaks. Assigns unique IDs (positions quantised first, so
    a coordinate ID reads the same from the file)."""
    for p in peaks:
        p.lat, p.lon = _quantise(p.lat), _quantise(p.lon)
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
    text = bytearray()
    text_off = []
    dlat, dlon, ele, kind, rank, id_type, id_num = [], [], [], [], [], [], []
    for i, (cl, co, imp, p, name, names, height) in enumerate(rows):
        if not cells or cells[-1][:2] != (cl, co):
            cells.append((cl, co, i))
        dlat.append(round((p.lat - cl) * SCALE))
        dlon.append(round((p.lon - co) * SCALE))
        ele.append(UNKNOWN_ELE if height is None else max(-32767, min(32767, round(height))))
        kind.append(KINDS.get(p.kind, 0))
        rank.append(max(0, min(255, round(imp * 255))))
        t, n = _split_id(p.id)
        id_type.append(t)
        id_num.append(n.to_bytes(5, "little"))
        words: list[str] = []
        for n_ in [name, *names.values(), *p.alt_names[:MAX_ALT_NAMES]]:
            for w in fold(n_).split():
                if w not in words:
                    words.append(w)
        text_off.append(len(text))
        text += "\x1f".join([name] + [f"{k}\x1e{v}" for k, v in sorted(names.items())]).encode()
        text += ("\x1d" + "".join(" " + w for w in words)).encode()
    text_off.append(len(text))

    count = len(rows)
    out = bytearray(MAGIC)
    out += struct.pack("<3I", count, len(cells), len(text))
    for cl, co, first in cells:
        out += struct.pack("<hhI", cl, co, first)
    out += struct.pack(f"<{count}H", *dlat) + struct.pack(f"<{count}H", *dlon) + struct.pack(f"<{count}h", *ele)
    out += bytes(kind) + bytes(rank) + bytes(id_type) + b"".join(id_num)
    out += struct.pack(f"<{count + 1}I", *text_off) + text
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(bytes(out))
    return count


def read_world_file(path: Path | str) -> list[dict]:
    """The peaks of a ``PKW2`` file as dicts (id, name, names, lat, lon, ele, kind, importance, search); for
    tests and inspection."""
    data = Path(path).read_bytes()
    if data[:4] != MAGIC:
        raise ValueError("not a PKW2 file")
    count, ncells, text_len = struct.unpack_from("<3I", data, 4)
    cells = [struct.unpack_from("<hhI", data, 16 + 8 * c) for c in range(ncells)]
    o = 16 + 8 * ncells

    def take(fmt: str, n: int) -> tuple:
        nonlocal o
        vals = struct.unpack_from(f"<{n}{fmt}", data, o)
        o += struct.calcsize(f"<{n}{fmt}")
        return vals

    dlat, dlon, ele = take("H", count), take("H", count), take("h", count)
    kind, rank, id_type = take("B", count), take("B", count), take("B", count)
    id_num = [int.from_bytes(data[o + 5 * i:o + 5 * i + 5], "little") for i in range(count)]
    o += 5 * count
    text_off = take("I", count + 1)
    text = data[o:o + text_len]
    out = []
    for c, (cl, co, first) in enumerate(cells):
        end = cells[c + 1][2] if c + 1 < ncells else count
        for i in range(first, end):
            entry = text[text_off[i]:text_off[i + 1]].decode()
            shown, search = entry.split("\x1d", 1)
            fields = shown.split("\x1f")
            t, n = id_type[i], id_num[i]
            la, lo = cl + dlat[i] / SCALE, co + dlon[i] / SCALE
            pid = {0: f"wd:Q{n}", 1: f"osm:n{n}", 2: f"gn:{n}"}.get(t) or \
                f"ll:{la:.5f},{lo:.5f}" + (f"#{n}" if n else "")
            out.append({"id": pid, "name": fields[0], "names": dict(f.split("\x1e", 1) for f in fields[1:]),
                        "lat": la, "lon": lo, "ele": None if ele[i] == UNKNOWN_ELE else ele[i],
                        "kind": KIND_NAMES[kind[i]], "importance": rank[i] / 255, "search": search})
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
