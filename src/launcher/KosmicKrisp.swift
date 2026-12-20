// "KosmicKrisp (experimental)" in the window's Advanced settings: runs the game on Mesa's KosmicKrisp Vulkan driver
// (Vulkan on Metal 4) instead of Valve's MoltenVK. Off by default, and only in an app built with `make kosmickrisp`
// (the driver, the Khronos loader and the shim in Contents/Helpers/kosmickrisp/, game-launch in Contents/Helpers/;
// without them no row and no trace of the option). docs/MAINTAINING.md, "KosmicKrisp (experimental)"; measured: FINDINGS 2026-11-30 (about 3%
// lower average FPS than MoltenVK with the app's caches, the same 1% low, worst frames about 1 ms longer).
//
// It is the owner-accepted exception to "no code of ours in the game" (MAINTAINING, "What counts as safe"): the shim
// (src/kosmickrisp/shim.c) is loaded into the game as its libMoltenVK.dylib. It is loaded only when the game binary is
// started with the shim's folder first in DYLD_LIBRARY_PATH, which only a launcher that starts the binary itself can
// set (Steam's hardened client and the game's bash script drop DYLD_*; FINDINGS 2026-11-28). So it takes effect only
// when Steam starts the app as the game's launch option (main.swift, launchGame and gameLaunchCommand: the app becomes
// game-launch, src/launch/game-launch.c, which starts the game as dota.sh does). Nothing is written into the Dota install or Steam's settings.
//
// The cache: Mesa's shader cache, built with Dota closed (never by playing; FINDINGS 2026-11-29) by replaying the app's
// installed pipeline list (the first tier, or the full set when installed) from a same-length copy of the replay helper
// through the shim and the driver, so the game's first start on KosmicKrisp finds its shaders. It is keyed by the
// driver build, the macOS build and the installed list (Help.swift, kosmicKrispKeyFields); any change makes it due
// again, and the game then starts on MoltenVK until it is built again. The game build is not in the key: after a Dota
// update the game starts on MoltenVK until the app's update check has run (the stamp's build is then the game's), and
// the cache is due only when that check changed the installed list (FINDINGS 2026-11-30, "through Steam"). Rebuild shaders
// builds it after the shader work while the option is on, and so does the automatic work with building automatically on
// (owner, 2026-12-02; main.swift, startWork; Help.swift, kosmicKrispBuildFollows); until then the row had a button of its own.
// Everything is in caches/kosmickrisp/ (stamp.txt, mesa-<driver>/, work/ while it builds (with run/ and shim.log of its
// own), run/ with the shim's copy and its configuration for the game, shim.log), so "Remove the shader caches" removes it with the rest of caches/.
// The decisions and texts are pure functions in Help.swift ("KosmicKrisp"), tested by `make -C src test`.
import Cocoa

// MARK: - Locations

let kosmicKrispHelpers = helper("kosmickrisp")
let kosmicKrispShim = kosmicKrispHelpers.appendingPathComponent("libMoltenVK.dylib")
let kosmicKrispLoader = kosmicKrispHelpers.appendingPathComponent("libvulkan.1.dylib")
let kosmicKrispDriver = kosmicKrispHelpers.appendingPathComponent("libvulkan_kosmickrisp.dylib")
let kosmicKrispDir = dataDir.appendingPathComponent("caches/kosmickrisp")
let kosmicKrispStampFile = kosmicKrispDir.appendingPathComponent("stamp.txt")
let kosmicKrispWork = kosmicKrispDir.appendingPathComponent("work")
let kosmicKrispRunDir = kosmicKrispDir.appendingPathComponent("run")
let kosmicKrispLog = kosmicKrispDir.appendingPathComponent("shim.log")
/// The key of a build that failed (not stopped): the automatic work does not try that key again by itself.
let kosmicKrispFailedFile = kosmicKrispDir.appendingPathComponent("failed.txt")
func kosmicKrispMesaDir(_ driver: String) -> URL { kosmicKrispDir.appendingPathComponent("mesa-\(driver)") }

/// Whether this copy of the app carries the option. Intel port: never. This build bundles no KosmicKrisp driver, shim or
/// game-launch (src/Makefile), and the option loads code into the game, which the port does not do; the code stays only
/// because the default mode's Metal-folder bookkeeping shares it. With this false there is no row, no build and no start
/// on KosmicKrisp, whatever an earlier setting says.
let kosmicKrispPresent = false

