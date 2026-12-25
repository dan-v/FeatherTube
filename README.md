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
<br>
<br>

<table>
<tr>
<td width="50%" align="center" valign="top">
<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.webp">
  <img src="docs/images/home-dark.webp" alt="The Latest page: a grid of new videos beside a sidebar of channels">
</picture>
<br><br>
<b>Everything you follow</b><br>
Every new video from your subscriptions, newest first. No Shorts, anywhere.
<br><br>
</td>
<td width="50%" align="center" valign="top">
<img src="docs/images/floating.webp" alt="The Floating Player in the corner of the desktop, playing beside a TextEdit document">
<br><br>
<b>Floating Player</b><br>
Stays over your other apps, on every desktop. Drag it to any corner, or tuck it away.
<br><br>
</td>
</tr>
</table>

</div>

## Features

- **Up to 4K** on Macs that decode AV1 in hardware, 1080p on the rest, and Premium's sharper 1080p if you have it
- **Chapters, captions, comments and live streams**, speeds from 0.25× to 4×, and audio only
- **[SponsorBlock](https://sponsor.ajay.app)** skips sponsored segments, or whatever you choose
- **Silent previews** when you rest the pointer on a video, and an **Up Next** queue you can drag into order
- **⌘K** for any channel, video or command, plus YouTube's own keys, media keys and AirPods
- **No analytics**, and you can keep what you watch out of your YouTube history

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

<sub>[MIT licence](LICENSE). The download also contains yt-dlp and Deno, under [their own](THIRD_PARTY.md). The channels and videos pictured are made up, from [public domain photos](docs/images/CREDITS.md).</sub>
