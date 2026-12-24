"""Mountain huts and places to eat ("Hütten / Einkehr") from OpenStreetMap, for the peak book's tour log.

Tags (docs/tour-log-plan.md, L-11):

- ``tourism=alpine_hut``: staffed mountain huts (kind ``hut``)
- ``tourism=wilderness_hut``, ``amenity=shelter`` + ``shelter_type=basic_hut``: bivouacs, unstaffed huts (``bivouac``)
- ``amenity=restaurant|cafe|biergarten`` that are mountain places (``restaurant``): the name says so (Alm, Hütte,
  Berggasthaus, Rifugio, …) or ``building=hut``; else it must lie at ``MOUNTAIN_ELE`` or higher (DEM), which the
  pack build checks (``needs_ele_check``). Village restaurants are left out.

Nodes and ways (a hut mapped as a building outline) are read; a way becomes the mean of its nodes. Alpine-club
huts are found through OSM too: the ``operator`` tag names the club (DAV, ÖAV, SAC, CAI …), ``website`` links its
page. Data © OpenStreetMap contributors, ODbL.
"""

from __future__ import annotations

import re
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .model import parse_ele

# Restaurants, cafés and beer gardens at least this high (metres, DEM) count as mountain places.
MOUNTAIN_ELE = 1000.0

# Words in names of mountain places to eat and stay (de/at/ch, it, fr, sl, cs/sk, pl, en). "alm" also ends
# compounds (Kaseralm), but isn't meant in Palma, Alma or Salmon.
MOUNTAIN_WORDS = re.compile(
    r"((?<!p)alm(?!a\b|on)|alpe|alp\b|hütte|huette|hütt|jausen|berggasthaus|berggasthof|bergrestaurant|bergstation|gipfel|"
    r"baude|rifugio|baita|malga|capanna|bivacco|refuge|cabane|chalet d'alpage|buvette|koča|koca|chata|"
    r"chalupa|schronisko|bothy|mountain hut)",
    re.IGNORECASE)

KIND_ORDER = {"hut": 0, "bivouac": 1, "restaurant": 2}


@dataclass
class Hut:
    lat: float
    lon: float
    name: str
    kind: str  # hut | bivouac | restaurant
    names: dict[str, str] = field(default_factory=dict)  # language → name
    ele: float | None = None
    operator: str | None = None
    website: str | None = None
    beds: int | None = None
    wikidata: str | None = None
    osm_type: str = "n"  # n (node) | w (way)
    osm_id: int = 0
    needs_ele_check: bool = False  # a restaurant only known to be a mountain place by its height

    @property
    def id(self) -> str:
        """Stable ID, like peaks: Wikidata first, else the OSM element."""
        return f"wd:{self.wikidata}" if self.wikidata else f"osm:{self.osm_type}{self.osm_id}"

    def to_dict(self) -> dict:
        return asdict(self)

    @classmethod
    def from_dict(cls, d: dict) -> Hut:
        return cls(**d)


def classify(tags: dict[str, str]) -> tuple[str, bool] | None:
    """(kind, needs_ele_check) for a tagged element, or None if it isn't a hut or a mountain place to eat."""
    tourism, amenity = tags.get("tourism"), tags.get("amenity")
    if tourism == "alpine_hut":
        return "hut", False
    if tourism == "wilderness_hut" or (amenity == "shelter" and tags.get("shelter_type") == "basic_hut"):
        return "bivouac", False
    if amenity in ("restaurant", "cafe", "biergarten"):
        name = tags.get("name") or ""
        if MOUNTAIN_WORDS.search(name) or tags.get("building") == "hut":
            return "restaurant", False
        ele = parse_ele(tags.get("ele"))
        if ele is not None:
            return ("restaurant", False) if ele >= MOUNTAIN_ELE else None
        return "restaurant", True
    return None


