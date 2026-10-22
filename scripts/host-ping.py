#!/usr/bin/env python3
"""Talks to the native messaging host exactly as Chrome does and prints the reply.

Usage: scripts/host-ping.py [path/to/vidgrab-host] [url]
With a URL it sends a probe request; otherwise a ping. The host starts VidGrab if needed.
"""
import json
import struct
import subprocess
import sys
import uuid

host = sys.argv[1] if len(sys.argv) > 1 else "build/VidGrab.app/Contents/MacOS/vidgrab-host"
url = sys.argv[2] if len(sys.argv) > 2 else None
origin = "chrome-extension://adnclpdhjpbeoaddpfmgbegjokmkccgl/"

request = {"v": 1, "id": uuid.uuid4().hex[:12], "type": "probe" if url else "ping"}
if url:
    request["media"] = {"url": url}

proc = subprocess.Popen([host, origin], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
payload = json.dumps(request).encode()
proc.stdin.write(struct.pack("<I", len(payload)) + payload)
proc.stdin.flush()

header = proc.stdout.read(4)
if len(header) < 4:
    sys.exit("host closed the connection without replying")
(length,) = struct.unpack("<I", header)
print(json.dumps(json.loads(proc.stdout.read(length)), indent=2))

proc.stdin.close()
proc.wait(timeout=5)
