// Invoker (docs/ways.md): the app's rebuild. Every pipeline the game may need is derived from the installed
// game's files: VcsExport.dll (VCS_MODE=invoker) keeps one export file of the facts the rules read and re-reads
// only the package entries whose CRC changed, then `fozsynth derive` (src/invoker.cpp) applies the rules, with the
// engine facts the files do not state from the built-in table (src/invoker-engine.txt), and writes the database
// the rebuild replays. After the normal replay come the spread passes (spreadPasses), from the member lists
// fozsynth derive writes (groups.tsv). With the tier table (src/invoker-tier.txt) the rebuild builds and installs the
// first tier (about a fifth of the set) and stops there; the rest only when it is wanted (the window's "Build the full
// set"; rebuildInTwoSteps). Nothing
// is captured from the game (docs/shader-cache.md; the history of the earlier, capture-based ways is in
// docs/FINDINGS.md and docs/ways.md).
import Foundation

/// Changes when the derivation rules change, so caches built with older rules are rebuilt.
/// 4: spritecard vertex combos with S_FOG_PARTICLES also pair with the pixel combo without it; compute
/// pipelines (one per compute module); depth test/write/compare per output row; vertex-only depth pipelines.
/// 5 (v4c): a mesh reader also takes the learned engine vertex layouts of its family (ice_surface_dota).
/// 6: shader quality 1 (src/invoker-rules.h): files without S_SHADER_QUALITY are not filtered by it, the quality-1
/// pass rule (quality-0 depth passes and the deferred path), multiblend through the material path at quality 1, the
/// table's "q1:" rows, and the export resolves materials at the user's level (VCS_QUALITY).
/// The version is per shader quality level, like the table's digest in the stamp (`engineTableDigest`): version 6
/// changed nothing at quality 0 (the derived set is the same, pipeline for pipeline), so level 0 stays at 5 and an
/// install built at quality 0 needs no rebuild for it.
func invokerVersion(quality: Int) -> Int { quality == 0 ? 5 : 6 }
/// The rebuild helper that derives the set (fozsynth, src/invoker.cpp).
let synthTool = helper("fozsynth")
/// The rebuild's name for --info and the log (rebuildWayText, Incremental.swift).
var rebuildWayName: String { rebuildWayText(mode: currentRebuildMode()) }

let invokerDir = dataDir.appendingPathComponent("invoker")
let invokerExport = invokerDir.appendingPathComponent("invoker-export.bin")
let invokerManifest = invokerDir.appendingPathComponent("invoker-export.manifest")
/// The engine conventions the files do not hold (output state per shader family and pass, engine-made
/// vertex buffers, descriptor set 3): the built-in engine table in the app bundle (src/invoker-engine.txt,
/// learned once from the project's offline answer keys, the same for every user; FINDINGS 2026-11-24).
let invokerConventions = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/invoker-engine.txt")
/// The first tier's table (src/invoker-tier.txt, learned once from Steam's Linux pipeline list; FINDINGS 2026-11-26):
/// which derived pipelines are built and installed first. It decides the order only and is not part of the stamp.
/// Without a usable table the set is built in one step.
let tierTable = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/invoker-tier.txt")
let tierStateFile = dataDir.appendingPathComponent("caches/tier-state.txt")
/// How a rebuild that starts now builds the set (the window's and `--plan`'s estimate; RebuildMode, Incremental.swift).
func currentRebuildMode() -> RebuildMode { fm.fileExists(atPath: tierTable.path) ? .firstTier : .oneStep }
func readTierState() -> TierState? { TierState.parse(try? String(contentsOf: tierStateFile, encoding: .utf8)) }

/// What a rebuild that starts now at `quality` covers, as known before the export and the derivation (for the window's
/// overall bar; the rebuild reports the plan again at each step, rebuildInTwoSteps once it knows whether the first tier
/// is installed already). The same conditions as `rebuildWantsRest` in rebuildWithInvoker.
func startingPlanKind(quality: Int) -> RebuildPlanKind {
    let mode = currentRebuildMode()
    guard mode != .oneStep else { return .oneStep }
    let stored = storedStamp(), tier = readTierState()
    let restOnly = stored?.set("quality") == String(quality) && restDue(tier, stampList: stored?.set("list"))
    let wantRest = rebuildWantsRest(installed: tier, stampList: stored?.set("list"), sameLevel: stored?.set("quality") == String(quality))
    return knownPlanKind(restOnly ? .rest : RebuildPlanKind(mode), resumed: [], wantRest: wantRest)
}

