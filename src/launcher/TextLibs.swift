// "Text libraries (experimental)" in the window's Advanced settings: starts the game with rebuilt copies of some of its
// text libraries (HarfBuzz 0.9.35, Fontconfig 2.11.1, FreeType 2.5.3, Pango and PangoFT2 1.36.8 with Valve's changes
// reproduced: the same versions and the same text, compiled with -O2; Valve ships them unoptimised; which ones a build
// carries, libraries.txt says). Measured on an M4 Pro with the first three: text hitch frames 8-11 ms shorter, a fight
// window's 1% low 42.2 -> 45.3 FPS, the same average (FINDINGS 2026-12-01, two entries). Off by default, and only in
// an app built with them (`make textlibs`: Contents/Helpers/textlibs/ with the libraries, Contents/Resources/textlibs/
// with libraries.txt, build.txt and known.txt, and Contents/Helpers/game-launch; without them no row and no trace of
// the option).
//
// Like KosmicKrisp (KosmicKrisp.swift) it loads the app's own libraries into the game and has not been tested online.
// The game loads them by name from the folder first in DYLD_LIBRARY_PATH, which only a launcher that starts the binary
// itself can set (Steam's hardened client and the game's bash script drop DYLD_*; FINDINGS 2026-11-28). So it takes
// effect only when Steam starts the app as the game's launch option (main.swift, gameLaunchCommand: the app becomes
// game-launch, src/launch/game-launch.c, which starts the game as dota.sh does). The app writes nothing into the Dota
// install, Steam's settings or its data folder for it. The rebuilt PangoFT2 itself (patches/textlibs/pango-0007, the font
// pre-warm) keeps one file in the data folder while it runs in the game: textlibs/fonts-seen.txt, the fonts the game's
// text used, loaded again early at the next start (always at the default data folder: the libraries do not know
// --data). It is safe to delete; `--textlibs` summarises it (textLibsFontsSeenSummary in Help.swift). "Remove the
// shader caches" leaves it: it is no shader cache and does nothing while the option is off.
//
// The libraries replace Valve's own builds of the same versions, so they are used only while the game's ten text
// files (textLibsGameFiles: the text libraries and the libraries around them) are the ones they were checked against
// (known.txt, SHA-256), or the app's own check found them compatible after a Dota update changed some of them
// (textLibsSelfCheckPlan in Help.swift): only Panorama's text layer changed, the names it imports against what the
// app's libraries export (MachO.swift reads the symbol tables; milliseconds, also at a start through Steam); a library
// the app replaces or links changed, those symbol checks and then the identity gate's behaviour checks, run by the app
// with the programs it carries (Contents/Resources/textlibs/gate.sh and Contents/Helpers/textlibs-gate/, the ones
// src/textlibs/verify.sh runs; a few CPU-seconds under Rosetta, read-only on the install, never starting the game),
// in the window only, with the option on, Dota 2 closed and no work running. The outcome is kept per build of the game
// and of the libraries (textlibs/checked.txt in the data folder), so each runs once. Not compatible, or a copy of the
// app without the gate: off until the app is updated; the row and the log say which file and why. The decisions and
// texts are pure functions in Help.swift ("The text libraries"), tested by `make -C src test`.
import Cocoa
import CryptoKit

// MARK: - Locations

let textLibsHelpers = helper("textlibs")
let textLibsResources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/textlibs")
let textLibsKnownFile = textLibsResources.appendingPathComponent("known.txt")
let textLibsBuildFile = textLibsResources.appendingPathComponent("build.txt")
let textLibsLibrariesFile = textLibsResources.appendingPathComponent("libraries.txt")
/// The font pre-warm's file, where the rebuilt PangoFT2 keeps it in the game (pangofc-prewarm.c: the home folder from the
/// user database, as NSHomeDirectory(), never the --data folder).
let textLibsFontsSeenFile = NSHomeDirectory() + "/Library/Application Support/Dota2Launcher/textlibs/fonts-seen.txt"

/// The libraries this copy of the app carries (libraries.txt); empty: none, or the list is not readable or valid.
let textLibsNames: [String] = (try? String(contentsOf: textLibsLibrariesFile, encoding: .utf8)).flatMap(textLibsLibrariesParse) ?? []

/// Whether this copy of the app carries the option (the libraries libraries.txt names, the list they were checked
/// against, the launcher).
/// Intel port: never. This build bundles no text libraries or game-launch (src/Makefile), and the option loads code into
/// the game, which the port does not do. With this false there is no row and the game never starts with them.
let textLibsPresent = false

