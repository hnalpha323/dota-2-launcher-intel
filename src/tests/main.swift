// Tests of the incremental rebuild's logic (launcher/Incremental.swift). `make -C src test`. No game, no network:
// the fixtures are small texts written here. Exit 0 when every check holds; each failure is printed.
import Foundation

// A child that holds the lock until it is killed (the crash test below).
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--hold-lock" {
    let held = RebuildLock.acquire(URL(fileURLWithPath: CommandLine.arguments[2]))
    print(held.lock != nil ? "held" : "busy"); fflush(stdout)
    while true { sleep(60) }
}

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL \(what) (tests/main.swift:\(line))") }
}
func section(_ name: String, _ body: () -> Void) { body(); print("ok   \(name)") }

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dota-2-launcher-tests-\(getpid())")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }

// MARK: - Fingerprint and stamp

let manifestA = "S\tcore/shaders/vfx/a_vulkan_50_ps.vcs\t03929d0c\nM\tdota:materials/x.vmat_c\t11111111:hero:abcd\nH\tdota.vpk:maps/n.vmesh_c\t8b38e6b8\n"
let manifestB = manifestA.replacingOccurrences(of: "11111111", with: "22222222")
let manifestC = manifestA + "G\tdota:models/new.vmdl_c\t0000beef\n"

section("fingerprint: fixture manifests") {
    check(sha16(text: manifestA) == sha16(text: manifestA), "equal manifests have equal fingerprints")
    check(sha16(text: manifestA) != sha16(text: manifestB), "a changed CRC changes the fingerprint")
    check(manifestChanges(old: manifestA, new: manifestA).isEmpty, "no changes between equal manifests")
    check(manifestChanges(old: manifestA, new: manifestB) == ["M": 1], "one changed material")
    check(manifestChanges(old: manifestA, new: manifestC) == ["G": 1], "one new model")
}

func stamp(macos: String = "26B131", pathlen: String = "120,5", export: String = "e1", list: String = "l1", build: String = "6988",
           dirs: String = "d1", renderer: String = "r1", conventions: String = "c1") -> Stamp {
    var s = Stamp()
    s.env = [("macos", macos), ("moltenvk", "m1"), ("pathlen", pathlen), ("layout", "1"), ("conventions", conventions), ("invoker", "5")]
    s.set = [("export", export), ("quality", "0"), ("list", list)]
    s.hint = [("build", build), ("dirs", dirs), ("renderer", renderer)]
    return s
}

section("stamp: format, fields that changed, version 1") {
    let a = stamp()
    check(Stamp.parse(a.text) == a, "a v2 stamp reads back as written")
    check(a.text.hasPrefix("v2 env: macos=26B131 "), "the text starts with the version and env")
    check(a.changes(from: a).isEmpty, "no field changed")
    check(stamp(build: "6990").changes(from: a) == ["hint.build 6988 -> 6990"], "a new build is a hint change only")
    check(stamp(build: "6990").envChanges(a).isEmpty, "a new build does not touch env")
    check(a.envChanges(stamp(pathlen: "131,5")) == ["env.pathlen 120,5 -> 131,5"], "a moved Steam library changes env.pathlen")
    check(a.envChanges(stamp(conventions: "c2")) == ["env.conventions c1 -> c2"], "a new engine table forces a full rebuild (decision 3)")
    let v1 = Stamp.parse("macos=26B131 moltenvk=m1 build=6988 export=e1 conventions=c1 quality=0 invoker=5")!
    check(v1.legacy, "a version 1 stamp is read as legacy")
    check(v1.envChanges(a).isEmpty, "a v1 stamp with today's macOS, MoltenVK, table and rules: env unchanged")
    check(v1.envChanges(stamp(macos: "26C5")) == ["env.macos 26B131 -> 26C5"], "a v1 stamp still notices a new macOS")
    check(a.changes(from: v1).isEmpty, "the fields a v1 stamp lacks are not reported")
    check(Stamp.parse(nil) == nil && Stamp.parse("  ") == nil, "no stamp")
    check(a.with(\.set, "list", "l2").set("list") == "l2", "with() replaces a field")
}

// MARK: - Installed list and diff

func listText(_ g: [UInt64], _ c: [UInt64] = [], header: String = "pipelines=0") -> Data {
    var t = "# dota-2-launcher installed set 1\n# \(header)\n"
    for h in g { t += "g \(hex16(h))\n" }
    for h in c { t += "c \(hex16(h))\n" }
    return Data(t.utf8)
}

section("installed list: parse, digest, diff, quarantine") {
    let installed = PipelineSet.parse(listText([3, 1, 2, 0xffff_ffff_ffff_fff0], [7], header: "added_since_full=5 full=2026-11-25"))!
    check(installed.graphics == [1, 2, 3, 0xffff_ffff_ffff_fff0] && installed.compute == [7], "hashes are read and sorted")
    check(installed.header["added_since_full"] == "5", "the header is read")
    let same = PipelineSet.parse(listText([1, 2, 3, 0xffff_ffff_ffff_fff0], [7], header: "metal_bytes=9"))!
    check(same.digest == installed.digest, "the digest ignores the header")
    check(PipelineSet.parse(installed.serialized())!.digest == installed.digest, "a written list reads back")
    check(PipelineSet.parse(Data("g 12\n".utf8)) == nil, "a file without the magic line is refused")
    check(PipelineSet.parse(Data("# dota-2-launcher installed set 1\nx 0000000000000001\n".utf8)) == nil, "a bad line is refused")
    let current = PipelineSet.parse(listText([2, 3, 4, 5, 0xffff_ffff_ffff_fff0], [7, 8]))!
    let d = diffSets(installed: installed, current: current)
    check(d.newGraphics == [4, 5] && d.newCompute == [8], "new pipelines")
    check(d.goneGraphics == [1] && d.goneCompute.isEmpty, "gone pipelines")
    let q = diffSets(installed: installed, current: current, quarantined: [5])
    check(q.newGraphics == [4] && q.quarantinedLeftOut == 1, "quarantined pipelines are left out of the new ones")
    check(diffSets(installed: installed, current: installed).newCount == 0, "an equal list has nothing new")
    let qfile = tmp.appendingPathComponent("quarantine.txt")
    try? "0000000000000005 aa bb key1 2026-11-25T00:00:00Z\n0000000000000006 aa bb key2 2026-11-25T00:00:00Z\n".write(to: qfile, atomically: true, encoding: .utf8)
    check(readQuarantine(qfile, key: "key1") == [5], "only the quarantine lines of the current key count")
}

// MARK: - Decisions

section("decisions: thresholds") {
    var d = SetDiff()
    func decide(_ d: SetDiff, list: Int = 1000, header: [String: String] = [:], dead: Int = 0, modules: Int = 100, delta: Bool = false) -> UpdatePlan {
        decideAfterDiff(d, newListCount: list, header: header, newModules: 0, deadModules: dead, modules: modules, deltaEnabled: delta)
    }
    if case .listOnly = decide(d) {} else { check(false, "no new pipeline: list only") }
    d.goneGraphics = [1, 2]
    if case .listOnly(let why) = decide(d) { check(why.contains("2 pipelines gone"), "gone only: list only, says how many") } else { check(false, "gone only: list only") }
    d.newGraphics = Array(1...201)
    if case .full(let why) = decide(d) { check(why.contains("over 20%"), "more than 20% new: full rebuild") } else { check(false, "more than 20% new: full rebuild") }
    d.newGraphics = Array(1...200)
    if case .full(let why) = decide(d) { check(why.contains("off until a real Dota update is checked (test V5)"), "20% exactly, delta off: full rebuild naming V5") } else { check(false, "delta off: full") }
    check(decide(d, delta: true) == .delta(200, "200 new of 1000, 0 new modules"), "20% exactly, delta on: a delta")
    d.newGraphics = [1]
    if case .full(let why) = decide(d, header: ["added_since_full": "200"], delta: true) { check(why.contains("compaction"), "added since full over 20%: compaction") } else { check(false, "added since full") }
    if case .full(let why) = decide(d, dead: 11, modules: 100, delta: true) { check(why.contains("modules no longer used"), "dead modules over 10%: compaction") } else { check(false, "dead modules") }
    check(decide(d, dead: 10, modules: 100, delta: true) == .delta(1, "1 new of 1000, 0 new modules"), "dead modules at 10%: still a delta")
    d.newCompute = [9]
    if case .full(let why) = decide(d, delta: true) { check(why.contains("compute"), "a new compute pipeline: full rebuild (first version)") } else { check(false, "compute") }
    check(blobTooLarge(afterDelta: 126, fullBytes: 100), "cache file over 1.25x: compaction")
    check(!blobTooLarge(afterDelta: 125, fullBytes: 100), "cache file at 1.25x: fine")
    check(blobTooLarge(afterDelta: 2_100_000_000, fullBytes: 2_000_000_000), "cache file over 2,048 MB: compaction")
    check(metalCacheEmptied(current: 89, recorded: 100) && !metalCacheEmptied(current: 90, recorded: 100), "Apple's cache under 90%: emptied")
    check(!metalCacheEmptied(current: 0, recorded: 0), "nothing recorded: no verdict")
    check(UpdatePlan.nothing.summary == "nothing" && UpdatePlan.stampOnly("x").summary.hasPrefix("stamp only"), "plan texts")
}

// MARK: - Delta places and schedule

section("delta: places among the new members, spread schedule") {
    // hash, places m f b v, group ids m f b v pair
    let tsv = """
    0000000000000010\t1\t1\t1\t1\t0\t0\t0\t0\t0
    0000000000000020\t2\t1\t2\t2\t0\t1\t0\t0\t0
    0000000000000030\t3\t1\t3\t3\t0\t2\t0\t0\t0
    0000000000000040\t1\t1\t1\t4\t1\t3\t1\t0\t1
    0000000000000050\t1\t1\t1\t1\t2\t4\t2\t1\t2

    """
    let rows = parseGroups(tsv)
    check(rows.count == 5 && rows.allSatisfy(\.hasGroupIds), "groups.tsv rows with group ids")
    check(parseGroups("0000000000000010\t1\t1\t1\t1\n").first?.hasGroupIds == false, "an older groups.tsv has no group ids")
    let full = spreadSchedule(rows)
    check(full.map(\.name) == ["v1", "v2", "v3", "v4", "b1", "b2", "b3", "f1", "m2"], "the full schedule's order (v, b 1-9, f 1-3, m 2)")
    check(full.first { $0.name == "v1" }?.hashes == [0x10, 0x50], "v1 holds the first member of every v group")
    let placed = deltaPlaces(rows, members: [0x30, 0x40, 0x50])!
    check(placed.map(\.hash) == [0x30, 0x40, 0x50], "only the new pipelines, in hash order")
    check(placed.map { Int($0.place[3]) } == [1, 2, 1], "v places counted among the new members of each v group")
    check(placed.map { Int($0.place[0]) } == [1, 1, 1], "m places: one new member per m group")
    check(spreadSchedule(placed).map(\.name) == ["v1", "v2", "b1", "f1"], "the delta's schedule is the largest new count per group")
    check(deltaPlaces(parseGroups("0000000000000010\t1\t1\t1\t1\n"), members: [0x10]) == nil, "no group ids: no delta places")
}

section("spread passes: the v series stops after 8 passes in a row that added nothing") {
    func run(_ added: [String: Bool?], _ names: [String]) -> (ran: [String], skipped: Int) {
        var c = SpreadCutoff(), ran: [String] = []
        for n in names { if c.skips(n) { continue }; ran.append(n); c.record(n, added: added[n] ?? false) }
        return (ran, c.skipped)
    }
    let v = (1...30).map { "v\($0)" }, tail = ["b1", "b2", "f1", "f2", "f3", "m2"]
    // the first tier on build 6997: v1-v19 add, v20 on nothing
    var added: [String: Bool?] = [:]
    for k in 1...19 { added["v\(k)"] = true }
    let a = run(added, v + tail)
    check(a.ran == (1...27).map { "v\($0)" } + tail, "v1-v27 run (v20-v27 empty), v28 on skipped, b, f and m all run")
    check(a.skipped == 3, "the skipped passes are counted")
    // an entry after 7 empty passes resets the count
    added = ["v1": true, "v9": true]
    let b = run(added, v)
    check(b.ran == (1...17).map { "v\($0)" }, "7 empty, one adds, then 8 empty: stop after v17")
    // not known (no Metal folder): never stops
    var unknown: [String: Bool?] = [:]
    for n in v { unknown[n] = .some(nil) }
    check(run(unknown, v).ran == v, "a pass whose effect is not known counts as adding")
    // b, f and m passes neither count nor are skipped
    check(run([:], ["b1", "b2", "b3", "b4", "b5", "b6", "b7", "b8", "b9", "v1"]).ran.count == 10, "only v passes count toward the stop")
}

// MARK: - Failure memory

section("failure memory: no retry of a deterministic failure, back-off for others") {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var m = FailureMemory()
    check(m.allowsAutomaticTry("k", now: t0), "nothing remembered: allowed")
    m.record("k", kind: .deterministic, note: "4 shader libraries failed to compile", now: t0)
    check(!m.allowsAutomaticTry("k", now: t0.addingTimeInterval(365 * 86_400)), "deterministic: never automatically for this key")
    check(m.allowsAutomaticTry("other key", now: t0), "a new key (new game files, macOS, app) is tried")
    var t = FailureMemory()
    t.record("x", kind: .transient, note: "replay failed (exit 6)", now: t0)
    check(t.allowsAutomaticTry("x", now: t0.addingTimeInterval(1)), "first transient failure: one retry at the next launch")
    t.record("x", kind: .transient, note: "replay failed (exit 6)", now: t0)
    check(!t.allowsAutomaticTry("x", now: t0.addingTimeInterval(86_399)) && t.allowsAutomaticTry("x", now: t0.addingTimeInterval(86_400)), "second: not before 1 day")
    t.record("x", kind: .transient, note: "replay failed (exit 6)", now: t0)
    check(!t.allowsAutomaticTry("x", now: t0.addingTimeInterval(7 * 86_400 - 1)) && t.allowsAutomaticTry("x", now: t0.addingTimeInterval(7 * 86_400)), "third: not before 7 days")
    t.record("x", kind: .transient, note: "again", now: t0)
    check(t.entry("x")?.count == 4 && t.entry("x")?.next == t0.addingTimeInterval(7 * 86_400), "later ones: 7 days")
    t.record("x", kind: .deterministic, note: "2 shader libraries failed", now: t0)
    check(t.entry("x")?.kind == .deterministic && t.entry("x")?.next == nil, "a deterministic failure overrides the back-off")
    let file = tmp.appendingPathComponent("failures.txt")
    try? m.write(file)
    let back = FailureMemory.read(file)
    check(back.entry("k")?.note == "4 shader libraries failed to compile" && back.entry("k")?.kind == .deterministic && back.entry("k")?.next == nil, "written and read back")
    m.clear("k")
    try? m.write(file)
    check(!FileManager.default.fileExists(atPath: file.path), "cleared: the file goes")
    check(FailureMemory.read(tmp.appendingPathComponent("absent.txt")).entries.isEmpty, "no file: nothing remembered")
}

// MARK: - Quarantine search

section("quarantine: finding the failing shader pairs") {
    var calls = 0
    check(findFailingPairs(Array(0..<16)) { _ in calls += 1; return true }.isEmpty && calls == 1, "a clean delta needs one test")
    check(findFailingPairs(Array(0..<16)) { !$0.contains(5) } == [5], "one bad pair is found")
    check(findFailingPairs(Array(0..<16)) { !$0.contains(5) && !$0.contains(12) } == [5, 12], "two bad pairs are found")
    let coarse = findFailingPairs(Array(0..<256), rounds: 2) { !$0.contains(100) }
    check(coarse.contains(100) && coarse.count == 64, "after the rounds run out the suspect group is quarantined whole")
    check(findFailingPairs([1, 2, 3, 4]) { !($0.contains(1) && $0.contains(4)) } == [1, 2, 3, 4], "a failure that needs two halves keeps the group whole")
    var probes: [[Int]] = []
    check(findFailingPairs(Array(0..<16), knownFailing: true) { probes.append($0); return !$0.contains(5) } == [5]
          && !probes.contains(Array(0..<16)), "a replay that just failed: the whole set is not probed again")
}

// MARK: - Staleness

section("staleness: new families past the thresholds, renderer changed") {
    let baseline = EngineBaseline.parse("# learned build=6988\nrenderer libscenesystem.dylib aaaa\nknown stickers 7122\nknown error 23\n")
    check(baseline.learnedBuild == "6988" && baseline.known == ["stickers", "error"], "the baseline file is read")
    let report = FamilyReport.parse("# families without engine rows; materials 29145\nstickers\t7122\nerror\t23\n")
    check(report.materials == 29145 && report.missing.count == 2, "the derivation's report is read")
    let none = staleness(report, baseline: baseline, renderer: ["libscenesystem.dylib": "aaaa"])
    check(none.newFamilies.isEmpty && !none.warns() && !none.rendererChanged, "on the learned build: 0 new families, no warning")
    let two = staleness(FamilyReport.parse("# x; materials 29145\nstickers\t7122\nnew_a\t5\nnew_b\t5\n"), baseline: baseline, renderer: ["libscenesystem.dylib": "bbbb"])
    check(two.newFamilies == ["new_a", "new_b"] && !two.warns() && two.rendererChanged, "2 families, 10 materials: no warning; renderer changed")
    check(staleness(FamilyReport.parse("# x; materials 29145\na\t1\nb\t1\nc\t1\n"), baseline: baseline, renderer: [:]).warns(), "3 new families: warning")
    check(staleness(FamilyReport.parse("# x; materials 29145\na\t20\n"), baseline: baseline, renderer: [:]).warns(), "20 materials: warning")
    check(staleness(FamilyReport.parse("# x; materials 1000\na\t5\n"), baseline: baseline, renderer: [:]).warns(), "0.5% of all materials: warning")
}

// MARK: - The lock

section("lock: one at a time, no stale lock after a crash") {
    let file = tmp.appendingPathComponent("caches/rebuild.lock")
    let first = RebuildLock.acquire(file)
    check(first.lock != nil, "the first copy gets the lock")
    let second = RebuildLock.acquire(file)
    check(second.lock == nil && second.holder == getpid(), "a second one is refused and told who holds it")
    first.lock?.release()
    let third = RebuildLock.acquire(file)
    check(third.lock != nil, "after release it is free again")
    third.lock?.release()
    // another process holds it, then dies without releasing (kill -9)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--hold-lock", file.path]
    let pipe = Pipe()
    child.standardOutput = pipe
    try? child.run()
    let said = String(decoding: pipe.fileHandleForReading.readData(ofLength: 5), as: UTF8.self)
    check(said.hasPrefix("held"), "the other process holds the lock")
    let busy = RebuildLock.acquire(file)
    check(busy.lock == nil && busy.holder == child.processIdentifier, "while it lives the lock is refused, with its pid")
    kill(child.processIdentifier, SIGKILL)
    child.waitUntilExit()
    let after = RebuildLock.acquire(file)
    check(after.lock != nil, "after a crash the lock is free (no stale lock)")
    after.lock?.release()
    let blocked = tmp.appendingPathComponent("not-a-folder")
    FileManager.default.createFile(atPath: blocked.path, contents: Data())
    let unopened = RebuildLock.acquire(blocked.appendingPathComponent("rebuild.lock"))
    check(unopened.lock == nil && unopened.openFailure != nil, "a lock file that cannot be opened says so (not another copy)")
}

// MARK: - Shader quality levels

section("quality: the export manifest names its level") {
    let q0 = "S\tcore/shaders/vfx/a_vulkan_50_ps.vcs\t03929d0c\nM\tdota:materials/x.vmat_c\t11111111:hero:abcd\n"
    let q1 = "S\tcore/shaders/vfx/a_vulkan_50_ps.vcs\t03929d0c\nM\tdota:materials/x.vmat_c\t11111111:hero:abcd:q1\n"
    let failedFirst = "M\tdota:materials/y.vmat_c\t22222222:hero:abcd:q1:failed\n" + q1
    check(exportQuality(manifest: q0) == 0, "a material version without a level tag: quality 0")
    check(exportQuality(manifest: q1) == 1, "\":q1\" at the end: quality 1")
    check(exportQuality(manifest: failedFirst) == 1, "a failed material is skipped, the next one names the level")
    check(exportQuality(manifest: "S\tx\t1\n") == nil, "no material: no level")
    check(manifestChanges(old: q0, new: q1) == ["M": 1], "the other level changes every material's version (re-read on a flip)")
}

section("quality: the engine table's digest per level") {
    let base = "# table\nout\ta\t\t1|2|3|0,15|tri\n"
    let tagged = base + "q1:# learned at quality 1\nq1:out\tb\t\t4|5|6|0,15|tri\n"
    check(engineTableDigest(tagged, quality: 0) == sha16(text: base), "level 0 reads the table without its q1: lines, byte for byte")
    check(engineTableDigest(tagged, quality: 1) == sha16(text: tagged), "level 1 reads all of it")
    check(engineTableDigest(base, quality: 0) == sha16(text: base) && engineTableDigest(base, quality: 1) == sha16(text: base), "no tagged line: the file's digest at every level")
    check(engineTableDigest("q2:x\n" + base, quality: 1) == sha16(text: base), "q2: lines are left out at level 1")
    check(engineTableDigest("quality\n" + base, quality: 0) == sha16(text: "quality\n" + base), "a line that only starts with q is kept")
}

section("quality: level selection and the flip") {
    let at0 = stamp(), at1 = stamp().with(\.set, "quality", "1")
    let kept1 = at1.with(\.set, "list", "k1")
    func plan(_ stored: Stamp, _ now: Stamp, parked: Stamp? = nil, intact: Bool = true, metal: Int = 100, parkedMetal: Int = 100) -> LevelPlan {
        levelPlan(stored: stored, now: now, parked: parked, parkedIntact: intact, metalNow: metal, parkedMetal: parkedMetal)
    }
    check(plan(at0, at0) == .same, "same level: nothing to do")
    check(plan(at1, at1, parked: at0) == .same, "same level 1: nothing, whatever is kept")
    check(plan(at0, at1) == .rebuild(from: 0, to: 1), "0 -> 1 with nothing kept: full rebuild for 1")
    check(plan(at1, at0) == .rebuild(from: 1, to: 0), "1 -> 0 with nothing kept: full rebuild for 0")
    check(plan(at0, at1, parked: kept1) == .putBack(1), "0 -> 1 with level 1 kept and nothing else changed: put back")
    check(plan(at0, at1, parked: kept1, intact: false) == .rebuild(from: 0, to: 1), "kept cache file damaged: rebuild")
    check(plan(at0, at1, parked: kept1, metal: 80, parkedMetal: 100) == .rebuild(from: 0, to: 1), "Apple's cache emptied since: rebuild")
    check(plan(at0, at1, parked: kept1.with(\.hint, "build", "6989")) == .rebuild(from: 0, to: 1), "kept caches of another game build: rebuild")
    check(plan(at0, at1, parked: kept1.with(\.env, "macos", "26C5")) == .rebuild(from: 0, to: 1), "kept caches of another macOS: rebuild")
    check(plan(at0, at1, parked: kept1.with(\.env, "conventions", "c2")) == .rebuild(from: 0, to: 1), "kept caches of another engine table: rebuild")
    check(plan(at0, at1, parked: at1.with(\.set, "list", "-")) == .rebuild(from: 0, to: 1), "kept caches without a list: rebuild")
    check(plan(at0, at1, parked: kept1.with(\.set, "quality", "0")) == .rebuild(from: 0, to: 1), "kept caches of the wrong level: rebuild")
    var noQuality = at0; noQuality.set = noQuality.set.filter { $0.key != "quality" }
    check(plan(noQuality, at1) == .same, "a stamp without a level is not a flip")
    check(at0.envChanges(at1).isEmpty, "the level is not in env: a flip is not a full-rebuild reason by itself")
    // keeping a level aside after a run: compared with that level's own stamp of now (table and rules are per level)
    let q0 = at0.with(\.env, "conventions", "t0"), q1 = at1.with(\.env, "conventions", "t1").with(\.env, "invoker", "6")
    check(q0.envChanges(q1).count == 2, "the two levels' stamps differ in env (table digest and rules version)")
    check(keepParkedLevel(kept: q0, installed: q1, keptLevelNow: q0), "level 0 kept, level 1 installed, nothing changed: kept")
    check(keepParkedLevel(kept: q1, installed: q0, keptLevelNow: q1), "level 1 kept, level 0 installed, nothing changed: kept")
    check(!keepParkedLevel(kept: q0, installed: q1, keptLevelNow: q0.with(\.env, "macos", "26C5")), "kept level, macOS changed: removed")
    check(!keepParkedLevel(kept: q1, installed: q0, keptLevelNow: q1.with(\.env, "conventions", "t1b")), "kept level, its own table changed: removed")
    check(!keepParkedLevel(kept: q1, installed: q0, keptLevelNow: q1.with(\.env, "invoker", "7")), "kept level, its own rules changed: removed")
    check(!keepParkedLevel(kept: q1, installed: q0.with(\.hint, "build", "6989"), keptLevelNow: q1), "kept level of another game build: removed")
    check(!keepParkedLevel(kept: q0, installed: q0, keptLevelNow: q0), "the level now installed: removed")
    check(!keepParkedLevel(kept: nil, installed: q0, keptLevelNow: q1), "no stamp kept: removed")
    check(levelChangeText(.same) == nil, "no text without a change")
    check(levelChangeText(.rebuild(from: 0, to: 1))?.contains("(about half an hour on an M4 Pro (longer on Intel)") == true, "0 -> 1: says why and about how long (the first tier)")
    check(levelChangeText(.rebuild(from: 1, to: 0))?.contains("(about 12 minutes on an M4 Pro (longer on Intel)") == true, "1 -> 0: says why and about how long (the first tier)")
    check(levelChangeText(.putBack(0))?.contains("put back") == true, "put back: says so")
}

