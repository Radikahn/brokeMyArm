#!/usr/bin/python3
"""Tests tools/game-test against an engine, with windowed programs we wrote.

    tests/capture-test.py ENGINE_DIR [NAME...]

The "matcher", "folders" and "stopping" cases need no Wine. Of the others, "events",
"made", "UDP", "helper" and "Wine's desktop" open no window, and the rest open small ones
for a few seconds each. Names limit it to matching cases.
Prints one line per case:

    PASS
    FAIL
    KNOWN        a limitation of a ready-made engine that we already know about
    KNOWN-CRASH  the run hit the known Wine 11.23 crash, so it proved nothing

Exits 0 if nothing failed, 1 if something did, and 2 if nothing failed but the
known crash stopped a case from being checked. Nothing is retried.
"""
import argparse
import contextlib
import json
import os
import runpy
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tests/harness"))
import faults  # noqa: E402
import png  # noqa: E402

GAME_TEST = str(ROOT / "tools/game-test")
CACHE = Path(os.environ.get("BMA_CACHE") or Path.home() / "Library/Caches/brokemyarm")
TOOLCHAIN = CACHE / "toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin"
DEFAULT_ENGINE = "prebuilt-wine-11.23-dxmt-0.81"
OLD_ENGINE = "prebuilt-wine-8.16-3shain-dxmt-0.81"

BACKGROUND, BACKGROUND2 = (0x20, 0x40, 0xC0), (0x80, 0x20, 0x80)
ORANGE, GREEN = (0xFF, 0x80, 0x00), (0x00, 0xC8, 0x64)

# name: (source, libraries, bitnesses)
PROGRAMS = {
    "d3d8": ("window_d3d8.c", ["-ld3d8"], (32,)),
    "d3d9": ("window_d3d9.c", ["-ldxguid"], (32, 64)),
    "d3d10": ("window_d3d10.c", ["-ld3d10", "-ldxgi"], (32, 64)),
    "d3d11": ("window_d3d11.c", ["-ld3d11", "-ldxgi"], (32, 64)),
    "gdi": ("window_gdi.c", [], (32,)),
    "events": ("writes_events.c", ["-municode"], (32, 64)),
    "desktop": ("needs_desktop.c", [], (64,)),
    "pad": ("shows_pad.c", ["-lxinput1_3"], (32, 64)),
    "port": ("asks_port.c", ["-lws2_32"], (32,)),
}


class Failed(Exception):
    pass


class Known(Exception):
    pass


class KnownCrash(Exception):
    pass


def check(condition, message):
    if not condition:
        raise Failed(message)


# ---- the crash matcher, without Wine --------------------------------------------


def trace(offset, target, module="wow64cpu.dll", access=0, code="c0000005"):
    lines = [
        f"0154:0158:trace:seh:dispatch_exception code={code} (X) flags=0 addr=000000007B9F0000 ({module}+{offset:08X})",
        f"0154:0158:trace:seh:dispatch_exception  info[0]={access:016X}",
        f"0154:0158:trace:seh:dispatch_exception  info[1]={target:016X}",
    ]
    return [(line + "\n").encode() for line in lines]


def matcher_case(lines, expected, known_build=True):
    def run(_):
        watch = faults.Watch(Path("/nonexistent"), Path("/nonexistent"), os.devnull, False)
        watch.known_build = known_build
        for line in lines:
            watch.feed(line)
        found = watch.known_issue(watch.fault_of(0x154)) is not None
        check(found == expected, f"matched={found}, expected {expected}")

    return run


# ---- running programs ---------------------------------------------------------


