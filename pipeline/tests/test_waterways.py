import textwrap

from peaker_pipeline.peaks.db import read_waterways_db, write_peak_db
from peaker_pipeline.peaks.waterways import (RIVER, SCALE, STREAM, Waterway, decode_tile, encode_tile, encode_tiles,
                                             kind_of, read_cache, read_osm_waterways, simplify, split_by_tile,
                                             unique_waterways, write_cache)
from peaker_pipeline.tiles import TileId


def osm_file(tmp_path):
    xml = textwrap.dedent("""\
        <?xml version="1.0" encoding="UTF-8"?>
        <osm version="0.6">
          <node id="1" lat="46.50" lon="7.90" version="1"/>
          <node id="2" lat="46.50" lon="7.95" version="1"/>
          <node id="3" lat="46.50" lon="8.00001" version="1"/>
          <node id="4" lat="46.50" lon="8.10" version="1"/>
          <node id="5" lat="46.60" lon="7.50" version="1"/>
          <node id="6" lat="46.61" lon="7.51" version="1"/>
          <node id="7" lat="46.70" lon="7.50" version="1"/>
          <node id="8" lat="46.71" lon="7.51" version="1"/>
          <way id="100" version="1">
            <nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/>
            <tag k="waterway" v="river"/><tag k="name" v="Aare"/>
          </way>
          <way id="101" version="1">
            <nd ref="5"/><nd ref="6"/><tag k="waterway" v="stream"/>
          </way>
          <way id="102" version="1">
            <nd ref="7"/><nd ref="8"/><tag k="waterway" v="stream"/><tag k="tunnel" v="culvert"/>
          </way>
          <way id="103" version="1">
            <nd ref="7"/><nd ref="8"/><tag k="waterway" v="ditch"/>
          </way>
        </osm>""")
    f = tmp_path / "rivers.osm"
    f.write_text(xml)
    return f


def test_read_osm_waterways(tmp_path):
    ways = {w.osm_id: w for w in read_osm_waterways(osm_file(tmp_path))}
    # The culvert and the ditch are left out.
    assert set(ways) == {100, 101}
    assert ways[100].kind == RIVER and ways[101].kind == STREAM
    # The straight river keeps only its ends.
    assert ways[100].points == [(790_000, 4_650_000), (810_000, 4_650_000)]


def test_kind_of():
    assert kind_of({"waterway": "canal"}) == RIVER
    assert kind_of({"waterway": "stream", "tunnel": "no"}) == STREAM
    assert kind_of({"waterway": "river", "tunnel": "yes"}) is None
    assert kind_of({"waterway": "drain"}) is None


def test_simplify_drops_small_wiggles():
    # 1 m off a 1 km line: gone; 50 m off: kept.
    line = [(8.0, 46.0), (8.005, 46.0 + 1 / 111_320), (8.013, 46.0)]
    assert len(simplify(line)) == 2
    line = [(8.0, 46.0), (8.005, 46.0 + 50 / 111_320), (8.013, 46.0)]
    assert len(simplify(line)) == 3


def test_split_by_tile_keeps_the_crossing_segment_in_both_tiles():
    w = Waterway(1, RIVER, [(790_000, 4_650_000), (795_000, 4_650_000), (805_000, 4_650_000), (810_000, 4_650_000)])
    tiles = split_by_tile([w])
    assert set(tiles) == {TileId(46, 7), TileId(46, 8)}
    assert tiles[TileId(46, 7)] == [(RIVER, w.points[:3])]
    assert tiles[TileId(46, 8)] == [(RIVER, w.points[1:])]


def test_split_by_tile_reopens_pieces():
    # Leaves the tile and comes back: two pieces.
    w = Waterway(1, STREAM, [(799_000, 4_650_000), (801_000, 4_650_000), (802_000, 4_650_000),
                             (803_000, 4_650_000), (799_500, 4_650_000)])
    pieces = split_by_tile([w])[TileId(46, 7)]
    assert pieces == [(STREAM, w.points[:2]), (STREAM, w.points[3:])]


def test_encode_decode_round_trip():
    tile = TileId(-34, -71)
    pieces = [(RIVER, [(-71 * SCALE - 5, -34 * SCALE + 3), (-70 * SCALE + 7, -33 * SCALE - 1)]),
              (STREAM, [(-70_500_000, -3_350_000), (-70_500_123, -3_350_456), (-70_499_000, -3_340_000)])]
    data = encode_tile(tile, pieces)
    assert decode_tile(tile, data) == pieces
    # Short deltas take a few bytes.
    assert len(data) < 30


def test_encode_tiles_only_in_the_area():
    w = Waterway(1, RIVER, [(790_000, 4_650_000), (810_000, 4_650_000)])
    assert set(encode_tiles([w], {TileId(46, 7)})) == {TileId(46, 7)}


def test_cache_and_db_round_trip(tmp_path):
    ways = [Waterway(7, STREAM, [(1, 2), (3, 4)]), Waterway(7, STREAM, [(1, 2), (3, 4)])]
    write_cache(tmp_path / "w.json.gz", ways)
    back = read_cache(tmp_path / "w.json.gz")
    assert back[0] == ways[0]
    assert len(unique_waterways(back)) == 1

    blobs = {"N46E007": b"\x00\x02ab", "N46E008": b"\x01\x02cd"}
    db = tmp_path / "x.sqlite"
    write_peak_db(db, [], {"country": "CH"}, waterways=blobs)
    assert read_waterways_db(db) == blobs
