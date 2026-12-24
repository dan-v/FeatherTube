<div align="center">

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-dark.svg">
    <img src="docs/images/logo-light.svg" alt="FeatherTube" width="380">
  </picture>
</h1>

**YouTube as a real Mac app.**<br>
Your subscriptions, Watch Later and history, with a proper player and no browser.

[**Download**](https://github.com/dan-v/feathertube/releases/latest) · [Install](#install) · [Build it yourself](docs/DEVELOPMENT.md)

<br>

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/watch-light.webp">
  <img src="docs/images/watch-dark.webp" alt="A video playing in FeatherTube, with its chapters on the timeline and more to watch beside its description">
</picture>

</div>

## Keep watching while you do something else

The **Floating Player** stays over your other apps, on every desktop. Drag it to any corner, resize it, or tuck it away at the edge of the screen.

<img src="docs/images/floating.webp" alt="The Floating Player in the corner of the desktop, playing beside a TextEdit document">

## Everything you follow, in one place

**Latest** has every new video from your subscriptions, newest first. Rest the pointer on one for a silent preview, then click and it carries on into the player. There are no Shorts, anywhere.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.webp">
  <img src="docs/images/home-dark.webp" alt="The Latest page: a grid of new videos grouped by day, beside a sidebar of channels">
</picture>

## And the rest

- **Sharp video:** up to 4K on Macs that decode AV1 in hardware, 1080p on the rest, and the higher-quality 1080p if you have YouTube Premium.
- **A full player:** chapters, captions, comments, live streams, frame stepping, looping, audio only, and speeds from 0.25× to 4×.
- **Fewer interruptions:** skips sponsored segments with [SponsorBlock](https://sponsor.ajay.app). You choose what else to skip, or turn it off.
- **Up Next:** a queue you can drag into order.
- **⌘K** jumps to any channel, video or command, and YouTube's own keys work in the player.
- **At home on the Mac:** media keys, AirPods, Control Center, light and dark mode.
- **Private:** no analytics. You can also keep what you watch out of your YouTube history.

## Install

You need a Mac with Apple silicon, macOS 27 or later, and a YouTube account. Premium isn't required, but FeatherTube is at its best with it. To watch without an account, try [FreeTube](https://freetubeapp.io).

1. Download the zip from the [latest release](https://github.com/dan-v/feathertube/releases/latest), unzip it and move **FeatherTube** to Applications.
2. The app isn't notarized by Apple, so macOS blocks it at first. Run this once in Terminal after each download:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/FeatherTube.app"
   ```

3. Open it and sign in with Google.

You sign in on Google's own page, in a window that only opens Google and YouTube. FeatherTube doesn't read or keep your password. It keeps YouTube's sign-in in your Mac's Keychain, and after an update macOS may ask for your Mac's password to open it again: click **Always Allow**. [Security](SECURITY.md) has the details. Passkeys don't work in that window, so choose "Try another way" if Google offers one.

---

<sub>FeatherTube is an independent project, not affiliated with or endorsed by YouTube or Google. YouTube sometimes changes in ways that break playback until the app is updated. The channels and videos in the pictures are made up, from photos in the public domain. [Credits](docs/images/CREDITS.md)</sub>
