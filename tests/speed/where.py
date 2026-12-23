#!/usr/bin/python3
"""Shows what the threads of a 32-bit game do with their time: calculate with the old
floating point unit (x87), run other code of the game, draw with DXMT, call Wine or Metal,
or wait.

    tests/speed/where.py run SCENE --engine DIR [--set NAME=VALUE]... [--label NAME]
    tests/speed/where.py report FILE --engine DIR --program EXE
    tests/speed/where.py check --engine DIR

`run` plays one of the game's scenes of tools/speed-test once, in a turn of its own, and
looks at it meanwhile. `report` shows a file from before again.
`check` looks at a program that knows its own answer, and opens no window. Any engine will
do whose Wine is an ordinary one.

Shares of time are good to a few percent, also on a busy Mac. A thread's code runs slower
there, but all of it.
"""
import argparse
import bisect
import collections
import os
import re
import subprocess
import sys
import threading
import time
from importlib.machinery import SourceFileLoader
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.dont_write_bytecode = True
speed = SourceFileLoader("speed_test", str(ROOT / "tools/speed-test")).load_module()
RATE = 200  # looks a second

GAME_X87, GAME, DXMT, METAL, WINE, WAITS = "x87", "program", "DXMT", "Metal call", "Wine", "waiting"
KINDS = [GAME_X87, GAME, DXMT, METAL, WINE, WAITS]
# System calls in which a thread has nothing to do, and Metal's.
WAITING = re.compile(r"Nt(WaitFor|DelayExecution|SignalAndWait|YieldExecution|RemoveIoCompletion|UserMsgWaitFor|UserGetMessage)|waitUntil|WaitUntil")
GRAPHICS = {"d3d11.dll", "dxgi.dll", "d3d10core.dll", "winemetal.dll"}


def tool(name):
    return str(speed.load("game-test").TOOLCHAIN / name)


