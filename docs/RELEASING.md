# CI and releases

Work lands on `main` by pull request. CI (`.github/workflows/ci.yml`) runs `scripts/lint` on each one, and when the code changed it also builds, tests, checks for compiler warnings and checks the release binary on a macOS 27 runner. Real playback and the benchmarks time a real Mac, so run `scripts/yt check` before merging.

`scripts/lint` takes seconds and needs no build. `scripts/lint --fix` puts right what it can.

To release, open **Actions ▸ Release ▸ Run workflow** on GitHub and give a version, or leave it empty for the next one. Untick **Publish** for a test build: the zip is at the bottom of the finished run for 14 days. The app is published under Releases with notes on what was merged. It isn't notarized; each release says how to open it.