/// Tells the window that `step` of `plan` begins (RebuildProgress.step), with the plan's earlier steps that `steps` held
/// when this run began (an earlier, stopped run finished them). Reporting only: nothing here changes what runs.
func reportStep(_ progress: (RebuildProgress) -> Void, _ plan: RebuildPlan, _ step: RebuildStep, _ steps: RebuildSteps?,
                passesKept: Int = 0, passes: Int = 0) {
    progress(.step(RebuildStepStart(plan: plan, step: step, kept: steps.map { keptSteps(plan, before: step, resumed: $0.resumed) } ?? [],
                                    passesKept: passesKept, passes: passes)))
}
func writeTierState(_ s: TierState?) {
    guard let s = s else { try? fm.removeItem(at: tierStateFile); return }
    try? fm.createDirectory(at: tierStateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? s.text.write(to: tierStateFile, atomically: true, encoding: .utf8)
}

/// nil when the rebuild can run, otherwise why not. Everything it needs is bundled into the app; a build made
/// without one of the pieces (`make vcsexport`, `make vrf`) says which is missing.
func invokerUnavailable() -> String? {
    if !fm.isExecutableFile(atPath: vrfTool.path) { return "ValveResourceFormat CLI not built into this app" }
    if !fm.fileExists(atPath: shaderLister.path) { return "shader lister not built into this app" }
    if !fm.isExecutableFile(atPath: synthTool.path) { return "fozsynth missing in the app bundle" }
    if !fm.isExecutableFile(atPath: rebuildBinary.path) { return "replay helper missing in the app bundle" }
    if !fm.isExecutableFile(atPath: helper("cachetool").path) { return "cachetool missing in the app bundle" }
    if !fm.fileExists(atPath: invokerConventions.path) { return "no engine table at \(invokerConventions.path)" }
    return nil
}

/// The user's shader quality (video.txt, setting.shaderquality): it selects the S_SHADER_QUALITY combos.
func shaderQuality() -> Int {
    guard let file = videoSettingsFile(), let text = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
    for line in text.split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
        if parts.count >= 5, parts[1] == "setting.shaderquality" { return Int(parts[3]) ?? 0 }
    }
    return 0
}

/// The map packages the world meshes come from (game/dota/maps/*.vpk without the old dota_NNN ones).
func mapPackages() -> String {
    let maps = game.appendingPathComponent("dota/maps")
    let names = ((try? fm.contentsOfDirectory(atPath: maps.path)) ?? []).filter { name in
        guard name.hasSuffix(".vpk"), name != "blackmap.vpk", name != "creeptests.vpk" else { return false }
        return name.range(of: "_[0-9]+\\.vpk$", options: .regularExpression) == nil
    }
    return names.sorted().map { maps.appendingPathComponent($0).path }.joined(separator: ";")
}

// What the caches depend on is the stamp (Incremental.swift, `Stamp`; Update.swift, `currentStamp`).

/// Brings the export up to date; only new or changed package entries are read (VcsExport prints
/// "unchanged" and writes nothing when none are). `quality`: the level to export at (video.txt's by default).
func updateInvokerExport(quality: Int = shaderQuality()) -> String? {
    let started = Date()
    try? fm.createDirectory(at: invokerDir, withIntermediateDirectories: true)
    let resources = ["dota", "core"].map { game.appendingPathComponent("\($0)/pak01_dir.vpk").path }.joined(separator: ";")
    let result = runVRF(out: invokerDir, ["DOTNET_STARTUP_HOOKS=\(shaderLister.path)", "VCS_MODE=invoker",
        "VCS_OUTPUT=\(realPath(invokerDir))", "VCS_SHADER_PACKAGES=\(shaderPackages())", "VCS_PACKAGES=\(resources)",
        "VCS_MAP_PACKAGES=\(mapPackages())", "VCS_QUALITY=\(quality)"], ["--version"])
    let summary = result.output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("VCS_EXPORT invoker") }.last.map(String.init) ?? ""
    log("invoker export: exit \(result.status), \(summary) (\(Int(Date().timeIntervalSince(started))) s)")
    guard result.status == 0 || result.status == 3, fm.fileExists(atPath: invokerExport.path) else { return "reading the game's files failed (exit \(result.status))" }
    // exit 3: some package entries could not be read; the set derived from the rest is smaller (logged, not fatal)
    if result.status == 3 { log("invoker export: some game-file entries could not be read (exit 3); the set may be smaller") }
    // the materials are resolved at the user's shader quality; the manifest names the level (":q<n>" above 0)
    let level = exportQuality(manifest: (try? String(contentsOf: invokerManifest, encoding: .utf8)) ?? "")
    guard level == nil || level == quality else { return "the game-file export is for shader quality \(level!), not \(quality)" }
    return nil
}

