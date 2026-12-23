#!/usr/bin/python3
"""Tests how tools/speed-test compares runs. Needs no engine and opens no window."""
import contextlib
import io
import json
import random
import sys
import tempfile
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

sys.dont_write_bytecode = True
loader = SourceFileLoader("speed_test", str(Path(__file__).resolve().parent.parent / "tools/speed-test"))
speed_test = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(speed_test)

failed = False


def expect(what, is_true):
    global failed
    failed |= not is_true
    print(("PASS " if is_true else "FAIL ") + what)


def verdict(old, new, more_is_better=False):
    return speed_test.verdict(old, new, more_is_better)


expect("less time is better", verdict([10, 11, 10], [5, 5, 6]).startswith("better (-48%"))
expect("more time is worse", verdict([5, 5, 6], [10, 11, 10]).startswith("worse"))
expect("more frames are better", verdict([50, 51, 50], [59, 60, 60], True).startswith("better"))
expect("runs that overlap are no difference", verdict([10, 14, 11], [9, 12, 8]) == "no difference")
expect("a difference smaller than the spread is none", verdict([10, 15, 10], [15.1, 15.2, 15.3]) == "no difference")
expect("the same numbers are no difference", verdict([0, 0, 0], [0, 0, 0]) == "no difference")
expect("something that was zero has no percentage", verdict([0, 0, 0], [3, 3, 4]) == "worse")
expect("one run says nothing", verdict([10], [5]) == "one run says nothing")

chance = random.Random(1)
for runs, most in ((3, 0.06), (5, 0.005)):
    wrong = sum(verdict([chance.gauss(100, 5) for _ in range(runs)], [chance.gauss(100, 5) for _ in range(runs)]) != "no difference"
                for _ in range(20000)) / 20000
    expect(f"with {runs} runs of the same thing, chance looks like a difference in {wrong:.1%} of cases, at most {most:.1%}", wrong <= most)


def table(*sides):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        speed_test.describe([{"name": name, "runs": runs} for name, runs in sides])
    return out.getvalue()


def small(value, quiet=True, problem=None):
    return {"values": {"round-trip": [value, "us"]}, "isQuiet": quiet, "problem": problem, "disturbed": None if quiet else "3.0 cores"}


text = table(("old", [small(20), small(21)]), ("new", [small(5), small(5), small(99, problem="it crashed")]))
expect("a run with a problem doesn't count", "5.00 (5.00 to 5.00)" in text and "2 of 3" in text and "better (-76%)" in text)
expect("a quiet result has no warning", "WASN'T QUIET" not in text)
expect("a busy one says that it isn't a result", "THE MAC WASN'T QUIET in 1 runs" in table(("old", [small(20), small(21, quiet=False)])))
expect("no run that worked", "No run worked" in table(("old", [small(1, problem="it crashed")])))

with tempfile.TemporaryDirectory() as folder:
    paths = []
    for name, value in (("a", 20), ("b", 5)):
        paths.append(Path(folder) / f"{name}.json")
        paths[-1].write_text(json.dumps({"scene": "sync-32", "sides": [{"name": "engine", "runs": [small(value), small(value + 1)]}]}))
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        speed_test.compare(paths)
    expect("two results of the same scene", "better" in out.getvalue() and "didn't take turns" in out.getvalue())

quiet = speed_test.load("quiet-mac")
others = {(1, "backupd"): 2.0, (2, "mds"): 0.4}
quiet.seconds_unused = lambda: 70.0
expect("a test on a quiet Mac isn't disturbed", quiet.disturbance(1.2, others, 60) is None)
expect("other work disturbs it", quiet.disturbance(2.4, others, 60) == "2.4 processor cores did something else (backupd 2.0, mds 0.4)")
expect("somebody at the Mac disturbs it", quiet.disturbance(1.2, others, 80) == "somebody used the keyboard or mouse")
quiet.screen_locked, quiet.output = lambda: False, lambda *command: "0"
quiet.processor_times, quiet.time.sleep = lambda: ([0, 0, 0, 0], {}, set()), lambda seconds: None
expect("a speed test waits for somebody at the Mac", list(quiet.in_the_way()) == ["somebody used the keyboard or mouse 70 seconds ago"])
quiet.seconds_unused = lambda: 301.0
expect("and starts when they've been gone for five minutes", list(quiet.in_the_way()) == [])

# Ten seconds with two busy cores: one with the game, one with something in the background.
hertz = quiet.os.sysconf("SC_CLK_TCK")
worked, whole = 2 * 10 * hertz, quiet.os.cpu_count() * 10 * hertz
before = [0, 0, 0, 0], {(1, "game"): 5.0, (2, "ecosystemd"): 7.0}, set()
after = [worked, 0, whole - worked, 0], {(1, "game"): 15.0, (2, "ecosystemd"): 17.0}, {(2, "ecosystemd")}
busy, shares = quiet.cores_between(before, after)
expect("work in the background counts for a quarter", (round(busy, 2), {name: round(share, 2) for (_, name), share in shares.items()})
       == (1.25, {"game": 1.0, "ecosystemd": 0.25}))

sys.exit(failed)