/// The driver's identity (its SHA-256, first 8 bytes) and the macOS build: once per run of the app (the driver is in the
/// bundle; a macOS update restarts the app).
private let kosmicKrispDriverDigest = kosmicKrispPresent ? sha16(kosmicKrispDriver) : "-"
private let kosmicKrispMacOS: String = macOSBuild()

// MARK: - Apple's Metal cache per driver (Help.swift, "Apple's Metal cache per driver")

// Both drivers write the one Apple Metal cache folder for Dota (`metalCache`), whose cap drops the least recently used
// entries: the app keeps one folder per driver and moves the right one in place before a start, the work and the
// KosmicKrisp build (renames on one volume, under the rebuild lock, never while Dota runs; a record makes a cut swap
// finish at the next one). The marker metal-live.txt says whose folder is live (none: MoltenVK's).
let metalLiveMarker = kosmicKrispDir.appendingPathComponent("metal-live.txt")
let metalSwapFile = kosmicKrispDir.appendingPathComponent("metal-swap.txt")
func keptMetalFolder(_ driver: MetalDriver) -> URL { kosmicKrispDir.appendingPathComponent("metal-\(driver.rawValue)") }

func liveMetalDriver() -> MetalDriver { metalLiveDriver(try? String(contentsOf: metalLiveMarker, encoding: .utf8)) }

/// MoltenVK's Metal folder wherever it is now: the live one, or the kept one while KosmicKrisp's is live. The MoltenVK
/// caches' checks read it (metalLibraryBytes, readState's metalPresent), so a KosmicKrisp folder in place does not read
/// as "Apple's Metal cache was emptied".
func moltenVKMetalFolder() -> URL { liveMetalDriver() == .moltenVK ? metalCache : keptMetalFolder(.moltenVK) }

/// Runs the remaining steps of the swap `r` (metalSwapSteps); a failure after this call moved the live folder aside
/// puts it back and drops the record (the marker is unchanged). nil: done.
private func runMetalSwap(_ r: MetalSwapRecord) -> String? {
    let keptFrom = keptMetalFolder(r.from), keptTo = keptMetalFolder(r.to)
    let steps = metalSwapSteps(r, live: fm.fileExists(atPath: metalCache.path), keptFrom: fm.fileExists(atPath: keptFrom.path),
                               keptTo: fm.fileExists(atPath: keptTo.path))
    var movedAside = false
    for step in steps {
        do {
            switch step {
            case .liveToKept:
                try fm.createDirectory(at: kosmicKrispDir, withIntermediateDirectories: true)
                try fm.moveItem(at: metalCache, to: keptFrom)
                movedAside = true
            case .removeLive:
                log("metal: removing a Metal folder made during a cut swap (\(folderBytes(metalCache)) bytes) before \(r.to.name)'s goes in")
                try fm.removeItem(at: metalCache)
            case .keptToLive:
                try fm.createDirectory(at: metalCache.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: keptTo, to: metalCache)
            case .commit:
                if r.to == .kosmicKrisp { try "kk\n".write(to: metalLiveMarker, atomically: true, encoding: .utf8) }
                else if fm.fileExists(atPath: metalLiveMarker.path) { try fm.removeItem(at: metalLiveMarker) }
                try? fm.removeItem(at: metalSwapFile)
            }
        } catch {
            if movedAside, !fm.fileExists(atPath: metalCache.path), (try? fm.moveItem(at: keptFrom, to: metalCache)) != nil {
                try? fm.removeItem(at: metalSwapFile)
                log("metal: the swap to \(r.to.name)'s folder failed (\(error.localizedDescription)); \(r.from.name)'s is back in place")
            } else { log("metal: the swap to \(r.to.name)'s folder failed at \(step) (\(error.localizedDescription)); it is finished at the next swap") }
            return "Apple's Metal cache could not be switched to \(r.to.name)'s folder: \(error.localizedDescription)"
        }
    }
    return nil
}

/// Finishes a swap that was cut (its record is there); refused while Dota runs. nil: none, or finished.
@discardableResult
func recoverMetalSwap() -> String? {
    guard fm.fileExists(atPath: metalSwapFile.path) else { return nil }
    if isRunning("dota2") { return "Dota 2 is running" } // finished later, never under the running game
    guard let r = MetalSwapRecord.parse(try? String(contentsOf: metalSwapFile, encoding: .utf8)) else {
        log("metal: an unreadable swap record removed"); try? fm.removeItem(at: metalSwapFile); return nil
    }
    log("metal: a swap from \(r.from.name)'s folder to \(r.to.name)'s did not end; finishing it")
    return Work.fileStep { runMetalSwap(r) }
}

