import numpy as np

from peaker_pipeline.relief import decode, downsample, encode


def test_roundtrip():
    rng = np.random.default_rng(1)
    h = rng.integers(0, 9000, size=(4, 8)).astype(np.uint16)
    h[0, :] = [0, 9000, 0, 9000, 1, 2, 3, 0]
    assert (decode(encode(h)) == h).all()


def test_downsample_means_and_clamps():
    src = np.zeros((4, 8), np.float32)
    src[:2, :2] = [[100, 200], [300, 400]]
    src[2:, 6:] = -500  # sea floor
    src[0, 4] = -99999  # no data
    out = downsample(src, 4)
    assert out.shape == (2, 4)
    assert out[0, 0] == 250
    assert out[1, 3] == 0
    assert out.dtype == np.uint16
