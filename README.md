# Steam Controller iOS tweak

A LiveContainer tweak (dylib) that lets apps running inside LiveContainer on a non-jailbroken
iPad use the 2026 Steam Controller, including its gyro.

It talks to the controller over Bluetooth LE with CoreBluetooth, parses the raw input reports,
and hands the result to the game by hooking GameController (a fake `GCController`) and
`CMMotionManager`.

Status: work in progress. Build and install instructions will be added as the modules land.

## Layout

- `TestApp/` — a stand-in "game" that reads input only through public GameController and
  CoreMotion APIs, used to verify the hooks.
- `docs/spec/` — protocol and API notes derived from the reference sources.

## Reference sources

Not included in this repository. They are cloned into `refs/` for reading:

- https://github.com/SonicDX12/SteamController-Android
- https://github.com/LennardKittner/OpenSteamController
- https://github.com/ddeverill/SteamlessController
- https://github.com/LiveContainer/LiveContainer
- https://github.com/libsdl-org/SDL
- https://github.com/torvalds/linux (`drivers/hid/hid-steam.c`)