/// known.txt, read once per run of the app (it is in the bundle). nil: not readable.
let textLibsKnown: [String: String]? = (try? String(contentsOf: textLibsKnownFile, encoding: .utf8)).map(textLibsKnownParse)

/// The app's own check (textLibsSelfCheckPlan): the gate's behaviour checks (src/textlibs/gate.sh) and the programs they
/// run (src/textlibs/gate-build.sh), the outcomes kept per build of the game, and the gate's work folder.
let textLibsGateScript = textLibsResources.appendingPathComponent("gate.sh")
let textLibsGatePrograms = helper("textlibs-gate")
let textLibsGateProgramNames = ["textbench", "ftglyphs", "pangocases", "prewarmguard"]
let textLibsCheckedFile = dataDir.appendingPathComponent("textlibs/checked.txt")
let textLibsGateWork = dataDir.appendingPathComponent("textlibs/gate")

/// Whether this copy of the app carries the gate (an app built without it can only do the symbol check).
let textLibsGateAvailable = fm.fileExists(atPath: textLibsGateScript.path) &&
    textLibsGateProgramNames.allSatisfy { fm.isExecutableFile(atPath: textLibsGatePrograms.appendingPathComponent($0).path) }

/// The SHA-256 of the app's libraries (part of the check's key), read once.
let textLibsOurDigests: [String: String] = {
    var d: [String: String] = [:]
    for name in textLibsNames {
        if let data = try? Data(contentsOf: textLibsHelpers.appendingPathComponent(name), options: .mappedIfSafe) {
            d[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }
    return d
}()

// MARK: - The game's files against known.txt

/// The SHA-256 (hex) of each of the game's text files in `bin` (game/bin/osx64); a missing file is left out. nil: the
/// folder or one of its files cannot be read.
func textLibsGameDigests(_ bin: URL) -> [String: String]? {
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: bin.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
    var digests: [String: String] = [:]
    for name in textLibsGameFiles {
        let url = bin.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { continue }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        digests[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    return digests
}

/// The x86_64 image of a library (MachO.swift); nil: not readable.
func textLibsImage(_ url: URL) -> MachOImage? {
    (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { machOImage($0) }
}

/// The symbol checks on the files as they are now (textLibsSymbolCheck in Help.swift): Panorama's imports against the
/// app's libraries; for the gate also their exports against the game's copies and their GLib imports.
func textLibsSymbolsNow(_ bin: URL, plan: TextLibsSelfCheck) -> (problems: [String], facts: [String]) {
    var ours: [String: MachOImage] = [:]
    for name in textLibsNames { ours[name] = textLibsImage(textLibsHelpers.appendingPathComponent(name)) }
    var game: [String: MachOImage]?
    if plan == .gate {
        var g: [String: MachOImage] = [:]
        for name in textLibsNames + textLibsGLibFiles { g[name] = textLibsImage(bin.appendingPathComponent(name)) }
        game = g
    }
    return textLibsSymbolCheck(carried: textLibsNames, ours: ours, panorama: textLibsImage(bin.appendingPathComponent(textLibsPanoramaFile)),
                               game: game)
}

/// The outcomes kept so far (textlibs/checked.txt).
func textLibsRecords() -> [String: TextLibsCheckRecord] {
    textLibsRecordsParse(try? String(contentsOf: textLibsCheckedFile, encoding: .utf8))
}

private let textLibsRecordsLock = NSLock()
func textLibsSaveRecord(_ record: TextLibsCheckRecord) {
    textLibsRecordsLock.lock(); defer { textLibsRecordsLock.unlock() }
    let text = textLibsRecordsText(try? String(contentsOf: textLibsCheckedFile, encoding: .utf8), adding: record)
    try? fm.createDirectory(at: textLibsCheckedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try text.write(to: textLibsCheckedFile, atomically: true, encoding: .utf8) }
    catch { log("textlibs: the check's outcome could not be kept (\(textLibsCheckedFile.path)): \(error.localizedDescription)") }
}

/// A due gate: what TextLibsGate.start needs.
struct TextLibsDueGate { var key: String; var changed: [String]; var bin: URL }

/// The match of the files in `bin` now, with the app's own check (textLibsSelfCheckPlan): the symbol checks run here
/// when no outcome is kept for this build (milliseconds); a gate that is due is returned for TextLibsGate. `persist`:
/// keep the symbol checks' outcome and log it (not in the preview or `--textlibs`, which change nothing).
func textLibsEvaluate(_ bin: URL, persist: Bool) -> (match: TextLibsMatch, due: TextLibsDueGate?) {
    let digests = textLibsGameDigests(bin)
    guard let changed = textLibsChangedFiles(known: textLibsKnown, game: digests), let game = digests else { return (.unknown, nil) }
    let plan = textLibsSelfCheckPlan(changed, gateAvailable: textLibsGateAvailable)
    guard plan == .symbols || plan == .gate else {
        return (textLibsMatchAfterCheck(changed: changed, plan: plan, record: nil, running: false), nil)
    }
    let key = textLibsCheckKey(game: game, ours: textLibsOurDigests)
    var record = textLibsRecords()[key]
    if record == nil {
        let (problems, facts) = textLibsSymbolsNow(bin, plan: plan)
        let pending = plan == .gate && problems.isEmpty
        if persist { log(textLibsCheckLog(changed: changed, kind: plan == .gate ? "gate" : "symbols", facts: facts, problems: problems, gatePending: pending)) }
        if !pending {
            let r = TextLibsCheckRecord(key: key, passed: problems.isEmpty, kind: plan == .gate ? "gate" : "symbols",
                                        date: ISO8601DateFormatter().string(from: Date()),
                                        detail: (problems.isEmpty ? facts : problems).joined(separator: "; "))
            if persist { textLibsSaveRecord(r) }
            record = r
        }
    }
    let match = textLibsMatchAfterCheck(changed: changed, plan: plan, record: record, running: TextLibsGate.running(key))
    if case .due = match { return (match, TextLibsDueGate(key: key, changed: changed, bin: bin)) }
    return (match, nil)
}

/// The match state, cached by the files' size, modification time and inode: the ten files (about 11 MB) are hashed
/// again only when one of them changed, or when the gate kept a new outcome (`invalidate`). The window asks with
/// `current` (never hashes on the main thread); the start asks with `match` (hashes at once when needed).
enum TextLibsCheck {
    private static let lock = NSLock()
    private static var cached: (signature: String, match: TextLibsMatch, due: TextLibsDueGate?)?
    private static var checking = false

    static func signature(_ bin: URL) -> String {
        bin.path + "\n" + textLibsGameFiles.map { name -> String in
            guard let a = try? fm.attributesOfItem(atPath: bin.appendingPathComponent(name).path) else { return "\(name):-" }
            let size = (a[.size] as? NSNumber)?.intValue ?? -1
            let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let inode = (a[.systemFileNumber] as? NSNumber)?.intValue ?? 0
            return "\(name):\(size):\(date):\(inode)"
        }.joined(separator: " ")
    }

    /// The gate that is due for the files last checked (nil: none, or the files changed since).
    static func dueGate(_ bin: URL) -> TextLibsDueGate? {
        let signature = signature(bin)
        lock.lock(); defer { lock.unlock() }
        guard let c = cached, c.signature == signature else { return nil }
        return c.due
    }

    /// After the gate kept an outcome: the next ask evaluates again.
    static func invalidate() { lock.lock(); cached = nil; lock.unlock() }

    /// A due gate that runs now is shown as checking.
    private static func shown(_ match: TextLibsMatch, _ due: TextLibsDueGate?) -> TextLibsMatch {
        if case .due(let file) = match, let d = due, TextLibsGate.running(d.key) { return .checking(file) }
        return match
    }

    /// The state now, hashing the files when they changed since the last check (a few milliseconds).
    static func match(_ bin: URL) -> TextLibsMatch {
        let signature = signature(bin)
        lock.lock()
        if let c = cached, c.signature == signature { lock.unlock(); return shown(c.match, c.due) }
        lock.unlock()
        let (match, due) = textLibsEvaluate(bin, persist: !previewMode)
        lock.lock(); cached = (signature, match, due); lock.unlock()
        return shown(match, due)
    }

    /// The cached state when the files have not changed since; else nil, and a check off the main thread that calls
    /// `done` on the main queue when it has finished.
    static func current(_ bin: URL, done: @escaping () -> Void) -> TextLibsMatch? {
        let signature = signature(bin)
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.signature == signature { return shown(c.match, c.due) }
        if !checking {
            checking = true
            DispatchQueue.global(qos: .utility).async {
                _ = match(bin)
                lock.lock(); checking = false; lock.unlock()
                DispatchQueue.main.async(execute: done)
            }
        }
        return nil
    }
}

/// The gate's behaviour checks, run by the app (gate.sh with the programs it carries) in the background: once per
/// build of the game, with Dota 2 closed. Stopped at once when Dota 2 appears, or after `limit` seconds; then nothing is
/// kept and it runs again later.
enum TextLibsGate {
    private static let lock = NSLock()
    private static var runningKey: String?
    static let limit: TimeInterval = 300

    static func running(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return runningKey == key }

    /// Starts the gate for `due` off the main thread unless one runs; `done` on the main queue when it has ended.
    static func start(_ due: TextLibsDueGate, done: @escaping () -> Void) {
        lock.lock()
        guard runningKey == nil else { lock.unlock(); return }
        runningKey = due.key
        lock.unlock()
        DispatchQueue.main.async(execute: done) // the row shows "checking"
        DispatchQueue.global(qos: .utility).async {
            _ = runNow(due)
            lock.lock(); runningKey = nil; lock.unlock()
            TextLibsCheck.invalidate()
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Runs the gate now and keeps its outcome when it ran to its end.
    @discardableResult
    static func runNow(_ due: TextLibsDueGate) -> TextLibsGateOutcome {
        let started = Date()
        let outcome = execute(due)
        let seconds = Int(Date().timeIntervalSince(started).rounded())
        let date = ISO8601DateFormatter().string(from: Date())
        switch outcome {
        case .passed(let facts):
            let symbols = textLibsSymbolsNow(due.bin, plan: .gate).facts
            log(textLibsCheckLog(changed: due.changed, kind: "gate", facts: symbols + ["gate.sh in \(seconds) s: \(facts)"], problems: []))
            textLibsSaveRecord(TextLibsCheckRecord(key: due.key, passed: true, kind: "gate", date: date, detail: facts))
            try? fm.removeItem(at: textLibsGateWork)
        case .failed(let why):
            log(textLibsCheckLog(changed: due.changed, kind: "gate", facts: [],
                                 problems: ["gate.sh in \(seconds) s: \(why) (its output: \(textLibsGateWork.path))"]))
            textLibsSaveRecord(TextLibsCheckRecord(key: due.key, passed: false, kind: "gate", date: date, detail: why))
        case .notRun(let why):
            log("textlibs: the gate's behaviour checks did not run to their end (\(why)); they run again later")
        }
        return outcome
    }

    private static func execute(_ due: TextLibsDueGate) -> TextLibsGateOutcome {
        if isRunning("dota2") { return .notRun("Dota 2 is running") }
        try? fm.removeItem(at: textLibsGateWork)
        do { try fm.createDirectory(at: textLibsGateWork, withIntermediateDirectories: true) }
        catch { return .notRun("its work folder could not be made: \(error.localizedDescription)") }
        let output = textLibsGateWork.appendingPathComponent("gate.log")
        guard fm.createFile(atPath: output.path, contents: nil), let handle = FileHandle(forWritingAtPath: output.path) else {
            return .notRun("its log could not be written")
        }
        defer { try? handle.close() }
        let installGame = due.bin.deletingLastPathComponent().deletingLastPathComponent() // game/bin/osx64 -> game
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [textLibsGateScript.path, installGame.path, textLibsHelpers.path, textLibsGatePrograms.path,
                             textLibsGateWork.path] + textLibsNames
        process.currentDirectoryURL = textLibsGateWork
        // the child's own environment (gate.sh sets the test programs' DYLD_LIBRARY_PATH itself); no switch of the app
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": textLibsGateWork.path, "LC_ALL": "C"]
        process.standardOutput = handle
        process.standardError = handle
        log("textlibs: the gate's behaviour checks start (Dota 2's \(due.changed.joined(separator: ", ")) changed): " +
            "\(textLibsGateScript.path) with the programs in \(textLibsGatePrograms.path); output in \(textLibsGateWork.path)")
        do { try process.run() } catch { return .notRun("it could not start: \(error.localizedDescription)") }
        let started = Date()
        var stoppedBy: String?
        var lastLook = Date.distantPast
        while process.isRunning {
            usleep(200_000)
            if Date().timeIntervalSince(lastLook) >= 1 {
                lastLook = Date()
                if isRunning("dota2") { stoppedBy = "Dota 2 started" }
                else if Date().timeIntervalSince(started) > limit { stoppedBy = "it ran longer than \(Int(limit)) s" }
                if stoppedBy != nil { textLibsKillTree(process.processIdentifier); break }
            }
        }
        process.waitUntilExit()
        let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        let summary = try? String(contentsOf: textLibsGateWork.appendingPathComponent("summary.txt"), encoding: .utf8)
        return textLibsGateOutcome(status: process.terminationStatus, output: text, stoppedBy: stoppedBy, summary: summary)
    }
}

/// Ends a process and every process it started (the gate's shell, its subshells and test programs).
func textLibsKillTree(_ pid: Int32) {
    var all: [Int32] = [], queue = [pid]
    while let p = queue.popLast() {
        all.append(p)
        queue += run("/usr/bin/pgrep", ["-P", String(p)]).output.split(separator: "\n").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }
    for p in all { kill(p, SIGKILL) }
}

func textLibsInputs(_ launcher: Launcher, checked: @escaping () -> Void) -> TextLibsInputs {
    let blank = TextLibsInputs(on: UserDefaults.standard.bool(forKey: textLibsKey), viaSteamOption: launcher.viaSteamOption,
                               gameFound: launcher.state.gameFound)
    var i = blank
    if let forced = TextLibsFeature.previewInputs(blank) { i = forced }
    else if i.gameFound {
        i.match = TextLibsCheck.current(gameBin, done: checked)
        // a due gate starts here, in the window only (never at a start through Steam, which it would delay)
        if !previewMode, textLibsGateDue(i.match, on: i.on, gameRunning: launcher.gameRunning, busy: launcher.busy),
           let due = TextLibsCheck.dueGate(gameBin) {
            TextLibsGate.start(due, done: checked)
        }
    }
    if i.on && !i.viaSteamOption { i.launchOption = SteamLaunchOption.state() }
    return i
}

// MARK: - The start (main.swift, gameLaunchCommand, in launch-option mode)

/// The folder that game-launch puts in DYLD_LIBRARY_PATH (before the game's own) when the text libraries take effect: the
/// bundle's Contents/Helpers/textlibs. nil: the game starts with its own (and the log says why when the option is on).
func textLibsFolder(_ command: [String], viaSteamOption: Bool) -> URL? {
    guard textLibsPresent, UserDefaults.standard.bool(forKey: textLibsKey) else { return nil }
    guard let (game, _) = steamGameCommand(command) else {
        log("textlibs: Steam's command does not start with dota.sh or the game binary (\(command.first ?? "-")); the game starts with its own text libraries")
        return nil
    }
    let bin = URL(fileURLWithPath: game).appendingPathComponent("bin/osx64")
    let inputs = TextLibsInputs(on: true, viaSteamOption: viaSteamOption, gameFound: true, match: TextLibsCheck.match(bin))
    let environment = ProcessInfo.processInfo.environment
    guard textLibsTakeEffect(inputs, helpers: true, environment: environment) else {
        if let why = textLibsNotUsedLog(inputs, environment: environment) { log(why) }
        return nil
    }
    let why: String
    if case .accepted(let file, let kind) = inputs.match {
        why = "Dota 2's text files differ from known.txt (\(file)) and the app's own check (\(kind == "gate" ? "symbols and gate" : "symbols")) found its libraries compatible"
    } else { why = "Dota 2's \(textLibsGameFiles.count) text files are the ones known.txt lists" }
    log("textlibs: the game starts with the app's text libraries (experimental): folder \(textLibsHelpers.path); " + why)
    return textLibsHelpers
}

/// `Dota2Launcher --textlibs`: the setting, the game's files against known.txt and the app's own check, the bundled paths.
/// Changes nothing (the symbol checks run but their outcome is not kept; `--textlibs check` keeps it).
func textLibsReport() -> String {
    guard textLibsPresent else { return "this copy of the app has no text libraries (make textlibs)" }
    let match = textLibsMatchText(textLibsEvaluate(gameBin, persist: false).match)
    let build = fm.fileExists(atPath: textLibsBuildFile.path) ? textLibsBuildFile.path : "-"
    let seen = textLibsFontsSeenSummary(try? String(contentsOfFile: textLibsFontsSeenFile, encoding: .utf8))
    return ["textlibs: option \(UserDefaults.standard.bool(forKey: textLibsKey) ? "on" : "off"); Dota 2's text files \(match) (\(gameBin.path))",
            "textlibs: libraries \(textLibsHelpers.path) (\(textLibsNames.joined(separator: ", ")))",
            "textlibs: known.txt \(textLibsKnownFile.path); build.txt \(build)",
            "textlibs: own check: " + (textLibsGateAvailable ? "symbols and gate (\(textLibsGateScript.path), \(textLibsGatePrograms.path))" : "symbols only (no gate in this copy)") +
                "; outcomes \(textLibsCheckedFile.path) (\(textLibsRecords().count) kept)",
            "textlibs: launcher \(gameLauncher.path); takes effect only when Steam starts the app as the game's launch option",
            "textlibs: Steam's launch option \(launchOptionReportText(SteamLaunchOption.state(wait: true)))",
            "textlibs: font pre-warm \(textLibsFontsSeenFile): \(seen)"]
        .joined(separator: "\n")
}

/// `Dota2Launcher --textlibs check`: the app's own check now, its outcome kept: the symbol checks, and the gate when it is
/// due (also with the option off; with Dota 2 closed). Exit 0: the game would start with the app's libraries; 1: they
/// are not compatible, or this copy cannot check them; 2: could not tell (Dota 2 running, the files not readable).
func textLibsCheckCommand() -> Int32 {
    TextLibsCheck.invalidate()
    var (match, due) = textLibsEvaluate(gameBin, persist: true)
    if let d = due {
        if isRunning("dota2") { print("textlibs check: the gate is due; quit Dota 2 first"); return 2 }
        print("textlibs check: the gate's behaviour checks run (a few seconds; \(textLibsGateWork.path))...")
        let outcome = TextLibsGate.runNow(d)
        if case .notRun(let why) = outcome { print("textlibs check: the gate did not run to its end: \(why)") }
        match = textLibsEvaluate(gameBin, persist: true).match
    }
    print("textlibs check: Dota 2's text files \(textLibsMatchText(match))")
    switch match {
    case .matches, .accepted: return 0
    case .incompatible, .differs: return 1
    default: return 2
    }
}

// MARK: - Prepare fonts (the row's button; Launcher.startJob; FontsDerive.swift)

/// Where Prepare fonts decompiles the game's style and layout files while it runs (removed at its end).
let prepareFontsWork = dataDir.appendingPathComponent("textlibs-work")

/// What the last Prepare fonts wrote: the learned and the derived fontsets (for the window's text line).
enum PrepareFonts { static var counts = (learned: 0, derived: 0) }

/// Prepare fonts on the work's thread, with Dota closed: the game's style and layout files decompiled by the bundled
/// ValveResourceFormat CLI (read in place from game/dota/pak01_dir.vpk; written only into the app's data folder), the
/// font requests their labels can make at the window height video.txt names, and the pre-warm's file with the derived
/// part replaced (the learned part kept; FontsDerive.swift, mergedFontsSeen). `output` is the file to write (the
/// pre-warm's by default; another one for tests). nil: written.
func prepareFonts(output: String = textLibsFontsSeenFile, progress: @escaping (RebuildProgress) -> Void) -> String? {
    func interrupted() -> String? { Work.stopped ? "stopped" : isRunning("dota2") ? "Dota 2 is running" : nil }
    guard textLibsPresent else { return "this copy of the app has no text libraries" }
    guard fm.isExecutableFile(atPath: vrfTool.path) else { return "the ValveResourceFormat CLI is not built into this app" }
    let vpk = game.appendingPathComponent("dota/pak01_dir.vpk")
    guard fm.fileExists(atPath: vpk.path) else { return "Dota 2's files were not found (\(vpk.path))" }
    if let reason = interrupted() { return reason }
    // one overall percent (PhaseTicker): reading the files by time, the layout files by count, the writing
    let ticker = PhaseTicker(seconds: prepareFontsPhaseSeconds, progress: progress)
    defer { ticker.stop() }
    ticker.enter(0, text: "Prepare fonts: reading the game's style and layout files...")
    try? fm.removeItem(at: prepareFontsWork)
    defer { try? fm.removeItem(at: prepareFontsWork) }
    let out = prepareFontsWork.appendingPathComponent("vpk")
    let vrf = runVRF(out: prepareFontsWork, [], ["-i", vpk.path, "-e", "vcss_c,vxml_c", "-f", "panorama/styles/,panorama/layout/",
                                                 "-d", "-o", out.path, "-q", "--threads", "2"])
    if let reason = interrupted() { return reason }
    let root = out.appendingPathComponent("panorama")
    guard vrf.status == 0, fm.fileExists(atPath: root.appendingPathComponent("styles").path) else {
        return "the game's style files could not be read (ValveResourceFormat CLI exit \(vrf.status))"
    }
    func files(_ folder: String, _ ext: String) -> [String] {
        let base = root.appendingPathComponent(folder)
        return ((fm.enumerator(atPath: base.path)?.allObjects as? [String]) ?? []).filter { $0.hasSuffix(ext) }.sorted().map { folder + "/" + $0 }
    }
    var styles: [String: (rules: [StyleRule], defines: [String: String])] = [:]
    for rel in files("styles", ".css") {
        if let text = try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) { styles[rel] = parseStyleFile(text) }
    }
    guard let base = styles["styles/dotastyles.css"], base.defines["defaultFont"] != nil else {
        return "the game's base style file (dotastyles) has no defaultFont: the style files changed"
    }
    let defaultFamily = resolvedFamily("defaultFont", base.defines)
    let video = videoSettingsFile().flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    let height = video.flatMap { videoSetting($0, "setting.defaultresheight") }.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    if height == nil { log("textlibs: prepare fonts: video.txt names no height; the fonts are prepared for 1080 lines") }
    let layouts = files("layout", ".xml")
    ticker.enter(1, text: "Prepare fonts: the labels of 0 of \(layouts.count) layout files...")
    var scores: [FontRequest: Double] = [:]
    for (n, rel) in layouts.enumerated() {
        if n % 100 == 0 {
            if let reason = interrupted() { return reason }
            ticker.set(own: Double(n) / Double(max(layouts.count, 1)))
            ticker.set(text: "Prepare fonts: the labels of \(n) of \(layouts.count) layout files...")
        }
        guard let data = try? Data(contentsOf: root.appendingPathComponent(rel)), let file = parseLayoutFile(data) else { continue }
        scoreLabels(file, styles: styles, hud: isHUDFile(rel), defaultFamily: defaultFamily, height: height ?? 1080, into: &scores,
                    stop: { Work.stopped })
    }
    if let reason = interrupted() { return reason }
    let ranked = rankedRequests(scores)
    let existing = parseFontsSeen(try? String(contentsOfFile: output, encoding: .utf8))
    let manifest = (try? String(contentsOf: game.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("appmanifest_\(dotaAppID).acf"), encoding: .utf8)).flatMap(appManifestLanguage)
    let language = existing?.contextLanguage ?? panoramaLanguage(manifest)
    // a file without the game's header (no start with the option yet): the font files the game adds, each at least one
    let fontFiles = ((try? fm.contentsOfDirectory(atPath: game.appendingPathComponent("dota/panorama/fonts").path)) ?? [])
        .filter { ["otf", "ttf", "uifont", "vfont"].contains(($0 as NSString).pathExtension.lowercased()) }.count
    let merged = mergedFontsSeen(existing, derived: ranked, language: language, appFonts: fontFiles)
    if let reason = interrupted() { return reason }
    ticker.enter(2, text: "Prepare fonts: writing the fonts file...")
    let target = URL(fileURLWithPath: output)
    let temporary = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".prepare")
    do {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try merged.text.write(to: temporary, atomically: false, encoding: .utf8)
        if let reason = interrupted() { try? fm.removeItem(at: temporary); return reason }
        _ = try fm.replaceItemAt(target, withItemAt: temporary)
    } catch {
        try? fm.removeItem(at: temporary)
        return "the fonts file could not be written: \(error.localizedDescription)"
    }
    PrepareFonts.counts = (merged.learned, merged.derived)
    log("textlibs: prepare fonts: \(ranked.count) font requests derived from \(styles.count) style and \(layouts.count) layout files at " +
        "\(height ?? 1080) lines, language \(language); wrote \(merged.derived) next to \(merged.learned) learned into \(output)")
    return nil
}

// MARK: - The row

final class TextLibsFeature: WindowFeature {
    /// `--preview-textlibs <state>` in `--preview`: the row in that state (off, on, prepared, steam, changed, nogame, and
    /// after a Dota update: accepted, due, dueoff, checking, incompatible), also in an app without the libraries; no file
    /// is hashed and no check runs.
    static var previewState: String? { previewMode ? launchFlags["--preview-textlibs"] : nil }

    /// The pre-warm's file in `--preview-textlibs on`: a sample (the real file is read in the other states).
    static var previewFontsSeen: String? {
        switch previewState {
        case "on": return "fonts-seen 1\n" + String(repeating: "e\t1\tx\n", count: 197) +
            "prewarm\tat_ms=4200\tms=81.6\tentries=197\tof=197\tskipped=0\tcomplete=1\n"
        case "prepared": return "fonts-seen 1\n" + String(repeating: "e\t1\tx\n", count: 197) + String(repeating: "e\t1\tx\nd\n", count: 315)
        default: return nil
        }
    }

    static func previewInputs(_ real: TextLibsInputs) -> TextLibsInputs? {
        guard let s = previewState else { return nil }
        var i = TextLibsInputs(on: false, viaSteamOption: false, gameFound: true, match: .matches)
        switch s {
        case "on", "prepared": i.on = true
        case "steam": i.on = true; i.viaSteamOption = true
        case "changed": i.on = true; i.match = .differs("libharfbuzz.dylib")
        case "accepted": i.on = true; i.viaSteamOption = true; i.match = .accepted(textLibsPanoramaFile, "symbols")
        case "due": i.on = true; i.match = .due("libpango-1.0.dylib")
        case "dueoff": i.match = .due("libpango-1.0.dylib")
        case "checking": i.on = true; i.match = .checking("libpango-1.0.dylib")
        case "incompatible": i.on = true
            i.match = .incompatible("libpango-1.0.dylib", "the app's libpango-1.0.dylib lacks 3 the game's copy exports")
        case "nogame": i.gameFound = false; i.match = nil
        default: break // off
        }
        return i
    }

    override class func register() {
        guard textLibsPresent else { return } // Intel port: never a row, not even in the preview
        WindowRows.add(.advanced, group: "Text libraries (experimental)", column: .full, order: 40) { context in
            let note = rowNote(textLibsNote(textLibsNames), lines: 3, width: context.width)
            let box = rowSwitch("Use the optimised text libraries (experimental)",
                                tip: "Off by default. Takes effect at the next start of the game through Steam's launch option.",
                                width: context.width)
            let guide = { showLaunchOptionGuide(on: context.launcher.window) }
            rowAddHelpButton(to: box, tip: "How to set Steam's launch option") { _ in guide() }
            // the status (at most two lines) and, while the option is on, the font pre-warm's line right under it
            let status = StatusNoteRow(lines: 3, width: context.width)
            // Prepare fonts: the font requests of the game's style files into the pre-warm's file (FontsDerive.swift)
            let prepare: NSButton? = rowAddTrailingButton(to: box, title: "Prepare fonts", minWidth: 120) { _ in
                TextLibsFeature.prepareClicked(context.launcher)
            }
            prepare?.toolTip = "Prepares the fonts the game's UI can use, from its own files, so that the first match does not hitch " +
                "on text either. Runs with Dota 2 closed, in about half a minute; the next start of the game uses them."
            box.onChange = { box in
                let on = box.state == .on
                if previewMode { context.launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved." }
                else { UserDefaults.standard.set(on, forKey: textLibsKey); log("textlibs: turned \(on ? "on" : "off") in the window") }
                // turned on in a window Steam did not start: it cannot take effect from here; how to set the launch option
                if launchOptionGuideOnSwitch(on: on, viaSteamOption: context.launcher.viaSteamOption, state: SteamLaunchOption.state()) { guide() }
                update()
            }
            box.isOn = UserDefaults.standard.bool(forKey: textLibsKey) // the preview starts from it too
            func update() {
                var inputs = textLibsInputs(context.launcher, checked: { update() })
                if previewMode && previewState == nil { inputs.on = box.isOn }
                box.isOn = inputs.on
                // off while an operation runs (work, a stop, a removal or a cache swap)
                box.isEnabled = !context.launcher.busy && context.launcher.stopping == nil
                var text = textLibsStatus(inputs)
                if inputs.on {
                    text += "\n" + textLibsFontsSeenLine(TextLibsFeature.previewFontsSeen ??
                                                         (try? String(contentsOfFile: textLibsFontsSeenFile, encoding: .utf8)))
                }
                status.setStatus(text, ok: textLibsStatusLight(inputs))
                prepare?.isEnabled = (textLibsPresent || previewMode) && inputs.gameFound && context.launcher.stopping == nil
            }
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, box, status]
        }
    }

    static func prepareClicked(_ launcher: Launcher) {
        guard launcher.stopping == nil else { return }
        if let help = prepareFontsHelp(gameFound: launcher.state.gameFound, gameRunning: launcher.gameRunning || isRunning("dota2"),
                                       busy: launcher.busy) {
            showHelp(help, on: launcher.window); return
        }
        if previewMode { launcher.detail.stringValue = "Preview: \"Prepare fonts\" is inert; nothing is started."; return }
        log("textlibs: prepare fonts asked for in the window")
        launcher.startJob(RowJob(title: "Preparing fonts from the game files...", run: { progress in prepareFonts(progress: progress) },
                                 notice: { failure, seconds in
                                     prepareFontsNotice(failure: failure, seconds: seconds, learned: PrepareFonts.counts.learned,
                                                        derived: PrepareFonts.counts.derived) }))
    }

    /// `--preview-help tlprepare|tlprepbusy` in `--preview`: the sheets of Prepare fonts.
    static func previewSheet(_ which: String, launcher: Launcher) {
        let help = which == "tlprepbusy" ? prepareFontsHelp(gameFound: true, gameRunning: true, busy: true)
            : prepareFontsHelp(gameFound: false, gameRunning: false, busy: false)
        if let h = help { showHelp(h, on: launcher.window) }
    }
}