section("quality: Apple's Metal cache kept with a level") {
    let at0 = stamp(), at1 = stamp().with(\.set, "quality", "1")
    let built0 = at0.with(\.set, "list", "x9") // the same level, other caches
    // when a rebuild stages a copy
    check(metalStagingPlan(installed: at0, target: at1, staged: nil, stagedExists: false, replayStarted: false) == .init(discard: false, stage: true),
          "another level, nothing staged, no replay yet: copy the installed level's folder")
    check(metalStagingPlan(installed: at0, target: at1, staged: nil, stagedExists: false, replayStarted: true) == .init(discard: false, stage: false),
          "resumed after a replay and no copy: never copy a folder holding the new level's entries")
    check(metalStagingPlan(installed: at0, target: at1, staged: at0, stagedExists: true, replayStarted: true) == .init(discard: false, stage: false),
          "resumed with the copy of the installed caches: keep it, no new copy")
    check(metalStagingPlan(installed: at0, target: at1, staged: built0, stagedExists: true, replayStarted: false) == .init(discard: true, stage: true),
          "a copy of other caches, no replay yet: replace it")
    check(metalStagingPlan(installed: at0, target: at1, staged: nil, stagedExists: true, replayStarted: false) == .init(discard: true, stage: true),
          "a copy without its stamp: replace it")
    check(metalStagingPlan(installed: at0, target: at0, staged: at0, stagedExists: true, replayStarted: false) == .init(discard: true, stage: false),
          "a rebuild at the installed level: no copy, an old one removed")
    check(metalStagingPlan(installed: nil, target: at1, staged: nil, stagedExists: false, replayStarted: false) == .init(discard: false, stage: false),
          "no caches installed: nothing to copy")
    check(stagedMetalValid(staged: at0, installed: at0) && !stagedMetalValid(staged: at0, installed: at1) && !stagedMetalValid(staged: nil, installed: at0),
          "a copy belongs only to the caches with its stamp")
    check(metalWritingSteps.contains("metal-staged") && metalWritingSteps.contains("tier-replay"), "the steps after which the folder holds the new level")
    // put back with and without a kept folder
    let kept1 = at1.with(\.set, "list", "k1")
    check(levelPlan(stored: at0, now: at1, parked: kept1, parkedIntact: true, metalNow: 10, parkedMetal: 100, parkedHasMetalCache: true) == .putBack(1),
          "Apple's cache emptied since, but its folder is kept with the level: put back")
    check(levelPlan(stored: at0, now: at1, parked: kept1, parkedIntact: true, metalNow: 10, parkedMetal: 100) == .rebuild(from: 0, to: 1),
          "Apple's cache emptied and no kept folder (an older version kept the level): rebuild, as before")
    check(levelPlan(stored: at0, now: at1, parked: kept1, parkedIntact: true, metalNow: 100, parkedMetal: 100) == .putBack(1),
          "no kept folder, Apple's cache intact: put back, as before")
    // the file steps, on folders in the test's temporary folder
    let fm = FileManager.default
    let root = tmp.appendingPathComponent("metal-test")
    func folder(_ name: String, _ content: String) -> URL {
        let d = root.appendingPathComponent(name)
        try? fm.removeItem(at: d)
        try? fm.createDirectory(at: d.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try? content.write(to: d.appendingPathComponent("sub/functions.data"), atomically: true, encoding: .utf8)
        return d
    }
    func content(_ d: URL) -> String? { try? String(contentsOf: d.appendingPathComponent("sub/functions.data"), encoding: .utf8) }
    let live = root.appendingPathComponent("live"), aside = root.appendingPathComponent("aside"), left = root.appendingPathComponent("kept0/metal")
    _ = folder("live", "level 1")
    check(cloneFolder(live, to: root.appendingPathComponent("clone")) && content(root.appendingPathComponent("clone")) == "level 1"
          && !fm.fileExists(atPath: root.appendingPathComponent("clone.partial").path), "a folder copy is complete, with no partial left")
    check(!cloneFolder(root.appendingPathComponent("missing"), to: root.appendingPathComponent("clone2"))
          && !fm.fileExists(atPath: root.appendingPathComponent("clone2").path), "copying a missing folder fails and leaves nothing")
    var kept = folder("kept", "level 0")
    var notes = putBackMetalFolders(live: live, kept: kept, leftTo: left, staged: nil, aside: aside)
    check(content(live) == "level 0" && content(left) == "level 1" && !fm.fileExists(atPath: kept.path) && !fm.fileExists(atPath: aside.path),
          "put back: the kept folder becomes the live one, the live one is kept with the level left")
    check(notes.first?.hasPrefix("put back") == true, "put back: says so")
    _ = folder("live", "level 1 with entries of a stopped rebuild")
    kept = folder("kept", "level 0")
    let staged = folder("staged", "level 1 before that rebuild")
    _ = putBackMetalFolders(live: live, kept: kept, leftTo: left, staged: staged, aside: aside)
    check(content(live) == "level 0" && content(left) == "level 1 before that rebuild" && !fm.fileExists(atPath: aside.path),
          "put back with a staged copy: the copy from before the stopped rebuild is kept, not the live folder")
    _ = folder("live", "level 1")
    notes = putBackMetalFolders(live: live, kept: root.appendingPathComponent("none"), leftTo: left, staged: nil, aside: aside)
    check(content(live) == "level 1" && content(left) == "level 1" && notes.first?.contains("older version") == true,
          "no kept folder: the live one stays, a copy is kept with the level left, the log says Apple's entries may be incomplete")
    _ = folder("live", "level 1")
    kept = folder("kept", "level 0")
    _ = putBackMetalFolders(live: live, kept: kept, leftTo: nil, staged: nil, aside: aside)
    check(content(live) == "level 0" && !fm.fileExists(atPath: aside.path), "the level left not kept: its folder is removed")
    try? fm.removeItem(at: live); try? fm.removeItem(at: left)
    kept = folder("kept", "level 0")
    notes = putBackMetalFolders(live: live, kept: kept, leftTo: left, staged: nil, aside: aside)
    check(content(live) == "level 0" && !fm.fileExists(atPath: left.path) && notes.contains { $0.contains("was missing") },
          "no live folder: the kept one is put back and not copied as the level left's")
    try? fm.removeItem(at: root.appendingPathComponent("gone"))
    do { try swapFolder(live: live, kept: root.appendingPathComponent("gone"), aside: aside); check(false, "swap with a missing kept folder fails") }
    catch { check(content(live) == "level 0", "a failed swap moves the live folder back") }
    check(folderBytes(live) == "level 0".utf8.count, "folder size counts the files")
}

section("first tier: the tier list, the two-step split, the state") {
    var set = PipelineSet()
    set.graphics = [1, 2, 3, 4, 5, 6, 7, 8]
    set.compute = [100, 200]
    let tierText_ = "# dota-2-launcher tier 1\n# pipelines=3 of=8 static_rows=10 static_unresolved=0 flag_rows=5 flag_unresolved=0\n" +
        "0000000000000003\n0000000000000001\n0000000000000006\n"
    guard let tier = TierList.parse(tierText_) else { check(false, "the tier list reads"); return }
    check(tier.graphics == [1, 3, 6] && tier.header["pipelines"] == "3", "the tier list reads, sorted, with its header")
    check(TierList.parse("0000000000000001\n") == nil, "a tier list without its first line is not one")
    check(TierList.parse("# dota-2-launcher tier 1\nnot a hash\n") == nil, "a malformed line: no tier (one step)")
    guard let split = tierSplit(set: set, tier: tier) else { check(false, "the split exists"); return }
    check(split.first.graphics == [1, 3, 6] && split.first.compute == [100, 200], "step 1: the tier and every compute pipeline")
    check(split.rest == [2, 4, 5, 7, 8], "step 2: the rest of the graphics pipelines")
    var both = split.first
    both.graphics = uniqueSorted((both.graphics + split.rest).sorted())
    check(both.digest == set.digest, "the two steps together are the full set, hash for hash")
    check(split.first.digest != set.digest, "the tier's list is not the full set's (its stamp names another list)")
    check(tierSplit(set: set, tier: nil) == nil, "no tier list (missing or stale table): one step, as before")
    check(tierSplit(set: set, tier: TierList(graphics: [], header: [:])) == nil, "an empty tier: one step")
    check(tierSplit(set: set, tier: TierList(graphics: [1, 9], header: [:])) == nil, "a hash the set does not have (another derivation): one step")
    check(tierSplit(set: set, tier: TierList(graphics: [1, 2, 3, 4, 5], header: [:])) == nil, "a tier over half the set: one step")
    check(tierSplit(set: set, tier: TierList(graphics: [1, 2, 3, 4], header: [:])) != nil, "exactly half: two steps")

    let state = TierState(stage: .tier, table: "t1", list: split.first.digest, tier: split.first.count, full: set.count, date: "2026-11-26T01:00:00Z")
    check(TierState.parse(state.text) == state, "the tier state reads back as written")
    check(TierState.parse(nil) == nil && TierState.parse("nonsense") == nil, "no state file: none (the same as a full set)")
    check(!restDue(state, stampList: split.first.digest), "the tier installed, the rest not asked for: nothing due (the first tier is a finished install)")
    check(tierOnlyInstalled(state, stampList: split.first.digest), "the tier installed, the stamp names its list: a first-tier install")
    var wanted = state; wanted.restWanted = true
    check(TierState.parse(wanted.text) == wanted && wanted.text.contains("rest=wanted"), "the wanted rest is kept in the state file")
    check(TierState.parse("stage=tier table=t list=l tier=1 full=2 date=-\n")?.restWanted == false, "a state file of before (no rest field): not wanted")
    check(restDue(wanted, stampList: split.first.digest), "the rest asked for: due")
    check(!restDue(wanted, stampList: set.digest) && !tierOnlyInstalled(state, stampList: set.digest),
          "the stamp names another list (the full set installed since): nothing due, not a first-tier install")
    var full = state; full.stage = .full; full.list = set.digest
    check(!restDue(full, stampList: set.digest), "the full set installed: nothing due")
    check(!restDue(nil, stampList: split.first.digest), "no state: nothing due")
    // a new tier table changes neither the stamp nor what is installed: only the state names the table
    var newTable = full; newTable.table = "t2"
    check(!restDue(newTable, stampList: set.digest), "a changed tier table does not make the installed full set due")
    let a = stamp(list: set.digest), b = stamp(list: set.digest)
    check(a.envChanges(b).isEmpty && a.changes(from: b).isEmpty, "the stamp has no tier table field (a new table never invalidates caches)")
    let text = tierText(wanted, quality: 0)
    check(text.contains("5 of 10") && text.contains("other 5") && text.contains("about 40 minutes"), "the window says what is installed, what is left and how long")
    check(tierText(wanted, quality: 1).contains("about 1 h 45 min"), "the rest at level 1: about 1 h 45 min (105 min measured)")
    check(tierOnlyText(state) == "first part installed (5 of 10 pipelines); the full set is optional", "--info's words for a finished first tier")
    let note = fullSetNote()
    check(note.contains("about 40 minutes more at shader quality 0") && note.contains("about 1 h 45 min at shader quality 1") && note.contains("Dota closed"),
          "the window row names the extra time at both levels")

    // the default: the first tier is the finished rebuild
    check(!rebuildWantsRest(installed: state, stampList: split.first.digest, sameLevel: true),
          "a rebuild (a forced one, say) over a finished first tier builds the tier anew, not the rest")
    check(rebuildWantsRest(installed: wanted, stampList: split.first.digest, sameLevel: true), "the rest asked for: the rebuild goes on from the installed tier")
    check(!rebuildWantsRest(installed: nil, stampList: nil, sameLevel: true), "no installed state: the first tier only")
    check(!rebuildWantsRest(installed: wanted, stampList: set.digest, sameLevel: true), "a wanted rest of caches replaced since does not count")
    check(!rebuildWantsRest(installed: wanted, stampList: split.first.digest, sameLevel: false),
          "a rest asked for at one level is not built by a rebuild for the other level")

    // estimates (FINDINGS 2026-11-26: the tier after 12.1 / 11.6 min at level 0, 32 / 29 min at level 1)
    check(rebuildEstimate(quality: 0) == "about 12 minutes" && rebuildEstimate(quality: 1) == "about half an hour", "the default rebuild: the first tier")
    check(rebuildEstimate(quality: 0, mode: .oneStep) == "about 45 minutes" && rebuildEstimate(quality: 1, mode: .oneStep) == "about 2 hours",
          "one step (no tier table)")
    check(tierEstimate(quality: 0) == ("about 12 minutes", "about 40 minutes") && tierEstimate(quality: 1) == ("about half an hour", "about 1 h 45 min"),
          "the two steps' estimates")

    // the update check with only the first tier installed: compared with the new derivation's first tier
    var newSet = set; newSet.graphics = [1, 2, 3, 4, 5, 6, 7, 8, 9]  // a Dota update added pipeline 9 outside the tier
    let newTier = TierList(graphics: [1, 3, 6], header: [:])
    let compare = updateCompareTier(installed: state, stampList: split.first.digest, current: newSet, tier: newTier)
    check(compare?.graphics == [1, 3, 6] && compare?.compute == [100, 200], "a first-tier install is compared with the new first tier")
    if let c = compare {
        let installedTier = split.first
        let d = diffSets(installed: installedTier, current: c)
        check(d.newCount == 0, "the full set's pipelines that are not installed are not new work")
        check(decideAfterDiff(d, newListCount: c.count, header: [:], newModules: 0, deadModules: 0, modules: 1, deltaEnabled: false) == .listOnly("the list is unchanged"),
              "nothing new in the tier: list only, no rebuild")
        let d2 = diffSets(installed: installedTier, current: newSet)
        check(decideAfterDiff(d2, newListCount: newSet.count, header: [:], newModules: 0, deadModules: 0, modules: 1, deltaEnabled: false) != .listOnly("the list is unchanged"),
              "(compared with the full set instead, the rest would be new work every time)")
        let after = tierStateAfterUpdate(wanted, tierList: c, full: newSet.count, table: "t2", date: "d")
        check(after.stage == .tier && after.list == c.digest && after.tier == 5 && after.full == 11 && after.table == "t2" && after.restWanted,
              "after the check the state names the new tier's list (the install stays a first tier)")
        check(tierOnlyInstalled(after, stampList: c.digest), "the stamp written with that list: still a first-tier install")
    }
    let grown = TierList(graphics: [1, 3, 6, 9], header: [:])
    check(updateCompareTier(installed: state, stampList: split.first.digest, current: newSet, tier: grown)?.graphics == [1, 3, 6, 9],
          "a new pipeline in the new tier is new work")
    check(updateCompareTier(installed: state, stampList: split.first.digest, current: newSet, tier: nil) == nil,
          "no usable tier in the new derivation: compared with the full set")
    check(updateCompareTier(installed: full, stampList: set.digest, current: newSet, tier: newTier) == nil, "the full set installed: compared with the full set")

    // a level set aside keeps its tier state, and the put-back restores it
    check(keptTierState(state, stampList: split.first.digest) == state, "a first tier set aside keeps its state (kept, not refused)")
    check(keptTierState(full, stampList: set.digest) == full, "a full set's state is kept with it")
    check(keptTierState(state, stampList: set.digest) == nil, "a state of other caches is not kept (the level counts as the full set)")
    check(keptTierState(nil, stampList: set.digest) == nil, "built in one step: no state")
    let at0 = stamp(list: split.first.digest), at1 = stamp().with(\.set, "quality", "1")
    check(levelPlan(stored: at1, now: at0, parked: at0, parkedIntact: true, metalNow: 100, parkedMetal: 100, parkedHasMetalCache: true) == .putBack(0),
          "a kept first tier is put back like a full set (the level plan does not look at the tier)")
    check(keepParkedLevel(kept: at0, installed: at1, keptLevelNow: at0), "and survives the prune")
}

// MARK: - The rebuild's name and the window's text after the due work

section("rebuild name by mode; the due work's result text") {
    check(rebuildWayText(mode: .firstTier).contains("the first tier (about 12 min"), "the default: the first tier")
    check(rebuildWayText(mode: .oneStep).contains("one step") && !rebuildWayText(mode: .oneStep).contains("first tier"),
          "no tier table: one step, no first tier named")

    check(dueWorkNotice(failure: nil, ran: .putBack, seconds: 9, interruption: false) == "Shader caches put back in 9 s.", "a put-back that ran")
    check(dueWorkNotice(failure: nil, ran: .blob, seconds: 2, interruption: false).hasPrefix("Shader caches put back"), "the cache file put back")
    check(dueWorkNotice(failure: nil, ran: .rebuild, seconds: 700, interruption: false) == "Shaders rebuilt in 700 s.",
          "a put-back that fell back to a rebuild says rebuilt (ran: .rebuild)")
    check(dueWorkNotice(failure: nil, ran: .update, seconds: 30, interruption: false).hasPrefix("Shaders checked for the Dota update"), "the update check")
    check(dueWorkNotice(failure: nothingDue, ran: nil, seconds: 0, interruption: true).hasPrefix("Nothing to do"), "nothing due any more")
    let other = dueWorkNotice(failure: otherWorkDue, ran: nil, seconds: 0, interruption: true)
    check(other.hasPrefix("Not started") && !other.contains("up to date"), "other work due: its own text, not \"up to date\"")
    check(dueWorkNotice(failure: "stopped", ran: .rebuild, seconds: 5, interruption: true).hasPrefix("Stopped (stopped)"), "a stop")
    check(dueWorkNotice(failure: "could not put back the kept caches: x", ran: .putBack, seconds: 1, interruption: false)
          .hasPrefix("Put-back failed (could not put back"), "a failed put-back: its own text")
    check(dueWorkNotice(failure: "replay failed (exit 1)", ran: .rebuild, seconds: 1, interruption: false).hasPrefix("Rebuild failed"), "a failed rebuild")
    check(dueWorkNotice(failure: "another copy of the app (process 1) is already rebuilding the shaders", ran: nil, seconds: 0, interruption: true)
          .hasPrefix("Not started: another copy"), "another copy holds the lock")
}

// MARK: - The window's instructions (Help.swift): shown only when their condition holds

section("in-app instructions: conditions and texts") {
    let page = "https://example.invalid/releases/latest"
    check(rebuildHelp(unavailable: nil, releasesPage: page) == nil, "a complete copy: Rebuild shaders rebuilds, no sheet")
    let missing = rebuildHelp(unavailable: "shader lister not built into this app", releasesPage: page)
    check(missing != nil, "a helper missing: the sheet instead of the rebuild")
    check(missing?.intro?.contains("shader lister not built into this app") == true, "the sheet names what is missing")
    check(missing?.linkURL == page && missing?.linkTitle != nil, "its one link is the Releases page")
    check(missing.map { !$0.body.contains("README") } == true, "no pointer to the README in the sheet")
    check(missing?.body.hasPrefix("Missing: shader lister") == true && missing?.body.contains("\n1. Download the zip") == true
          && missing?.body.contains("\n3. Or build it") == true, "the intro, then numbered steps")

    check(fullSetHelp(busy: false, gameRunning: false, quality: 0) == nil, "Dota closed, nothing running: Build the full set starts, no sheet")
    let game = fullSetHelp(busy: false, gameRunning: true, quality: 0)
    check(game?.title == "Quit Dota 2 first" && game?.steps.first == "Quit Dota 2.", "Dota running: quit it first")
    check(game?.steps.last?.contains(tierEstimate(quality: 0).rest) == true, "the last step gives the length at the level")
    check(fullSetHelp(busy: false, gameRunning: true, quality: 1)?.steps.last?.contains(tierEstimate(quality: 1).rest) == true,
          "the length follows the shader quality")
    let busy = fullSetHelp(busy: true, gameRunning: false, quality: 0)
    check(busy?.title == "Other work is running" && busy?.steps.count == 2, "other work running: wait for it, then press again")
    check(fullSetHelp(busy: true, gameRunning: true, quality: 0)?.steps.count == 3, "both: quit Dota, wait, press again")
    check(HelpText(title: "t", steps: ["only"]).body == "only", "one step is not numbered")
}

// MARK: - Overall progress, time left, the start-over confirmation (Incremental.swift, Help.swift)

section("step weights: the measured lengths and the estimate texts from them") {
    let first0 = RebuildPlan(kind: .firstTier, quality: 0), first1 = RebuildPlan(kind: .firstTier, quality: 1)
    check(first0.total == 32 + 84 + 148 + 459 + 3, "level 0 first tier: export, derivation, replay, 189 passes, install (726 s, 12.1 min measured)")
    check(first1.total == 1920, "level 1 first tier: 32.0 min measured")
    check(RebuildPlan(kind: .tierThenRest, quality: 0).total == first0.total + 690 + 1551 + 8, "level 0: the rest after the tier, 37.5 min measured")
    check(RebuildPlan(kind: .tierThenRest, quality: 1).total == 1920 + 6294, "level 1: the rest after the tier, 104.9 min measured")
    check(RebuildPlan(kind: .rest, quality: 0).steps == [.export, .derive, .restReplay, .restSpreads, .restInstall], "the rest alone derives again, then its three steps")
    check(RebuildPlan(kind: .oneStep, quality: 0).total == 32 + 84 + 872 + 1630 + 6, "one step at level 0: the app rebuild of the spread-schedule entry")
    check(RebuildPlan(kind: .tierThenRest, quality: 0).steps.count == 8 && RebuildPlan(kind: .firstTier, quality: 0).steps.count == 5, "plans' steps")
    check(first0.before(.replay) == 116 && first0.before(.export) == 0 && first0.before(.restReplay) == 0, "weight before a step (a step not in the plan: 0)")
    check(rebuildEstimate(quality: 0) == "about 12 minutes" && rebuildEstimate(quality: 1) == "about half an hour", "first tier estimates unchanged")
    check(rebuildEstimate(quality: 0, mode: .oneStep) == "about 45 minutes" && rebuildEstimate(quality: 1, mode: .oneStep) == "about 2 hours", "one step")
    check(tierEstimate(quality: 0) == ("about 12 minutes", "about 40 minutes") && tierEstimate(quality: 1) == ("about half an hour", "about 1 h 45 min"),
          "the tier and the rest, both levels")
    check(fullSetNote().contains("about 40 minutes more") && fullSetNote().contains("about 1 h 45 min at shader quality 1"), "the full-set note's lengths")
    check(rebuildWayText(mode: .oneStep).contains("about 45 minutes, about 2 hours at shader quality 1"), "the way's text from the same weights")
    check(aboutDuration(60) == "about a minute" && aboutDuration(24 * 60) == "about 24 minutes" && aboutDuration(30 * 60) == "about half an hour"
          && aboutDuration(42 * 60) == "about 40 minutes" && aboutDuration(60 * 60) == "about an hour" && aboutDuration(100 * 60) == "about 1 h 45 min",
          "rough lengths")
    check(dueEstimateText(first0) == "A rebuild takes about 12 minutes on an M4 Pro (longer on Intel), with Dota closed.", "the estimate before a rebuild")
    check(dueEstimateText(RebuildPlan(kind: .rest, quality: 1)).hasPrefix("Building the rest takes about 1 h 45 min"), "the estimate before the rest")
    check(dueEstimateText(RebuildPlan(kind: .tierThenRest, quality: 1)) == "A rebuild takes about 2 h 15 min on an M4 Pro (longer on Intel), the first part after about half an hour.",
          "the estimate before two steps")
}

section("overall fraction: kept and finished steps count as done; the running step by its own measure") {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let plan = RebuildPlan(kind: .firstTier, quality: 0)
    var t = RebuildTracker()
    check(t.fraction(at: t0) == nil && t.shownFraction(at: t0) == nil, "nothing before the first step")
    t.begin(RebuildStepStart(plan: plan, step: .export), at: t0)
    check(t.fraction(at: t0) == 0, "the export at its start: 0")
    check(abs(t.ownFraction(at: t0.addingTimeInterval(16)) - 0.5) < 1e-9, "the export by elapsed / weight")
    check(t.ownFraction(at: t0.addingTimeInterval(300)) == 0.9, "capped at 0.9 until it ends")
    // resumed: the derivation and the replay were kept, the passes go on after 63 of 189
    t.begin(RebuildStepStart(plan: plan, step: .spreads, kept: [.derive, .replay], passesKept: 63, passes: 189), at: t0.addingTimeInterval(2))
    let atPasses = t.fraction(at: t0.addingTimeInterval(2))!
    check(abs(atPasses - (264 + 459.0 / 3) / 726) < 1e-9, "kept steps are done; the passes start at those kept")
    t.measured(0.2)
    check(t.fraction(at: t0.addingTimeInterval(3))! == atPasses, "a first measure below the kept passes does not move the bar back")
    t.measured(0.5)
    check(abs(t.fraction(at: t0.addingTimeInterval(4))! - (264 + 459 * 0.5) / 726) < 1e-9, "the counter over all passes")
    t.begin(RebuildStepStart(plan: plan, step: .install), at: t0.addingTimeInterval(200))
    check(abs(t.fraction(at: t0.addingTimeInterval(200))! - 723.0 / 726) < 1e-9, "the install counts 0 of its own")
    var r = RebuildTracker()
    r.begin(RebuildStepStart(plan: plan, step: .replay, kept: [.derive]), at: t0)
    r.measured(0.25)
    check(abs(r.fraction(at: t0)! - (116 + 37) / 726.0) < 1e-9, "a replay by compiled / total")
    r.measured(2)
    check(r.ownFraction(at: t0) == 1, "a count above the total stays at 1")
    var one = RebuildTracker()
    one.begin(RebuildStepStart(plan: RebuildPlan(kind: .tierThenRest, quality: 1), step: .restReplay, kept: [.derive, .replay, .spreads, .install]), at: t0)
    check(abs(one.fraction(at: t0)! - 1920.0 / 8214) < 1e-9, "the rest after an installed first tier")
}

section("put-backs, the update check and the delta: plans, weights, fractions") {
    let t0 = Date(timeIntervalSince1970: 1_500_000)
    check(RebuildPlan(kind: .putBack, quality: 0).steps == [.export, .putBack] && RebuildPlan(kind: .putBack, quality: 0).total == 10, "put-back to level 0: 10 s")
    check(RebuildPlan(kind: .putBack, quality: 1).total == 21, "put-back to level 1: 21 s measured")
    check(RebuildPlan(kind: .blob, quality: 0).steps == [.putBack] && RebuildPlan(kind: .blob, quality: 1).total == 5, "the kept cache file alone")
    check(RebuildPlan(kind: .updateCheck, quality: 0).steps == [.export, .checkDerive] && RebuildPlan(kind: .updateCheck, quality: 0).total == 32 + 39,
          "the update check: the export and the list (38.8 s measured)")
    check(RebuildPlan(kind: .updateCheck, quality: 1).total == 6 + 87, "the update check at level 1: the list an estimate")
    let delta = RebuildPlan(kind: .delta, quality: 0)
    check(delta.steps == [.export, .checkDerive, .derive, .deltaReplay, .deltaSpreads, .install] && delta.total == 32 + 39 + 84 + 14 + 203 + 3,
          "the delta: the check, the database, 217 s of replay and passes (--delta-run, test V1), the install")
    for kind in [RebuildPlanKind.putBack, .blob, .updateCheck] {
        var p = RebuildTracker()
        let plan = RebuildPlan(kind: kind, quality: 0)
        p.begin(RebuildStepStart(plan: plan, step: plan.steps.last!), at: t0)
        let early = p.shownFraction(at: t0.addingTimeInterval(1))!, late = p.shownFraction(at: t0.addingTimeInterval(600))!
        check(early > plan.before(plan.steps.last!) / plan.total - 1e-9 && late > early && late < 1, "\(kind): the last step moves by time, below 100 %")
    }
    var d = RebuildTracker()
    d.begin(RebuildStepStart(plan: delta, step: .deltaSpreads, kept: [.derive, .deltaReplay], passesKept: 7, passes: 35), at: t0)
    check(abs(d.fraction(at: t0)! - (169 + 203 * 0.2) / 375) < 1e-9, "a resumed delta: its kept steps count, its passes start at those kept")
    check(resumeNotice(RebuildStepStart(plan: delta, step: .deltaReplay, kept: [.derive]))
          == "Going on: the game files and the pipeline list are kept; compiling starts over.", "a resumed delta's note")
}

section("the shown fraction never goes down: plan changes, a start from kept steps, kept steps that did not count") {
    let t0 = Date(timeIntervalSince1970: 1_600_000)
    var m = MonotonicFraction()
    check(m.update(0.3) == 0.3, "the raw fraction while nothing changed")
    m.rebase(0.1) // a new plan starts lower: the rest of it maps onto 0.3...1
    check(m.update(0.1) == 0.3 && abs(m.update(0.55) - 0.65) < 1e-9 && m.update(1) == 1, "rebased: from the floor to 1")
    var up = MonotonicFraction(0.2)
    up.rebase(0.5)
    check(up.update(0.5) == 0.5 && up.update(0.4) == 0.5, "a plan that starts higher: the raw fraction, never back")
    // a first tier that turns out to be one step after the derivation, checked every 5 s through the whole run
    func run(_ steps: [(RebuildPlan, RebuildStep, Double)], start: Double = 0, passesKept: Int = 0, passes: Int = 0) -> (values: [Double], last: Double) {
        var t = RebuildTracker(startingAt: start), values: [Double] = [], now = t0
        for (plan, step, seconds) in steps {
            t.begin(RebuildStepStart(plan: plan, step: step, kept: [], passesKept: step.isPasses ? passesKept : 0, passes: step.isPasses ? passes : 0), at: now)
            var elapsed = 0.0
            while elapsed <= seconds {
                if step.compiles { t.measured(elapsed / seconds) } // spread passes: below those kept at first
                values.append(t.shownFraction(at: now.addingTimeInterval(elapsed))!)
                elapsed += 5
            }
            now = now.addingTimeInterval(seconds)
        }
        var final = t.shown
        return (values, final.update(1))
    }
    func rising(_ v: [Double]) -> Bool { zip(v, v.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 } }
    let tier = RebuildPlan(kind: .firstTier, quality: 0), one = RebuildPlan(kind: .oneStep, quality: 0)
    let a = run([(tier, .export, 30), (tier, .derive, 200), (one, .replay, 900), (one, .spreads, 1600), (one, .install, 10)])
    check(rising(a.values) && a.last == 1, "first tier, then one step at the replay: never down, 1 at the end")
    let restPlan = RebuildPlan(kind: .rest, quality: 0), both = RebuildPlan(kind: .tierThenRest, quality: 0)
    let b = run([(restPlan, .export, 30), (restPlan, .derive, 90), (both, .replay, 150), (both, .spreads, 460), (both, .install, 5),
                 (both, .restReplay, 700), (both, .restSpreads, 1500), (both, .restInstall, 8)])
    check(rising(b.values) && b.last == 1, "a rest alone that turns out to need the first tier: never down")
    let check1 = RebuildPlan(kind: .updateCheck, quality: 0)
    let c = run([(check1, .export, 20), (check1, .checkDerive, 40), (tier, .export, 5), (tier, .derive, 90), (tier, .replay, 150), (tier, .spreads, 460)])
    check(rising(c.values) && c.last == 1, "an update check that becomes a rebuild: never down")
    let putBack = RebuildPlan(kind: .putBack, quality: 1)
    let e = run([(putBack, .export, 5), (tier, .export, 5), (tier, .derive, 90), (tier, .replay, 150)])
    check(rising(e.values) && e.last == 1, "a put-back whose export changed: a rebuild, never down")
    // the idle line said 53 %: the run starts there, and goes on from there when the kept steps count ...
    let kept = run([(tier, .export, 3), (tier, .spreads, 300), (tier, .install, 3)], start: 0.53, passesKept: 57, passes: 189)
    check(kept.values.first == 0.53 && abs(kept.values[1] - (264 + 459 * 57 / 189.0) / 726) < 1e-9 && rising(kept.values) && kept.last == 1,
          "a start from kept steps: the percent the idle line said during the export, then the kept steps' own fraction")
    // ... and holds and then rises from there when they did not count (the game files changed meanwhile)
    let lost = run([(tier, .export, 30), (tier, .derive, 90), (tier, .replay, 150), (tier, .spreads, 460)], start: 0.53)
    check(rising(lost.values) && lost.values.last! > 0.9 && lost.last == 1, "kept steps that did not count: never down, still to 1")
    check(percentText(0) == "0%" && percentText(0.429) == "42%" && percentText(0.29) == "29%" && percentText(0.999) == "99%" && percentText(1) == "99%",
          "whole percents, rounded down, 100 % never shown while work runs")
    check(progressLineText(0.42, note: nil) == "42%" && progressLineText(0.58, note: "Going on after pass 57 of 189.") == "58% · Going on after pass 57 of 189.",
          "the percent first on its line")
}

section("the plan's shape before the derivation") {
    check(knownPlanKind(.firstTier, resumed: [], wantRest: false) == .firstTier, "the first tier")
    check(knownPlanKind(.firstTier, resumed: ["set", "invoker"], wantRest: false) == .oneStep, "a kept one-step replay: one step")
    check(knownPlanKind(.tierThenRest, resumed: ["set", "tier-replay", "tier-spreads", "tier-installed"], wantRest: true) == .rest,
          "a kept installed first tier with the rest wanted: the rest alone")
    check(knownPlanKind(.rest, resumed: [], wantRest: true) == .rest && knownPlanKind(.firstTier, resumed: [], wantRest: true) == .tierThenRest,
          "the rest wanted")
    check(knownPlanKind(.oneStep, resumed: ["tier-installed"], wantRest: true) == .oneStep, "one step stays one step")
    check(knownPlanKind(.delta, resumed: ["invoker"], wantRest: false) == .delta && knownPlanKind(.putBack, resumed: [], wantRest: false) == .putBack,
          "other kinds as they are")
}

section("kept steps from the resume folder; the note when a rebuild goes on") {
    let tier = RebuildPlan(kind: .firstTier, quality: 0), one = RebuildPlan(kind: .oneStep, quality: 0), both = RebuildPlan(kind: .tierThenRest, quality: 0)
    check(keptSteps(tier, before: .spreads, resumed: ["metal-staged", "set", "tier-replay", "tier-spreads"]) == [.derive, .replay], "tier: set and replay")
    check(keptSteps(tier, before: .replay, resumed: []) == [], "nothing kept: a new run")
    check(keptSteps(one, before: .spreads, resumed: ["set", "invoker"]) == [.derive, .replay], "one step: the invoker replay")
    check(keptSteps(one, before: .spreads, resumed: ["set", "tier-replay"]) == [.derive], "a tier replay is not the one-step replay")
    check(keptSteps(both, before: .restReplay, resumed: ["set", "tier-replay", "tier-spreads", "tier-installed", "tier-metal"])
          == [.derive, .replay, .spreads, .install], "the rest after an installed tier")
    check(keptSteps(RebuildPlan(kind: .delta, quality: 0), before: .deltaSpreads, resumed: ["set", "delta-replay"]) == [.derive, .deltaReplay], "a delta's")
    check(resumeNotice(RebuildStepStart(plan: tier, step: .spreads, kept: [.derive, .replay], passesKept: 57, passes: 189)) == "Going on after pass 57 of 189.",
          "passes kept")
    check(resumeNotice(RebuildStepStart(plan: tier, step: .replay, kept: [.derive]))
          == "Going on: the game files and the pipeline list are kept; compiling starts over.", "the replay starts over")
    check(resumeNotice(RebuildStepStart(plan: tier, step: .spreads, kept: [.derive, .replay], passesKept: 0, passes: 189))
          == "Going on: the game files, the pipeline list and the compiled first part are kept.", "passes not begun")
    check(resumeNotice(RebuildStepStart(plan: both, step: .restReplay, kept: [.derive, .replay, .spreads, .install]))
          == "Going on with the rest: the pipeline list is kept; compiling starts over.", "the rest after a first tier installed in an earlier run")
    let restOnly = RebuildPlan(kind: .rest, quality: 0)
    check(resumeNotice(RebuildStepStart(plan: restOnly, step: .restReplay, kept: [.derive]))
          == "Going on with the rest: the pipeline list is kept; compiling starts over.", "the rest alone")
    check(resumeNotice(RebuildStepStart(plan: restOnly, step: .restSpreads, kept: [.derive, .restReplay]))
          == "Going on with the rest: the pipeline list and the compiled rest are kept.", "the rest's passes not begun")
    check(resumeNotice(RebuildStepStart(plan: both, step: .restSpreads, kept: [.derive, .restReplay], passesKept: 12, passes: 199))
          == "Going on with the rest after pass 12 of 199.", "the rest's passes")
    check(resumeNotice(RebuildStepStart(plan: tier, step: .derive)) == nil && resumeNotice(RebuildStepStart(plan: tier, step: .replay)) == nil,
          "nothing kept: no note")
}

section("a stopped rebuild read before it runs: steps.txt, where it goes on, the idle line") {
    let text = "stamp v2 env: macos=X set: export=e quality=0 list=- hint: build=6988\nbefore 1000\nmetal 2000\nmetal-staged\nset 1333961\ntier-replay\ntier-spreads 57\n"
    let kept = KeptSteps.parse(text)
    check(kept?.stamp == "v2 env: macos=X set: export=e quality=0 list=- hint: build=6988" && kept?.metal == 2000 && kept?.hasBefore == true,
          "the stamp, the Metal size and the before line")
    check(kept?.steps == ["metal-staged": 0, "set": 1_333_961, "tier-replay": 0, "tier-spreads": 57], "the kept steps with their numbers")
    check(KeptSteps.parse(nil) == nil && KeptSteps.parse("") == nil && KeptSteps.parse("set 5\n") == nil, "no file, empty, no stamp line")
    let stamp = kept!.stamp, tier = RebuildPlan(kind: .firstTier, quality: 0)
    let at = resumePoint(kept, stamp: stamp, metalNow: 2000, plan: tier, checks: ResumeChecks())
    // 189 passes at the reference build, 208 assumed: (264 + 459 × 57 / 208) / 726
    check(at?.step == .spreads && at?.kept == [.derive, .replay] && at?.passesKept == 57 && abs(at!.fraction - (264 + 459 * 57 / 208.0) / 726) < 1e-9,
          "the passes go on after those kept; the passes' total assumed 10 % above the reference build's")
    check(stoppedText(at!) == "Stopped at 53%; going on after pass 57.", "the idle line for kept passes")
    check(at!.fraction <= (264 + 459 * 57 / 189.0) / 726, "at or below what the run shows with the reference build's count")
    check(resumePoint(kept, stamp: stamp + "x", metalNow: 2000, plan: tier, checks: ResumeChecks()) == nil, "another stamp: nothing promised")
    check(resumePoint(kept, stamp: stamp, metalNow: 1999, plan: tier, checks: ResumeChecks()) == nil, "Apple's cache shrank: nothing promised")
    check(resumePoint(KeptSteps.parse("stamp s\nmetal 0\nmetal 0\nset 5\n"), stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks()) == nil, "no before line")
    check(resumePoint(KeptSteps.parse("stamp s\nbefore 1\nmetal 0\nmetal-staged\n"), stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks()) == nil,
          "nothing kept but the Metal copy")
    check(resumePoint(kept, stamp: stamp, metalNow: 2000, plan: RebuildPlan(kind: .putBack, quality: 0), checks: ResumeChecks()) == nil, "only for a rebuild")
    let setOnly = KeptSteps.parse("stamp s\nbefore 1\nmetal 0\nmetal-staged\nset 900\n")
    let derived = resumePoint(setOnly, stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks())
    check(derived?.step == .replay && abs(derived!.fraction - 116 / 726.0) < 1e-9, "the list kept: the export and the derivation count")
    check(stoppedText(derived!) == "Stopped at 15%: the game files and the pipeline list are kept; compiling starts over.",
          "the idle line when compiling starts over")
    check(resumePoint(setOnly, stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks(derived: false)) == nil, "the derivation's files gone: derived again")
    let oneKept = KeptSteps.parse("stamp s\nbefore 1\nmetal 0\nset 900\ninvoker\nspreads 3\n")
    check(resumePoint(oneKept, stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks())?.plan.kind == .oneStep, "a kept one-step replay: one step")
    check(resumePoint(oneKept, stamp: "s", metalNow: 0, plan: tier, checks: ResumeChecks(replayCache: false)) == nil, "its cache file gone: starts over")
    let installed = KeptSteps.parse("stamp s\nbefore 1\nmetal 0\nset 900\ntier-replay\ntier-spreads 189\ntier-installed\ntier-metal 5\nrest-replay\nrest-spreads 12\n")
    let rest = resumePoint(installed, stamp: "s", metalNow: 0, plan: RebuildPlan(kind: .tierThenRest, quality: 0), checks: ResumeChecks(wantRest: true))
    check(rest?.plan.kind == .rest && rest?.step == .restSpreads && rest?.passesKept == 12, "an installed first tier kept: the rest alone, after its passes")
    check(stoppedText(rest!) == "Stopped at 37% of the rest; going on after pass 12.", "the idle line for the rest")
    check(resumePoint(installed, stamp: "s", metalNow: 0, plan: RebuildPlan(kind: .firstTier, quality: 0), checks: ResumeChecks(wantRest: false)) == nil,
          "an installed first tier whose rest is not wanted: starts over")
    check(resumePoint(installed, stamp: "s", metalNow: 0, plan: RebuildPlan(kind: .tierThenRest, quality: 0), checks: ResumeChecks(wantRest: true, tierCache: false)) == nil,
          "its cache file gone: starts over")
    let restReplay = resumePoint(KeptSteps.parse("stamp s\nbefore 1\nmetal 0\nset 900\ntier-replay\ntier-spreads 189\ntier-installed\n"), stamp: "s", metalNow: 0,
                                 plan: RebuildPlan(kind: .tierThenRest, quality: 0), checks: ResumeChecks(wantRest: true))
    check(restReplay.map(stoppedText) == "Stopped at 4% of the rest: the pipeline list is kept; compiling starts over.",
          "the rest's replay starts over")
    // the small line is 520 points at 11 points: these fit at about 445 (measured with AppKit); a character count as a guard
    for point in [at!, derived!, rest!, restReplay!] { check(stoppedText(point).count <= 90, "short enough for the small line: \(stoppedText(point))") }
    // the idle line: where a stopped rebuild stands, otherwise how long one takes; empty when none is due or Dota runs
    check(idleLineText(duePlan: tier, resume: at, canRebuild: true, gameRunning: false) == "Stopped at 53%; going on after pass 57.", "stopped")
    check(idleLineText(duePlan: tier, resume: nil, canRebuild: true, gameRunning: false) == "A rebuild takes about 12 minutes on an M4 Pro (longer on Intel), with Dota closed.",
          "due, nothing kept")
    check(idleLineText(duePlan: nil, resume: nil, canRebuild: true, gameRunning: false) == nil, "nothing due: empty")
    check(idleLineText(duePlan: tier, resume: at, canRebuild: true, gameRunning: true) == nil, "Dota runs: empty")
    check(idleLineText(duePlan: tier, resume: at, canRebuild: false, gameRunning: false) == nil, "the game not found or the app incomplete: empty")
}

section("start-over warning: when, and its title") {
    let quit = startOverConfirmation(RunningStep(step: .replay, seconds: 130), action: .quit)
    check(quit == ConfirmText(title: "Quit while compiling?", body: "This step starts over next time.", confirm: "Quit anyway"), "Quit while compiling")
    check(quit?.cancel == "Keep working", "the default button keeps working")
    check(startOverConfirmation(RunningStep(step: .replay, seconds: 130), action: .skip)
          == ConfirmText(title: "Skip while compiling?", body: "This step starts over next time.", confirm: "Skip anyway"), "Skip and play")
    check(startOverConfirmation(nil, action: .quit) == nil, "no work running")
    check(startOverConfirmation(RunningStep(step: .replay, seconds: startOverThreshold - 0.1), action: .quit) == nil, "just under the threshold: no sheet")
    check(startOverConfirmation(RunningStep(step: .replay, seconds: startOverThreshold), action: .quit) != nil, "at the threshold: the sheet")
    for step in [RebuildStep.derive, .checkDerive] {
        check(startOverConfirmation(RunningStep(step: step, seconds: 70), action: .quit)?.title == "Quit while making the pipeline list?", "\(step.rawValue): the list")
    }
    for step in [RebuildStep.restReplay, .deltaReplay] {
        check(startOverConfirmation(RunningStep(step: step, seconds: 70), action: .skip)?.title == "Skip while compiling?", "\(step.rawValue): compiling")
    }
    for step in [RebuildStep.export, .spreads, .install, .restSpreads, .restInstall, .deltaSpreads, .putBack] {
        check(startOverConfirmation(RunningStep(step: step, seconds: 600), action: .quit) == nil, "\(step.rawValue): nothing noticeable lost")
    }
    check(quitWait(bySystem: true) == 20 && quitWait(bySystem: false) == 600, "logout, restart and shutdown are not held up")
}


// MARK: - Removing the shader caches (Help.swift: cleanPlan and its texts)

section("remove the shader caches: what goes, in which order") {
    let full = CleanInputs(stamp: true, liveBlob: true, liveBlobStaging: false, originalBlob: true, metalCache: true,
                           cacheEntries: ["stamp.txt", "rebuild.lock", "blob.sha", "installed.blob", "quality1", "original", "resume"])
    let plan = cleanPlan(full)
    check(plan.first == .removeStamp, "the stamp goes first: a crash after it reads as no caches, never as valid")
    check(plan == [.removeStamp, .putBackOriginalBlob, .removeMetalCache, .removeEntry("blob.sha"), .removeEntry("installed.blob"),
                   .removeEntry("original"), .removeEntry("quality1"), .removeEntry("resume")], "the whole order")
    check(!plan.contains(.removeEntry("rebuild.lock")) && !plan.contains(.removeEntry("stamp.txt")), "the lock stays; the stamp only once, first")
    check(!plan.contains(.removeLiveBlob), "with the game's own file kept: it is put back, not removed")
    let blob = plan.firstIndex(of: .putBackOriginalBlob)!, sha = plan.firstIndex(of: .removeEntry("blob.sha"))!
    check(blob < sha, "blob.sha (the evidence the game's file is the app's) goes only after that file was dealt with")
    check(plan.firstIndex(of: .removeEntry("original"))! > blob, "the kept original goes after it was put back")
    let removeAll = cleanPlan(full, choice: .removeAll)
    check(removeAll == [.removeStamp, .removeLiveBlob, .removeMetalCache, .removeEntry("blob.sha"), .removeEntry("installed.blob"),
                        .removeEntry("original"), .removeEntry("quality1"), .removeEntry("resume")],
          "Remove with the game's own file kept: the app's file removed, none put back, the kept one goes with caches/")
    check(cleanPlan(CleanInputs(originalBlob: true, cacheEntries: ["original"]), choice: .removeAll) == [.removeEntry("original")],
          "Remove, the game's file already missing: nothing put back")

    var noOriginal = full
    noOriginal.originalBlob = false
    noOriginal.cacheEntries.removeAll { $0 == "original" }
    check(cleanPlan(noOriginal).prefix(3) == [.removeStamp, .removeLiveBlob, .removeMetalCache], "no original kept: the app's file is removed")

    // a half-finished removal: the stamp is gone, the rest still there; the second removal finishes it
    var half = noOriginal
    half.stamp = false
    check(cleanPlan(half).first == .removeLiveBlob && cleanPlan(half).contains(.removeMetalCache), "after a crash: blob.sha still marks the file as the app's")
    half.liveBlob = false; half.metalCache = false; half.cacheEntries = ["rebuild.lock", "quality1"]
    check(cleanPlan(half) == [.removeEntry("quality1")], "a crash during the folder's removal: the rest of it")

    // a stock Mac: the game's cache file and Apple's cache are the game's own, nothing of the app's
    let stock = CleanInputs(liveBlob: true, metalCache: true, cacheEntries: [])
    check(cleanPlan(stock).isEmpty, "never installed: the game's own file and Apple's cache stay")
    check(cleanPlan(CleanInputs(liveBlob: true, metalCache: true, cacheEntries: ["rebuild.lock"])).isEmpty, "only the lock: nothing")
    check(cleanPlan(CleanInputs(liveBlob: true, cacheEntries: ["previous"])) == [.removeLiveBlob, .removeEntry("previous")],
          "the kept previous pair is evidence of an install too")
    check(cleanPlan(CleanInputs(liveBlobStaging: true)) == [.removeBlobStaging], "a half-written copy in the game goes in any case")
    check(cleanPlan(CleanInputs(originalBlob: true, cacheEntries: ["original"])) == [.putBackOriginalBlob, .removeEntry("original")],
          "the game's file missing: its own from before is put back")
    check(cleanStepText(.removeEntry("quality1")) == "caches/quality1", "a folder's words")
}

section("remove the shader caches: the row, the refusals, the sheet") {
    check(cleanCacheStatus(gameFound: false, plan: [.removeStamp]) == ("Available once Dota 2 is found.", false), "no game: off")
    check(cleanCacheStatus(gameFound: true, plan: []).1 == false, "nothing to remove: off")
    check(cleanCacheStatus(gameFound: true, plan: [.removeStamp, .removeLiveBlob]) == ("In place: the shader caches the app built.", true), "caches in place")
    check(cleanCacheStatus(gameFound: true, plan: [.removeEntry("resume")]).1, "leftovers: on")

    check(cleanCacheHelp(busy: false, gameRunning: false) == nil, "Dota closed, nothing running: the confirmation comes next")
    let game = cleanCacheHelp(busy: false, gameRunning: true)
    check(game?.title == "Quit Dota 2 first" && game?.steps.first == "Quit Dota 2." && game?.steps.count == 2, "Dota running: quit it first")
    let busy = cleanCacheHelp(busy: true, gameRunning: false)
    check(busy?.title == "Other work is running" && busy?.steps.count == 2, "a rebuild, put-back or update check: wait for it")
    check(cleanCacheHelp(busy: true, gameRunning: true)?.steps.count == 3, "both")
    let other = cleanCacheHelp(busy: false, gameRunning: false, otherCopy: "another copy of the app (process 12) is already rebuilding the shaders")
    check(other?.title == "Another copy of the app is working" && other?.steps.first?.contains("process 12") == true, "another copy holds the lock")
    check(other?.body.contains("README") == false && game?.body.contains("README") == false, "no README pointer")

    let plan = cleanPlan(CleanInputs(stamp: true, liveBlob: true, originalBlob: true, metalCache: true, cacheEntries: ["blob.sha", "quality1"]))
    let ask = cleanCacheConfirmation(plan: plan, bytes: 2_800_000_000, quality: 0, estimate: rebuildEstimate(quality: 0), autoRebuild: true)
    check(ask.title == "Remove the shader caches?" && ask.confirm == "Remove" && ask.cancel == "Keep the caches", "title and buttons; keeping is the default")
    check(ask.alternative == "Restore the game's file" && ask.body.contains("Restore the game's file puts it back; Remove leaves no cache file there"),
          "the game's own file kept: three answers, explained")
    check(ask.body.contains("the shader cache file the app installed in Dota 2") && ask.body.contains("Apple's Metal cache for Dota")
          && ask.body.contains("the copies the app keeps"), "names what is removed")
    check(ask.body.contains("2.8 GB"), "the size")
    check(ask.body.contains("first start takes minutes") && ask.body.contains("fights hitch"), "back to stock: what that means")
    check(ask.body.contains("shader quality 0 takes \(rebuildEstimate(quality: 0))"), "the rebuild's length at the level")
    check(ask.body.contains("starts by itself"), "the automatic rebuild on")
    let q1 = cleanCacheConfirmation(plan: [.removeStamp, .removeLiveBlob], bytes: 0, quality: 1, estimate: rebuildEstimate(quality: 1), autoRebuild: false)
    check(q1.body.contains("shader quality 1 takes \(rebuildEstimate(quality: 1))") && q1.body.contains("Press Rebuild shaders when you want it"),
          "level 1 and the automatic rebuild off")
    check(!q1.body.contains("Restore") && q1.alternative == nil && !q1.body.contains("Up to"), "no original, no size: two answers, neither is named")
    check(!cleanCacheConfirmation(plan: plan, bytes: 999_999, quality: 0, estimate: "x", autoRebuild: true).body.contains("Up to"), "under 1 MB: no number")
    check(byteText(340_000_000) == "340 MB" && byteText(1_234_000_000) == "1.2 GB", "sizes")

    check(cleanCacheNotice(removed: 5, failure: nil, stampGone: true).hasPrefix("Shader caches removed."), "done")
    check(cleanCacheNotice(removed: 0, failure: nil, stampGone: true).hasPrefix("Nothing to remove"), "nothing to do")
    check(cleanCacheNotice(removed: 1, failure: "x", stampGone: true).contains("reads its caches as missing"), "a step failed after the stamp")
    check(cleanCacheNotice(removed: 0, failure: "x", stampGone: false).contains("Nothing was removed"), "the stamp itself could not be removed")
}


// MARK: - The window's buttons, the Dock menu, the automatic start (Help.swift)

section("Dock menu and buttons: which items are on when") {
    let idle = WindowActionInputs(gameFound: true)
    check(dockMenuItems(idle) == [playItem(idle)] && playItem(idle) == ActionItem(action: .play, title: "Play", enabled: true),
          "the Dock menu: Play only, the button's own item")
    check(rebuildItem(idle) == ActionItem(action: .rebuild, title: "Rebuild shaders", enabled: true), "Rebuild shaders")

    var running = idle; running.gameRunning = true
    check(!playItem(running).enabled && !rebuildItem(running).enabled, "Dota running: Play and Rebuild off")

    var busy = idle; busy.busy = true
    check(dockMenuItems(busy) == [ActionItem(action: .play, title: "Skip and play", enabled: true)], "work running: Skip and play in the Dock too")
    check(!rebuildItem(busy).enabled, "work running: Rebuild off")

    var stopping = idle; stopping.stopping = true
    check(dockMenuItems(stopping).filter(\.enabled).isEmpty, "a stop or a removal ending: Play off")

    var launched = idle; launched.launched = true
    check(!playItem(launched).enabled && playItem(launched).title == "Play", "a start on its way: Play off")

    var held = idle; held.heldBack = true
    check(rebuildItem(held).title == "Try again", "a remembered failure: Try again")
    held.busy = true
    check(rebuildItem(held).title == "Rebuild shaders", "while work runs the title is the plain one")

    let noGame = WindowActionInputs()
    check(!playItem(noGame).enabled && !rebuildItem(noGame).enabled, "no game: off")
    var option = noGame; option.viaSteamOption = true
    check(playItem(option).enabled, "launch-option mode: Play on without a found game (Steam passed the command)")
    check(WindowAction.allCases == [.play, .rebuild], "only the two buttons' actions are left")
}

section("automatic start: at once, and when not") {
    func start(setting: Bool = true, preview: Bool = false, gameRunning: Bool = false, stopping: Bool = false, launched: Bool = false,
               canStart: Bool = true, workFailed: Bool = false, optionHeld: Bool = false) -> Bool {
        autoStartNow(setting: setting, preview: preview, gameRunning: gameRunning, stopping: stopping, launched: launched,
                     canStart: canStart, workFailed: workFailed, optionHeld: optionHeld)
    }
    check(start(), "setting on, nothing in the way: the game starts at once")
    check(!start(setting: false), "setting off (the default)")
    check(!start(preview: true), "never in --preview")
    check(!start(gameRunning: true), "not while Dota runs")
    check(!start(stopping: true), "not while a stop or a removal ends")
    check(!start(launched: true), "not twice")
    check(!start(canStart: false), "not without the game")
    check(!start(workFailed: true), "not after work that failed or was stopped")
    check(!start(optionHeld: true), "Option held as the app opened: not in this run")
    check(!start(setting: false, optionHeld: true), "Option with the setting off: still none")
    check(autoStartSkippedNotice(after: nil) == "Automatic start skipped this time (Option held); press Play to start Dota 2.",
          "the line alone")
    check(autoStartSkippedNotice(after: "Shaders rebuilt in 700 s.").hasPrefix("Shaders rebuilt in 700 s. Automatic start skipped"),
          "after the work's result")
    check(autoStartTip.contains("Option"), "the checkbox's tooltip names Option")
    check(launchWaitSeconds >= 60, "the wait for the game to appear leaves Steam time for a dialog")
}

section("building automatically: which due work starts by itself") {
    check(autoBuildKey == "autoRebuild" && !autoBuildDefault, "the earlier checkbox's key, off by default (2026-11-29)")
    let firstBuild = DueWorkInputs(rebuild: true)              // no caches built yet
    let rebuild = DueWorkInputs(rebuild: true)                 // a macOS or MoltenVK update, a changed level
    let rest = DueWorkInputs(rebuild: true)                    // the rest of a first tier is wanted (restDue)
    let update = DueWorkInputs(updateDue: true)                // the update check after a Dota update
    let putBack = DueWorkInputs(putBack: true)                 // the caches kept for this shader quality level
    let blob = DueWorkInputs(restoreBlob: true, rebuild: true)  // the kept cache file (readState also sets a reason)
    for (name, due) in [("first build", firstBuild), ("rebuild", rebuild), ("rest wanted", rest), ("update check", update)] {
        check(!dueWorkStartsNow(due, autoBuild: false, requested: false), "\(name), setting off: not by itself")
        check(dueWorkStartsNow(due, autoBuild: true, requested: false), "\(name), setting on: by itself, as before")
        check(dueWorkStartsNow(due, autoBuild: false, requested: true), "\(name), setting off: Rebuild shaders starts it")
        check(rebuildRequest(due) == .dueWork, "\(name): Rebuild shaders runs the due work, not one from scratch")
    }
    for (name, due) in [("put-back of a kept level", putBack), ("put-back of the kept cache file", blob)] {
        check(dueWorkStartsNow(due, autoBuild: false, requested: false), "\(name): seconds, always, also with the setting off")
        check(dueWorkStartsNow(due, autoBuild: true, requested: false), "\(name): with the setting on")
    }
    check(!dueWorkStartsNow(DueWorkInputs(), autoBuild: true, requested: true), "nothing due: nothing runs")
    check(rebuildRequest(DueWorkInputs()) == .fromScratch, "nothing due: Rebuild shaders rebuilds from scratch")
    var held = rebuild; held.heldBack = true
    check(!dueWorkStartsNow(held, autoBuild: true, requested: false), "a remembered failure holds it back, setting on")
    check(dueWorkStartsNow(held, autoBuild: false, requested: true), "Try again runs it, setting off")
    check(rebuildRequest(DueWorkInputs(heldBack: true)) == .dueWork, "held back: Try again")
    var broken = rebuild; broken.unavailable = true
    check(!dueWorkStartsNow(broken, autoBuild: true, requested: true), "a copy that cannot build: no rebuild")
    var brokenPutBack = putBack; brokenPutBack.unavailable = true
    check(!dueWorkStartsNow(brokenPutBack, autoBuild: true, requested: false), "a level put-back needs the export: not in such a copy")
    var brokenBlob = blob; brokenBlob.unavailable = true
    check(dueWorkStartsNow(brokenBlob, autoBuild: false, requested: false), "the cache file's put-back needs nothing built")
    check(autoBuildTip.contains("Rebuild shaders") && autoBuildTip.contains("Off:"), "the tooltip says what off means and names the button")

    // the KosmicKrisp cache as due work (owner, 2026-12-02: Rebuild shaders builds it while the option is on)
    let kk = DueWorkInputs(kosmicKrisp: true)
    check(!dueWorkStartsNow(kk, autoBuild: false, requested: false) && dueWorkStartsNow(kk, autoBuild: true, requested: false)
          && dueWorkStartsNow(kk, autoBuild: false, requested: true), "KosmicKrisp due: by itself only with the setting on, always on a click")
    check(rebuildRequest(kk) == .dueWork, "KosmicKrisp due: Rebuild shaders builds that, not the MoltenVK caches from scratch")
    var kkHeld = kk; kkHeld.kosmicKrispHeldBack = true
    check(!dueWorkStartsNow(kkHeld, autoBuild: true, requested: false) && dueWorkStartsNow(kkHeld, autoBuild: false, requested: true),
          "its own failure holds it back until a click")
    var kkBroken = kk; kkBroken.unavailable = true
    check(!dueWorkStartsNow(kkBroken, autoBuild: true, requested: true), "a copy that cannot build: no KosmicKrisp build either")
    func follows(on: Bool = true, due: Bool = true, heldBack: Bool = false, ready: Bool = true, failure: String? = nil, scratch: Bool = false,
                 auto: Bool = false, requested: Bool = true) -> Bool {
        kosmicKrispBuildFollows(on: on, due: due, heldBack: heldBack, mainReady: ready, workFailure: failure, fromScratch: scratch,
                                autoBuild: auto, requested: requested)
    }
    check(follows() && follows(failure: nothingDue), "after the work (or nothing to do), on and due: built")
    check(!follows(on: false) && !follows(on: false, scratch: true), "option off: never")
    check(!follows(failure: "stopped") && !follows(failure: "the replay failed") && !follows(failure: gameStartedDuringWork),
          "after a failed or stopped work: not")
    check(!follows(ready: false), "the MoltenVK caches not ready: not (it is made from them)")
    check(!follows(due: false) && follows(due: false, scratch: true), "built: only a rebuild from scratch rebuilds it")
    check(!follows(requested: false) && follows(auto: true, requested: false) && !follows(heldBack: true, auto: true, requested: false)
          && follows(heldBack: true), "without a click: the setting on and no failure of its own; a click always")
    check(kosmicKrispDueLine((false, false), cache: .notBuilt, pipelines: 1) == nil, "not due: no line")
    check(kosmicKrispDueLine((true, false), cache: .notBuilt, pipelines: 349_971) == "The KosmicKrisp cache is not built. Rebuild shaders builds it, about 7 min.",
          "due: what Rebuild shaders does")
    check(kosmicKrispDueLine((true, true), cache: .stale("macOS was updated"), pipelines: 349_971)?.hasPrefix("The KosmicKrisp cache is out of date (macOS was updated). Its last build failed.") == true,
          "out of date after a failure: says both")
}

section("notification when work ends: when and its text") {
    let rebuilt = WorkEnd(failure: nil, ran: .rebuild, seconds: 700)
    check(workEndNotification(rebuilt, windowInFront: false) == "Shader caches are ready.", "a rebuild done, window hidden")
    check(workEndNotification(rebuilt, windowInFront: true) == nil, "none while the window is in front")
    check(workEndNotification(rebuilt, windowInFront: false, gameStarting: true) == "Shader caches are ready. Dota 2 is starting.",
          "the automatic start follows")
    var short = rebuilt; short.seconds = notifyThreshold - 1
    check(workEndNotification(short, windowInFront: false) == nil, "none for work under the threshold")
    short.seconds = notifyThreshold
    check(workEndNotification(short, windowInFront: false) != nil, "at the threshold: one")
    var rest = rebuilt; rest.rest = true
    check(workEndNotification(rest, windowInFront: false) == "The full set of shader caches is ready.", "Build the full set done")
    var putBack = rebuilt; putBack.ran = .putBack; putBack.seconds = 20
    check(workEndNotification(putBack, windowInFront: false) == "Shader caches are put back and ready.", "a put-back done")
    putBack.ran = .blob
    check(workEndNotification(putBack, windowInFront: false) == "Shader caches are put back and ready.", "the cache file put back")
    var update = rebuilt; update.ran = .update
    check(workEndNotification(update, windowInFront: false) == "Shader caches are checked for the Dota update and ready.", "an update check done")
    var failed = rebuilt; failed.failure = "3 shader libraries failed to compile; caches left as they were"
    check(workEndNotification(failed, windowInFront: false) == "The rebuild failed: 3 shader libraries failed to compile; caches left as they were.",
          "stopped by failed shader libraries: a failure")
    check(workEndNotification(failed, windowInFront: false, gameStarting: true)?.hasSuffix("starting.") == false, "a failure never says the game starts")
    failed.rest = true
    check(workEndNotification(failed, windowInFront: false)?.hasPrefix("Building the full set failed: ") == true, "the full set failed")
    failed.rest = false; failed.ran = .update
    check(workEndNotification(failed, windowInFront: false)?.hasPrefix("The update check failed: ") == true, "the update check failed")
    failed.ran = .putBack
    check(workEndNotification(failed, windowInFront: false)?.hasPrefix("The put-back failed: ") == true, "a put-back failed")
    var long = rebuilt; long.failure = String(repeating: "x", count: 300)
    check((workEndNotification(long, windowInFront: false)?.count ?? 0) <= 150, "a long reason is cut: one line")
    var stopped = rebuilt; stopped.failure = "stopped"; stopped.interruption = true
    check(workEndNotification(stopped, windowInFront: false) == nil, "none after Skip, Quit or the game starting")
    let nothing = WorkEnd(failure: nothingDue, ran: nil, seconds: 30, interruption: true)
    check(workEndNotification(nothing, windowInFront: false) == nil, "none when nothing ran")
    var noRan = rebuilt; noRan.ran = nil; noRan.failure = "another copy of the app is working"
    check(workEndNotification(noRan, windowInFront: false) == nil, "none when nothing ran, even without the interruption flag")

    check(!askNotifyPermissionNow(workSeconds: 0, asked: false, windowMode: true), "never at launch: not before the work has run a while")
    check(askNotifyPermissionNow(workSeconds: notifyThreshold, asked: false, windowMode: true), "when the first long work has run the threshold")
    check(!askNotifyPermissionNow(workSeconds: 600, asked: true, windowMode: true), "once per run")
    check(!askNotifyPermissionNow(workSeconds: 600, asked: false, windowMode: false), "never in the preview or without the window")
    check(notifyThreshold == startOverThreshold, "the same 15 s as the start-over warning")
}

section("first-start watcher: percent, no estimate") {
    let starting = firstStartLines(nil)
    check(starting.small.isEmpty, "no growth yet: no number")
    let half = firstStartLines(0.5)
    check(half.small == "50%", "the growth as a whole percent")
    check(firstStartLines(0.999).small == "99%", "never 100% while it runs")
    for text in [starting.text, starting.small, half.text, half.small] {
        check(!text.contains("about") && !text.contains("left") && !text.contains("min"), "no time estimate: \(text)")
    }
    var shown = MonotonicFraction()
    let values = [0.1, 0.3, 0.2, 0.6].map { shown.update($0) }
    check(values == [0.1, 0.3, 0.3, 0.6], "the shown fraction never goes down (a cache that shrinks meanwhile)")
}

section("write failures: transient only when the disk is nearly full") {
    let write = "writing the database failed"
    check(rebuildDiskNeed(quality: 0) == 2_000_000_000 && rebuildDiskNeed(quality: 1) == 8_000_000_000, "about 2 GB at level 0, 8 GB at level 1")
    check(writeFailureText(write, freeBytes: 100_000_000_000, quality: 0) == write && failureKind(write) == .deterministic, "free space: deterministic")
    check(writeFailureText(write, freeBytes: nil, quality: 0) == write, "free space unknown: as it is")
    check(writeFailureText(write, freeBytes: rebuildDiskNeed(quality: 0), quality: 0) == write, "exactly the need: enough")
    let full = writeFailureText(write, freeBytes: 1_900_000_000, quality: 0)
    check(full.hasPrefix(write) && full.contains("disk is nearly full") && full.contains("1.9 GB free"), "below the need: says so")
    check(failureKind(full) == .transient, "a nearly full disk: transient")
    check(failureKind(writeFailureText(write, freeBytes: 5_000_000_000, quality: 1)) == .transient &&
          failureKind(writeFailureText(write, freeBytes: 5_000_000_000, quality: 0)) == .deterministic, "level 1 needs more")
    check(failureKind(shaderCodeUnreadable) == .deterministic, "unreadable shader files repeat: deterministic")
    check(failureKind(writeFailureText(shaderCodeUnreadable, freeBytes: 0, quality: 0)) == .transient, "unreadable because the disk is full: transient")
    check(shaderCodeUnreadable.contains("could not be read (exit 3)"), "the message says what happened")
    check(failureKind("extracting the shader code failed (exit 1)") == .transient, "other extraction failures: as before")
    check(failureKind("3 shader libraries failed to compile; caches left as they were") == .deterministic &&
          failureKind("deriving the pipelines failed") == .deterministic && failureKind("replay failed (exit 1)") == .transient, "the other kinds")
}

section("a rest that fails deterministically leaves a finished first tier") {
    let wanted = TierState(stage: .tier, table: "t", list: "l", tier: 5, full: 10, date: "d", restWanted: true)
    let finished = tierStateAfterFailedRest(wanted, failure: "3 shader libraries failed to compile; caches left as they were")
    check(finished?.restWanted == false && finished?.stage == .tier && finished?.list == "l", "failed shader libraries: the rest is no longer wanted")
    check(finished.map { !restDue($0, stampList: "l") && tierOnlyInstalled($0, stampList: "l") } == true, "a finished first-tier install: nothing due")
    for transient in ["stopped", "replay failed (exit 1)", "spread pass v1 failed (exit 1)", gameStartedDuringWork] {
        check(tierStateAfterFailedRest(wanted, failure: transient) == nil, "still wanted after: \(transient)")
    }
    var other = wanted; other.restWanted = false
    check(tierStateAfterFailedRest(other, failure: "1 shader libraries failed") == nil && tierStateAfterFailedRest(nil, failure: "1 shader libraries failed") == nil,
          "nothing to change")
}

section("Dota started while work runs") {
    check(gameStopsWork(running: true, busy: true, launched: false, stopping: false), "stop at once")
    check(!gameStopsWork(running: false, busy: true, launched: false, stopping: false), "not running")
    check(!gameStopsWork(running: true, busy: false, launched: false, stopping: false), "no work")
    check(!gameStopsWork(running: true, busy: true, launched: true, stopping: false), "the first-start watch is not work to stop")
    check(!gameStopsWork(running: true, busy: true, launched: false, stopping: true), "a stop is ending already")
    let text = dueWorkNotice(failure: gameStartedDuringWork, ran: .rebuild, seconds: 60, interruption: true)
    check(text == "Dota 2 was started: the shader work stopped; finished steps are kept.", "the window's line")
    var end = WorkEnd(failure: gameStartedDuringWork, ran: .rebuild, seconds: 600, interruption: true)
    check(workEndNotification(end, windowInFront: false) == nil, "no notification")
    end.rest = true
    check(workEndNotification(end, windowInFront: false) == nil, "nor for the rest")
    check(gameStartedDuringWork.hasPrefix("Dota 2 was started"), "isInterruption (Update.swift) matches this prefix")
}

section("a refused install resumes at the install") {
    func kept(_ lines: String) -> KeptSteps? { KeptSteps.parse("stamp s\nbefore 0\nmetal 0\n" + lines) }
    let tier = resumePoint(kept("set 5\ntier-replay\ntier-spreads 189\n"), stamp: "s", metalNow: 0,
                           plan: RebuildPlan(kind: .firstTier, quality: 0), checks: ResumeChecks())
    check(tier?.passesKept == 189 && tier?.kept.contains(.replay) == true, "first tier: replay and passes kept")
    let one = resumePoint(kept("set 5\ninvoker\nspreads 199\n"), stamp: "s", metalNow: 0,
                          plan: RebuildPlan(kind: .oneStep, quality: 0), checks: ResumeChecks())
    check(one?.passesKept == 199 && one?.kept.contains(.replay) == true, "one step: replay and passes kept")
    let rest = resumePoint(kept("set 5\ntier-replay\ntier-spreads 189\ntier-installed\nrest-replay\nrest-spreads 199\n"), stamp: "s", metalNow: 0,
                           plan: RebuildPlan(kind: .rest, quality: 0), checks: ResumeChecks(wantRest: true))
    check(rest?.passesKept == 199 && rest?.kept.contains(.restReplay) == true, "the rest: replay and passes kept")
}

section("folder and preview flags") {
    let plain = LaunchFlags.parse(["--info"])
    check(plain.rest == ["--info"] && !plain.any && plain.error == nil && plain.partialFolders == nil, "no flags")
    let all = LaunchFlags.parse(["--data", "d", "--game-dir", "g", "--clean", "--steam-dir", "s", "--metal-cache", "m"])
    check(all.rest == ["--clean"] && all["--data"] == "d" && all["--metal-cache"] == "m" && all.partialFolders == nil, "all four, around the command")
    let some = LaunchFlags.parse(["--clean", "--data", "d", "--game-dir", "g"])
    check(some.partialFolders?.contains("--steam-dir") == true && some.partialFolders?.contains("--metal-cache") == true, "some: names the missing ones")
    for name in LaunchFlags.folderNames {
        check(LaunchFlags.parse([name, "x", "--clean"]).partialFolders != nil, "one folder alone is refused: \(name)")
    }
    check(LaunchFlags.parse(["--info", "--data"]).error != nil && LaunchFlags.parse(["--data", "--info"]).error != nil &&
          LaunchFlags.parse(["--data", "", "--info"]).error != nil, "a flag without its value")
    let derive = LaunchFlags.parse(["--data", "d", "--derive", "out", "--steam-dir", "s"])
    check(derive.rest == ["--derive", "out"] && derive["--steam-dir"] == "s", "a command keeps its arguments")
    let game = LaunchFlags.parse(["--quiet", "/path/dota", "-novid", "--data", "x", "--clean"])
    check(game.rest == ["--quiet", "/path/dota", "-novid", "--data", "x", "--clean"] && !game.any, "the game's command is left whole")
    check(LaunchFlags.parse(["--preview", "--preview-kk", "on"])["--preview-kk"] == "on", "the KosmicKrisp row's preview state")
    check(LaunchFlags.parse(["--preview", "--preview-textlibs", "changed"])["--preview-textlibs"] == "changed", "the text libraries' row's preview state")
    check(LaunchFlags.parse(["--textlibs"]).rest == ["--textlibs"] && LaunchFlags.commands.contains("--textlibs"), "--textlibs is a command")
    let preview = LaunchFlags.parse(["--preview", "--preview-work", "0.4,replay", "--preview-option", "--preview-firststart", "-"])
    check(preview.rest == ["--preview"] && preview["--preview-work"] == "0.4,replay" && preview["--preview-option"] == "1" &&
          preview["--preview-firststart"] == "-" && preview.error == nil, "preview states")
    check(LaunchFlags.parse(["--preview-work", "0.4"]).error?.contains("--preview") == true, "a preview state without --preview")
}


section("KosmicKrisp: the cache's key, the row, the start") {
    let now = ["driver": "d1", "macos": "26B131", "build": "6997", "list": "l1"]
    var stored = now; stored["device"] = "1b0203f0"; stored["bytes"] = "6656506132"
    check(kosmicKrispStampParse(kosmicKrispStampText(stored)) == stored, "stamp text round trip")
    check(kosmicKrispStampText(now) == "build=6997 driver=d1 list=l1 macos=26B131", "stamp text sorted on one line")
    check(kosmicKrispDue(stored: stored, now: now) == nil, "same key: built (device and bytes are not compared)")
    check(kosmicKrispDue(stored: nil, now: now) == "not built yet" && kosmicKrispDue(stored: [:], now: now) == "not built yet", "no stamp: not built")
    var other = stored; other["build"] = "7001"
    check(kosmicKrispDue(stored: other, now: now) == nil, "a Dota update alone does not make it due (the installed list decides)")
    other = stored; other["driver"] = "d2"
    check(kosmicKrispDue(stored: other, now: now)?.contains("driver") == true, "another driver build makes it due")
    other = stored; other["macos"] = "26C5"
    check(kosmicKrispDue(stored: other, now: now) == "macOS was updated", "a macOS update makes it due")
    other = stored; other["list"] = "l2"
    check(kosmicKrispDue(stored: other, now: now) == "the shader caches were built again", "another installed list makes it due")

    // takes effect only through the launch option, with the option on, the helpers and a cache that serves the game
    let ready = KosmicKrispInputs(on: true, viaSteamOption: true, gameFound: true, mainReady: true, cache: .built(bytes: 1), pipelines: 10)
    check(kosmicKrispTakesEffect(ready, helpers: true), "on, launch option, built: KosmicKrisp")
    check(!kosmicKrispTakesEffect(ready, helpers: false), "no helpers: MoltenVK")
    var i = ready; i.on = false
    check(!kosmicKrispTakesEffect(i, helpers: true), "off: MoltenVK")
    i = ready; i.viaSteamOption = false
    check(!kosmicKrispTakesEffect(i, helpers: true), "Play without the launch option: MoltenVK")
    i = ready; i.cache = .stale("Dota 2 was updated")
    check(!kosmicKrispTakesEffect(i, helpers: true), "out of date: MoltenVK")
    i = ready; i.cache = .notBuilt
    check(!kosmicKrispTakesEffect(i, helpers: true), "not built: MoltenVK")
    i = ready; i.mainReady = false
    check(!kosmicKrispTakesEffect(i, helpers: true), "the app's caches not checked for this game build: MoltenVK")

    // Steam's %command%: dota.sh or the binary; anything else is started unchanged
    let root = "/Volumes/Games/Steam/steamapps/common/dota 2 beta/game"
    let viaScript = steamGameCommand([root + "/dota.sh", "-novid", "+fps_max", "240"])
    check(viaScript?.game == root && viaScript?.arguments == ["-novid", "+fps_max", "240"], "dota.sh: the game folder and its arguments")
    let viaBinary = steamGameCommand([root + "/bin/osx64/dota2.app/Contents/MacOS/dota2"])
    check(viaBinary?.game == root && viaBinary?.arguments == [], "the binary: the game folder")
    check(steamGameCommand(["/usr/bin/env", root + "/dota.sh"]) == nil && steamGameCommand([]) == nil, "another shape: nil")

    // the row's status line (no button since 2026-12-02: Rebuild shaders builds the cache)
    var r = KosmicKrispInputs(on: false, viaSteamOption: false, gameFound: false)
    check(kosmicKrispStatus(r) == "Available once Dota 2 is found.", "no game")
    r.gameFound = true; r.pipelines = 349_971
    check(kosmicKrispStatus(r).hasPrefix("Not built yet. Turned on, Rebuild shaders builds its cache") && kosmicKrispStatus(r).contains("290 MB"),
          "off, not built: turned on, Rebuild shaders builds it; the size")
    r.on = true
    check(kosmicKrispStatus(r).contains("Rebuild shaders builds it after the shader caches"), "on, no MoltenVK caches: those first, in the same work")
    r.mainReady = true
    check(kosmicKrispStatus(r).hasPrefix("Not built yet: Rebuild shaders builds it (") && kosmicKrispStatus(r).contains("Until then the game starts on MoltenVK"),
          "on but not built: Rebuild shaders, MoltenVK until then")
    r.cache = .stale("Dota 2 was updated")
    check(kosmicKrispStatus(r).hasPrefix("Out of date (Dota 2 was updated): Rebuild shaders builds it"), "out of date: why, and what builds it")
    r.cache = .built(bytes: 290_121_963); r.on = false
    check(kosmicKrispStatus(r) == "Cache built (290 MB). Off: the game runs on MoltenVK.", "built, off")
    check(kosmicKrispBuildStartsFresh(r.cache) && !kosmicKrispBuildStartsFresh(.notBuilt) && !kosmicKrispBuildStartsFresh(.stale("macOS was updated")),
          "a rebuild of a built cache starts from nothing; out of date or stopped goes on")
    r.on = true
    check(kosmicKrispStatus(r).contains("through Steam's launch option only"), "built, on, opened on its own: the launch option")
    r.viaSteamOption = true
    check(kosmicKrispStatus(r).contains("On: Dota 2 starts on KosmicKrisp"), "built, on, through the launch option")

    // the build's size and texts
    let bytes = kosmicKrispBytes(pipelines: 349_971)
    check(bytes.keep == 349_971 * 829 && bytes.need == bytes.keep + 3_000_000_000, "size: Mesa's cache, plus the database and a margin while it builds")
    // one overall percent: the derivation by time, then the replay
    let phases = kosmicKrispPhaseSeconds(pipelines: 349_971, derive: true)
    check(abs(phases[0] - 75) < 0.01 && abs(phases[1] - 348) < 0.01 && kosmicKrispPhaseSeconds(pipelines: 349_971, derive: false)[0] == 0,
          "phases: about 75 s of derivation (none when it goes on), the replay scaled by the list")
    check(abs(phasedFraction(phases, phase: 0, own: 1) - 75.0 / 423) < 1e-9 && phasedFraction(phases, phase: 1, own: 0) == phasedFraction(phases, phase: 0, own: 1)
          && phasedFraction(phases, phase: 1, own: 1) == 1, "the phases follow on without a jump")
    check(phasedFraction([0, 10], phase: 0, own: 0.5) == 0 && phasedFraction([0, 10], phase: 1, own: 0.5) == 0.5 && phasedFraction([], phase: 3, own: 0.4) == 0.4
          && phasedFraction([5, 5], phase: 9, own: 2) == 1, "a phase of 0 s counts for nothing; out of range is held")
    check(timedOwn(elapsed: 30, expected: 60) == 0.5 && timedOwn(elapsed: 600, expected: 60) == 0.95 && timedOwn(elapsed: 5, expected: 0) == 0,
          "by time: held at 95% while it runs longer")
    check(abs(kosmicKrispReplayOwn(bytes: 145_000_000, baseBytes: 0, keep: 290_000_000, elapsed: 1, expected: 348) - 0.5) < 1e-9,
          "the replay by the cache's growth")
    check(kosmicKrispReplayOwn(bytes: 290_000_000, baseBytes: 290_000_000, keep: 290_000_000, elapsed: 174, expected: 348) == 0.5,
          "a kept full cache grows nothing: by time")
    check(kosmicKrispReplayOwn(bytes: 900_000_000, baseBytes: 0, keep: 290_000_000, elapsed: 1, expected: 348) == 0.99, "never 100% while it runs")
    check(abs(kosmicKrispReplayOwn(bytes: 300_000_000, baseBytes: 290_000_000, keep: 290_000_000, elapsed: 1, expected: 348) - 10.0 / 290) < 1e-9,
          "an out-of-date cache kept after a Dota update does not read as done (2026-12-03)")
    check(abs(kosmicKrispReplayOwn(bytes: 435_000_000, baseBytes: 290_000_000, keep: 290_000_000, elapsed: 1, expected: 348) - 0.5) < 1e-9,
          "an out-of-date cache: the growth against a whole cache")
    check(kosmicKrispReplayCount(own: 0.5, total: 351_929) == 175_964 && kosmicKrispReplayCount(own: 0.99, total: 100) == 99
          && kosmicKrispReplayCount(own: 1, total: 100) == 99 && kosmicKrispReplayCount(own: 0, total: 0) == 0, "the replay's count")
    check(prepareFontsPhaseSeconds.count == 3, "Prepare fonts: three phases")
    check(kosmicKrispMinutes(pipelines: 349_971) == 7 && kosmicKrispMinutes(pipelines: 1) == 2, "minutes scale with the list")
    check(grouped3(1_741_379) == "1,741,379" && grouped3(12) == "12" && grouped3(0) == "0", "grouped counts")
    check(kosmicKrispNotice(failure: nil, seconds: 530, bytes: 6_656_506_132) == "KosmicKrisp cache built in 9 min (6.7 GB).", "done")
    check(kosmicKrispNotice(failure: nil, seconds: 480, bytes: 290_121_963, before: "Shaders rebuilt in 712 s.")
          == "Shaders rebuilt in 712 s; KosmicKrisp cache built in 8 min (290 MB).", "after the shader work: both in one line")
    check(kosmicKrispNotice(failure: "the replay failed (exit 1)", seconds: 1, bytes: 0, before: "Shaders rebuilt in 712 s.")
          == "Shaders rebuilt in 712 s; building the KosmicKrisp cache failed: the replay failed (exit 1).", "a failure after the work reads on")
    check(kosmicKrispNotice(failure: gameStartedDuringWork, seconds: 1, bytes: 0).contains("Dota 2 was started") &&
          kosmicKrispNotice(failure: "stopped", seconds: 1, bytes: 0).contains("kept"), "stopped: what was compiled is kept")
    let guide = launchOptionGuide(executable: "/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher")
    check(guide.copyText == "\"/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher\" %command%", "the guide quotes the path")
    check(guide.title == "Set Steam's launch option once" && guide.steps.count == 2 && guide.okTitle == "Done, it's set" && guide.laterTitle == "Later",
          "the shared guide: short, two steps, Done / Later")

    // the shim's configuration and the driver's manifest
    let conf = kosmicKrispShimConfig(loader: "/a b/l", icd: "/i", cache: "/c", device: "1b0203f0", log: "/l", fallback: "/m")
    check(conf == "loader=/a b/l\nicd=/i\ncache=/c\ndevice=1b0203f0\nlog=/l\nfallback=/m\n", "configuration lines")
    let manifest = kosmicKrispManifest(driver: "/x \"y\"/lib.dylib")
    let parsed = (try? JSONSerialization.jsonObject(with: Data(manifest.utf8))) as? [String: Any]
    check((parsed?["ICD"] as? [String: Any])?["library_path"] as? String == "/x \"y\"/lib.dylib", "the manifest is JSON with the path escaped")
}

section("the window's status rows: Game, Shader Cache (MoltenVK or KosmicKrisp), Metal Cache") {
    check(statusRowLabels == ["Game", "Shader Cache", "Metal Cache"], "row labels")
    var i = StatusInputs()
    check(gameStatusRow(i) == StatusRow(text: "Dota 2 not found", ok: false) && shaderCacheStatusRow(i) == StatusRow(text: "-", ok: nil),
          "no game")
    i.gameFound = true; i.build = "6999"; i.blobBytes = 79_680_963; i.metalPresent = true
    check(gameStatusRow(i) == StatusRow(text: "Dota 2 build 6999", ok: true), "the build is the Game row's value")
    i.unavailable = "the ValveResourceFormat CLI"
    check(gameStatusRow(i) == StatusRow(text: "Dota 2 build 6999; app incomplete: the ValveResourceFormat CLI", ok: false), "incomplete app")
    i.unavailable = nil
    check(shaderCacheStatusRow(i) == StatusRow(text: "valid, 79.7 MB", ok: true), "valid")
    i.tierOnly = true
    check(shaderCacheStatusRow(i).text == "valid, 79.7 MB (the first part; the full set is optional)", "first tier")
    i.rebuildReason = "macOS was updated"
    check(shaderCacheStatusRow(i) == StatusRow(text: "rebuild due: macOS was updated", ok: false), "rebuild due: orange")
    i.rebuildReason = nil; i.updateDue = true
    check(shaderCacheStatusRow(i) == StatusRow(text: "valid, 79.7 MB; an update check is due", ok: true), "update check due")
    i.updateDue = false; i.heldBack = true
    check(shaderCacheStatusRow(i).ok == false && shaderCacheStatusRow(i).text.hasPrefix("last rebuild failed"), "held back")
    i.heldBack = false; i.tierOnly = false
    check(metalStatusRow(i) == StatusRow(text: "present", ok: true), "Metal present")
    // KosmicKrisp on: its cache
    var k = KosmicKrispInputs(on: true, viaSteamOption: false, gameFound: true, mainReady: true, cache: .built(bytes: 290_121_963))
    k.launchOption = .set
    check(shaderCacheStatusRow(i, kosmicKrisp: k) == StatusRow(text: "KosmicKrisp, 290 MB; the next start through Steam uses it", ok: true),
          "KosmicKrisp built, launch option set: green")
    k.launchOption = .unknown
    check(shaderCacheStatusRow(i, kosmicKrisp: k).ok == true, "launch option unknown: not counted against it")
    k.launchOption = .notSet
    check(shaderCacheStatusRow(i, kosmicKrisp: k) == StatusRow(text: "KosmicKrisp, 290 MB; no launch option in Steam, starts on MoltenVK", ok: false),
          "launch option not set: orange, MoltenVK")
    k.viaSteamOption = true
    check(shaderCacheStatusRow(i, kosmicKrisp: k).text.hasSuffix("Dota 2 starts on it from this window"), "started by Steam")
    k.mainReady = false
    check(shaderCacheStatusRow(i, kosmicKrisp: k).ok == false && shaderCacheStatusRow(i, kosmicKrisp: k).text.contains("due first"), "MoltenVK caches due first")
    k.mainReady = true; k.cache = .stale("macOS was updated")
    check(shaderCacheStatusRow(i, kosmicKrisp: k) == StatusRow(text: "KosmicKrisp out of date (macOS was updated); starts on MoltenVK", ok: false), "stale")
    k.cache = .notBuilt
    check(shaderCacheStatusRow(i, kosmicKrisp: k) == StatusRow(text: "KosmicKrisp not built; the game starts on MoltenVK", ok: false), "not built")
    k.on = false
    check(shaderCacheStatusRow(i, kosmicKrisp: k) == StatusRow(text: "valid, 79.7 MB", ok: true), "KosmicKrisp off: MoltenVK's row")
}

section("the experimental rows' status dots") {
    var k = KosmicKrispInputs(on: false, viaSteamOption: false, gameFound: true, mainReady: true, cache: .built(bytes: 1))
    check(kosmicKrispStatusLight(k) == nil, "KosmicKrisp off: grey")
    k.on = true; k.launchOption = .set
    check(kosmicKrispStatusLight(k) == true, "on, built, launch option set: green")
    k.launchOption = .notSet
    check(kosmicKrispStatusLight(k) == false, "on, the launch option not set: orange")
    k.cache = .notBuilt; k.launchOption = .set
    check(kosmicKrispStatusLight(k) == false, "on, not built: orange")
    k.gameFound = false
    check(kosmicKrispStatusLight(k) == nil, "no game: grey")
    var t = TextLibsInputs(on: true, viaSteamOption: false, gameFound: true, match: .matches)
    t.launchOption = .set
    check(textLibsStatusLight(t) == true, "text libraries on, launch option set: green")
    t.launchOption = .otherCommand
    check(textLibsStatusLight(t) == false, "another launch option: orange")
    t.viaSteamOption = true
    check(textLibsStatusLight(t) == true, "started by Steam: green")
    t.match = .differs("libharfbuzz.dylib")
    check(textLibsStatusLight(t) == false, "the game's files changed: orange")
    t.match = nil
    check(textLibsStatusLight(t) == nil, "not checked yet: grey")
    t.match = .matches; t.on = false
    check(textLibsStatusLight(t) == nil, "off: grey")
}

section("Apple's Metal cache per driver: which folder, the swap, a cut swap") {
    check(metalLiveDriver(nil) == .moltenVK && metalLiveDriver("kk\n") == .kosmicKrisp && metalLiveDriver("x") == .moltenVK, "the marker")
    check(metalRestingDriver(kosmicKrispOn: true, present: true, built: true, launchOption: .set) == .kosmicKrisp &&
          metalRestingDriver(kosmicKrispOn: true, present: true, built: true, launchOption: .unknown) == .kosmicKrisp, "on, built, launch option: KosmicKrisp's")
    check(metalRestingDriver(kosmicKrispOn: true, present: false, built: true, launchOption: .set) == .moltenVK &&
          metalRestingDriver(kosmicKrispOn: false, present: true, built: true, launchOption: .set) == .moltenVK, "off or absent: MoltenVK's")
    check(metalRestingDriver(kosmicKrispOn: true, present: true, built: false, launchOption: .set) == .moltenVK,
          "on but not built: a start by Steam runs MoltenVK, so MoltenVK's rests")
    check(metalRestingDriver(kosmicKrispOn: true, present: true, built: true, launchOption: .notSet) == .moltenVK &&
          metalRestingDriver(kosmicKrispOn: true, present: true, built: true, launchOption: .otherCopy) == .moltenVK, "no launch option to this app: MoltenVK's")
    check(metalDriverForWindowStart(kosmicKrispOn: false, present: true, launchOption: .set) == .moltenVK, "off: MoltenVK's before Steam's Play")
    check(metalDriverForWindowStart(kosmicKrispOn: true, present: true, launchOption: .set) == nil &&
          metalDriverForWindowStart(kosmicKrispOn: true, present: true, launchOption: .unknown) == nil, "on with the launch option: that start decides")
    check(metalDriverForWindowStart(kosmicKrispOn: true, present: true, launchOption: .notSet) == .moltenVK &&
          metalDriverForWindowStart(kosmicKrispOn: true, present: true, launchOption: .otherCommand) == .moltenVK, "on, no launch option: MoltenVK's")
    let r = MetalSwapRecord(from: .moltenVK, to: .kosmicKrisp, hadLive: true, hadKept: true)
    check(MetalSwapRecord.parse(r.text) == r && MetalSwapRecord.parse("from=mvk to=mvk live=1 kept=0") == nil && MetalSwapRecord.parse(nil) == nil
          && MetalSwapRecord.parse("from=mvk to=kk live=2 kept=0") == nil, "the record round-trips; nonsense is refused")
    // a new swap, and a swap cut after each step: the remaining steps
    check(metalSwapSteps(r, live: true, keptFrom: false, keptTo: true) == [.liveToKept, .keptToLive, .commit], "new: both moves, then commit")
    check(metalSwapSteps(r, live: false, keptFrom: true, keptTo: true) == [.keptToLive, .commit], "cut after the first move")
    check(metalSwapSteps(r, live: true, keptFrom: true, keptTo: false) == [.commit], "cut after both moves: commit only")
    check(metalSwapSteps(r, live: true, keptFrom: true, keptTo: true) == [.removeLive, .keptToLive, .commit],
          "a live folder made after the first move goes before the kept one comes in")
    let noKept = MetalSwapRecord(from: .moltenVK, to: .kosmicKrisp, hadLive: true, hadKept: false)
    check(metalSwapSteps(noKept, live: true, keptFrom: false, keptTo: false) == [.liveToKept, .commit], "no kept folder of `to`: the live goes aside, macOS makes a new one")
    check(metalSwapSteps(noKept, live: true, keptFrom: true, keptTo: false) == [.commit], "...cut after it: a new live folder is `to`'s")
    let noLive = MetalSwapRecord(from: .kosmicKrisp, to: .moltenVK, hadLive: false, hadKept: true)
    check(metalSwapSteps(noLive, live: false, keptFrom: false, keptTo: true) == [.keptToLive, .commit], "no live folder: only the kept one comes in")
    check(metalSwapSteps(noLive, live: true, keptFrom: false, keptTo: false) == [.commit], "...cut after it: commit")
    check(metalSwapSteps(MetalSwapRecord(from: .kosmicKrisp, to: .moltenVK, hadLive: false, hadKept: false), live: false, keptFrom: false, keptTo: false) == [.commit],
          "neither folder: commit only")
    // the Metal Cache row
    check(metalStatusText(present: true, live: .kosmicKrisp, otherKept: true) == "present, KosmicKrisp's; MoltenVK's kept aside", "KosmicKrisp's live")
    check(metalStatusText(present: false, live: .moltenVK, otherKept: false) == "empty (MoltenVK's)", "empty")
    var i = StatusInputs(gameFound: true, metalPresent: true)
    check(metalStatusRow(i) == StatusRow(text: "present", ok: true), "without KosmicKrisp: as before")
    i.metalLive = .kosmicKrisp; i.liveMetalPresent = false; i.otherMetalKept = true
    check(metalStatusRow(i) == StatusRow(text: "empty (KosmicKrisp's); MoltenVK's kept aside", ok: true), "MoltenVK's kept: green")
}

section("Launch settings: the guide once, the confirmation, the merge, the threads, the texts") {
    // L1: shown by itself once, never when set, never in a window Steam started or the preview
    check(launchOptionGuideAutoShow(shown: false, state: .notSet, viaSteamOption: false, preview: false), "first opening, not set: shown")
    check(launchOptionGuideAutoShow(shown: false, state: .unknown, viaSteamOption: false, preview: false), "unknown: shown")
    check(!launchOptionGuideAutoShow(shown: false, state: .set, viaSteamOption: false, preview: false), "set: not shown")
    check(!launchOptionGuideAutoShow(shown: true, state: .notSet, viaSteamOption: false, preview: false), "once only")
    check(!launchOptionGuideAutoShow(shown: false, state: .notSet, viaSteamOption: true, preview: false) &&
          !launchOptionGuideAutoShow(shown: false, state: .notSet, viaSteamOption: false, preview: true), "not when Steam started it, not in the preview")
    check(!launchOptionGuideOnSwitch(on: true, viaSteamOption: false, state: .set), "turned on with the launch option set: no sheet")
    check(launchOptionGuideOnSwitch(on: true, viaSteamOption: false, state: .notSet) && launchOptionGuideOnSwitch(on: true, viaSteamOption: false, state: .unknown),
          "turned on, not set or unknown: the steps")
    check(!launchOptionGuideOnSwitch(on: false, viaSteamOption: false, state: .notSet) && !launchOptionGuideOnSwitch(on: true, viaSteamOption: true, state: .notSet),
          "turned off, or in a window Steam started: none")
    check(!launchOptionGuideOnSwitch(on: true, viaSteamOption: false, state: launchOptionEffective(.unknown, confirmed: true)),
          "after Done, it's set: not again while Steam's file cannot be read")
    check(launchOptionEffective(.unknown, confirmed: true) == .set && launchOptionEffective(.unknown, confirmed: false) == .unknown,
          "Done, it's set counts while Steam's file cannot be read")
    check(launchOptionEffective(.notSet, confirmed: true) == .notSet && launchOptionEffective(.otherCommand, confirmed: true) == .otherCommand &&
          launchOptionEffective(.otherCopy, confirmed: true) == .otherCopy, "a reading of Steam's file wins over the confirmation")
    check(steamOptionThreads("\"/x/Dota2Launcher\" %command% -novid -threads 6") == 6 && steamOptionThreads("-threads") == nil &&
          steamOptionThreads("-novid") == nil && steamOptionThreads("-threads x") == nil, "-threads in Steam's own options")
    // L2-L4: every setting off by default; the arguments in a fixed order; the HUD in the environment only
    let off = launchSettings(bool: { _ in false }, threads: 0)
    check(off == LaunchSettings() && !off.anyOn && launchSettingsArguments(off).isEmpty && launchSettingsEnvironment(off).isEmpty, "all off by default")
    let all = launchSettings(bool: { _ in true }, threads: 8)
    check(launchSettingsArguments(all) == ["-novid", "-threads", "8", "-console"], "every argument, in order")
    check(!launchSettingsArguments(all).contains("-prewarm_panorama"), "Intel port: -prewarm_panorama is never added")
    check(!launchSettingsArguments(all).contains("-prewarm") && !launchSettingsArguments(all).contains("+map_enable_background_maps"),
          "nothing the game's build does not have (FINDINGS 2026-12-02)")
    check(launchSettingsEnvironment(all) == ["MTL_HUD_ENABLED": "1"] && !launchSettingsArguments(LaunchSettings(metalHUD: true)).contains { $0.contains("MTL") },
          "the Metal HUD: the environment, not an argument")
    check(launchSettings(bool: { _ in false }, threads: -3).threads == 0, "a nonsense thread count is unset")
    check(launchSwitches.map(\.key) == ["launchMetalHUD", "launchNovid", "launchConsole"] &&
          Set(launchSwitches.map(\.key)).count == launchSwitches.count, "the switches' keys, distinct")
    check(launchSwitches.allSatisfy { !$0.description.contains("\n") && $0.description.count <= 90 }, "one-line descriptions")
    // the merge with Steam's own options
    check(mergeLaunchArguments(["-novid", "-console"], all) == ["-novid", "-console", "-threads", "8"],
          "a flag Steam's options hold is not added twice")
    check(mergeLaunchArguments(["-threads", "6", "-high"], LaunchSettings(threads: 8)) == ["-high", "-threads", "8"], "the app's -threads replaces Steam's")
    check(mergeLaunchArguments(["-threads", "6"], LaunchSettings(novid: true)) == ["-threads", "6", "-novid"], "unset threads: Steam's stays")
    check(mergeLaunchArguments(["-threads"], LaunchSettings(threads: 4)) == ["-threads", "4"], "a -threads with no value is replaced")
    let game = "/S/steamapps/common/dota 2 beta/game/dota.sh"
    check(launchCommandWithSettings([game, "-x"], LaunchSettings(novid: true)) == [game, "-x", "-novid"], "Steam's command gets them")
    check(launchCommandWithSettings(["/usr/bin/other", "-x"], LaunchSettings(novid: true)) == ["/usr/bin/other", "-x"], "an unknown command is left alone")
    check(launchCommandWithSettings([game, "-x"], LaunchSettings(metalHUD: true)) == [game, "-x"], "the HUD alone adds no argument")
    // with game-launch: the merged arguments go after its four fixed ones
    let merged = launchCommandWithSettings([game, "-x"], LaunchSettings(console: true))
    check(steamGameCommand(merged).map { gameLaunchArguments(launcher: "/gl", game: $0.game, shim: "/s", libraries: nil, arguments: $0.arguments) }
          == ["/gl", "/S/steamapps/common/dota 2 beta/game", "/s", "-", "-x", "-console"], "game-launch gets them too")
    // the threads popup and the texts
    let choices = launchThreadsChoices(logicalCPUs: 12)
    check(choices.count == 13 && choices[0] == "Unset" && choices[1] == "1" && choices[8] == "8" && choices[12] == "12", "Unset, then 1...12, none marked (Intel port)")
    check(launchThreadsChoices(logicalCPUs: 4) == ["Unset", "1", "2", "3", "4"], "a smaller Mac: no 8")
    check(launchThreadsDescription(steam: nil).contains("Not measured on Intel") && launchThreadsDescription(steam: 6).hasSuffix("Steam's options hold -threads 6; a choice here replaces it."),
          "the threads line, and Steam's own -threads")
    check(launchSettingsStatus(anyOn: false, state: .set).ok == nil, "none on: grey")
    check(launchSettingsStatus(anyOn: true, state: .set).ok == true && launchSettingsStatus(anyOn: true, state: .notSet).ok == false &&
          launchSettingsStatus(anyOn: true, state: .unknown).ok == false, "on: green when set, orange otherwise")
    check(launchSettingsLog(off) == nil && launchSettingsLog(LaunchSettings(metalHUD: true, novid: true)) == "launch settings: -novid MTL_HUD_ENABLED=1", "the log line")
}

section("Close the app after Dota starts") {
    check(quitAfterStartKey == "quitAfterStart", "its key")
    check(quitAfterStartNow(setting: true, preview: false, startedByApp: true, gameRunning: true, watchingFirstStart: false, busy: false, stopping: false),
          "the game the app started runs: quit")
    check(!quitAfterStartNow(setting: false, preview: false, startedByApp: true, gameRunning: true, watchingFirstStart: false, busy: false, stopping: false), "off")
    check(!quitAfterStartNow(setting: true, preview: false, startedByApp: true, gameRunning: false, watchingFirstStart: false, busy: false, stopping: false),
          "asked Steam, not running yet: stay")
    check(!quitAfterStartNow(setting: true, preview: false, startedByApp: true, gameRunning: true, watchingFirstStart: true, busy: false, stopping: false),
          "the first start is watched: after it ends")
    check(!quitAfterStartNow(setting: true, preview: false, startedByApp: false, gameRunning: true, watchingFirstStart: false, busy: false, stopping: false),
          "started elsewhere: stay")
    check(!quitAfterStartNow(setting: true, preview: true, startedByApp: true, gameRunning: true, watchingFirstStart: false, busy: false, stopping: false), "preview")
    check(!quitAfterStartNow(setting: true, preview: false, startedByApp: true, gameRunning: true, watchingFirstStart: false, busy: true, stopping: false), "work runs")
    check(quitAfterStartTip.contains("next time the app opens"), "the tooltip says the check after the game waits")
}

section("the start through the launch option: game-launch's arguments, debugger hooks") {
    let root = "/Volumes/Games/dota 2 beta/game"
    check(gameLaunchArguments(launcher: "/A/game-launch", game: root, shim: "/r", libraries: nil, arguments: ["-novid"]) ==
          ["/A/game-launch", root, "/r", "-", "-novid"], "KosmicKrisp alone: no library folder")
    check(gameLaunchArguments(launcher: "/A/game-launch", game: root, shim: nil, libraries: "/A/textlibs", arguments: []) ==
          ["/A/game-launch", root, "-", "/A/textlibs"], "the text libraries alone: no shim folder")
    check(gameLaunchArguments(launcher: "/l", game: root, shim: "/r", libraries: "/t", arguments: ["+a", "b"]) == ["/l", root, "/r", "/t", "+a", "b"],
          "both, then the game's arguments")
    check(gameDebuggerHook([:]) == nil && gameDebuggerHook(["GAME_DEBUGGER": ""]) == nil, "no hook, or an empty one: none")
    check(gameDebuggerHook(["GAME_DEBUGGER": "lldb"]) == "GAME_DEBUGGER" && gameDebuggerHook(["STEAM_RUNTIME_PREFIX": "x"]) == "STEAM_RUNTIME_PREFIX",
          "either hook is named")
}

section("text libraries: known.txt, the game's files, the row, the start") {
    check(textLibsKey == "textLibs" && textLibsGameFiles.count == 10 && Set(textLibsGameFiles).count == 10 &&
          textLibsGameFiles.last == "libpanorama_text_pango.dylib", "the key and the ten files")
    // libraries.txt: the libraries the app carries
    let five = ["libharfbuzz.dylib", "libfontconfig.dylib", "libfreetype.dylib", "libpango-1.0.dylib", "libpangoft2-1.0.dylib"]
    check(textLibsLibrariesParse(five.joined(separator: "\n") + "\n") == five, "libraries.txt: the five, in its order")
    check(textLibsLibrariesParse("# built\n\n libfreetype.dylib \nlibharfbuzz.dylib\n") == ["libfreetype.dylib", "libharfbuzz.dylib"],
          "comments, blank lines and spaces skipped")
    check(textLibsLibrariesParse("") == nil && textLibsLibrariesParse("# none\n") == nil, "no library: nil")
    check(textLibsLibrariesParse("libharfbuzz.dylib\nlibharfbuzz.dylib\n") == nil, "a name twice: nil")
    check(textLibsLibrariesParse("libharfbuzz.dylib\nlibcairo.dylib\n") == nil, "a name the game's list does not have: nil")
    check(textLibsLibrariesParse("libpanorama_text_pango.dylib\n") == nil, "Panorama's own library: nil")
    check(textLibsLibrariesParse("libglib-2.0.dylib\nlibgthread-2.0.dylib\n") == ["libglib-2.0.dylib", "libgthread-2.0.dylib"],
          "GLib's libraries are allowed")
    let hexes = Array("123456789b")
    let digest = { (c: Character) in String(repeating: c, count: 64) }
    let lines = textLibsGameFiles.enumerated().map { "\(digest(hexes[$0.offset]))  \($0.element)" }
    let known = textLibsKnownParse("# a comment\n\n" + lines.joined(separator: "\n") + "\n" + digest("A") + " *libextra.dylib\nnot a line\n")
    check(known.count == 11 && known["libharfbuzz.dylib"] == digest("1") && known["libpanorama_text_pango.dylib"] == digest("b"), "shasum lines")
    check(known["libextra.dylib"] == digest("a"), "binary mode's * and upper case digests")
    check(textLibsKnownParse("abc  libharfbuzz.dylib\n").isEmpty, "a short digest is no line")
    var game: [String: String] = [:]
    for (n, name) in textLibsGameFiles.enumerated() { game[name] = digest(hexes[n]) }
    check(textLibsMatch(known: known, game: game) == .matches, "the same ten: matches")
    var upper = game; upper["libharfbuzz.dylib"] = digest("1").uppercased()
    check(textLibsMatch(known: known, game: upper) == .matches, "digests compared without case")
    var changed = game; changed["libpango-1.0.dylib"] = digest("f")
    check(textLibsMatch(known: known, game: changed) == .differs("libpango-1.0.dylib"), "one changed: named")
    changed["libfontconfig.dylib"] = digest("f")
    check(textLibsMatch(known: known, game: changed) == .differs("libfontconfig.dylib"), "several changed: the first in the list")
    var gone = game; gone["libgobject-2.0.dylib"] = nil
    check(textLibsMatch(known: known, game: gone) == .differs("libgobject-2.0.dylib"), "a file gone from the game: changed")
    check(textLibsMatch(known: known, game: nil) == .unknown, "the game not readable: unknown")
    check(textLibsMatch(known: nil, game: game) == .unknown, "no known.txt: unknown")
    var short = known; short["libglib-2.0.dylib"] = nil
    check(textLibsMatch(known: short, game: game) == .unknown, "a list without one of the ten: unknown")
    var old = known; old["libgmodule-2.0.dylib"] = nil; old["libgthread-2.0.dylib"] = nil
    check(textLibsMatch(known: old, game: game) == .unknown, "a known.txt of the earlier build (eight files): unknown")
    check(textLibsMatchText(.matches) == "match known.txt" &&
          textLibsMatchText(.differs("x")) == "differ from known.txt (x); this copy of the app cannot check them" &&
          textLibsMatchText(.unknown) == "could not be read", "--textlibs words")

    // takes effect only with the libraries, on, through the launch option, the files as known, no debugger hook
    let ready = TextLibsInputs(on: true, viaSteamOption: true, gameFound: true, match: .matches)
    check(textLibsTakeEffect(ready, helpers: true), "on, launch option, files as known: the app's libraries")
    check(!textLibsTakeEffect(ready, helpers: false), "no libraries in the app: the game's own")
    var i = ready; i.on = false
    check(!textLibsTakeEffect(i, helpers: true), "off: the game's own")
    i = ready; i.viaSteamOption = false
    check(!textLibsTakeEffect(i, helpers: true), "Play without the launch option: the game's own")
    i = ready; i.match = .differs("libharfbuzz.dylib")
    check(!textLibsTakeEffect(i, helpers: true), "a changed file: the game's own")
    i = ready; i.match = .unknown
    check(!textLibsTakeEffect(i, helpers: true), "files not readable: the game's own")
    i = ready; i.match = nil
    check(!textLibsTakeEffect(i, helpers: true), "not checked: the game's own")
    i = ready; i.gameFound = false
    check(!textLibsTakeEffect(i, helpers: true), "no game: the game's own")
    check(!textLibsTakeEffect(ready, helpers: true, environment: ["GAME_DEBUGGER": "lldb"]) &&
          !textLibsTakeEffect(ready, helpers: true, environment: ["STEAM_RUNTIME_PREFIX": "/x"]), "a debugger hook: Steam's own command")
    check(textLibsTakeEffect(ready, helpers: true, environment: ["GAME_DEBUGGER": "", "HOME": "/h"]), "an empty hook is no hook")

    // the row's status line
    var r = TextLibsInputs(on: true, viaSteamOption: true, gameFound: false, match: .matches)
    check(textLibsStatus(r) == "Available once Dota 2 is found.", "no game")
    r.gameFound = true; r.match = nil
    check(textLibsStatus(r) == "Checking Dota 2's text libraries...", "not checked yet")
    r.match = .differs("libpango-1.0.dylib")
    check(textLibsStatus(r) == "Dota 2's text libraries changed (libpango-1.0.dylib); off until the app is updated.", "changed: names the file")
    r.on = false
    check(textLibsStatus(r).hasPrefix("Dota 2's text libraries changed"), "changed, off: still says so")
    r.match = .unknown
    check(textLibsStatus(r) == "Dota 2's text libraries could not be read; the game starts with its own.", "unknown")
    r.match = .matches
    check(textLibsStatus(r) == "Off: the game uses its own text libraries.", "off")
    r.on = true; r.viaSteamOption = false
    check(textLibsStatus(r) == "On, through Steam's launch option only; without it the game uses its own text libraries.", "on, opened on its own")
    r.viaSteamOption = true
    check(textLibsStatus(r) == "On: Dota 2 starts with the optimised text libraries from this window.", "on, through the launch option")
    let note = textLibsNote(five)
    check(note.contains("five of the game's text libraries (HarfBuzz, Fontconfig, FreeType, Pango and PangoFT2: the same versions") &&
          !note.contains("Measured") && note.contains("launch option"), "the note: what, the launch option")
    check(textLibsNote(Array(five.prefix(3))).contains("three of the game's text libraries (HarfBuzz, Fontconfig and FreeType: "),
          "the note names what the build carries")
    check(textLibsNote(["libfreetype.dylib"]).contains("one of the game's text libraries (FreeType: ") &&
          textLibsNote([]).contains("copies of the game's text libraries (the same versions"), "one library, none (a preview)")
    check(textLibsDisplayName("libgobject-2.0.dylib") == "GObject" && textLibsDisplayName("libx.dylib") == "libx.dylib", "display names")

    // the font pre-warm's file (written by the rebuilt PangoFT2), as --textlibs reads it
    check(textLibsFontsSeenSummary(nil).hasPrefix("no file yet"), "fonts-seen: no file")
    check(textLibsFontsSeenSummary("garbage\n").hasPrefix("not a file of this version"), "fonts-seen: foreign")
    let learned = "# comment\n# more\nfonts-seen 1\nsession\t1\nappfonts\t40\nhook\t1\ne\t1\ten-us\ten-us\tx\nc\t0\t20-7e\ne\t1\tru\ten-us\tx\n"
    check(textLibsFontsSeenSummary(learned) == "2 fontsets learned; session 1; the start that wrote it did not pre-warm (the first start learns)",
          "fonts-seen: learned, not pre-warmed")
    let warmed = learned.replacingOccurrences(of: "hook\t1\n", with: "hook\t1\nprewarm\tat_ms=4200\tms=31.5\tentries=2\tof=2\tskipped=0\tcomplete=1\n")
    check(textLibsFontsSeenSummary(warmed) == "2 fontsets learned; session 1; the start that wrote it pre-warmed 2 of 2 in 31.5 ms, 4.2 s after the game started",
          "fonts-seen: pre-warmed")
    check(textLibsFontsSeenSummary(warmed.replacingOccurrences(of: "complete=1", with: "complete=0")).hasSuffix("(stopped at its time limit)") &&
          textLibsFontsSeenSummary("fonts-seen 1\ne\t1\n").hasPrefix("1 fontset learned;"), "fonts-seen: time limit, one fontset")

    // the start's log lines when on but not used
    check(textLibsNotUsedLog(TextLibsInputs(on: false, viaSteamOption: true, gameFound: true, match: .unknown)) == nil, "off: no line")
    check(textLibsNotUsedLog(ready) == nil, "taking effect: no line here")
    i = ready; i.match = .differs("libfreetype.dylib")
    check(textLibsNotUsedLog(i) == "textlibs: on, but Dota 2's text libraries changed (libfreetype.dylib); the game starts with its own", "changed")
    i.match = .unknown
    check(textLibsNotUsedLog(i) == "textlibs: on, but Dota 2's text libraries could not be read; the game starts with its own", "unknown")
    check(textLibsNotUsedLog(ready, environment: ["STEAM_RUNTIME_PREFIX": "/x"]) == "textlibs: STEAM_RUNTIME_PREFIX is set; the game starts with its own text libraries",
          "a debugger hook")
    i = ready; i.viaSteamOption = false
    check(textLibsNotUsedLog(i)?.contains("launch option") == true, "not through the launch option")
    let all = [ready, TextLibsInputs(on: true, viaSteamOption: true, gameFound: true, match: .unknown)]
    check(all.allSatisfy { textLibsTakeEffect($0, helpers: true) == (textLibsNotUsedLog($0) == nil) }, "a line exactly when an option that is on is not used")

}

// A 64-bit Mach-O as the linker writes one, small: the header, LC_ID_DYLIB, one LC_LOAD_DYLIB per library, LC_SYMTAB,
// then the symbols and their names. `symbols`: (name, type, desc). Little endian.
func machOFixture(cpu: UInt32 = machOCPUx86_64, twoLevel: Bool = true, id: String? = "@rpath/libx.dylib", current: UInt32 = 0x0e11_0800,
                  dylibs: [(String, UInt32)] = [], symbols: [(String, UInt8, UInt16)]) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func dylibSize(_ name: String) -> Int { (24 + name.utf8.count + 1 + 7) / 8 * 8 }
    let commands = (id == nil ? 0 : 1) + dylibs.count + 1
    let sizeofcmds = (id.map(dylibSize) ?? 0) + dylibs.reduce(0) { $0 + dylibSize($1.0) } + 24
    u32(0xfeed_facf); u32(cpu); u32(3); u32(6); u32(UInt32(commands)); u32(UInt32(sizeofcmds)); u32(twoLevel ? 0x80 | 0x4 : 0x4); u32(0)
    func dylib(_ cmd: UInt32, _ name: String, current: UInt32, compatibility: UInt32) {
        let size = dylibSize(name)
        u32(cmd); u32(UInt32(size)); u32(24); u32(2); u32(current); u32(compatibility)
        d.append(contentsOf: Array(name.utf8)); d.append(contentsOf: [UInt8](repeating: 0, count: size - 24 - name.utf8.count))
    }
    if let id = id { dylib(0xd, id, current: current, compatibility: 0x0e11_0000) }
    for (name, compatibility) in dylibs { dylib(0xc, name, current: 0, compatibility: compatibility) }
    var strings = Data([0x20, 0]) // index 0 is " " as the linker writes it
    var offsets: [UInt32] = []
    for (name, _, _) in symbols { offsets.append(UInt32(strings.count)); strings.append(contentsOf: Array(name.utf8) + [0]) }
    let symoff = 32 + sizeofcmds
    let stroff = symoff + 16 * symbols.count
    u32(0x2); u32(24); u32(UInt32(symoff)); u32(UInt32(symbols.count)); u32(UInt32(stroff)); u32(UInt32(strings.count))
    for (i, (_, type, desc)) in symbols.enumerated() {
        u32(offsets[i]); d.append(type); d.append(type & 0x0e == 0xe ? 1 : 0); u16(desc)
        for _ in 0..<8 { d.append(0) } // n_value
    }
    d.append(strings)
    return d
}

