"""The client of mcp-test.sh: starts `bma mcp` and uses its tools."""
import json
import os
import pathlib
import subprocess
import sys
import time

GAME = {"game": "TEST do not play"}
BOTTLE = {"bottle": "TEST do not play"}


class Server:
    def __init__(self):
        self.process = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.last = 0

    def request(self, method, params):
        self.last += 1
        params = {**params, "_meta": {
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientInfo": {"name": "mcp-test", "version": "1"},
            "io.modelcontextprotocol/clientCapabilities": {}}}
        message = {"jsonrpc": "2.0", "id": self.last, "method": method, "params": params}
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()
        answer = json.loads(self.process.stdout.readline())
        assert answer["id"] == self.last, answer
        return answer["result"]

    def call(self, tool, arguments={}):
        started = time.monotonic()
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        assert time.monotonic() - started < 35, "a call took too long for some clients"
        text = result["content"][0]["text"]
        return text if result["isError"] else json.loads(text)

    def finish(self, tool, arguments):
        answer = self.call(tool, arguments)
        while isinstance(answer, dict) and answer.get("state") == "working":
            answer = self.call("wait_for_job", {"job": answer["job"]})
        return answer

    def close(self):
        self.process.stdin.close()
        return self.process.wait(timeout=10)


def say_yes():
    """Answers the question that waits for a person, as the app would. Returns its title."""
    folder = pathlib.Path(os.environ["BMA_BOTTLES"]) / ".assistants/questions"
    for _ in range(50):
        for file in folder.glob("*.question"):
            question = json.loads(file.read_text())
            # Complete before it has its name, because the server looks all the time.
            answer = file.with_suffix(".new")
            answer.write_text(json.dumps({"question": question, "isAllowed": True}))
            answer.rename(file.with_suffix(".answer"))
            return question["title"]
        time.sleep(0.2)
    return None


failed = False


def check(name, passed, answer):
    global failed
    failed |= not passed
    print(("PASS " if passed else "FAIL ") + name + ("" if passed else f": {answer}"), flush=True)


server = Server()
answer = server.request("server/discover", {})
check("discover", "2026-07-28" in answer["supportedVersions"], answer)
answer = server.call("get_game", GAME)
check("inspect a game", answer["program"]["type"] == "64-bit" and answer["state"] == "stopped", answer)

answer = server.call("play_game", {**GAME, "watch_seconds": 5})
check("play", answer["state"] == "working", answer)
answer = server.call("list_library")
check("it's running", answer["bottles"][0]["games"][0]["state"] == "running", answer)
answer = server.call("read_log", BOTTLE)
check("read its log", any("window.exe" in line for line in answer["started_with"]), answer)
check("the server ends when its client does", server.close() == 0, "")

server = Server()
answer = server.call("get_game", GAME)
check("the game carries on", answer["state"] == "running", answer)
# This server didn't start the game, so somebody may be playing it.
answer = server.call("stop_bottle", BOTTLE)
check("a person has to allow stopping it", answer["state"] == "working" and "person" in answer["now"], answer)
check("it still runs until then", server.call("get_game", GAME)["state"] == "running", "")
title = say_yes()
check("the question names the bottle", "TEST do not play" in str(title), title)
answer = server.finish("wait_for_job", {"job": answer["job"]})
check("stop", '"was_running": true' in json.dumps(answer) and server.call("get_game", GAME)["state"] == "stopped", answer)

answer = server.call("update_game", {**GAME, "program": "C:\\Games\\TEST do not play\\broken.exe"})
check("play another program", "broken.exe" in str(answer), answer)
answer = server.finish("play_game", GAME)
check("a crash is explained", '"ended": "crashed"' in json.dumps(answer) and "Unhandled" in json.dumps(answer), [answer, server.call("read_log", BOTTLE)])

server.call("update_game", {**GAME, "arguments": ["--seconds", "3"], "program": "C:\\Games\\TEST do not play\\window.exe"})
answer = server.finish("play_game", GAME)
check("repaired", '"ended": "ended' in json.dumps(answer), answer)

answer = server.call("set_sandbox", {**BOTTLE, "on": False})
check("a person has to allow turning off the sandbox", answer["state"] == "working" and "person" in answer["now"], answer)
server.process.terminate()
check("the server ends when it's told to", server.process.wait(timeout=10) == 0, "")
sys.exit(failed)
