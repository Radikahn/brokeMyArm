#!/usr/bin/python3
"""Reads what scale-run.sh printed and says whether the game's window was scaled
the way it should be. scale-test.sh calls this.

    scale-check.py OUTPUT DRAW WIDTH HEIGHT     a run in a Wine desktop of that size
    scale-check.py OUTPUT DRAW none             a run without a Wine desktop
    scale-check.py OUTPUT DRAW again            two starts in one prefix
    scale-check.py OUTPUT DRAW fullscreen       a start in full screen
    scale-check.py OUTPUT DRAW away WIDTH HEIGHT   the person turns to another app and comes back
"""
import re
import sys

failed = 0


def result(ok, what, detail=""):
    global failed
    failed += not ok
    print(("PASS  " if ok else "FAIL  ") + what + (f": {detail}" if detail and not ok else ""))


def near(a, b, by=1.01):
    return len(a) == len(b) and all(abs(x - y) <= by for x, y in zip(a, b))


def numbers(text):
    return [float(n) for n in re.findall(r"-?\d+(?:\.\d+)?", text)]


def letterbox(room, width, height):
    """The largest rectangle of the desktop's shape in the middle of `room`."""
    scale = min(room[2] / width, room[3] / height)
    w, h = width * scale, height * scale
    return [room[0] + (room[2] - w) / 2, room[1] + (room[3] - h) / 2, w, h]


def away(game, spy, width, height):
    """A game in exclusive full screen, while its person is in another app."""
    result("ACTIVATEAPP 0" not in game, "Windows doesn't tell the game that the person left")
    before = game.index("KEY-DOWN 87") if "KEY-DOWN 87" in game else 0
    changes = [line for line in game[before:] if line.startswith(("SIZE", "MOVED", "DISPLAYCHANGE", "SetFullscreenState"))]
    result(before and not changes, "the game stays in its full screen", "; ".join(changes) or "the key didn't arrive")
    windows = [line for line in spy if line.startswith("WINDOW game")]
    contents = [numbers(line.split("content", 1)[1])[:4] for line in windows]
    result(len(windows) == 4 and all(" style f " in line and " mini 0 " in line for line in windows) and
           all(near(content, contents[0]) for content in contents),
           "its window on the Mac stays as the person had it, and can still go to full screen", "; ".join(line[:150] for line in windows))

    keys = [line for line in game if line.startswith("KEY")]
    result(keys == ["KEY-DOWN 87", "KEY-UP 87", "KEY-DOWN 83", "KEY-UP 83"],
           "a key that was down comes up when the person leaves, and keys arrive again later", "; ".join(keys))

    holds = [line for line in spy if line.startswith("HOLD")]
    result(len(holds) == 4 and holds[0] == holds[2] == "HOLD none" and near(numbers(holds[1])[2:4], numbers(holds[3])[2:4]) and
           len(numbers(holds[1])) == 4, "the pointer is free while the person is away, and held again afterwards", "; ".join(holds))
    steps = [n for n, line in enumerate(spy) if line in ("STEP leave", "STEP back")]
    moves = [sum(line.startswith("WARP") for line in part) for part in (spy[steps[0]:steps[1]], spy[steps[1]:steps[2]], spy[steps[2]:])]
    result(moves[0] > 0 and moves[1] == 0 and moves[2] > 0, "the game can't move the pointer meanwhile, though it goes on trying", str(moves))
    start, end = next((n for n, line in enumerate(game) if line.startswith("KEY-UP 87")), 0), len(game)
    end = next((n for n, line in enumerate(game) if line.startswith("KEY-DOWN 83")), end)
    cursors = [numbers(line.split("cursor", 1)[1]) for line in game[start:end] if line.startswith("STATE")]
    result(cursors and all(near(cursor, [width / 2, height / 2]) for cursor in cursors),
           "and doesn't hear where it is", str(cursors))
    click = [numbers(line)[:2] for line in game if line.startswith("LEFT-DOWN")]
    result(len(click) == 1 and near(click[0], [width / 4, height / 4]), "a click arrives in the right place afterwards", str(click))