/// Free bytes on the volume of `url` (nil: unknown).
func freeBytes(at url: URL) -> Int? {
    (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
}

/// The Invoker database in `work`: the rules, the SPIR-V of the modules the set uses, the database (at `level`).
/// `tierDump` (`--derive`, relearning the tier table): also every module's configurations and Fossilize hash.
func buildInvokerSet(work: URL, level: Int = shaderQuality(), tierDump: Bool = false,
                     status: (String) -> Void) -> (database: URL?, pipelines: Int, note: String) {
    let started = Date()
    let quality = String(level)
    let base = [invokerExport.path, invokerConventions.path, work.path, "--quality", quality]
    status("Preparing shaders: deriving the pipelines from the game files...")
    let plan = run(synthTool.path, ["derive"] + base + ["--modules-only"], work: true)
    guard plan.status == 0 else { log("fozsynth derive failed (exit \(plan.status)): \(plan.output.suffix(300))"); return (nil, 0, "deriving the pipelines failed") }
    // which material families the built-in engine table has no rows for (a new one after an update: refresh the table)
    if let line = plan.output.split(whereSeparator: \.isNewline).first(where: { $0.contains("families without engine rows") }) { log(String(line)) }
    status("Preparing shaders: extracting the shader code...")
    let spv = work.appendingPathComponent("spv")
    let code = runVRF(out: work, ["DOTNET_STARTUP_HOOKS=\(shaderLister.path)", "VCS_PACKAGES=\(shaderPackages())",
                                  "VCS_MODULES=\(realPath(work.appendingPathComponent("modules.txt")))", "VCS_OUTPUT=\(realPath(work))/spv"], ["--version"]).status
    if code != 0 {
        let failure = code == 3 ? shaderCodeUnreadable : "extracting the shader code failed (exit \(code))"
        log("shader code extraction: exit \(code)")
        return (nil, 0, writeFailureText(failure, freeBytes: freeBytes(at: work), quality: level))
    }
    status("Preparing shaders: writing the pipelines...")
    // --set: the list the caches are built from (installed with them); --families: the staleness signal; --tier: the
    // first tier (tier.txt; none when the table is missing or stale)
    var extra: [String] = []
    try? fm.removeItem(at: work.appendingPathComponent("tier.txt")) // from an earlier derivation in a kept folder
    if fm.fileExists(atPath: tierTable.path) { extra += ["--tier", tierTable.path] }
    if tierDump {
        extra += ["--tier-dump", work.appendingPathComponent("tier-dump").path, "--module-hashes", work.appendingPathComponent("module-hashes.txt").path]
    }
    let made = run(synthTool.path, ["derive"] + base + ["--spv", spv.appendingPathComponent("modules").path,
                                                        "--set", work.appendingPathComponent("set.txt").path,
                                                        "--families", work.appendingPathComponent("families.txt").path] + extra, work: true)
    if let tierLine = made.output.split(whereSeparator: \.isNewline).first(where: { $0.contains("invoker: tier:") }) { log(String(tierLine)) }
    let free = made.status == 0 ? nil : freeBytes(at: work) // before the cleanup below frees space
    try? fm.removeItem(at: spv) // in the database now
    guard made.status == 0 else {
        log("fozsynth derive failed (exit \(made.status)): \(made.output.suffix(300))")
        return (nil, 0, writeFailureText("writing the database failed", freeBytes: free, quality: level))
    }
    let line = made.output.split(whereSeparator: \.isNewline).first { $0.contains(" pipelines written") }.map(String.init) ?? ""
    let pipelines = Int(line.prefix { $0.isNumber }) ?? 0
    log("invoker set: \(line) (quality \(quality); prepared in \(Int(Date().timeIntervalSince(started))) s)")
    return (work.appendingPathComponent("invoker.foz"), pipelines, "")
}

/// The rebuild: export (changed entries only), derivation, then with a usable tier table the first tier (replay, spread
/// passes, install; rebuildInTwoSteps), which is where it stops unless the rest is wanted; without one a replay of the
/// whole set, the spread passes and the install. A shader library that fails to compile makes the rebuild fail and
/// leaves the installed caches as they are. Between steps it ends when the work was stopped (Skip, Quit) or the game
/// was started; finished steps are kept.
func rebuildWithInvoker(progress: @escaping (RebuildProgress) -> Void) -> String? {
    lastDueWork = .rebuild // also when a put-back or an update check falls back to a full rebuild
    func interrupted() -> String? {
        if Work.stopped { return "stopped" }
        return isRunning("dota2") ? "Dota 2 is running" : nil
    }
    if let reason = interrupted() { return reason }
    log("rebuild: \(rebuildWayName)")
    // Intel port: the GPU the caches are built for (Core.swift, vulkanDevices)
    let gpuText: String
    if let d = chosenVulkanDevice() { gpuText = "#\(d.index) \(d.name)" } else { gpuText = "unknown (\(vulkanDevices.problem ?? "?")); MoltenVK's first device" }
    log("rebuild: for GPU \(gpuText)")
    let quality = shaderQuality() // once: export, stamp and derivation at the same level
    var plan = RebuildPlan(kind: startingPlanKind(quality: quality), quality: quality) // for the window's bar (reporting only)
    reportStep(progress, plan, .export, nil)
    progress(.preparing("Preparing shaders: reading the game's files (only what changed)..."))
    if let failure = updateInvokerExport(quality: quality) { return failure }
    if let reason = interrupted() { return reason }
    // the stamp after the export: it names the manifest the set was derived from (the list's digest is added at install)
    let target = currentStamp(macos: macOSBuild(), list: "-", quality: quality)
    let stamp = target.text
    // A skipped or failed rebuild keeps its finished steps (RebuildSteps) and the next one goes on from there.
    var steps = RebuildSteps(stamp: stamp)
    var output = steps.folder.appendingPathComponent("shaders.cache.blob")
    // the rest of the first tier: only when it is wanted (Incremental.swift, rebuildWantsRest); otherwise the first tier
    // is the finished rebuild, and a forced rebuild builds it anew instead of going on from the installed one
    let storedNow = storedStamp()
    let wantRest = rebuildWantsRest(installed: readTierState(), stampList: storedNow?.set("list"),
                                    sameLevel: storedNow?.set("quality") == target.set("quality"))
    func startOver(_ why: String) {
        log("rebuild: \(why); starting over")
        steps.reset()
        steps = RebuildSteps(stamp: stamp)
        output = steps.folder.appendingPathComponent("shaders.cache.blob")
    }
    // kept from a run whose rest was wanted then; nothing is left to do with them
    if !wantRest && steps.value("tier-installed") != nil { startOver("the kept steps are of an installed first tier whose rest is not wanted now") }
    // a replay recorded as done without its cache
    if steps.value("invoker") != nil && fileSize(output) == 0 { startOver("the kept replay's cache is missing") }
    // the base of the rest is gone: anew (rebuildInTwoSteps goes on from the installed first tier when it can)
    if steps.value("tier-installed") != nil && fileSize(steps.folder.appendingPathComponent("tier.blob")) == 0 {
        startOver("the kept first tier's cache file is missing")
    }
    let work = steps.folder.appendingPathComponent("invoker")
    do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { return "\(error.localizedDescription)" }
    // another level than the installed one: copy Apple's Metal cache of the installed level before any replay writes
    stageInstalledMetal(target: target, steps: steps)
    let librariesBefore = steps.librariesBefore
    // the plan's shape as far as the kept steps tell (reporting only; knownPlanKind, Incremental.swift)
    plan.kind = knownPlanKind(plan.kind, resumed: steps.resumed, wantRest: wantRest)
    var database = work.appendingPathComponent("invoker.foz"), pipelines = steps.value("set") ?? 0
    if pipelines == 0 || !fm.fileExists(atPath: database.path) || !fm.fileExists(atPath: work.appendingPathComponent("groups.tsv").path)
        || !fm.fileExists(atPath: work.appendingPathComponent("set.txt").path) {
        reportStep(progress, plan, .derive, steps)
        let set = buildInvokerSet(work: work, level: quality) { progress(.preparing($0)) }
        guard let made = set.database else { return interrupted() ?? set.note }
        database = made; pipelines = set.pipelines
        steps.finish("set", pipelines)
    }
    if let reason = interrupted() { return reason }
    // From a copy at the game's path and name lengths, the replays file their shader libraries under the key the
    // game's start reads (gameLengthExecutable). Without one the replay still makes the pipeline cache, the game's
    // first start compiles the libraries, and the spread passes are skipped (their entries would not be found).
    let sameLength = gameLengthExecutable(copying: rebuildBinary, tag: "r")
    if sameLength == nil { log("replay: no same-length copy; the game's first start will compile the libraries, no spread passes") }
    // the installed list (Update.swift): what these caches are built from
    guard let list = PipelineSet.read(work.appendingPathComponent("set.txt")) else { return "the derived set is incomplete (no set.txt)" }
    let modules = readModules(work.appendingPathComponent("modules.txt"))
    // The first tier when the tier table gives one (docs/shader-cache.md, "The first tier"): it is built and installed,
    // and the rest follows only when wanted; one step as before without a tier, without a same-length copy, or when a
    // one-step replay of this stamp was already kept.
    if let replayer = sameLength, steps.value("invoker") == nil,
       let split = tierSplit(set: list, tier: TierList.read(work.appendingPathComponent("tier.txt"))) {
        _ = writeStaleness(families: work.appendingPathComponent("families.txt"))
        return rebuildInTwoSteps(steps: steps, work: work, database: database, list: list, split: split, modules: modules, target: target,
                                 replayer: replayer, librariesBefore: librariesBefore, wantRest: wantRest, quality: quality,
                                 interrupted: interrupted, progress: progress)
    }
    plan.kind = .oneStep
    if steps.value("invoker") == nil {
        reportStep(progress, plan, .replay, steps)
        try? fm.removeItem(at: output)
        progress(.replaying(compiled: 0, total: pipelines, note: ""))
        let result = runReplay(sameLength ?? rebuildBinary, database: database, cache: output) { progress(.replaying(compiled: $0, total: pipelines, note: "")) }
        log("replay \(database.lastPathComponent): exit \(result.status), \(result.compiled) pipelines compiled, \(result.failedPipelines) failed, " +
            "\(result.failedLibraries) shader libraries failed")
        if let reason = interrupted() { return reason }
        guard result.status == 0, fileSize(output) > 0 else { return "replay failed (exit \(result.status))" }
        guard result.failedLibraries == 0 else { steps.reset(); return "\(result.failedLibraries) shader libraries failed to compile; caches left as they were" }
        steps.finish("invoker")
    }
    if let replayer = sameLength {
        guard let groups = readGroups(work.appendingPathComponent("groups.tsv")) else { return "the derived set is incomplete (no groups.tsv)" }
        let schedule = spreadSchedule(groups)
        reportStep(progress, plan, .spreads, steps, passesKept: steps.value("spreads") ?? 0, passes: schedule.count)
        if let failure = spreadPasses(replayer: replayer, database: database, cache: output, work: work, passes: schedule,
                                      from: steps.value("spreads") ?? 0, progress: progress, passDone: { steps.finish("spreads", $0) }) { return failure }
    }
    _ = writeStaleness(families: work.appendingPathComponent("families.txt"))
    reportStep(progress, plan, .install, steps)
    // another shader quality than the installed caches': keep those, so that going back to it costs seconds
    let installedStamp = storedStamp()
    if installedStamp?.set("quality") != target.set("quality") { parkInstalledLevel(installedStamp) }
    let header = rebuildHeader(blob: output)
    let failure = installRebuiltCache(output, stamp: target.with(\.set, "list", list.digest).text, librariesBefore: librariesBefore,
                                      progress: progress) {
        if let f = installList(list, header: header, modules: modules) { return f }
        writeTierState(nil) // built in one step: the whole set (no tier state is the same as stage=full)
        return nil
    }
    if failure == nil { steps.reset() } // after a refused or failed install the next rebuild installs from the kept steps
    return failure
}

// MARK: - The first tier: the rebuild in two steps (docs/shader-cache.md, "The first tier")

/// The installed list's header after a rebuild: the full rebuild's facts (`blob`: the cache file to install).
func rebuildHeader(blob: URL, firstTier: Bool = false) -> [String: String] {
    var header = ["full": FailureMemory.iso(Date()), "full_blob_bytes": String(fileSize(blob)), "added_since_full": "0",
                  "dead_modules": "0", "quarantined": "0", "metal_bytes": String(metalLibraryBytes())]
    if firstTier { header["first_tier"] = "1" }
    return header
}

/// One line for `--info` and `--plan`: what the installed caches are and which tier table this app has.
func firstTierInfo() -> String {
    let tableText = fm.fileExists(atPath: tierTable.path) ? "this app's tier table \(sha16(tierTable))" : "no tier table in this app"
    guard let s = readTierState() else { return "the installed caches were built in one step; \(tableText)" }
    switch s.stage {
    case .tier:
        let list = storedStamp()?.set("list")
        guard tierOnlyInstalled(s, stampList: list) else { return "a first tier was installed (table \(s.table)) and replaced since; \(tableText)" }
        if restDue(s, stampList: list) {
            return "only the first tier is installed (\(s.tier) of \(s.full) pipelines, table \(s.table)); the rest was asked for " +
                "and is still to build; \(tableText)"
        }
        return "the first tier is installed (\(s.tier) of \(s.full) pipelines, table \(s.table)); the full set is optional " +
            "(Advanced settings, \"Build the full set\"); \(tableText)"
    case .full: return "the full set is installed (\(s.full) pipelines, first tier \(s.tier) by table \(s.table)); \(tableText)"
    }
}

/// Step 1 of a tiered rebuild: the first tier's graphics pipelines and every compute pipeline replayed into `output`
/// (whitelist mask 0x40: only graphics pipelines are filtered), then spread passes over the tier's own places (as for a
/// delta: places counted among the tier's members of each group). A shader library that fails stops it like a full
/// rebuild. Used by the rebuild and by `--tier-run` (main.swift; measurements against a test Metal cache).
/// `onStep` hears when the replay and the passes begin (the passes with those kept and their count; the window's bar).
func tierBuild(replayer: URL, database: URL, groups: [GroupRow], tier: [UInt64], output: URL, work: URL, steps: RebuildSteps?,
               progress: @escaping (RebuildProgress) -> Void, onStep: ((RebuildStep, Int, Int) -> Void)? = nil) -> (failure: String?, passes: Int) {
    if steps?.value("tier-replay") == nil {
        onStep?(.replay, 0, 0)
        try? fm.removeItem(at: output)
        let wl = work.appendingPathComponent("tier.foz")
        guard writeWhitelist(tier, list: work.appendingPathComponent("tier-list.txt"), out: wl) else { return (Work.stopped ? "stopped" : "writing the first tier's list failed", 0) }
        progress(.replaying(compiled: 0, total: tier.count, note: "first part"))
        let r = runReplay(replayer, database: database, cache: output, extra: ["--on-disk-replay-whitelist", wl.path, "--on-disk-replay-whitelist-mask", "40"]) {
            progress(.replaying(compiled: $0, total: tier.count, note: "first part"))
        }
        log("first tier replay: exit \(r.status), \(r.compiled) pipelines compiled, \(r.failedPipelines) failed, \(r.failedLibraries) shader libraries failed")
        if Work.stopped { return ("stopped", 0) }
        guard r.status == 0, fileSize(output) > 0 else { return ("replay failed (exit \(r.status))", 0) }
        guard r.failedLibraries == 0 else { steps?.reset(); return ("\(r.failedLibraries) shader libraries failed to compile; caches left as they were", 0) }
        steps?.finish("tier-replay")
    }
    guard let placed = deltaPlaces(groups, members: Set(tier)) else { return ("the derived set has no group ids (an older fozsynth)", 0) }
    let passes = spreadSchedule(placed)
    onStep?(.spreads, steps?.value("tier-spreads") ?? 0, passes.count)
    let failure = spreadPasses(replayer: replayer, database: database, cache: output, work: work, passes: passes, from: steps?.value("tier-spreads") ?? 0,
                               progress: progress, passDone: { steps?.finish("tier-spreads", $0) }, label: "first part", earlyStop: true)
    return (failure, passes.count)
}

/// The installed first tier, when it can be the base of the rest although the kept steps are gone (the resume folder
/// was removed): the stamp is this one's apart from its list, the list is the tier state's and part of `list`, Apple's
/// cache has not been emptied since, and the kept copy of the cache file is intact (deltaBase).
func installedFirstTier(target: Stamp, list: PipelineSet) -> (installed: PipelineSet, base: URL)? {
    guard let ts = readTierState(), ts.stage == .tier, let stored = storedStamp(), !stored.legacy, stored.envChanges(target).isEmpty,
          stored.set("export") == target.set("export"), stored.set("quality") == target.set("quality"), stored.set("list") == ts.list,
          let installed = PipelineSet.read(installedSetFile), installed.digest == ts.list, sortedMinus(installed.graphics, list.graphics).isEmpty,
          installed.compute == list.compute, !metalCacheEmptied(current: metalLibraryBytes(), recorded: Int(installed.header["metal_bytes"] ?? "") ?? 0),
          let base = deltaBase() else { return nil }
    return (installed, base)
}

/// The rebuild in two steps: the first tier is built and installed (stamp and list name the tier; caches/tier-state.txt
/// says "stage=tier"), so Dota can be played after minutes. Without `wantRest` that is the finished rebuild (the
/// default since 2026-11-26) and the kept steps are removed. With it the rest is built as a delta on the tier's cache
/// file (no quarantine: a failing library fails it like a full rebuild, and the tier stays installed) and the full set
/// is installed (the same list, stamp and file content as a one-step rebuild of this stamp). Both steps are resumable
/// (RebuildSteps: "tier-replay", "tier-spreads n", "tier-installed", "rest-replay", "rest-spreads n"); a later launch
/// goes on with a wanted rest (readState: the rest is due; the state records "rest=wanted").
func rebuildInTwoSteps(steps: RebuildSteps, work: URL, database: URL, list: PipelineSet, split: (first: PipelineSet, rest: [UInt64]),
                       modules: Set<String>, target: Stamp, replayer: URL, librariesBefore: Int, wantRest: Bool, quality: Int,
                       interrupted: () -> String?, progress: @escaping (RebuildProgress) -> Void) -> String? {
    guard let groups = readGroups(work.appendingPathComponent("groups.tsv")) else { return "the derived set is incomplete (no groups.tsv)" }
    let tierBlob = steps.folder.appendingPathComponent("tier.blob")
    let output = steps.folder.appendingPathComponent("shaders.cache.blob")
    let table = sha16(tierTable)
    var first = split.first, rest = split.rest
    // (a kept "tier-installed" without tier.blob was started over by rebuildWithInvoker)
    if wantRest, steps.value("tier-installed") == nil, steps.value("tier-replay") == nil, let kept = installedFirstTier(target: target, list: list) {
        // the first tier is installed and still valid: the rest goes on from the installed file
        do { try? fm.removeItem(at: tierBlob); try fm.copyItem(at: kept.base, to: tierBlob) } catch { return "could not copy the installed cache: \(error.localizedDescription)" }
        log("rebuild: the first tier is installed already (\(kept.installed.count) pipelines); building the rest from it")
        steps.finish("tier-installed")
        steps.finish("tier-metal", metalLibraryBytes())
    }
    // for the window's bar (reporting only): the first tier installed already (kept, or just found) leaves the rest
    let plan = RebuildPlan(kind: steps.value("tier-installed") != nil ? .rest : wantRest ? .tierThenRest : .firstTier, quality: quality)
    if steps.value("tier-installed") == nil {
        let started = Date()
        let built = tierBuild(replayer: replayer, database: database, groups: groups, tier: first.graphics, output: tierBlob, work: work, steps: steps,
                              progress: progress, onStep: { reportStep(progress, plan, $0, steps, passesKept: $1, passes: $2) })
        if let failure = built.failure { return failure }
        if let reason = interrupted() { return reason }
        log("first tier: \(first.count) of \(list.count) pipelines, \(built.passes) spread passes, \(Int(Date().timeIntervalSince(started))) s (this run)")
        reportStep(progress, plan, .install, steps)
        let installedStamp = storedStamp()
        if installedStamp?.set("quality") != target.set("quality") { parkInstalledLevel(installedStamp) }
        let header = rebuildHeader(blob: tierBlob, firstTier: true)
        let state = TierState(stage: .tier, table: table, list: first.digest, tier: first.count, full: list.count, date: FailureMemory.iso(Date()),
                              restWanted: wantRest)
        let failure = installRebuiltCache(tierBlob, stamp: target.with(\.set, "list", first.digest).text, librariesBefore: librariesBefore, progress: progress) {
            if let f = installList(first, header: header, modules: modules) { return f }
            writeTierState(state) // before the stamp: a stamp of the tier's list always has this state next to it
            return nil
        }
        if let failure = failure { return failure } // the kept steps stay: the next rebuild installs the tier again
        if !wantRest { // the default: the first tier is the finished rebuild
            steps.reset() // about 2 GB; building the rest later derives again
            log("rebuild: first tier installed (\(first.count) of \(list.count) pipelines); the full set is optional and not built")
            return nil
        }
        steps.finish("tier-installed")
        steps.finish("tier-metal", metalLibraryBytes())
        log("rebuild: first tier installed (\(first.count) of \(list.count) pipelines); building the rest (wanted)")
    } else if let installed = PipelineSet.read(installedSetFile), let state = readTierState(), state.stage == .tier, installed.digest == state.list,
              sortedMinus(installed.graphics, list.graphics).isEmpty {
        first = installed // the tier that is installed decides what is left
        rest = sortedMinus(list.graphics, installed.graphics)
    }
    if let reason = interrupted() { return reason }
    progress(.preparing("The first part of the shaders is installed. Building the rest (\(rest.count) pipelines); Skip and play stops it, and it goes on next time..."))
    let result = deltaBuild(replayer: replayer, base: tierBlob, database: database, groups: groups, new: rest, output: output, work: work,
                            steps: steps, progress: progress, quarantine: { _, _ in }, stepName: "rest", searchFailures: false, label: "the rest",
                            onStep: { reportStep(progress, plan, $0 == .replay ? .restReplay : .restSpreads, steps, passesKept: $1, passes: $2) })
    if let failure = result.failure {
        if failure.contains("shader libraries failed") { steps.reset() }
        if let finished = tierStateAfterFailedRest(readTierState(), failure: failure) {
            writeTierState(finished)
            log("rebuild: the rest would fail the same way again; the installed first tier is the finished install (the full set is no longer wanted)")
        }
        return failure
    }
    if let reason = interrupted() { return reason }
    reportStep(progress, plan, .restInstall, steps)
    let header = rebuildHeader(blob: output)
    let state = TierState(stage: .full, table: table, list: list.digest, tier: first.count, full: list.count, date: FailureMemory.iso(Date()))
    let failure = installRebuiltCache(output, stamp: target.with(\.set, "list", list.digest).text, librariesBefore: steps.value("tier-metal") ?? librariesBefore,
                                      progress: progress) {
        if let f = installList(list, header: header, modules: modules) { return f }
        writeTierState(state)
        return nil
    }
    if failure == nil { steps.reset() }
    if failure == nil { log("rebuild: the rest installed (\(rest.count) pipelines, \(result.passes) spread passes); the full set is in place") }
    return failure
}

/// The folder of RebuildSteps; readState reads its steps.txt without changing anything (KeptSteps, Incremental.swift).
let resumeFolder = dataDir.appendingPathComponent("caches/resume")

/// The finished steps of an interrupted rebuild, in a folder of the app's data that
/// outlives the app (caches/resume): the set, the replays' blob and which steps are done
/// ("set <pipelines>", "metal-staged" (just before the first replay: stageInstalledMetal), "invoker",
/// "spreads <passes done>"; with a first tier "tier-replay", "tier-spreads n", and with a wanted rest
/// "tier-installed", "tier-metal <bytes>", "rest-replay", "rest-spreads n"). They count only for the same stamp
/// (same game, macOS, MoltenVK, export and engine table) and while Apple's library cache has not
/// shrunk since the last step (macOS may clear it; the replays' entries would be gone). Removed after a
/// successful install (of the first tier, when the rest is not wanted). About 2 GB while it exists.
final class RebuildSteps {
    let folder = resumeFolder
    private var file: URL { folder.appendingPathComponent("steps.txt") }
    private var lines: [String] = []
    private(set) var librariesBefore = 0
    /// The names of the steps kept when this run began ("set", "tier-replay", ...): an earlier run finished them. For the
    /// window only (keptSteps, Incremental.swift); empty for a new folder.
    private(set) var resumed: Set<String> = []

    init(stamp: String) {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let metal = value("metal") ?? 0
        if lines.first == "stamp \(stamp)", metal <= metalLibraryBytes(), let before = value("before") {
            librariesBefore = before
            resumed = Set(lines.dropFirst(3).compactMap { $0.split(separator: " ").first.map(String.init) })
            log("rebuild: going on from the kept steps (\(lines.dropFirst(3).joined(separator: ", ")))")
            return
        }
        if !lines.isEmpty { log("rebuild: kept steps were for another stamp or Apple's cache shrank; starting over") }
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        librariesBefore = metalLibraryBytes()
        lines = ["stamp \(stamp)", "before \(librariesBefore)", "metal 0"]
        save()
    }

    /// The number after `step` ("set 1333961"), 0 for a step without one; nil when not done.
    func value(_ step: String) -> Int? {
        guard let line = lines.last(where: { $0 == step || $0.hasPrefix(step + " ") }) else { return nil }
        return Int(line.dropFirst(step.count).trimmingCharacters(in: .whitespaces)) ?? 0
    }

    func finish(_ step: String, _ number: Int? = nil) {
        lines.removeAll { $0 == step || $0.hasPrefix(step + " ") || $0.hasPrefix("metal ") }
        lines.append(number.map { "\(step) \($0)" } ?? step)
        lines.insert("metal \(metalLibraryBytes())", at: min(2, lines.count))
        save()
    }

    func reset() { try? fm.removeItem(at: folder) }

    private func save() { try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8) }
}

