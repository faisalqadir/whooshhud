# WhooshHUD

A live ride bar for MyWhoosh on the Mac, in the style of the Wahoo SYSTM heads-up display, so that a ride can be done with Netflix (or anything else) full screen while power, heart rate, gradient and the rest stay visible on top.

This is an unofficial project. It is not made by or affiliated with MyWhoosh, and it does not modify the MyWhoosh app in any way.

![WhooshHUD over Netflix during a ride](docs/in-use.jpg)

## Download

**[Download WhooshHUD.dmg](https://github.com/faisalqadir/whooshhud/releases/latest/download/WhooshHUD.dmg)** from the [latest release](https://github.com/faisalqadir/whooshhud/releases/latest), open it and drag WhooshHUD into Applications. It runs on macOS 13 or later, on Apple silicon and Intel.

The app is not notarised by Apple, so the first time it has to be opened by right-clicking it and choosing **Open**. After that it opens normally.

## What it shows

![The bar during a ride](docs/hud.png)

- power, with the 3 second average beside it and the power zone (7 zones from FTP)
- heart rate and heart-rate zone (5 zones from max heart rate)
- cadence, gradient, altitude climbed and current gear
- distance, distance left on the route, speed and ride time

A tile only appears once MyWhoosh actually sends its number. Without a heart-rate strap, for example, MyWhoosh sends a heart rate of 0 the whole ride, so the heart-rate tile simply stays away:

![The bar without a heart-rate strap](docs/hud-no-hr.png)

## How it works

MyWhoosh has a companion phone app called MyWhoosh Link. While riding, MyWhoosh opens a connection to the Link app on port 21587 and sends it the rider's live numbers once a second. Upon digging into this it was observed that MyWhoosh finds Link through its own servers, which remember the address of whichever device last ran Link, and then simply connects to that address.

WhooshHUD takes the place of the Link app. It listens on port 21587, and the address MyWhoosh is calling is added to the Mac's own loopback interface, so that MyWhoosh's connection lands on WhooshHUD instead of the phone. Nothing is announced on the network, and a restart of the Mac removes the route. The details of the message format are written up in [`WhooshHUD/PROTOCOL.md`](WhooshHUD/PROTOCOL.md).

## Connecting it to MyWhoosh

While the bar is not connected it shows a **How to connect** button, which opens the steps right under the bar:

![The bar before it is connected](docs/waiting.png)

![The connect steps](docs/connect-steps.png)

1. Open the MyWhoosh Link app on a phone once, signed in to the same account, then close it. This is only needed so that MyWhoosh's servers have an address for Link.
2. Start a ride in MyWhoosh on the Mac. WhooshHUD notices the address MyWhoosh keeps trying to reach.
3. Click **Route … to this Mac** in the steps and enter the Mac's admin password.
4. If macOS asks whether WhooshHUD may accept incoming connections, choose **Allow**.

MyWhoosh retries on its own and the bar fills in within a few seconds. Step 3 has to be repeated after every restart of the Mac, and again if the Link app is later used on a different network, since MyWhoosh will then call a new address.

## Settings

The 🚲 icon in the menu bar, or a right-click on the bar, opens the menu:

- **Set FTP** and **Set max heart rate**, so that the zone colours are right
- **Set ride distance**, only needed when MyWhoosh does not send a route length
- **Size** (small, medium, large), **Click-through** and **Reset position**; the bar can be dragged anywhere
- **Route MyWhoosh Link to this Mac** and **Undo Link route**, the same as the connect steps
- **Log raw messages**, for looking at what MyWhoosh sends

## Start Ride button (optional)

[`launcher/StartRide.applescript`](launcher/StartRide.applescript) makes a one-click button for the whole ride, and a ready-built copy is in the DMG. Clicking it restores the Link route if it is missing (asking for the password only then) and opens WhooshHUD and MyWhoosh. Clicking it again during a ride quits both. It expects WhooshHUD in `~/Applications`, and it can be dragged to the Desktop or the Dock.

To build it from source:

```bash
osacompile -o ~/Desktop/"Start Ride.app" launcher/StartRide.applescript
```

## Notes on the numbers

- **Gradient.** MyWhoosh sends the road gradient in a field it calls `elevation`. Its other field, `grade.gradeValue`, sits at around +3 whatever the road is doing, so it is ignored.
- **Altitude climbed.** MyWhoosh does not send this, so the bar works it out from distance ridden times gradient. Gradients under 0.3% are left out, since flat roads wobble by about ±0.2% and would otherwise add up to false metres. The count starts when the bar first sees the ride, so it reads low if WhooshHUD is opened partway through.
- **Distance left** is the route length (which MyWhoosh sends as `totalDistance`) minus the distance ridden.
- **Zones** use the common 7-zone power model and a 5-zone heart-rate model, which may not match MyWhoosh's own zone boundaries exactly.

## Troubleshooting

- **The bar stays on "Waiting for MyWhoosh".** The route is most likely missing, for example after a restart. Open **How to connect** and use the route button in step 3.
- **"Port 21587 unavailable".** Something else is already on the port, usually the real Link app or a second copy of WhooshHUD.
- **Looking at what MyWhoosh actually sends.** Every message is logged to `~/Library/Logs/WhooshHUD/raw.log` (menu → **Show raw log in Finder**). MyWhoosh's session identifier is redacted, but the log still describes rides, so check it before sharing.

## Building from source

Xcode's command-line tools are needed for `swiftc` (`xcode-select --install`). There is no Xcode project and there are no dependencies.

```bash
WhooshHUD/build.sh
ditto WhooshHUD/WhooshHUD.app ~/Applications/WhooshHUD.app
open ~/Applications/WhooshHUD.app
```

`build.sh` makes a universal app for Apple silicon and Intel.

## Testing without MyWhoosh

[`WhooshHUD/test_client.py`](WhooshHUD/test_client.py) pretends to be MyWhoosh, including the binary frames MyWhoosh mixes in, so the bar can be tried on a spare port while the real one keeps running:

```bash
WhooshHUD/WhooshHUD.app/Contents/MacOS/WhooshHUD --port 21588 --snapshot /tmp/hud.png 8 &
python3 WhooshHUD/test_client.py --port 21588 --seconds 10
```

`--snapshot` writes a PNG of the bar after the given number of seconds. `test_client.py --no-hr` sends a heart rate of 0, as MyWhoosh does without a strap, and WhooshHUD's `--show-help` and `--demo-ip <address>` open the connect steps, which is how the pictures above were made.

## Licence

Released into the public domain under [the Unlicense](LICENSE): use it, change it and share it however you like.
