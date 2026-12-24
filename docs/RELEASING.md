# CI and releases

Work lands on `main` by pull request. CI (`.github/workflows/ci.yml`) runs `scripts/lint` on each one, and when the code changed it also builds, tests, checks for compiler warnings and checks the release binary on a macOS 27 runner. Real playback and the benchmarks time a real Mac, so run `scripts/yt check` before merging.

`scripts/lint` takes seconds and needs no build. `scripts/lint --fix` puts right what it can.

To release, open **Actions ▸ Release ▸ Run workflow** on GitHub and give a version, or leave it empty for the next one. Untick **Publish** for a test build: the zip is at the bottom of the finished run for 14 days. The app is published under Releases with notes on what was merged. It isn't notarized; each release says how to open it.

A release takes the newest yt-dlp and Deno. Setup, and then the build of the app, start them the way the app does, with its plugins and the solver, and stop if a part is missing or doesn't work. That needs no network. Whether the solver reads the player YouTube serves today is a separate check: `scripts/yt bench resolve --check-solver`.
