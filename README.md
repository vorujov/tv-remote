# TV Remote

![TV Remote on a phone: Home, Touchpad, Now Playing and Tabs screens](docs/screenshots/banner.png)

Turn an old Mac plugged into a TV into a couch computer you control from your phone.
No app to install on the phone, nothing third-party on the Mac: one Swift file that
serves a web page to your phone over your home Wi-Fi.

Built for the Mac that Apple stopped updating and now lives behind the TV: you open
websites, pick something to watch, and play it full screen. This replaces the mouse
and keyboard on the couch.

## What it does

- **Home:** a live picture of what's on the TV. Tap it to jump to the remote (and,
  with an Android TV, to switch the TV to the Mac's input). One box for a search or a
  web address, and tiles for your favourite sites.
- **Remote:** a touchpad (drag to move, tap to click, two fingers to scroll), back /
  forward / reload / new tab / close tab, and player keys: play-pause, ±seek, full screen.
- **Keyboard that appears by itself:** click into a search box on the TV and your
  phone's keyboard opens. What you type shows up live on the TV.
- **Tabs:** see what's open in the browser, switch to a tab or close it, and reopen
  one closed by mistake. Handy for the pop-up tabs video sites like to open.
- **Now Playing:** when a video goes full screen, the phone switches to big
  playback controls. Play/pause shows what will happen: pause while something plays.
