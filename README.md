# Steam Controller iOS tweak

A LiveContainer tweak (one dylib) that lets games running inside LiveContainer on a
non-jailbroken iPad use the 2026 Steam Controller, including its gyro.

![The mapping menu floating over a running app](docs/images/floating-menu.png)

The mapping menu over a running app. That is this project's test app in the iOS Simulator, fed
with generated controller reports; it goes on getting the controller's input while the menu is
open.

What it does inside the game's process:

1. connects to the controller over Bluetooth LE with CoreBluetooth and keeps its gyro
   switched on;
2. parses the controller's raw 45-byte reports;
3. shows the game a game controller (a fake `GCController`) with sticks, triggers, d-pad,
   face, shoulder and back buttons, and with the controller's battery level;
4. decides what every control does by a layout modelled on Steam Input's: each trackpad,
   stick, trigger and the d-pad has a behavior with settings of its own, and each button,
   click, touch and direction has commands (press, long press, double press, rapid fire,
   several buttons at once, haptics);
5. shows a small button over the game that opens a menu for changing that layout while the
   game runs, and says when the controller's battery is low;
6. passes the game's rumble (GCDeviceHaptics / CoreHaptics) to the controller's motors, and
   gives the trackpads their haptic clicks and ticks;
7. gives the game the gyro as motion of its own, separate from the sticks: on the fake
   controller's motion profile (`GCMotion`, what games and emulators with controller gyro
   read) and in place of the iPad's own sensors for games that aim with `CMMotionManager`.
   Mapping the gyro onto the right stick is available as an option (`gyroStick`) for
   games that have no gyro support at all; it is off by default, because a game with gyro
   aiming of its own treats a moving right stick as the player taking over.

**Status.** Tested with unit tests, an end-to-end test in the iOS Simulator with
generated reports, and the same test inside a simulator build of LiveContainer. On a real
iPad with the controller, connection, buttons, sticks and gyro worked. Not yet confirmed on
the real controller: rumble and trackpad haptics, the battery level, and the floating menu
over real games. The protocol comes from reading SDL and the Linux driver; the tweak logs
what is needed to adjust it if another firmware behaves differently.
[docs/device-testing.zh.md](docs/device-testing.zh.md) is the checklist for that (Chinese).

## Build

Needs a Mac with Xcode (the iOS SDK). No other dependencies.

```bash
make ios        # build/ios/SCTweak.dylib   - the tweak, arm64, iOS 15+
make testapp    # build/ios/SCTestApp.ipa   - the stand-in game (unsigned)
make probe      # build/mac/scprobe         - try the real controller from the Mac
make test       # unit tests, the core driven by a simulated controller, the settings maker
make sim-test   # end-to-end test in the booted iOS Simulator
make editor-test  # there too: opens every page of the settings editor (about 7 minutes)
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

The log `SCTweak.log` is written next to the dylib (Files > On My iPad > LiveContainer >
Tweaks > your folder; if that folder cannot be written, in the game's own Documents folder
under LiveContainer > Data > Application).

iPadOS itself treats the controller as a keyboard and mouse (the firmware's "lizard mode").
The tweak switches that mode off for as long as the game runs; the controller returns to it
by itself a few seconds after the game quits.

## Change what the controls do

The editor is the same everywhere (its texts are in Chinese). Without any change the left
trackpad is a d-pad, sliding on the right trackpad turns the view as with a mouse, and the
back buttons are the paddles of an Xbox Elite controller, which most games do not know:
give them ordinary buttons.

| Commands of an input | What a command presses | What happens when | A trackpad as a d-pad |
|:---:|:---:|:---:|:---:|
| <img src="docs/images/editor-commands.png" width="190" alt="The list of buttons, with the menu of a command open"> | <img src="docs/images/editor-buttons.png" width="190" alt="The controls a command can press, laid out like a controller"> | <img src="docs/images/editor-timing.png" width="190" alt="A time line of the commands of the B button"> | <img src="docs/images/editor-trackpad.png" width="190" alt="The settings of the left trackpad with a picture of its areas"> |
| B is B, held it is X, pressed twice it is Y. The gear changes a command or adds one. | Several at once if you like: here R4 presses LB and RB. | The same three commands while B is held for 0.9 seconds. | The directions, the dead zone and the outer ring as they are set. |

- **In the game.** Tap the round button at the edge of the screen, or press the controller's
  "..." button. Changes hold at once, for that game only, and are there again the next time
  (`SCTweak.<bundle id>.conf` next to the dylib). Drag the button to move it; the ring around
  it is the battery. The game goes on underneath and still gets the controller's input. The
  menu lives in a transparent window above the game; if a game runs worse with it, choose
  `overlay = qam` (nothing on the screen until "..." is pressed) or `overlay = off`.
- **In the test app.** Tap **按键映射 / 生成插件** (button mapping / make the tweak): it saves
  a copy of `SCTweak.dylib` with the chosen settings built in, straight into a LiveContainer
  tweak folder if you like. For settings that all games share.

  <img src="docs/images/test-app.png" width="480" alt="The settings screen of the test app, asking where to save the tweak">

- **In a file**, `SCTweak.conf` in the same folder as the dylib;
  [SCTweak.conf.example](SCTweak.conf.example) explains every key. The log says at each
  launch where it looked for the file, which values it rejected and which keys it did not know.

What is changed in the game wins over the file, and the file over what is built in. The menu
and the test app can copy a layout as text and paste it, also from one to the other.

Settings of version 0.1.0 are still understood. Two defaults are different now: the right
trackpad turns the view by sliding instead of being a stick around the point the thumb lands
on (`rightPad = floating` brings that back), and its click presses R3.

## Try the controller from a Mac first

`scprobe` uses the same Bluetooth and parsing code as the tweak and prints what it decodes,
which answers most hardware questions in a minute:

```bash
make probe && ./build/mac/scprobe
```

Pair the controller with the Mac first. The full log goes to `./SCTweak.log`.

## Layout

- `src/` — the tweak.
  `SCProtocol` (bytes), `SCMath` (axis maps, sensor fusion, gyro-to-stick), `SCLayout` (what
  the controls do, and its text form), `SCEngine` (turns a layout and the reports into what
  the game sees), `SCCore` (hub), `SCBLE` (Bluetooth link), `SCGameController` (fake
  controller), `SCMotion` (`CMMotionManager` redirection), `SCHaptics` (rumble), `SCOverlay`
  (the floating menu), `SCSynthetic` (generated or replayed reports), `SCTweak` (entry
  point), `SCLog`, `SCConfig`, `SCOptions` (limits the tweak and the editor share).
- `Editor/` — the settings editor, part of the floating menu and of the test app.
- `TestApp/` — a stand-in game that reads input only through public GameController and
  CoreMotion API, with a settings screen that makes configured copies of the tweak.
- `tests/`, `scripts/` — unit tests and the simulator end-to-end tests.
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
  of nxnative's touch controls, which the trackpads' `floating` mode follows.
- Steam Input's layout editor — the model for how a layout is organised, what can be set and
  the ranges of the settings. Steam's response curves and some of its timings are not
  documented; the ones here are this project's own and will feel a little different.

Not affiliated with Valve or Apple. Steam and Steam Controller are trademarks of Valve
Corporation.

## License

MIT, see [LICENSE](LICENSE).
