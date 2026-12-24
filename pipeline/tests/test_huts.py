import sqlite3
import textwrap

from peaker_pipeline.peaks.db import read_huts_db, write_peak_db
from peaker_pipeline.peaks.huts import Hut, add_hut_heights, classify, read_osm_huts, unique_huts


def osm_file(tmp_path):
    xml = textwrap.dedent("""\
        <?xml version="1.0" encoding="UTF-8"?>
        <osm version="0.6">
          <node id="1" lat="47.1270" lon="12.3150" version="1">
            <tag k="tourism" v="alpine_hut"/><tag k="name" v="Kürsingerhütte"/><tag k="ele" v="2547"/>
            <tag k="operator" v="ÖAV Sektion Salzburg"/><tag k="website" v="https://example.org/kuersinger"/>
            <tag k="beds" v="160"/><tag k="name:en" v="Kursinger Hut"/>
          </node>
          <node id="2" lat="47.5" lon="11.0" version="1">
            <tag k="amenity" v="restaurant"/><tag k="name" v="Gasthof zur Post"/>
          </node>
          <node id="3" lat="47.6" lon="11.1" version="1">
            <tag k="amenity" v="restaurant"/><tag k="name" v="Postalm"/>
          </node>
          <node id="4" lat="47.7" lon="11.2" version="1">
            <tag k="amenity" v="shelter"/><tag k="shelter_type" v="picnic_shelter"/><tag k="name" v="Pavillon"/>
          </node>
          <node id="5" lat="47.8" lon="11.3" version="1">
            <tag k="tourism" v="wilderness_hut"/><tag k="name" v="Biwak am Grat"/><tag k="wikidata" v="Q42"/>
          </node>
          <node id="6" lat="47.0" lon="11.0" version="1"><tag k="tourism" v="alpine_hut"/></node>
          <node id="10" lat="47.20" lon="11.50" version="1"/>
          <node id="11" lat="47.20" lon="11.52" version="1"/>
          <node id="12" lat="47.22" lon="11.52" version="1"/>
          <way id="100" version="1">
            <nd ref="10"/><nd ref="11"/><nd ref="12"/><nd ref="10"/>
            <tag k="building" v="yes"/><tag k="tourism" v="alpine_hut"/><tag k="name" v="Wegscheidhütte"/>
          </way>
        </osm>""")
    f = tmp_path / "huts.osm"
    f.write_text(xml)
    return f


def test_read_osm_huts(tmp_path):
    huts = {h.name: h for h in read_osm_huts(osm_file(tmp_path))}
    # The picnic shelter and the nameless hut are left out; the village restaurant waits for the height check.
    assert set(huts) == {"Kürsingerhütte", "Gasthof zur Post", "Postalm", "Biwak am Grat", "Wegscheidhütte"}
    k = huts["Kürsingerhütte"]
    assert (k.kind, k.ele, k.beds, k.operator, k.id, k.names["en"]) == ("hut", 2547, 160, "ÖAV Sektion Salzburg",
                                                                       "osm:n1", "Kursinger Hut")
    assert huts["Biwak am Grat"].kind == "bivouac" and huts["Biwak am Grat"].id == "wd:Q42"
    assert huts["Postalm"].kind == "restaurant" and not huts["Postalm"].needs_ele_check
    assert huts["Gasthof zur Post"].needs_ele_check
    w = huts["Wegscheidhütte"]
    assert w.id == "osm:w100"
    assert abs(w.lat - 47.20667) < 1e-4 and abs(w.lon - 11.51333) < 1e-4  # mean of the outline's nodes


def test_classify():
    assert classify({"amenity": "cafe", "name": "Rifugio Città di Milano"}) == ("restaurant", False)
    assert classify({"amenity": "restaurant", "name": "Pizzeria", "ele": "1800"}) == ("restaurant", False)
    assert classify({"amenity": "restaurant", "name": "Pizzeria", "ele": "400"}) is None
    assert classify({"amenity": "bench"}) is None
    for name in ("Kaseralm", "Almgasthof Huber", "Schlossalm"):
        assert classify({"amenity": "restaurant", "name": name}) == ("restaurant", False)
    for name in ("Restaurante Palma", "Alma", "Salmon House"):
        assert classify({"amenity": "restaurant", "name": name}) == ("restaurant", True)  # by its height


def test_heights_and_village_restaurants():
    village = Hut(lat=47.5, lon=11.0, name="Gasthof zur Post", kind="restaurant", needs_ele_check=True, osm_id=2)
    mountain = Hut(lat=47.6, lon=11.1, name="Gipfelstube", kind="restaurant", needs_ele_check=True, osm_id=3)
    hut = Hut(lat=47.7, lon=11.2, name="Hütte", kind="hut", osm_id=4)
    heights = {47.5: 650.0, 47.6: 1850.4, 47.7: 1200.0}
    kept = add_hut_heights([village, mountain, hut], lambda lat, lon: heights[lat])
    assert [h.name for h in kept] == ["Gipfelstube", "Hütte"]
    assert kept[0].ele == 1850 and kept[1].ele == 1200


def test_unique_and_db_round_trip(tmp_path):
    a = Hut(lat=47.1, lon=12.3, name="A", kind="hut", osm_id=1, wikidata="Q1")
    dup = Hut(lat=47.1, lon=12.3, name="A", kind="hut", osm_id=1, wikidata="Q1")
    b = Hut(lat=47.2, lon=12.4, name="B Alm", kind="restaurant", osm_type="w", osm_id=9, names={"it": "Malga B"})
    huts = unique_huts([a, dup, b])
    assert len(huts) == 2
    db = tmp_path / "x.sqlite"
    write_peak_db(db, [], {"country": "AT"}, huts=huts)
    back = {h.id: h for h in read_huts_db(db)}
    assert set(back) == {"wd:Q1", "osm:w9"}
    assert back["osm:w9"].names == {"it": "Malga B"} and back["osm:w9"].kind == "restaurant"
    con = sqlite3.connect(db)
    hits = con.execute("SELECT h.name FROM huts_fts f JOIN huts h ON h.rowid = f.rowid WHERE huts_fts MATCH 'malga*'").fetchall()
    assert hits == [("B Alm",)]
    near = con.execute("SELECT COUNT(*) FROM huts_rtree WHERE min_lat <= 47.15 AND max_lat >= 47.05").fetchone()
    assert near == (1,)


def test_old_db_without_huts(tmp_path):
    db = tmp_path / "old.sqlite"
    sqlite3.connect(db).execute("CREATE TABLE peaks (id TEXT)").connection.commit()
    assert read_huts_db(db) == []
