#!/usr/bin/env python3
"""Fake MyWhoosh: connects to WhooshHUD on port 21587 and sends messages in the
same framing the real app uses, then prints the gear shifts WhooshHUD sends back.

Framing (seen from MyWhoosh 6.4): [1-byte type][UInt32 little-endian length][payload]
  type 4 = pretty-printed JSON ("WriteLiveStats" once a second, "RequestConnectedDevices", ...)
  type 8 = ~10 KB of binary rider data, several times a second

    python3 test_client.py               # stream for 30 s
    python3 test_client.py --seconds 8
"""
import argparse, json, math, os, socket, struct, threading, time

ap = argparse.ArgumentParser()
ap.add_argument("--host", default="127.0.0.1")
ap.add_argument("--port", type=int, default=21587)
ap.add_argument("--seconds", type=float, default=30)
ap.add_argument("--no-hr", action="store_true", help="send heart rate 0, as MyWhoosh does with no strap")
args = ap.parse_args()

sock = socket.create_connection((args.host, args.port), timeout=5)
sock.settimeout(None)
print(f"connected to {args.host}:{args.port}")


def reader():
    buf = b""
    while True:
        try:
            chunk = sock.recv(4096)
        except OSError:
            return
        if not chunk:
            return
        buf += chunk
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            print("RECEIVED FROM HUD:", line.decode(errors="replace"), flush=True)


threading.Thread(target=reader, daemon=True).start()


def frame(kind, payload):
    return struct.pack("<BI", kind, len(payload)) + payload


def message(kind_name, live=None, grade=0.0):
    empty = {k: "" for k in ["power", "cadence", "speed", "heartRate", "totalRideTime",
                             "currentDistance", "totalDistance", "calories", "elevation",
                             "pace", "sportMode", "currentGear"]}
    stats = dict(empty, **(live or {}))
    stats["groupChatInfo"] = {"groupChatReferenceId": ""}
    stats["routeInfo"] = {"routeId": "68", "eventId": "", "isArcadeMode": False,
                          "isPremiumEvent": False, "rideGenre": "FreeRide"}
    stats["isTuckStateAvailable"] = False
    body = {
        "authId": "",
        "fConnectAppWrite": {
            "fWriteGrade": {"gradeValue": grade, "coefficientOfResistance": 1.6e-43, "isWriteEnabled": False},
            "fWriteZeroGrade": {"deviceType": 115, "isWriteEnabled": False},
            "fSetERGState": {"eRGState": True, "isWriteEnabled": False},
            "fSetERGPower": {"eRGPower": 1080579792, "isWriteEnabled": False},
            "fLiveStats": stats,
            "fChatInfo": {"groupChatReferenceId": ""},
            "fRouteId": {"routeId": "", "eventId": "", "isArcadeMode": False,
                         "isPremiumEvent": False, "rideGenre": ""},
            "connectAppJunctionData": {"fJunctionData": []},
        },
        "connectAppSendMessageType": kind_name,
    }
    return frame(4, json.dumps(body, indent="\t").encode())


def binary_noise():
    # Random bytes salted with { } " so a naive JSON scanner would trip over them.
    data = bytearray(os.urandom(10_816))
    for i in range(0, len(data), 97):
        data[i] = b'{}"'[i % 3]
    return frame(8, bytes(data))


start = time.time()
next_stats = start
while time.time() - start < args.seconds:
    now = time.time()
    t = now - start
    if now >= next_stats:
        live = {
            "power": str(int(210 + 60 * math.sin(t / 3))),
            "cadence": str(int(88 + 4 * math.sin(t))),
            "speed": f"{31.4 + math.sin(t / 2):.1f}",
            "heartRate": "0" if args.no_hr else str(int(142 + 8 * math.sin(t / 5))),
            "totalRideTime": str(int(1830 + t)),
            "currentDistance": f"{12.45 + t * 0.009:.2f}",    # km
            "totalDistance": "20.00",                          # route length, km
            "calories": "410",
            # MyWhoosh puts the road gradient (%) here; every 7th second it is empty, as seen live.
            "elevation": "" if int(t) % 7 == 6 else f"{4.2 * math.sin(t / 6):.1f}",
            "pace": "00:00",
            "sportMode": "Cycling",
            "currentGear": "12",
        }
        # grade.gradeValue sits near +3 whatever the road does; the HUD must ignore it.
        sock.sendall(message("WriteLiveStats", live, grade=3.0 + 0.2 * math.sin(t)))
        # The routine poll carries junk grade values; it must not overwrite real data.
        sock.sendall(message("RequestConnectedDevices", grade=1.4e-30))
        next_stats += 1
    # Binary frames, split across sends like TCP would.
    blob = binary_noise()
    cut = len(blob) // 3
    sock.sendall(blob[:cut])
    time.sleep(0.05)
    sock.sendall(blob[cut:])
    time.sleep(0.2)

print("done streaming; closing")
sock.close()
