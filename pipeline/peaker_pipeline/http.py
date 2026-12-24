"""Small download helper with retries and atomic writes."""

from __future__ import annotations

import logging
import os
import time
import uuid
from pathlib import Path

import requests

log = logging.getLogger(__name__)

USER_AGENT = "peaker-pipeline/0.1 (+https://github.com/mowolf/peaker)"


def download(url: str, dest: Path | str, retries: int = 4, timeout: float = 120) -> Path:
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    # Unique temp name: parallel runs may download the same file.
    tmp = dest.with_name(f"{dest.name}.{os.getpid()}.{uuid.uuid4().hex[:8]}.part")
    delay = 2.0
    validator = None  # ETag / Last-Modified of the first response: never resume onto a newer file
    try:
        for attempt in range(retries + 1):
            # After a dropped connection, continue where it broke off (multi-GB OSM extracts) if the server can.
            have = tmp.stat().st_size if tmp.exists() else 0
            headers = {"User-Agent": USER_AGENT}
            if have and validator:
                headers["Range"] = f"bytes={have}-"
                headers["If-Range"] = validator
            try:
                with requests.get(url, stream=True, timeout=timeout, headers=headers) as r:
                    if r.status_code == 416 and "Range" in headers:
                        # Nothing left to send from there (the drop came after the last byte, or the file
                        # shrank): start over rather than give up on a client error.
                        log.warning("range not satisfiable, downloading again: %s", url)
                        tmp.unlink(missing_ok=True)
                        validator = None
                        continue
                    r.raise_for_status()
                    resumed = "Range" in headers and r.status_code == 206 and _range_start(r) == have
                    if not resumed:
                        validator = _validator(r)
                    with open(tmp, "ab" if resumed else "wb") as f:
                        for chunk in r.iter_content(1 << 20):
                            f.write(chunk)
                tmp.replace(dest)
                return dest
            except requests.RequestException as e:
                if attempt == retries or (isinstance(e, requests.HTTPError) and e.response is not None
                                          and 400 <= e.response.status_code < 500
                                          and e.response.status_code not in (408, 429)):
                    raise
                log.warning("download failed (%s), retrying in %.0fs: %s", e, delay, url)
                time.sleep(delay)
                delay *= 2
    finally:
        tmp.unlink(missing_ok=True)
    raise requests.ConnectionError(f"download failed after {retries + 1} attempts: {url}")


def retry_after(r: requests.Response, default: float) -> float:
    """Seconds to wait before asking again: the `Retry-After` header, or `default` (also when it is a date)."""
    try:
        return max(0.0, float(r.headers.get("Retry-After", default)))
    except ValueError:
        return default


def _validator(r: requests.Response) -> str | None:
    """What `If-Range` may carry: a strong ETag or Last-Modified (a weak ETag, ``W/"…"``, is not allowed there)."""
    etag = r.headers.get("ETag")
    if etag and not etag.startswith("W/"):
        return etag
    return r.headers.get("Last-Modified")


def _range_start(r: requests.Response) -> int | None:
    """First byte of a 206 response (``Content-Range: bytes 37-99/100``)."""
    value = r.headers.get("Content-Range", "")
    try:
        return int(value.split(" ", 1)[1].split("-", 1)[0])
    except (IndexError, ValueError):
        return None


def write_atomic(path: Path | str, data: bytes | str) -> None:
    """Write a file so that it is either complete or absent: caches are trusted once they exist, and a run can be
    stopped at any moment (the CI step's timeout)."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.{os.getpid()}.{uuid.uuid4().hex[:8]}.part")
    try:
        if isinstance(data, str):
            tmp.write_text(data, encoding="utf-8")
        else:
            tmp.write_bytes(data)
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)
