#!/usr/bin/python3
"""How evenly frames appear: at each rate of the display, beside a launcher, in Game Mode.

    tools/test-turn --speed tests/speed/pace.py ENGINE_DIR SET|CASE...

SET is one of
    rates       displays at 60, 100 and 120 Hz, with a program that draws 60 frames a second
    launchers   a program that calculates a lot, beside two busy launchers that step back
                (launcher=step) or don't (launcher=stay), five times each
    game-mode   the same program in full screen, with Game Mode on and off, on a quiet Mac
                and beside eight busy processes, five times each. Takes the focus

A CASE is written like "rate=120,limit=60,hold=60":
    rate=HZ     the display's rate, which changes while this runs
    limit=N     the program's own limit of frames a second (60; 0 for none)
    sync=0|1    whether it waits for the display (1)
    hold=N      DXMT's limit, d3d11.preferredMaxFrameRate (0 for none)
    work=MS     how much it calculates for each frame
    launcher=step|stay, busy=N, game-mode=on|off, full=0|1

Shows pace.c silently for 8 seconds per case. "even" is the share of frames that stayed on
the display as long as most did, "late" the share that stayed longer. The times come from
Metal's overlay, which is invisible here. "work" is how long the calculation took: the
median, and the slowest 1%.
"""
import collections
import os
import re
import subprocess
import sys
import time
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUSY = "work=4,limit=0,rate=120"
SETS = {
    "rates": [f"rate={rate},{rest}" for rate in (60, 100, 120) for rest in ("limit=60", "limit=60,sync=0", "limit=60,hold=60", "limit=0")],
    "launchers": [f"{BUSY},launcher={way}" for way in ("step", "stay", "stay", "step", "step", "stay", "stay", "step", "step", "stay")],
    "game-mode": [f"{BUSY},full=1,busy={busy},game-mode={way}" for busy in (0, 8)
                  for way in ("on", "off", "off", "on", "on", "off", "off", "on", "on", "off")],
}
DEFAULTS = {"rate": "", "limit": "60", "sync": "1", "hold": "0", "work": "0", "launcher": "", "busy": "0", "game-mode": "", "full": "0"}