/// Puts `want`'s Metal folder in place (the other one kept in caches/kosmickrisp/metal-<driver>/). The caller holds the
/// rebuild lock; refused while Dota runs. `why` is for the log. nil: in place.
@discardableResult
func ensureMetalFolder(_ want: MetalDriver, why: String) -> String? {
    if let refused = launchFlags.partialFolders { return refused } // a redirected test must not move the real folder
    if isRunning("dota2") { return "Dota 2 is running" }
    if let failure = recoverMetalSwap() { return failure }
    let live = liveMetalDriver()
    guard live != want else { return nil }
    return Work.fileStep { () -> String? in
        let keptFrom = keptMetalFolder(live)
        if fm.fileExists(atPath: keptFrom.path) { // the live driver's own kept folder cannot be current: the live one is
            log("metal: removing a kept \(live.name) folder left over (\(folderBytes(keptFrom)) bytes); the live one is \(live.name)'s")
            try? fm.removeItem(at: keptFrom)
        }
        let r = MetalSwapRecord(from: live, to: want, hadLive: fm.fileExists(atPath: metalCache.path),
                                hadKept: fm.fileExists(atPath: keptMetalFolder(want).path))
        do {
            try fm.createDirectory(at: kosmicKrispDir, withIntermediateDirectories: true)
            try r.text.write(to: metalSwapFile, atomically: true, encoding: .utf8)
        } catch { return "the swap record could not be written: \(error.localizedDescription)" }
        if let failure = runMetalSwap(r) { return failure }
        log("metal: \(want.name)'s folder in place (\(r.hadKept ? "kept one" : "none kept: macOS starts a new one")), \(live.name)'s kept aside (\(why))")
        return nil
    }
}

/// Before a start of the game from this app: the Metal folder of the driver it starts on, under the rebuild lock (not
/// waited for: another copy's work holds it, and the folder in place stays). True when that folder is in place.
@discardableResult
func metalFolderForStart(_ want: MetalDriver) -> Bool {
    if liveMetalDriver() == want && !fm.fileExists(atPath: metalSwapFile.path) { return true }
    let held = acquireRebuildLock()
    guard let lock = held.lock else {
        log("metal: \(want.name)'s folder not put in place for the start (\(held.failure ?? "the rebuild lock is not available")); \(liveMetalDriver().name)'s stays")
        return false
    }
    defer { lock.release() }
    if let failure = ensureMetalFolder(want, why: "the game's start") { log("metal: \(failure)"); return false }
    return true
}

/// The folder that rests live now: the one a start by Steam would use (Help.swift, metalRestingDriver).
func metalRestingNow() -> MetalDriver {
    var built = false
    if case .built = kosmicKrispCacheState() { built = true }
    return metalRestingDriver(kosmicKrispOn: UserDefaults.standard.bool(forKey: kosmicKrispKey), present: kosmicKrispPresent,
                              built: built, launchOption: SteamLaunchOption.state(wait: true)) // not the first, unknown read
}

// MARK: - The cache's state

/// The key the cache must have now, or nil when the app's MoltenVK caches are not installed (no list to build from).
func kosmicKrispKeyNow() -> [String: String]? {
    guard let list = storedStamp()?.set("list"), list != "-" else { return nil }
    return ["driver": kosmicKrispDriverDigest, "macos": kosmicKrispMacOS, "list": list]
}

func kosmicKrispStored() -> [String: String]? {
    (try? String(contentsOf: kosmicKrispStampFile, encoding: .utf8)).map(kosmicKrispStampParse)
}

/// Built and serving this game, out of date (why), or not built.
func kosmicKrispCacheState() -> KosmicKrispCache {
    let stored = kosmicKrispStored()
    guard let stored = stored else { return .notBuilt }
    guard let now = kosmicKrispKeyNow() else { return .stale("the shader caches are not built") }
    if let why = kosmicKrispDue(stored: stored, now: now) { return .stale(why) }
    guard fm.fileExists(atPath: kosmicKrispMesaDir(kosmicKrispDriverDigest).path), stored["device"] != nil else {
        return .stale("its files are incomplete")
    }
    return .built(bytes: Int(stored["bytes"] ?? "") ?? folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest)))
}

