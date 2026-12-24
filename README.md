# FanControl

A small native menu-bar app for Apple Silicon Macs (macOS 27+): shows temperatures and lets you set
each fan to Auto, a fixed RPM, or a speed that follows a sensor. Presets: Auto, Full blast, Minimum.

Build: `FanControl2/build.sh` → `FanControl2/build/FanControl.app` (needs an Apple Development
signing identity; `./build.sh debug` adds developer flags).

- `fand`: root daemon registered with SMAppService and reached over XPC. It owns all SMC writes and
  returns the fans to Auto on start, quit and shutdown. On first use, allow it in
  System Settings › General › Login Items.
- The menu-bar process stays tiny; the main window, Options and Custom dialogs run in a separate
  process that exits when its last window closes.
- Starts at login, menu bar only.

SMC structures, the Ftst unlock sequence and most per-chip sensor keys follow [Stats](https://github.com/exelban/stats),
MIT licence (see LICENSE).

As for the rest, in the spirit of the [WTFPL](http://www.wtfpl.net/): *you just DO WHAT THE FUCK YOU WANT TO.*
(The actual licence is still MIT. No warranty: if it melts, it was already hot.)
