# Steam Controller iOS tweak

A LiveContainer tweak (one dylib) that lets games running inside LiveContainer on a
non-jailbroken iPad use the 2026 Steam Controller, including its gyro.

What it does inside the game's process:

1. connects to the controller over Bluetooth LE with CoreBluetooth and keeps its gyro
   switched on;
2. parses the controller's raw 45-byte reports;
3. shows the game a game controller (a fake `GCController`) with sticks, triggers, d-pad,
   face, shoulder and back buttons;
4. turns the two trackpads into a d-pad and a floating right stick (or other modes), gives
   them back their haptic clicks and ticks, and lets the four back buttons and the trackpad
   clicks press any button;
5. passes the game's rumble (GCDeviceHaptics / CoreHaptics) to the controller's motors;
6. gives the game the gyro as motion of its own, separate from the sticks: on the fake
   controller's motion profile (`GCMotion`, what games and emulators with controller gyro
   read) and in place of the iPad's own sensors for games that aim with `CMMotionManager`.
   Mapping the gyro onto the right stick is available as an option (`gyroStick`) for
   games that have no gyro support at all; it is off by default, because a game with gyro
   aiming of its own treats a moving right stick as the player taking over.

**Status.** Tested with unit tests, an end-to-end test in the iOS Simulator with
generated reports, the same test inside a simulator build of LiveContainer, and a first
session on a real iPad with the controller, where connection, buttons, sticks and gyro
worked. The protocol comes from reading SDL and the Linux driver; the tweak logs what is
needed to adjust it if another firmware behaves differently.
[docs/device-testing.zh.md](docs/device-testing.zh.md) is the checklist for that (Chinese).

## Build

Needs a Mac with Xcode (the iOS SDK). No other dependencies.

```bash
make ios        # build/ios/SCTweak.dylib   - the tweak, arm64, iOS 15+
make testapp    # build/ios/SCTestApp.ipa   - the stand-in game (unsigned)
make probe      # build/mac/scprobe         - try the real controller from the Mac
make test       # unit tests, the core driven by a simulated controller, the settings maker
make sim-test   # end-to-end test in the booted iOS Simulator
```

If `xcrun` cannot find the iOS SDK, point it at Xcode for this shell:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

## Install (LiveContainer)

1. LiveContainer > Tweaks > "+" > New folder (for example `SteamController`).
2. Open the folder > "+" > Import Tweak > pick `SCTweak.dylib`. Keep exactly one copy (not
   also in the top-level Tweaks folder), and always import a fresh build output: a file
   that LiveContainer has already imported once cannot be imported again.
3. Apps > long-press the game > Settings > Tweak Folder > choose that folder.
   "Don't Inject TweakLoader" must be off.
4. Pair the controller in iPadOS Settings > Bluetooth, start the game from LiveContainer,
   and allow Bluetooth when asked.

To change the mapping without writing a config file, open the test app and tap
**按键映射 / 生成插件** (button mapping / make the tweak): it saves a copy of `SCTweak.dylib`
with the chosen settings built in, straight into a LiveContainer tweak folder if you like.

The log `SCTweak.log` is written next to the dylib (Files > On My iPad > LiveContainer >
Tweaks > your folder; if that folder cannot be written, in the game's own Documents folder
under LiveContainer > Data > Application). Settings go in `SCTweak.conf` in the same folder;
see [SCTweak.conf.example](SCTweak.conf.example) for every key. The log says at each launch
where it looked for the file, which values it rejected and which keys it did not know.

iPadOS itself treats the controller as a keyboard and mouse (the firmware's "lizard mode").
The tweak switches that mode off for as long as the game runs; the controller returns to it
by itself a few seconds after the game quits.

## Try the controller from a Mac first

`scprobe` uses the same Bluetooth and parsing code as the tweak and prints what it decodes,
which answers most hardware questions in a minute:

```bash
make probe && ./build/mac/scprobe
```

Pair the controller with the Mac first. The full log goes to `./SCTweak.log`.

## Layout

- `src/` — the tweak.
  `SCProtocol` (bytes), `SCMath` (axis maps, sensor fusion, gyro-to-stick), `SCCore` (hub),
  `SCBLE` (Bluetooth link), `SCGameController` (fake controller), `SCMotion`
  (`CMMotionManager` redirection), `SCSynthetic` (generated or replayed reports),
  `SCTweak` (entry point), `SCLog`, `SCConfig`.
- `TestApp/` — a stand-in game that reads input only through public GameController and
  CoreMotion API, with a settings screen that makes configured copies of the tweak.
- `tests/`, `scripts/` — unit tests and the simulator end-to-end test.
- `tools/scprobe.m` — the macOS probe.
- `docs/spec/` — protocol and API notes; `00-consolidated.md` is the one the code follows.

## Sources and credits

No third-party code is included. The protocol and behaviour were worked out by reading:

- [SDL](https://github.com/libsdl-org/SDL) (zlib licence) — the Steam Controller ("Triton")
  HIDAPI driver and its iOS Bluetooth transport; the command sequence used here follows it.
- [Linux `hid-steam.c`](https://github.com/torvalds/linux/blob/master/drivers/hid/hid-steam.c)
  — setting numbers and lizard-mode commands.
- [SteamController-Android](https://github.com/SonicDX12/SteamController-Android) (MIT),
  [OpenSteamController](https://github.com/LennardKittner/OpenSteamController) (MIT),
  [SteamlessController](https://github.com/ddeverill/SteamlessController) (MIT).
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) — how tweaks are loaded.
- [NX2Apple](https://github.com/lnpandy/NX2Apple) and [nxnative](https://github.com/seedds/nxnative)
  (MIT) — gyro as motion rather than a stick, trackpad modes, and the floating right stick
  of nxnative's touch controls, which the trackpad swipe mode follows.

Not affiliated with Valve or Apple. Steam and Steam Controller are trademarks of Valve
Corporation.

## License

MIT, see [LICENSE](LICENSE).