class Suite:
    def __init__(self, engine, work):
        self.engine = engine
        self.work = work
        self.bin = work / "bin"
        self.name = engine.name

    def build(self):
        self.bin.mkdir()
        for name, (source, libraries, bitnesses) in PROGRAMS.items():
            for bits in bitnesses:
                arch = {32: "i686", 64: "x86_64"}[bits]
                subprocess.run(
                    [str(TOOLCHAIN / f"{arch}-w64-mingw32-clang"), "-O2", "-o", str(self.bin / f"{name}-{bits}.exe"),
                     str(ROOT / "tests/programs" / source), *libraries, "-luuid", "-luser32", "-lgdi32"],
                    check=True,
                )
        self.answers = self.work / "a helper" / "answers"  # not in `bin`, and with a space
        self.answers.parent.mkdir()
        subprocess.run(["/usr/bin/clang", "-O2", "-o", str(self.answers), str(ROOT / "tests/programs/answers_port.c")], check=True)

    def command(self, out, program, args, options):
        return [GAME_TEST, "run", "--engine", str(self.engine), "--read", str(self.bin), "--out", str(out),
                "--time-limit", "30", *options, "--", str(self.bin / f"{program}.exe"), *args]

    def run(self, program, args=(), options=(), expect_exit=0):
        out = Path(tempfile.mkdtemp(prefix=f"{program}-", dir=self.work))
        result = subprocess.run(self.command(out, program, args, options), stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, universal_newlines=True, timeout=400)
        return self.finish(program, out, result.returncode, result.stdout, expect_exit)

    def finish(self, program, out, code, output, expect_exit):
        report_path = out / "report.json"
        check(report_path.exists(), f"no report, exit {code}:\n{output}")
        report = json.loads(report_path.read_text())
        report["output"] = (out / "output.log").read_text(errors="replace")
        report["helper"] = (out / "helper.log").read_text(errors="replace") if (out / "helper.log").exists() else ""
        self.known_limits(program, report, out)
        crashes = [report["outcome"]] + report["harness_faults"]
        for crash in crashes:
            if "known_issue" in crash:
                raise KnownCrash(crash["known_issue"])
        check(code == expect_exit, f"exit {code}, expected {expect_exit}:\n{output}")
        check(not Path(report["run_dir"]).exists(), "the temporary prefix is still there")
        check(not any("left behind" in w for w in report["warnings"]), "Wine processes were left behind")
        return report

    def known_limits(self, program, report, out):
        api, bits = program.split("-")[0], program.split("-")[1]
        log = (out / "output.log").read_text(errors="replace") if (out / "output.log").exists() else ""
        if self.name == DEFAULT_ENGINE and api in ("d3d10", "d3d11"):
            if "no exported symbols needed by DXMT" in log:
                raise Known("DXMT can't draw in a window with this Wine")
        if self.name == OLD_ENGINE and api in ("d3d8", "d3d9") and bits == "32":
            if report["outcome"]["state"] == "crashed" and not report["graphics"]["apis"]:
                raise Known("32-bit Direct3D 9 and older crashes at startup with this Wine")


def picture_of(report, label=None, source="frame"):
    found = [p for p in report["pictures"] if p["source"] == source and label in (None, p["label"])]
    check(found, f"no {source} picture {label or ''}: {report['pictures']} {report['warnings']}")
    return png.read(found[0]["path"]), found[0]


def check_pattern(picture, background=BACKGROUND, blocks=True):
    check((picture.width, picture.height) == (320, 240), f"size {picture.width}x{picture.height}")
    expected = {(2, 2): background, (160, 120): background, (317, 237): background,
                (316, 2): background, (2, 236): background}
    if blocks:
        expected.update({(17, 17): ORANGE, (94, 62): ORANGE, (225, 177): GREEN, (302, 222): GREEN,
                         (264, 40): background, (56, 200): background})
    for (x, y), colour in expected.items():
        found = picture.pixel(x, y)
        check(max(abs(a - b) for a, b in zip(found, colour)) <= 1, f"pixel {x},{y} is {found}, not {colour}")


# ---- what a program can do to its run directory, without Wine --------------------


def load_game_test():
    return runpy.run_path(GAME_TEST, run_name="game_test")


def contents(folder):
    return {p.name: p.read_bytes() for p in folder.iterdir()}


