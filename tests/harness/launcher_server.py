"""Serves the pretend launcher's files, and one page per certificate.

    launcher_server.py FILES CERTIFICATES PORTS_FILE

CERTIFICATES has NAME.pem files, each with a key and its certificates. Writes one
line per server to PORTS_FILE: "http PORT", then "NAME PORT". Only this Mac can
reach them. Ends with its parent.
"""
import functools
import http.server
import os
import ssl
import sys
import threading
import time


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        # Slow enough that a download can be watched.
        if self.path.endswith("/level.bin"):
            time.sleep(1)
        super().do_GET()


def serve(directory, certificate=None):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=directory))
    if certificate:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate)
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server.server_address[1]


files, certificates, ports_file = sys.argv[1:]
lines = ["http %d" % serve(files)]
for name in sorted(os.listdir(certificates)):
    if name.endswith(".pem"):
        lines.append("%s %d" % (name[:-4], serve(files, os.path.join(certificates, name))))
with open(ports_file + ".new", "w") as out:
    out.write("\n".join(lines) + "\n")
os.rename(ports_file + ".new", ports_file)
parent = os.getppid()
while os.getppid() == parent:
    time.sleep(1)