def _hut(tags: dict[str, str], lat: float, lon: float, osm_type: str, osm_id: int) -> Hut | None:
    name = (tags.get("name") or "").strip()
    found = classify(tags)
    if not name or found is None:
        return None
    kind, check = found
    beds = tags.get("beds") or tags.get("capacity")
    qid = tags.get("wikidata", "").strip()
    return Hut(
        lat=lat, lon=lon, name=name, kind=kind,
        names={k[5:]: v for k, v in tags.items() if k.startswith("name:") and len(k) <= 10 and v},
        ele=parse_ele(tags.get("ele")),
        operator=tags.get("operator") or None,
        website=tags.get("website") or tags.get("contact:website") or tags.get("url") or None,
        beds=int(beds) if beds and beds.isdigit() else None,
        wikidata=qid if qid.startswith("Q") and qid[1:].isdigit() else None,
        osm_type=osm_type, osm_id=osm_id, needs_ele_check=check,
    )


FILTERS = [("tourism", "alpine_hut"), ("tourism", "wilderness_hut"), ("amenity", "shelter"),
           ("amenity", "restaurant"), ("amenity", "cafe"), ("amenity", "biergarten")]


def read_osm_huts(path: Path | str) -> list[Hut]:
    """Huts and mountain places to eat in an OSM file (.osm.pbf or .osm XML).

    Three passes, each filtered in C++ by pyosmium: tagged nodes, tagged ways (their node IDs), then the
    locations of just those nodes. No location index for the whole file (too big for Germany or France).
    """
    import osmium

    huts: list[Hut] = []
    fp = osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(osmium.filter.TagFilter(*FILTERS))
    for node in fp:
        if node.location.valid():
            h = _hut({t.k: t.v for t in node.tags}, node.location.lat, node.location.lon, "n", node.id)
            if h:
                huts.append(h)

    ways: list[tuple[int, dict[str, str], list[int]]] = []
    fp = osmium.FileProcessor(str(path), osmium.osm.WAY).with_filter(osmium.filter.TagFilter(*FILTERS))
    for way in fp:
        tags = {t.k: t.v for t in way.tags}
        if classify(tags) is not None and tags.get("name"):
            ways.append((way.id, tags, [n.ref for n in way.nodes]))
    if ways:
        needed = {ref for _, _, refs in ways for ref in refs}
        where: dict[int, tuple[float, float]] = {}
        fp = osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(osmium.filter.IdFilter(needed))
        for node in fp:
            if node.location.valid():
                where[node.id] = (node.location.lat, node.location.lon)
        for way_id, tags, refs in ways:
            points = [where[r] for r in dict.fromkeys(refs) if r in where]
            if not points:
                continue
            lat = sum(p[0] for p in points) / len(points)
            lon = sum(p[1] for p in points) / len(points)
            h = _hut(tags, lat, lon, "w", way_id)
            if h:
                huts.append(h)
    return huts


def unique_huts(huts: list[Hut]) -> list[Hut]:
    """One per OSM element (neighbouring extracts overlap at the border), and one per Wikidata item."""
    by_element: dict[tuple[str, int], Hut] = {}
    for h in huts:
        by_element.setdefault((h.osm_type, h.osm_id), h)
    by_id: dict[str, Hut] = {}
    for h in by_element.values():
        by_id.setdefault(h.id, h)
    return list(by_id.values())


def add_hut_heights(huts: list[Hut], sample) -> list[Hut]:
    """Fill missing heights from the DEM (``sample(lat, lon) -> metres | None``) and drop restaurants that are only
    mountain places by height but lie below ``MOUNTAIN_ELE``."""
    out = []
    for h in huts:
        dem = sample(h.lat, h.lon)
        if h.ele is None and dem is not None:
            h.ele = round(float(dem))
        if h.needs_ele_check:
            height = h.ele if h.ele is not None else dem
            if height is None or height < MOUNTAIN_ELE:
                continue
        out.append(h)
    return out
