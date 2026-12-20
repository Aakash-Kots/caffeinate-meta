#!/usr/bin/env python3
"""Records a real terminal session using caffeinate-meta, then renders it to MP4.

Usage: scripts/record-terminal.py [debug|release] [output.mp4]
       (default: release, .context/recordings/terminal.mp4; build first with
       `swift build -c release`)

A real bash runs in a pseudo-terminal and types the commands below. Its output,
with timings, is saved as an asciicast v2 file next to the video (the format
asciinema uses), then drawn frame by frame and encoded as H.264 with no audio.

Isolated like scripts/e2e.sh: the binaries are copied into a temporary folder
(so no home-folder paths appear), with their own socket, config, log and HOME, a
stand-in agent, and no built-in agents. Never sudo or pmset settings; pmset is
only read. Checks that nothing is left running afterwards.
"""
import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

from PIL import Image, ImageDraw, ImageFont

COLS, ROWS = 100, 28
WIDTH, HEIGHT = 1280, 720
FPS = 15

NO_ASSERTION = '|| echo "(no caffeinate-meta assertion: the Mac can sleep)"'
SCRIPT = [
    "# caffeinate-meta keeps a Mac awake only while coding agents are working",
    "caffeinate-meta --version",
    "# Start the service (its own socket and config: not the real one)",
    "caffeinate-metad &",
    "sleep 1; caffeinate-meta status",
    "pmset -g assertions | grep caffeinate-meta " + NO_ASSERTION,
    "# A Claude Code turn starts: this is what its UserPromptSubmit hook runs",
    """echo '{"session_id":"demo","hook_event_name":"UserPromptSubmit"}' | caffeinate-meta hook claude""",
    "caffeinate-meta status",
    "pmset -g assertions | grep caffeinate-meta",
    "# The turn ends (Stop hook), so the hold is released",
    """echo '{"session_id":"demo","hook_event_name":"Stop"}' | caffeinate-meta hook claude""",
    "pmset -g assertions | grep caffeinate-meta " + NO_ASSERTION,
    "# An agent without hooks is found by process scan (a stand-in that burns CPU)",
    "cm-demo-agent busy 60 &",
    "sleep 3; caffeinate-meta status",
    "pmset -g assertions | grep caffeinate-meta",
    "# Pause lets the Mac sleep anyway; resume ends the pause",
    "caffeinate-meta pause 30m",
    "pmset -g assertions | grep caffeinate-meta " + NO_ASSERTION,
    "caffeinate-meta resume",
    "kill %2; sleep 4; caffeinate-meta status",
    "pmset -g assertions | grep caffeinate-meta " + NO_ASSERTION,
    "# Connect agents through their hooks (in this demo's temporary HOME)",
    "caffeinate-meta hooks install claude codex",
    "caffeinate-meta hooks status",
    "caffeinate-meta hooks remove",
    "# Stop the service: nothing is left keeping the Mac awake",
    "kill %1; wait",
    'pgrep -x caffeinate-metad || echo "(no service running)"',
    "pmset -g assertions | grep caffeinate-meta " + NO_ASSERTION,
]