def swapped_session(suite):
    game_test = load_game_test()
    base = Path(tempfile.mkdtemp(prefix="swap-", dir=suite.work)).resolve()
    run_dir, victim, out = base / "run", base / "victim", base / "out"
    for folder in (run_dir, victim, out):
        folder.mkdir()
    (victim / "secret.log").write_text("not for the report\n")
    (victim / "events.log").write_text('{"event":"time_limit"}\n')
    before = contents(victim)

    run = game_test["Run"](argparse.Namespace(shots_ms=[]))
    run.out = out
    run.open_session(run_dir)
    run.session.rename(run_dir / "moved")
    run.session.symlink_to(victim)
    (out / "request").touch()
    run.forward_requests()
    run.poll_events()
    run.collect_logs()
    run.close_session(intact=True)

    check(contents(victim) == before, f"the other folder was changed: {sorted(contents(victim))}")
    check(not run.events, f"read events from the other folder: {run.events}")
    check(not list(out.iterdir()), f"reached the report: {[p.name for p in out.iterdir()]}")
    check((run_dir / "moved/request").read_text() == "1", "the request didn't go to the harness's own folder")


@contextlib.contextmanager
def fake_server(prefix, on_interrupt=signal.SIG_DFL):
    """A process that has a prefix's lock file open, as its Wine server does."""
    info = prefix.stat()
    folder = Path(f"/private/tmp/.wine-{os.getuid()}/server-{info.st_dev:x}-{info.st_ino:x}")
    folder.mkdir(mode=0o700, parents=True)
    process = None
    try:
        process = subprocess.Popen(["/bin/sh", "-c", 'exec 3>"$0"; echo ready; exec sleep 100', str(folder / "lock")],
                                   stdout=subprocess.PIPE, preexec_fn=lambda: signal.signal(signal.SIGINT, on_interrupt))
        process.stdout.readline()
        yield process, folder
    finally:
        if process:
            process.kill()
            process.wait()
        shutil.rmtree(folder, ignore_errors=True)


def already_dead(suite):
    game_test = load_game_test()
    base = Path(tempfile.mkdtemp(prefix="dead-", dir=suite.work)).resolve()
    (base / "run").mkdir()
    prefix = game_test["Prefix"](base / "run")
    # Dead but not yet waited for, as when Wine exits just as it's being stopped.
    process = subprocess.Popen(["/usr/bin/true"], start_new_session=True)
    time.sleep(0.5)
    process.poll = lambda: None
    with fake_server(prefix.path) as (server, _):
        game_test["stop_wine"](base / "engine", prefix, process, gently=False)
        check(server.wait(5) == -signal.SIGINT, "the cleanup didn't finish")


def stuck_server(suite):
    game_test = load_game_test()
    base = Path(tempfile.mkdtemp(prefix="stuck-", dir=suite.work)).resolve()
    (base / "run").mkdir()
    prefix = game_test["Prefix"](base / "run")
    with fake_server(prefix.path, signal.SIG_IGN) as (server, _):
        game_test["stop_wine"](base / "engine", prefix, None, gently=False)
        check(server.wait(5) == -signal.SIGKILL, "a server that doesn't react wasn't killed")


def swapped_prefix(suite):
    game_test = load_game_test()
    base = Path(tempfile.mkdtemp(prefix="swap-", dir=suite.work)).resolve()
    engine, victim = base / "engine", base / "victim"
    (victim / "prefix").mkdir(parents=True)

    def start(name):
        (base / name).mkdir()
        return game_test["Prefix"](base / name)

    def check_left_alone(prefix, server, what):
        _, intact = game_test["stop_wine"](engine, prefix, None, gently=False)
        time.sleep(0.5)
        check(not intact and server.poll() is None, f"{what}: the other prefix's server was stopped")

    prefix = start("untouched")
    with fake_server(prefix.path) as (server, _):
        check(game_test["stop_wine"](engine, prefix, None, gently=False)[1] and server.wait(5) == -signal.SIGINT,
              "the server of an untouched prefix wasn't stopped")

    # A link to another prefix, which has a Wine server of its own.
    with fake_server(victim) as (server, theirs):
        prefix = start("linked")
        prefix.path.rmdir()
        prefix.path.symlink_to(victim)
        check_left_alone(prefix, server, "a linked prefix")
        game_test["remove_run_dir"](prefix, False)
        check(theirs.is_dir(), "the other prefix's server folder was deleted")
        check(victim.is_dir() and not prefix.run_dir.exists(), "the wrong folder was deleted")

        # A lock file in the server's folder that points at another server's.
        prefix = start("lock")
        prefix.server.mkdir()
        try:
            (prefix.server / "lock").symlink_to(theirs / "lock")
            check_left_alone(prefix, server, "a linked lock file")
        finally:
            shutil.rmtree(prefix.server)

    # The run directory itself replaced by a link.
    with fake_server(victim / "prefix") as (server, _):
        prefix = start("whole")
        prefix.path.rmdir()
        prefix.run_dir.rmdir()
        prefix.run_dir.symlink_to(victim)
        check_left_alone(prefix, server, "a linked run directory")
        game_test["remove_run_dir"](prefix, False)
        check((victim / "prefix").is_dir(), "deleted through the link")


