<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/launcher-icon-Dark.png"><img src="docs/images/launcher-icon-Default.png" width="128" alt="Dota 2 Launcher Intel app icon"></picture></p>

<h1 align="center">Dota 2 Launcher Intel</h1>

<p align="center"><b>An Intel Mac port of <a href="https://github.com/vprodan/dota-2-launcher">Dota 2 Launcher</a> by vprodan.</b><br>Complete shader caches for Dota 2 on an Intel Mac with an AMD GPU. Not measured on Intel yet.</p>

> [!IMPORTANT]
> **This is a port, not the original.** Dota 2 Launcher is the work of **vprodan** (the "Dota 2 Launcher authors",
> MIT): <https://github.com/vprodan/dota-2-launcher>. Every measurement, finding and design in this repository is
> theirs and was made on an Apple Silicon Mac (M4 Pro). This fork, made from upstream commit `facfe92` (1.2.0), only
> makes the app run on an Intel Mac: everything is built for x86_64, the shader caches are built for the GPU the game
> uses on a dual-GPU MacBook Pro (the AMD Radeon), the experimental options that load code into the game are left
> out, and the app never updates itself from upstream's (Apple Silicon) releases. What changed, how to install, back
> up, measure and remove it: **[docs/INTEL-PORT.md](docs/INTEL-PORT.md)**. Please report problems with the port here,
> not upstream.
>
> Below is upstream's README with the parts that differ for the port marked. Where it says "Dota 2 Launcher.app",
> the port's app is "Dota 2 Launcher Intel.app", and its data folder is `~/Library/Application Support/Dota2LauncherIntel/`.
> The two experimental options described below are not in the port.

<p align="center">
<a href="#install"><b>Install</b></a> ·
<a href="#how-it-works"><b>How it works</b></a> ·
<a href="#results"><b>Results</b></a> ·
<a href="docs/FINDINGS.md"><b>Experiment log</b></a>
</p>

Dota 2 for macOS renders through MoltenVK (Vulkan on Metal). The stock game translates its shaders again in every
new process, compiles them again whenever Apple's shader cache is empty, and stalls for both in the middle of
fights. **Dota 2 Launcher** sits in front of the game: it rebuilds the game's own shader caches from your
installed game files with the game closed, keeps them complete, and then starts Dota through Steam. It modifies no
game program and loads nothing into the game.

| Measured on an M4 Pro (build 6988, timedemos of three team fights, warm) | Stock game | With the rebuilt caches |
| --- | --- | --- |
| Worst frame | 93-128 ms | **26.9-39.4 ms** |
| 1% low | 15.8-22.6 FPS | **38.0-49.1 FPS** |
| Hitches per fight | 14-24 | **3-4** |

