# Ghost touch filter for KOReader

Does your e-reader tap, turn pages or open menus on its own? Those are **ghost touches**: the touchscreen reports touches that never happened. This KOReader plugin finds out where and how your screen produces them and filters them out, while your real taps keep working.

Everything happens on the device. No computer, no command line.

> Works with jailbroken Kindles running [KOReader](https://github.com/koreader/koreader). Not affiliated with Amazon or the KOReader project.

## How it works

1. **It records ghosts.** You leave the device alone for a while. Every touch it sees during that time is a ghost, so it learns exactly where they start, how big they are and how long they last. While it records, touches are swallowed, so ghosts can't press anything.
2. **It learns your real taps.** You tap 12 targets, some normally, some lightly.
3. **It suggests a filter** and shows it on a map of your screen, with how many ghosts it would block and whether it would block any of your test taps. You apply it with one tap.

The filter uses four rules, all measured from your own recordings:

| Rule | What it catches |
|---|---|
| **Blocked areas** | Thin strips where ghosts keep starting, such as a faulty sensor line. |
| **Stricter size areas** | Spots that produce ghosts but also get real taps: only firm touches count there. |
| **Minimum size** | Ghosts are usually much smaller than a fingertip. |
| **Minimum duration** | Ghosts often last only a few milliseconds; no real tap is that short. Touches are held back for about 15 ms, then passed on with their original timing, so tapping, swiping and long-press work as before. |

## Install

1. Download this repository (green **Code** button → **Download ZIP**) and unzip it.
2. Connect your Kindle by USB.
3. Copy the `ghostfilter.koplugin` folder into `koreader/plugins/` on the Kindle.
4. Eject the Kindle and restart KOReader.

## Set up

Open the KOReader menu → **Tools** (the wrench) → **More tools** → **Ghost touch filter** → **Set up**, and follow the steps.

- **How long to record?** If you get ghosts every few minutes, 10 minutes is enough. If they come and go, choose 1 hour or overnight (keep it charging).
- **To stop a recording or the tap test early:** press and hold anywhere for 3 seconds, then lift.
- **After setup:** use the device for a day. If ghosts still get through, use **Record more ghosts**: it adds to your earlier recordings and suggests an updated filter.
- **Areas a recording missed:** if a new suggestion would drop an area your current filter still uses, setup outlines it on the map, tells you how many ghosts it blocked and when the last one was, and asks whether to keep it.
- **Low battery makes ghosts much worse.** On the test Kindle, the panel produced over 1,000 ghosts in 10 minutes at about 15% battery. Recording while charging catches the steady ones; areas that only act up on low battery may need **Keep**.

### Menu

| Item | What it does |
|---|---|
| Status | On or off, and how many ghosts were blocked since KOReader started. |
| Filter on | Turn the filter on or off without losing its settings. |
| Set up | Record ghosts, tap test, review, apply. |
| Record more ghosts | Add a new recording and update the filter. |
| Redo the tap test | Measure your real taps again (for example if light taps get ignored). |
| Show current filter | The map and numbers for the filter you're using now. |
| Undo last change | Go back to the previous filter (the last 5 are kept). |
| Delete recordings | Delete recorded ghosts and test taps. The filter stays. |

## Supported devices

| Device | Status |
|---|---|
| Kindle Basic 11th gen (KT5, 2022) | Tested |
| Other Kindles with a standard multitouch driver | Should work, untested. Reports welcome. |
| Kindle Basic 10th gen (KT4) and others using the "snow" touch protocol | Not supported yet. The plugin says so and stays off. |
| Kobo, PocketBook and others | Untested. The plugin stays off unless the device uses KOReader's standard touch handler. |

If your screen doesn't report touch size, the size rules are switched off automatically and the position and duration rules still work.

## Safety

- If anything in the plugin goes wrong, it turns itself off for the rest of the session and your touchscreen works exactly as without it. The menu shows **Turned itself off after an error**.
- It only writes inside KOReader's `settings` folder:
  - `ghostfilter.lua`: the filter, undo history and how many ghosts each area has blocked
  - `ghostfilter_ghosts.txt`, `ghostfilter_taps.txt`: recordings (positions, sizes and durations of touches only)
- If you had an older single-file ghost filter patch in `koreader/patches/`, the menu offers to turn it off, so the two don't both filter.
- **Uninstall:** delete `koreader/plugins/ghostfilter.koplugin` and the `ghostfilter*` files in `koreader/settings/`.

If ghosts are spread all over the screen, the plugin says so: that usually means a hardware fault (for example a damaged or lifting screen layer), which filtering can only partly help.

## Reporting a problem

Please open an issue with:
- your device model and KOReader version
- the lines containing `[ghostfilter]` from `koreader/crash.log`
- if you can, your `koreader/settings/ghostfilter_ghosts.txt` (it holds only touch positions, sizes and durations)

## For developers

Tests run with plain LuaJIT and stub out KOReader:

```sh
luajit tests/run.lua
```

`tests/fixtures/` holds real ghost recordings; more from other devices are welcome.

Layout of the plugin:

| File | Role |
|---|---|
| `gf_rules.lua` | The single function that decides whether a touch is a ghost. |
| `gf_filter.lua` | Wraps KOReader's touch handler, buffers each input frame, drops ghosts, replays the rest. |
| `gf_analyze.lua` | Turns recordings into a suggested filter. Pure Lua. |
| `gf_store.lua` | Config, undo history and recordings. |
| `gf_ui.lua` | Recording screen, tap test and results map. |
| `main.lua` | Menu and setup flow. |

## Licence

[GNU Affero General Public License v3.0](LICENSE), the same licence as KOReader.
