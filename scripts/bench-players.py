#!/usr/bin/env python3
"""The same YouTube videos in this app and in other players, measured the same way from outside.

  scripts/yt bench players                       every player found on this Mac, 2 short rounds in shuffled order: about two minutes a player and round
  scripts/yt bench players --long                4 rounds with over two minutes of playback each, which the Mac's own power reading
                                                 needs: about two hours
  scripts/yt bench players --only lite,brave     some of them (lite, brave, chrome, chrome-h264, firefox, safari, freetube)
  scripts/yt bench players --rounds N --play S   rounds, and seconds of playback measured in each
  scripts/yt bench players --freetube PATH       FreeTube.app, wherever it is; it's never installed
  scripts/yt bench players --trial               doesn't wait for a quiet Mac, to try the script itself

What each round does with each player, signed out, in a new profile that has been opened on YouTube once and closed again, so
nobody is measured doing its first-run chores or with empty caches:
  cold    start the player and open a video: seconds from the launch to the video's first picture
  warm    open another video by its address while it runs: seconds from asking to its first picture
  click   (youtube.com) click that video in a page already loaded, which spares the browser a page load
  play    1080p for a while: CPU, energy and memory of all its processes, the whole Mac's power, dropped frames
  before  the Mac without a player, just before each one: its power and CPU then are what the player's are read against
  paused  the same, paused
The first picture is the first frame of the video itself, not an advertisement or a thumbnail: requestVideoFrameCallback in a
browser, AVPlayerLayer.isReadyForDisplay in the app. Memory is the footprint Activity Monitor shows. A player's processes are the
ones macOS holds it responsible for, helpers and video decoder included. The Mac's own power comes from its battery controller
and covers what no process is charged for: the screen, the GPU, the window server.

It takes over the screen: each player's window has to be in front for its frames to be drawn. Leave the Mac alone, plugged in, with
nothing else busy; it says so in the results if that wasn't so. Results: .build/players/results.json, every sample included.
"""
import argparse, base64, ctypes, json, os, pathlib, plistlib, random, re, shutil, signal, socket, statistics, struct, subprocess, sys, tempfile, time, urllib.error, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / ".build/players"
# Creative Commons films from Blender's channel, without advertisements: 60 and 24 frames a second.
VIDEOS = ["aqz-KE-bpKQ", "R6MlUcmOul8", "eRsGyueVLvQ", "WhWc3b3KhnY", "mN0zPOpADL4", "_cMxraX_5RE"]
HEIGHT = 1080
SIZE = (1440, 900)


def address(video):
    return f"https://www.youtube.com/watch?v={video}"


def wait_for(check, seconds, what, step=0.02):
    deadline = time.time() + seconds
    while time.time() < deadline:
        value = check()
        if value:
            return value
        time.sleep(step)
    raise Failed(f"no {what} within {seconds} s")


class Failed(Exception):
    pass


# MARK: what macOS says about processes

system = ctypes.CDLL(None)
FIELDS = ("user system idle_wakeups interrupt_wakeups pageins wired resident footprint started exited child_user child_system child_idle "
          "child_interrupt child_pageins child_elapsed disk_read disk_written qos_default qos_maintenance qos_background qos_utility "
          "qos_legacy qos_initiated qos_interactive billed_system serviced_system logical_writes footprint_max instructions cycles "
          "billed_energy serviced_energy footprint_interval runnable flags user_p system_p instructions_p cycles_p energy energy_p").split()


class Usage(ctypes.Structure):   # rusage_info_v6, sys/resource.h
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in FIELDS] + [("rest", ctypes.c_uint64 * 32)]


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


timebase = Timebase()
system.mach_timebase_info(ctypes.byref(timebase))


def usage(pid):
    value = Usage()
    return value if system.proc_pid_rusage(pid, 6, ctypes.byref(value)) == 0 else None


def family(main):
    pids = [int(pid) for pid in subprocess.run(["ps", "-axo", "pid="], capture_output=True, text=True).stdout.split()]
    return [pid for pid in pids if pid == main or system.responsibility_get_pid_responsible_for_pid(pid) == main]


def mac_power():
    """The battery controller's running sum of milliwatts and how many times it has added to it, or None on a Mac without one."""
    raw = subprocess.run(["ioreg", "-rn", "AppleSmartBattery", "-a"], capture_output=True).stdout
    try:
        told = plistlib.loads(raw)[0]["PowerTelemetryData"]
        return told["AccumulatedSystemLoad"], told["SystemLoadAccumulatorCount"]
    except (IndexError, KeyError, ValueError):
        return None


