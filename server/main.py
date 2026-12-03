"""Tunefy cloud stream RELAY server.

Why a relay (not just a resolver)
---------------------------------
yt-dlp returns a googlevideo URL that is locked to the IP that produced it
(`ip=` + signature). A cloud resolver hands that URL to the phone, whose public
IP differs → HTTP 403 on every track. That is why the app needed a PC-local
server: the phone and the PC share one public IP.

This server removes the PC. It RESOLVES the URL itself and then RELAYS the
audio bytes through its own connection, so the phone only ever talks to *this*
server (same IP that resolved the link). Range is forwarded so ExoPlayer seeking
keeps working.

Contract used by the app:
    GET /stream?videoId=XXX  ->  { "url": "https://<self>/relay?videoId=XXX" }
    GET /relay?videoId=XXX   ->  audio bytes (200/206, Range aware)
    GET /health              ->  200 OK

Deploy free on Render / Railway / Fly.io (Dockerfile + railway.json provided).
"""
from __future__ import annotations

import asyncio
import hmac
import os
import re
import time
from pathlib import Path
from typing import Optional
from urllib.parse import quote as _urlencode

import httpx
from fastapi import FastAPI, Query, Request
from fastapi.responses import JSONResponse, PlainTextResponse, StreamingResponse

app = FastAPI(title="Tunefy Relay", version="1.0.0")

YT_DLP_BIN = os.getenv("YT_DLP_BIN", "yt-dlp")
COOKIES_PATH = os.getenv("COOKIES_PATH", "")

# YouTube cookies can be provided inline via env (handy on Render where there is
# no writable persistent disk): set YOUTUBE_COOKIES to the contents of a
# Netscape-format cookies.txt. Used to bypass YouTube's "Sign in to confirm
# you're not a bot" check that datacenter IPs get. Written once to a temp file.
YOUTUBE_COOKIES = os.getenv("YOUTUBE_COOKIES", "").strip()


def _cookies_file() -> str:
    """Path to a cookies.txt to pass to yt-dlp, or '' if none configured."""
    if COOKIES_PATH and Path(COOKIES_PATH).exists():
        return COOKIES_PATH
    if YOUTUBE_COOKIES:
        try:
            tmp = Path(os.getenv("TMPDIR", "/tmp")) / "tunefy_yt_cookies.txt"
            tmp.write_text(YOUTUBE_COOKIES, encoding="utf-8")
            return str(tmp)
        except Exception:  # noqa: BLE001
            return ""
    return ""

# Shared secret protecting /stream and /relay. Without it, anyone who finds
# this server's URL can relay arbitrary YouTube audio through it and drain the
# free-tier bandwidth. Set the RELAY_KEY env var on Render (any long random
# string). While unset the relay stays OPEN (dev convenience) and warns loudly.
RELAY_KEY = os.getenv("RELAY_KEY", "").strip()

if not RELAY_KEY:
    print(
        "WARNING: RELAY_KEY not set — the relay is OPEN to anyone who finds "
        "this URL. Set the RELAY_KEY env var on Render.",
        flush=True,
    )

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")

# googlevideo links expire (a few hours) and 403 once their IP/signature stops
# matching, so a resolved URL is cached only briefly and re-resolved on a 403.
_URL_CACHE: dict[str, tuple[str, float]] = {}
_CACHE_TTL = 3 * 3600  # 3 h — well under the usual ~6 h expiry
_CACHE_MAX = 500

# Forwarded response headers the player needs to stream + seek.
_RELAY_HEADERS = (
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "cache-control",
)


def _cache_get(video_id: str) -> Optional[str]:
    hit = _URL_CACHE.get(video_id)
    if not hit:
        return None
    url, ts = hit
    if time.time() - ts > _CACHE_TTL:
        _URL_CACHE.pop(video_id, None)
        return None
    return url