// A universal file of `slices` (big-endian headers; each slice at a 4 KiB boundary).
func fatFixture(_ slices: [(UInt32, Data)]) -> Data {
    var d = Data()
    func be(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
    be(0xcafe_babe); be(UInt32(slices.count))
    var offset = 4096
    var placed: [(Int, Data)] = []
    for (cpu, data) in slices {
        be(cpu); be(3); be(UInt32(offset)); be(UInt32(data.count)); be(12)
        placed.append((offset, data)); offset += (data.count + 4095) / 4096 * 4096
    }
    for (at, data) in placed { d.append(Data(count: at - d.count)); d.append(data) }
    return d
}

section("text libraries: the Mach-O reader (nm and otool in the app)") {
    let ext: UInt8 = 0x0f      // N_SECT | N_EXT: an exported name
    let undef: UInt8 = 0x01    // N_UNDF | N_EXT: an import
    let local: UInt8 = 0x0e    // N_SECT, not external
    let stab: UInt8 = 0x24     // a debugger entry (N_FUN)
    let symbols: [(String, UInt8, UInt16)] = [("_pango_layout_new", ext, 0), ("_pango_private", local, 0), ("_debug", stab, 0),
                                               ("_FcInit", undef, 0x0100), ("_g_free", undef, 0x0200), ("_maybe", undef, 0x0140),
                                               ("_flat", undef, 0xfe00), ("_abs", 0x03, 0)]
    let dylibs: [(String, UInt32)] = [("@loader_path/libfontconfig.dylib", 0), ("@loader_path/libglib-2.0.dylib", 0x10000)]
    let data = machOFixture(id: "@rpath/libpango-1.0.dylib", dylibs: dylibs, symbols: symbols)
    guard let image = machOImage(data) else { check(false, "a thin x86_64 library is read"); return }
    check(image.exports == ["_pango_layout_new", "_abs"], "exports: external and defined, no local or debugger names")
    check(image.imports == [MachOImport(name: "_FcInit", library: "libfontconfig.dylib", weak: false),
                            MachOImport(name: "_g_free", library: "libglib-2.0.dylib", weak: false),
                            MachOImport(name: "_maybe", library: "libfontconfig.dylib", weak: true),
                            MachOImport(name: "_flat", library: nil, weak: false)], "imports: the library by ordinal, weak references, flat lookup")
    check(image.id == MachODylib(path: "@rpath/libpango-1.0.dylib", currentVersion: 0x0e11_0800, compatibilityVersion: 0x0e11_0000) &&
          image.twoLevel && image.fileType == 6, "the install name, versions, two-level, a library")
    check(image.dylibs.map(\.leaf) == ["libfontconfig.dylib", "libglib-2.0.dylib"] && image.dylibs[1].compatibilityVersion == 0x10000,
          "loaded libraries in order, by leaf name")
    check(machOImage(data, cpu: machOCPUarm64) == nil, "another CPU's thin image: nil")
    let flat = machOImage(machOFixture(twoLevel: false, dylibs: dylibs, symbols: symbols))
    check(flat?.twoLevel == false && flat?.imports.allSatisfy { $0.library == nil } == true, "not two-level: no library for any import")
    let arm = machOFixture(cpu: machOCPUarm64, id: "@rpath/arm.dylib", symbols: [("_arm_only", ext, 0)])
    let fat = fatFixture([(machOCPUarm64, arm), (machOCPUx86_64, data)])
    check(machOImage(fat) == image, "universal: the x86_64 slice")
    check(machOImage(fat, cpu: machOCPUarm64)?.exports == ["_arm_only"], "universal: the arm64 slice when asked")
    check(machOImage(fatFixture([(machOCPUarm64, arm)])) == nil, "universal without x86_64: nil")
    var damaged = 0
    for cut in [0, 3, 16, 31, 40, 100, data.count / 2, data.count - 1] where machOImage(data.prefix(cut)) != nil { damaged += 1 }
    check(damaged == 0, "a truncated image: nil, never a crash")
    var bad = data; bad[20] = 0xff; bad[21] = 0xff // sizeofcmds beyond the file
    check(machOImage(bad) == nil && machOImage(Data("#!/bin/sh\n".utf8)) == nil && machOImage(Data()) == nil, "foreign or damaged: nil")
    let symoff = 32 + Int(data[20]) + Int(data[21]) << 8 // the first symbol's n_strx, past the string table: it is skipped
    var wild = data; wild[symoff] = 0xff; wild[symoff + 1] = 0xff
    check(machOImage(wild)?.exports == ["_abs"], "a symbol with a bad name offset is skipped, the rest read")
    check(MachODylib(path: "libz.dylib", currentVersion: 0, compatibilityVersion: 0).leaf == "libz.dylib", "a bare name is its own leaf")
}

section("text libraries: the app's own check after a Dota update") {
    let five = ["libharfbuzz.dylib", "libfontconfig.dylib", "libfreetype.dylib", "libpango-1.0.dylib", "libpangoft2-1.0.dylib"]
    let digest = { (c: Character) in String(repeating: c, count: 64) }
    var known: [String: String] = [:]
    for name in textLibsGameFiles { known[name] = digest("1") }
    var game = known
    check(textLibsChangedFiles(known: known, game: game) == [] && textLibsSelfCheckPlan([], gateAvailable: true) == .none, "nothing changed")
    check(textLibsChangedFiles(known: known, game: nil) == nil && textLibsSelfCheckPlan(nil, gateAvailable: true) == .none, "unknown: no check")
    game[textLibsPanoramaFile] = digest("2")
    let panoramaOnly = textLibsChangedFiles(known: known, game: game)
    check(panoramaOnly == [textLibsPanoramaFile] && textLibsSelfCheckPlan(panoramaOnly, gateAvailable: false) == .symbols,
          "only Panorama's text layer: the symbol check, also without the gate")
    game["libpango-1.0.dylib"] = digest("2")
    let both = textLibsChangedFiles(known: known, game: game)
    check(both == ["libpango-1.0.dylib", textLibsPanoramaFile] && textLibsSelfCheckPlan(both, gateAvailable: true) == .gate &&
          textLibsSelfCheckPlan(both, gateAvailable: false) == .unavailable, "a library changed: the gate, or nothing to check with")
    check(textLibsSelfCheckPlan(["libglib-2.0.dylib"], gateAvailable: true) == .gate, "GLib changed: the gate")
    check(textLibsGLibFiles.allSatisfy { textLibsGameFiles.contains($0) } && textLibsGameFiles.contains(textLibsPanoramaFile) &&
          Set(textLibsGLibFiles + five + [textLibsPanoramaFile]) == Set(textLibsGameFiles), "the ten: five replaced, four GLib, Panorama's")

    // the key: the game's files, the app's libraries, the check's version
    var ours: [String: String] = [:]
    for name in five { ours[name] = digest("a") }
    let key = textLibsCheckKey(game: game, ours: ours)
    var game2 = game; game2["libfreetype.dylib"] = digest("3")
    var ours2 = ours; ours2["libpango-1.0.dylib"] = digest("b")
    check(key.count == 16 && key == textLibsCheckKey(game: game, ours: ours), "a key of 16 hex digits, the same for the same files")
    check(key != textLibsCheckKey(game: game2, ours: ours) && key != textLibsCheckKey(game: game, ours: ours2), "another game build or other libraries: another key")
    var upper = game; upper["libpango-1.0.dylib"] = digest("2").uppercased()
    check(textLibsCheckKey(game: upper, ours: ours) == key, "digests in any case")

    // the outcomes kept in the data folder
    let pass = TextLibsCheckRecord(key: key, passed: true, kind: "symbols", date: "2026-12-03T10:00:00Z", detail: "103 names\tall there")
    let text = textLibsRecordsText(nil, adding: pass)
    check(text.split(separator: "\n").count == 1 && text.hasSuffix("\n"), "one line")
    var parsed = textLibsRecordsParse(text)[key]
    check(parsed?.passed == true && parsed?.kind == "symbols" && parsed?.detail == "103 names all there", "read back (a tab in the detail flattened)")
    let fail = TextLibsCheckRecord(key: key, passed: false, kind: "gate", date: "d", detail: "the Pango pairs differ")
    let replaced = textLibsRecordsText(text + "garbage\nnot\ta\trecord\tat\tall\n", adding: fail)
    parsed = textLibsRecordsParse(replaced)[key]
    check(replaced.split(separator: "\n").count == 1 && parsed?.passed == false && parsed?.detail == "the Pango pairs differ",
          "the same key replaced; foreign lines dropped")
    var many: String? = nil
    for n in 0..<20 { many = textLibsRecordsText(many, adding: TextLibsCheckRecord(key: String(format: "%016x", n), passed: true, kind: "gate", date: "d", detail: "x")) }
    let kept = textLibsRecordsParse(many)
    check(kept.count == 16 && kept[String(format: "%016x", 19)] != nil && kept[String(format: "%016x", 3)] == nil, "the last 16 kept")
    check(textLibsRecordsParse(nil).isEmpty && textLibsRecordsParse("x\tpass\tsymbols\td\te\n").isEmpty, "no file, a short key: nothing")

    // the match after the check
    check(textLibsMatchAfterCheck(changed: [], plan: .none, record: nil, running: false) == .matches, "nothing changed: matches")
    check(textLibsMatchAfterCheck(changed: ["libpango-1.0.dylib"], plan: .unavailable, record: nil, running: false) == .differs("libpango-1.0.dylib"),
          "no gate in the app: changed, off")
    check(textLibsMatchAfterCheck(changed: [textLibsPanoramaFile], plan: .symbols, record: pass, running: false) == .accepted(textLibsPanoramaFile, "symbols"),
          "a passed check: accepted")
    check(textLibsMatchAfterCheck(changed: ["libpango-1.0.dylib"], plan: .gate, record: fail, running: false) ==
          .incompatible("libpango-1.0.dylib", "the Pango pairs differ"), "a failed check: not compatible, with why")
    check(textLibsMatchAfterCheck(changed: ["libpango-1.0.dylib"], plan: .gate, record: nil, running: false) == .due("libpango-1.0.dylib") &&
          textLibsMatchAfterCheck(changed: ["libpango-1.0.dylib"], plan: .gate, record: nil, running: true) == .checking("libpango-1.0.dylib"),
          "no outcome yet: due, or checking while the gate runs")
    check(TextLibsMatch.matches.usable && TextLibsMatch.accepted("x", "gate").usable && !TextLibsMatch.due("x").usable &&
          !TextLibsMatch.checking("x").usable && !TextLibsMatch.incompatible("x", "y").usable && !TextLibsMatch.differs("x").usable &&
          !TextLibsMatch.unknown.usable, "only known or accepted files are used")
    check(textLibsGateDue(.due("x"), on: true, gameRunning: false, busy: false), "due, on, Dota 2 closed, idle: the gate starts")
    check(!textLibsGateDue(.due("x"), on: false, gameRunning: false, busy: false) && !textLibsGateDue(.due("x"), on: true, gameRunning: true, busy: false) &&
          !textLibsGateDue(.due("x"), on: true, gameRunning: false, busy: true) && !textLibsGateDue(.checking("x"), on: true, gameRunning: false, busy: false) &&
          !textLibsGateDue(nil, on: true, gameRunning: false, busy: false), "off, Dota 2 running, work running, already checking: it waits")

    // the symbol checks on images (as MachO.swift reads them)
    func lib(_ name: String, exports: Set<String>, imports: [MachOImport] = [], current: UInt32 = 0x0e11_0800) -> MachOImage {
        MachOImage(fileType: 6, twoLevel: true, id: MachODylib(path: "@rpath/" + name, currentVersion: current, compatibilityVersion: 0),
                   dylibs: [], exports: exports, imports: imports)
    }
    var mine: [String: MachOImage] = [:]
    for name in five { mine[name] = lib(name, exports: ["_\(name)_a", "_\(name)_b"], imports: [MachOImport(name: "_g_free", library: "libglib-2.0.dylib", weak: false)]) }
    mine["libpango-1.0.dylib"]!.imports.append(MachOImport(name: "_g_object_ref", library: "libgobject-2.0.dylib", weak: false))
    var panorama = MachOImage(fileType: 6, twoLevel: true, id: nil,
                              dylibs: ["@loader_path/libpango-1.0.dylib", "@loader_path/libfreetype.dylib", "@rpath/libtier0.dylib"].map {
                                  MachODylib(path: $0, currentVersion: 0, compatibilityVersion: 0) },
                              exports: ["_PanoramaText"],
                              imports: [MachOImport(name: "_libpango-1.0.dylib_a", library: "libpango-1.0.dylib", weak: false),
                                        MachOImport(name: "_libpango-1.0.dylib_b", library: "libpango-1.0.dylib", weak: false),
                                        MachOImport(name: "_libfreetype.dylib_a", library: "libfreetype.dylib", weak: false),
                                        MachOImport(name: "_Tier0", library: "libtier0.dylib", weak: false)])
    var r = textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: nil)
    check(r.problems.isEmpty && r.facts == ["libpanorama_text_pango.dylib imports 3 names from the app's libraries (1 from FreeType, 2 from Pango)"],
          "Panorama's imports all exported: compatible; the facts count them")
    panorama.imports.append(MachOImport(name: "_pango_new_in_7004", library: "libpango-1.0.dylib", weak: true))
    r = textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: nil)
    check(r.problems == ["the app's libpango-1.0.dylib does not export 1 of the 3 names libpanorama_text_pango.dylib imports from it: _pango_new_in_7004"],
          "a name the app's library lacks (weak or not): not compatible, named")
    panorama.imports.removeLast()
    panorama.dylibs.append(MachODylib(path: "@loader_path/libharfbuzz.0.dylib", currentVersion: 0, compatibilityVersion: 0))
    check(textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: nil).problems ==
          ["libpanorama_text_pango.dylib loads libharfbuzz.0.dylib, which the app's check does not know"], "a text library under a new name")
    panorama.dylibs.removeLast()
    panorama.dylibs[0].compatibilityVersion = 0x0f00_0000
    check(textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: nil).problems.first?.contains("compatibility version") == true,
          "a newer compatibility version than the app's library has")
    panorama.dylibs[0].compatibilityVersion = 0
    panorama.twoLevel = false
    check(textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: nil).problems.first?.contains("not linked two-level") == true,
          "flat namespace: cannot tell")
    panorama.twoLevel = true
    check(textLibsSymbolCheck(carried: five, ours: mine, panorama: nil, game: nil).problems == ["libpanorama_text_pango.dylib could not be read as an x86_64 library"],
          "Panorama's file not readable")
    var missingOne = mine; missingOne["libfreetype.dylib"] = nil
    check(textLibsSymbolCheck(carried: five, ours: missingOne, panorama: panorama, game: nil).problems == ["the app's libfreetype.dylib could not be read"],
          "one of the app's libraries not readable")
    // the gate's symbol checks: the same exports as the game's copies, GLib imports in the game's GLib
    var theirs: [String: MachOImage] = [:]
    for name in five { theirs[name] = lib(name, exports: mine[name]!.exports) }
    theirs["libglib-2.0.dylib"] = lib("libglib-2.0.dylib", exports: ["_g_free"])
    theirs["libgobject-2.0.dylib"] = lib("libgobject-2.0.dylib", exports: ["_g_object_ref"])
    r = textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: theirs)
    check(r.problems.isEmpty && r.facts.count == 4 && r.facts[1] == "5 of the app's 5 libraries export the same names as the game's copies" &&
          r.facts[2] == "the 1 name they import from GLib is in the game's copy", "the gate's symbol checks pass")
    theirs["libpango-1.0.dylib"]!.exports.insert("_pango_new_in_7004")
    theirs["libgobject-2.0.dylib"]!.exports = []
    r = textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: theirs)
    check(r.problems == ["the app's libpango-1.0.dylib lacks 1 the game's copy exports (_pango_new_in_7004)",
                         "the game's libgobject-2.0.dylib does not export 1 of the names the app's libraries import from it: _g_object_ref"],
          "a new Pango export and a GLib name gone: not compatible, both named")
    theirs["libglib-2.0.dylib"] = nil
    check(textLibsSymbolCheck(carried: five, ours: mine, panorama: panorama, game: theirs).problems.contains("the game's libglib-2.0.dylib could not be read as an x86_64 library"),
          "the game's GLib not readable")

    // what gate.sh ended with
    let summary = "pairs=16\nfonts=34\ncases=117\nsets=1148\nfontfiles=41\nprewarm=1\n"
    check(textLibsGateOutcome(status: 0, output: "", stoppedBy: nil, summary: summary) ==
          .passed("16 Pango pairs, 117 Pango cases and 1148 FreeType glyph sets of 41 fonts identical with the game's libraries, cold and with the font pre-warm"),
          "passed: what it compared")
    check(textLibsGateOutcome(status: 0, output: "", stoppedBy: nil, summary: nil) == .notRun("the gate ended without its summary"), "no summary: not run")
    check(textLibsGateOutcome(status: 1, output: "=== textlibs gate: Pango pairs\n  x\ntextlibs gate: FAILED: the Pango pairs differ\n", stoppedBy: nil, summary: nil) ==
          .failed("the Pango pairs differ"), "failed: its reason")
    check(textLibsGateOutcome(status: 1, output: "", stoppedBy: nil, summary: nil) == .failed("the gate failed without saying why"), "failed silently")
    check(textLibsGateOutcome(status: 1, output: "textlibs gate: FAILED: x\n", stoppedBy: "Dota 2 started", summary: summary) == .notRun("Dota 2 started"),
          "stopped: not run, whatever it printed")
    check(textLibsGateOutcome(status: 2, output: "usage", stoppedBy: nil, summary: nil) == .notRun("the gate could not run (exit 2)"), "wrong arguments: not run")

    // the row, the start, --textlibs and the log
    var i = TextLibsInputs(on: true, viaSteamOption: true, gameFound: true, match: .accepted(textLibsPanoramaFile, "symbols"))
    check(textLibsTakeEffect(i, helpers: true) && textLibsStatusLight(i) == true && textLibsNotUsedLog(i) == nil &&
          textLibsStatus(i) == "On: Dota 2 starts with the optimised text libraries from this window.", "accepted: used, green, the usual words")
    i.match = .due("libpango-1.0.dylib")
    check(!textLibsTakeEffect(i, helpers: true) && textLibsStatusLight(i) == false &&
          textLibsStatus(i) == "Dota 2's text libraries changed (libpango-1.0.dylib); the app checks its own against them when it is idle and Dota 2 is closed." &&
          textLibsNotUsedLog(i)?.contains("has not checked its own against them yet") == true, "due: the game's own, orange, says when")
    i.on = false
    check(textLibsStatus(i) == "Dota 2's text libraries changed (libpango-1.0.dylib); the app checks its own against them when the option is on." &&
          textLibsStatusLight(i) == nil && textLibsNotUsedLog(i) == nil, "due, off: checked once on")
    i.on = true; i.match = .checking("libpango-1.0.dylib")
    check(!textLibsTakeEffect(i, helpers: true) && textLibsStatusLight(i) == nil &&
          textLibsStatus(i) == "Dota 2's text libraries changed (libpango-1.0.dylib); checking the app's against them...", "checking: grey")
    i.match = .incompatible("libpango-1.0.dylib", "the Pango pairs differ")
    check(!textLibsTakeEffect(i, helpers: true) && textLibsStatusLight(i) == false &&
          textLibsStatus(i) == "Dota 2's text libraries changed (libpango-1.0.dylib) and the app's do not match them; off until the app is updated." &&
          textLibsNotUsedLog(i)?.contains("(the Pango pairs differ)") == true, "not compatible: off until updated, the log says why")
    check(textLibsMatchText(.accepted("p", "symbols")).hasSuffix("(the names libpanorama_text_pango.dylib imports)") &&
          textLibsMatchText(.accepted("p", "gate")).hasSuffix("(symbols and the gate's behaviour checks)") &&
          textLibsMatchText(.incompatible("p", "why")) == "differ from known.txt (p); not compatible: why" &&
          textLibsMatchText(.due("p")).contains("not checked by the app yet"), "--textlibs words of the own check")
    check(textLibsCheckLog(changed: [textLibsPanoramaFile], kind: "symbols", facts: ["103 names"], problems: []) ==
          "textlibs: Dota 2's text files differ from known.txt (libpanorama_text_pango.dylib); the app's symbol check: 103 names; compatible, kept for this build of the game",
          "the log: passed")
    check(textLibsCheckLog(changed: ["a", "b"], kind: "gate", facts: ["x"], problems: [], gatePending: true).hasSuffix("the app's symbol checks: x; the gate's behaviour checks are due") &&
          textLibsCheckLog(changed: ["a"], kind: "gate", facts: [], problems: ["p1", "p2"]).hasSuffix("symbol checks and gate: NOT compatible: p1; p2; the game starts with its own text libraries"),
          "the log: pending, not compatible")
}