/// Whether the cache is due work now (the option on in an app that carries it, the cache not built or out of date) and
/// whether its last build failed for the key it would have now (then only a click builds it).
func kosmicKrispDueNow() -> (due: Bool, heldBack: Bool) {
    guard kosmicKrispPresent, !previewMode, UserDefaults.standard.bool(forKey: kosmicKrispKey) else { return (false, false) }
    if case .built = kosmicKrispCacheState() { return (false, false) }
    let failed = (try? String(contentsOf: kosmicKrispFailedFile, encoding: .utf8)).map(kosmicKrispStampParse)
    let heldBack = failed != nil && kosmicKrispKeyNow().map { now in kosmicKrispKeyFields.allSatisfy { failed?[$0] == now[$0] } } == true
    return (true, heldBack)
}

func kosmicKrispInputs(_ launcher: Launcher) -> KosmicKrispInputs {
    let state = launcher.state
    var i = KosmicKrispInputs(on: UserDefaults.standard.bool(forKey: kosmicKrispKey), viaSteamOption: launcher.viaSteamOption,
                              gameFound: state.gameFound,
                              mainReady: storedStamp() != nil && state.rebuildReason == nil && state.updateDue == nil && !state.levelPlan.isPutBack,
                              cache: kosmicKrispCacheState(),
                              pipelines: Int(PipelineSetHeader.pipelines(installedSetFile) ?? "") ?? 0)
    if let forced = KosmicKrispFeature.previewInputs(i) { i = forced }
    else if previewMode, let on = KosmicKrispFeature.previewSwitch { i.on = on } // the preview's flipped switch (not saved)
    if i.on && !i.viaSteamOption { i.launchOption = SteamLaunchOption.state() }
    return i
}

/// The pipelines count in the installed list's header ("# ... pipelines=349996 ..."), without reading its hashes.
enum PipelineSetHeader {
    static func pipelines(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        for line in head.split(whereSeparator: \.isNewline).prefix(2) {
            if let word = line.split(separator: " ").first(where: { $0.hasPrefix("pipelines=") }) { return String(word.dropFirst("pipelines=".count)) }
        }
        return nil
    }
}

// MARK: - The run folder: the shim's copy and its configuration

/// MoltenVK's device ID as the game's own MoltenVK reports it on this Mac (cachetool, through Valve's library): the shim
/// reports it so the game keeps the user's video settings (FINDINGS 2026-11-29). It holds the macOS version, so it is
/// read again for every build (the macOS build is in the cache's key).
func moltenVKDeviceID() -> String? {
    let r = run(helper("cachetool").path, ["check", "/dev/null"], environment: ["DYLD_LIBRARY_PATH": gameBin.path])
    for line in r.output.split(whereSeparator: \.isNewline) where line.hasPrefix("device:") {
        guard let field = line.split(separator: " ").first(where: { $0.hasPrefix("device=0x") }) else { continue }
        let hex = field.dropFirst("device=0x".count)
        if !hex.isEmpty, UInt32(hex, radix: 16) != nil { return String(repeating: "0", count: max(0, 8 - hex.count)) + hex }
    }
    log("kosmickrisp: MoltenVK's device ID not read (cachetool exit \(r.status))")
    return nil
}