class Names:
    """What the addresses of the program and the DLLs mean, from their files."""

    def __init__(self, engine, program):
        self.engine, self.program = engine, program
        self.functions, self.code = {}, None

    def function(self, module, offset):
        """The nearest name before that place: of a function in DXMT, where the file has
        them all, and of an exported one in Wine's DLLs."""
        if module not in self.functions:
            table = []
            file = self.engine / "lib/wine/i386-windows" / module
            if file.exists():
                def out(program, *options):
                    return subprocess.run([tool(program), *options, str(file)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                          universal_newlines=True).stdout
                header = out("llvm-objdump", "-p")
                base = int(re.search(r"^ImageBase\s+([0-9a-f]+)", header, re.M)[1], 16)
                table = [(int(at, 16) - base, name) for at, name in re.findall(r"^([0-9a-f]+) [Tt] (.*)$", subprocess.run(["c++filt", "-_"], input=out("llvm-nm"), stdout=subprocess.PIPE, universal_newlines=True).stdout, re.M)]
                table += [(int(at, 16), name) for at, name in re.findall(r"^ +\d+ +0x([0-9a-f]+)  (\S+)$", header, re.M)]
                # NtClose is also ZwClose, and _NtClose@4.
                table = sorted((at, re.sub(r"^_?(Zw|Nt)(\w+)(@\d+)?$", r"Nt\2", name)) for at, name in table)
            self.functions[module] = table
        table = self.functions[module]
        at = bisect.bisect_right(table, (offset, "\x7f")) - 1
        return table[at][1] if at >= 0 else "?"

    def is_x87(self, offset):
        """Whether the program was at an x87 instruction. Rosetta finishes one before a
        thread can stop, so the one before counts too."""
        if self.code is None:
            print("where: reading the program's code", file=sys.stderr)
            listing = subprocess.Popen([tool("llvm-objdump"), "-d", "--no-show-raw-insn", str(self.program)],
                                       stdout=subprocess.PIPE, universal_newlines=True, errors="replace")
            header = subprocess.run([tool("llvm-objdump"), "-p", str(self.program)], stdout=subprocess.PIPE, universal_newlines=True).stdout
            base = int(re.search(r"^ImageBase\s+([0-9a-f]+)", header, re.M)[1], 16)
            self.starts, self.code = [], []
            for line in listing.stdout:
                match = re.match(r"\s*([0-9a-f]+):(\s.*)", line)
                if match:
                    self.starts.append(int(match[1], 16) - base)
                    self.code.append(bool(re.match(r"\s+(f[a-z0-9]+|wait)\b", match[2])) and "fx" not in match[2])
        at = bisect.bisect_right(self.starts, offset) - 1
        return at >= 0 and (self.code[at] or self.code[max(0, at - 1)])


def read(text, names):
    """The threads of a report of where.exe: for each, how often it was in what kind of
    code, the places, and who called Wine and Metal."""
    modules, samples, threads, waits = [], [], collections.defaultdict(list), 0
    for line in text.splitlines():
        word = line.split()
        if line.startswith("module "):
            modules.append((int(word[1], 16), int(word[2], 16), word[3].lower()))
        elif line.startswith("thread "):
            waits += word[2] == "waits"
        elif re.match(r"[0-9a-f]+ [0-9a-f]+ [0-9a-f]+", line):
            samples.append([int(value, 16) for value in word])
    if not samples:
        speed.fail("nothing seen: " + text.strip()[-300:])
    program = modules[0][2]

    def place(address):
        for base, size, name in modules:
            if base <= address < base + size:
                return name, address - base
        return None, address

    for round_, thread, eip, *callers in samples:
        module, offset = place(eip)
        chain = [place(address) for address in callers]
        what = f"{module}!{names.function(module, offset)}" if module and module != program else None
        if module == program:
            kind = GAME_X87 if names.is_x87(offset) else GAME
            what = f"{program}+{offset & ~0x3FFF:x}"
        elif what and WAITING.search(what):
            kind = WAITS
        elif module == "winemetal.dll":
            kind = METAL
        elif module in GRAPHICS:
            kind = DXMT
        else:
            kind = WINE
        # The first of the bigger parts on the stack is the one that asked for it.
        asked = next((name if name == program else f"{name}!{names.function(name, at)}" for name, at in chain
                      if name == program or name in GRAPHICS and "atomic" not in names.function(name, at)
                      and "contention" not in names.function(name, at)), None)
        threads[thread].append((round_, kind, what, offset, asked, chain))
    return program, threads, waits


def show(text, names, out=sys.stdout):
    program, threads, waits = read(text, names)

    def awake(samples):
        return sum(kind != WAITS for _, kind, *_ in samples) / len(samples)

    order = sorted(threads, key=lambda thread: -awake(threads[thread]))
    print(f"Share of time of each thread of {program}, in percent\n", file=out)
    print("thread  " + "".join(kind.rjust(12) for kind in KINDS), file=out)
    for thread in order:
        samples = threads[thread]
        counts = collections.Counter(kind for _, kind, *_ in samples)
        if awake(samples) >= 0.005:
            print(f"{thread:<8x}" + "".join(f"{counts[kind] / len(samples) * 100:12.1f}" for kind in KINDS), file=out)
    print(f"\n{waits} more threads only waited. " + " ".join(text.strip().splitlines()[-2:]), file=out)
    for thread in order:
        samples = threads[thread]
        if awake(samples) < 0.05:
            continue
        print(f"\nThread {thread:x}, places with 1% or more:", file=out)
        places = collections.Counter((kind, what, asked) for _, kind, what, _, asked, _ in samples)
        for (kind, what, asked), count in places.most_common(25):
            if count >= len(samples) * 0.01:
                print(f"  {count / len(samples) * 100:5.1f}%  {kind:<10}  {(what or 'elsewhere')[:110]}" + (f", for {asked[:110]}" if asked and kind not in (GAME, GAME_X87) else ""), file=out)
    return threads


def build(name):
    speed.PROGRAMS[name] = ["-lwinmm"]
    return speed.build_small(name, 32)


def start(engine, run, name, *arguments):
    """Starts one of our programs next to whatever runs in that prefix. Wine's server opens
    files under the rules of the first program, so this one has to be where that may read."""
    harness = speed.load("game-test")
    folder = os.open(run, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.unlink(f"{name}.exe", dir_fd=folder)
    except FileNotFoundError:
        pass
    harness.write_new(folder, f"{name}.exe", build(name).read_bytes())
    os.close(folder)
    return subprocess.Popen([str(ROOT / "tools/sandbox/sandboxed-wine"), "--engine", str(engine), "--run-dir", str(run), "--",
                             f"Z:{run / name}.exe", *map(str, arguments)],
                            env=speed.QUIET_WINE, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def answer(process):
    return process.communicate()[0].decode(errors="replace").replace("\r", "")


def check(engine):
    run = speed.prepare_small(engine)
    program = start(engine, run, "known", 20)
    time.sleep(4)
    text = answer(start(engine, run, "where", "known.exe", 12, RATE))
    told = answer(program)
    threads = show(text, Names(engine, build("known")))
    print()
    failed = not re.search("^known: ", told, re.M)
    for name, thread, rest in re.findall(r"^known: (\S+) (\S+) (.*)$", told, re.M):
        samples = threads.get(int(thread, 16), [])
        for kind, share in re.findall(r"(\S+) ([0-9.]+)", rest):
            # Asking for the time is a system call too, and part of all its work.
            if kind == "other":
                continue
            seen = sum({"x87": k == GAME_X87, "waiting": k == WAITS, "wine": k == WINE and "PerformanceCounter" not in str(what)}[kind]
                       for _, k, what, *_ in samples) / max(1, len(samples))
            good = abs(seen - float(share)) < 0.08
            failed |= not good
            print(f"{'PASS' if good else 'FAIL'}  {name}: {kind} {seen * 100:.1f}% of its time, it says {float(share) * 100:.1f}%")
    return failed


def run_scene(options):
    engine = Path(options.engine).resolve()
    names = Names(engine, speed.OWNERS_GAME / "game/NFS13.exe")
    folder = speed.RESULTS / f"{time.strftime('%Y%m%d-%H%M%S')}-where-{options.scene}-{options.label or engine.name}"
    folder.mkdir(parents=True)
    build("where")
    speed.bma()
    run = speed.install_most_wanted(engine)
    side = {"engine": str(engine), "settings": options.settings}
    played = {}
    game = threading.Thread(target=lambda: played.update(speed.in_a_turn(
        {"side": side, "scene": options.scene, "cold": False, "out": str(folder / "run")}, True)))
    game.start()
    # The folder is there when it's our turn, and then the game is ours.
    while not ((folder / "run").exists() and subprocess.run(["pgrep", "-f", r"^[A-Za-z]:.*NFS13[.]exe"], stdout=subprocess.DEVNULL).returncode == 0):
        if not game.is_alive():
            speed.fail(f"the game ended before there was anything to see: {played.get('problem')}")
        time.sleep(0.5)
    first, last = speed.SCENES[options.scene]["measure"]
    time.sleep(first)
    text = answer(start(engine, run, "where", "NFS13.exe", last - first - 10, RATE))
    game.join()
    report = played.get("report") or {}
    file = folder / "where.txt"
    file.write_text(text)
    print(f"{file}\n{report.get('averageFPS', 0):.1f} frames a second with this running, {played.get('otherCores')} other cores busy, "
          f"{played.get('problem') or 'no problem'}\n")
    show(text, names)
    return bool(played.get("problem"))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="action")
    commands.required = True
    run = commands.add_parser("run")
    run.add_argument("scene", choices=[name for name in speed.SCENES if name.startswith("mw-")])
    run.add_argument("--set", action="append", default=[], type=speed.setting, dest="settings")
    run.add_argument("--label")
    report = commands.add_parser("report")
    report.add_argument("file")
    report.add_argument("--program", required=True)
    known = commands.add_parser("check")
    for command in (run, report, known):
        command.add_argument("--engine", required=True)
    options = parser.parse_args()
    engine = Path(options.engine).resolve()
    if options.action == "check":
        return check(engine)
    if options.action == "report":
        show(Path(options.file).read_text(), Names(engine, Path(options.program)))
        return 0
    return run_scene(options)


if __name__ == "__main__":
    sys.exit(main())
