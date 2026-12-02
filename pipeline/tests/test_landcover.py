import json

import numpy as np
import pytest

from peaker_pipeline import landcover
from peaker_pipeline.landcover import (LEVELS, LandCoverSource, grid_shape, mode_downsample, pack_landcover,
                                       unpack_landcover)
from peaker_pipeline.packs import PackOptions, catalog_entry, landcover_entries
from peaker_pipeline.publish import publish
from peaker_pipeline.tiles import TileId


def test_mode_takes_most_common_class_and_ignores_no_data():
    a = np.array([[1, 1, 6, 6],
                  [1, 6, 6, 0],
                  [0, 0, 7, 7],
                  [0, 3, 0, 7]], dtype=np.uint8)
    g = mode_downsample(a, 2, 2)
    assert g.tolist() == [[1, 6], [3, 7]]
    assert mode_downsample(np.zeros((4, 4), np.uint8), 2, 2).tolist() == [[0, 0], [0, 0]]


def test_mode_with_wider_columns():
    a = np.zeros((2, 6), np.uint8)
    a[:, :3] = 2
    a[:, 3:] = 8
    a[0, 0] = 5
    assert mode_downsample(a, 2, 3).tolist() == [[2, 8]]


def test_grid_shapes_follow_copernicus_bands():
    assert grid_shape(TileId(46, 7), "90")[:2] == (1200, 1200)
    assert grid_shape(TileId(46, 7), "30")[:2] == (3000, 3000)
    assert grid_shape(TileId(55, 10), "90")[:2] == (1200, 800)
    assert grid_shape(TileId(61, 9), "30")[:2] == (3000, 1500)
    assert grid_shape(TileId(-56, -70), "30")[:2] == (3000, 2000)  # 55.5°S
    for lat in range(-90, 90):
        for level, k in LEVELS.items():
            rows, cols, kr, kc = grid_shape(TileId(lat, 0), level)
            assert rows * kr == 12000 and cols * kc == 12000


def test_class_lookup():
    assert landcover._LUT[10] == 1 and landcover._LUT[60] == 6 and landcover._LUT[70] == 7
    assert landcover._LUT[100] == 11 and landcover._LUT[0] == 0 and landcover._LUT[255] == 0
    assert len(landcover.CLASS_NAMES) == landcover.NUM_CLASSES == 12


def test_pack_round_trip():
    g = np.random.default_rng(1).integers(0, 12, size=(30, 20), dtype=np.uint8)
    data = pack_landcover(-34, -71, g)
    assert data[:4] == b"PKL1" and len(data) == landcover.HEADER.size + int.from_bytes(data[16:20], "little")
    lat, lon, back = unpack_landcover(data)
    assert (lat, lon) == (-34, -71)
    assert np.array_equal(back, g)


def test_source_cells():
    assert LandCoverSource.cell_of(TileId(46, 7)) == TileId(45, 6)
    assert LandCoverSource.cell_of(TileId(-1, -1)) == TileId(-3, -3)
    assert LandCoverSource.cell_of(TileId(-3, 179)) == TileId(-3, 177)


class FakeSource(LandCoverSource):
    reads = []

    def fetch(self, cell):
        return None

    def read(self, tile):
        FakeSource.reads.append(tile.name)
        a = np.full((12000, 12000), 1, np.uint8)
        a[:6000] = 7
        return a


def test_build_reuses_published_and_builds_missing(tmp_path, monkeypatch):
    monkeypatch.setattr(landcover, "LandCoverSource", FakeSource)
    FakeSource.reads = []
    published = tmp_path / "pub" / "v1"
    (published / "landcover" / "90").mkdir(parents=True)
    (published / "landcover" / "90" / "index.json").write_text(json.dumps(
        {"N46E007": {"name": "N46E007", "bytes": 7, "sha256": "x"}}))
    out_v = tmp_path / "out" / "v1"
    tiles = {"90": [{"name": "N46E007"}, {"name": "N46E008"}], "30": [{"name": "N46E007"}]}
    opts = PackOptions(tile_index=str(published))
    lc = landcover_entries(tiles, tmp_path / "cache", out_v, opts)
    assert lc["90"][0] == {"name": "N46E007", "bytes": 7, "sha256": "x"}
    assert lc["90"][1]["name"] == "N46E008" and lc["90"][1]["bytes"] > 0
    assert [e["name"] for e in lc["30"]] == ["N46E007"]
    assert sorted(FakeSource.reads) == ["N46E007", "N46E008"]  # one read per tile for both levels
    _, _, g = unpack_landcover((out_v / "landcover" / "30" / "N46E007.pkl").read_bytes())
    assert g.shape == (3000, 3000) and g[0, 0] == 7 and g[-1, 0] == 1
    # Built once: a second run builds nothing.
    FakeSource.reads = []
    landcover_entries(tiles, tmp_path / "cache", out_v, opts)
    assert FakeSource.reads == []


def test_catalog_counts_landcover_separately():
    m = {"code": "CH", "name": "Switzerland", "bbox": [0, 0, 1, 1], "built_at": "2026",
         "tiles": {"90": [{"name": "a", "bytes": 10, "sha256": ""}]},
         "landcover": {"90": [{"name": "a", "bytes": 3, "sha256": ""}], "30": [{"name": "a", "bytes": 4, "sha256": ""}]},
         "peaks": {"bytes": 5, "count": 1}}
    assert catalog_entry(m)["bytes"] == {"90": 15, "landcover": 7}
    del m["landcover"]
    assert catalog_entry(m)["bytes"] == {"90": 15}


def test_publish_merges_landcover_index(tmp_path):
    repo, out = tmp_path / "repo" / "v1", tmp_path / "out" / "v1"
    (repo / "landcover" / "90").mkdir(parents=True)
    (repo / "landcover" / "90" / "index.json").write_text(json.dumps({"N00E000": {"name": "N00E000", "bytes": 1,
                                                                                  "sha256": "old"}}))
    (repo / "countries").mkdir()
    (out / "landcover" / "90").mkdir(parents=True)
    (out / "landcover" / "90" / "N00E001.pkl").write_bytes(b"lc")
    (out / "landcover" / "90" / "index.json").write_text("{}")
    publish(tmp_path / "out", tmp_path / "repo")
    index = json.loads((repo / "landcover" / "90" / "index.json").read_text())
    assert set(index) == {"N00E000", "N00E001"} and index["N00E001"]["bytes"] == 2
    assert "min" not in index["N00E001"]
    assert (repo / "landcover" / "90" / "N00E001.pkl").read_bytes() == b"lc"


@pytest.mark.network
def test_real_worldcover_tile(tmp_path):
    g = LandCoverSource(tmp_path).grids(TileId(46, 7), ["90"])["90"]
    assert g.shape == (1200, 1200)
    counts = np.bincount(g.ravel(), minlength=12)
    assert counts[1] > 0 and counts[6] > 0 and counts[7] > 0  # forest, rock and glaciers in the Bernese Alps