/// Writes caches/kosmickrisp/run/: a copy of the shim (the game loads it by its name from the folder first in
/// DYLD_LIBRARY_PATH), its configuration (loader, the driver's manifest, the Mesa cache folder of this driver build,
/// the device ID, the log, Valve's MoltenVK as the fallback) and the manifest. Returns the folder, or nil.
/// The build has a run folder and log of its own (`work/run/`, `work/shim.log`): its check reads that log, so nothing
/// outside the build (a start of the game, a hand in Finder) can remove the evidence that the replay ran on KosmicKrisp
/// (a build failed that way on 2026-12-02 with a full cache).
func prepareKosmicKrispRun(device: String, folder: URL = kosmicKrispRunDir, log logFile: URL = kosmicKrispLog) -> URL? {
    let run = folder
    let manifest = run.appendingPathComponent("kosmickrisp_icd.json")
    let mesa = kosmicKrispMesaDir(kosmicKrispDriverDigest)
    do {
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        try fm.createDirectory(at: mesa, withIntermediateDirectories: true)
        let shim = run.appendingPathComponent("libMoltenVK.dylib"), staged = run.appendingPathComponent("libMoltenVK.dylib.new")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: kosmicKrispShim, to: staged)
        _ = try fm.replaceItemAt(shim, withItemAt: staged)
        try kosmicKrispManifest(driver: kosmicKrispDriver.path).write(to: manifest, atomically: true, encoding: .utf8)
        try kosmicKrispShimConfig(loader: kosmicKrispLoader.path, icd: manifest.path, cache: mesa.path, device: device,
                                  log: logFile.path, fallback: moltenVK.path)
            .write(to: run.appendingPathComponent("kosmickrisp.conf"), atomically: true, encoding: .utf8)
    } catch {
        log("kosmickrisp: the run folder could not be written: \(error.localizedDescription)")
        return nil
    }
    // the shim's log is for the last few starts only
    if fileSize(logFile) > 1_000_000 { try? fm.removeItem(at: logFile) }
    return run
}

// MARK: - The start (main.swift, gameLaunchCommand, in launch-option mode)

/// The shim's run folder that game-launch puts first in DYLD_LIBRARY_PATH when KosmicKrisp takes effect (written here).
/// nil: the game starts on MoltenVK (and the log says why when the option is on).
func kosmicKrispRunFolder(_ command: [String], viaSteamOption: Bool) -> URL? {
    guard kosmicKrispPresent, UserDefaults.standard.bool(forKey: kosmicKrispKey) else { return nil }
    let cache = kosmicKrispCacheState()
    // the app's own caches were checked for this game build (after a Dota update: once the update check has run)
    let checked = storedStamp()?.hint("build") == gameBuild()
    let inputs = KosmicKrispInputs(on: true, viaSteamOption: viaSteamOption, gameFound: true, mainReady: checked, cache: cache)
    guard kosmicKrispTakesEffect(inputs, helpers: true) else {
        if !checked { log("kosmickrisp: on, but Dota 2 was updated and the app has not checked its caches yet; the game starts on MoltenVK") }
        else if case .stale(let why) = cache { log("kosmickrisp: on, but its cache is out of date (\(why)); the game starts on MoltenVK") }
        else if case .notBuilt = cache { log("kosmickrisp: on, but its cache is not built; the game starts on MoltenVK") }
        return nil
    }
    // dota.sh's debugger hooks are not reproduced by game-launch: such a run is Steam's own command
    if let hook = gameDebuggerHook(ProcessInfo.processInfo.environment) {
        log("kosmickrisp: \(hook) is set; the game starts on MoltenVK")
        return nil
    }
    guard steamGameCommand(command) != nil else {
        log("kosmickrisp: Steam's command does not start with dota.sh or the game binary (\(command.first ?? "-")); the game starts on MoltenVK")
        return nil
    }
    guard let device = kosmicKrispStored()?["device"], let run = prepareKosmicKrispRun(device: device) else { return nil }
    log("kosmickrisp: the game starts on KosmicKrisp (experimental): device ID \(device), driver \(kosmicKrispDriverDigest), run folder \(run.path)")
    return run
}

// MARK: - Building the cache (after the shader work: main.swift, startWork; `--kosmickrisp build`)

/// The build, with its failure remembered for its key (kosmicKrispFailedFile; a stop is no failure) and forgotten when
/// a build ends well.
func buildKosmicKrispCache(progress: @escaping (RebuildProgress) -> Void) -> String? {
    let key = kosmicKrispKeyNow()
    let failure = buildKosmicKrispCacheNow(progress: progress)
    if failure == nil { try? fm.removeItem(at: kosmicKrispFailedFile) }
    else if let failure = failure, let key = key, !isInterruption(failure), launchFlags.partialFolders == nil {
        try? (kosmicKrispStampText(key) + "\n").write(to: kosmicKrispFailedFile, atomically: true, encoding: .utf8)
    }
    return failure
}