def load(name):
    loader = SourceFileLoader(name.replace("-", "_"), str(ROOT / "tools" / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def frames(text):
    """How long each frame was shown, in ms. The first two seconds don't count."""
    found = []
    for line in re.findall(r"metal-HUD: \d+,([0-9.,]+)", text):
        found += [float(value) for value in line.rstrip(",").split(",")][2::2]
    total, first = 0, 0
    while first < len(found) and total < 2000:
        total += found[first]
        first += 1
    return found[first:]


class Bench:
    def __init__(self, engine):
        self.engine, self.test = engine, load("speed-test")
        self.test.PROGRAMS["pace"] = [*self.test.DIRECT3D, "-lwinmm"]
        self.program, self.run = self.test.build_small("pace", 64), self.test.prepare_small(engine)
        self.folder = self.program.parent
        for source, options in (("tests/speed/display_rate.c", ["-framework", "CoreGraphics", "-framework", "CoreFoundation"]),
                                ("tests/programs/to_front.m", ["-Wno-deprecated-declarations", "-framework", "Cocoa", "-framework", "Carbon"])):
            subprocess.run(["clang", "-O2", "-o", str(self.folder / Path(source).stem), str(ROOT / source), *options], check=True)
        self.environment = dict(self.test.QUIET_WINE, MTL_HUD_ENABLED="1", MTL_HUD_LOG_ENABLED="1", MTL_HUD_OPACITY="0", MTL_HUD_DISABLE_MENU_BAR="1")

    def wine(self, *arguments, before=(), **settings):
        """Starts something in the sandbox."""
        return subprocess.Popen(
            [*before, "perl", "-e", "alarm shift; exec @ARGV", "60", str(ROOT / "tools/sandbox/sandboxed-wine"), "--engine", str(self.engine),
             "--run-dir", str(self.run), "--read", str(self.folder), "--", *arguments],
            env=dict(self.environment, **settings), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def server(self, option):
        subprocess.run([str(self.engine / "bin/wineserver"), option], env=dict(os.environ, WINEPREFIX=str(self.run / "prefix")), stderr=subprocess.DEVNULL)

    def to_front(self, *pid):
        return subprocess.run([str(self.folder / "to_front"), *pid], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()

    def prepare_launchers(self):
        compiler = self.test.load("game-test").TOOLCHAIN / "x86_64-w64-mingw32-clang"
        for name in ("step", "stay"):
            subprocess.run([str(compiler), "-O2", "-mwindows", "-o", str(self.folder / f"moon{name}.exe"), str(ROOT / "tests/programs/front.c"), "-luser32"], check=True)
        self.wine("reg", "add", r"HKCU\Software\Wine\AppDefaults\moonstep.exe", "/v", "StepsBack", "/d", "y", "/f").communicate()

    def measure(self, case):
        others, before = [], None
        try:
            if case["launcher"]:
                self.prepare_launchers()
                for _ in range(2):
                    others.append(self.wine(f"Z:{self.folder}/moon{case['launcher']}.exe", "launcher"))
                time.sleep(4)
            others += [subprocess.Popen(["/usr/bin/yes"], stdout=subprocess.DEVNULL) for _ in range(int(case["busy"]))]
            if case["game-mode"]:
                subprocess.run(["xcrun", "gamepolicyctl", "game-mode", "set", case["game-mode"]], check=True, stdout=subprocess.DEVNULL)
            rate = [str(self.folder / "display_rate"), case["rate"]] if case["rate"] else []
            game = self.wine(f"Z:{self.program}", case["limit"], case["sync"], case["work"], case["full"], "10", before=rate,
                             DXMT_CONFIG=f"d3d11.preferredMaxFrameRate={case['hold']}")
            if case["full"] == "1":
                for _ in range(100):
                    found = subprocess.run(["pgrep", "-f", "^Z:.*pace-64[.]exe"], stdout=subprocess.PIPE, universal_newlines=True).stdout.split()
                    if found:
                        break
                    time.sleep(0.1)
                time.sleep(1)
                if found:
                    before = self.to_front(found[0])
            text = game.communicate()[0].decode(errors="replace")
            return game.returncode, text
        finally:
            if case["game-mode"]:
                subprocess.run(["xcrun", "gamepolicyctl", "game-mode", "set", "auto"], stdout=subprocess.DEVNULL)
            for process in others:
                if process.args[0] == "/usr/bin/yes":
                    process.kill()
            self.server("-k")
            self.server("-w")
            if before:
                self.to_front(before)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    bench = Bench(Path(sys.argv[1]).resolve())
    cases = [case for argument in sys.argv[2:] for case in SETS.get(argument, [argument])]
    print(f"{'fps':>6} {'even':>5} {'late':>5}  {'work':>13}  case, and how long frames were shown (ms: share)")
    for text in cases:
        chosen = dict(item.split("=", 1) for item in text.split(","))
        if set(chosen) - set(DEFAULTS):
            sys.exit(f"unknown: {', '.join(set(chosen) - set(DEFAULTS))}")
        status, output = bench.measure({**DEFAULTS, **chosen})
        shown = frames(output)
        if status or len(shown) < 50:
            print(f"failed with status {status}, {len(shown)} frames: {text}: {output.strip()[-300:]}")
            continue
        usual = collections.Counter(round(shown_for, 1) for shown_for in shown).most_common(1)[0][0]
        even = sum(abs(shown_for - usual) < 1 for shown_for in shown) / len(shown)
        late = sum(shown_for > usual + 1 for shown_for in shown) / len(shown)
        spread = collections.Counter(round(shown_for) for shown_for in shown).most_common(4)
        found = dict(re.findall(r"^speed: (work\S*) (\S+) ms", output, re.M))
        work = " / ".join(f"{float(value):.1f}" for key, value in found.items() if "longest" not in key)
        print(f"{1000 * len(shown) / sum(shown):6.1f} {even:5.0%} {late:5.0%}  {work:>13}  {text}  "
              + ", ".join(f"{shown_for}: {count / len(shown):.0%}" for shown_for, count in spread), flush=True)


main()
