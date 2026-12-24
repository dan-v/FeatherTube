#!/usr/bin/env python3
"""Records the anonymous YouTube answers TubeCore's parsers read, scrubs and trims them, and writes Tests/Fixtures.

Run through `scripts/yt fixtures`, which has the tests write the tokens TubeCore builds, and checks the recordings. Every request is cookie-less and signed out: no cookie jar, no visitor ID sent, nothing from the account.
Only public channels, videos and queries named below go into requests.

  record_fixtures.py --tokens FILE --out DIR [--raw DIR]   record, scrub, trim into DIR (and keep the untrimmed, scrubbed answers in --raw)
  record_fixtures.py --tv-session COOKIES --out DIR       only player-tv.json: the one signed-in answer (see record_tv)
"""
import argparse
import base64
import gzip
import json
import re
import sys
import time
import urllib.parse
import urllib.request

# Public subjects, chosen to stay put: a channel with chapters, playlists, an About panel and a banner; a 24/7 live stream.
CHANNEL = "UCYO_jab_esuFRV4b17AJtAw"          # 3Blue1Brown
CHANNEL_TITLE = "3Blue1Brown"
CHANNEL_HANDLE = "@3blue1brown"
LIVE_CHANNEL = "UCSJ4gkVC6NrvII8umztf0Ow"     # Lofi Girl
NEXT_VIDEO = "aircAruvnKk"                    # "But what is a neural network?": chapters, heatmap, comments
PLAYER_VIDEO = "8jPQjjsBbIc"                  # TED, captions in many languages (the same talk as InnerTubePlayerFixture)
PLAYLIST = "PLZHQObOWTQDPD3MizzM2xVFitgF8hE_ab"  # Essence of linear algebra
SEARCH_QUERY = "3blue1brown"
PLAYLIST_QUERY = "linear algebra playlist"
CHANNEL_QUERY = "linear algebra"                # searched for within CHANNEL
SUGGEST_QUERY = "3blue1brown"
# Channels that stream most days, for a just-ended broadcast (post-live). Best effort: none may have one.
POST_LIVE_CANDIDATES = ["UCoMdktPbSTixAyNGwb-UYkQ", "UCNye-wNBqNL5ZzHSJj3l8Bg", "UCBi2mrWuNuyYy4gbM6fU18Q",
                        "UCeY0bbntWzzVIaj2z3QigXg", "UCLA_DiR1FfKNvjuUpBHmylQ", "UC16niRr50-MSBwiO3YDb3RA"]