/// The build on the work's thread, under the rebuild lock, with Dota closed: the device ID, the derived database at the
/// installed shader quality (kept in work/ until the end, so a stopped build goes on from it), the replay of the
/// installed list through the shim into Mesa's cache, the stamp. A stopped replay keeps what Mesa wrote: the next one
/// finds those shaders in the cache. A rebuild of a built cache starts from nothing (Help.swift,
/// kosmicKrispBuildStartsFresh). One overall percent: the derivation by time, then the replay (PhaseTicker). nil: built.
private func buildKosmicKrispCacheNow(progress: @escaping (RebuildProgress) -> Void) -> String? {
    func interrupted() -> String? { Work.stopped ? "stopped" : isRunning("dota2") ? "Dota 2 is running" : nil }
    guard kosmicKrispPresent else { return "this copy of the app has no KosmicKrisp driver" }
    if let refused = launchFlags.partialFolders { return refused }
    let (lock, lockFailure) = acquireRebuildLock()
    guard let held = lock else { return lockFailure ?? "the rebuild lock is not available" }
    defer { held.release() }
    if let reason = interrupted() { return reason }
    // the replay fills Apple's Metal cache through KosmicKrisp: its own folder in place, the resting one back at the end
    if let failure = ensureMetalFolder(.kosmicKrisp, why: "the KosmicKrisp build") { return failure }
    defer { if !Work.stopped && !isRunning("dota2") { ensureMetalFolder(metalRestingNow(), why: "after the KosmicKrisp build") } }
    guard let stamp = storedStamp(), let key = kosmicKrispKeyNow(), let installed = PipelineSet.read(installedSetFile),
          installed.digest == stamp.set("list") else { return "the app's shader caches are not installed" }
    if let why = invokerUnavailable() { return "cannot derive the pipelines: \(why)" }
    let quality = Int(stamp.set("quality") ?? "") ?? shaderQuality()
    let fresh = kosmicKrispBuildStartsFresh(kosmicKrispCacheState())
    let (keep, need) = kosmicKrispBytes(pipelines: installed.count)
    if let free = freeBytes(at: dataDir), free < need - (fresh ? 0 : folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest))) {
        return "not enough free disk space (\(byteText(free)) free, about \(byteText(need)) needed)"
    }
    let work = kosmicKrispWork
    let made = work.appendingPathComponent("derived.txt")
    let database = work.appendingPathComponent("invoker.foz")
    let derivedFor = "\(stamp.set("export") ?? "-") \(quality)"
    let derive = (try? String(contentsOf: made, encoding: .utf8)) != derivedFor || !fm.fileExists(atPath: database.path)
    let ticker = PhaseTicker(seconds: kosmicKrispPhaseSeconds(pipelines: installed.count, derive: derive), progress: progress)
    defer { ticker.stop() }
    ticker.enter(0, text: "KosmicKrisp: reading MoltenVK's device ID...")
    guard let device = moltenVKDeviceID() else { return "MoltenVK's device ID could not be read" }
    // the Mesa caches of other driver builds serve nothing any more (Mesa keys its cache by the driver build)
    for name in (try? fm.contentsOfDirectory(atPath: kosmicKrispDir.path)) ?? [] where name.hasPrefix("mesa-") && name != "mesa-\(kosmicKrispDriverDigest)" {
        log("kosmickrisp: removing the cache of another driver build (\(name))")
        try? fm.removeItem(at: kosmicKrispDir.appendingPathComponent(name))
    }
    try? fm.removeItem(at: kosmicKrispStampFile) // from here on the cache reads as not built until this build ends
    if fresh { // Rebuild shaders with nothing due: from nothing (a stopped rebuild then goes on from what it wrote)
        log("kosmickrisp: rebuilding a built cache: removing mesa-\(kosmicKrispDriverDigest) first")
        try? fm.removeItem(at: kosmicKrispMesaDir(kosmicKrispDriverDigest))
    }
    // the derived database at the installed level, kept for a build that goes on
    if derive {
        try? fm.removeItem(at: work)
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { return error.localizedDescription }
        let set = buildInvokerSet(work: work, level: quality) { ticker.set(text: "KosmicKrisp: \($0.replacingOccurrences(of: "Preparing shaders: ", with: ""))") }
        guard set.database != nil else { return interrupted() ?? set.note }
        try? fm.removeItem(at: work.appendingPathComponent("spv"))
        try? derivedFor.write(to: made, atomically: true, encoding: .utf8)
    } else { log("kosmickrisp: going on with the database derived before") }
    // Mesa's folder when this build began, for the progress (kosmicKrispReplayOwn); a build that goes on keeps the first
    let mesa = kosmicKrispMesaDir(kosmicKrispDriverDigest)
    let baseFile = work.appendingPathComponent("mesa-base.txt")
    let baseBytes: Int
    if let kept = (try? String(contentsOf: baseFile, encoding: .utf8)).flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
        baseBytes = kept
    } else {
        baseBytes = folderBytes(mesa)
        try? String(baseBytes).write(to: baseFile, atomically: true, encoding: .utf8)
    }
    if let reason = interrupted() { return reason }
    // the installed list's graphics pipelines (mask 0x40: compute pipelines are all replayed, as for the first tier)
    let whitelist = work.appendingPathComponent("list.foz")
    guard writeWhitelist(installed.graphics, list: work.appendingPathComponent("list.txt"), out: whitelist) else {
        return interrupted() ?? "writing the pipeline list failed"
    }
    guard let replayer = gameLengthExecutable(copying: rebuildBinary, tag: "k") else {
        return "no copy of the replay helper at the game's path length could be made"
    }
    let buildLog = work.appendingPathComponent("shim.log")
    try? fm.removeItem(at: buildLog) // only this replay's lines are read
    guard let runDir = prepareKosmicKrispRun(device: device, folder: work.appendingPathComponent("run"), log: buildLog) else {
        return "the run folder could not be written"
    }
    let total = installed.count
    let expected = kosmicKrispPhaseSeconds(pipelines: total, derive: false)[1]
    func own() -> Double {
        kosmicKrispReplayOwn(bytes: folderBytes(mesa), baseBytes: baseBytes, keep: keep, elapsed: ticker.elapsed, expected: expected)
    }
    func countText(_ own: Double) -> String {
        replayText(compiled: kosmicKrispReplayCount(own: own, total: total), total: total, note: "KosmicKrisp")
    }
    ticker.enter(1, text: countText(0))
    // progress from the growth of Mesa's cache file (the replay prints no count with this driver), or by time
    let polling = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async {
        while polling.wait(timeout: .now() + 2) == .timedOut {
            let now = own()
            ticker.set(own: now)
            ticker.set(text: countText(now))
        }
    }
    let started = Date()
    let result = run(replayer.path, [database.path, "--on-disk-replay-whitelist", whitelist.path, "--on-disk-replay-whitelist-mask", "40",
                                     "--num-threads", "8"],
                     environment: ["DYLD_LIBRARY_PATH": "\(runDir.path):\(gameBin.path)", "MESA_KK_COMPILE_THREADS": "8"], work: true)
    polling.signal()
    let bytes = folderBytes(mesa)
    let replayed = result.output.split(whereSeparator: \.isNewline).first { $0.contains("Replayed ") && $0.contains(" objects") }.map(String.init) ?? "-"
    log("kosmickrisp: replay exit \(result.status) in \(Int(Date().timeIntervalSince(started))) s; \(replayed); Mesa cache \(bytes) bytes")
    if let reason = interrupted() { return reason }
    guard result.status == 0, replayed != "-" else { return "the replay failed (exit \(result.status))" }
    // the replay ran on KosmicKrisp only if the shim said so in the build's own log (written only by this replay)
    let shimLog = (try? String(contentsOf: buildLog, encoding: .utf8)) ?? ""
    guard shimLog.contains("kkshim: KosmicKrisp through"), bytes >= keep / 4 else {
        let last = shimLog.split(whereSeparator: \.isNewline).last.map(String.init) ?? "no log written"
        log("kosmickrisp: the build's shim log (\(buildLog.path)): \(last)")
        return "the replay did not fill KosmicKrisp's cache (\(byteText(bytes))); see caches/kosmickrisp/work/shim.log"
    }
    var fields = key
    fields["device"] = device
    fields["bytes"] = String(bytes)
    do { try (kosmicKrispStampText(fields) + "\n").write(to: kosmicKrispStampFile, atomically: true, encoding: .utf8) }
    catch { return "the stamp could not be written: \(error.localizedDescription)" }
    try? fm.removeItem(at: work)
    log("kosmickrisp: cache built (\(kosmicKrispStampText(fields)))")
    return nil
}