section("Steam's launch option: VDF, the account, the state, the texts") {
    // VDF as Steam writes it: tabs, escaped quotes and backslashes, keys in any case, comments and conditions
    let app = "/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher"
    let local = """
    "UserLocalConfigStore"
    {
    \t// a comment
    \t"Software"
    \t{
    \t\t"Valve"
    \t\t{
    \t\t\t"Steam"
    \t\t\t{
    \t\t\t\t"Apps"
    \t\t\t\t{
    \t\t\t\t\t"440"
    \t\t\t\t\t{
    \t\t\t\t\t\t"LaunchOptions"\t\t"-novid"
    \t\t\t\t\t}
    \t\t\t\t\t"570"
    \t\t\t\t\t{
    \t\t\t\t\t\t"cloud"
    \t\t\t\t\t\t{
    \t\t\t\t\t\t\t"LaunchOptions"\t\t"nested, not this"
    \t\t\t\t\t\t}
    \t\t\t\t\t\t"Playtime"\t\t"12" [$OSX]
    \t\t\t\t\t\t"LaunchOptions"\t\t"\\"\(app)\\" %command% -novid +x \\\\y"
    \t\t\t\t\t}
    \t\t\t\t}
    \t\t\t}
    \t\t}
    \t}
    }
    """
    let found = steamLaunchOptions(localConfig: local)
    check(found.dotaEntry && found.options == "\"\(app)\" %command% -novid +x \\y", "the options for 570: escapes undone, the nested and other apps' keys ignored")
    let noKey = local.replacingOccurrences(of: "\"LaunchOptions\"\t\t\"\\\"", with: "\"Other\"\t\t\"\\\"")
    check(steamLaunchOptions(localConfig: noKey) == ("", true), "no key: empty, the entry is there")
    check(steamLaunchOptions(localConfig: local.replacingOccurrences(of: "\"570\"", with: "\"571\"")) == ("", false), "no entry for the game")
    check(steamLaunchOptions(localConfig: "\"UserLocalConfigStore\" { \"Software\" { \"Valve\" { \"Steam\" { \"apps\" { \"570\" { \"LaunchOptions\" \"\" } } } } } }") == ("", true),
          "an empty value, on one line")
    check(steamLaunchOptions(localConfig: "") == ("", false) && steamLaunchOptions(localConfig: "\"UserLocalConfigStore\" {") == ("", false), "empty and cut-off texts")
    check(vdfTokens("a \"b c\" { } // x\n\"d\\te\"") == [.string("a"), .string("b c"), .open, .close, .string("d\te")], "tokens: unquoted, quoted, braces, comment, tab escape")
    check(vdfFind("\"A\" { \"b\" \"1\" }", path: ["a", "B"]) == .value("1") && vdfFind("\"A\" { \"b\" { } }", path: ["a", "b"]) == .object &&
          vdfFind("\"A\" { }", path: ["a", "b"]) == nil && vdfFind("x", path: []) == nil, "find: value, block, missing")

    // the account
    let base: UInt64 = 76_561_197_960_265_728
    func login(_ users: [(UInt64, String)]) -> String {
        "\"users\"\n{\n" + users.map { "\t\"\(base + $0.0)\"\n\t{\n\t\t\"AccountName\"\t\t\"n\"\n\($0.1)\t}\n" }.joined() + "}\n"
    }
    let two = login([(11, "\t\t\"MostRecent\"\t\t\"0\"\n\t\t\"Timestamp\"\t\t\"900\"\n"), (22, "\t\t\"MostRecent\"\t\t\"1\"\n\t\t\"Timestamp\"\t\t\"100\"\n")])
    let accounts = [(id: "11", dotaEntry: true), (id: "22", dotaEntry: false)]
    check(steamAccountForLaunchOption(loginUsers: two, accounts: accounts) == "22", "MostRecent wins, even without an entry for the game")
    let noRecent = login([(11, "\t\t\"timestamp\"\t\t\"900\"\n"), (22, "\t\t\"timestamp\"\t\t\"100\"\n")])
    check(steamAccountForLaunchOption(loginUsers: noRecent, accounts: accounts) == "11", "no MostRecent: the newest timestamp")
    check(steamAccountForLaunchOption(loginUsers: login([(33, "\t\t\"MostRecent\"\t\t\"1\"\n")]), accounts: accounts) == "11",
          "the most recent has no localconfig: the first account with an entry")
    check(steamAccountForLaunchOption(loginUsers: nil, accounts: [(id: "5", dotaEntry: false), (id: "6", dotaEntry: true)]) == "6",
          "no loginusers: the first account with an entry")
    check(steamAccountForLaunchOption(loginUsers: nil, accounts: [(id: "5", dotaEntry: false)]) == "5" &&
          steamAccountForLaunchOption(loginUsers: nil, accounts: [(id: "5", dotaEntry: false), (id: "6", dotaEntry: false)]) == nil &&
          steamAccountForLaunchOption(loginUsers: "garbage", accounts: []) == nil, "the only account; none can be told")

    // the state
    check(shellWords("\"/a b/c\" %command% -x") == ["/a b/c", "%command%", "-x"] && shellWords("/a\\ b/c 'd e' \"f\\\"g\"") == ["/a b/c", "d e", "f\"g"] &&
          shellWords("  ") == [], "shell words: quotes and escapes")
    check(launchOptionState(nil, executable: app) == .unknown, "not readable: unknown")
    check(launchOptionState("", executable: app) == .notSet && launchOptionState("   ", executable: app) == .notSet, "empty: not set")
    check(launchOptionState("\"\(app)\" %command%", executable: app) == .set, "the app, quoted")
    check(launchOptionState("\"\(app)\" %command% -novid -threads 8", executable: app) == .set, "the app with game options after %command%")
    check(launchOptionState("'\(app)' %command%", executable: app) == .set &&
          launchOptionState(app.replacingOccurrences(of: " ", with: "\\ ") + " %command%", executable: app) == .set, "single quotes, escaped spaces")
    check(launchOptionState("\"/applications/dota 2 launcher.app/Contents/MacOS/./Dota2Launcher\" %command%", executable: app) == .set,
          "case and . in the path")
    check(launchOptionState("MTL_HUD_ENABLED=1 \"\(app)\" %command%", executable: app) == .set, "a variable before the program")
        check(launchOptionState("\"$HOME/x/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher\" %command%",
                            executable: NSHomeDirectory() + "/x/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher") == .set, "$HOME in the program's path is the home folder")
    check(launchOptionState("~/x/Dota2Launcher %command%", executable: NSHomeDirectory() + "/x/Dota2Launcher") == .set, "a leading ~ too")
    check(launchOptionState("\"$APPS/Dota2Launcher\" %command%", executable: "/a/Dota2Launcher") == .unknown, "another variable: unknown, not another command")
    check(launchOptionText(executable: "/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher")
          == "\"/Applications/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher\" %command%", "the launch option's text: the program in quotes, then %command%")
    check(launchOptionGuide(executable: "/a b/x").copyText == "\"/a b/x\" %command%"
          && launchOptionGuide(executable: "/a b/x", state: .notSet).copyText == "\"/a b/x\" %command%", "the guide offers it for copying")
    check(launchOptionState(launchOptionText(executable: "/a b/x"), executable: "/a b/x") == .set, "the copied text, pasted into Steam, reads as set")
    check(launchOptionStartsAtOnce(viaSteamOption: true, otherCopyOpen: true, workDue: false), "Steam's launch option while the app is open: the game at once")
    check(launchOptionStartsAtOnce(viaSteamOption: true, otherCopyOpen: true, workDue: true), "the open copy chose to start with work due: at once too")
    check(launchOptionStartsAtOnce(viaSteamOption: true, otherCopyOpen: false, workDue: false), "Steam's own Play with nothing due: at once, no window")
    check(!launchOptionStartsAtOnce(viaSteamOption: true, otherCopyOpen: false, workDue: true), "Steam's own Play with work due: the window, to run or skip it")
    check(!launchOptionStartsAtOnce(viaSteamOption: false, otherCopyOpen: true, workDue: false), "a copy opened by hand is not a start of the game")
    check(sectionsShownHeight(content: 300, screen: 1400, fixed: 330) == 300, "sections that fit are shown whole")
    check(sectionsShownHeight(content: 760, screen: 900, fixed: 330) == 570, "taller than the screen has room for: the room, and they scroll")
    check(sectionsShownHeight(content: 760, screen: 400, fixed: 330) == 120, "never less than 120 points of sections")
    check(sectionsShownHeight(content: 760, screen: nil, fixed: 330) == 760, "no screen known: whole")
    for bad in ["nan", "inf", "1e30", "-5"] {
        check(textLibsFontsSeenLine("fonts-seen 1\ne\tx\nprewarm\tat_ms=1\tms=\(bad)\tentries=1\tof=1\tcomplete=1\n").contains("an unknown time"), "a time of \(bad) in the fonts file is not shown")
    }
    check(launchOptionState("\"/Volumes/work/src/bin/Dota2Launcher.app/Contents/MacOS/Dota2Launcher\" %command%", executable: app) == .otherCopy,
          "another copy of the app")
    check(launchOptionState("\"\(app)\"", executable: app) == .notSet, "the app without %command%: Steam adds it to the game's command")
    check(launchOptionState("-novid -threads 8", executable: app) == .otherCommand && launchOptionState("/usr/bin/env %command%", executable: app) == .otherCommand &&
          launchOptionState("\"/x/Dota2Launcher\" %command%", executable: app) == .otherCommand && launchOptionState("A=1", executable: app) == .otherCommand,
          "another command; a program of that name outside a bundle; only a variable")

    // the texts
    check(LaunchOptionState.allCases.allSatisfy { !launchOptionReportText($0).isEmpty } &&
          launchOptionReportText(.otherCommand) == "another command is there", "the report's words, never the options")
    var k = KosmicKrispInputs(on: true, viaSteamOption: false, gameFound: true, mainReady: true, cache: .built(bytes: 290_121_963), pipelines: 349_971)
    let kkTexts: [LaunchOptionState: String] = [
        .set: "Cache built (290 MB). On. Steam's launch option is set: the next start through Steam uses it.",
        .otherCopy: "Cache built (290 MB). On, but Steam's launch option starts another copy of the app (press ? for this copy's command).",
        .notSet: "Cache built (290 MB). On, but Steam's launch option is not set (press ? for the steps); the game starts on MoltenVK.",
        .otherCommand: "Cache built (290 MB). On, but Steam's launch option holds another command (press ? for the steps); the game starts on MoltenVK.",
        .unknown: "Cache built (290 MB). On, through Steam's launch option only; without it the game starts on MoltenVK."]
    for (state, text) in kkTexts { k.launchOption = state; check(kosmicKrispStatus(k) == text, "KosmicKrisp row: \(state)") }
    k.viaSteamOption = true; k.launchOption = .notSet
    check(kosmicKrispStatus(k).contains("On: Dota 2 starts on KosmicKrisp"), "started by Steam: the file is not asked")
    var t = TextLibsInputs(on: true, viaSteamOption: false, gameFound: true, match: .matches)
    t.launchOption = .notSet
    check(textLibsStatus(t) == "On, but Steam's launch option is not set (press ? for the steps); the game starts with its own text libraries.", "text libraries: not set")
    t.launchOption = .set
    check(textLibsStatus(t) == "On. Steam's launch option is set: the next start through Steam uses it.", "text libraries: set")
    t.launchOption = .otherCommand
    check(textLibsStatus(t).hasSuffix("holds another command (press ? for the steps); the game starts with its own text libraries."), "text libraries: another command")
    t.launchOption = .unknown
    check(textLibsStatus(t) == "On, through Steam's launch option only; without it the game uses its own text libraries.", "text libraries: unknown, unchanged")
    t.match = .differs("libfreetype.dylib"); t.launchOption = .set
    check(textLibsStatus(t).hasPrefix("Dota 2's text libraries changed"), "changed files come first")
    let intro = { (s: LaunchOptionState) in launchOptionGuide(executable: app, state: s).intro ?? "" }
    check(intro(.set).hasPrefix("Steam's launch option is set. KosmicKrisp"), "the sheet: set")
    check(intro(.notSet).hasPrefix("Steam's launch option is not set yet. ") && intro(.otherCopy).contains("set it for this one") &&
          intro(.otherCommand).hasPrefix("Steam's launch option holds another command. "), "the sheet: not set, another copy, another command")
    check(intro(.unknown) == launchOptionGuide(executable: app).intro && intro(.unknown).hasPrefix("KosmicKrisp, the text libraries and the launch settings"),
          "the sheet: unknown, one line on why")
}