def main():
    out, draw = open(sys.argv[1], errors="replace").read(), sys.argv[2]
    game_text, _, spy_text = out.partition("== spy")
    game = [line.split(None, 1)[1] for line in game_text.splitlines() if re.match(r"\s*\d+\.\d+ ", line)]
    spy = spy_text.splitlines()

    if sys.argv[3] == "again":
        contents = [numbers(line.split("content", 1)[1])[:4] for line in spy if line.startswith("WINDOW game")]
        result(len(contents) == 2 and near(contents[0], [140, contents[0][1], 900, 600]), "the window was moved and resized", str(contents))
        result(len(contents) == 2 and near(*contents), "the next start puts it back there", str(contents))
        return
    if sys.argv[3] == "fullscreen":
        result("ENTERING-FULLSCREEN" in spy, "the window asks macOS for full screen by itself")
        return

    result(any(line.startswith("DONE") for line in game), "the game ran to its end")
    result("SCRIPT-DONE" in spy, "the test did all its steps")
    result(f"DRAWING {draw}" in game, f"the game draws with {draw}")

    if sys.argv[3] == "away":
        away(game, spy, int(sys.argv[4]), int(sys.argv[5]))
        return

    if sys.argv[3] == "none":
        window = next((line for line in spy if line.startswith("WINDOW game")), "")
        views = [line for line in spy if line.startswith("VIEW W")]
        result(" style 0 " in window, "outside a Wine desktop, the window keeps the frame Windows gave it", window)
        if views:
            n = numbers(views[0])
            result(near(n[4:8], [0, 0] + n[2:4]) and near(n[8:12], [0, 0] + n[2:4]), "and its content isn't scaled", views[0])
        else:
            result(False, "and its content isn't scaled", "no views in the dump")
        return

    width, height = int(sys.argv[3]), int(sys.argv[4])

    # ---- what Windows noticed ----
    sizes = [line for line in game if line.startswith(("SIZE", "MOVED", "DISPLAYCHANGE", "SYSCOMMAND"))]
    result(sizes == [f"SIZE {width} {height} kind 0", "MOVED 0 0"],
           "Windows never heard of a new size or position", "; ".join(sizes))
    states = [line for line in game if line.startswith("STATE")]
    wanted = f"window 0 0 {width} {height} client {width} {height} screen {width} {height}"
    result(states and all(wanted in line for line in states), "the game's window and screen stayed the same all along",
           next((line for line in states if wanted not in line), "no STATE lines"))

    # ---- where macOS put things, and what the pretend pointer did ----
    room = picture = None          # the window's content and the scaled desktop in it, on the screen
    held = False
    downs, ups, dumps, warps = [], [], 0, []
    label = ""
    for line in spy:
        if line.startswith("DUMP"):
            label = line.split()[1]
        elif line.startswith("WINDOW game"):
            n = numbers(line.split("content", 1)[1])
            room = n[:4]
            picture = letterbox(room, width, height)
            dumps += 1
            result(" style f " in line, f"{label}: the window has a title bar and can be resized", line[:120])
        elif line.startswith("VIEW W") and not line.startswith("VIEW  "):
            n = numbers(line)
            result(near(n[:4], picture), f"{label}: the content is {picture[2]:.0f}x{picture[3]:.0f} in a window of "
                   f"{room[2]:.0f}x{room[3]:.0f}, in the middle", f"wanted {picture}, got {n[:4]}")
            picture = n[:4]        # to the pixel, for the pointer
            result(near(n[8:12], [0, 0, width, height]), f"{label}: and still measures {width}x{height} inside", line)
        elif line.startswith("VIEW") and "WineMetalView" in line:
            result(draw == "d3d11" and near(numbers(line)[:4], picture), f"{label}: DXMT's Metal view covers it", line)
        elif line.startswith("OPENGL"):
            n = numbers(line)
            result(draw == "d3d9" and n[:3] == [width, height, 1] and near(n[3:7], picture),
                   f"{label}: OpenGL draws {width}x{height}, stretched over it", line)
        elif line.startswith("LAYER") and "CAMetalLayer" in line:
            result(f"drawable {width} {height}" in line, f"{label}: Metal draws {width}x{height}", line)
        elif line.startswith("LAYER NS") and draw == "gdi":
            result("contents IOSurface" in line, f"{label}: the GDI picture is in the scaled layer", line)
        elif line.startswith("HOLD"):
            if held:
                want = [picture[0] + picture[2] / 4, picture[1] + picture[3] / 4, picture[2] / 2, picture[3] / 2]
                result(near(numbers(line)[:4], want), f"{label}: the pointer is held in the middle of the picture, where the game asked",
                       f"wanted {want}, got {line}")
            else:
                result(line == "HOLD none", f"{label}: the pointer is free", line)
        elif line.startswith("CURSOR") and downs:
            # The game shows its own pointer once the pretend one has been over it.
            by = picture[2] / width
            result(near(numbers(line), [32 * by, 32 * by, 8 * by, 8 * by], 0.4), f"{label}: the pointer's picture is {by:.2f} times its size", line)
        elif line.startswith("WARP"):
            warps.append((numbers(line), [picture[0] + picture[2] / 2, picture[1] + picture[3] / 2]))
        elif line.startswith("SEND"):
            n = numbers(line)
            kind, at = int(n[0]), n[1:3]
            where = [(at[0] - picture[0]) * width / picture[2], (at[1] - picture[1]) * height / picture[3]]
            inside = 0 <= where[0] < width and 0 <= where[1] < height
            if held:
                where = [min(max(where[0], width // 4), width * 3 // 4 - 1), min(max(where[1], height // 4), height * 3 // 4 - 1)]
            if kind == 3:
                held = not held    # the game answers a right click by holding the pointer, or letting go
            elif kind == 1 and inside:
                downs.append(where)
            elif kind == 2 and (inside or held):
                ups.append(where)

    result(dumps >= 7, "the window was looked at in every size", f"{dumps} dumps")
    got_downs = [numbers(line)[:2] for line in game if line.startswith("LEFT-DOWN")]
    got_ups = [numbers(line)[:2] for line in game if line.startswith("LEFT-UP")]
    result(len(got_downs) == len(downs) and all(near(a, b) for a, b in zip(got_downs, downs)),
           f"{len(downs)} presses arrived at the right Windows position, and those on the bars didn't arrive",
           f"wanted {downs}, got {got_downs}")
    result(len(got_ups) == len(ups) and all(near(a, b) for a, b in zip(got_ups, ups)),
           "releases too, also after a drag and while the pointer is held", f"wanted {ups}, got {got_ups}")
    # Later moves are the driver's own, to keep the pointer inside when the window changes.
    result(warps and near(*warps[0]),
           "the game moved the pointer to its centre, which is the centre of the picture", str(warps))
    wheel = [numbers(line)[1:3] for line in game if line.startswith("WHEEL")]
    result(len(wheel) == 1 and near(wheel[0], [width / 2, height / 2]), "the wheel arrives at the right position", str(wheel))

    shots = [line for line in spy if line.startswith("SHOT")]
    for line in shots:
        colours = line.split("colours", 1)[1].split()
        if set(colours) <= {"000000", "dead00"}:
            print(f"SKIP  {line.split()[1]}: macOS has no picture of the window, because the display is off")
        else:
            # Orange block, green block, background, then two points that are on a bar or not.
            def close(got, want):
                return all(abs(int(got[i:i + 2], 16) - int(want[i:i + 2], 16)) <= 90 for i in (0, 2, 4))
            result(close(colours[0], "ff8000") and close(colours[1], "00c864") and close(colours[2], "2040c0"),
                   f"{line.split()[1]}: the picture on the screen has its blocks in the right places", line)


main()
sys.exit(1 if failed else 0)