class PowerSensor:
    """The whole Mac's power in watts from its own sensor (SMC key PSTR, about once a second), or None."""
    def __init__(self):
        kit = ctypes.CDLL("/System/Library/Frameworks/IOKit.framework/IOKit")
        kit.IOServiceMatching.restype = ctypes.c_void_p
        kit.IOServiceGetMatchingService.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
        self.call = kit.IOConnectCallStructMethod
        self.call.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t)]
        self.link = ctypes.c_uint32()
        service = kit.IOServiceGetMatchingService(0, kit.IOServiceMatching(b"AppleSMC"))
        self.works = kit.IOServiceOpen(service, ctypes.c_uint32.in_dll(system, "mach_task_self_").value, 0, ctypes.byref(self.link)) == 0

    def watts(self):
        if not self.works:
            return None
        ask, answer, size = bytearray(80), (ctypes.c_uint8 * 80)(), ctypes.c_size_t(80)
        struct.pack_into("<I", ask, 0, int.from_bytes(b"PSTR", "big"))
        struct.pack_into("<I", ask, 28, 4)
        ask[42] = 5   # read a key
        failed = self.call(self.link, 2, bytes(ask), 80, answer, ctypes.byref(size))
        return None if failed or answer[40] else struct.unpack_from("<f", bytes(answer), 48)[0]


sensor = PowerSensor()


def busy_seconds():
    """Processor time the whole Mac has spent working, in core-seconds since it started."""
    ticks, count = (ctypes.c_uint32 * 4)(), ctypes.c_uint32(4)   # user, system, idle, nice, in hundredths
    system.host_statistics(host, 3, ticks, ctypes.byref(count))
    return (ticks[0] + ticks[1] + ticks[3]) / 100


system.mach_host_self.restype = ctypes.c_uint32
host = system.mach_host_self()
QUIET = 120   # the desktop at rest takes 70 to 100; per cent of one core that may be busy, of all the Mac's, before a start is timed


TRIAL = False   # --trial: doesn't wait for a quiet Mac


def quiet_moment(limit=300):
    """Waits for whatever else is working on this Mac to pause: a build beside it would slow any player's start."""
    if TRIAL:
        return
    waited = time.time()
    while time.time() - waited < limit:
        before = busy_seconds()
        time.sleep(3)
        if (busy_seconds() - before) / 3 * 100 < QUIET:
            return
    print("  something else kept the Mac busy for five minutes; going on (see elsewhere_pct)", flush=True)


def measure(main, seconds):
    """CPU, energy and memory of `main` and everything it's responsible for, and the Mac's power, over `seconds`."""
    last, cpu, energy, footprints, power, watts, began = {}, 0, 0, [], [mac_power()], [], time.time()
    busy = busy_seconds()
    while True:
        total = 0
        for pid in family(main):
            now = usage(pid)
            if not now:
                continue
            total += now.footprint
            before = last.get(pid)
            if before:
                cpu += now.user + now.system - before.user - before.system
                energy += now.energy - before.energy
            last[pid] = now
        footprints.append(total)
        if (now_w := sensor.watts()) is not None:
            watts.append(now_w)
        if (told := mac_power()) != power[-1]:
            power.append(told)
        if time.time() - began >= seconds:
            break
        time.sleep(1)
    elapsed = time.time() - began
    result = {"cpu_pct": cpu * timebase.numer / timebase.denom / 1e9 / elapsed * 100, "cpu_w": energy / 1e9 / elapsed,
              "memory_mb": statistics.median(footprints) / 2 ** 20, "processes": len(last)}
    # What everything else used meanwhile, the window server included: far above the other samples, something else was working.
    if watts:
        result["sensor_w"] = statistics.mean(watts)
    result["elsewhere_pct"] = (busy_seconds() - busy) / elapsed * 100 - result["cpu_pct"]
    # The controller adds to its sums about once a minute, so only what lies between two of its additions is this player's alone.
    if len(power) > 2 and power[-1][1] > power[1][1]:
        result["mac_w"] = (power[-1][0] - power[1][0]) / (power[-1][1] - power[1][1]) / 1000
    return result


# MARK: players