section("the text libraries row: the font pre-warm's line") {
    check(textLibsFontsSeenLine(nil) == "Fonts learned: none yet (after the first start with the option).", "no file")
    check(textLibsFontsSeenLine("garbage\n") == textLibsFontsSeenLine(nil) && textLibsFontsSeenLine("fonts-seen 1\n") == textLibsFontsSeenLine(nil),
          "a file of another version, or one with no fontset")
    let learned = "# c\nfonts-seen 1\nsession\t1\ne\t1\ten\tx\ne\t1\tru\tx\n"
    check(textLibsFontsSeenLine(learned) == "Fonts learned: 2; the next start prepares them while the game loads.", "learned, not pre-warmed yet")
    let warmed = learned + "prewarm\tat_ms=7200\tms=82.2\tentries=2\tof=2\tskipped=0\tcomplete=1\n"
    check(textLibsFontsSeenLine(warmed) == "Fonts learned: 2; the last start prepared them in 82 ms.", "pre-warmed all")
    check(textLibsFontsSeenLine(warmed.replacingOccurrences(of: "entries=2\tof=2", with: "entries=1\tof=1")) == "Fonts learned: 2; the last start prepared 1 in 82 ms.",
          "more learned since the pre-warm")
    check(textLibsFontsSeenLine(warmed.replacingOccurrences(of: "complete=1", with: "complete=0").replacingOccurrences(of: "entries=2", with: "entries=1")) ==
          "Fonts learned: 2; the last start prepared 1 in 82 ms (its time limit).", "stopped at its time limit")
    check(textLibsFontsSeenLine(warmed.replacingOccurrences(of: "ms=82.2", with: "ms=0.4")).hasSuffix("prepared them in under 1 ms.") &&
          textLibsFontsSeenLine(warmed.replacingOccurrences(of: "\tms=82.2", with: "")).hasSuffix("in an unknown time."), "under 1 ms; no time")
}

