#!/usr/bin/env python3
"""Upload a signed .aab to a Google Play testing track.

    python3 android/scripts/play_upload.py tracks
    python3 android/scripts/play_upload.py upload app-release.aab --track internal --notes "What's new"

`tracks` changes nothing: it proves the key works and prints each track's name and builds.
`upload` releases the build to everyone on that track; add --draft to leave the last click in
Play Console. Production is refused on purpose.

The key is a Google service account's JSON file, kept outside git at
~/keys/xpenzes-play-upload.json (or $PLAY_UPLOAD_KEY). Needs only Python 3 and openssl.
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

PACKAGE = "com.hoshizora.xpenzes"
API = "https://androidpublisher.googleapis.com"
TOKEN_URL = "https://oauth2.googleapis.com/token"
SCOPE = "https://www.googleapis.com/auth/androidpublisher"
DEFAULT_KEY = "~/keys/xpenzes-play-upload.json"
NOTES_LIMIT = 500


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def send(request, timeout=60):
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = response.read()
    except urllib.error.HTTPError as error:
        sys.exit(f"Google answered {error.code}: {error.read().decode(errors='replace')}")
    except urllib.error.URLError as error:
        sys.exit(f"Could not reach Google: {error.reason}")
    return json.loads(body) if body else {}


def access_token(key_path):
    try:
        with open(key_path) as file:
            key = json.load(file)
    except FileNotFoundError:
        sys.exit(f"No Play upload key at {key_path}")
    now = int(time.time())
    claims = {
        "iss": key["client_email"], "scope": SCOPE, "aud": TOKEN_URL, "iat": now, "exp": now + 3600,
    }
    header = {"alg": "RS256", "typ": "JWT", "kid": key["private_key_id"]}
    unsigned = b".".join(b64(json.dumps(part).encode()) for part in (header, claims))
    # openssl reads the private key from a file only this user can read, removed straight after.
    with tempfile.NamedTemporaryFile("w", suffix=".pem") as pem:
        pem.write(key["private_key"])
        pem.flush()
        signature = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", pem.name],
            input=unsigned, stdout=subprocess.PIPE, check=True,
        ).stdout
    form = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion": (unsigned + b"." + b64(signature)).decode(),
    }).encode()
    return send(urllib.request.Request(TOKEN_URL, data=form))["access_token"]


class Play:
    def __init__(self, token):
        self.auth = {"Authorization": f"Bearer {token}"}
        self.app = f"/androidpublisher/v3/applications/{PACKAGE}/edits"

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        headers = {**self.auth, "Content-Type": "application/json"}
        return send(urllib.request.Request(API + self.app + path, data, headers, method=method))

    def upload_bundle(self, edit, aab):
        headers = {
            **self.auth,
            "Content-Type": "application/octet-stream",
            "Content-Length": str(os.path.getsize(aab)),
        }
        with open(aab, "rb") as file:
            url = f"{API}/upload{self.app}/{edit}/bundles?uploadType=media"
            return send(urllib.request.Request(url, file, headers, method="POST"), timeout=600)


def show_tracks(play):
    edit = play.call("POST", "", {})["id"]
    for track in play.call("GET", f"/{edit}/tracks").get("tracks", []):
        releases = [
            f"{r.get('name', 'unnamed')} ({r['status']}, versionCode {', '.join(r.get('versionCodes', [])) or 'none'})"
            for r in track.get("releases", [])
        ]
        print(f"{track['track']}: {'; '.join(releases) or 'no releases'}")
    play.call("DELETE", f"/{edit}")


def upload(play, args):
    edit = play.call("POST", "", {})["id"]
    # An unknown track fails here, before the upload.
    play.call("GET", f"/{edit}/tracks/{urllib.parse.quote(args.track, safe='')}")
    version = play.upload_bundle(edit, args.aab)["versionCode"]
    release = {"versionCodes": [str(version)], "status": "draft" if args.draft else "completed"}
    if args.notes:
        release["releaseNotes"] = [{"language": args.notes_language, "text": args.notes}]
    play.call("PUT", f"/{edit}/tracks/{urllib.parse.quote(args.track, safe='')}",
              {"track": args.track, "releases": [release]})
    # Google's default would cancel a review already under way; stop with an error instead.
    play.call("POST", f"/{edit}:commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW")
    print(f"versionCode {version} is {'a draft' if args.draft else 'released'} on {args.track}")


def main():
    parser = argparse.ArgumentParser(description="Upload Xpenzes to a Google Play testing track.")
    parser.add_argument("--key", default=os.environ.get("PLAY_UPLOAD_KEY", DEFAULT_KEY))
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("tracks", help="check access and list the tracks; changes nothing")
    up = commands.add_parser("upload", help="release a signed .aab to a testing track")
    up.add_argument("aab")
    up.add_argument("--track", required=True, help="a name printed by `tracks`")
    up.add_argument("--notes", help="what's new, shown to testers")
    up.add_argument("--notes-language", default="en-US")
    up.add_argument("--draft", action="store_true", help="leave the roll-out to Play Console")
    args = parser.parse_args()

    if args.command == "upload":
        if args.track.split(":")[-1] == "production":
            sys.exit("This script only uploads to testing tracks. Release to production in Play Console.")
        if not os.path.isfile(args.aab):
            sys.exit(f"No such file: {args.aab}")
        if args.notes and len(args.notes) > NOTES_LIMIT:
            sys.exit(f"Release notes are {len(args.notes)} characters; Play allows {NOTES_LIMIT}.")

    play = Play(access_token(os.path.expanduser(args.key)))
    if args.command == "tracks":
        show_tracks(play)
    else:
        upload(play, args)


if __name__ == "__main__":
    main()