def record(bin_dir, tmp):
    env = {
        "PATH": f"{tmp}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": f"{tmp}/home",
        "TERM": "xterm-256color",
        "LANG": "en_US.UTF-8",
        "PS1": r"\[\e[1;34m\]demo\[\e[0m\] $ ",
        "BASH_SILENCE_DEPRECATION_WARNING": "1",
        "CAFFEINATE_META_SOCKET": f"{tmp}/s.sock",
        "CAFFEINATE_META_CONFIG": f"{tmp}/config.json",
        "CAFFEINATE_META_LOG": f"{tmp}/service.log",
    }
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(f"{tmp}/home")
        os.execve("/bin/bash", ["bash", "--norc", "--noprofile", "-i"], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))

    start = time.monotonic()
    events = []
    buffer = b""

    def pump(seconds):
        nonlocal buffer
        deadline = time.monotonic() + seconds
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                return
            ready, _, _ = select.select([fd], [], [], left)
            if not ready:
                continue
            try:
                data = os.read(fd, 65536)
            except OSError:
                return
            if not data:
                return
            buffer += data
            events.append([round(time.monotonic() - start, 4), "o", data.decode("utf-8", "replace")])

    def wait_for_prompt(timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if buffer.rstrip(b" ").endswith(b"demo\x1b[0m $"):
                return True
            pump(0.1)
        raise SystemExit("the shell didn't come back with a prompt in time")

    wait_for_prompt()
    pump(0.8)
    for line in SCRIPT:
        buffer = b""
        for ch in line:
            os.write(fd, ch.encode())
            pump(0.012 if line.startswith("#") else 0.03)
        pump(0.25)
        os.write(fd, b"\r")
        wait_for_prompt()
        pump(0.6 if line.startswith("#") else 1.6)
    os.write(fd, b"exit\r")
    pump(0.5)
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    os.waitpid(pid, 0)
    return events, time.monotonic() - start


# --- A small terminal: enough for bash's line editing and plain CLI output.

PALETTE = {30: (40, 42, 54), 31: (255, 110, 103), 32: (95, 250, 104), 33: (254, 251, 103), 34: (104, 160, 255),
           35: (255, 119, 255), 36: (96, 253, 255), 37: (220, 220, 220), 90: (130, 130, 130)}
FG = (230, 230, 230)
BG = (24, 24, 28)


class Screen:
    def __init__(self):
        self.lines = [[(" ", FG, False)] * COLS for _ in range(ROWS)]
        self.x = self.y = 0
        self.fg, self.bold = FG, False
        self.pending = ""

    def scroll(self):
        self.lines.pop(0)
        self.lines.append([(" ", FG, False)] * COLS)

    def newline(self):
        self.y += 1
        if self.y >= ROWS:
            self.scroll()
            self.y = ROWS - 1

    def sgr(self, params):
        for p in (params or [0]):
            if p == 0:
                self.fg, self.bold = FG, False
            elif p == 1:
                self.bold = True
            elif p == 22:
                self.bold = False
            elif p in PALETTE:
                self.fg = PALETTE[p]
            elif p == 39:
                self.fg = FG

    def feed(self, text):
        text = self.pending + text
        self.pending = ""
        i = 0
        while i < len(text):
            c = text[i]
            if c == "\x1b":
                m = re.match(r"\x1b\[([?0-9;]*)([A-Za-z@])", text[i:])
                o = re.match(r"\x1b\][^\x07]*(\x07|\x1b\\)", text[i:])
                if m:
                    self.csi(m.group(1), m.group(2))
                    i += m.end()
                    continue
                if o:
                    i += o.end()
                    continue
                if len(text) - i < 16:  # an escape split across reads
                    self.pending = text[i:]
                    return
                i += 2
                continue
            if c == "\r":
                self.x = 0
            elif c == "\n":
                self.newline()
            elif c == "\b":
                self.x = max(0, self.x - 1)
            elif c == "\t":
                self.x = min(COLS - 1, (self.x // 8 + 1) * 8)
            elif c == "\x07" or ord(c) < 32:
                pass
            else:
                if self.x >= COLS:
                    self.x = 0
                    self.newline()
                self.lines[self.y][self.x] = (c, self.fg, self.bold)
                self.x += 1
            i += 1

    def csi(self, args, op):
        if args.startswith("?"):
            return
        nums = [int(n) if n else 0 for n in args.split(";")] if args else []
        n = (nums[0] if nums else 0) or 1
        if op == "m":
            self.sgr(nums)
        elif op == "K":
            mode = nums[0] if nums else 0
            row = self.lines[self.y]
            rng = range(self.x, COLS) if mode == 0 else range(0, self.x + 1) if mode == 1 else range(COLS)
            for k in rng:
                if k < COLS:
                    row[k] = (" ", FG, False)
        elif op == "J":
            if (nums[0] if nums else 0) == 2:
                self.lines = [[(" ", FG, False)] * COLS for _ in range(ROWS)]
        elif op == "C":
            self.x = min(COLS - 1, self.x + n)
        elif op == "D":
            self.x = max(0, self.x - n)
        elif op == "A":
            self.y = max(0, self.y - n)
        elif op == "B":
            self.y = min(ROWS - 1, self.y + n)
        elif op == "G":
            self.x = min(COLS - 1, n - 1)
        elif op == "H":
            self.y = min(ROWS - 1, (nums[0] if nums else 1) - 1 if nums else 0)
            self.x = min(COLS - 1, (nums[1] if len(nums) > 1 else 1) - 1)
        elif op == "P":
            row = self.lines[self.y]
            del row[self.x:self.x + n]
            row.extend([(" ", FG, False)] * n)
        elif op == "@":
            row = self.lines[self.y]
            for _ in range(n):
                row.insert(self.x, (" ", FG, False))
                row.pop()


def render(events, duration, out, cast_title):
    font_path = "/System/Library/Fonts/SFNSMono.ttf"
    if not os.path.exists(font_path):
        font_path = "/System/Library/Fonts/Menlo.ttc"
    size = 17
    regular = ImageFont.truetype(font_path, size)
    try:
        bold = ImageFont.truetype(font_path, size, layout_engine=ImageFont.Layout.BASIC)
        bold.set_variation_by_name("Bold")
    except Exception:
        bold = regular
    char_w = regular.getlength("M")
    line_h = 22
    top = 52
    left = max(16, int((WIDTH - char_w * COLS) / 2))
    title_font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 15) if os.path.exists("/System/Library/Fonts/SFNS.ttf") else regular

    ffmpeg = subprocess.Popen(
        ["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{WIDTH}x{HEIGHT}",
         "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p",
         "-an", "-movflags", "+faststart", out],
        stdin=subprocess.PIPE,
    )
    screen = Screen()
    index = 0
    last = None
    total = int((duration + 1.5) * FPS)
    for frame in range(total):
        t = frame / FPS
        changed = False
        while index < len(events) and events[index][0] <= t:
            screen.feed(events[index][2])
            index += 1
            changed = True
        if changed or last is None:
            image = Image.new("RGB", (WIDTH, HEIGHT), BG)
            draw = ImageDraw.Draw(image)
            draw.rectangle([0, 0, WIDTH, 34], fill=(44, 44, 50))
            for k, colour in enumerate([(255, 95, 87), (254, 188, 46), (40, 200, 64)]):
                draw.ellipse([16 + k * 22, 11, 28 + k * 22, 23], fill=colour)
            draw.text((WIDTH / 2, 17), cast_title, font=title_font, fill=(190, 190, 190), anchor="mm")
            for row, cells in enumerate(screen.lines):
                y = top + row * line_h
                for col, (ch, fg, is_bold) in enumerate(cells):
                    if ch != " ":
                        draw.text((left + col * char_w, y), ch, font=bold if is_bold else regular, fill=fg)
            cx, cy = left + screen.x * char_w, top + screen.y * line_h
            draw.rectangle([cx, cy + 1, cx + char_w - 1, cy + line_h - 3], fill=(200, 200, 200))
            last = image.tobytes()
        ffmpeg.stdin.write(last)
    ffmpeg.stdin.close()
    if ffmpeg.wait() != 0:
        raise SystemExit("ffmpeg failed")


def main():
    config = sys.argv[1] if len(sys.argv) > 1 else "release"
    if config not in ("debug", "release"):
        raise SystemExit("usage: record-terminal.py [debug|release] [output.mp4]")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else os.path.join(root, ".context/recordings/terminal.mp4")
    bin_dir = subprocess.run(["swift", "build", "-c", config, "--show-bin-path"], cwd=root,
                             capture_output=True, text=True, check=True).stdout.strip()

    tmp = tempfile.mkdtemp(prefix="cm-term.", dir="/tmp")
    try:
        os.makedirs(f"{tmp}/bin")
        os.makedirs(f"{tmp}/home/.claude")
        os.makedirs(f"{tmp}/home/.codex")
        for name in ("caffeinate-meta", "caffeinate-metad"):
            shutil.copy2(os.path.join(bin_dir, name), f"{tmp}/bin/{name}")
        subprocess.run(["cc", "-O0", "-o", f"{tmp}/bin/cm-demo-agent", os.path.join(root, "scripts/fixtures/fake-agent.c")], check=True)
        with open(f"{tmp}/config.json", "w") as f:
            json.dump({
                "includeBuiltInAgents": False, "scanIntervalSeconds": 0.5, "idleGraceSeconds": 2, "busyCPUPercent": 5,
                "extraAgents": [{"id": "demo-agent", "displayName": "Demo agent", "names": ["cm-demo-agent"]}],
            }, f)
        with open(f"{tmp}/home/.claude/settings.json", "w") as f:
            f.write('{\n  "model": "opus"\n}\n')

        events, duration = record(bin_dir, tmp)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        cast = os.path.splitext(out)[0] + ".cast"
        title = "caffeinate-meta: terminal session (recorded in a pseudo-terminal, rendered to video)"
        with open(cast, "w") as f:
            f.write(json.dumps({"version": 2, "width": COLS, "height": ROWS, "title": title,
                                "env": {"TERM": "xterm-256color", "SHELL": "/bin/bash"}}) + "\n")
            for e in events:
                f.write(json.dumps(e) + "\n")
        render(events, duration, out, title)

        # Nothing left behind.
        time.sleep(1)
        leftovers = subprocess.run(["pgrep", "-f", f"{tmp}/"], capture_output=True, text=True).stdout.strip()
        assertions = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
        if leftovers or "caffeinate-meta: coding agents are working" in assertions:
            raise SystemExit(f"something was left running: {leftovers or 'an assertion'}")
        print(cast)
        print(out)
    finally:
        subprocess.run(["pkill", "-f", f"{tmp}/"], capture_output=True)
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