section("cleaning: the KosmicKrisp cache goes with caches/") {
    let plan = cleanPlan(CleanInputs(stamp: true, cacheEntries: ["stamp.txt", "kosmickrisp", "rebuild.lock"]))
    check(plan.contains(.removeEntry("kosmickrisp")) && !plan.contains(.removeEntry("rebuild.lock")), "caches/kosmickrisp is removed, the lock stays")
    let alone = cleanPlan(CleanInputs(cacheEntries: ["kosmickrisp"]))
    check(alone == [.removeEntry("kosmickrisp")], "left alone after a removal: still removed")
    let text = cleanCacheConfirmation(plan: plan, bytes: 7_000_000_000, quality: 0, estimate: "12 min", autoRebuild: false)
    check(text.body.contains("KosmicKrisp"), "the confirmation names it")
}

section("the window's pre-flight warnings (preflightWarnings)") {
    let fine = PreflightInputs(lowPowerMode: false, memoryPressure: "normal", thermal: "fair", refreshHz: 144, maximumRefreshHz: 144)
    check(preflightWarnings(fine).isEmpty, "nothing wrong: no line")
    check(preflightWarnings(PreflightInputs()).isEmpty, "nothing known: no line")

    var low = fine; low.lowPowerMode = true
    check(preflightWarnings(low) == ["Low Power Mode is on, which lowers performance; turn it off in System Settings > Battery."], "Low Power Mode")
    for level in ["warning", "critical"] {
        var memory = fine; memory.memoryPressure = level
        let lines = preflightWarnings(memory)
        check(lines.count == 1 && lines[0].contains("pressure \(level)") && lines[0].contains("Activity Monitor"), "memory pressure \(level)")
    }
    for level in ["serious", "critical"] {
        var hot = fine; hot.thermal = level
        let lines = preflightWarnings(hot)
        check(lines.count == 1 && lines[0].contains("thermal state \(level)"), "thermal \(level)")
    }
    var nominal = fine; nominal.thermal = "nominal"
    check(preflightWarnings(nominal).isEmpty, "thermal nominal: no line")

    var slow = fine; slow.refreshHz = 60
    check(preflightWarnings(slow) == ["The main display runs at 60 Hz but can do 144 Hz; set it in System Settings > Displays."],
          "the display below its maximum")
    var variableTop = slow; variableTop.variableTopHz = 144
    check(preflightWarnings(variableTop).isEmpty, "a variable-refresh mode whose top is the maximum: no line")
    var variableLow = fine; variableLow.refreshHz = nil; variableLow.variableTopHz = 120
    check(preflightWarnings(variableLow).first?.contains("runs at 120 Hz but can do 144 Hz") == true, "a variable-refresh mode that tops out lower")
    check(preflightWarnings(PreflightInputs(refreshHz: 60)).isEmpty && preflightWarnings(PreflightInputs(maximumRefreshHz: 144)).isEmpty,
          "a rate not reported: no line")
    check(preflightWarnings(PreflightInputs(refreshHz: 0, maximumRefreshHz: 144)).isEmpty, "a rate of 0: no line")

    let all = PreflightInputs(lowPowerMode: true, memoryPressure: "critical", thermal: "serious", refreshHz: 60, maximumRefreshHz: 144)
    let shown = preflightWarnings(all)
    check(shown.count == preflightMaxLines && preflightMaxLines == 3, "all together: at most 3 lines")
    check(shown.count == 3 && shown[0].hasPrefix("Low Power Mode") && shown[1].hasPrefix("Memory") && shown[2].hasPrefix("The Mac is hot"),
          "the fixed order: Low Power Mode, memory, heat (the refresh rate is the one left out)")
    var noLow = all; noLow.lowPowerMode = false
    check(preflightWarnings(noLow).last?.hasPrefix("The main display") == true, "with one fewer, the refresh rate is shown")
    check(preflightWarnings(PreflightInputs(memoryPressure: "unknown", thermal: "unknown")).isEmpty, "unknown levels: no line")
    check(shown.allSatisfy { !$0.contains("!") && !$0.contains("\n") }, "one line each, no exclamation marks")
    check(LaunchFlags.parse(["--preview", "--preview-warn", "lowpower,refresh"])["--preview-warn"] == "lowpower,refresh", "the preview flag")
}