// MARK: - The row

final class KosmicKrispFeature: WindowFeature {
    /// `--preview-kk <state>` in `--preview`: the row in that state (notbuilt, stale, built, on, steam, nocaches), also
    /// in an app without the helpers.
    static var previewState: String? { previewMode ? launchFlags["--preview-kk"] : nil }
    /// The switch as flipped in `--preview` (nothing is saved there), for the row and the window's Shader Cache row.
    static var previewSwitch: Bool?

    static func previewInputs(_ real: KosmicKrispInputs) -> KosmicKrispInputs? {
        guard let s = previewState else { return nil }
        var i = KosmicKrispInputs(on: false, viaSteamOption: false, gameFound: true, mainReady: true, cache: .notBuilt,
                                  pipelines: real.pipelines > 0 ? real.pipelines : 349_971)
        switch s {
        case "stale": i.cache = .stale("Dota 2 was updated"); i.on = true
        case "built": i.cache = .built(bytes: 290_121_963)
        case "on": i.cache = .built(bytes: 290_121_963); i.on = true
        case "steam": i.cache = .built(bytes: 290_121_963); i.on = true; i.viaSteamOption = true
        case "nocaches": i.mainReady = false
        default: break
        }
        return i
    }

    override class func register() {
        guard kosmicKrispPresent else { return } // Intel port: never a row, not even in the preview
        WindowRows.add(.advanced, group: "KosmicKrisp (experimental)", column: .full, order: 30) { context in
            let note = rowNote(kosmicKrispNote(), lines: 4, width: context.width)
            let box = rowSwitch("Use KosmicKrisp (experimental)", tip: "Off by default. Takes effect at the next start of the game through Steam's launch option, once Rebuild shaders has built its cache.",
                                width: context.width)
            let status = StatusNoteRow(lines: 2, width: context.width)
            rowAddHelpButton(to: box, tip: "How to set Steam's launch option") { _ in
                showLaunchOptionGuide(on: context.launcher.window)
            }
            box.onChange = { box in
                let on = box.state == .on
                if previewMode { previewSwitch = on; context.launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved." }
                else {
                    UserDefaults.standard.set(on, forKey: kosmicKrispKey); log("kosmickrisp: turned \(on ? "on" : "off") in the window")
                    swapMetalFolder(context.launcher) // the resting Metal folder follows the switch
                }
                // turned on in a window Steam did not start: it cannot take effect from here; how to set the launch option
                if launchOptionGuideOnSwitch(on: on, viaSteamOption: context.launcher.viaSteamOption, state: SteamLaunchOption.state()) {
                    showLaunchOptionGuide(on: context.launcher.window)
                }
                // the whole window: the Shader Cache row follows the driver the next start uses (refresh posts
                // .launcherRefreshed, which redraws this row too)
                context.launcher.refresh()
            }
            box.isOn = UserDefaults.standard.bool(forKey: kosmicKrispKey) // the preview starts from it too
            func update() {
                let launcher = context.launcher
                let inputs = kosmicKrispInputs(launcher)
                box.isOn = inputs.on
                // off while an operation runs (work, a stop, a removal or a cache swap)
                box.isEnabled = !launcher.busy && launcher.stopping == nil
                status.setStatus(kosmicKrispStatus(inputs), ok: kosmicKrispStatusLight(inputs))
            }
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, box, status]
        }
    }