def linked_run_dir(suite):
    base = Path(tempfile.mkdtemp(prefix="swap-", dir=suite.work)).resolve()
    (base / "target").mkdir()
    (base / "link").symlink_to(base / "target")
    result = subprocess.run(
        [GAME_TEST, "run", "--engine", str(suite.engine), "--run-dir", str(base / "link"),
         "--out", str(base / "out"), "--", "cmd"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, timeout=60)
    check(result.returncode == 3 and "is a link" in result.stdout, f"{result.returncode}: {result.stdout}")
    check(not list((base / "target").iterdir()), "something was written through the link")


# ---- the cases ------------------------------------------------------------------


def frame_case(program, api, args=(), blocks=True):
    def run(suite):
        report = suite.run(program, ["--seconds", "3", *args], ["--shot-at", "1.5"])
        picture, info = picture_of(report, "t1500ms")
        check(info["api"] == api, f"captured {info['api']}")
        check_pattern(picture, blocks=blocks)
        check(report["graphics"]["apis"] == [api], f"apis {report['graphics']['apis']}")
        check(sum(f["count"] for f in report["graphics"]["frames"]) > 30, "hardly any frames")

    return run


def timed(suite):
    # The program counts from when its window is ready, and the shots from when it
    # was launched, so leave several seconds for a slow start.
    report = suite.run("d3d9-64", ["--seconds", "10", "--switch-at", "4"], ["--shot-at", "1,8"])
    check_pattern(picture_of(report, "t1000ms")[0], BACKGROUND)
    check_pattern(picture_of(report, "t8000ms")[0], BACKGROUND2)


def request_case(launcher=()):
    def run(suite):
        out = Path(tempfile.mkdtemp(prefix="request-", dir=suite.work))
        command = suite.command(out, "d3d9-64", ["--seconds", "60"], [])
        if launcher:  # such as explorer, which starts the program in a desktop of its own
            at = command.index("--") + 1
            command[at:] = [*launcher, "Z:" + command[at].replace("/", "\\"), *command[at + 1:]]
        run = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               universal_newlines=True)

        def frame_on_request():
            # Asked before the first frame, the answer is a picture of the window.
            for _ in range(4):
                shot = subprocess.run([GAME_TEST, "shot", str(out)], stdout=subprocess.PIPE,
                                      universal_newlines=True, timeout=100)
                frames = [p for p in shot.stdout.split() if p.endswith("-d3d9.png")]
                if frames:
                    return frames[0]
                check(shot.returncode == 0, f"no picture on request: {shot.stdout}")
                time.sleep(2)
            raise Failed("only pictures of the window, none of a frame")

        try:
            time.sleep(1)  # so the first request comes while Wine is still starting
            first, second = frame_on_request(), frame_on_request()
            check(first != second, "the second request got no picture of its own")
            check_pattern(png.read(second))
            check(not (out / "report.json").exists(), "the run ended before the pictures were asked for")
        finally:
            run.terminate()
            output = run.communicate(timeout=120)[0]
        report = json.loads((out / "report.json").read_text())
        check(report["outcome"]["state"] == "interrupted", f"{report['outcome']}\n{output}")
        check(not Path(report["run_dir"]).exists(), "the temporary prefix is still there")

    return run


