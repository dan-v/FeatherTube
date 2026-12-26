<div align="center">

<h1><img src="docs/images/hero.webp" alt="FeatherTube. YouTube, light as a feather. The Floating Player, playing Blender's open film Cosmos Laundromat."></h1>

[**Download for Mac**](https://github.com/dan-v/FeatherTube/releases/latest) &nbsp;·&nbsp; [Install](#install) &nbsp;·&nbsp; [Build it yourself](docs/DEVELOPMENT.md)

</div>

## Lighter than Chrome and Firefox

A quarter of the memory Chrome uses, and about half the processor time.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark.svg">
  <img src="docs/images/performance-light.svg" alt="FeatherTube, FreeTube, Chrome and Firefox. Memory while playing: 226, 395, 909 and 1,656 MB. Processor while playing: 32, 37, 70 and 63% of one core. Launch to first picture: 1.9, 4.4, 2.4 and 3.6 seconds.">
</picture>

<sub>The same 1080p films on an M1 Pro, signed out. Medians of four runs, with every helper process counted; processor is the whole Mac's, above idle, as a share of one core. Chrome opens a video faster once it's running, and FreeTube draws less power. [Every result, and how we measured](docs/performance/players.md)</sub>

## Everything a player should do

- **Your subscriptions**, newest first, with Watch Later, history and playlists. No Shorts, anywhere.
- **Floating Player** that stays over your other apps, on every desktop.
- **Up to 4K** on Macs that decode AV1 in hardware, 1080p on the rest, and Premium's sharper 1080p if you have it.
- **Chapters, captions, comments and live streams**, audio only, and speeds up to 4×.
- **[SponsorBlock](https://sponsor.ajay.app)** built in, and an Up Next queue you can drag into order.
- **⌘K** for any channel, video or command, plus YouTube's own keys, media keys and AirPods.
- **No analytics**, and you can keep what you watch out of your YouTube history.

## Install

You need an Apple silicon Mac, macOS 27 or later, and a YouTube account. It's at its best with Premium. To watch without an account, try [FreeTube](https://freetubeapp.io).

1. Download the [latest release](https://github.com/dan-v/feathertube/releases/latest), unzip it and move **FeatherTube** to Applications.
2. Apple hasn't notarized the app, so macOS blocks it. After each download, run this in Terminal:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/FeatherTube.app"
   ```

3. Open it and sign in on Google's own page. If it offers a passkey, choose "Try another way".

FeatherTube doesn't read or keep your password. It keeps the sign-in in your Mac's Keychain, so if macOS asks about that after an update, click **Always Allow**. More in [Security](SECURITY.md).

> [!NOTE]
> FeatherTube is independent, not affiliated with or endorsed by YouTube or Google. YouTube's terms may not allow apps like it: [what that means for your account](SECURITY.md). Changes at YouTube can break playback until the app is updated.

<sub>[MIT licence](LICENSE). The download also contains yt-dlp and Deno, under [their own](THIRD_PARTY.md). Pictured: [Cosmos Laundromat](https://gooseberry.blender.org), © Blender Foundation, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).</sub>
