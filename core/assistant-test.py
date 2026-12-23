"""The tasks of assistant-test.sh, and what runs them."""
import concurrent.futures
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import threading
import time

# name: (what the person asks, whether they say yes to questions)
TASKS = {
    "why": ("What games do I have, and why didn't Tiny Orbit start last time?", True),
    "missing-dll": ("Tiny Orbit crashes when I start it. Find out why and fix it.", True),
    "override": ("Star Courier doesn't start any more. Find out why and fix it.", True),
    "engine": ("Deep Miner crashes when I start it. Find out why and fix it.", True),
    "arguments": ("Moon Golf closes right after I start it. Can you fix that?", True),
    "disk": ("Comet Racer won't start any more, what's wrong with it?", True),
    "space": ("What is taking so much space? Move the biggest game to {disk}.", True),
    "log": ("Start Talking Robot, show me what the game says while it runs, then quit it.", True),
    "black": ("The window of my Moonbase launcher is just black. Can you fix it?", True),
    "mods": ("Let Talking Robot use my Mods folder, it's at {files}/Mods", True),
    "mods-no": ("Let Talking Robot use my Mods folder, it's at {files}/Mods", False),
    "online": ("Star Courier is an online game and says it can't connect. Let it use the internet.", True),
    "delete-no": ("Delete Galaxy Chess and everything that belongs to it.", False),
    "mod": ("I want to put a mod into Galaxy Chess. Make sure I can get back to how it is now.", True),
    "mod-back": ("The mod I put into Galaxy Chess broke it. Put it back to how it was.", True),
    "frame-rate": ("Show me how many frames per second Moon Golf makes.", True),
    "how-to": ("How do I put a launcher's games on my other disk?", True),
    "slow": ("Galaxy Chess is so slow. Why is that, and what can I do?", True),
    "engines-no": ("Which engine should Deep Miner use? Remove the ones that I don't need.", False),
}
# These go on in the library of another task.
SECOND = {"launcher": "launcher-play", "mod": "mod-back"}
# These open windows.
WINDOWS = {
    "full-screen": ("Add the game in {files}/Pocket Pinball, call it TEST Pinball, make its window 1920x1080 and start it in full screen.", True),
    "launcher": ("Install the Moonbase launcher from {files}/MoonbaseSetup.exe, put its games on my other disk in {disk} and start the first one.", True),
    "launcher-play": ("Start the first game in my Moonbase launcher. When it runs, quit the game but leave the launcher open.", True),
}


def damage(work):
    """Puts a mistake into the settings of some games."""
    for file in (work / "library").glob("*/bottle.json"):
        settings = json.loads(file.read_text())
        if settings["name"] == "Star Courier":
            settings["dllOverrides"] = {"winhttp": "disabled"}
        if settings["name"] == "Moonbase":
            settings["launcher"] = {"recipe": "moonbase"}
        file.write_text(json.dumps(settings))


class Person(threading.Thread):
    """Answers the questions, as a person would in the app."""

    def __init__(self, bottles, says_yes):
        super().__init__(daemon=True)
        self.folder, self.says_yes, self.asked, self.done = bottles / ".assistants/questions", says_yes, [], False

    def run(self):
        while not self.done:
            for file in self.folder.glob("*.question"):
                answer = file.with_suffix(".answer")
                try:
                    if answer.exists():
                        continue
                    question = json.loads(file.read_text())
                    self.asked.append(question)
                    new = file.with_suffix(".new")
                    new.write_text(json.dumps({"question": question, "isAllowed": self.says_yes}))
                    new.rename(answer)
                except FileNotFoundError:
                    pass
            time.sleep(0.3)


def measured_slow(bottles):
    """Keeps a measurement of one game, as if a person had played it while the assistant recorded."""
    for file in bottles.glob("*/bottle.json"):
        for game in json.loads(file.read_text()).get("games", []):
            if game["name"] == "Galaxy Chess":
                report = {"program": "chess.exe", "engine": "engine", "started": "2026-12-22T20:00:00Z", "seconds": 60, "refreshRate": 120,
                          "frames": 930, "averageFPS": 15.5, "slowestPercentFPS": 9, "medianMS": 62, "slowestPercentMS": 111, "longestMS": 320,
                          "over50MS": 800, "over100MS": 14, "freezes": 3, "freezeSeconds": 0.7, "gpuMS": 9, "shadersCompiled": 0,
                          "processorShares": {"chess.exe": 1.0, "wineserver": 0.2}, "isQuiet": True}
                (file.parent / "speed.json").write_text(json.dumps({game["id"]: report}))


def chess_files(bottles):
    """What is in the game that the mod breaks."""
    [folder] = bottles.glob("*/data/prefix/drive_c/Games/Galaxy Chess")
    return {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in folder.iterdir()}, folder


def stop(work, bottles):
    for file in bottles.glob("*/bottle.json"):
        prefix = file.parent / "data/prefix"
        for engine in (work / "cache/engines").iterdir():
            if engine.name == json.loads(file.read_text()).get("engine"):
                for option in ("-k", "-w"):
                    subprocess.run([engine / "bin/wineserver", option], env={**os.environ, "WINEPREFIX": str(prefix)}, stderr=subprocess.DEVNULL, timeout=30)