// MARK: - Prepare fonts (FontsDerive.swift)

section("prepare fonts: libpanorama's style values") {
    check(panoramaWeight("bold") == 700 && panoramaWeight("semi-bold") == 600 && panoramaWeight("Semibold") == 700 &&
          panoramaWeight("medium") == 500 && panoramaWeight("black") == 900 && panoramaWeight("thin") == 100 &&
          panoramaWeight("light") == 300 && panoramaWeight("lighter") == 300 && panoramaWeight("normal") == 400 &&
          panoramaWeight("600") == nil, "font-weight: names by substring in libpanorama's order (semibold contains bold)")
    check(panoramaStyle("italic") == 2 && panoramaStyle("italics") == 2 && panoramaStyle("normal") == 0 && panoramaStyle("oblique") == nil,
          "font-style: italic or normal")
    check(panoramaStretch("condensed") == 2 && panoramaStretch("ultra-condensed") == 2 && panoramaStretch("expanded") == 6 &&
          panoramaStretch("normal") == 4, "font-stretch")
    check(panoramaFamily(" 'Radiance' ,  FZKai-Z03 , TH  Sarabun New ") == "Radiance,FZKai-Z03,TH Sarabun New" &&
          panoramaFamily("\"Comic Sans MS\"") == "Comic Sans MS", "font-family: quotes and white space as libpanorama stores them")
    check(panoramaPixels("18px") == 18 && panoramaPixels("17.5px") == 17.5 && panoramaPixels("18") == 18 && panoramaPixels("1.2em") == nil,
          "font-size in px")
    check(panoramaUIScaleY("80%") == 0.8 && panoramaUIScaleY("50% 120% 150%") == 1.2 && panoramaUIScaleY("auto") == nil, "ui-scale: the y factor")
    let s1440 = panoramaWindowScale(height: 1440), s1080 = panoramaWindowScale(height: 1080)
    check(s1080 == 1 && panoramaPangoSize(pixels: 18, uiScale: 1, scale: s1080) == 18432, "1080 lines: the size in Pango units, unscaled")
    check(panoramaPangoSize(pixels: 13, uiScale: 1, scale: s1440) == 17749 && panoramaPangoSize(pixels: 26, uiScale: 1, scale: s1440) == 35498 &&
          panoramaPangoSize(pixels: 64, uiScale: 1, scale: s1440) == 87381, "1440 lines: height / 1080, truncated to Pango units (the owner's key)")
    check(panoramaPangoSize(pixels: 18, uiScale: 0.8, scale: s1440) == 19660, "ui-scale 80% on 18 px at 1440 lines (the key's 19660)")
    check(panoramaLanguage("english") == "en-us" && panoramaLanguage("russian") == "ru-ru" && panoramaLanguage(nil) == "en-us" &&
          panoramaLanguage("klingon") == "en-us", "the context's language from Steam's language name")
    check(videoSetting("\"video.cfg\"\n{\n\t\"setting.defaultresheight\"\t\t\"1440\"\n}\n", "setting.defaultresheight") == "1440" &&
          videoSetting("{}", "setting.defaultresheight") == nil, "video.txt: a value")
    let manifest = "\"AppState\"\n{\n\t\"UserConfig\"\n\t{\n\t\t\"language\"\t\t\"russian\"\n\t}\n\t\"MountedConfig\"\n\t{\n\t\t\"language\"\t\t\"english\"\n\t}\n}\n"
    check(appManifestLanguage(manifest) == "russian" && appManifestLanguage("{}") == nil, "the app manifest's language (UserConfig)")
}

let sampleStyles = """
/* a comment { font-size: 99px } */
@define defaultFont: Radiance,FZLanTingHei-R-GBK;
@define monoFont: RadianceM,defaultFont;
@keyframes 'Pulse' { 0% { font-size: 40px; } 100% { font-size: 50px; } }
Label { font-family: defaultFont; font-size: 18px; }
Label.Mono, TextEntry.Mono { font-family: monoFont; }
.Header { font-weight: bold; }
#Title { font-size: 24px; text-overflow: shrink; }
.Big Label { font-size: 30px; }
.Small { ui-scale: 80%; }
.Value:hover { font-style: italic; }
.Faded:not(.Shown) { font-weight: thin; }
"""

section("prepare fonts: style files") {
    let (rules, defines) = parseStyleFile(sampleStyles)
    check(defines["defaultFont"] == "Radiance,FZLanTingHei-R-GBK" && defines["monoFont"] == "RadianceM,defaultFont", "@define")
    check(rules.count == 9, "one rule per selector with font properties; comments and keyframes left out (\(rules.count))")
    check(!rules.contains { $0.properties["font-size"] == "40px" || $0.properties["font-size"] == "99px" }, "no keyframe or comment rule")
    check(resolvedFamily("defaultFont", defines) == "Radiance,FZLanTingHei-R-GBK,Arial" &&
          resolvedFamily("monoFont", defines) == "RadianceM,Radiance,FZLanTingHei-R-GBK,Arial" &&
          resolvedFamily("'Reaver'", defines) == "Reaver,Arial", "the family Pango gets: defines replaced, \",Arial\" added")
    let title = rules.first { $0.properties["text-overflow"] != nil }!
    let mono = rules.first { $0.selector.last?.classes == ["Mono"] && $0.selector.last?.type == "Label" }!
    check(title.specificity > mono.specificity && mono.specificity > rules[0].specificity, "specificity: id > class > type")
    check(rules.contains { $0.pseudo } && rules.first { $0.selector.last?.notClasses == ["Shown"] }?.pseudo == false, ":hover is a state, :not() a class test")
    check(parseSelector("A > .b") != nil && parseSelector("a[href]") == nil, "selectors: child combinator; an unknown form is left out")
}

let sampleLayout = """
<root>
  <styles><include src="s2r://panorama/styles/sample.vcss" /><include src="s2r://panorama/scripts/x.vjs" /></styles>
  <snippets><snippet name="Row"><Panel class="Row"><Label class="Value" text="1" /></Panel></snippet></snippets>
  <Panel class="Header">
    <Label id="Title" text="#x" />
    <Label class="Mono" text="12:34" />
    <Panel class="Small"><Label text="y" /></Panel>
    <Button class="Big"><Label text="z" /></Button>
    <ToggleButton text="#toggle" />
  </Panel>
</root>
"""

section("prepare fonts: layout files and the cascade") {
    guard let file = parseLayoutFile(Data(sampleLayout.utf8)) else { check(false, "the sample layout reads"); return }
    check(file.styles == ["styles/sample.css"], "only style includes, as paths of the decompiled files")
    check(file.trees.count == 2 && file.trees.contains { $0.classes == ["Row"] }, "the root's panel and the snippet's tree")
    let (rules, defines) = parseStyleFile(sampleStyles)
    func labels(_ p: LayoutPanel) -> [LayoutPanel] { (p.isLabel ? [p] : []) + p.children.flatMap(labels) }
    let all = file.trees.flatMap(labels)
    check(all.count == 6, "every label, and one for the toggle's text (\(all.count))")
    let header = file.trees.first { $0.classes == ["Header"] }!
    let title = all.first { $0.id == "Title" }!, mono = all.first { $0.classes == ["Mono"] }!
    let t = computedFont(title, rules, defines)
    check(t.pixels == 24 && t.weight == 700 && t.shrink && t.family == "Radiance,FZLanTingHei-R-GBK,Arial",
          "the id rule's size and shrink, the weight inherited from the parent")
    let m = computedFont(mono, rules, defines)
    check(m.family == "RadianceM,Radiance,FZLanTingHei-R-GBK,Arial" && m.pixels == 18 && m.weight == 700, "the class rule's family over Label's")
    let small = labels(header.children.first { $0.classes == ["Small"] }!)[0]
    check(computedFont(small, rules, defines).uiScale == 0.8, "ui-scale of an ancestor")
    let inButton = labels(header.children.first { $0.type == "Button" }!)[0]
    check(computedFont(inButton, rules, defines).pixels == 30, "a descendant rule (.Big Label)")
    let value = all.first { $0.classes == ["Value"] }!
    let (base, variants) = labelFonts(value, rules, defines)
    check(base.style == 0 && variants.contains { $0.0.style == 2 && $0.1 } , "the :hover rule is a variant, marked as a state")
    check(variants.contains { $0.0.weight == 700 } && variants.contains { $0.0.pixels == 24 },
          "rules that need a class or an id the file does not show (set by code) are variants")
}

section("prepare fonts: requests, shrink sizes and their order") {
    guard let file = parseLayoutFile(Data(sampleLayout.utf8)) else { check(false, "the sample layout reads"); return }
    let styles = ["styles/sample.css": parseStyleFile(sampleStyles)]
    var scores: [FontRequest: Double] = [:]
    let family = "Radiance,FZLanTingHei-R-GBK,Arial"
    scoreLabels(file, styles: styles, hud: false, defaultFamily: family, height: 1440, into: &scores)
    let ranked = rankedRequests(scores)
    check(ranked.contains(FontRequest(family: family, weight: 700, style: 0, stretch: 4, size: 32768)), "the title at 24 px * 1440 / 1080")
    let shrinkSizes = Set(ranked.filter { $0.family == family && $0.weight == 700 && $0.size % 1024 == 0 && $0.size < 32768 && $0.size >= 20 * 1024 }.map { $0.size / 1024 })
    check(shrinkSizes.isSuperset(of: Set(20...31)), "a shrinking label also asks for each whole size down to 35% under its own (\(shrinkSizes.sorted()))")
    func at(_ px: Int) -> Double { scores[FontRequest(family: family, weight: 700, style: 0, stretch: 4, size: px * 1024)] ?? 0 }
    check(at(31) > at(25) && at(25) > at(20), "sizes nearer its own count more")
    let title = ranked.firstIndex(of: FontRequest(family: family, weight: 700, style: 0, stretch: 4, size: 32768))!
    let step = ranked.firstIndex(of: FontRequest(family: family, weight: 700, style: 0, stretch: 4, size: 25 * 1024))!
    check(title < step, "a label's own size before its shrink sizes")
    var hudScores: [FontRequest: Double] = [:]
    scoreLabels(file, styles: styles, hud: true, defaultFamily: family, height: 1440, into: &hudScores)
    check(hudScores.values.reduce(0, +) > scores.values.reduce(0, +) * 3.9, "a HUD file's labels count 4 times")
    check(rankedRequests(scores) == ranked, "the order is stable")
    check(isHUDFile("layout/hud/dota_hud_top_bar.xml") && isHUDFile("layout/dota_hud_spectate_hero_selection.xml") &&
          !isHUDFile("layout/dashboard.xml"), "HUD files")
}

section("prepare fonts: the pre-warm's file") {
    let learnedEntry = "e\t9\ten-us\ten-us\t0x1.2p+6\t0x1p+0\t0x0p+0\t0x0p+0\t0x1p+0\t63\t0\t0\t400\t4\t0\t24576\t0\t1\t=Radiance,FZLanTingHei-R-GBK,Arial\nc\t0\t20,41-5a\nm\t0\ten-us\n"
    let learned = "# x\nfonts-seen 1\nsession\t9\nappfonts\t43\nhook\t1\nprewarm\tat_ms=1\tms=2\tentries=1\tof=1\tcomplete=1\n" + learnedEntry
    guard let file = parseFontsSeen(learned) else { check(false, "the learned file reads"); return }
    check(file.session == 9 && file.appFonts == 43 && file.hook == 1 && file.learned.count == 1 && file.derived.isEmpty &&
          file.contextLanguage == "en-us", "a learned file: header, one learned entry, its context language")
    check(parseFontsSeen("garbage\n") == nil && parseFontsSeen(nil) == nil, "a foreign file or none")
    let same = FontRequest(family: "Radiance,FZLanTingHei-R-GBK,Arial", weight: 400, style: 0, stretch: 4, size: 24576)
    let other = FontRequest(family: "Reaver,Arial", weight: 600, style: 2, stretch: 4, size: 17749)
    let (text, l, d) = mergedFontsSeen(file, derived: [same, other], language: "en-us", appFonts: 40)
    check(l == 1 && d == 1, "the learned entry kept, the derived one it already has left out")
    check(text.contains(learnedEntry) && text.contains("appfonts\t43\nhook\t1\nprewarm\t"), "the learned entry unchanged, the header and prewarm line kept")
    let lines = text.split(separator: "\n").map(String.init)
    let e = lines.first { $0.hasPrefix("e\t") && $0.contains("Reaver") }!
    check(e.split(separator: "\t", omittingEmptySubsequences: false).count == 19 &&
          e == "e\t9\ten-us\ten-us\t0x1.2p+6\t0x1p+0\t0x0p+0\t0x0p+0\t0x1p+0\t63\t2\t0\t600\t4\t0\t17749\t0\t1\t=Reaver,Arial",
          "a derived entry: the request as the game's text layer makes it, the file's session")
    check(text.hasSuffix("=Reaver,Arial\nc\t0\t20-7e\nm\t0\ten-us\nd\n"), "its characters, metrics and the derived mark")
    check(textLibsFontsSeenCounts(lines) == (1, 1), "the row counts learned and derived")
    check(textLibsFontsSeenLine(text) == "Fonts learned: 1, prepared from the game files: 1; the last start prepared 1 in 2 ms.",
          "the row's line with derived fonts")
    check(textLibsFontsSeenSummary(text).hasPrefix("1 fontset learned, 1 prepared from the game files"), "--textlibs with derived fonts")
    // pressed again (another height, after an update): the derived part replaced, the learned part kept
    let again = mergedFontsSeen(parseFontsSeen(text), derived: [FontRequest(family: "Reaver,Arial", weight: 600, style: 0, stretch: 4, size: 18432)],
                                language: "en-us", appFonts: 40)
    check(again.learned == 1 && again.derived == 1 && !again.text.contains("17749") && again.text.contains("18432") && again.text.contains(learnedEntry),
          "pressed again: the old derived entries go, the new ones come, the learned stays")
    check(mergedFontsSeen(parseFontsSeen(again.text), derived: [FontRequest(family: "Reaver,Arial", weight: 600, style: 0, stretch: 4, size: 18432)],
                          language: "en-us", appFonts: 40).text == again.text, "pressed twice with the same files: the same file")
    let none = mergedFontsSeen(nil, derived: [other], language: "ru-ru", appFonts: 40)
    check(none.text.contains("fonts-seen 1\nsession\t1\nappfonts\t40\nhook\t1\n") && none.text.contains("\tru-ru\tru-ru\t") && none.learned == 0,
          "no file yet: the font files as the lower bound, the game's hook, the language given")
    let many = (0..<600).map { FontRequest(family: "Radiance,Arial", weight: 400, style: 0, stretch: 4, size: 10240 + $0) }
    let full = mergedFontsSeen(file, derived: many, language: "en-us", appFonts: 40)
    check(full.learned + full.derived == fontsSeenMaxEntries && full.derived == fontsSeenMaxEntries - 1, "at most 512 fontsets, the learned first")
    let firstDerived = full.text.range(of: "\t10240\t")!, lastDerived = full.text.range(of: "\t\(10240 + 510)\t")!
    check(firstDerived.lowerBound < lastDerived.lowerBound && !full.text.contains("\t\(10240 + 511)\t"), "the derived in their order, the rest left out")
}

