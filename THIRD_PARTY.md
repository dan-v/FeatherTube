# Other people's software in FeatherTube

FeatherTube's own code is under the [MIT licence](LICENSE). The built app also holds two programs it runs as they were published, each under its own licence. This repository doesn't contain them: `scripts/yt setup` downloads them. The versions in an app are in `Contents/Resources/versions.json`.

## yt-dlp

- In the app: `Contents/Resources/Resolver`
- Source: <https://github.com/yt-dlp/yt-dlp>, at the tag named in `versions.json`

yt-dlp is in the public domain under the [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE). Its published executable includes parts under other licences, among them mutagen (GPL 2.0 or later), so the executable as a whole is under the GPL 3.0 or later. Every part, with its licence in full and where its source is, is listed in `Contents/Resources/Resolver/_internal/THIRD_PARTY_LICENSES.txt`, and in [yt-dlp's repository](https://github.com/yt-dlp/yt-dlp/blob/master/THIRD_PARTY_LICENSES.txt). That includes the solver's two libraries, Meriyah (ISC) and Astring (MIT), which FeatherTube also runs itself.

The source of [mutagen](https://github.com/quodlibet/mutagen) is in its own repository. If you can't get the source of a part under the GPL or LGPL from these places, open an issue and you'll be given it.

## Deno

- In the app: `Contents/Resources/deno`
- Source: <https://github.com/denoland/deno>, at the tag named in `versions.json`

Deno includes V8 and other libraries under their own licences, which are with its source.

```
MIT License

Copyright 2018-2026 the Deno authors

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
