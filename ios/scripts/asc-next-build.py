"""Prints "<team ID> <build number>" for the next local TestFlight upload (testflight.sh).

The number is the highest one on App Store Connect plus a second part: 419 → 419.1 → 419.2. It is above every
uploaded build, and below the one CI uploads next (its run number, 420).
"""

import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT

now = int(time.time())
token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
                   open(os.environ["ASC_KEY_PATH"]).read(), algorithm="ES256",
                   headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})
bundle = os.environ["BUNDLE_ID"]


def get(path, **query):
    url = f"https://api.appstoreconnect.apple.com/v1/{path}?{urllib.parse.urlencode(query)}"
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"}),
                                    timeout=30) as r:
            return json.load(r)["data"]
    except urllib.error.HTTPError as e:
        sys.exit(f"App Store Connect refused {path}: HTTP {e.code} {e.read()[:300].decode(errors='replace')}")


# The filters also match longer identifiers.
apps = [a for a in get("apps", **{"filter[bundleId]": bundle}) if a["attributes"]["bundleId"] == bundle]
ids = [i for i in get("bundleIds", **{"filter[identifier]": bundle, "limit": 200})
       if i["attributes"]["identifier"] == bundle]
if not apps or not ids:
    sys.exit(f"No app record or bundle ID {bundle} on App Store Connect")

builds = get("builds", **{"filter[app]": apps[0]["id"], "sort": "-uploadedDate", "limit": 200})
versions = [b["attributes"]["version"] for b in builds]
latest = max((tuple(map(int, v.split("."))) for v in versions if re.fullmatch(r"\d+(\.\d+)*", v)), default=(0,))
print(ids[0]["attributes"]["seedId"], f"{latest[0]}.{(latest[1] if len(latest) > 1 else 0) + 1}")