/// The spread passes of the v3 recipe (docs/FINDINGS.md 2026-11-23, "Invoker (way D) v3"). For sibling
/// pipelines that differ only in state the shader code does not see (formats, blend, vertex attributes
/// it does not read), Metal reuses the variant it compiled in memory and files no cache entry for the
/// sibling, which then misses in a game process that never compiled the first one. Replaying the k-th
/// member of every sibling group in a process of its own gives each its own entry. Four groupings, the
/// columns of groups.tsv, each by what the siblings share (invoker.cpp), in this order: v (shaders, topology,
/// attachment count) 1..., b (also vertex input) 1...9, f (also blend and attachments present) 1...3, m (shaders
/// and output state) 2 only. After the v passes, m 3... file no entry (build 6988, offline test
/// with the full schedule, entry for entry: FINDINGS 2026-11-25, "Spread schedule"); 199 passes instead of 278,
/// about 8 min less. Each pass replays a hash list (`fozsynth whitelist`) against the cache
/// the normal pass wrote, read-only (FOSSILIZE_PIPELINE_CACHE_READONLY), so a pass writes only what
/// Apple's cache adds. The schedule (`spreadSchedule`, Incremental.swift) is made
/// from groups.tsv for a full rebuild and from the delta's own places for a delta (Update.swift).
func spreadPasses(replayer: URL, database: URL, cache: URL, work: URL, passes: [(name: String, hashes: [UInt64])], from first: Int,
                  progress: @escaping (RebuildProgress) -> Void, passDone: (Int) -> Void, label: String = "", earlyStop: Bool = false) -> String? {
    let total = passes.reduce(0) { $0 + $1.hashes.count }
    let list = work.appendingPathComponent("pass.txt"), whitelist = work.appendingPathComponent("pass.foz")
    let begin = Date()
    var done = passes.prefix(first).reduce(0) { $0 + $1.hashes.count }
    if first > 0 { log("spread: going on after pass \(first) of \(passes.count)") }
    // the early stop of the v series (the first tier's passes only: checked there, FINDINGS 2026-11-27): the size of
    // the helper's own `.list` files tells whether a pass added an entry
    var cutoff = SpreadCutoff()
    let allPasses = !earlyStop, metal = allPasses ? nil : replayerMetalFolder(replayer)
    for (i, pass) in passes.enumerated() where i >= first {
        if Work.stopped { return "stopped" }
        if isRunning("dota2") { return "Dota 2 is running" }
        if !allPasses && cutoff.skips(pass.name) {
            done += pass.hashes.count
            passDone(i + 1)
            continue
        }
        let listBefore = metal.map(metalListBytes)
        // short: the window's line is cut in the middle when too long, and the pass number must stay readable
        let note = (label.isEmpty ? "" : label + ", ") + "pass \(i + 1) of \(passes.count)"
        do { try (pass.hashes.map(hex16).joined(separator: "\n") + "\n").write(to: list, atomically: false, encoding: .utf8) }
        catch { return "spread: \(error.localizedDescription)" }
        try? fm.removeItem(at: whitelist)
        guard run(synthTool.path, ["whitelist", whitelist.path, list.path], work: true).status == 0 else { return Work.stopped ? "stopped" : "spread: writing the pass list failed" }
        let base = done
        let result = runReplay(replayer, database: database, cache: cache,
                               extra: ["--on-disk-replay-whitelist", whitelist.path, "--on-disk-replay-whitelist-mask", "pipeline"], readOnly: true) {
            progress(.replaying(compiled: base + $0, total: total, note: note))
        }
        if Work.stopped { return "stopped" }
        guard result.status == 0 else { return "spread pass \(pass.name) failed (exit \(result.status))" }
        cutoff.record(pass.name, added: listBefore.flatMap { before in metal.map { metalListBytes($0) != before } })
        done += pass.hashes.count
        passDone(i + 1)
    }
    try? fm.removeItem(at: list); try? fm.removeItem(at: whitelist)
    let skippedText = cutoff.skipped > 0 ? " (\(cutoff.skipped) v passes skipped after \(SpreadCutoff.emptyRun) that added nothing)" : ""
    log("spread\(label.isEmpty ? "" : " (\(label))"): \(passes.count) passes\(skippedText), \(total) pipelines, \(Int(Date().timeIntervalSince(begin))) s")
    return nil
}

/// Apple's Metal cache folder of a replay helper: by the bundle identifier of the app it is in (the same-length copy
/// has the game's, a test copy its own); nil when it has none.
func replayerMetalFolder(_ replayer: URL) -> URL? {
    let plist = replayer.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    guard let info = NSDictionary(contentsOf: plist), let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
    if id == "com.valvesoftware.dota2" { return metalCache }
    return URL(fileURLWithPath: NSTemporaryDirectory()).deletingLastPathComponent().appendingPathComponent("C/\(id)/com.apple.metal")
}

/// The bytes of every `.list` file under a Metal cache folder: Apple appends a record for each entry added or removed.
func metalListBytes(_ folder: URL) -> Int {
    guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    var total = 0
    for case let file as URL in files where file.pathExtension == "list" { total += fileSize(file) }
    return total
}