def desktop_start(suite):
    """A launcher that waits for its child must still answer it, or the child is late."""
    out = Path(tempfile.mkdtemp(prefix="desktop-", dir=suite.work))
    command = suite.command(out, "d3d9-32", ["--seconds", "2"], [])
    at = command.index("--") + 1
    command[at:] = ["explorer", "/desktop=TEST-do-not-play,640x480", "Z:" + command[at].replace("/", "\\"), *command[at + 1:]]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, timeout=400)
    suite.finish("d3d9-32", out, result.returncode, result.stdout, 0)
    # Other events can hold text from the program, which needn't be valid UTF-8.
    started = []
    for line in (out / "events.log").read_bytes().split(b"\n"):
        if line.startswith(b'{"event":"process"') and b"d3d9-32.exe" in line:
            started.append(json.loads(line.decode("utf-8", "replace"))["at_ms"])
    check(started and started[0] < 8000, f"the program started late: {started}")


def window_only(suite):
    report = suite.run("gdi-32", ["--seconds", "4"], ["--shot-at", "2"])
    picture, _ = picture_of(report, "t2000ms", source="window")
    check(picture.summary()["colours"] > 2, "the window picture is blank")
    text = " ".join(t for w in report["windows"] for t in w["text"])
    check("disc in drive D:" in text, f"message box text missing: {report['windows']}")


def child_case(parent_bits, child_bits):
    def run(suite):
        # Wine 8.16 can't run a 32-bit Direct3D 9 child, so use Direct3D 11 there.
        api = "d3d11" if suite.name == OLD_ENGINE else "d3d9"
        parent, child = f"d3d9-{parent_bits}", f"{api}-{child_bits}"
        other = "Z:" + str(suite.bin / f"{child}.exe").replace("/", "\\")
        report = suite.run(parent, ["--spawn", other, "--seconds", "3"], ["--shot-at", "2"])
        picture, info = picture_of(report, "t2000ms")
        check_pattern(picture)
        pids = {p["pid"]: p for p in report["processes"]}
        check(pids[info["pid"]].get("bits") == child_bits, f"captured the wrong process: {pids}")
        check(not pids[info["pid"]].get("main"), "captured the parent")

    return run


def events_case(bits):
    return lambda suite: suite.run(f"events-{bits}")


def pad_case(bits):
    def run(suite):
        # Two steps are due before the program asks for the first time, and two at the same time.
        steps = ["0:tap:B", "0:down:LB", "3:down:RT", "3:set:LX=-0.5", "3.5:up:RT", "3.6:up:LB", "4:set:LX=0", "4.5:tap:START"]
        report = suite.run(f"pad-{bits}", options=[text for step in steps for text in ("--pad", step)])
        wanted = ["controller 0: 0"] + [f"controller {n}: 1167" for n in (1, 2, 3)] + [
            f"buttons {buttons} triggers 0 {trigger} sticks {stick} 0 0 0 changed 1"
            for buttons, trigger, stick in (("2000", 0, 0), ("0000", 0, 0), ("0100", 0, 0), ("0100", 255, 0), ("0100", 255, -16383),
                                            ("0100", 0, -16383), ("0000", 0, -16383), ("0000", 0, 0), ("0010", 0, 0), ("0000", 0, 0))]
        found = [line for line in report["output"].splitlines() if line.startswith(("controller", "buttons"))]
        check(found == wanted, "found instead:\n" + "\n".join(found))
        given = [(step["due_ms"], step["what"], step["control"], step["value"]) for step in report["pad"]]
        check(given == [(0, "tap", "B", 1), (0, "down", "LB", 1), (3000, "down", "RT", 1), (3000, "set", "LX", -0.5),
                        (3500, "up", "RT", 0), (3600, "up", "LB", 0), (4000, "set", "LX", 0), (4500, "tap", "START", 1)],
              f"in the report: {given}")
        late = [step["at_ms"] - step["due_ms"] for step in report["pad"][2:]]
        check(max(late) < 1000, f"late by {late} ms")
        check(not report["warnings"], f"warnings: {report['warnings']}")

    return run


