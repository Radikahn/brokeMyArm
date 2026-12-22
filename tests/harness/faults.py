"""Finds where a program crashed, from Wine's own exception trace.

The hook DLL can't do this: in a 32-bit program, a fault on Wine's 64-bit side
never reaches 32-bit code. With the pid, seh and loaddll debug channels on, Wine
prints every exception and every module it loads, which is what we read here.
"""
import hashlib
import os
import re
import struct
import sys
from pathlib import Path

DEBUG_CHANNELS = "+pid,+seh,+loaddll"
LOG_LIMIT = 64 * 1024 * 1024

# A bug in Wine 11.23 that makes 32-bit programs crash at random. The offsets
# only mean anything in the build they were seen in, so that build's
# wow64cpu.dll is matched by hash.
WOW64CPU_11_23 = "01d0291845a7c902c29a1cef9745211ec28141809612a30309affc5f9a532f2c"
# (offset in wow64cpu.dll, address it fails to read)
CRASH_SIGNATURES = ((0x1135, 0x2EC5), (0x1239, 0x2DC1))
KNOWN_CRASH = "the known Wine 11.23 crash of 32-bit programs in wow64cpu.dll"

NAMES = {
    0x80000003: "breakpoint",
    0xC0000005: "access violation",
    0xC0000006: "page load failed",
    0xC000001D: "illegal instruction",
    0xC0000025: "cannot continue after an exception",
    0xC0000026: "invalid exception disposition",
    0xC0000029: "failed while unwinding an exception",
    0xC000007B: "bad image format",
    0xC0000094: "divide by zero",
    0xC0000096: "privileged instruction",
    0xC00000FD: "stack overflow",
    0xC0000135: "a DLL is missing",
    0xC0000139: "a DLL lacks an entry point",
    0xC0000142: "a DLL failed to initialise",
    0xC0000409: "stack buffer overrun",
    0xE06D7363: "uncaught C++ exception",
}
# Raised because handling an earlier fault went wrong, so never the cause.
SECONDARY = {0xC0000025, 0xC0000026, 0xC0000029}

LINE = re.compile(rb"([0-9a-f]{4}):([0-9a-f]{4}):(trace|warn|err|fixme):(seh|loaddll):(.*)", re.S)
FAULT = re.compile(
    rb"dispatch_exception code=([0-9a-f]+) .*?addr=([0-9A-Fa-f]+)(?: \(([^()+]+)\+([0-9A-Fa-f]+)\))?"
)
INFO = re.compile(rb"info\[([01])\]=([0-9A-Fa-f]+)")
LOADED = re.compile(rb'Loaded L"(.+)" at ([0-9A-Fa-f]+):')


def name_of(code):
    return NAMES.get(code, "")


def has_known_crash(engine):
    """Whether an engine is the build that the signatures were seen in."""
    try:
        data = (engine / "lib/wine/x86_64-windows/wow64cpu.dll").read_bytes()
    except OSError:
        return False
    return hashlib.sha256(data).hexdigest() == WOW64CPU_11_23


def is_known_crash(fault):
    """Only an exact match counts. Anything else is treated as new."""
    return bool(
        fault
        and fault["code"] == "0xC0000005"
        and (fault.get("module") or "").lower() == "wow64cpu.dll"
        and fault.get("access") == "reading"
        and fault.get("target")
        and (fault.get("offset_number"), int(fault["target"], 16)) in CRASH_SIGNATURES
    )


