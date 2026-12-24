# A warm resolver: started with FEATHERTUBE_SERVE=1 and the single URL `feathertube:serve`, yt-dlp reads
# one JSON request per line on stdin ({"id", "args"}) and answers each with one JSON line on stdout
# ({"id", "status", "out", "err"}). Interpreter start-up, imports, TLS connections and the decoded player stay
# warm between clicks; each request still runs yt-dlp's own option parser and extraction, unchanged.
# The app stops this process when it idles, the session changes, or it misbehaves; nothing here persists.
import os

if os.environ.get('FEATHERTUBE_SERVE') == '1':
    import io
    import json
    import sys
    import threading
    from collections import OrderedDict

    from yt_dlp import YoutubeDL, parse_options
    from yt_dlp.utils import Namespace

    _SENTINEL = 'feathertube:serve'
    _original_download = YoutubeDL.download
    _write_lock = threading.Lock()
    _pool_lock = threading.Lock()
    # Idle instances by option signature. One extraction per instance at a time; a busy key gets another.
    _idle = OrderedDict()
    _shared = {}

    def _reply(message):
        line = json.dumps(message, ensure_ascii=False) + '\n'
        with _write_lock:
            _real_stdout.write(line)
            _real_stdout.flush()

    def _acquire(key, ydl_opts):
        with _pool_lock:
            bucket = _idle.get(key)
            if bucket:
                _idle.move_to_end(key)
                return bucket.pop()
        ydl = YoutubeDL(ydl_opts)
        # One cookie jar for every instance: a cookie YouTube rotates on one request is the one the next sends.
        jar_key = ydl_opts.get('cookiefile')
        with _pool_lock:
            jar = _shared.get(jar_key)
            if jar is None:
                _shared[jar_key] = ydl.cookiejar
            else:
                ydl.__dict__['cookiejar'] = jar
        return ydl

    def _release(key, ydl):
        with _pool_lock:
            _idle.setdefault(key, []).append(ydl)
            _idle.move_to_end(key)
            while sum(len(b) for b in _idle.values()) > 6:
                _, bucket = _idle.popitem(last=False)
                for old in bucket:
                    try:
                        # close() would save the shared jar straight to the file, beside the atomic saves below.
                        old.params['cookiefile'] = None
                        old.close()
                    except Exception:
                        pass

    _save_lock = threading.Lock()

    def _save_cookies(ydl):
        # The jar is shared, so any instance can save it; one at a time and by rename, so the app never reads half a file.
        path = ydl.params.get('cookiefile')
        if not path:
            return
        with _save_lock:
            partial = f'{path}.{threading.get_ident()}.partial'
            try:
                os.close(os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600))
                ydl.cookiejar.save(filename=partial)
                os.chmod(partial, 0o600)
                os.replace(partial, path)
            except Exception:
                # Another request can change the shared jar mid-save. Its own save follows; this one's result stands.
                pass
            finally:
                if os.path.exists(partial):
                    os.remove(partial)

    def _handle(request):
        rid = request.get('id')
        out, err = io.StringIO(), io.StringIO()
        status = 1
        try:
            args = request['args']
            _, _, urls, ydl_opts = parse_options(args)
            key = json.dumps([a for a in args if a not in urls])
            ydl = _acquire(key, ydl_opts)
            try:
                ydl._out_files = Namespace(out=out, error=err, screen=err, console=None)
                ydl._download_retcode = 0
                status = _original_download(ydl, urls) or 0
                _save_cookies(ydl)
            finally:
                _release(key, ydl)
        except SystemExit as error:
            status = error.code if isinstance(error.code, int) else 2
        except BaseException as error:
            err.write(f'ERROR: {error}\n')
            status = 1
        _reply({'id': rid, 'status': status, 'out': out.getvalue(), 'err': err.getvalue()})

    def _serve(self, url_list):
        if list(url_list) != [_SENTINEL]:
            return _original_download(self, url_list)
        _reply({'id': None, 'ready': True})
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                request = json.loads(line)
            except ValueError:
                continue
            threading.Thread(target=_handle, args=(request,), daemon=True).start()
        # stdin closed: the app is gone or wants this process to end.
        os._exit(0)

    # Challenge solving: yt-dlp starts Deno for every resolve (about 190 ms). Here one Deno per runtime and
    # option set stays up, loading the solver once; any trouble falls back to yt-dlp's own one-shot run.
    import subprocess
    import time

    from yt_dlp.extractor.youtube.jsc._builtin.deno import DenoJCP

    _WORKER_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'feathertube_jsc_worker.js')
    # How yt-dlp's script ends: `jsc.default(` since EJS 0.9 (2026.12.06), `jsc(` before.
    _MARKERS = ('console.log(JSON.stringify(jsc.default(', 'console.log(JSON.stringify(jsc(')
    _original_run_deno = DenoJCP._run_deno
    _workers = {}
    _workers_lock = threading.Lock()
    _TRACE = os.environ.get('FEATHERTUBE_TRACE_REQUESTS') == '1'

    class _Worker:
        def __init__(self, command, env):
            self.lock = threading.Lock()
            self.prefix = None
            self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                            stderr=subprocess.DEVNULL, env=env, text=True, encoding='utf-8', bufsize=1)

        def solve(self, prefix, data):
            with self.lock:
                message = '{"data":' + data
                if prefix != self.prefix:
                    message += ',"prefix":' + json.dumps(prefix)
                timer = threading.Timer(20, self.process.kill)
                timer.start()
                try:
                    self.process.stdin.write(message + '}\n')
                    self.process.stdin.flush()
                    line = self.process.stdout.readline()
                finally:
                    timer.cancel()
                if not line:
                    raise OSError('solver worker stopped')
                answer = json.loads(line)
                if not answer.get('ok'):
                    self.prefix = None
                    raise OSError(answer.get('error') or 'solver worker failed')
                self.prefix = prefix
                return json.dumps(answer['output'])

    def _worker_run_deno(self, stdin, options):
        start, marker = max((stdin.rfind(marker), marker) for marker in _MARKERS)
        end = stdin.rfind(')));')
        if start < 0 or end < start or not os.path.isfile(_WORKER_SCRIPT):
            return _original_run_deno(self, stdin, options)
        prefix, data = stdin[:start], stdin[start + len(marker):end]
        command = [self.runtime_info.path, 'run', *options, _WORKER_SCRIPT]
        key = tuple(command)
        with _workers_lock:
            worker = _workers.get(key)
            if worker is None or worker.process.poll() is not None:
                try:
                    worker = _workers[key] = _Worker(command, self._get_env_options())
                except OSError:
                    return _original_run_deno(self, stdin, options)
        began = time.monotonic()
        try:
            answer = worker.solve(prefix, data)
            if _TRACE:
                print(f'YT_LITE_PHASE js_solve {time.monotonic() - began:.6f}', file=sys.stderr)
            return answer
        except (OSError, ValueError):
            with _workers_lock:
                if _workers.get(key) is worker:
                    del _workers[key]
            try:
                worker.process.kill()
            except OSError:
                pass
            return _original_run_deno(self, stdin, options)

    DenoJCP._run_deno = _worker_run_deno

    _real_stdout = sys.stdout
    YoutubeDL.download = _serve