class Socket:
    """As much of a WebSocket client as a browser's debugging port needs."""
    def __init__(self, url):
        host, port, path = re.match(r"ws://([^:/]+):(\d+)(/.*)", url).groups()
        self.link = socket.create_connection((host, int(port)), timeout=60)
        key = base64.b64encode(os.urandom(16)).decode()
        self.link.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
                          "Sec-WebSocket-Version: 13\r\n\r\n".encode())
        self.stream, self.count = self.link.makefile("rb"), 0
        if b"101" not in self.stream.readline():
            raise Failed("the debugging port refused")
        while self.stream.readline() != b"\r\n":
            pass

    def call(self, method, **params):
        self.count += 1
        text, mask = json.dumps({"id": self.count, "method": method, "params": params}).encode(), os.urandom(4)
        size = len(text)
        head = bytes([0x81]) + (bytes([0x80 | size]) if size < 126 else bytes([0x80 | 126]) + struct.pack(">H", size) if size < 65536
                                else bytes([0x80 | 127]) + struct.pack(">Q", size))
        self.link.sendall(head + mask + bytes(byte ^ mask[index % 4] for index, byte in enumerate(text)))
        while True:
            answer = json.loads(self.read())
            if answer.get("id") == self.count:
                if "error" in answer:
                    raise Failed(f"{method}: {answer['error']}")
                return answer["result"]

    def read(self):
        whole = b""
        while True:
            first, size = self.stream.read(2)
            size &= 0x7F
            size = struct.unpack(">H", self.stream.read(2))[0] if size == 126 else struct.unpack(">Q", self.stream.read(8))[0] if size == 127 else size
            data = self.stream.read(size)
            if first & 0x0F in (0, 1, 2):
                whole += data
                if first & 0x80:
                    return whole


# In every page before its own scripts: when a picture of the video itself is first on screen, by video, in seconds since 1970.
# And the quality YouTube remembers a person chose in its menu: asked for only once a video plays, it doesn't always listen.
WATCH = """(() => { if (window !== top || window.__seen) return; const seen = window.__seen = {};
  try { const now = Date.now(); localStorage.setItem('yt-player-quality', JSON.stringify({ data: JSON.stringify({ quality: 1080, previousQuality: 1080 }),
        creation: now, expiration: now + 1e10 })) } catch {}
  const playing = () => new URLSearchParams(location.search).get('v') || (location.href.match(/watch\\/([\\w-]{11})/) || [])[1];
  const follow = video => { const frame = (now, about) => { const id = playing();
      if (id && !seen[id] && !document.querySelector('.ad-showing') && about.width) seen[id] = { at: (performance.timeOrigin + now) / 1000, height: about.height };
      video.requestVideoFrameCallback(frame) }; video.requestVideoFrameCallback(frame) };
  const known = new WeakSet();
  const look = () => { for (const video of document.querySelectorAll('video')) if (!known.has(video)) { known.add(video); follow(video) } };
  new MutationObserver(look).observe(document, { childList: true, subtree: true }); })()"""
VIDEO = "[...document.querySelectorAll('video')].sort((a, b) => b.videoWidth - a.videoWidth)[0]"
STATS = f"""(() => {{ const v = {VIDEO}; if (!v) return null; const q = v.getVideoPlaybackQuality(), box = v.getBoundingClientRect(),
  p = document.getElementById('movie_player'), nerd = p && p.getStatsForNerds ? p.getStatsForNerds() : {{}};
  return {{ dropped: q.droppedVideoFrames, frames: q.totalVideoFrames, width: v.videoWidth, height: v.videoHeight, t: v.currentTime, paused: v.paused,
            shown: Math.round(box.width) + 'x' + Math.round(box.height), codecs: nerd.codecs || '', quality: p && p.getPlaybackQuality ? p.getPlaybackQuality() : '' }} }})()"""