WEB_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
WEB_CONTEXT = {"client": {"clientName": "WEB", "clientVersion": "2.20251020.00.00", "hl": "en"}}
VISIONOS_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
VISIONOS_CONTEXT = {"client": {"clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                               "userAgent": VISIONOS_UA, "osName": "visionOS", "osVersion": "26.5.23O471", "hl": "en"}}
TABS = {"videos": "EgZ2aWRlb3PyBgQKAjoA", "live": "EgdzdHJlYW1z8gYECgJ6AA==", "playlists": "EglwbGF5bGlzdHPyBgQKAkIA",
        "search": "EgZzZWFyY2jyBgQKAloA"}

# No cookie processor: urllib's default opener keeps no cookies and sends none.
OPENER = urllib.request.build_opener()
seen_visitor_data = set()


def http(url, body=None, ua=WEB_UA, extra=None):
    headers = {"User-Agent": ua, "Accept-Language": "en"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    headers.update(extra or {})
    request = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), headers=headers)
    for attempt in range(3):
        try:
            with OPENER.open(request, timeout=20) as response:
                return response.read()
        except Exception as error:  # noqa: BLE001 - network: retry, then report
            if attempt == 2:
                raise RuntimeError(f"{url}: {error}") from error
            time.sleep(1 + attempt)


def innertube(path, payload, context=WEB_CONTEXT, ua=WEB_UA, extra=None):
    body = dict(payload, context=context)
    data = json.loads(http(f"https://www.youtube.com/youtubei/v1/{path}?prettyPrint=false", body, ua, extra))
    visitor = (data.get("responseContext") or {}).get("visitorData")
    if visitor:
        seen_visitor_data.add(visitor)
    return data


bot_check = {}


def player(video):
    """As CookielessSource asks: anonymous; on "confirm you're not a bot", once more with the throwaway visitor ID that came with it
    (YouTube's own, made for this cookie-less request; it's never stored, and it's scrubbed from what's written)."""
    payload = {"videoId": video, "playbackContext": {"contentPlaybackContext": {"html5Preference": "HTML5_PREF_WANTS"}},
               "contentCheckOk": True, "racyCheckOk": True}
    headers = {"Origin": "https://www.youtube.com", "X-YouTube-Client-Name": "101", "X-YouTube-Client-Version": "1.02"}
    if "visitor" in bot_check:
        headers["X-Goog-Visitor-Id"] = bot_check["visitor"]
    data = innertube("player", payload, context=VISIONOS_CONTEXT, ua=VISIONOS_UA, extra=headers)
    status = data.get("playabilityStatus") or {}
    if status.get("status") == "LOGIN_REQUIRED" and "not a bot" in (status.get("reason") or "").lower() and "visitor" not in bot_check:
        bot_check["answer"] = data
        bot_check["visitor"] = data["responseContext"]["visitorData"]
        return player(video)
    return data


# MARK: Scrubbing

# Keys no parser reads that carry tracking, the visitor, ads or the session.
DROP = {"responseContext", "trackingParams", "clickTrackingParams", "serviceTrackingParams", "visitorData", "adSignalsInfo",
        "loggingContext", "loggingDirectives", "playbackTracking", "playerAds", "adPlacements", "adSlots", "attestation",
        "heartbeatParams", "adBreakHeartbeatParams", "playerConfig", "microformat", "topbar", "annotations", "endscreen", "cards",
        "csn", "clientScreenNonce", "cpn", "ei", "accessibility", "accessibilityData", "menu", "playerSettingsMenuData",
        "onResponseReceivedActions_tracking", "frameworkUpdates_unused", "trackingUrl", "conversionUrls", "impressionUrls",
        "survey", "consentBump", "mealbarPromoRenderer", "background", "overlay", "statsUrl", "ptrackingUrl", "qoeUrl",
        "atrUrl", "videostatsPlaybackUrl", "videostatsDelayplayUrl", "videostatsWatchtimeUrl", "youtubeRemarketingUrl",
        "googleRemarketingUrl", "watchEndpointSupportedOnesieConfig", "serializedShareEntity", "unserializedShareEntity",
        "shareEntityKey", "loggingParams", "params_tracking"}
# Stream and caption addresses keep only what describes the media; everything else (address, expiry, signatures) goes.
GOOGLEVIDEO_KEEP = {"itag", "source", "requiressl", "mime", "clen", "dur", "c", "xtags", "gir", "lmt"}
TIMEDTEXT_KEEP = {"v", "lang", "kind", "name", "fmt", "tlang", "caps"}
DROP_QUERY = {"ei", "ip", "ipbits", "expire", "sparams", "signature", "sig", "lsig", "lsparams", "key", "pot", "cpn", "ctier",
              "initcwndbps", "mh", "mm", "mn", "ms", "mv", "mvi", "pl", "rms", "pcm2", "bui", "spc", "vprv", "svpuc", "txp", "met",
              "ns", "gcr", "cver", "rqh", "susc", "opi", "xoaf", "xowf", "xorp", "hl", "visitor", "vd", "cbr", "cbrver", "cos",
              "cosver", "cplatform", "cmodel", "cbrand", "cosname", "pvi"}


def scrub_url(text):
    try:
        parts = urllib.parse.urlsplit(text)
    except ValueError:
        return text
    if not parts.scheme.startswith("http") or not (parts.query or parts.netloc.endswith(".googlevideo.com")):
        return text
    query = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
    host = parts.netloc
    path = parts.path
    if host.endswith(".googlevideo.com"):
        # Manifests carry the same fields as path segments (/expire/…/ei/…/ip/…): keep only what kind of manifest it is.
        segments = path.strip("/").split("/")
        path = "/" + "/".join(segments[:3] if segments[:2] == ["api", "manifest"] else segments[:1]) + ("/id/TEST/sig/TEST" if segments[:1] == ["api"] else "")
        host = "manifest.googlevideo.com" if host.startswith("manifest.") else "rr1---sn-test.googlevideo.com"
        query = [(k, v) for k, v in query if k in GOOGLEVIDEO_KEEP] + [("id", "o-TEST"), ("sig", "TEST")]
    elif parts.path.startswith("/api/timedtext"):
        query = [(k, v) for k, v in query if k in TIMEDTEXT_KEEP] + [("signature", "TEST")]
    else:
        query = [(k, v) for k, v in query if k not in DROP_QUERY]
    return urllib.parse.urlunsplit((parts.scheme, host, path, urllib.parse.urlencode(query), parts.fragment))


STORYBOARD_SIGNATURE = re.compile(r"rs\$[A-Za-z0-9_-]+")


def scrub(value, key=None):
    if isinstance(value, dict):
        return {k: scrub(v, k) for k, v in value.items() if k not in DROP}
    if isinstance(value, list):
        return [scrub(v) for v in value]
    if isinstance(value, str):
        if key == "spec":  # the storyboard spec: a URL template, then levels whose last field is a signature
            return STORYBOARD_SIGNATURE.sub("rs$TEST", scrub_url(value.split("|")[0]) + "|" + "|".join(value.split("|")[1:]))
        if value.startswith("http") or value.startswith("//"):
            return scrub_url(value)
    return value


def anonymize_commenters(data):
    """Commenters' names and pictures are public, but nobody in the fixtures needs to be identifiable: each handle becomes
    "@commenter-N" wherever it appears in the answer (the author, accessibility labels, replies that mention it)."""
    names = {}
    for mutation in (((data.get("frameworkUpdates") or {}).get("entityBatchUpdate") or {}).get("mutations") or []):
        payload = (mutation.get("payload") or {}).get("commentEntityPayload") or {}
        author = payload.get("author")
        if isinstance(author, dict):
            original = author.get("displayName", "")
            if original and original != CHANNEL_HANDLE:
                names.setdefault(original, f"@commenter-{len(names) + 1}")
            for k in list(author):
                if k not in ("displayName", "isVerified", "isCreator", "isArtist"):
                    del author[k]
            author["avatarThumbnailUrl"] = "https://yt3.ggpht.com/commenter=s88-c-k-c0x00ffffff-no-rj"
    if not names:
        return data
    pattern = re.compile("|".join(re.escape(name) for name in sorted(names, key=len, reverse=True)))

    def rename(value):
        if isinstance(value, dict):
            return {k: rename(v) for k, v in value.items()}
        if isinstance(value, list):
            return [rename(v) for v in value]
        if isinstance(value, str):
            return pattern.sub(lambda match: names[match.group(0)], value)
        return value
    return rename(data)


# Not a real visitor: protobuf field 1 = "FIXTURETEST", base64, percent-encoded as YouTube sends it.
SYNTHETIC_VISITOR = "CgtGSVhUVVJFVEVTVA%3D%3D"
SYNTHETIC_VISITOR_FIELD = '"responseContext": {"visitorData": "CgtGSVhUVVJFVEVTVA%3D%3D"}'


# MARK: Trimming

LIST_CAP = 6
PLAYER_ITAGS = {134, 136, 160, 247, 398, 139, 140, 251}


def has_continuation(value):
    return "continuationItemRenderer" in json.dumps(value)[:20000] if isinstance(value, dict) else False


# Size only: nothing reads these menus, palettes, shopping shelves and sheets, and they're most of a lockup's bytes.
TRIM_DROP = {"menuButton", "themedPalette", "videoActions", "merchandiseShelfRenderer", "productListRenderer", "pageVisualEffects",
             "thumbnailHoverOverlayToggleActionsViewModel", "structuredDescriptionContentRenderer", "showSheetCommand", "sheetViewModel",
             "lottieData", "subscribeButton", "subscribeButtonViewModel", "sortFilterSubMenuRenderer"}
# Kept where a parser reads it: the comments' Top / Newest menu.
TRIM_KEEP_UNDER = {"sortFilterSubMenuRenderer": "sortMenu"}
# What `frameworkUpdates` keeps: comments, their toolbar states (the creator's heart) and the heatmap.
KEPT_ENTITIES = {"commentEntityPayload", "engagementToolbarStateEntityPayload", "macroMarkersListEntity"}


def kind(item):
    """What a list entry is: its renderer's name (two levels down for wrappers) and, for a lockup, what it's of."""
    names, value = [], item
    for _ in range(3):
        if not isinstance(value, dict) or not value:
            break
        name = next(iter(value))
        names.append(name)
        value = value[name]
        if isinstance(value, dict) and "contentType" in value:
            names.append(value["contentType"])
            if "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE" in json.dumps(value):
                names.append("LIVE")
            break
    return "/".join(names)


def trim(value, key=None):
    """Long lists keep their first few entries, two of any kind not yet among them (a channel or a playlist in search), and a
    trailing continuation, which is where YouTube puts the next page's token."""
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if k in TRIM_DROP and TRIM_KEEP_UNDER.get(k) != key:
                continue
            if k == "adaptiveFormats":
                out[k] = [f for f in v if f.get("itag") in PLAYER_ITAGS]
            elif k == "formats":
                out[k] = v[:1]
            elif k == "translationLanguages":
                out[k] = v[:3]
            elif k == "captionTracks":
                out[k] = [t for t in v if t.get("kind") == "asr"][:1] + [t for t in v if t.get("kind") != "asr"][:3]
            elif k == "mutations":
                payloads = [m.get("payload") or {} for m in v]
                every = [m for m, p in zip(v, payloads) if "commentEntityPayload" in p]
                # The first few, and the first one the creator hearted when it isn't among them.
                hearted = [m for m in every[LIST_CAP:] if "creatorThumbnailUrl" in (m["payload"]["commentEntityPayload"].get("toolbar") or {})][:1]
                comments = every[:LIST_CAP] + hearted
                states = {(m["payload"]["commentEntityPayload"].get("properties") or {}).get("toolbarStateKey") for m in comments}
                toolbars = [m for m, p in zip(v, payloads) if (p.get("engagementToolbarStateEntityPayload") or {}).get("key") in states]
                heat = [m for m, p in zip(v, payloads) if "macroMarkersListEntity" in p]
                out[k] = [trim(m) for m in heat + comments + toolbars]
            elif k in ("tabs", "markersMap", "engagementPanels", "metadataRows", "metadataParts", "sources", "thumbnails", "runs", "chapters"):
                out[k] = [trim(x) for x in v] if isinstance(v, list) else trim(v)
            else:
                out[k] = trim(v, k)
        return out
    if isinstance(value, list):
        if len(value) > LIST_CAP and all(isinstance(x, dict) for x in value):
            kept = value[:LIST_CAP]
            counts = {}
            for x in kept:
                counts[kind(x)] = counts.get(kind(x), 0) + 1
            for x in value[LIST_CAP:-1]:
                if counts.get(kind(x), 0) < 2:
                    counts[kind(x)] = counts.get(kind(x), 0) + 1
                    kept.append(x)
            if has_continuation(value[-1]) or counts.get(kind(value[-1]), 0) < 2:
                kept.append(value[-1])
            return [trim(x) for x in kept]
        return [trim(x) for x in value]
    return value


def other_words(vtt):
    """The captions with every word replaced by one of the same length: what was said belongs to the speaker, and only the timing, the
    line breaks and the markup are read."""
    filler = "loremipsumdolorsitametconsecteturadipiscingelit"
    kept = re.compile(r"^(WEBVTT|Kind:|Language:|NOTE|STYLE|\S+ --> )")

    def stand_in(match):
        word = match.group(0)
        other = (filler[len(word) % 7:] * 3)[:len(word)]
        return other.capitalize() if word[0].isupper() else other

    return "\n".join(line if kept.match(line) else re.sub(r"<[^>]*>|&\w+;|[^\W\d_]+", lambda m: m.group(0) if m.group(0)[0] in "<&" else stand_in(m), line)
                     for line in vtt.split("\n"))


def drop_unread_entities(data):
    """`frameworkUpdates` keeps `KEPT_ENTITIES`; any other entity is left out."""
    batch = (data.get("frameworkUpdates") or {}).get("entityBatchUpdate")
    if isinstance(batch, dict):
        keep = [m for m in batch.get("mutations") or [] if KEPT_ENTITIES & set(m.get("payload") or {})]
        data["frameworkUpdates"] = {"entityBatchUpdate": {"mutations": keep}}
    return data


def leaks(text):
    """Anything in a written fixture that could identify this recording's visitor or session."""
    found = []
    for visitor in seen_visitor_data:
        decoded = urllib.parse.unquote(visitor)
        candidates = {visitor, decoded, urllib.parse.quote(decoded, safe="")}
        try:  # the visitor ID inside: field 1 of the protobuf, an 11-character string
            raw = base64.urlsafe_b64decode(decoded + "=" * (-len(decoded) % 4))
            if raw[:1] == b"\x0a":
                candidates.add(raw[2:2 + raw[1]].decode("ascii", "ignore"))
        except Exception:  # noqa: BLE001
            pass
        found += [c for c in candidates if len(c) >= 8 and c in text]
    # Addresses (the recording machine's IP, in a query or a manifest path), the serving node near it, session values.
    for pattern in [r'"visitorData"', r'"trackingParams"', r'"clickTrackingParams"', r"[?&/]ip[=/]", r"ip%3D", r"[?&/]ei[=/]", r"/expire/",
                    r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b", r"\bsn-(?!test\b)[a-z0-9]{4,}", r"SAPISID", r"__Secure-", r'"responseContext"']:
        if re.search(pattern, text):
            found.append(pattern)
    return found


# MARK: The signed-in TV answer (PlayerSource)

# A public music video whose TV answer, signed in to a Premium account, lists 721 ("1080p Premium") and 141, every format
# ciphered: the parts PlayerSource solves (n and the signature) and the account-only formats.
TV_VIDEO = "OPf0YbXqDm0"
TV_UA = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"
TV_CONTEXT = {"client": {"clientName": "TVHTML5", "clientVersion": "5.20260707", "deviceMake": "Samsung", "deviceModel": "UKS9800",
                         "userAgent": TV_UA, "osName": "Tizen", "osVersion": "2.4.0", "hl": "en", "timeZone": "UTC", "utcOffsetMinutes": 0}}
TV_ITAGS = {721, 399, 137, 136, 160, 140, 141, 251, 258}
SYNTHETIC_LOGGED_IN = {"serviceTrackingParams": [{"service": "GFEEDBACK", "params": [{"key": "logged_in", "value": "1"}]}]}


def read_cookies(path):
    """The youtube.com rows of a Netscape cookie file: name to value. Values are only sent to youtube.com and checked against
    what's written; they're never printed."""
    cookies = {}
    for line in open(path, encoding="utf-8"):
        row = line[len("#HttpOnly_"):] if line.startswith("#HttpOnly_") else line
        fields = row.rstrip("\n").split("\t")
        if not row.startswith("#") and len(fields) == 7 and fields[0].lstrip(".") in ("youtube.com", "www.youtube.com"):
            cookies[fields[5]] = fields[6]
    return cookies


def record_tv(session):
    """The one signed-in request here, a read: the tv_samsung player answer as PlayerSource asks for it (PlayerClient's
    request), with the account's cookies and SAPISIDHASH authorization. Opt-in, never part of a plain run. Three
    requests: iframe_api and the player script (cookieless, for the signature timestamp), then the player answer."""
    import hashlib
    cookies = read_cookies(session)
    page = http("https://www.youtube.com/iframe_api").decode()
    version = re.search(r"player\\?/([0-9a-fA-F]{8})\\?/", page).group(1)
    script = http(f"https://www.youtube.com/s/player/{version}/player_ias.vflset/en_US/base.js").decode()
    sts = int(re.search(r"signatureTimestamp\s*:\s*([0-9]{5})", script).group(1))
    stamp = int(time.time())

    def part(secret):
        return f"{stamp}_" + hashlib.sha1(f"{stamp} {secret} https://www.youtube.com".encode()).hexdigest()
    authorization = ["SAPISIDHASH " + part(cookies.get("SAPISID") or cookies["__Secure-3PAPISID"])]
    for name, label in (("__Secure-1PAPISID", "SAPISID1PHASH"), ("__Secure-3PAPISID", "SAPISID3PHASH")):
        if name in cookies:
            authorization.append(f"{label} " + part(cookies[name]))
    payload = {"videoId": TV_VIDEO, "contentCheckOk": True, "racyCheckOk": True,
               "playbackContext": {"contentPlaybackContext": {"html5Preference": "HTML5_PREF_WANTS", "signatureTimestamp": sts}}}
    headers = {"Cookie": "; ".join(f"{k}={v}" for k, v in cookies.items()), "Origin": "https://www.youtube.com",
               "X-Origin": "https://www.youtube.com", "X-Youtube-Client-Name": "7", "X-Youtube-Client-Version": "5.20260707",
               "Authorization": " ".join(authorization)}
    data = innertube("player", payload, context=TV_CONTEXT, ua=TV_UA, extra=headers)
    flags = [p.get("value") for s in (data.get("responseContext") or {}).get("serviceTrackingParams") or [] for p in s.get("params") or []
             if p.get("key") == "logged_in"]
    if flags != ["1"]:
        raise RuntimeError("The TV answer wasn't signed in; the session may have expired.")
    return data, cookies


def scrub_tv(data):
    """`scrub` plus what only the TV answer has: each distinct `n` challenge and ciphered signature becomes a made-up one of the
    same shape (`nTEST…`, `sTEST…`), consistently, and a cipher's URL is scrubbed like any stream URL. The `logged_in` flag is
    kept in a made-up responseContext of its own."""
    made_up = {}

    def stand_in(prefix, value):
        return made_up.setdefault((prefix, value), f"{prefix}TEST{len(made_up):04d}" + "x" * max(0, len(value) - 9))

    def stream_url(text):
        parts = urllib.parse.urlsplit(text)
        query = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
        n = next((v for k, v in query if k == "n"), None)
        clean = scrub_url(text)
        if n is None:
            return clean
        return clean + "&n=" + stand_in("n", n)

    formats = (data.get("streamingData") or {}).get("adaptiveFormats") or []
    for entry in formats + ((data.get("streamingData") or {}).get("formats") or []):
        if "url" in entry:
            entry["url"] = stream_url(entry["url"])
        cipher = entry.get("signatureCipher")
        if cipher:
            fields = dict(urllib.parse.parse_qsl(cipher))
            entry["signatureCipher"] = urllib.parse.urlencode({"s": stand_in("s", fields["s"]), "sp": fields.get("sp", "signature"),
                                                              "url": stream_url(fields["url"]).replace("&sig=TEST", "")})
    clean = scrub(data)
    clean["responseContext"] = SYNTHETIC_LOGGED_IN
    streaming = clean.get("streamingData") or {}
    streaming["adaptiveFormats"] = [f for f in streaming.get("adaptiveFormats") or [] if f.get("itag") in TV_ITAGS]
    streaming["formats"] = (streaming.get("formats") or [])[:1]
    return clean


def write_tv(session, out):
    data, cookies = record_tv(session)
    clean = scrub_tv(data)
    text = json.dumps(clean)
    problems = leaks(text.replace(json.dumps({"responseContext": SYNTHETIC_LOGGED_IN})[1:-1], ""))
    # The session itself, in any form a value might take in the answer.
    problems += ["a cookie value" for value in cookies.values() if len(value) >= 8 and (value in text or urllib.parse.quote(value, safe="") in text)]
    for pattern in [r"SAPISIDHASH", r"datasyncId", r"obfuscatedGaiaId", r"onBehalfOfUser", r"delegatedSessionId", r"[\w.+-]+@[\w-]+\.[\w.]+"]:
        if re.search(pattern, text):
            problems.append(pattern)
    if problems:
        print("Refusing: the scrubbed TV answer still holds session or account data:\n  " + "\n  ".join(sorted(set(problems))), file=sys.stderr)
        sys.exit(1)
    size = write(out, "player-tv.json", clean, compress=True)
    formats = sorted({f.get("itag") for f in clean["streamingData"]["adaptiveFormats"]})
    print(f"Recorded player-tv.json.gz ({size / 1024:.0f} KB): {TV_VIDEO}, itags {formats}.")


# MARK: Recording

def find(value, key):
    if isinstance(value, dict):
        if key in value:
            yield value[key]
        for v in value.values():
            yield from find(v, key)
    elif isinstance(value, list):
        for v in value:
            yield from find(v, key)


def continuation(data):
    for item in find(data, "continuationItemRenderer"):
        token = (((item.get("continuationEndpoint") or {}).get("continuationCommand") or {}).get("token")
                 or ((((item.get("button") or {}).get("buttonRenderer") or {}).get("command") or {}).get("continuationCommand") or {}).get("token"))
        if token:
            return token
    raise RuntimeError("no continuation token")


def next_comments(page):
    """As Comments.page takes it: the last continuation among the page's items, not a thread's replies."""
    for endpoint in page.get("onResponseReceivedEndpoints") or []:
        for command in endpoint.values():
            items = command.get("continuationItems") or [] if isinstance(command, dict) else []
            if items and "continuationItemRenderer" in items[-1]:
                return continuation(items[-1])
    raise RuntimeError("no next comments page")


def comments_token(next_data):
    contents = next_data["contents"]["twoColumnWatchNextResults"]["results"]["results"]["contents"]
    for section in contents:
        renderer = section.get("itemSectionRenderer") or {}
        if renderer.get("sectionIdentifier") == "comment-item-section":
            return continuation(renderer)
    raise RuntimeError("no comment section")


def replies_token(page):
    """The first thread's "N replies" continuation, as Comments.page reads it."""
    for endpoint in page.get("onResponseReceivedEndpoints") or []:
        for command in endpoint.values():
            for item in (command.get("continuationItems") or [] if isinstance(command, dict) else []):
                replies = ((item.get("commentThreadRenderer") or {}).get("replies") or {}).get("commentRepliesRenderer")
                if replies:
                    return continuation(replies)
    raise RuntimeError("no thread with replies")


def record_comments(watch):
    """A video's first page of comments (Top), the next page, and the first thread's replies."""
    out = {"comments.json": innertube("next", {"continuation": comments_token(watch)})}
    out["comments-continuation.json"] = innertube("next", {"continuation": next_comments(out["comments.json"])})
    out["comments-replies.json"] = innertube("next", {"continuation": replies_token(out["comments.json"])})
    return out


def tab_videos(channel, tab="live"):
    """The video lockups of a channel's tab, in order, each with its text (for "Streamed 2 hours ago")."""
    data = innertube("browse", {"browseId": channel, "params": TABS[tab]})
    found = {}
    for lockup in find(data, "lockupViewModel"):
        if lockup.get("contentType") == "LOCKUP_CONTENT_TYPE_VIDEO":
            found.setdefault(lockup["contentId"], json.dumps(lockup))
    return list(found.items())


def live_now(channel):
    """A stream that's live right now on a channel that's always streaming, and its player answer."""
    for video, _ in tab_videos(channel)[:5]:
        data = player(video)
        if (data.get("videoDetails") or {}).get("isLive"):
            return video, data
    raise RuntimeError(f"nothing live on {channel}")


def post_live(tokens):
    """A broadcast that ended in the last few hours, which YouTube still serves as a DVR window. Best effort: the Live tabs of
    channels that stream most days, then today's search results that ended minutes ago."""
    recent = re.compile(r"Streamed \d+ (minute|hour)s? ago")
    for channel in POST_LIVE_CANDIDATES:
        try:
            videos = [video for video, text in tab_videos(channel) if recent.search(text)]
        except RuntimeError:
            continue
        for video in videos[:3]:
            data = player(video)
            if (data.get("videoDetails") or {}).get("isPostLiveDvr"):
                return data
    minutes = re.compile(r"Streamed \d+ minutes? ago")
    for query in ("live stream", "news live"):
        results = innertube("search", {"query": query, "params": tokens["todayParams"]})
        for row in [row for row in find(results, "videoRenderer") if minutes.search(json.dumps(row))][:3]:
            data = player(row["videoId"])
            if (data.get("videoDetails") or {}).get("isPostLiveDvr"):
                return data
    return None


def record(tokens, ids):
    out = {}
    out["channel-videos.json"] = videos = innertube("browse", {"browseId": CHANNEL, "params": TABS["videos"]})
    out["channel-videos-continuation.json"] = innertube("browse", {"continuation": continuation(videos)})
    out["channel-popular.json"] = innertube("browse", {"continuation": tokens["popular"]})
    out["channel-oldest.json"] = innertube("browse", {"continuation": tokens["oldest"]})
    out["channel-live.json"] = innertube("browse", {"browseId": LIVE_CHANNEL, "params": TABS["live"]})
    out["channel-playlists.json"] = innertube("browse", {"browseId": CHANNEL, "params": TABS["playlists"]})
    out["channel-search.json"] = found = innertube("browse", {"browseId": CHANNEL, "params": TABS["search"], "query": CHANNEL_QUERY})
    out["channel-search-continuation.json"] = innertube("browse", {"continuation": continuation(found)})
    out["channel-about.json"] = innertube("browse", {"continuation": tokens["about"]})
    out["player-visionos.json"] = vod = player(PLAYER_VIDEO)
    live_video, out["player-live.json"] = live_now(LIVE_CHANNEL)
    ids["liveVideo"] = live_video
    ended = post_live(tokens)
    if ended:
        out["player-post-live.json"] = ended
    if "answer" in bot_check:
        out["player-bot-check.json"] = bot_check["answer"]
    tracks = vod["captions"]["playerCaptionsTracklistRenderer"]["captionTracks"]
    track = next(t for t in tracks if t.get("kind") != "asr" and t.get("languageCode", "").startswith("en"))
    out["captions.vtt"] = other_words(http(track["baseUrl"] + "&fmt=vtt", ua=VISIONOS_UA).decode()).encode()
    out["search.json"] = search = innertube("search", {"query": SEARCH_QUERY, "params": tokens["searchParams"]})
    out["search-continuation.json"] = innertube("search", {"continuation": continuation(search)})
    out["search-extras.json"] = innertube("search", {"query": SEARCH_QUERY})
    out["search-playlists.json"] = innertube("search", {"query": PLAYLIST_QUERY})
    out["suggestions.txt"] = http("https://suggestqueries-clients6.youtube.com/complete/search?" +
                                  urllib.parse.urlencode({"client": "youtube", "ds": "yt", "q": SUGGEST_QUERY}))
    out["next.json"] = watch = innertube("next", {"videoId": NEXT_VIDEO})
    out["next-live.json"] = innertube("next", {"videoId": live_video})
    out.update(record_comments(watch))
    out["playlist.json"] = innertube("browse", {"browseId": "VL" + PLAYLIST})
    return out


def write(folder, name, payload, compress):
    blob = payload if isinstance(payload, bytes) else json.dumps(payload, ensure_ascii=False, sort_keys=True, indent=1).encode()
    path = f"{folder}/{name}"
    if compress:
        path += ".gz"
        blob = gzip.compress(blob, compresslevel=9, mtime=0)
    with open(path, "wb") as handle:
        handle.write(blob)
    return len(blob)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--channel", action="store_true", help="only print the channel the tokens are for")
    parser.add_argument("--out")
    parser.add_argument("--raw")
    parser.add_argument("--tokens", help="the request tokens TubeCore builds, as JSON")
    parser.add_argument("--gzip-over", type=int, default=24_000, help="compress a trimmed fixture larger than this many bytes")
    parser.add_argument("--tv-session", help="a Netscape cookie file for a Premium account: record only player-tv.json, signed in")
    args = parser.parse_args()
    if args.channel:
        print(CHANNEL)
        return
    if not args.out:
        parser.error("--out is required")
    if args.tv_session:
        write_tv(args.tv_session, args.out)
        return
    if not args.tokens:
        parser.error("--tokens is required")
    with open(args.tokens) as handle:
        tokens = json.load(handle)
    recorded = time.time()
    ids = {}
    answers = record(tokens, ids)
    vod = answers["player-visionos.json"]["videoDetails"]
    manifest = {"recorded": round(recorded), "note": "Anonymous, cookie-less answers, scrubbed and trimmed by scripts/record_fixtures.py.",
                "ids": {"channel": CHANNEL, "channelTitle": CHANNEL_TITLE, "channelHandle": CHANNEL_HANDLE, "liveChannel": LIVE_CHANNEL,
                        "liveVideo": ids["liveVideo"], "nextVideo": NEXT_VIDEO, "playerVideo": PLAYER_VIDEO, "playerTitle": vod["title"],
                        "playerChannel": vod["channelId"], "playerDuration": vod["lengthSeconds"], "playlist": PLAYLIST,
                        "suggestQuery": SUGGEST_QUERY},
                "files": {}}
    problems = []
    for name, answer in answers.items():
        if isinstance(answer, bytes):
            raw_clean = trimmed = answer
        else:
            raw_clean = drop_unread_entities(anonymize_commenters(scrub(answer)))
            if name == "player-bot-check.json":  # what the parser reads from it, with a made-up visitor ID in place of the real one
                raw_clean["responseContext"] = {"visitorData": SYNTHETIC_VISITOR}
            trimmed = trim(raw_clean)
        if args.raw:
            write(args.raw, name, raw_clean, compress=False)
        text = trimmed.decode(errors="replace") if isinstance(trimmed, bytes) else json.dumps(trimmed)
        problems += [f"{name}: {leak}" for leak in leaks(text.replace(SYNTHETIC_VISITOR_FIELD, ""))]
        size = len(trimmed) if isinstance(trimmed, bytes) else len(json.dumps(trimmed, ensure_ascii=False, sort_keys=True, indent=1).encode())
        written = write(args.out, name, trimmed, compress=size > args.gzip_over)
        manifest["files"][name] = {"bytes": written, "compressed": size > args.gzip_over, "uncompressed": size}
    for folder in filter(None, [args.out, args.raw]):
        with open(f"{folder}/manifest.json", "w") as handle:
            json.dump(manifest, handle, indent=1, sort_keys=True)
            handle.write("\n")
    if "player-post-live.json" not in answers:
        print("No just-ended broadcast among the candidates; player-post-live.json was not recorded.", file=sys.stderr)
    if problems:
        print("Refusing: the scrubbed fixtures still hold visitor or session data:\n  " + "\n  ".join(problems), file=sys.stderr)
        sys.exit(1)
    total = sum(f["bytes"] for f in manifest["files"].values())
    print(f"Recorded {len(answers)} answers, {total / 1024:.0f} KB on disk.")


if __name__ == "__main__":
    main()
