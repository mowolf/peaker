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
            return FakeResponse(206, data[start:], {"ETag": '"v1"',
                                                    "Content-Range": f"bytes {start}-{len(data) - 1}/{len(data)}"})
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


def test_download_starts_over_when_the_range_is_not_satisfiable(tmp_path, monkeypatch):
    # The connection dropped right after the last byte: resuming from the end gets 416, then a full download.
    data = b"0123456789"
    calls = []

    def fake_get(url, stream, timeout, headers):
        calls.append(dict(headers))
        if len(calls) == 1:
            return FakeResponse(200, data, {"ETag": '"v1"'}, fail_after=len(data))
        if "Range" in headers:
            return FakeResponse(416, b"", {})
        return FakeResponse(200, data, {"ETag": '"v1"'})

    monkeypatch.setattr(http.requests, "get", fake_get)
    monkeypatch.setattr(http.time, "sleep", lambda s: None)
    assert http.download("https://example.org/z", tmp_path / "z").read_bytes() == data
    assert calls[1]["Range"] == "bytes=10-" and "Range" not in calls[2]


def test_download_resumes_with_last_modified_when_the_etag_is_weak(tmp_path, monkeypatch):
    data = b"abcdefghij" * 4
    calls = []

    def fake_get(url, stream, timeout, headers):
        calls.append(dict(headers))
        meta = {"ETag": 'W/"weak"', "Last-Modified": "Mon, 07 Dec 2026 10:00:00 GMT"}
        if "Range" in headers:
            start = int(headers["Range"][6:-1])
            return FakeResponse(206, data[start:], {**meta, "Content-Range": f"bytes {start}-39/40"})
        return FakeResponse(200, data, meta, fail_after=15)

    monkeypatch.setattr(http.requests, "get", fake_get)
    monkeypatch.setattr(http.time, "sleep", lambda s: None)
    assert http.download("https://example.org/w", tmp_path / "w").read_bytes() == data
    assert calls[1]["If-Range"] == "Mon, 07 Dec 2026 10:00:00 GMT"


def test_download_ignores_a_206_from_the_wrong_offset(tmp_path, monkeypatch):
    data = b"0123456789" * 3
    n = {"calls": 0}

    def fake_get(url, stream, timeout, headers):
        n["calls"] += 1
        if n["calls"] == 1:
            return FakeResponse(200, data, {"ETag": '"v1"'}, fail_after=12)
        # Claims a partial answer but from byte 0: the whole file, so it must overwrite, not append.
        return FakeResponse(206, data, {"ETag": '"v1"', "Content-Range": "bytes 0-29/30"})

    monkeypatch.setattr(http.requests, "get", fake_get)
    monkeypatch.setattr(http.time, "sleep", lambda s: None)
    assert http.download("https://example.org/o", tmp_path / "o").read_bytes() == data


def test_write_atomic_leaves_no_partial_file(tmp_path, monkeypatch):
    target = tmp_path / "sub" / "cache.json"
    http.write_atomic(target, "[1]")
    assert target.read_text() == "[1]"

    def fail(self, data):
        raise OSError("disk full")

    monkeypatch.setattr(type(target), "write_bytes", fail)
    try:
        http.write_atomic(target, b"[2]")
    except OSError:
        pass
    assert target.read_text() == "[1]"
    assert sorted(p.name for p in target.parent.iterdir()) == ["cache.json"]
