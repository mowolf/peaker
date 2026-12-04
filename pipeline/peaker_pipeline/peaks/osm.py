"""Peaks from OpenStreetMap extracts (.osm.pbf), e.g. Geofabrik country files.

Source tags: ``natural=peak`` and ``natural=volcano`` (plus ``natural=hill`` if
asked for). Name tags ``name`` and ``name:<lang>``, ``ele``, ``prominence``,
``wikidata``, ``wikipedia``. Data © OpenStreetMap contributors, ODbL.
"""

from __future__ import annotations

from pathlib import Path

from .model import Peak, parse_ele

GEOFABRIK_URL = "https://download.geofabrik.de/{region}-latest.osm.pbf"

KINDS = {"peak": "peak", "volcano": "volcano", "hill": "hill"}


def read_osm_peaks(path: Path | str, include_hills: bool = False) -> list[Peak]:
    import osmium

    wanted = [("natural", "peak"), ("natural", "volcano")]
    if include_hills:
        wanted.append(("natural", "hill"))

    peaks: list[Peak] = []
    fp = osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(osmium.filter.TagFilter(*wanted))
    for node in fp:
        if not node.location.valid():
            continue
        tags = {t.k: t.v for t in node.tags}
        names = {k[5:]: v for k, v in tags.items() if k.startswith("name:") and len(k) <= 10 and v}
        if tags.get("int_name"):
            names.setdefault("int", tags["int_name"])
        alt = [v for k in ("alt_name", "old_name", "loc_name", "official_name") if (v := tags.get(k))]
        ele = parse_ele(tags.get("ele"))
        qid = tags.get("wikidata", "").strip()
        peaks.append(Peak(
            lat=node.location.lat,
            lon=node.location.lon,
            name=tags.get("name") or None,
            names=names,
            alt_names=[n for a in alt for n in a.split(";") if n],
            ele=ele,
            ele_source="osm" if ele is not None else None,
            prominence=parse_ele(tags.get("prominence")),
            kind=KINDS.get(tags.get("natural", ""), "peak"),
            osm_id=node.id,
            wikidata=qid if qid.startswith("Q") and qid[1:].isdigit() else None,
            wikipedia=tags.get("wikipedia") or None,
            sources=["osm"],
        ))
    return peaks


GEOFABRIK_INDEX = "https://download.geofabrik.de/index-v1-nogeom.json"

# Territories whose Geofabrik extract carries no ISO alpha-2 tag in the index, by extract id. Only used when the
# id is in the index. (San Marino, Vatican City and Åland have no extract of their own: the Italy and Finland
# extracts of the neighbours cover them.)
GEOFABRIK_IDS = {"GG": "guernsey-jersey", "JE": "guernsey-jersey", "IM": "isle-of-man", "XK": "kosovo"}


def geofabrik_pbf_urls(cc: str, cache_dir: Path) -> list[str]:
    """Geofabrik extract(s) for an ISO alpha-2 code, using Geofabrik's own index.

    Most countries have exactly one extract. A few only exist as several
    sub-regions; those are all returned. Shared extracts (e.g. "Israel and
    Palestine") are returned for each code they list.
    """
    import json

    from ..http import download

    index = Path(cache_dir) / "geofabrik" / "index-v1-nogeom.json"
    if not index.exists():
        download(GEOFABRIK_INDEX, index)
    features = json.loads(index.read_text())["features"]
    cc = cc.upper()
    hits = [f["properties"] for f in features if cc in (f["properties"].get("iso3166-1:alpha2") or [])]
    if not hits and cc in GEOFABRIK_IDS:
        hits = [f["properties"] for f in features if f["properties"].get("id") == GEOFABRIK_IDS[cc]]
    if not hits:
        return []
    ids = {h["id"] for h in hits}
    # Prefer the largest extract: drop any whose parent is also a hit.
    top = [h for h in hits if h.get("parent") not in ids]
    return [h["urls"]["pbf"] for h in top]


# openstreetmap.fr country extracts in Europe (a fallback where Geofabrik isn't reachable). Countries not listed
# here have no extract there.
OSMFR_EUROPE = {
    "AD": "andorra", "AT": "austria", "BE": "belgium", "CZ": "czech_republic", "DK": "denmark", "FI": "finland",
    "FR": "france", "DE": "germany", "GI": "gibraltar", "GG": "guernesey", "IE": "ireland", "IT": "italy",
    "JE": "jersey", "LU": "luxembourg", "MC": "monaco", "NL": "netherlands", "NO": "norway", "PL": "poland",
    "PT": "portugal", "SM": "san_marino", "SK": "slovakia", "ES": "spain", "SE": "sweden", "CH": "switzerland",
    "TR": "turkey", "UA": "ukraine", "GB": "united_kingdom", "VA": "vatican_city",
}