def pad_in_window(suite):
    report = suite.run("d3d9-64", ["--until-a", "--seconds", "20"], ["--desktop", "640x480", "--pad", "2:tap:A"])
    check(not report["warnings"], f"warnings: {report['warnings']}")
    check(report["pad"][0]["at_ms"] < 5000, f"late: {report['pad']}")


def no_pad(suite):
    """Not even a real one that is on."""
    report = suite.run("pad-32")
    for n in range(4):
        check(f"controller {n}: 1167" in report["output"], report["output"])


def standing_still(bits):
    """The program stands still for six seconds, and its own time does too."""
    def run(suite):
        # As in `timed`, leave several seconds for a slow start.
        report = suite.run(f"d3d9-{bits}", ["--pause-at", "2", "--pause-for", "6", "--switch-at", "7.5", "--until-a", "--seconds", "20"],
                           ["--desktop", "640x480", "--longest-frame", "300", "--shot-at", "1,7.5,7.6,13", "--key", "7.6:tap:F5",
                            "--pad", "14:tap:A"])
        check(not report["warnings"], f"warnings: {report['warnings']}")
        pictures = report["pictures"]
        check([p["label"] for p in pictures] == ["t1000ms", "t7500ms", "t7600ms", "t13000ms"], f"pictures: {pictures}")
        for picture, background in zip(pictures, (BACKGROUND, BACKGROUND, BACKGROUND, BACKGROUND2)):
            check_pattern(picture_of(report, picture["label"])[0], background)
        check(pictures[0]["at_ms"] - pictures[0]["clock_ms"] < 500, f"not on time before the pause: {pictures[0]}")
        for step, due in [*zip(pictures[1:], (7500, 7600, 13000)), (report["keys"][0], 7600), (report["pad"][0], 14000)]:
            check(0 <= step["clock_ms"] - due < 1000, f"not on time after it: {step}")
            check(5500 < step["at_ms"] - step["clock_ms"] < 7500, f"the pause didn't count as 300 ms: {step}")

    return run


def first_frame(suite):
    """However long the start took, it's 20 s at the first frame, so 21 s come one second later."""
    report = suite.run("d3d9-64", ["--seconds", "4"], ["--longest-frame", "1000", "--first-frame-at", "20000", "--shot-at", "21"])
    picture_of(report, "t21000ms")
    picture = report["pictures"][0]
    check(0 <= picture["clock_ms"] - 21000 < 1000 and picture["at_ms"] < 15000, f"{picture}")


def hang_with_clock(suite):
    report = suite.run("d3d9-64", ["--hang-at", "1"], ["--time-limit", "8", "--longest-frame", "300", "--shot-at", "5"], expect_exit=2)
    check(report["outcome"]["state"] == "time_limit", f"{report['outcome']}")
    check(not report["pictures"] and report["warnings"] == ["no picture at 5 s"], f"{report['pictures']} {report['warnings']}")


def udp_port(suite):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as listener:
        listener.bind(("127.0.0.1", 0))
        port = str(listener.getsockname()[1])

        def answer():
            with contextlib.suppress(OSError):  # closed at the end
                while True:
                    data, who = listener.recvfrom(100)
                    listener.sendto(b"you said " + data, who)

        threading.Thread(target=answer, daemon=True).start()
        report = suite.run("port-32", [port], ["--udp-port", port])
        check("answer: you said hello" in report["output"], report["output"])
        report = suite.run("port-32", [port], expect_exit=1)
        check("error 10013" in report["output"], report["output"])


