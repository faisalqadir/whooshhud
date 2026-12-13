# MyWhoosh Link protocol notes

These are notes on what MyWhoosh 6.4 (Mac App Store build) sends to its MyWhoosh Link companion app, worked out from WhooshHUD's raw log. None of this is documented by MyWhoosh, so it may change with any update.

## Connection

MyWhoosh is the TCP **client**. It looks up the address of the device that last ran the Link app (MyWhoosh's servers keep it) and connects to that address on **port 21587**, retrying every few seconds while a ride is open. WhooshHUD finds that address by watching MyWhoosh's outgoing connection attempts with `lsof`, and the address is then added to the Mac's loopback interface (`ifconfig lo0 alias <ip> 255.255.255.255`) so the connection reaches WhooshHUD.

## Framing

Every message from MyWhoosh is framed as:

```
[1 byte type][4 byte length, little-endian][payload]
```

| Type | Payload |
| --- | --- |
| 4 | A JSON object (pretty-printed with tabs). |
| 8 | About 10 KB of binary data on other riders, several times a second. WhooshHUD skips it. |

The binary frames arrive in between the JSON ones and can contain any byte, including `{`, so the frames have to be read by length and not by looking for braces. Before this was done, most live-stats messages were being lost and the bar lagged by a minute or so.

## JSON messages

Each JSON object carries `connectAppSendMessageType`:

| Type | Meaning |
| --- | --- |
| `Authentication` | Sent once on connecting. Holds `authId`, a session identifier, which WhooshHUD redacts from its log. |
| `WriteLiveStats` | The rider's numbers, once a second. |
| `RequestConnectedDevices` | A routine poll, about once a second. Its numbers are placeholders and are ignored. |

In `WriteLiveStats`, the numbers are under `fConnectAppWrite.fLiveStats`, all as strings:

| Key | Meaning |
| --- | --- |
| `power` | Watts. |
| `cadence` | rpm. |
| `heartRate` | bpm (`0` with no strap). |
| `speed` | km/h. |
| `currentDistance` | km ridden this ride, in steps of 0.01. |
| `totalDistance` | Length of the route in km (fixed per route, for example 17.37 for route 64 and 4.91 for route 68). |
| `totalRideTime` | Seconds since the ride started. |
| `elevation` | **The road gradient in %**, despite the name. Occasionally an empty string. |
| `currentGear` | Virtual gear number. |
| `calories`, `pace`, `sportMode` | As named. |
| `routeInfo` | `routeId`, `rideGenre` (for example `FreeRide`) and event flags. |

`fConnectAppWrite.fWriteGrade.gradeValue` looks like a gradient but sits at around +3 whether the rider is climbing, descending or standing still, so it is not used.