class Browser:
    clicks = True

    def __init__(self, name, app):
        self.name, self.app = name, pathlib.Path(app)

    def prepare(self):
        self.profile = pathlib.Path(tempfile.mkdtemp(prefix=f"{self.name}-", dir=OUT))

    def size_mb(self):
        return folder_mb(self.app)

    def version(self):
        return plistlib.loads((self.app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]

    def launch(self):
        self.port = free_port()
        began = time.time()
        subprocess.run(["open", "-n", "-a", str(self.app), "--args", *self.arguments()], check=True)
        self.connect()
        return began

    def arguments(self):
        return [f"--user-data-dir={self.profile}", f"--remote-debugging-port={self.port}", "--no-first-run", "--no-default-browser-check",
                "--mute-audio", "--autoplay-policy=no-user-gesture-required", f"--window-size={SIZE[0]},{SIZE[1]}", "--window-position=20,40", "about:blank"]

    def target(self):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{self.port}/json", timeout=1) as answer:
                return next((page["webSocketDebuggerUrl"] for page in json.load(answer) if page["type"] == "page"), None)
        except OSError:
            return None

    def connect(self):
        self.page = Socket(wait_for(self.target, 30, "debugging port", step=0.01))
        self.page.call("Page.enable")
        self.page.call("Page.addScriptToEvaluateOnNewDocument", source=WATCH)
        self.main = wait_for(lambda: process(str(self.profile)), 5, "browser process")

    def evaluate(self, script):
        answer = self.page.call("Runtime.evaluate", expression=script, returnByValue=True, awaitPromise=True)
        return answer["result"].get("value")

    def navigate(self, url):
        self.page.call("Page.navigate", url=url)

    def first_picture(self, video, asked):
        seen = wait_for(lambda: self.evaluate(f"(window.__seen || {{}})['{video}']"), 45, "first picture", step=0.05)
        return seen["at"] - asked

    def open(self, video):
        asked = time.time()
        self.navigate(address(video))
        return self.first_picture(video, asked)

    def click(self, video):
        """In a page of search results that has long settled."""
        self.navigate(f"https://www.youtube.com/results?search_query=%22{video}%22")
        find = f"""(() => {{ const link = [...document.querySelectorAll('a[href*="{video}"]')].find(a => a.getBoundingClientRect().height > 40);
            if (!link) return null; link.scrollIntoView({{ block: 'center' }}); const box = link.getBoundingClientRect(); return [box.x + box.width / 2, box.y + box.height / 2] }})()"""
        wait_for(lambda: self.evaluate(find), 30, "search result", step=0.2)
        time.sleep(5)
        x, y = self.evaluate(find)
        asked = time.time()
        for kind in ("mousePressed", "mouseReleased"):
            self.page.call("Input.dispatchMouseEvent", type=kind, x=x, y=y, button="left", clickCount=1)
        return self.first_picture(video, asked)

    def settle(self):
        """1080p, whatever the network would have made of it."""
        self.evaluate(f"document.getElementById('movie_player')?.setPlaybackQualityRange?.('hd{HEIGHT}', 'hd{HEIGHT}')")

    def stats(self):
        return self.evaluate(STATS) or {}

    def pause(self):
        self.evaluate(f"{VIDEO}.pause()")

    def quit(self):
        end(self.main)

    def forget(self):
        shutil.rmtree(self.profile, ignore_errors=True)


# YouTube sends a browser AV1 or VP9 unless it says it can't play them. FeatherTube plays H.264 at 1080p on this Mac's chip.
ONLY_H264 = """(() => { const other = type => /av01|vp0?9|vp8/i.test(type || '');
  for (const kind of [window.MediaSource, window.ManagedMediaSource]) if (kind) { const asked = kind.isTypeSupported.bind(kind); kind.isTypeSupported = type => !other(type) && asked(type) }
  const can = HTMLMediaElement.prototype.canPlayType; HTMLMediaElement.prototype.canPlayType = function (type) { return other(type) ? '' : can.call(this, type) };
  const info = navigator.mediaCapabilities && navigator.mediaCapabilities.decodingInfo.bind(navigator.mediaCapabilities);
  if (info) navigator.mediaCapabilities.decodingInfo = async about => other(about.video && about.video.contentType) ? { supported: false, smooth: false, powerEfficient: false } : info(about) })();"""


class BrowserH264(Browser):
    """The same browser given the codec FeatherTube plays, to tell the codec's part of a difference from the app's."""
    def connect(self):
        super().connect()
        self.page.call("Page.addScriptToEvaluateOnNewDocument", source=ONLY_H264)


class Safari:
    """In the clean, private window of `safaridriver`: none of the person's history, sign-ins or extensions.
    Needs Settings > Developer > Allow remote automation. WebDriver can't put a script ahead of a page, so it goes in right after."""
    name, clicks, app = "safari", False, pathlib.Path("/Applications/Safari.app")

    def prepare(self):
        pass

    def size_mb(self):
        return 0   # part of macOS

    def version(self):
        return plistlib.loads((self.app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]

    def ask(self, method, path, body=None):
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", method=method, headers={"Content-Type": "application/json"},
                                         data=json.dumps(body).encode() if body is not None else None)
        try:
            with urllib.request.urlopen(request, timeout=60) as answer:
                return json.load(answer)["value"]
        except urllib.error.HTTPError as failed:
            raise Failed(json.load(failed)["value"]["message"])

    def launch(self):
        if subprocess.run(["pgrep", "-x", "Safari"], capture_output=True).stdout:
            raise Failed("Safari is open; it's the person's, so it's left alone")
        self.port = free_port()
        self.driver = subprocess.Popen(["safaridriver", "-p", str(self.port)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        def up():
            try:
                return self.ask("GET", "/status")
            except OSError:
                return None
        wait_for(up, 10, "safaridriver")
        began = time.time()
        self.id = self.ask("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "safari", "pageLoadStrategy": "none"}}})["sessionId"]
        self.main = wait_for(lambda: next(iter(int(p) for p in subprocess.run(["pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split()), None), 5, "Safari")
        self.ask("POST", f"/session/{self.id}/window/rect", {"x": 20, "y": 40, "width": SIZE[0], "height": SIZE[1]})
        return began

    def evaluate(self, script):
        return self.ask("POST", f"/session/{self.id}/execute/sync", {"script": f"return {script}", "args": []})

    def open(self, video):
        asked = time.time()
        self.ask("POST", f"/session/{self.id}/url", {"url": address(video)})

        def seen():
            return self.evaluate(f"(location.href.includes('{video}') && ({WATCH}, window.__seen || {{}})['{video}'])")
        return wait_for(seen, 45, "first picture")["at"] - asked

    def settle(self):
        self.evaluate(f"document.getElementById('movie_player')?.setPlaybackQualityRange?.('hd{HEIGHT}', 'hd{HEIGHT}')")
        self.evaluate(f"{VIDEO}.muted = true")

    def stats(self):
        return self.evaluate(STATS) or {}

    def pause(self):
        self.evaluate(f"{VIDEO}.pause()")

    def quit(self):
        if hasattr(self, "id"):
            try:
                self.ask("DELETE", f"/session/{self.id}")
            except (Failed, OSError):
                pass
        if getattr(self, "main", None):
            end(self.main)
        self.driver.terminate()

    def forget(self):
        pass


class Firefox(Browser):
    """The same over WebDriver BiDi, the protocol Firefox speaks."""
    def arguments(self):
        # A new profile's own welcome pages and default-browser question would cover the video.
        (self.profile / "user.js").write_text("".join(f"user_pref({json.dumps(name)}, {json.dumps(value)});\n" for name, value in {
            "media.autoplay.default": 0, "media.volume_scale": "0.0", "browser.shell.checkDefaultBrowser": False, "browser.aboutwelcome.enabled": False,
            "datareporting.policy.dataSubmissionEnabled": False, "browser.startup.homepage_override.mstone": "ignore"}.items()))
        return ["-profile", str(self.profile), f"--remote-debugging-port={self.port}", "-width", str(SIZE[0]), "-height", str(SIZE[1]), "about:blank"]

    def connect(self):
        def attempt():
            try:
                return Socket(f"ws://127.0.0.1:{self.port}/session")
            except (OSError, Failed):
                return None
        self.page = wait_for(attempt, 30, "debugging port", step=0.01)
        self.page.call("session.new", capabilities={})
        self.tab = wait_for(lambda: self.page.call("browsingContext.getTree")["contexts"], 10, "tab")[0]["context"]
        self.page.call("script.addPreloadScript", functionDeclaration=f"() => {{ {WATCH} }}")
        self.main = wait_for(lambda: process(str(self.profile)), 5, "browser process")

    def evaluate(self, script):
        answer = self.page.call("script.evaluate", expression=f"JSON.stringify({script})", target={"context": self.tab}, awaitPromise=True)
        value = answer.get("result", {}).get("value")
        return json.loads(value) if isinstance(value, str) else None

    def navigate(self, url):
        self.page.call("browsingContext.navigate", context=self.tab, url=url, wait="none")

    def click(self, video):
        raise Failed("not measured in Firefox")

    clicks = False


class FreeTube(Browser):
    """An Electron app, so a Chromium inside; its pages are its own."""
    clicks = False

    def arguments(self):
        # Its own default is 720p, and it can only be chosen in its settings.
        (self.profile / "settings.db").write_text(json.dumps({"_id": "defaultQuality", "value": str(HEIGHT)}) + "\n")
        return super().arguments()

    def navigate(self, url):
        self.evaluate(f"location.hash = '#/watch/{url[-11:]}'")

    def connect(self):
        super().connect()
        self.evaluate(WATCH)   # its one page loaded before this could be put ahead of it
        wait_for(lambda: self.evaluate("!!document.querySelector('.app')"), 20, "FreeTube's page")

    def settle(self):
        pass   # in its settings already


class Lite:
    name, clicks = "lite", False
    app = ROOT / ".build/FeatherTube Dev.app"

    def prepare(self):
        self.home = pathlib.Path(tempfile.mkdtemp(prefix="lite-", dir=OUT))
        # 40 channels and 300 videos with real pictures behind the player, as a person would have: an empty window would be lighter.
        subprocess.run([sys.executable, str(ROOT / "scripts/made-up-home.py"), str(self.home)], check=True, stdout=subprocess.DEVNULL)

    def size_mb(self):
        return folder_mb(self.app)

    def version(self):
        return subprocess.run(["git", "-C", str(ROOT), "describe", "--always", "--dirty"], capture_output=True, text=True).stdout.strip()

    def launch(self):
        self.pipe, self.replies = self.home / "fifo", self.home / "fifo.out"
        self.replies.unlink(missing_ok=True)
        began = time.time()
        subprocess.run(["open", "-n", "-a", str(self.app), "--args", f"--dev-fifo={self.pipe}", f"--dev-home={self.home}",
                        f"--layout-size={SIZE[0]}x{SIZE[1]}", "--muted", "--sample-account"], check=True)   # else its window is the sign-in
        self.command("state", 30)
        self.main = wait_for(lambda: process(str(self.home)), 5, "app process")
        return began

    def command(self, line, seconds=10, answer=" => "):
        before = self.replies.read_text().count("\n") if self.replies.exists() else 0

        def write():
            try:
                pipe = os.open(self.pipe, os.O_WRONLY | os.O_NONBLOCK)
            except OSError:
                return False
            os.write(pipe, (line + "\n").encode())
            os.close(pipe)
            return True
        wait_for(write, seconds, "reader for the app's pipe", step=0.005)
        lines = lambda: self.replies.read_text().splitlines()[before:] if self.replies.exists() else []
        return wait_for(lambda: next((reply for reply in lines() if answer in reply), None), seconds, f"reply to {line!r}", step=0.002).split(" => ", 1)[1]

    def open(self, video):
        trace = self.home / "Caches/last-startup.json"
        trace.unlink(missing_ok=True)
        asked = time.time()
        self.command(f"open {address(video)}")
        taken = time.time() - asked   # its own clock starts somewhere in here; all of it is counted

        def first():
            try:
                told = json.loads(trace.read_text())
            except (OSError, ValueError):
                return None
            if "failure" in told["details"]:
                raise Failed(told["details"]["failure"])
            return told["seconds_from_click"].get("first_frame")
        return wait_for(first, 45, "first picture") + taken

    def settle(self):
        self.command(f"quality {HEIGHT}")

    def stats(self):
        told = dict(part.split("=", 1) for part in self.command("playbackstats", answer="=> dropped").split())
        return {"dropped": int(told["dropped"]), "width": int(told["width"]), "height": int(told["height"]), "t": float(told["t"]), "paused": float(told["rate"]) == 0}

    def pause(self):
        self.command("toggle")

    def quit(self):
        end(self.main)

    def forget(self):
        shutil.rmtree(self.home, ignore_errors=True)


def folder_mb(path):
    return int(subprocess.run(["du", "-sk", str(path)], capture_output=True, text=True).stdout.split()[0]) / 1024


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def process(marker):
    """The process this run started: the oldest whose arguments name its own folder."""
    found = subprocess.run(["pgrep", "-o", "-f", re.escape(marker)], capture_output=True, text=True).stdout.split()
    return int(found[0]) if found else None


def end(pid):
    """Only ever a player this run started."""
    mine = family(pid)
    for kind in (signal.SIGTERM, signal.SIGKILL):
        for each in ([pid] if kind == signal.SIGTERM else mine):
            try:
                os.kill(each, kind)
            except (ProcessLookupError, PermissionError):
                pass
        time.sleep(2)


# MARK: the run

def one_round(player, videos, play):
    result, problems = {}, []
    first, second, third, before = videos
    player.prepare()
    try:
        player.launch()
        player.open(before)
        time.sleep(5)
    except Failed as failed:
        problems.append(f"first launch: {failed}")
    finally:
        player.quit()
    time.sleep(3)
    quiet_moment()
    result["before"] = measure(0, 8)   # the Mac without a player, just before: what its power and total CPU are read against
    began = player.launch()
    try:
        ready = time.time() - began
        result["cold_s"] = ready + player.open(first)
        time.sleep(6)
        result["warm_s"] = player.open(second)
        time.sleep(4)
        if player.clicks:
            try:
                result["click_s"] = player.click(third)
            except Failed as failed:
                problems.append(f"click: {failed}")
        player.open(first)
        player.settle()
        time.sleep(12)   # the page's own loading is over
        start = player.stats()
        result["play"] = measure(player.main, play)
        after = player.stats()
        result["play"].update(width=after.get("width"), height=after.get("height"), shown=after.get("shown"), codecs=after.get("codecs"), quality=after.get("quality"), dropped=after["dropped"] - start["dropped"],
                              advanced_s=after["t"] - start["t"])
        player.pause()
        time.sleep(3)
        result["paused"] = measure(player.main, max(10, play // 2) if play < 120 else play)
    except Failed as failed:
        problems.append(str(failed))
    finally:
        player.quit()
        player.forget()
    if problems:
        result["problems"] = problems
    return result


def chosen(only, freetube, build):
    """The players asked for, or else every one on this Mac. The development app is one once it's built."""
    wanted = [Lite(), Browser("brave", "/Applications/Brave Browser.app"), Browser("chrome", "/Applications/Google Chrome.app"),
              BrowserH264("chrome-h264", "/Applications/Google Chrome.app"), Safari(),
              Firefox("firefox", "/Applications/Firefox.app")]
    if freetube:
        wanted.append(FreeTube("freetube", freetube))
    wanted = [player for player in wanted if not only or player.name in only]
    if build and any(player.name == "lite" for player in wanted):
        subprocess.run([str(ROOT / "scripts/yt"), "dev", "build", "release"], check=True)
    found = [player for player in wanted if player.app.exists()]
    if missing := set(only or ["lite"]) - {player.name for player in found}:
        sys.exit(f"Not found: {', '.join(sorted(missing))}")
    return found


def quiet_mac(seconds):
    """The Mac with none of them running: what every player's power is read against, and whether something else was busy."""
    return {"mac_w": measure(0, seconds).get("mac_w"), "load": os.getloadavg()[0]}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--only", default="")
    parser.add_argument("--rounds", type=int)
    parser.add_argument("--play", type=int)
    parser.add_argument("--freetube")
    parser.add_argument("--trial", action="store_true", help="don't wait for a quiet Mac; the numbers mean nothing")
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--long", action="store_true")
    options = parser.parse_args()
    global TRIAL
    TRIAL = options.trial
    options.rounds = options.rounds or (4 if options.long else 2)
    options.play = options.play or (130 if options.long else 20)
    OUT.mkdir(parents=True, exist_ok=True)
    players = chosen([name for name in options.only.split(",") if name], options.freetube, build=not options.no_build)
    chip = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip()
    macos = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
    told = {"at": time.strftime("%Y-%m-%d %H:%M"), "mac": chip, "macos": macos, "videos": VIDEOS, "quiet": [],
            "players": {player.name: {"version": player.version(), "size_mb": player.size_mb(), "rounds": []} for player in players}}
    for number in range(options.rounds):
        told["quiet"].append(quiet_mac(min(10, options.play) if options.play < 120 else options.play))
        videos = random.sample(VIDEOS, 4)   # the same ones for every player in a round
        for player in random.sample(players, len(players)):
            result = one_round(player, videos, options.play)
            told["players"][player.name]["rounds"].append(result)
            print(f"round {number + 1} {player.name:9} {json.dumps(result)}", flush=True)
            (OUT / "results.json").write_text(json.dumps(told, indent=1))
            time.sleep(5)
    print(f"\nEvery sample: {OUT / 'results.json'}")


if __name__ == "__main__":
    main()
