<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-dark.svg">
    <img src="docs/images/logo-light.svg" alt="FeatherTube" width="360">
  </picture>
</h1>

A native YouTube app for the Mac. Your subscriptions, Watch Later and history in a real Mac window, with a proper player and no browser.

It's made for people with a YouTube account, and is at its best with YouTube Premium. To watch without an account, [FreeTube](https://freetubeapp.io) is a good choice.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.webp">
  <img src="docs/images/home-dark.webp" alt="The Latest page: a grid of new videos beside a sidebar of channels">
</picture>

<sub>Videos shown: Blender's open films, © Blender Foundation, CC BY. [Credits](docs/images/CREDITS.md)</sub>

## Features

### Browse

- **Latest** shows new videos from your subscriptions, newest first and grouped by day. Several uploads from one channel stack into one card.
- **Home**, **Watch Later**, **History**, playlists and channel pages are all here too.
- **No Shorts**, anywhere.
- Rest the pointer on a video for a silent preview. Click, and it carries on into the player.
- Four card sizes, light and dark mode, and ⌘Z to undo a dismissed video.

### Watch

- Up to 4K on Macs that decode AV1 in hardware, and 1080p on the rest. If you have YouTube Premium, you get its higher-quality 1080p.
- A **Floating Player** that stays over your other apps, and a mini player for browsing while you watch.
- Chapters, captions, comments, live streams, frame stepping, looping and audio only.
- Speeds from 0.25× to 4×, remembered per channel if you like.
- Skips sponsored segments with [SponsorBlock](https://sponsor.ajay.app). You choose what else to skip, or turn it off.
- An **Up Next** queue you can drag into order.
- Media keys, AirPods and Control Center work as they do in any Mac app.

### Get around

- **⌘K** jumps to any channel, video or command.
- Browse and play from the keyboard, with YouTube's own keys in the player. Press **?** to see them all.
- Drag a video out to share its link, or paste a YouTube link into search to play it.

<img src="docs/images/palette.webp" alt="The ⌘K window open over the grid, listing pages and commands with their keys">

### Private

- No analytics. Up Next, your history on this Mac and your settings stay on your Mac, with daily backups.
- You can stop the app adding what you watch to your YouTube history.

## Install

You need a Mac with Apple silicon, macOS 27 or later, and a YouTube account.

1. Download the zip from the [latest release](https://github.com/dan-v/feathertube/releases/latest), unzip it and move **FeatherTube** to Applications.
2. The app isn't notarized by Apple, so macOS blocks it at first. Run this once in Terminal after each download:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/FeatherTube.app"
   ```

3. Open it and sign in with Google.

You sign in on Google's own page, in a window that only opens Google and YouTube. FeatherTube doesn't read or keep your password. It keeps YouTube's sign-in in your Mac's Keychain, and after an update macOS may ask for your Mac's password to open it again: click **Always Allow**. [Security](SECURITY.md) has the details. Passkeys don't work in that window, so choose "Try another way" if Google offers one.

To build it yourself, see [Development](docs/DEVELOPMENT.md).

---

FeatherTube is an independent project, not affiliated with or endorsed by YouTube or Google. YouTube sometimes changes in ways that break playback until the app is updated.