section("prepare fonts: the row's sheets and texts") {
    check(prepareFontsHelp(gameFound: true, gameRunning: false, busy: false) == nil, "Dota closed, nothing running: it runs")
    check(prepareFontsHelp(gameFound: true, gameRunning: true, busy: false)?.title == "Quit Dota 2 first" &&
          prepareFontsHelp(gameFound: true, gameRunning: false, busy: true)?.title == "Other work is running" &&
          prepareFontsHelp(gameFound: false, gameRunning: false, busy: false)?.title == "Dota 2 was not found", "the refusals")
    check(prepareFontsHelp(gameFound: true, gameRunning: true, busy: true)?.steps.count == 3, "both: both steps and the press again")
    check(prepareFontsNotice(failure: nil, seconds: 31, learned: 197, derived: 315) ==
          "Fonts prepared from the game files: 315, next to the 197 learned; the next start of the game prepares them (31 s).", "done")
    check(prepareFontsNotice(failure: "Dota 2 is running", seconds: 3, learned: 0, derived: 0).hasPrefix("Prepare fonts stopped: Dota 2 was started.") &&
          prepareFontsNotice(failure: "stopped", seconds: 3, learned: 0, derived: 0) == "Prepare fonts stopped; the fonts file is as before." &&
          prepareFontsNotice(failure: "x", seconds: 3, learned: 0, derived: 0) == "Prepare fonts failed: x.", "stopped and failed")
}

// MARK: - The app's own updates (Help.swift; AppUpdate.swift does the requests and the install)

section("app update: versions") {
    check(parseAppVersion("1.0.10") == [1, 0, 10] && parseAppVersion("v1.2.0") == [1, 2, 0] && parseAppVersion("V2.0") == [2, 0], "versions and tags")
    for bad in ["", "v", "1", "1.", ".1", "1..2", "1.2.0-beta", "1.2.x", "1.2.3.4.5", "vv1.2", "1.2 ", " 1.2", "1.0.1234567", "+1.2", "-1.2", "1.٣"] {
        check(parseAppVersion(bad) == nil, "not a version: \"\(bad)\"")
    }
    check(isNewerVersion("1.0.10", than: "1.0.9") && !isNewerVersion("1.0.9", than: "1.0.10"), "1.0.10 is newer than 1.0.9 (numbers, not text)")
    check(isNewerVersion("v1.1.0", than: "1.0.2") && isNewerVersion("2.0", than: "1.9.9"), "a leading v; fewer parts")
    check(!isNewerVersion("1.1", than: "1.1.0") && !isNewerVersion("1.1.0", than: "1.1"), "1.1 and 1.1.0 are equal")
    check(!isNewerVersion("1.2.0-beta", than: "1.1.0") && !isNewerVersion("9.9.9", than: "garbage") && !isNewerVersion("1.10a", than: "1.0"),
          "anything unparsable is not newer, either way round")
    check(!isNewerVersion("1.1.0", than: "1.1.0"), "the same version is not newer")
}

/// A release answer in the API's form.
func releaseJSON(tag: String = "v1.2.0", page: String = "https://github.com/\(updateRepository)/releases/tag/v1.2.0",
                 assets: [[String: Any]]? = nil) -> Data {
    let zip: [String: Any] = ["name": "Dota2Launcher-1.2.0.zip", "size": 76_547_009,
                              "browser_download_url": "https://github.com/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                              "digest": "sha256:287AE86A8F9864A1AA2920D72B9301062CF66E3DC3821A351FAEEA57676F1940"]
    let pango: [String: Any] = ["name": "pango-1.36.8.tar.xz", "size": 1_033_528,
                                "browser_download_url": "https://github.com/\(updateRepository)/releases/download/v1.2.0/pango-1.36.8.tar.xz",
                                "digest": "sha256:18dbb51b8ae12bae0ab7a958e7cf3317c9acfc8a1e1103ec2f147164a0fc2d07"]
    let top: [String: Any] = ["tag_name": tag, "html_url": page, "body": "notes", "assets": assets ?? [pango, zip]]
    return try! JSONSerialization.data(withJSONObject: top)
}
func zipAsset(_ change: (inout [String: Any]) -> Void) -> [[String: Any]] {
    var a: [String: Any] = ["name": "Dota2Launcher-1.2.0.zip", "size": 1000,
                            "browser_download_url": "https://github.com/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                            "digest": "sha256:" + String(repeating: "ab", count: 32)]
    change(&a)
    return [a]
}

section("app update: the release answer, also hostile ones") {
    let good = parseRelease(releaseJSON())
    check(good.problem == nil && good.release?.version == "1.2.0" && good.release?.tag == "v1.2.0", "the version from the tag")
    check(good.release?.zipName == "Dota2Launcher-1.2.0.zip" && good.release?.zipBytes == 76_547_009, "the zip asset, not the Pango source")
    check(good.release?.sha256 == "287ae86a8f9864a1aa2920d72b9301062cf66e3dc3821a351faeea57676f1940", "the digest in lowercase hex")
    check(good.release?.page == "https://github.com/\(updateRepository)/releases/tag/v1.2.0", "the release page")
    check(parseRelease(releaseJSON(assets: [])).release?.zipURL == nil, "no assets: a release without a zip")
    check(parseRelease(releaseJSON(assets: zipAsset { $0["digest"] = nil })).release.map { $0.zipURL != nil && $0.sha256 == nil } == true,
          "a missing digest: the zip is known, the digest is not (the install refuses)")
    for bad in ["sha256:abc", "md5:" + String(repeating: "ab", count: 16), "sha256:" + String(repeating: "zz", count: 32), "SHA256:" + String(repeating: "ab", count: 32)] {
        check(parseRelease(releaseJSON(assets: zipAsset { $0["digest"] = bad })).release?.sha256 == nil, "a malformed digest is none: \(bad)")
    }
    let hostileURLs = ["https://evil.example/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "http://github.com/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "https://github.com/someone/else/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "https://github.com/\(updateRepository)/releases/download/v1.1.0/Dota2Launcher-1.2.0.zip",
                       "https://github.com.evil.example/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "https://user@github.com/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "https://github.com:8443/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip",
                       "https://github.com/\(updateRepository)/releases/download/v1.2.0/../../../x/Dota2Launcher-1.2.0.zip",
                       "https://github.com/\(updateRepository)/releases/download/v1.2.0/%2e%2e/Dota2Launcher-1.2.0.zip",
                       "https://github.com/\(updateRepository)/releases/download/v1.2.0/Dota2Launcher-1.2.0.zip?x=1",
                       "file:///tmp/Dota2Launcher-1.2.0.zip", "not a url"]
    for url in hostileURLs {
        check(parseRelease(releaseJSON(assets: zipAsset { $0["browser_download_url"] = url })).release?.zipURL == nil, "a download not on github.com's release path: \(url)")
    }
    check(parseRelease(releaseJSON(assets: zipAsset { $0["name"] = "../Dota2Launcher-1.2.0.zip" })).release?.zipURL == nil &&
          parseRelease(releaseJSON(assets: zipAsset { $0["name"] = "Dota2Launcher-1.2.0.zip/../x" })).release?.zipURL == nil,
          "an asset name with ../ is not the zip")
    check(parseRelease(releaseJSON(assets: zipAsset { $0["name"] = "Dota2Launcher-1.1.0.zip" })).release?.zipURL == nil, "another version's zip is not the zip")
    for size in [0, -5, updateMaxZipBytes + 1] {
        check(parseRelease(releaseJSON(assets: zipAsset { $0["size"] = size })).release?.zipURL == nil, "a size out of range: \(size)")
    }
    check(parseRelease(releaseJSON(assets: zipAsset { $0["size"] = "1000" })).release?.zipURL == nil, "a size that is not a number")
    for tag in ["v1.2.0-beta", "latest", "v1.2.x", "", "v1.2.0/../../x"] {
        let r = parseRelease(releaseJSON(tag: tag))
        check(r.release == nil && r.problem != nil, "a tag that is not a version: \"\(tag)\"")
    }
    check(parseRelease(Data("not json".utf8)).problem == "the answer could not be read" && parseRelease(Data("[1]".utf8)).release == nil &&
          parseRelease(Data("{}".utf8)).problem == "the answer names no release", "unreadable answers")
    check(parseRelease(releaseJSON(page: "https://evil.example/x")).release?.page == "https://github.com/\(updateRepository)/releases" &&
          parseRelease(releaseJSON(page: "javascript:alert(1)")).release?.page == "https://github.com/\(updateRepository)/releases",
          "a page not on github.com under the repository: the repository's releases instead")
    check(releasePageURL("https://github.com/\(updateRepository)/releases", repository: updateRepository) == "https://github.com/\(updateRepository)/releases" &&
          releasePageURL("https://github.com/\(updateRepository)-evil/releases/x", repository: updateRepository) == "https://github.com/\(updateRepository)/releases",
          "the page's prefix is the repository itself")
    check(updateRedirectAllowed(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1/x?sig=y"), api: false) &&
          updateRedirectAllowed(URL(string: "https://objects.githubusercontent.com/x"), api: false) &&
          updateRedirectAllowed(URL(string: "https://github.com/x"), api: false), "a download may go to GitHub's asset storage")
    check(!updateRedirectAllowed(URL(string: "https://evil.example/x"), api: false) && !updateRedirectAllowed(URL(string: "http://objects.githubusercontent.com/x"), api: false) &&
          !updateRedirectAllowed(URL(string: "https://release-assets.githubusercontent.com.evil.example/x"), api: false) &&
          !updateRedirectAllowed(URL(string: "https://u:p@objects.githubusercontent.com/x"), api: false) &&
          !updateRedirectAllowed(nil, api: false), "nowhere else, never plain http or with a user")
    check(updateRedirectAllowed(URL(string: "https://api.github.com/repositories/1/releases/latest"), api: true) &&
          !updateRedirectAllowed(URL(string: "https://github.com/x"), api: true), "the API's answer only from the API")
}

section("app update: the kept record and when to check") {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let rel = parseRelease(releaseJSON()).release!
    let ok = updateRecordAfterCheck(nil, found: rel, failure: nil, now: now)
    check(ok.release == rel && ok.failure == nil && ok.releaseChecked == now, "a successful check keeps the release")
    check(updateRecordParse(updateRecordData(ok)) == ok, "the record reads back as written")
    let failed = updateRecordAfterCheck(ok, found: nil, failure: "offline", now: now.addingTimeInterval(100))
    check(failed.release == rel && failed.failure == "offline" && failed.releaseChecked == now && failed.checked == now.addingTimeInterval(100),
          "a failed check keeps the earlier release and says why")
    check(updateRecordParse(Data("garbage".utf8)) == nil && updateRecordParse(nil) == nil, "no record, or one that cannot be read")
    var tampered = ok
    tampered.release?.zipURL = "https://evil.example/Dota2Launcher-1.2.0.zip"
    let reread = updateRecordParse(updateRecordData(tampered))
    check(reread?.release?.version == "1.2.0" && reread?.release?.zipURL == nil && reread?.release?.sha256 == nil, "a changed file: its zip is checked again")
    tampered = ok
    tampered.release?.version = "1.2.0-beta"
    check(updateRecordParse(updateRecordData(tampered))?.release == nil, "a changed file: a version that is not one drops the release")
    tampered = ok
    tampered.release?.sha256 = "xyz"
    check(updateRecordParse(updateRecordData(tampered))?.release?.sha256 == nil, "a changed file: a bad digest is none")
    func due(setting: Bool = true, steam: Bool = false, quiet: Bool = false, preview: Bool = false, _ r: AppUpdateRecord?, _ at: Date) -> Bool {
        updateCheckDue(setting: setting, viaSteamOption: steam, quiet: quiet, preview: preview, record: r, now: at)
    }
    check(due(nil, now), "never checked: due")
    check(!due(setting: false, nil, now) && !due(steam: true, nil, now) && !due(quiet: true, nil, now) && !due(preview: true, nil, now),
          "never with the setting off, in launch-option mode, with --quiet, in the preview")
    check(!due(ok, now.addingTimeInterval(23 * 3600)) && due(ok, now.addingTimeInterval(24 * 3600)), "a day after a successful check")
    let failedNow = updateRecordAfterCheck(ok, found: nil, failure: "timed out", now: now)
    check(!due(failedNow, now.addingTimeInterval(59 * 60)) && due(failedNow, now.addingTimeInterval(3600)), "an hour after a failed one")
    check(due(ok, now.addingTimeInterval(-60)), "a clock set back: due")
}

section("app update: the row's texts and the window's line") {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let rel = parseRelease(releaseJSON()).release!
    let found = AppUpdateRecord(checked: now.addingTimeInterval(-7200), release: rel, releaseChecked: now.addingTimeInterval(-7200))
    check(updateStatusText(nil, current: "1.1.0", checking: false, now: now) == "Not checked yet.", "never checked")
    check(updateStatusText(found, current: "1.1.0", checking: false, now: now) == "Version 1.2.0 is available (you have 1.1.0). Checked 2 h ago.", "newer")
    check(updateStatusText(found, current: "1.2.0", checking: false, now: now) == "Version 1.2.0 is the latest. Checked 2 h ago.", "the latest")
    check(updateStatusText(found, current: "1.3.0", checking: false, now: now) == "Version 1.3.0 is newer than the latest release (1.2.0). Checked 2 h ago.",
          "a build newer than any release")
    let failed = AppUpdateRecord(checked: now.addingTimeInterval(-120), failure: "offline", release: nil)
    check(updateStatusText(failed, current: "1.1.0", checking: false, now: now) == "Last check failed; could not check github.com (offline), 2 min ago.", "failed")
    var failedKept = found
    failedKept.failure = "timed out"
    check(updateStatusText(failedKept, current: "1.1.0", checking: false, now: now).hasPrefix("Version 1.2.0 is available (you have 1.1.0). Last check failed;"),
          "failed, an earlier one found a newer version: both")
    check(updateStatusText(found, current: "1.1.0", checking: true, now: now) == "Checking github.com for a newer version...", "checking")
    check(updateStatusText(found, current: "1.1.0", checking: false, now: now, installing: "1.2.0").hasPrefix("Installing version 1.2.0"), "installing")
    check(agoText(-5) == "just now" && agoText(59) == "just now" && agoText(3599) == "59 min ago" && agoText(47 * 3600) == "47 h ago" &&
          agoText(3 * 86400) == "3 days ago", "how long ago")
    check(updateMainLine(found, current: "1.1.0") == "Version 1.2.0 is available.", "the window's line while newer (its links: Install, What's new)")
    let menu = updateMenuState(found, current: "1.1.0", checking: false, installing: nil, stopping: false, setting: true, now: Date())
    check(menu.checkEnabled && menu.automatic && menu.status.hasPrefix("Version 1.2.0 is available"), "the app menu: status, check on, ticked")
    check(!updateMenuState(found, current: "1.1.0", checking: true, installing: nil, stopping: false, setting: false, now: Date()).checkEnabled &&
          !updateMenuState(found, current: "1.1.0", checking: false, installing: "1.2.0", stopping: false, setting: false, now: Date()).checkEnabled &&
          !updateMenuState(found, current: "1.1.0", checking: false, installing: nil, stopping: false, setting: false, now: Date()).automatic,
          "checking or installing: Check off; the tick follows the setting")
    check(updateCheckResultHelp(found, current: "1.1.0", now: Date()) == nil, "a newer version after the check: the install's confirmation next")
    check(updateCheckResultHelp(found, current: "1.2.0", now: Date())?.title == "Dota 2 Launcher is up to date", "the latest: up to date")
    check(updateCheckResultHelp(failed, current: "1.1.0", now: Date())?.title == "Could not check for updates", "a failed check: says so")
    check(checkForUpdatesTitle == "Check for Updates..." && updateAutomaticallyTitle == "Update Automatically", "the menu's titles")
    check(updateMainLine(found, current: "1.2.0") == nil && updateMainLine(nil, current: "1.1.0") == nil && updateMainLine(failed, current: "1.1.0") == nil,
          "no line otherwise")
    let confirm = updateConfirmation(rel, current: "1.1.0", folder: "/Applications")
    check(confirm.title == "Install version 1.2.0?" && confirm.confirm == "Install" && confirm.cancel == "Not now", "the confirmation's buttons")
    check(confirm.body.contains("Dota2Launcher-1.2.0.zip (76 MB) from github.com") && confirm.body.contains("in /Applications") &&
          confirm.body.contains("kept next to it"), "the confirmation says what, where and what is kept")
    check(downloadText(version: "1.2.0", done: 30_618_803, total: 76_547_009) == "Downloading version 1.2.0: 30.6 of 76.5 MB", "the download's line")
    check(updateInstallNotice(failure: nil, version: "1.2.0") == "Version 1.2.0 is installed; opening it..." &&
          updateInstallNotice(failure: "stopped", version: "1.2.0") == "The update was stopped; nothing was changed." &&
          updateInstallNotice(failure: gameStartedDuringWork, version: "1.2.0").contains("Dota 2 was started") &&
          updateInstallNotice(failure: "x; nothing was changed", version: "1.2.0") == "The update to 1.2.0 failed: x; nothing was changed.", "the text line after it")
    check(afterUpdateNotice(version: "1.2.0").hasPrefix("Updated to version 1.2.0."), "the new version's first line")
    check(relaunchArguments(app: "/Applications/Dota 2 Launcher.app", extra: ["--after-update"]) == ["-n", "/Applications/Dota 2 Launcher.app", "--args", "--after-update"] &&
          relaunchArguments(app: "/a.app", extra: []) == ["-n", "/a.app"] &&
          relaunchArguments(app: "/a.app", extra: ["--info"], stdout: "/o.txt") == ["-n", "-W", "--stdout", "/o.txt", "/a.app", "--args", "--info"],
          "the relaunch: a new instance, nothing that starts a game")
}

section("app update: whether the install can start") {
    let rel = parseRelease(releaseJSON()).release!
    func inputs(_ change: (inout UpdateInstallInputs) -> Void = { _ in }) -> UpdateInstallInputs {
        var i = UpdateInstallInputs(current: "1.1.0", release: rel, bundlePath: "/Applications/Dota 2 Launcher.app")
        change(&i)
        return i
    }
    check(updateInstallBlock(inputs()) == nil, "newer, zip, digest, idle, writable: it starts")
    check(updateInstallBlock(inputs { $0.current = "1.2.0" }) == .noNewer && updateInstallBlock(inputs { $0.release = nil }) == .noNewer, "nothing newer")
    check(updateInstallBlock(inputs { $0.release?.zipURL = nil }) == .noZip, "no zip")
    check(updateInstallBlock(inputs { $0.release?.sha256 = nil }) == .noDigest, "no digest: refused")
    check(updateInstallBlock(inputs { $0.viaSteamOption = true }) == .launchOption && updateInstallBlock(inputs { $0.quiet = true }) == .launchOption,
          "never in launch-option mode or with --quiet")
    let translocated = "/private/var/folders/ab/cd/T/AppTranslocation/0F1E2D3C-AAAA-BBBB-CCCC-DDDDEEEEFFFF/d/Dota 2 Launcher.app"
    check(isTranslocated(translocated) && !isTranslocated("/Applications/Dota 2 Launcher.app"), "App Translocation's place")
    check(updateInstallBlock(inputs { $0.bundlePath = translocated }) == .translocated, "never from a translocated place")
    check(updateInstallBlock(inputs { $0.readOnlyVolume = true }) == .readOnly, "never from a read-only volume")
    check(updateInstallBlock(inputs { $0.bundlePath = "/Applications/.Dota 2 Launcher.previous.app" }) == .previousCopy, "never from the kept previous copy")
    check(updateInstallBlock(inputs { $0.parentWritable = false }) == .notWritable("/Applications") &&
          updateInstallBlock(inputs { $0.bundleWritable = false }) == .notWritable("/Applications/Dota 2 Launcher.app"), "the bundle and its folder must be writable")
    check(updateInstallBlock(inputs { $0.gameRunning = true }) == .game && updateInstallBlock(inputs { $0.launched = true }) == .game, "not while Dota 2 runs or starts")
    check(updateInstallBlock(inputs { $0.busy = true }) == .busy && updateInstallBlock(inputs { $0.stopping = true }) == .busy, "not while other work runs")
    check(updateBlockHelp(.noNewer, page: "p") == nil && updateBlockHelp(.game, page: "p")?.title == "Quit Dota 2 first" &&
          updateBlockHelp(.noDigest, page: "p")?.linkURL == "p" && updateBlockHelp(.notWritable("/x"), page: "p")?.intro == "/x cannot be written by this user." &&
          updateBlockHelp(.translocated, page: "p")?.steps.count == 3, "the sheets")
    let paths = updatePaths(bundle: "/Applications/Dota 2 Launcher.app")
    check(paths.previous == "/Applications/.Dota 2 Launcher.previous.app" && paths.previousOld == "/Applications/.Dota 2 Launcher.previous-old.app" &&
          paths.unpackNextToApp == "/Applications/.Dota 2 Launcher.update", "the kept previous version and the folders next to the app")
}

/// A zip's central directory and end record (no file data: the reader needs none), entries of (name, Unix mode, size).
func zipBytes(_ entries: [(String, Int, Int)], host: UInt8 = 3, padding: Int = 30) -> Data {
    var d = Data(repeating: 0, count: padding)
    func u16(_ v: Int) { d.append(UInt8(v & 0xff)); d.append(UInt8((v >> 8) & 0xff)) }
    func u32(_ v: Int) { u16(v & 0xffff); u16((v >> 16) & 0xffff) }
    let start = d.count
    for (name, mode, size) in entries {
        let n = Data(name.utf8)
        u32(0x0201_4b50); d.append(30); d.append(host); u16(20); u16(0); u16(0); u16(0); u16(0); u32(0); u32(size); u32(size)
        u16(n.count); u16(0); u16(0); u16(0); u16(0); u32(mode << 16); u32(0); d.append(n)
    }
    let size = d.count - start
    u32(0x0605_4b50); u16(0); u16(0); u16(entries.count); u16(entries.count); u32(size); u32(start); u16(0)
    return d
}

section("app update: the zip's entries before unpacking") {
    let top = "Dota 2 Launcher.app"
    let good: [(String, Int, Int)] = [("Dota 2 Launcher.app/", 0o40755, 0), ("Dota 2 Launcher.app/Contents/", 0o40755, 0),
                                      ("Dota 2 Launcher.app/Contents/Info.plist", 0o100644, 900),
                                      ("Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher", 0o100755, 5_000_000)]
    let entries = zipCentralDirectory(zipBytes(good))
    check(entries?.count == 4 && entries?[0].isDirectory == true && entries?[3].bytes == 5_000_000 && entries?.contains { $0.isLink } == false,
          "names, folders and sizes from the central directory")
    check(entries.map { zipEntriesProblem($0, top: top) } == .some(nil), "an app's zip passes")
    check(zipCentralDirectory(Data("PK not a zip".utf8)) == nil && zipCentralDirectory(Data()) == nil, "no end record: not a zip")
    var cut = zipBytes(good)
    cut.removeSubrange(40..<60)
    check(zipCentralDirectory(cut) == nil, "a damaged directory: not a zip")
    func problem(_ list: [(String, Int, Int)]) -> String? { zipCentralDirectory(zipBytes(list)).map { zipEntriesProblem($0, top: top) } ?? "unreadable" }
    for hostile in ["../evil", "Dota 2 Launcher.app/../../evil", "/etc/evil", "Dota 2 Launcher.app/./x", "Dota 2 Launcher.app//x",
                    "Dota 2 Launcher.app\\..\\x", "Other.app/Contents/x", "__MACOSX/Dota 2 Launcher.app/._x", "Dota 2 Launcher.app.evil/x"] {
        check(problem(good + [(hostile, 0o100644, 1)]) != nil, "a hostile entry is refused: \(hostile)")
    }
    check(problem([("Dota 2 Launcher.app/", 0o40755, 0), ("Dota 2 Launcher.app/Contents/l", 0o120755, 4),
                   ("Dota 2 Launcher.app/Contents/l/x", 0o100644, 1)])?.contains("symbolic link") == true, "nothing under a symbolic link")
    check(problem([("Dota 2 Launcher.app", 0o120755, 4)]) != nil, "the app itself as a symbolic link")
    check(problem([("Dota 2 Launcher.app/", 0o40755, 0), ("Dota 2 Launcher.app/Contents/l", 0o120755, 4)]) == nil, "a symbolic link alone is fine (codesign checks it)")
    check(zipEntriesProblem([], top: top) == "the zip is empty", "an empty zip")
    check(zipEntriesProblem([ZipEntry(name: "Dota 2 Launcher.app/x", bytes: 2_000_000_000), ZipEntry(name: "Dota 2 Launcher.app/y", bytes: 2_000_000_000)],
                            top: top)?.contains("more than") == true, "too large unpacked")
}

section("app update: the unpacked app before anything is moved") {
    let top = "Dota 2 Launcher.app"
    let info: [String: Any] = ["CFBundleIdentifier": "io.github.vprodan.dota-2-launcher", "CFBundleShortVersionString": "1.2.0", "CFBundleExecutable": "Dota2Launcher"]
    func problem(_ i: [String: Any]? = info, items: [String] = ["Dota 2 Launcher.app"], signature: Bool = true, release: String = "1.2.0",
                 current: String = "1.1.0", exists: Bool = true) -> String? {
        unpackedAppProblem(topItems: items, top: top, info: i, bundleID: "io.github.vprodan.dota-2-launcher", release: release, current: current,
                           signatureOK: signature, executableExists: { _ in exists })
    }
    check(problem() == nil, "the release's app passes")
    check(problem(items: ["Dota 2 Launcher.app", "Other.app"]) != nil && problem(items: []) != nil && problem(items: ["x.app"]) != nil, "exactly one Dota 2 Launcher.app")
    check(problem(signature: false) == "the new app's signature does not verify", "its signature")
    var other = info
    other["CFBundleIdentifier"] = "com.example.other"
    check(problem(other)?.contains("another app") == true, "another bundle identifier")
    check(problem(release: "1.3.0")?.contains("not 1.3.0") == true, "a version other than the release's")
    var older = info
    older["CFBundleShortVersionString"] = "1.0.9"
    check(problem(older, release: "1.0.9")?.contains("not newer") == true, "an older version")
    check(problem(nil) != nil, "no Info.plist")
    check(problem(exists: false) == "the new app's program is missing", "its program missing")
    var traversal = info
    traversal["CFBundleExecutable"] = "../../bin/sh"
    check(problem(traversal) == "the new app's program is missing", "a program name with a path")
}

section("small screen: lines and a visible scroll bar only when the sections scroll") {
    check(sectionsOverflow(content: 1000, shown: sectionsShownHeight(content: 1000, screen: 900, fixed: 400)), "a short screen: they scroll")
    check(!sectionsOverflow(content: 600, shown: sectionsShownHeight(content: 600, screen: 1400, fixed: 400)) &&
          !sectionsOverflow(content: 600, shown: sectionsShownHeight(content: 600, screen: nil, fixed: 400)), "room enough, or no screen known: as before")
}

section("app update: flags") {
    check(LaunchFlags.parse(["--preview", "--preview-update", "available"])["--preview-update"] == "available", "the row's preview state")
    check(LaunchFlags.parse(["--preview-update", "never"]).error != nil, "only with --preview")
    let test = LaunchFlags.parse(["--data", "d", "--update-from", "r.json", "z.zip", "fail-swap"])
    check(test.rest == ["--update-from", "r.json", "z.zip", "fail-swap"] && test["--data"] == "d", "the install test keeps its arguments")
    check(LaunchFlags.commands.contains("--update-check") && LaunchFlags.parse(["--update-check"]).rest == ["--update-check"], "--update-check is a command")
    check(LaunchFlags.parse(["--after-update"]).rest == ["--after-update"] && !LaunchFlags.parse(["--after-update"]).any, "--after-update reaches the window")
}

print(failures == 0 ? "all \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