<sub>One machine, three fight windows, 3 runs each, 1920x1080 fullscreen with FSR at 80% render scale; the stock
cache pair (the one the game wrote on build 6986) against the app's full set (355 MB), Apple's cache warm for both (per window in [Results](#results)).
Every number has an entry in the [experiment log](docs/FINDINGS.md).</sub>

> [!NOTE]
> Not affiliated with Valve. No game files or shaders are included or distributed.

<p align="center"><img src="docs/images/launcher-window.png" width="640" alt="The Dota 2 Launcher window: cache status, progress, the Play button"></p>

## Requirements

- **Port:** an Intel Mac. Everything in the app is x86_64 and runs natively; no Rosetta. Built for macOS 12.0 or
  later; made for a MacBook Pro 2019 (Radeon Pro 5500M) on macOS 15.7.1, where it has not been measured yet.
- *Upstream:* a Mac with Apple Silicon and Rosetta 2; tested only on macOS 27.2 on an M4 Pro.
- Dota 2 installed through Steam (any Steam library folder; the app finds it from Steam's own records).

## Install

### 1. Get the app

**Port:** the port has no releases. Take the zip from the latest green run of this fork's **build** workflow
(Actions > build > Artifacts > Dota2LauncherIntel), or build it as below; the steps, including the first start on
macOS Sequoia, are in [docs/INTEL-PORT.md](docs/INTEL-PORT.md#install). Building also needs the .NET 11 SDK (the
ValveResourceFormat CLI is built from source for x86_64).

*Upstream:* get `Dota2Launcher-<version>.zip` from the
[Releases page](https://github.com/vprodan/dota-2-launcher/releases/latest), unpack it and move
`Dota 2 Launcher.app` to Applications. The app is not notarized by Apple (it is signed ad hoc), so macOS blocks the
first start: open it once, close the warning, then allow it under System Settings > Privacy & Security > Open Anyway.
That is needed once. (Whether this one approval also covers the helper tools inside the app, which do the rebuild,
is not tested yet on a downloaded copy; an app you build yourself is not affected.)

**Or build it** from a git clone (not the "Source code" zip: the build needs git for the Fossilize submodule). You
need Xcode 26 or newer (the Command Line Tools alone also work, with a flat icon), `cmake` and `ninja`
(`brew install cmake ninja`), the [.NET 9 SDK](https://dotnet.microsoft.com/download/dotnet/9.0) (in another place
than `/usr/local/share/dotnet`, add `DOTNET=<that folder>` to `make`) and a network connection for the first build:

```bash
git clone https://github.com/vprodan/dota-2-launcher.git && cd dota-2-launcher && make install
```

This builds Fossilize (a few minutes), downloads the
[ValveResourceFormat](https://github.com/ValveResourceFormat/ValveResourceFormat) CLI 21.1 (checked against its
release's SHA-256) and puts `Dota 2 Launcher.app` into `/Applications` (`make install PREFIX=<folder>` puts it
elsewhere). A Dota install is not needed to build. Everything the app needs is bundled inside it.

### 2. Play through the launcher

**Open Dota 2 Launcher instead of pressing Play in Steam.** Since 2026-11-29 the app builds nothing by itself unless
you ask: when the shader caches need building (the first time, after a macOS update, after a Dota update) the window
says so and how long it takes, and **Rebuild shaders** starts it. Tick **Build the shader
caches automatically** (the checkbox above "Start Dota 2 automatically") to have that work start by itself whenever the app opens or the game
quits; putting back caches the app already kept (seconds) always runs. The first build takes about 12 minutes on an
M4 Pro, about half an hour with the higher shader quality (measured 12.1 and 32 min in the app's own rebuild, before
the spread passes of that first part learned to stop early on 2026-11-27; expected to be shorter now, not measured end
to end). Leave the game closed meanwhile, or press **Skip and play** and let it finish another time (if Dota is started
from Steam during the work, the work stops at once and keeps its finished steps). Then the app shows
the cache status, does any work that is due, and waits for you to press **Play**; it asks Steam to start the game, so
the game runs exactly as if started from Steam. Tick "Start Dota 2 automatically" to have it start the game by itself
when nothing is due (not after a failed or stopped rebuild); hold **Option** while opening the app to skip that once.
With automatic building off, the game also starts when a build is due but not run: the window keeps saying it is due.
When Low Power Mode is on, memory is short, the Mac is hot or the main display runs below its top refresh rate, a line
under the status says so and where to change it (at most three); it never holds anything back.

The window stays open while you play and checks the caches again when the game quits. Closing the window does not
stop work; **Quit** (Cmd+Q) stops it, keeps every finished step, and warns first when a step that has run a while would
start over. Advanced settings has **Build the full set** (see [Features](#features)) and **Remove the shader caches** (see [Uninstall](#uninstall)). Starting Dota straight from Steam still works; it just skips the check, so after a
macOS update the caches are not rebuilt until you open the launcher once.

<details>
<summary><b>Use it as a Steam launch option instead</b></summary>

Put `"<path to the app>/Contents/MacOS/Dota2Launcher" %command%` into Steam's launch options for Dota 2, and Steam's
own Play button goes through the app. Steam accepts the quoted path (checked 2026-11-30). Do not put `NAME=value` in front of it: Steam on macOS then fails with
"OS Error 260".

</details>

### Updating the app

**Port:** the app's own updates are turned off: it never checks for, downloads or installs another version, because
upstream's releases are Apple Silicon builds. A new version of the port comes from a new build of this fork.

*Upstream:* since 1.1.0 the app updates itself: the app menu's **Check for Updates...** (and, with **Update Automatically** on,
a line in the main window) says whether a newer version exists, and **Install** downloads it from this project's GitHub releases, checks it and puts it in place of the running copy (the
app's path stays the same, so a Steam launch option keeps working). It asks first, never installs by itself, and
keeps the version before as a hidden copy next to the app (`.Dota 2 Launcher.previous.app`) until the next update.

- **What is sent:** with **Update Automatically** on (the default) the app asks github.com once a day
  whether a newer version exists. Nothing about you or this Mac is in the request: only the app's version and a fixed
  language. With it off, the app contacts the network only when you choose **Check for Updates...**.
- **What the trust rests on:** the app is not notarized and has no Apple developer identity. An update is trusted
  through the HTTPS connection to GitHub, this repository's ownership, the SHA-256 that GitHub publishes for the zip,
  and the app's own checks of the download (size, digest, contents, signature, bundle identifier, version).
- **Going back by hand:** quit the app, move `Dota 2 Launcher.app` to the Trash, and rename the hidden copy next to it
  (Cmd+Shift+. shows it in Finder) to `Dota 2 Launcher.app`.

### After updates

With **Build the shader caches automatically** off (the default) the app only says that work is due after an update;
press **Rebuild shaders** to run it. With it on, the work below starts by itself.

- **macOS update:** the launcher rebuilds both caches when the macOS build or the cache identity changes (tested by
  emptying the caches with the earlier script version of the launcher, not with a real macOS update). After a macOS
  minor update the game itself also resets your video settings once.
- **Dota update:** the launcher checks what changed (seconds to minutes) and rebuilds only when the update brings new
  pipelines. In the first real update it met (6988 -> 6997, 2026-11-27) 49 model files changed, 3 particle files were gone, no shader file and
  no pipeline changed; the check took 28 s and rebuilt nothing. An update that brings new pipelines has not been seen yet, so
  updating only those into the installed caches (built, passed an offline test) stays off.
- **Video settings change:** turning on shadows, ambient occlusion, deferred lights or specular, or high-quality
  water switches Dota to its higher shader quality level (stored when the game quits); the default level's caches
  then cover only 31-53% of what is drawn (offline, on test captures; measured in that direction only), so the window says a rebuild is due. The
  level you leave is kept, so switching back takes seconds (21 s and 8 s, checked in the app). The new effects may
  stutter until the game restarts. FSR and render scale do not change what is drawn: with every quality
  setting off, FSR off and render scale 0.5 the set held 630/632 of the pipelines, with FSR off and render scale 1.0
  641/643 (99.7%; one capture of one window each, offline, 2026-11-25). The output resolution was not
  varied (reference: 1920x1080 fullscreen).

### Uninstall

With Dota closed, press **Remove the shader caches** under Advanced settings (or run
`"/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher" --clean`). It asks first, then removes what the app
built: its cache file in the game (when the app kept the game's own file from before its first rebuild, **Restore the
game's file** puts it back and **Remove** leaves no file there; `--clean` restores, `--clean remove` does not; the
index `shaders.cache` stays), Apple's Metal cache for Dota and the app's `caches/` folder. The game is then stock:
its first start takes minutes and fights hitch. What the app read from the game files (`invoker/`) and `launcher.log`
stay. Then delete the app (and the launch option if you set one) and, if you like, its data folder
`~/Library/Application Support/Dota2Launcher/`.

By hand instead: copy `caches/original/shaders.cache.blob` from that folder (if it exists) back into
`game/dota/shadercache/vulkan/` of the install with the game closed, and delete Apple's Metal cache for Dota, the
folder `com.valvesoftware.dota2/com.apple.metal` in `$(getconf DARWIN_USER_CACHE_DIR)`.

---

## Experimental: optimised text libraries

In the release zip since 1.0.0 (from source: `make textlibs`), off by default.

Valve ships the game's text libraries (HarfBuzz, Fontconfig, FreeType and others, 2014 versions) compiled without
optimisation. The first use of a font then costs a long frame. Advanced settings > **Text libraries (experimental)**
loads copies of five of them (HarfBuzz, Fontconfig, FreeType, Pango, PangoFT2) built from the same versions with
optimisation, with Valve's changes reproduced so the text is byte-identical (checked on 1,148 sets of glyphs from the game's 41 font
files and on 117 Pango layouts before the option can be used).

The rebuilt Pango also remembers which fonts the game used (a small list in the app's data folder) and prepares them
while the game loads, from the second start on. **Prepare fonts** in the same row fills that list from the game's own
style files with Dota closed (about half a minute), so the first match is prepared too.

Measured on an M4 Pro (FINDINGS 2026-12-01): the two known text hitch frames become ordinary frames (27 -> 13 ms and
29 -> 11 ms; warm runs, two replay windows, 3 runs per variant). The average FPS is the same. The 1% low in a fight
window was 42 -> 45 FPS in two clean series with three of the libraries; in the noisier series with all five and the
pre-warm the lows were within the spread.

What to know before using it:

- It loads this app's own libraries into the game. Everything else in this app, apart from the KosmicKrisp option
  below, keeps the game as Valve ships it. It has never been tested online: this project tests offline only.
- It works only when Steam starts the game through the app's launch option (the row shows the steps), because the
  app has to start the game itself to put its libraries first. The tests started the game through a wrapper that
  stands in for that option; a start by Steam itself and cold starts are not checked.
- After a Dota update that changes any of the game's text libraries the option switches itself off until the app is
  rebuilt and checked against the new files; the game then starts as usual.

## Experimental: KosmicKrisp instead of MoltenVK

In the release zip since 1.0.0 (from source: `make kosmickrisp`), off by default, for testing.
Advanced settings > **KosmicKrisp (experimental)** runs the game on Mesa's KosmicKrisp Vulkan driver (Vulkan on Metal
4, built for x86_64 with 17 patches ported from [steamac](https://github.com/fxgl/steamac) and four of ours) instead of
Valve's MoltenVK.

**It is not faster.** Measured on one M4 Pro at 2560x1440 with FSR, with Steam in Offline Mode, against MoltenVK
with this app's caches ([FINDINGS 2026-11-30](docs/FINDINGS.md), the first two series; two later ones with newer builds of the driver show a gap
of 2.4-3.1 FPS as well): average 76.2-76.9 against 79.0-79.9 FPS
(3-4% lower), 1% low 41.2-43.6 against 40.9-43.3 FPS (the same), worst frame about 1-1.5 ms longer, fewer hitches.
With the app's own driver, cache and start, the first start on the cache built with Dota closed was as smooth as later
ones (76.3 FPS, 1% low 42.9, worst frame 28 ms: the one undisturbed first start of three, with the driver of
2026-11-30; a later fix to its cache was not run in the game). One fight window, 3-4 interleaved pairs per series; in the second
series the app was started as Steam's launch option starts it. Started by Steam itself it was checked twice with earlier builds of the driver, not with the latest. The
Steam overlay (Shift+Tab) opens on KosmicKrisp since the driver presents through the Metal call the overlay hooks (same
speed: 76.2-76.5 against 79.2-79.7 FPS; checked with the overlay library passed as Steam passes it, and by hand in a
start by Steam itself; FINDINGS 2026-11-30, "The Steam overlay on KosmicKrisp").

Fixed on 2026-12-02 (FINDINGS, "The missing heroes on KosmicKrisp traced..." and "The Metal HUD on KosmicKrisp..."):
some heroes were partly not drawn (the game passes an invalid alpha swizzle for its BC1 textures; our patch `0021`),
and Apple's Metal HUD blinked (our present path; patch `0019`).

On Dota build 7004 (FINDINGS 2026-12-03) the gap is larger: 73.4-73.7 against 78.7-79.0 FPS, 1% low 33-38 against
41-45. Since 1.2.0 the driver encodes the game's commands at submit (deferred recording): in 6 of 6 interleaved pairs
the worst frame is lower and the 1% and 0.1% lows are higher than without it (1% low 36.2-41.0 against 33.7-38.4), the
average the same; MoltenVK stays steadier. Moving that work off the game's threads entirely did not close the average
gap (FINDINGS 2026-12-03, "Where KosmicKrisp's game threads wait...").

**It puts this app's code into the game**: a small library named `libMoltenVK.dylib` that the game loads instead of
Valve's, and which hands Vulkan to the KosmicKrisp driver. Everything else in this app keeps the game as Valve
shipped it; this option does not. Use it offline (local lobbies, the demo, replays) if you are unsure how Valve's
anti-cheat treats it.

How to use it:
1. Turn on **Use KosmicKrisp (experimental)** and press **Rebuild shaders** (with Dota closed). While the switch is on,
   Rebuild shaders builds the KosmicKrisp cache after the app's own shader caches it is made from (about 290 MB on disk
   for the default build, about 7 minutes more on an M4 Pro); with "Build the shader caches automatically" on it is
   built by itself. Starting Dota stops it; what was compiled is kept. After a macOS or app update, or a Dota update that
   changes the app's shader caches, it is due again, and until it is rebuilt the game starts on MoltenVK. After any Dota
   update the game starts on MoltenVK until the app has checked its caches.
2. Set the app as Dota 2's launch option in Steam (the **?** button next to the row's switch shows the exact text):
   Dota 2 > Properties > General > Launch Options: `"<path to the app>/Contents/MacOS/Dota2Launcher" %command%`.
   The driver can only be given to the game by a program that starts the game binary itself; Steam and the game's
   `dota.sh` drop the variable that does it.
3. Start Dota 2 from Steam or with **Play**. The line under the switch says with a green dot when the next start uses
   it.

Turn it off to go back to MoltenVK (the launch option can stay). Both drivers fill the same Metal cache macOS keeps
for Dota, which drops its oldest entries when full, so the app keeps one Metal cache folder per driver and puts the
right one in place before each start and each build (a rename, instant). **Remove the shader caches** also removes the
KosmicKrisp cache and the kept folder.

## Features

- **Complete caches from your own game files.** The app reads the installed shaders, materials, models and particle
  effects and derives the pipelines the game draws, with their full Metal render state: 1.74 million on build 6988,
  99.6% of the pipelines in two test captures it was not learned from (offline, default shader quality). Nothing is captured on your Mac and no
  cache file comes from anyone else. At the higher shader quality it builds a larger set (7.2 million pipelines).
- **A first part now, the rest on request.** A rebuild installs the pipelines a table learned from Steam's own Linux
  pre-cache list says are drawn (about a fifth) and stops. Offline it hits what the full set hits on all 32 test
  captures (at the higher quality level with one row learned from the project's own captures), and in the game it
  showed no measurable difference to the full set at first sight (default level; no window worse at the higher one). **Build the full set** builds the rest (about 40
  minutes more at the default level, about 1 h 45 min at the higher one). If some of its shaders do not compile, the
  first part stays as the finished install.
- **Rebuilds itself when something changes.** A stamp records the macOS build, the game's MoltenVK, where the game is,
  the game files and the shader quality setting; the app rebuilds only what is due ([After updates](#after-updates)).
  **Skip and play** plays now; the rebuild goes on from its last finished step next time.
- **First start in seconds.** The rebuild runs from a helper whose path and file name are as long as the game's, so
  Apple's Metal cache files the compiled shaders where the game looks for them: 15-16 s instead of 466-475 s
  (2026-11-24, on sets of the capture-based rebuild used before 2026-11-25; not re-measured on the current one).
- **Repairs a damaged cache in a second.** The app keeps a copy of what it installed and checks the file's hash before
  every start; if it changed, the copy goes back in about a second (on the same disk as the app's data; otherwise the
  app rebuilds). A file with random bytes in it made MoltenVK abort in the project's checking tool, so the game would
  likely quit at start (not seen in the game).
- **Nothing injected.** The app asks Steam to start the game (`steam://rungameid/570`), as Steam's Play button does.
  The only game file that changes is the pipeline cache file, which the game itself owns. How Valve's anti-cheat
  treats such a file is not known ([Risks and unknowns](#risks-and-unknowns)).
- **Measured, not guessed.** Every change to what the game sees was measured with the same offline benchmark before
  it became the default, negative results included ([experiment log](docs/FINDINGS.md)).
- **Also in the box:** System Info (display, memory, thermal state, the engine table's Dota build), a command line
  (`--info`, `--rebuild`, `--repair`, `--system`, `--plan` and more; `--help`), the benchmark harness for maintainers
  ([`experiments/`](experiments/README.md)) and Liquid Glass icons drawn in code ([App icons](#app-icons)).

---

## How it works

Every pipeline the GPU draws with passes through two steps, each with its own cache, and the stock game leaves both
incomplete:

```mermaid
flowchart LR
    need(["The game needs<br/>a pipeline"]) --> q1{"In MoltenVK's<br/>pipeline cache?"}
    q1 -->|yes| read["Read the<br/>Metal source"]
    q1 -->|no| conv["Translate<br/>SPIR-V to Metal source"]
    read --> q2{"In Apple's<br/>Metal cache?"}
    conv --> q2
    q2 -->|yes| load["Load the<br/>compiled code"]
    q2 -->|no| comp["Compile for the GPU<br/>(tens of ms)"]
    load --> draw(["Draw"])
    comp --> draw
    classDef slow fill:#fde2e1,stroke:#c0392b,color:#000
    classDef fast fill:#e3f4e1,stroke:#2e7d32,color:#000
    class conv,comp slow
    class read,load fast
```

1. **MoltenVK pipeline cache** (`game/dota/shadercache/vulkan/shaders.cache.blob`). The game compiles on worker
   threads, each with its own `VkPipelineCache`, and never merges them into the cache it saves: in a logged run on
   build 6986 the saved cache held 17 shaders (23 KB), and the new process translated 777 again.
2. **Apple's Metal cache** (one folder per app, chosen by bundle identifier). When it is empty, everything compiles
   again as the game shows it.

The app rebuilds both with the game closed, from the installed game files alone (the steps as a diagram are in
[`docs/shader-cache.md`](docs/shader-cache.md#what-the-app-does)):

- **Derive.** The game files state the shaders, materials, models and effects; the engine facts they do not state
  (render-target formats, blend and depth state, vertex layouts) come from a small table built into the app, learned
  once from the project's own offline test captures.
- **Replay.** Fossilize builds every pipeline against the game's own MoltenVK, from a helper that carries Dota's
  bundle identifier at a path as long as the game's, so the game's next start finds the compiled code.
- **Spread passes.** Metal appears to file sibling pipelines that differ only in state the shader never sees as one
  entry, so short passes replay them one process at a time (199 for the full set on build 6988; the first part
  schedules 189 and stops early once they add nothing).
- **Before every start** the app checks both caches, puts back its copy as needed and says when a rebuild is due
  (or runs it, with automatic building on)
  ([incremental rebuild](docs/incremental-rebuild.md) after a Dota update).

Before 2026-11-25 the app rebuilt from a one-time capture of the game's pipelines; that way was removed after the
rebuild from the game files matched it in the game. The project's names for these ways (Alchemist, Rubick, Tinker,
Oracle, Invoker) are explained in [`docs/ways.md`](docs/ways.md). The full explanation, with every step and what it
does not fix: [`docs/shader-cache.md`](docs/shader-cache.md).

---

## Results

Measured on a MacBook Pro (M4 Pro, macOS 27.2) on 2026-11-25, as timedemos of replay windows, a fresh game process
per run, with Steam in Offline Mode. Build 6988, 1920x1080 fullscreen, FSR, render scale 80%. The stock cache pair
against the app's rebuild (full set), 3 warm runs per window and variant, interleaved; Apple's cache is warm for both,
so "stock" is the stock game on its second and later starts. "Hitch" is a frame longer than twice the run's median.

| Window | Avg FPS, stock / rebuilt | 1% low | Worst frame | Hitches |
| --- | --- | --- | --- | --- |
| blast | 79.1-79.3 / 83.2-83.8 | 19.8-19.9 / 38.0-45.6 | 94-124 / 27.6-39.4 ms | 14-17 / 3-4 |
| timid | 87.4-87.7 / 92.8-93.6 | 15.8-16.6 / 48.8-49.1 | 112-128 / 26.9-28.0 ms | 20-24 / 3 |
| wallachia | 87.7-88.0 / 92.1-92.6 | 21.5-22.6 / 46.1-47.0 | 93-101 / 28.2-30.7 ms | 17-18 / 4 |

With Apple's cache emptied (an earlier test on build 6986 at 1512x982, FSR off, one run each, the capture-based
rebuild), the first fight had a 398 ms worst frame and 57 hitches with a complete pipeline cache alone, and 30 ms and
6 hitches with both caches rebuilt first.

### What the numbers do not show

- **First sight can still hitch.** The rebuild misses 0.2-0.7% of each test capture's pipelines it was learned from
  (0.4% on two stretches it never saw), and Apple's GPU driver compiles small texture-copy programs the first time each
  kind of upload happens ([`docs/shader-cache.md`](docs/shader-cache.md#what-it-does-not-fix)).
- **The worst frames include the harness.** About 6.6 s into playback every timedemo has a start event of its own;
  in warm runs with complete caches the worst frame is usually that event, not the fight (the longest fixed frame
  of the fight itself was 24-27 ms in blast; random 30-45 ms frames, cause unknown, appeared in 6 of 9 later warm
  blast runs, 2026-11-25).
- **The first part alone** (the default) was compared with the full set only cold, at first sight (no measurable
  difference in five windows at the default shader quality, no window worse at the higher one); it was not compared
  with the full set in warm runs.
- **A timedemo is not a live match.** It measures engine throughput on a replay. The frame cap applies: `fps_max` 240
  in the runs above, 120 in the 2026-11-20 runs. One machine, a handful of replays.

Detailed and historical measurements (the first-sight comparison of the current rebuild, the capture-based results on
build 6986, predicted shaders, and other findings): [`docs/results.md`](docs/results.md).

---

## Configuration

The app has no FPS or pacing settings beyond one measured choice, on purpose: every switch within what Valve ships that
was measured here made no measurable difference or made things worse ([other findings](docs/results.md#other-findings)).
Advanced settings > **Launch settings** (all off by default) adds plain launch options to the game's command when
Steam starts it through the app's launch option: Apple's Metal HUD, skip the intro video, `-prewarm_panorama`, the
developer console and game threads (8 measured about 1.5% more average FPS). Each is a switch the game's libraries
have (checked on build 6999). A flag already in
Steam's own options is not added twice; the app's game threads replace a `-threads` there. The one mixed
result, portrait animation off in the video settings, gained 2% average FPS with a worse 0.1% low and a worst frame
about 1.5 ms worse (one window, 3 runs). The fight windows are limited by the CPU.

You need no game launch options. `-high` is refused by macOS, and `-prewarm` and `map_enable_background_maps` do
not exist in build 6988 or 6999 (FINDINGS 2026-11-25 and 2026-12-02). Whatever you put into Steam's launch options for Dota 2 still applies
when the launcher starts the game. Avoid `+fps_max` there: the game saves it into your `machine_convars.vcfg`, and
it stays after you remove the option.

## Risks and unknowns

- **Anti-cheat:** it is not known how Valve's anti-cheat treats a pipeline cache file that was built outside the
  game. The launcher loads nothing into the game in normal play, and the file holds only shader source the game
  would have produced itself, but there is no guarantee. Use at your own risk.
- **Higher video settings** (shadows, SSAO, deferred lights, high-quality water): covered by a separate, larger set;
  its rebuild and its first sight in the game with every such setting on are measured (FINDINGS 2026-11-26), settings
  between those and the default are not, nor the game after switching back with the kept copy of Apple's cache.
- Game updates can change any of this. The rebuild depends on the game's MoltenVK revision, and the built-in
  engine table on how the engine draws (it may need refreshing after a large update).
- The caches and the app's export of the game files are derived from Valve's shaders. They stay on your Mac; do not
  publish them.

---

## Developing

Every experiment in this repo runs with Steam in Offline Mode ([`docs/offline-testing.md`](docs/offline-testing.md)):
the benchmark script refuses to start the game otherwise, blocks its network access with a sandbox, and starts it
with `-insecure`. The rules: one variable per experiment, at least three runs per variant, and an entry in
[`docs/FINDINGS.md`](docs/FINDINGS.md) for every experiment, negative results included.

- [`docs/README.md`](docs/README.md): an index of the documentation.
- [`docs/results.md`](docs/results.md): detailed and historical measurements.
- [`docs/MAINTAINING.md`](docs/MAINTAINING.md): how the pieces fit, what to do when the game or macOS changes, how
  to run experiments, and the open work ("Open items"; what is settled is listed after it).
- [`CHANGELOG.md`](CHANGELOG.md): releases.
- `make dist` zips the app (ad hoc signed); `.github/workflows/build.yml` builds the zip and attaches it to a release
  on a version tag (not run yet).

The app keeps its data (the game-file export, cache backups, log) in `~/Library/Application Support/Dota2Launcher/`.
What each folder of the repository holds is in [`docs/MAINTAINING.md`](docs/MAINTAINING.md).

## App icons

Both apps have layered Liquid Glass icons, so macOS draws them in each of its icon appearances. They are drawn in
code at build time (`src/launcher/icon.swift` and `icon.json`, compiled with `actool`); the pictures below are
previews made by `make -C src readme-icons`.

| | Default | Dark | Clear | Tinted |
| --- | --- | --- | --- | --- |
| Dota 2 Launcher | <img src="docs/images/launcher-icon-Default.png" width="96" alt="launcher icon, default"> | <img src="docs/images/launcher-icon-Dark.png" width="96" alt="launcher icon, dark"> | <img src="docs/images/launcher-icon-ClearLight.png" width="96" alt="launcher icon, clear"> | <img src="docs/images/launcher-icon-TintedDark.png" width="96" alt="launcher icon, tinted"> |
| Built-in cache helper | <img src="docs/images/helper-icon-Default.png" width="96" alt="helper icon, default"> | <img src="docs/images/helper-icon-Dark.png" width="96" alt="helper icon, dark"> | <img src="docs/images/helper-icon-ClearLight.png" width="96" alt="helper icon, clear"> | <img src="docs/images/helper-icon-TintedDark.png" width="96" alt="helper icon, tinted"> |

The icons are this project's own drawings in the game's colours. The faint shapes on the red plate echo the layout
of the Dota 2 emblem, which is a trademark of Valve; this project is not affiliated with or endorsed by Valve.

## License

MIT, see [`LICENSE`](LICENSE). The packaged app contains programs built from Fossilize and its dependencies and the
ValveResourceFormat CLI (MIT); their licences are in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md), shipped
inside the app. MoltenVK is not part of the app: the helpers use the game's own copy (the repository holds only a text
stub to link against).
