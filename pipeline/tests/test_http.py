import requests

from peaker_pipeline import http


class FakeResponse:
    def __init__(self, status, body, headers, fail_after=None):
        self.status_code, self.body, self.headers, self.fail_after = status, body, headers, fail_after

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def raise_for_status(self):
        if self.status_code >= 400:
            raise requests.HTTPError(response=self)

    def iter_content(self, n):
        yield self.body[: self.fail_after or len(self.body)]
        if self.fail_after is not None:
            raise requests.ConnectionError("dropped")


def test_download_resumes_after_a_dropped_connection(tmp_path, monkeypatch):
    data = b"0123456789" * 10
    calls = []

    def fake_get(url, stream, timeout, headers):
        calls.append(dict(headers))
        if "Range" in headers:
            start = int(headers["Range"][6:-1])
            assert headers["If-Range"] == '"v1"'
            return FakeResponse(206, data[start:], {"ETag": '"v1"'})
        return FakeResponse(200, data, {"ETag": '"v1"'}, fail_after=37)

    monkeypatch.setattr(http.requests, "get", fake_get)
    monkeypatch.setattr(http.time, "sleep", lambda s: None)
    out = http.download("https://example.org/x.pbf", tmp_path / "x.pbf")
    assert out.read_bytes() == data
    assert calls[1]["Range"] == "bytes=37-"
    assert list(tmp_path.iterdir()) == [out]  # no partial file left


def test_download_starts_over_when_the_server_ignores_the_range(tmp_path, monkeypatch):
    data = b"abcdefghij" * 5
    n = {"calls": 0}

    def fake_get(url, stream, timeout, headers):
        n["calls"] += 1
        return FakeResponse(200, data, {"ETag": '"v2"'}, fail_after=10 if n["calls"] == 1 else None)

    monkeypatch.setattr(http.requests, "get", fake_get)
    monkeypatch.setattr(http.time, "sleep", lambda s: None)
    assert http.download("https://example.org/y", tmp_path / "y").read_bytes() == data