def _cache_put(video_id: str, url: str) -> None:
    if len(_URL_CACHE) >= _CACHE_MAX:
        # Drop the oldest entries so a long session cannot grow unbounded.
        for key in sorted(_URL_CACHE, key=lambda k: _URL_CACHE[k][1])[: _CACHE_MAX // 2]:
            _URL_CACHE.pop(key, None)
    _URL_CACHE[video_id] = (url, time.time())


async def _run_ytdlp_get_url(target: str) -> str:
    """Run yt-dlp --get-url on `target`, returning the first http URL.

    `target` is either a full YouTube watch URL or a `ytsearch1:<query>` string
    (yt-dlp's own title search, which finds a PLAYABLE upload when the specific
    videoId we were given is unavailable/unplayable). With
    `YOUTUBE_COOKIES`/`COOKIES_PATH`, yt-dlp authenticates — which is what lets
    YouTube work from a datacenter IP (Render) that would otherwise bot-check.
    """
    cmd = [
        YT_DLP_BIN,
        "--no-playlist",
        "-f", "bestaudio/best",
        "--get-url",
        "--no-warnings",
        "--socket-timeout", "15",
    ]
    cookies = _cookies_file()
    if cookies:
        cmd.extend(["--cookies", cookies])
    cmd.extend(["--", target])
    # ytsearch1 has to fetch a results page AND extract formats: measured 36s
    # with cookies and 75s without on this PC. The old 30s budget killed it
    # every single time, which is why /stream answered "no url" for every
    # title-only request (the dz_ seeds have no real videoId to fall back on).
    proc = await asyncio.create_subprocess_exec(
        *cmd,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=90)
    for line in stdout.decode("utf-8", "replace").splitlines():
        line = line.strip()
        if line.startswith("http"):
            return line
    reason = (stderr.decode("utf-8", "replace") or stdout.decode("utf-8", "replace")).strip()
    raise RuntimeError(f"yt-dlp: {reason[-400:] or 'no url'}")


async def _resolve_url(
    video_id: str, *, force: bool = False, query: Optional[str] = None
) -> str:
    """Direct googlevideo URL for a song, via yt-dlp (cached briefly).

    Resolution order:
      1. The exact `videoId` (https://www.youtube.com/watch?v=<id>).
      2. If that fails (video removed, private, region-locked, UNPLAYABLE, or
         YouTube bot-checks us) AND we know the song, a `ytsearch1:<query>`
         title search that finds a *playable* upload of the same song.

    Either way, HTTP 200 from /stream means a real, playable URL was resolved;
    a song is never handed back with a URL that doesn't work.
    """
    if not force:
        cached = _cache_get(video_id)
        if cached:
            return cached

    # A metadata seed (dz_4287297962, it_123 …) is not a YouTube id: probing
    # `watch?v=<seed>` burns a full yt-dlp run (10-30s) on a URL that cannot
    # exist before the title search even starts. Only real 11-char ids are
    # worth the direct attempt.
    targets = []
    if re.fullmatch(r"[A-Za-z0-9_-]{11}", video_id):
        targets.append(f"https://www.youtube.com/watch?v={video_id}")
    clean_query = (query or "").strip()
    if clean_query:
        targets.append(f"ytsearch1:{clean_query}")
    if not targets:
        raise RuntimeError(f"no target for videoId={video_id}")

    last_exc: Optional[Exception] = None
    for target in targets:
        try:
            url = await _run_ytdlp_get_url(target)
            _cache_put(video_id, url)
            return url
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            continue

    raise RuntimeError(
        f"yt-dlp: {(str(last_exc) or 'no url')[-400:]}"
        + (f" (videoId={video_id}" + (f", query={clean_query}" if clean_query else "") + ")")
    )


def _self_base(request: Request) -> str:
    """Public origin of THIS server, as seen by the client (proxy aware)."""
    proto = request.headers.get("x-forwarded-proto") or request.url.scheme or "https"
    host = (
        request.headers.get("x-forwarded-host")
        or request.headers.get("host")
        or request.url.netloc
    )
    return f"{proto}://{host}"


def _key_ok(request: Request, key: str) -> bool:
    """True if the request carries the shared RELAY_KEY (or none is set).

    Accepts the key as a `key` query param or an `X-Relay-Key` header, so the
    app can pass it either way. Timing-safe comparison.
    """
    if not RELAY_KEY:
        return True  # not configured -> open (dev only)
    provided = key or request.headers.get("x-relay-key", "")
    return hmac.compare_digest(provided.encode(), RELAY_KEY.encode())


@app.get("/health")
async def health():
    return PlainTextResponse("ok")


@app.get("/stream")
async def stream(
    request: Request,
    videoId: str = Query(...),
    kind: str = Query("audio"),
    key: str = Query(""),
    title: str = Query(""),
    artist: str = Query(""),
):
    """Resolve the video, then return a RELAY url for this server.

    yt-dlp runs HERE (and warms the cache) so HTTP 200 means "this video
    actually resolves" — a dead/geo-blocked video returns an error instead of
    an optimistic URL that would stall the player. The player then streams from
    /relay, which reuses the cached link (fast).

    `title` / `artist` (optional): the song's real name. When `videoId` is not
    playable, yt-dlp falls back to a `ytsearch1` title search so EVERY song
    still returns a real, working YouTube URL.
    """
    if not _key_ok(request, key):
        return JSONResponse({"error": "unauthorized"}, status_code=401)
    if not VIDEO_ID_RE.match(videoId):
        return JSONResponse({"error": "invalid videoId"}, status_code=400)
    query = " ".join(p.strip() for p in (title, artist) if p and p.strip())
    try:
        await _resolve_url(videoId, query=query or None)
    except asyncio.TimeoutError:
        return JSONResponse({"error": "yt-dlp timed out"}, status_code=504)
    except Exception as exc:  # noqa: BLE001
        return JSONResponse({"error": str(exc)[:300]}, status_code=502)
    base = _self_base(request)
    # kind is accepted for app compatibility; audio is what plays music.
    relay = f"{base}/relay?videoId={videoId}"
    if query:
        # Carry title+artist so /relay can re-resolve with the title fallback.
        relay += f"&title={_urlencode(title)}&artist={_urlencode(artist)}"
    if RELAY_KEY:
        # Carry the key so the app only needs to send it on /stream once.
        relay += f"&key={RELAY_KEY}"
    return JSONResponse({"url": relay})


@app.get("/relay")
async def relay(
    videoId: str = Query(...),
    request: Request = None,
    key: str = Query(""),
    title: str = Query(""),
    artist: str = Query(""),
):
    """Proxy the audio bytes through this server, forwarding Range for seek."""
    if not _key_ok(request, key):
        return JSONResponse({"error": "unauthorized"}, status_code=401)
    if not VIDEO_ID_RE.match(videoId):
        return JSONResponse({"error": "invalid videoId"}, status_code=400)

    query = " ".join(p.strip() for p in (title, artist) if p and p.strip())

    client_range = request.headers.get("range")
    client_ua = request.headers.get("user-agent", "Mozilla/5.0")

    # Two attempts: on 403 the cached link went stale, so re-resolve once.
    for attempt in (1, 2):
        try:
            gurl = await _resolve_url(
                videoId, force=(attempt == 2 and True), query=query or None
            )
        except asyncio.TimeoutError:
            return JSONResponse({"error": "yt-dlp timed out"}, status_code=504)
        except Exception as exc:  # noqa: BLE001
            if attempt == 2:
                return JSONResponse({"error": str(exc)[:300]}, status_code=502)
            continue

        up_headers = {"User-Agent": client_ua}
        if client_range:
            up_headers["Range"] = client_range

        client = httpx.AsyncClient(timeout=None, follow_redirects=True)
        try:
            req = client.build_request("GET", gurl, headers=up_headers)
            upstream = await client.send(req, stream=True)

            if upstream.status_code == 403 and attempt == 1:
                # Stale link — drop it and re-resolve on the next pass.
                _URL_CACHE.pop(videoId, None)
                await upstream.aclose()
                continue

            resp_headers = {
                k: v for k, v in upstream.headers.items() if k.lower() in _RELAY_HEADERS
            }

            async def _body():
                try:
                    async for chunk in upstream.aiter_raw():
                        yield chunk
                finally:
                    await upstream.aclose()
                    await client.aclose()

            return StreamingResponse(
                _body(),
                status_code=upstream.status_code,
                headers=resp_headers,
            )
        except Exception:
            await client.aclose()
            if attempt == 2:
                return JSONResponse({"error": "relay failed"}, status_code=502)

    return JSONResponse({"error": "relay failed"}, status_code=502)


if __name__ == "__main__":
    import uvicorn

    port = int(os.getenv("PORT", "8080"))
    uvicorn.run(app, host="0.0.0.0", port=port)
