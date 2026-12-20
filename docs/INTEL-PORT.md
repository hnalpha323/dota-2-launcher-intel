# Dota 2 Launcher Intel: the Intel Mac port

This is a port of [vprodan/dota-2-launcher](https://github.com/vprodan/dota-2-launcher) (MIT, by vprodan, "Dota 2
Launcher authors"), made from upstream commit `facfe92` (2026-12-03, version 1.2.0), for one Mac:

- MacBook Pro 16" 2019, 2.6 GHz 6-core Intel Core i7, 64 GB, AMD Radeon Pro 5500M 8 GB + Intel UHD 630, macOS Sequoia 15.7.1,
  playing on an external display (so macOS runs the AMD GPU).

Upstream builds both of Dota's shader caches with the game closed (MoltenVK's pipeline cache and Apple's Metal cache)
and then starts Dota through Steam. It was built for and measured on Apple Silicon only (an M4 Pro, macOS 27.2). The
port changes nothing in how the caches are derived; it makes the app run natively on an Intel Mac, builds the caches
for the right GPU of a dual-GPU MacBook Pro, and leaves out everything that loads code into the game.

**Status: not measured on Intel yet.** Every number in the upstream docs is from an M4 Pro. Whether the rebuilt caches
help on an Intel Mac with an AMD GPU is the open question this port exists to answer; see "Measuring" below. If they do
not help, the answer is to stop and remove them, not to add more changes.

## What changed, and why

Build and packaging

1. `src/Makefile`: the launcher is built with `-target x86_64-apple-macos12.0` (upstream: arm64), so the whole app is
   x86_64 and runs natively on an Intel Mac. MetalFX is linked weakly (it exists from macOS 13; the app says 12.0).
2. `src/Makefile`: the tests are built for x86_64 too (they run under Rosetta on the Apple Silicon CI runner), and
   `bin/BuildInfo.swift` is written with the port's name, bundle identifier and repository (`FORK_REPO`).
3. `Makefile`: the ValveResourceFormat CLI 21.1 is built from VRF's own source for `osx-x64` (VRF 21.1 ships no macOS
   x64 CLI), with VRF's own publish settings (self-contained, single file, ReadyToRun; not trimmed, not NativeAOT, so
   .NET startup hooks still work). The source is pinned by the tag's commit `942df5b3…` and the SHA-256 of
   `git archive` of that commit; the hashes of what was built are recorded in `SHA256SUMS` inside the app.
4. `Makefile`, `src/Makefile`: no `make kosmickrisp` / `make textlibs`, no `game-launch` (arm64-only), and a rule that
   removes them from the bundle if they were ever there. `make dist` writes `Dota2LauncherIntel-<version>.zip` and its
   `.sha256`.
5. `.github/workflows/build.yml`: one macOS 26 (Apple Silicon) job cross-builds everything for x86_64, runs
   `make -C src test`, builds the app ad hoc signed, checks that every Mach-O file in it has x86_64, that the experimental
   parts are absent, that the startup hook runs inside the CLI, and uploads the zip. A second job runs the same zip on
   GitHub's Intel runner (`macos-15-intel`). Release publishing is removed.

Running on the right GPU

6. `src/cachetool.c`: new `cachetool devices`; every cachetool run now picks a device explicitly (the first AMD device,
   vendor 0x1002, else the first that is not Intel, else device 0; `CACHETOOL_DEVICE_INDEX` overrides) instead of
   "whatever comes first", and prints its name. The cache header holds vendor ID, device ID and MoltenVK's cache UUID,
   so a cache built on the Intel UHD 630 would be rejected by the game running on the AMD GPU.
7. `src/launcher/Core.swift`: the app asks `cachetool devices` once per run, logs every device and the chosen one, and
   passes that index to every replay (`fossilize-replay --device-index`) and to `cachetool check` / `prime`. It also logs
   the GPU Fossilize says it chose, with a warning if it is not the chosen one. Override:
   `defaults write io.github.<owner>.dota-2-launcher-intel gpuIndex <n>`.
8. `src/launcher/Core.swift`: replays and cachetool get `DYLD_FALLBACK_LIBRARY_PATH=/usr/lib`. Fossilize's Vulkan loader
   (volk) otherwise tries `/usr/local/lib/libvulkan.dylib` before the game's MoltenVK; on an Intel Mac that is where
   Homebrew and the LunarG SDK install a Vulkan loader, which would build the cache with the wrong MoltenVK.
9. `--gpus` (new) and `--info` print the devices and the chosen one; System Info has a GPU row.

Window, texts and settings that were wrong or misleading on Intel

10. `SystemInfo.swift`: an Intel CPU shows "6 cores" (not "6 performance + 0 efficiency cores"); `--system` lists every
    Metal device (integrated / VRAM); the Apple-only GPU core count is simply absent (it was already optional).