    /// After the switch: the resting Metal folder in place (KosmicKrisp.swift, ensureMetalFolder), on the work's queue with
    /// the window's bar spinning; not while work, a stop or Dota runs (the next start or work puts the right one in place).
    static func swapMetalFolder(_ launcher: Launcher) {
        let want = metalRestingNow()
        guard liveMetalDriver() != want || fm.fileExists(atPath: metalSwapFile.path) else { return }
        guard !launcher.busy, launcher.stopping == nil, !launcher.gameRunning, !isRunning("dota2") else {
            log("metal: \(want.name)'s folder not put in place now (work or Dota 2 running); the next start or work does it"); return
        }
        launcher.stopping = "Switching Apple's Metal cache to \(want.name)'s folder..."
        launcher.bar.isIndeterminate = true
        launcher.bar.startAnimation(nil)
        launcher.refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let held = acquireRebuildLock()
            var failure = held.failure
            if let lock = held.lock { failure = ensureMetalFolder(want, why: "the KosmicKrisp switch"); lock.release() }
            let after = readState()
            DispatchQueue.main.async {
                launcher.stopping = nil
                launcher.bar.stopAnimation(nil)
                launcher.bar.isIndeterminate = false
                launcher.bar.doubleValue = 0
                launcher.state = after
                if let failure = failure { launcher.notice = metalSwapNotice(want, failure: failure) }
                launcher.refresh()
            }
        }
    }
}