class Watch:
    """Reads Wine's output, keeps the trace out of the log and remembers faults."""

    def __init__(self, engine, run_dir, log_path, keep_trace):
        self.known_build = has_known_crash(engine)
        self.run_dir = run_dir
        self.log_path = log_path
        self.keep_trace = keep_trace
        self.faults = {}  # pid -> recent faults, oldest first
        self.unhandled = set()  # pids where Wine gave up on an exception
        self.modules = {}  # pid -> {base: Windows path}
        self.pending = {}  # tid -> the fault whose details are still arriving

    def follow(self, stream):
        written = 0
        with open(self.log_path, "wb") as log:
            for line in iter(lambda: stream.readline(65536), b""):
                keep = self.feed(line)
                if keep and written < LOG_LIMIT:
                    log.write(keep)
                    log.flush()
                    written += len(keep)

    def feed(self, line):
        """Returns what of the line belongs in the log."""
        match = LINE.search(line)
        if not match:
            return line
        pid, tid = int(match.group(1), 16), match.group(2)
        kind, channel, text = match.group(3), match.group(4), match.group(5)
        if channel == b"loaddll":
            loaded = LOADED.search(text)
            if loaded:
                path = loaded.group(1).decode("utf-8", "replace").replace("\\\\", "\\")
                self.modules.setdefault(pid, {})[int(loaded.group(2), 16)] = path
        else:
            self.seh(pid, tid, kind, text)
        if kind in (b"trace", b"warn") and not self.keep_trace:
            return line[: match.start()]
        return line

    def seh(self, pid, tid, kind, text):
        if kind == b"err":
            if b"unable to dispatch" in text or b"start_debugger" in text or b"Unhandled" in text:
                self.unhandled.add(pid)
            return
        fault = FAULT.search(text)
        if fault:
            code, address = int(fault.group(1), 16), int(fault.group(2), 16)
            module = fault.group(3).decode("utf-8", "replace") if fault.group(3) else None
            offset = int(fault.group(4), 16) if fault.group(4) else None
            if module is None:
                module, offset = self.locate(pid, address)
            record = {
                "code": f"0x{code:08X}",
                "code_number": code,
                "name": name_of(code),
                "address": f"0x{address:X}",
                "module": module,
                "offset": None if offset is None else f"0x{offset:X}",
                "offset_number": offset,
            }
            history = self.faults.setdefault(pid, [])
            previous = history[-1] if history else None
            # A 32-bit program reports each fault twice, from both sides of WoW64.
            if previous and (previous["code"], previous["address"]) == (record["code"], record["address"]):
                record = previous
            else:
                history.append(record)
                del history[:-32]
            self.pending[tid] = record
            return
        info = INFO.search(text)
        record = self.pending.get(tid)
        if info and record and record["code_number"] in (0xC0000005, 0xC0000006):
            value = int(info.group(2), 16)
            if info.group(1) == b"0":
                record["access"] = {0: "reading", 1: "writing", 8: "executing"}.get(value)
            else:
                record["target"] = f"0x{value:X}"

    def locate(self, pid, address):
        """Module and offset for Wine versions that only print the address."""
        below = [base for base in self.modules.get(pid, {}) if base <= address]
        if not below:
            return None, None
        base = max(below)
        path = self.modules[pid][base]
        if address - base >= self.image_size(path):
            return None, None
        return path.rsplit("\\", 1)[-1], address - base

    def image_size(self, windows_path):
        parts = windows_path[3:].split("\\")
        if windows_path[:3].upper() == "Z:\\":
            candidates = [os.path.join("/", *parts)]
        else:
            drive_c = self.run_dir / "prefix/drive_c"
            candidates = [str(drive_c.joinpath(*parts))]
            if "system32" in candidates[0]:
                candidates.append(candidates[0].replace("system32", "syswow64"))
        size = 0
        for path in candidates:
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                with os.fdopen(fd, "rb") as f:
                    head = f.read(4096)
                at = struct.unpack_from("<I", head, 0x3C)[0]
                size = max(size, struct.unpack_from("<I", head, at + 24 + 56)[0])
            except (OSError, struct.error, TypeError):
                pass
        return size

    def known_issue(self, fault):
        return KNOWN_CRASH if self.known_build and is_known_crash(fault) else None

    def fault_of(self, pid, exit_code=None):
        """The fault most likely to have killed a process."""
        history = self.faults.get(pid, [])
        causes = [f for f in history if f["code_number"] not in SECONDARY] or history
        # The known crash is never handled, so whatever follows it isn't the cause.
        for fault in causes:
            if self.known_issue(fault):
                return fault
        for fault in reversed(causes):
            if fault["code_number"] == exit_code:
                return fault
        return causes[-1] if causes else None


def describe(fault):
    """One line for a person."""
    text = f"{fault['name'] or fault['code']}"
    if fault.get("access") and fault.get("target"):
        text += f" {fault['access']} {fault['target']}"
    where = f"{fault['module']}+{fault['offset']}" if fault.get("module") else "an unknown module"
    return f"{text} at {where} ({fault['address']})"


def public(fault):
    return {k: v for k, v in fault.items() if not k.endswith("_number")}


def main(engine, log):
    """Used by the shell tests: says whether a Wine log shows the known crash.

    python3 -I tests/harness/faults.py ENGINE_DIR WINE_LOG

    Prints the fault and exits 0 if it does, exits 1 if not. The log needs
    WINEDEBUG=+pid,+seh.
    """
    watch = Watch(Path(engine), Path("/nonexistent"), os.devnull, False)
    with open(log, "rb") as f:
        for line in iter(lambda: f.readline(65536), b""):
            watch.feed(line)
    for pid in watch.faults:
        fault = watch.fault_of(pid)
        if watch.known_issue(fault):
            print(f"{watch.known_issue(fault)}: {describe(fault)}")
            return 0
    return 1


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(64)
    sys.exit(main(*sys.argv[1:]))