11. `Help.swift`, `Incremental.swift`: every rebuild-time estimate says "on an M4 Pro (longer on Intel)".
12. `Help.swift`: the "Game threads" popup no longer marks 8 as measured and no longer claims "11 here"; it says it was
    not measured on Intel.
13. `Help.swift`, `experiments/bench.sh`: `-prewarm_panorama` is gone from Launch settings and the benchmark no longer
    adds it (opt-in with `PREWARM_PANORAMA=1`), because it was in the launch options when the game started failing with
    `VK_ERROR_DEVICE_LOST` on this Mac.
14. `KosmicKrisp.swift`, `TextLibs.swift`, `main.swift`: both experimental options are hard-off (`…Present = false`):
    no rows, not even in the preview, and the game is always started with Steam's own command. The code stays only
    because the default mode's Metal-folder bookkeeping shares it.

Identity, updates, credit

15. Name "Dota 2 Launcher Intel", bundle identifier `io.github.<owner>.dota-2-launcher-intel`, data folder
    `~/Library/Application Support/Dota2LauncherIntel/`, so nothing is shared with an upstream copy.
16. `AppUpdate.swift`, `Help.swift`: the app's own updates are off (no check, no menu items, no window line, no install,
    no network request); `--update-check` says so. Upstream's releases are Apple Silicon builds and must never be
    installed over this app.
17. About window and README credit vprodan and link upstream; `LICENSE` and `THIRD_PARTY_NOTICES.md` are kept.

What was checked and needed no change: `-arch x86_64` everywhere else (Fossilize, cachetool, fozsynth, the replay
helper were already x86_64, because Dota is), the Apple Silicon "requirement" is only in the README (the code has no
such check), the pre-flight warnings (Low Power Mode, memory pressure, thermal state, display refresh) mean the same on
Intel, and every API newer than macOS 12 is behind `#available` (the Swift compiler refuses one that is not).

## What is not known on Intel

- **The engine table** (`src/invoker-engine.txt`: render-target formats, blend and depth state per pass) was learned
  from captures on Apple Silicon. If Dota picks other formats on an AMD GPU (a different depth format is the likely
  one), some derived pipelines will not match what the game asks for, and coverage is lower than upstream's 99.6%.
- **Apple's Metal cache** facts the rebuild relies on (entries keyed by the length of the executable's path, one entry
  per sibling pipeline per process: the "spread passes") were measured on Apple Silicon only.
- **Rebuild time**: about 12 minutes on an M4 Pro for the default first part; expect several times that here.
- **Anti-cheat**: see below.

## Install

1. On GitHub, https://github.com/hnalpha323/dota-2-launcher-intel: Actions > build > the latest green run > Artifacts > **Dota2LauncherIntel**. Unzip it (it
   holds `Dota2LauncherIntel-<version>.zip` and its `.sha256`); check the hash, then unzip the inner zip:
   `cd ~/Downloads/Dota2LauncherIntel && shasum -a 256 -c *.sha256 && ditto -x -k Dota2LauncherIntel-*.zip .`
2. Move `Dota 2 Launcher Intel.app` to `/Applications`.
3. First start (it is signed ad hoc, not notarized). On macOS Sequoia, right-click > Open no longer opens such an app:
   double-click it, close the warning, then System Settings > Privacy & Security > scroll to "Security" > **Open
   Anyway** next to "Dota 2 Launcher Intel", and confirm with your password. Once.
   The app runs helper programs from inside itself and copies of them; macOS may block those separately while they
   carry the download's quarantine mark. Removing the mark from the app you built yourself avoids that:
   `xattr -dr com.apple.quarantine "/Applications/Dota 2 Launcher Intel.app"`
4. Check what it sees, in Terminal: `"/Applications/Dota 2 Launcher Intel.app/Contents/MacOS/Dota2Launcher" --gpus`
   It must say `<- caches built for this one` next to the **AMD Radeon Pro 5500M**. If it does not, stop and do not
   rebuild.

## Use

Exactly as upstream (README, "Play through the launcher"): open the app instead of pressing Play in Steam, press
**Rebuild shaders** with Dota closed, then **Play**. Keep your Steam launch options as they are
(`-vulkan -high -novid +map_enable_background_maps 0`); the app adds nothing to them unless you set it as Steam's
launch option and turn on a Launch setting. Do not add `+map_enable_portrait_worlds 0` or `-prewarm_panorama`.
`~/Library/Application Support/Dota2LauncherIntel/launcher.log` shows the GPU lines (`gpu: ...`, `rebuild: for GPU ...`).

## Back up first, and the one-line restore

With Dota and the app closed:

```bash
B="$HOME/Dota2-shadercache-backup"; G="$HOME/Library/Application Support/Steam/steamapps/common/dota 2 beta/game/dota/shadercache"; M="$(getconf DARWIN_USER_CACHE_DIR)com.valvesoftware.dota2/com.apple.metal"; mkdir -p "$B" && cp -Rp "$G" "$B/shadercache" && { [ -d "$M" ] && cp -Rp "$M" "$B/com.apple.metal" || echo "no Metal cache yet"; } && ls -la "$B"
```

Restore (Dota closed; first removes what the app built and its record of it, so it does not put its own cache back):

```bash
B="$HOME/Dota2-shadercache-backup"; G="$HOME/Library/Application Support/Steam/steamapps/common/dota 2 beta/game/dota/shadercache"; M="$(getconf DARWIN_USER_CACHE_DIR)com.valvesoftware.dota2/com.apple.metal"; "/Applications/Dota 2 Launcher Intel.app/Contents/MacOS/Dota2Launcher" --clean remove; rm -rf "$G" "$M" && cp -Rp "$B/shadercache" "$G" && { [ -d "$B/com.apple.metal" ] && cp -Rp "$B/com.apple.metal" "$M"; true; }
```

Inside the app: Advanced settings > **Remove the shader caches** (with "Restore the game's file" to put back the
game's own cache file from before the first rebuild).

## Measuring (before and after)

Offline only (docs/offline-testing.md): Steam > Go Offline first; `bench.sh` refuses otherwise and runs the game with
`-insecure` in a network sandbox. Your settings come from Steam's userdata `video.txt` (exclusive fullscreen,
1920x1200), so leave them as you play.

1. A replay: in Dota (online, before going offline) download the replay of a recent match with big fights; it lands in
   `game/dota/replays/<match id>.dem`. Copy it to `.local/replays/` of a clone of this repository. A replay stops playing
   after a Dota update, so measure before and after on the same game build.
2. Find a fight window (frame counters are about half of replay ticks): one long run, then the frames that hitch:
   `DEMO=.local/replays/<id>.dem PLAY_FIRST=<a> PLAY_LAST=<a+12000> FIGHT_FIRST=<a+150> FIGHT_LAST=<a+11850> experiments/bench.sh --i-am-offline scout`
   then `experiments/worst-frames.py .local/results/bench-scout-*` and pick 901 frames (`FIGHT_LAST - FIGHT_FIRST = 900`)
   around a cluster; set `PLAY_FIRST` 250 below and `PLAY_LAST` 50 above.
3. Before (stock caches, Apple's cache warm): one warm-up run, then three:
   `export DEMO=... PLAY_FIRST=... PLAY_LAST=... FIGHT_FIRST=... FIGHT_LAST=...`
   `CACHE_STATE=warm experiments/bench.sh --i-am-offline stock-1` (and `-2`, `-3`)
4. Rebuild in the app (Rebuild shaders), then one first-sight run (`CACHE_STATE=cold ... rebuilt-first`) and three warm
   (`CACHE_STATE=warm ... rebuilt-1`, `-2`, `-3`).
5. Compare: `experiments/ab-compare.py -a stock -b rebuilt --cache warm`. Fill in:

| Window | Variant | Runs | Worst frame (ms) | 1% low (FPS) | Hitches per fight |
| --- | --- | --- | --- | --- | --- |
| (yours) | stock, warm | 3 | | | |
| (yours) | rebuilt, first sight | 1 | | | |
| (yours) | rebuilt, warm | 3 | | | |

6. Then a bot match (Steam still offline: Play Dota > Custom lobby / local bot match) and watch the first fights.

If the rebuilt caches show no measurable difference (ab-compare says so when the ranges overlap), restore the backup
and stop: the port has then answered its question for this Mac.

## Anti-cheat, before you play online

Nobody knows how Valve's anti-cheat (VAC) treats a pipeline cache file that was built outside the game. The app loads
nothing into the game and changes no game program, and the file holds only shader code the game would have produced
itself, but there is no statement from Valve and no guarantee. Playing online with it is your own risk. Before going
online after benchmarking: no `-insecure`, nothing experimental in the launch options, Steam back online.

## Uninstall

Dota closed: Advanced settings > **Remove the shader caches** (or `--clean`), quit the app, move it to the Trash,
then delete `~/Library/Application Support/Dota2LauncherIntel/` and, if you set it, the app from Steam's launch
options. `defaults delete io.github.<owner>.dota-2-launcher-intel` removes its settings. Restoring the backup above
puts back exactly what was there before.

## Building it yourself

`make dist DOTNET=<.NET root with SDKs 9 and 11> FORK_REPO=<owner>/<repo>` on a Mac with Xcode 26, cmake and ninja;
or push to this repository and let Actions build it.
