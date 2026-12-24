# Development

How to build the app, how it works inside, what it stores and where it falls short.

## Build and install

You need macOS 27, Xcode 27 in `/Applications` (the Command Line Tools alone can't compile it) and Python 3 for the scripts. The scripts find Xcode by themselves.

```sh
scripts/yt setup      # downloads yt-dlp and Deno into .tools and checks them; run it again to update them
scripts/yt app        # builds dist/FeatherTube.app, and replaces the copy in /Applications if there is one
scripts/yt app back   # the build before that one again; the last three are kept
scripts/yt test       # unit tests: seconds, no window, no network, no account
scripts/yt check      # everything to pass before a commit: tests, real playback, warnings, benchmarks, the shipping binary
```

The first time, copy `dist/FeatherTube.app` to `/Applications` yourself. `scripts/yt help` lists the rest: a private development copy of the app (`dev`), benchmarks (`bench`), a report on how real clicks were served (`starts`), and recording YouTube's answers again for the parser tests (`fixtures`).

## How it works

**Targets.** `Sources/TubeCore` is the logic with no interface: parsers, layout arithmetic, decisions, storage. `Sources/FeatherTube` is the app as a library, and `Sources/App` is the small executable around it, so tests and benchmarks run the code that ships. Tests are in `Tests/CoreTests`, `Tests/AppTests` and `Tests/PlaybackTests`.

**Two tables.** `Route` names every place the app can go, with one text form for saved state and scripts. `AppCommand` lists every command once, with its name, key and action. The sidebar, menus, ⌘K and the shortcut sheet draw from them.

**Browsing.** `Library` asks YouTube for lists and keeps one `Page` per route: its videos, its request, its next page and any answer waiting for you to scroll back to the top. `SearchSession`, `ChannelPages`, `WatchLater` and `Subscriptions` beside it each look after one thing. The feed is one AppKit view, `GridView`, of recycled layers. Every place on it is arithmetic (`GridLayout`), and words and pictures are prepared off the main thread. The rest of the window is SwiftUI.

**Finding the streams.** `MediaEngine` asks an ordered list of sources and plays the first answer. One whose files YouTube refuses, or that keeps failing, is left alone for a while. YouTube's TV client comes first because it has Premium's formats, then two other clients that take the account, then clients that don't. Some addresses need a challenge solved, which yt-dlp's solver does inside JavaScriptCore. The bundled yt-dlp helper is the last resort.

**Playing them.** The app reads each file's segment index, from a second server if the first is slow, and writes an HLS playlist from it, served to AVPlayer from this Mac. AVPlayer fetches the media from YouTube itself and moves between qualities. A card you rest on is resolved ahead, and its preview carries on into the player when you click.

**The player.** `PlayerModel` owns the one AVPlayer. What was asked of it and what has happened since is one value, `PlayerState`, changed only by named events. Together with what AVPlayer says for itself it gives the phase every surface shows (opening, buffering, playing, paused, ended, failed). What to do about an open, a failure or the end is decided by small tested types in `TubeCore`. The watch page, full screen, the mini picture and the Floating Player show the same video with the same controls (`PlayerControls`).

**Signing in.** Until there is a session, the window is the sign-in. `GooglePage` shows Google's own page in a private web view, takes YouTube's cookies from it at the end and throws the rest away. `SignInFlow` asks YouTube whose session it is before it's saved. [SECURITY.md](../SECURITY.md) says what is kept and where it goes.

**Storage.** `history.sqlite` holds what only this Mac knows: what you watched and where you stopped, Up Next, dismissed videos and hidden channels. `feeds.sqlite` is a cache of YouTube's lists, so a launch draws at once.

## What is kept, and what leaves the Mac

| Where | What |
|---|---|
| `~/Library/Application Support/FeatherTube` | `history.sqlite`, `feeds.sqlite`, seven days of copies in `Daily Backups`, and what a restore replaced |
| `~/Library/Caches/FeatherTube` | Pictures, YouTube's player files, recently resolved streams, and a log of how fast videos started |
| Preferences | Settings, channel speeds, recent searches |
| Keychain | Your YouTube session: YouTube's cookies from the sign-in, and none of Google's own |

- **YouTube** gets the requests for what you open and look at. Videos you watch are added to your YouTube history; Settings ▸ Account turns that off. Search suggestions are asked for without your account.
- **SponsorBlock** gets the first four characters of a hash of each video's ID, never the ID or your account. Settings ▸ Playback turns it off.
- **GitHub** is asked for a newer solver only when the current one can't read YouTube's player.
- Nothing else is contacted, and the app collects no analytics. A backup (Settings ▸ Your Data) never contains your sign-in.
- The app used to be called YouTube Lite. What that copy kept is copied over on the first launch, and its own folder is left as it was.
- If `Development/youtube-session.cookies.txt` exists in the Application Support folder, a development build keeps the session in that file instead of the Keychain. The released app ignores it.

## Known limits

- YouTube breaks things a few times a year. Playback may lose Premium's formats, or stop, until the solver or a client's details are updated.
- Google may turn down a sign-in from inside an app. Passkeys and security keys don't work in the sign-in window, because Apple allows them only to approved browsers, and accounts that sign in on a company's or school's own page aren't supported.
- When the account's own source fails, a source without the account stands in, and YouTube may refuse the rest of some of its videos after about a minute. The app checks for this and asks again, but that isn't confirmed in everyday use yet.
- Above 1080p needs a Mac that decodes AV1 in hardware. AirPlay carries sound only.
- Rentals, purchases and paid channels don't play.
- Built without an Apple developer identity, macOS may ask for Keychain access again after each rebuild.

## More

[RELEASING.md](RELEASING.md) covers CI and releases, and [DESIGN.md](DESIGN.md) has the design rules.

The app bundles [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [Deno](https://github.com/denoland/deno), which `scripts/yt setup` downloads from their own releases. yt-dlp's source is under the Unlicense, but its built executable includes code under the GPLv3 or later ([its licences](https://github.com/yt-dlp/yt-dlp/blob/master/THIRD_PARTY_LICENSES.txt)). Deno is under the MIT licence. Segments to skip come from [SponsorBlock](https://sponsor.ajay.app).