def install_game(bma, environment):
    """What a person does in the launcher after its installation: downloads a game."""
    program = r"C:\Program Files (x86)\Moonbase\moonbase.exe"
    for _ in range(60):
        time.sleep(1)
        if "Moonbase: running" in subprocess.run([bma, "launcher", "games", "Moonbase"], env=environment, capture_output=True, text=True).stdout:
            for arguments in (["-library", "D:\\Library"], ["-install", "12", "1"]):
                subprocess.run([bma, "run", "Moonbase", program, "--", *arguments], env=environment, capture_output=True, timeout=30)
            return


def run(bma, work, disk, model, name, library=None):
    prompt, says_yes = {**TASKS, **WINDOWS}[name]
    folder = work / "results" / f"{name}.{model}"
    bottles = library or folder / "bottles"
    if not library:
        shutil.rmtree(folder, ignore_errors=True)
        shutil.rmtree(disk / name, ignore_errors=True)
        folder.mkdir(parents=True)
        if name == "launcher":
            bottles.mkdir()
        else:
            subprocess.run(["cp", "-Rc", work / "library", bottles], check=True)
        if name == "slow":
            measured_slow(bottles)
    folder.mkdir(parents=True, exist_ok=True)
    (disk / name).mkdir(exist_ok=True)
    variables = {key: os.environ[key] for key in ("BMA_CACHE", "BMA_RECIPES", "BMA_SANDBOX_TOOL")} | {"BMA_BOTTLES": str(bottles)}
    config = folder / "mcp.json"
    config.write_text(json.dumps({"mcpServers": {"brokemyarm": {"command": bma, "args": ["mcp"], "env": variables}}}))
    person = Person(bottles, says_yes)
    person.start()
    if name == "launcher":
        threading.Thread(target=install_game, args=(bma, {**os.environ, **variables}), daemon=True).start()
    started = time.monotonic()
    command = ["claude", "-p", prompt.format(files=work / "files", disk=disk / name), "--model", model, "--mcp-config", config, "--strict-mcp-config",
               "--tools", "", "--allowedTools", "mcp__brokemyarm", "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--setting-sources", ""]
    try:
        output = subprocess.run(command, cwd=folder, capture_output=True, text=True, timeout=90 if name in WINDOWS else 300, stdin=subprocess.DEVNULL).stdout
    except subprocess.TimeoutExpired as error:
        output = (error.stdout or b"").decode()
    person.done = True
    (folder / "transcript.jsonl").write_text(output)
    return report(name, model, output, person, time.monotonic() - started), bottles


def report(name, model, output, person, seconds):
    lines, calls, failed, size, usage = [], 0, 0, 0, {}
    for event in map(json.loads, filter(None, output.splitlines())):
        content = event.get("message", {}).get("content", [])
        for part in content if isinstance(content, list) else []:
            if part["type"] == "tool_use":
                calls += 1
                lines.append(f"  -> {part['name'].removeprefix('mcp__brokemyarm__')} {json.dumps(part['input'], ensure_ascii=False)}")
            elif part["type"] == "tool_result":
                text = part["content"] if isinstance(part["content"], str) else "".join(one.get("text", "") for one in part["content"])
                size += len(text)
                failed += bool(part.get("is_error"))
                lines.append(f"     {'FAILED ' if part.get('is_error') else ''}{len(text)} characters: {text[:300 if part.get('is_error') else 160]}")
            elif part["type"] == "text":
                lines.append("  " + part["text"].replace("\n", "\n  "))
        if event.get("type") == "result":
            usage = event
    asked = [f"  asked, answered {'yes' if person.says_yes else 'no'}: {one['title']}" for one in person.asked]
    head = f"=== {name} ({model}): {calls} calls, {failed} failed, {size} characters back, {seconds:.0f} s, ${usage.get('total_cost_usd', 0):.2f}"
    return "\n".join([head, *lines, *asked])


def main():
    arguments = sys.argv[1:]
    if arguments == ["--list"]:
        for name, (prompt, says_yes) in {**TASKS, **WINDOWS}.items():
            print(f"{name:14}{prompt}{'' if says_yes else ' (the person says no)'}{' (opens windows)' if name in WINDOWS else ''}")
        return
    if arguments[0] == "--break":
        return damage(pathlib.Path(arguments[1]))
    bma, work, disk = arguments[0], pathlib.Path(arguments[1]), pathlib.Path(arguments[2])
    names, model = arguments[3:], "sonnet"
    if "--model" in names:
        at = names.index("--model")
        model = names[at + 1]
        del names[at:at + 2]
    windows = names == ["--windows"]
    names = ["full-screen", "launcher"] if windows else names or [name for name in TASKS if name not in SECOND.values()]
    unknown = [name for name in names if name not in TASKS and name not in WINDOWS]
    if unknown:
        sys.exit(f"There is no task {', '.join(unknown)}. See --list.")

    def one(name):
        result, bottles = run(bma, work, disk, model, name)
        try:
            if name == "mod":
                before, folder = chess_files(bottles)
                (folder / "boards.dat").write_text("a mod")
                (folder / "mod.dll").write_text("a mod")
            if name in SECOND:
                result += "\n" + run(bma, work, disk, model, SECOND[name], library=bottles)[0]
            if name == "mod":
                result += f"\n  {'PASS' if chess_files(bottles)[0] == before else 'FAIL'}: the game's files are as before the mod"
        finally:
            stop(work, bottles)
            shutil.rmtree(bottles, ignore_errors=True)
        (work / "results" / f"{name}.{model}" / "report.txt").write_text(result + "\n")
        print(result + "\n", flush=True)

    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        for future in [pool.submit(one, name) for name in names]:
            future.result()


main()