def helper(suite):
    """It answers at the second of two ports, and ends after the program. The next one can't
    have its port, which the run says, and the program then has nobody to talk to."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as taken, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as free:
        for one in (taken, free):
            one.bind(("127.0.0.1", 0))
        closed, port = (str(one.getsockname()[1]) for one in (taken, free))
        free.close()
        options = ["--udp-port", closed, "--udp-port", port, "--helper"]
        report = suite.run("port-32", [port], [*options, f"'{suite.answers}' {port}"])
        check("answer: you said hello" in report["output"], report["output"])
        check(report["helper"] == f"waiting at {port}\ngot: hello\nmy input has ended\n", report["helper"])
        check(not report["warnings"], f"{report['warnings']}")
        report = suite.run("port-32", [port], [*options, f"'{suite.answers}' {closed}"], expect_exit=1)
        check("Address already in use" in report["helper"], report["helper"])
        check(report["warnings"] == ["the helper ended before the program did, with code 2; see helper.log"], f"{report['warnings']}")
    running = subprocess.run(["/usr/bin/pgrep", "-f", str(suite.answers)], stdout=subprocess.PIPE, universal_newlines=True).stdout
    check(not running, f"still running: {running}")


def desktop_stays(suite):
    run_dir = suite.work / "kept"
    for what in ("in a new prefix", "in the same prefix again"):
        out = Path(tempfile.mkdtemp(prefix="desktop-", dir=suite.work))
        result = subprocess.run(suite.command(out, "desktop-64", [], ["--run-dir", str(run_dir)]), stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, universal_newlines=True, timeout=400)
        check(result.returncode == 0, f"exit {result.returncode} {what}:\n{result.stdout}")


def exit_code(suite):
    report = suite.run("d3d9-64", ["--seconds", "1", "--exit-code", "7"], expect_exit=1)
    check(report["outcome"] == {"state": "exited", "exit_code": 7}, f"{report['outcome']}")


def crash(suite):
    report = suite.run("d3d9-64", ["--crash-at", "1"], expect_exit=1)
    outcome = report["outcome"]
    check(outcome["state"] == "crashed", f"{outcome}")
    fault = outcome.get("fault", {})
    check(fault.get("code") == "0xC0000005" and fault.get("access") == "writing" and fault.get("target") == "0x0",
          f"fault {fault}")
    if fault.get("module") != "d3d9-64.exe" or not fault.get("offset"):
        raise Failed(f"the fault doesn't name the program: {fault}")


def hang(suite):
    report = suite.run("d3d9-64", ["--hang-at", "1"], ["--time-limit", "6"], expect_exit=2)
    check(report["outcome"]["state"] == "time_limit", f"{report['outcome']}")


def missing(suite):
    out = Path(tempfile.mkdtemp(prefix="missing-", dir=suite.work))
    result = subprocess.run(
        [GAME_TEST, "run", "--engine", str(suite.engine), "--out", str(out), "--", "C:\\no-such-program.exe"],
        stdout=subprocess.PIPE, universal_newlines=True, timeout=400)
    check(result.returncode == 3, f"exit {result.returncode}:\n{result.stdout}")
    report = json.loads((out / "report.json").read_text())
    check(report["outcome"]["state"] == "did_not_start", f"{report['outcome']}")


CASES = [
    ("matcher: 0x1135 signature", matcher_case(trace(0x1135, 0x2EC5), True)),
    ("matcher: 0x1239 signature", matcher_case(trace(0x1239, 0x2DC1), True)),
    ("matcher: signature then unwind failure",
     matcher_case(trace(0x1239, 0x2DC1) + trace(0x1FD06, 0, "ntdll.dll", code="c0000029"), True)),
    ("matcher: addresses swapped", matcher_case(trace(0x1135, 0x2DC1), False)),
    ("matcher: other offset", matcher_case(trace(0x1240, 0x2DC1), False)),
    ("matcher: other module", matcher_case(trace(0x1239, 0x2DC1, "opengl32.dll"), False)),
    ("matcher: a write", matcher_case(trace(0x1239, 0x2DC1, access=1), False)),
    ("matcher: other Wine build", matcher_case(trace(0x1239, 0x2DC1), False, known_build=False)),
    ("folders: harness folder swapped for a link", swapped_session),
    ("folders: prefix or run directory swapped for a link", swapped_prefix),
    ("folders: run directory given as a link", linked_run_dir),
    ("stopping a program that has just died", already_dead),
    ("stopping a Wine server that doesn't react", stuck_server),
    ("d3d8 32-bit", frame_case("d3d8-32", "d3d8")),
    ("d3d9 32-bit", frame_case("d3d9-32", "d3d9")),
    ("d3d9 64-bit", frame_case("d3d9-64", "d3d9")),
    ("d3d9 32-bit multisampled", frame_case("d3d9-32", "d3d9", ["--msaa"])),
    ("d3d9 64-bit Ex", frame_case("d3d9-64", "d3d9", ["--ex"])),
    ("d3d10 32-bit", frame_case("d3d10-32", "d3d10")),
    ("d3d10 64-bit", frame_case("d3d10-64", "d3d10")),
    ("d3d11 32-bit", frame_case("d3d11-32", "d3d11")),
    ("d3d11 64-bit", frame_case("d3d11-64", "d3d11")),
    ("d3d11 64-bit flip model", frame_case("d3d11-64", "d3d11", ["--factory"])),
    ("d3d11 64-bit multisampled", frame_case("d3d11-64", "d3d11", ["--msaa"], blocks=False)),
    ("pictures at set times", timed),
    ("picture on request", request_case()),
    ("picture on request, started by explorer",
     request_case(["explorer", "/desktop=TEST-do-not-play,640x480"])),
    ("a program in a Wine desktop starts at once", desktop_start),
    ("window picture and dialog text", window_only),
    ("child process, 32 to 64-bit", child_case(32, 64)),
    ("child process, 64 to 32-bit", child_case(64, 32)),
    ("events from several threads and programs at once, 32-bit", events_case(32)),
    ("events from several threads and programs at once, 64-bit", events_case(64)),
    ("a made-up controller, 32-bit", pad_case(32)),
    ("a made-up controller, 64-bit", pad_case(64)),
    ("no controller unless one is made up", no_pad),
    ("a window that has to be in front for a controller", pad_in_window),
    ("steps that wait while a program stands still, 32-bit", standing_still(32)),
    ("steps that wait while a program stands still, 64-bit", standing_still(64)),
    ("steps that wait for a program's first frame", first_frame),
    ("steps that wait for a program that hangs", hang_with_clock),
    ("one UDP port on this Mac, and no network without it", udp_port),
    ("a helper that waits at a port and ends with the program", helper),
    ("a program has ended although Wine's desktop stays", desktop_stays),
    ("exit code", exit_code),
    ("crash", crash),
    ("hang", hang),
    ("program that doesn't exist", missing),
]


def main():
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        print(__doc__, file=sys.stderr)
        return 64
    engine = Path(sys.argv[1]).resolve()
    wanted = sys.argv[2:]
    CACHE.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="capture-test-", dir=CACHE))
    suite = Suite(engine, work)
    counts = {"PASS": 0, "FAIL": 0, "KNOWN": 0, "KNOWN-CRASH": 0}
    try:
        suite.build()
        for name, case in CASES:
            if wanted and not any(w in name for w in wanted):
                continue
            detail = ""
            try:
                case(suite)
                result = "PASS"
            except Known as reason:
                result, detail = "KNOWN", str(reason)
            except KnownCrash as reason:
                result, detail = "KNOWN-CRASH", str(reason)
            except (Failed, subprocess.TimeoutExpired, OSError, ValueError, KeyError) as reason:
                result, detail = "FAIL", f"{type(reason).__name__}: {reason}"
            counts[result] += 1
            lines = detail.splitlines()
            print(f"{result:<6} {name}" + (f": {lines[0]}" if lines else ""), flush=True)
            for line in lines[1:]:
                print(f"       {line}")
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(", ".join(f"{n} {k}" for k, n in counts.items()))
    return 1 if counts["FAIL"] else 2 if counts["KNOWN-CRASH"] else 0


if __name__ == "__main__":
    sys.exit(main())