- **Optional, with an Android TV:** turn the TV off (pausing what's playing first),
  TV volume and mute, and switching the TV to the Mac's HDMI input
  ([Android TV control](#android-tv-control-optional)). Also a
  [Wi-Fi watchdog](#wi-fi-watchdog-optional) and a
  [display-mode tool](#display-mode-tool-optional).

<table>
  <tr>
    <td><img src="docs/screenshots/home.png" width="200" alt="Home: live picture of the TV, search box, site tiles"></td>
    <td><img src="docs/screenshots/remote.png" width="200" alt="Remote: touchpad, browser buttons and player keys"></td>
    <td><img src="docs/screenshots/player.png" width="200" alt="Now Playing: big playback controls while a video is full screen"></td>
    <td><img src="docs/screenshots/tabs.png" width="200" alt="Tabs: the browser tabs open on the TV"></td>
  </tr>
  <tr>
    <td align="center">Home</td><td align="center">Remote</td><td align="center">Now Playing</td><td align="center">Tabs</td>
  </tr>
</table>

*Screenshots use made-up demo content; see [Preview without a Mac](#preview-without-a-mac).*

## Requirements

- A Mac on **macOS 11 Big Sur or later**. Tested on a 2014 MacBook Pro (Intel) with Big
  Sur and Firefox. Newer macOS versions and Apple silicon should work but are untested;
  reports welcome.
- Apple's Command Line Tools (`xcode-select --install`): the installer compiles the
  server on your Mac.
- A browser on the Mac. **Firefox is recommended** (it still gets updates on old macOS,
  and the tab list and auto-keyboard are tested with it). Chrome and Safari may work.
- A phone on the same Wi-Fi. Tested on iPhone Safari; any modern mobile browser should do.

## Install

On the TV Mac:

```bash
git clone https://github.com/vorujov/tv-remote.git
cd tv-remote
./install.sh
```

The installer builds everything into `~/tv-remote` and starts the server, now and at
every login. Then, **on the Mac, allow it once.** macOS usually asks; if not, open
Privacy settings (*System Settings → Privacy & Security*, or on macOS 11–12 *System
Preferences → Security & Privacy → Privacy*):

- **Accessibility → TVRemote**, so it can move the pointer and press keys.
- **Screen Recording → TVRemote**, for the live picture on the phone (optional).

To update, `git pull` and run `./install.sh` again; permissions stay granted.
To remove it, run `./uninstall.sh` (add `--purge` to also delete `~/tv-remote`).

## Set up your phone

The remote is a web page served by the Mac, so the phone needs its address once.

**1. Get the link.** The installer ends by printing it, and you can show it again any
time on the Mac:

```bash
./link.sh
```

It looks like `http://your-mac.local:8765/r/3f9c…e1/`. The long last part is a random
secret that works like a password: without it the page says *Forbidden*. `link.sh` also
prints a second link with the Mac's IP address, for phones that can't open `.local`
addresses (some Android phones). The `.local` link keeps working when your router gives
the Mac a new IP address; the IP link doesn't.

**2. Get it onto the phone,** which must be on the same Wi-Fi as the Mac:

- **iPhone with the same Apple ID as the Mac:** `link.sh` copies the link to the Mac's
  clipboard, so with Universal Clipboard (Handoff on) you can just paste it into Safari.
- Or send it to yourself (AirDrop, Messages, a note) or type it.

**3. Add it to the Home Screen,** so it opens full screen like an app, with its own icon:

- **iPhone:** open the link in **Safari**, tap **Share** (the square with an arrow),
  then **Add to Home Screen** → **Add**. Always open the remote from that icon.
- **Android:** open the link in **Chrome**, tap **⋮** → **Add to Home screen**
  (or **Install app**).

That's it: the icon is your remote from now on. If you ever change the secret, delete
the old icon and add the new link again.

## Make the Mac TV-friendly

These are one-time macOS settings, not part of the installer:

- **Don't sleep:** the remote can't wake a sleeping Mac.
  `sudo pmset -c sleep 0 displaysleep 30` keeps it awake on power and lets the screen
  sleep. If the lid stays closed, the Mac sleeps whenever the TV is off; to stop that,
  run `sudo pmset -a disablesleep 1` (undo with `0`).
- **Log in automatically** and add your browser to *Login Items*, so power-on goes
  straight to a browser with the remote ready.
- **An ad blocker** such as uBlock Origin makes video sites far easier to use from a couch.

## Settings

`~/tv-remote/config.json` (every key is optional; see `config.example.json`):

| Key | Meaning | Default |
|---|---|---|
| `port` | Port the server listens on | `8765` |
| `browser` | Path of the browser app the remote drives | Firefox if installed, else Safari |
| `tv` | Android TV control, see below | off |

Your site tiles are edited from the phone and saved in `~/tv-remote/sites.json`.
After changing `config.json`, restart the server:
`launchctl kickstart -k gui/$(id -u)/com.tvremote.server`.

## Security

Read this before installing:

- The server listens on your **local network only**. Connections from public
  addresses are refused.
- Every request must carry a random 128-bit secret in the URL. **Anyone on your
  network who has the link can control the Mac**: mouse, keyboard and seeing the
  screen. Treat the link like a password. To get a new one, delete `~/tv-remote/secret`
  and run `./install.sh`, then add the new link to your phone.
- It's **plain HTTP**, so someone who can watch your Wi-Fi traffic could read the link.
  That's fine on a home network you trust; don't run it on shared or public Wi-Fi.
- The phone can only trigger a fixed set of actions (pointer, keys, typing, opening
  http(s) links in the browser, browser tabs). It cannot run commands on the Mac.
- macOS asks you to grant Accessibility and Screen Recording yourself; the installer
  can't grant them.

## Android TV control (optional)

If your TV runs Android TV / Google TV, the Mac can control it over ADB (Android's
debugging bridge). With it set up:

- Tapping the TV picture on the Home screen also switches the TV to the Mac's input.
- A **power button** on the Home screen (tap twice) pauses what's playing and turns the
  TV off.
- **Volume and mute** buttons appear on the Remote and Now Playing screens.

Turning the TV **on** isn't possible on most TVs: they drop off the network when off,
so the power button can't wake them. And the phone's own volume buttons can't be used:
iOS and Android don't let web pages read them.

1. On the TV, enable **Developer options** (tap *Build* 7 times under *About*) and turn
   on **Network debugging** (sometimes *ADB debugging*). Note the TV's IP address, and
   ideally reserve it in your router so it doesn't change.
2. On the Mac, install ADB from
   [Google's SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools)
   (or `brew install android-platform-tools`), then run `adb connect <TV-IP>:5555`. On
   the TV, tick **Always allow from this computer** and choose **Allow**.
3. Find the input id of the HDMI port the Mac is plugged into:

   ```bash
   adb -s <TV-IP>:5555 shell dumpsys tv_input | grep -E "HDMIInputService|hdmi_port"
   ```

   Lines like `TvInputHardwareInfo {id=4, …, hdmi_port=1}` and
   `…/.hdmi.HDMIInputService/HW4` mean HDMI 1 is `…HDMIInputService/HW4`.
4. Add it to `~/tv-remote/config.json` and restart the server:

   ```json
   { "tv": { "adb": "192.168.1.50:5555", "input": "com.mediatek.tvinput/.hdmi.HDMIInputService/HW4" } }
   ```

   If `adb` isn't in `~/tv-remote/adb`, `/opt/homebrew/bin` or `/usr/local/bin`, add
   `"adbPath": "/path/to/adb"` inside `tv`.
5. Optional, **instant volume.** By default each volume step runs Android's `input`
   command, which takes about a second. A direct call to the TV's audio service takes
   about 0.1 s, but its number differs between Android versions (`8` on an Android 10
   Xiaomi TV). To find yours, try a number and see whether the volume moves:

   ```bash
   adb -s <TV-IP>:5555 shell service call audio 8 i32 1 i32 -2147483648 i32 1 s16 com.android.shell s16 test
   ```

   (`i32 1` raises, `i32 -1` lowers.) If the volume bar appears, add
   `"volumeTransaction": 8` inside `tv`. If not, leave it out; volume still works,
   just slower.

## Wi-Fi watchdog (optional)

Some old Macs' 5 GHz Wi-Fi gets stuck at about 2 Mbps after a while, and videos stall
every few seconds until Wi-Fi is turned off and on. `extras/wifi-watch` checks every 10
minutes and reconnects only when two speed tests in a row are slow. It uses no data
while the link looks healthy, plus a 2 MB test download once an hour.

```bash
./extras/wifi-watch/install.sh            # --uninstall to remove
```

## Display-mode tool (optional)

Many older Macs drive a 4K TV at 4K **30 Hz**. 1080p **60 Hz** looks smoother and is
lighter on an old graphics chip. `extras/display-mode` lists and sets modes:

```bash
swiftc -O extras/display-mode/DisplayMode.swift -o display-mode
./display-mode list
./display-mode set 1920 1080 60
```

## How it works

`server/TVRemote.swift` is a small HTTP server (Network.framework) run as a LaunchAgent.
It turns the page's actions into pointer and keyboard events (Quartz `CGEvent`),
reads the browser's tabs and the focused text box through the Accessibility API, and
sends a small JPEG of the screen for the live picture. `web/remote.src.html` is the
whole phone app (no framework); `tools/make_page.py` inlines the icons into it.

The server is signed with a self-signed identity kept in `~/tv-remote/signing.keychain-db`,
so macOS keeps its permissions across rebuilds.

## Preview without a Mac

`tools/demo_server.py` serves the phone page with a fake Mac behind it: actions are
ignored, and the TV picture and tabs are made-up demo content (`docs/demo`). It's handy
for working on the UI from any computer:

```bash
python3 -I tools/demo_server.py      # then open http://127.0.0.1:8766/r/home/
```

Other scenes: `/r/remote/`, `/r/tabs/`, `/r/player/`, `/r/typing/`. To regenerate the
README screenshots (Google Chrome and Node 22+), run `node tools/screenshots.mjs`
while the demo server is running. The banner is `docs/demo/banner.html` rendered at
1600×900 @2x.

## Troubleshooting

- **"Forbidden" on the phone:** the link is missing the secret part, or it's from an
  old install. Run `./link.sh` on the Mac and add that link to the Home Screen again.
- **The phone can't open the link at all:** check it's on the same Wi-Fi, and try
  the IP-address link that `./link.sh` prints.
- **Nothing happens when tapping:** check Privacy settings → Accessibility → TVRemote.
  After an ad-hoc-signed update, remove it there and add it again.
- **Can't connect:** the Mac must be awake and on the same network; check
  `~/tv-remote/server.log`.
- **Videos stall:** test the Mac's own download speed; see the Wi-Fi watchdog.

## Credits

Icons by [Reicon](https://reicon.dev) (MIT); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[MIT](LICENSE)
