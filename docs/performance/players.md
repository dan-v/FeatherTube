# FeatherTube beside other ways to watch YouTube

Measured on 26 December 2026, on a MacBook Pro with M1 Pro and 16 GB, macOS 27.3.1, on mains power and a 60 Hz 4K display. Four runs of each player. Each number is the median, with the lowest and highest run in brackets.

| | FeatherTube 0.4.0 | FreeTube 0.26.1 | Chrome 159 | Chrome 159, H.264 | Firefox 143 |
|---|---:|---:|---:|---:|---:|
| Memory while playing | **226 MB** (221–334) | 395 MB (359–412) | 909 MB (897–937) | 877 MB (869–927) | 1,656 MB (1,539–1,763) |
| CPU of the player's own processes | **6%** (6–8) | 25% (24–26) | 62% (61–65) | 41% (40–43) | 69% (63–69) |
| CPU the whole Mac used on top of idle | **32%** (22–37) | 37% (30–56) | 70% (68–75) | 48% (18–52) | 63% (60–74) |
| Power the whole Mac used on top of idle | 2.5 W (2.2–2.6) | **1.3 W** (0.9–1.4) | 2.8 W (2.6–3.2) | 2.2 W (2.1–2.3) | 3.7 W (2.8–4.0) |
| Launch to the video's first picture | **1.9 s** (1.4–4.0) | 4.4 s (3.5–5.0) | 2.4 s (2.3–2.5) | 2.5 s (2.2–2.7) | 3.6 s (3.4–3.8) |
| Open another video to its first picture | 0.9 s (0.5–1.3) | 1.9 s (1.6–2.1) | 0.6 s (0.3–22.2) | 0.6 s (0.4–0.9) | 1.6 s (1.3–2.1) |
| Frames dropped in 20 s | 0 | 0 | 0 | 0 | 0 |

CPU is a percentage of one core. Chrome's "open another video" is a click in a loaded page, its fastest way; by address it took 1.3 s (1.2–1.5) and 1.2 s (1.1–1.9). The others are opened by address. Three starts of a browser's first launch, before anything was timed, and one of Chrome's clicks showed no picture within 45 s and aren't in the medians.

## What it does and doesn't show

- **Memory: a clear win.** FeatherTube's heaviest run was lighter than every other player's lightest.
- **CPU: a win over the browsers, level with FreeTube.** macOS plays FeatherTube's video in processes of its own, so the app's own 6% flatters it. The whole Mac's figure counts them, and is the fair one.
- **Power: not a win.** It's level with Chrome and well behind FreeTube. The glow around the video is most of the reason: with it off (Settings ▸ Playback), the whole Mac used about 1.1 W less in a side test of two undisturbed runs each. The picture is also about 40% larger than YouTube's page shows in the same window.
- **Speed: mixed.** The median launch was the quickest, but its slowest run was slower than any of Chrome's. Clicking a video in a loaded YouTube page was as quick or quicker.

These are whole browsers with one tab. In a browser that's open anyway, a YouTube tab adds less than this. Chrome chose AV1, which Macs before M3 decode on the CPU, so Chrome was also measured with the H.264 that FeatherTube played. On an M3 or later the gap in CPU should be smaller. Safari wasn't measured.

## How

`scripts/yt bench players --rounds 4 --only lite,chrome,chrome-h264,firefox,freetube --freetube PATH`, then `scripts/players-report.py`. [Every sample](players-2026-12-26.json).

- The same Blender open films for every player in a round, players in random order, 1080p, muted, in a 1440 by 900 window in front. The browsers' version of the films is 2048 pixels wide rather than 1920, except with H.264.
- Everyone signed out, in a new profile opened once beforehand. FeatherTube was a development build of the 0.4.0 source with 40 made-up channels and 300 videos behind the player.
- 12 s after the video starts, 20 s are measured. Memory is the footprint Activity Monitor shows, over every process macOS holds the player responsible for.
- Just before each player, the Mac is measured for 8 s without one. "On top of idle" is the difference. Power is the Mac's own sensor for the whole computer.
- The first picture is the first frame of the video itself, not a thumbnail. In FeatherTube it's when AVPlayer says a frame is ready to show.