def osmfr_pbf_urls(cc: str) -> list[str]:
    name = OSMFR_EUROPE.get(cc.upper())
    return [f"https://download.openstreetmap.fr/extracts/europe/{name}-latest.osm.pbf"] if name else []


def _cached_extract(url: str, cache_dir: Path, include_hills: bool, keep_pbf: bool) -> tuple[Path, Path, Path]:
    """Peaks, huts and waterways of one extract, cached (``osm-peaks/``, ``osm-huts/`` as JSON,
    ``osm-waterways/`` as gzipped JSON), small compared to the extract. The .pbf is read once for all three; with
    ``keep_pbf=False`` it is deleted right after, so CI runners never hold more than one extract (Germany/France
    are ~4.5 GB each). Delete a cache file to refresh it."""
    import json

    from ..http import download
    from .huts import read_osm_huts
    from .waterways import read_osm_waterways, write_cache

    rel = url.split("download.geofabrik.de/", 1)[-1].split("download.openstreetmap.fr/", 1)[-1]
    key = rel.replace("/", "_")
    peaks_json = Path(cache_dir) / "osm-peaks" / (key + ("-hills" if include_hills else "") + ".json")
    huts_json = Path(cache_dir) / "osm-huts" / (key + ".json")
    waterways_cache = Path(cache_dir) / "osm-waterways" / (key + ".json.gz")
    if peaks_json.exists() and huts_json.exists() and waterways_cache.exists():
        return peaks_json, huts_json, waterways_cache
    path = Path(cache_dir) / "geofabrik" / rel
    if not path.exists():
        download(url, path, timeout=1800)
    if not peaks_json.exists():
        found = read_osm_peaks(path, include_hills=include_hills)
        peaks_json.parent.mkdir(parents=True, exist_ok=True)
        peaks_json.write_text(json.dumps([p.to_dict() for p in found], ensure_ascii=False))
    if not huts_json.exists():
        huts = read_osm_huts(path)
        huts_json.parent.mkdir(parents=True, exist_ok=True)
        huts_json.write_text(json.dumps([h.to_dict() for h in huts], ensure_ascii=False))
    if not waterways_cache.exists():
        write_cache(waterways_cache, read_osm_waterways(path))
    if not keep_pbf:
        path.unlink()
    return peaks_json, huts_json, waterways_cache


def _extract_urls(cc: str, cache_dir: Path, mirror: str) -> list[str]:
    urls = osmfr_pbf_urls(cc) if mirror == "osmfr" else geofabrik_pbf_urls(cc, cache_dir)
    if not urls:
        raise LookupError(f"no {mirror} extract for {cc}")
    return urls


def osm_peaks_for_country(cc: str, cache_dir: Path, include_hills: bool = False,
                          keep_pbf: bool = True, mirror: str = "geofabrik") -> list[Peak]:
    """Peaks of one country from Geofabrik (or openstreetmap.fr); see ``_cached_extract``."""
    import json

    peaks: list[Peak] = []
    for url in _extract_urls(cc, cache_dir, mirror):
        peaks_json, _, _ = _cached_extract(url, cache_dir, include_hills, keep_pbf)
        peaks += [Peak.from_dict(d) for d in json.loads(peaks_json.read_text())]
    return peaks


def osm_huts_for_country(cc: str, cache_dir: Path, include_hills: bool = False,
                         keep_pbf: bool = True, mirror: str = "geofabrik") -> list:
    """Huts and mountain places to eat of one country (``huts.py``); read with the peaks from the same extract."""
    import json

    from .huts import Hut

    huts: list[Hut] = []
    for url in _extract_urls(cc, cache_dir, mirror):
        _, huts_json, _ = _cached_extract(url, cache_dir, include_hills, keep_pbf)
        huts += [Hut.from_dict(d) for d in json.loads(huts_json.read_text())]
    return huts


def osm_waterways_for_country(cc: str, cache_dir: Path, include_hills: bool = False,
                              keep_pbf: bool = True, mirror: str = "geofabrik") -> list:
    """Rivers and streams of one country (``waterways.py``); read with the peaks from the same extract."""
    from .waterways import read_cache

    ways = []
    for url in _extract_urls(cc, cache_dir, mirror):
        _, _, cache = _cached_extract(url, cache_dir, include_hills, keep_pbf)
        ways += read_cache(cache)
    return ways
