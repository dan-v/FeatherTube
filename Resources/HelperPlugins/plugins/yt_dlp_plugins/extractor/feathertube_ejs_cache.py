# Keeps yt-dlp's preprocessed YouTube player between runs, so each resolve skips re-parsing it.
# Upstream ships this cache disabled; FeatherTube keys its cache folder by yt-dlp version, so an
# upgrade never reuses entries from another solver. Measured: median resolve 2.30 s -> 1.84 s.
import os

from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP

EJSBaseJCP._ENABLE_PREPROCESSED_PLAYER_CACHE = True


# Development only. Emit fixed phase names and durations, never request URLs.
def _enable_request_timing():
    import sys
    from time import monotonic, process_time
    from urllib.parse import urlsplit

    from yt_dlp import YoutubeDL

    open_request = YoutubeDL.urlopen
    extract_info = YoutubeDL.extract_info

    def timed_extract(self, *args, **kwargs):
        if getattr(self, '_feathertube_timing_extraction', False):
            return extract_info(self, *args, **kwargs)
        self._feathertube_timing_extraction = True
        began = monotonic()
        cpu = process_time()
        try:
            return extract_info(self, *args, **kwargs)
        finally:
            self._feathertube_timing_extraction = False
            print(f'YT_LITE_PHASE extraction_wall {monotonic() - began:.6f}', file=sys.stderr)
            print(f'YT_LITE_PHASE extraction_cpu {process_time() - cpu:.6f}', file=sys.stderr)

    YoutubeDL.extract_info = timed_extract

    from yt_dlp.extractor.youtube.jsc._builtin.deno import DenoJCP
    run_deno = DenoJCP._run_deno

    def timed_deno(self, *args, **kwargs):
        began = monotonic()
        try:
            return run_deno(self, *args, **kwargs)
        finally:
            print(f'YT_LITE_PHASE js_solve {monotonic() - began:.6f}', file=sys.stderr)

    DenoJCP._run_deno = timed_deno

    def timed_open(self, request):
        url = urlsplit(request if isinstance(request, str) else request.url)
        if url.path.startswith('/youtubei/v1/player'):
            phase = 'player_api'
        elif url.path.startswith('/s/player/'):
            phase = 'player_script'
        elif url.path == '/watch':
            phase = 'watch_page'
        else:
            phase = 'other'
        began = monotonic()
        try:
            response = open_request(self, request)
        finally:
            print(f'YT_LITE_REQUEST {phase} {monotonic() - began:.6f}', file=sys.stderr)

        read_response = response.read

        def timed_read(*args, **kwargs):
            began = monotonic()
            try:
                return read_response(*args, **kwargs)
            finally:
                print(f'YT_LITE_BODY {phase} {monotonic() - began:.6f}', file=sys.stderr)

        response.read = timed_read
        return response

    YoutubeDL.urlopen = timed_open

if os.environ.get('FEATHERTUBE_TRACE_REQUESTS') == '1':
    _enable_request_timing()
