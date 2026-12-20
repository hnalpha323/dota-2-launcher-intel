// The app's own updates: the check (GitHub's latest release of the repository, once a day with "Update Automatically" on
// in the app menu, on by default, or on its Check for Updates...; AppUpdateMenu, until 2026-12-02 the "Updates" group of
// Advanced settings), a line in the main part of the window while a newer version is known (with Install and What's
// new), and the install on the user's click and confirmation: the zip is
// downloaded into the data folder's update/, checked (size and SHA-256 against the API's digest, its entries before
// unpacking, then the unpacked app: one Dota 2 Launcher.app, its signature, bundle identifier, version, program), put in
// place of the running bundle (the running one is kept beside it as ".<name>.previous.app" until the next update) and
// opened; the old process quits.
// Trust: the app is not notarized and has no developer identity, so an update is trusted through the HTTPS connection to
// github.com (api.github.com for the record, github.com and its asset storage for the download), the repository's
// ownership, the digest the same API gives, and the checks above. Files the app downloads itself are not quarantined,
// so the new version opens without Gatekeeper's prompt; the app adds or removes no quarantine attribute.
// Requests: GET only, a User-Agent of "Dota2Launcher/<version>" and a fixed Accept-Language ("en", in place of the one
// URLSession would send from the user's languages); no cookies, cache, credentials or anything about the user or the Mac.
// The decisions and texts are pure functions in Help.swift (tested by `make -C src test`); this file does the work.
// Never in launch-option mode, with --quiet, while other work runs or while Dota 2 runs; nothing is written into the Dota
// install or Steam's folders, and the app's path stays the same, so Steam's launch option keeps working.
import Cocoa
import CryptoKit

let updateDir = dataDir.appendingPathComponent("update")
let updateRecordFile = updateDir.appendingPathComponent("latest.json")
let updateAPI = URL(string: "https://api.github.com/repos/\(updateRepository)/releases/latest")!
let updateUserAgent = "Dota2Launcher/\(appVersion)"
extension Notification.Name { static let appUpdateChanged = Notification.Name("Dota2LauncherAppUpdateChanged") }

// MARK: - The window's state of updates

final class AppUpdater {
    static let shared = AppUpdater()
    /// What the last check found (update/latest.json), or the preview's sample.
    private(set) var record: AppUpdateRecord?
    private(set) var checking = false
    /// The version being installed (the row's status), while its job runs; the one put in place by this run of the app.
    var installing: String?
    var installedVersion: String?
    weak var launcher: Launcher?
    private var timer: Timer?
    /// --preview-update <state> in --preview: sample values, no network.
    let previewState: String? = previewMode ? launchFlags["--preview-update"] : nil

    private init() {
        UserDefaults.standard.register(defaults: [updateCheckKey: updateCheckDefault])
        record = previewState != nil ? AppUpdater.previewRecord(previewState!) : readUpdateRecord()
        if previewState == "installing" { installing = record?.release?.version }
    }

    /// The window is built: the first look a few seconds later, then every half hour (the app stays open after Play), each
    /// time checking only when due (updateCheckDue). Nothing in the preview.
    func attach(_ launcher: Launcher) {
        self.launcher = launcher
        guard appUpdatesEnabled, !previewMode, timer == nil else { return } // Intel port: never
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.checkIfDue() }
    }

    func checkIfDue() {
        guard let l = launcher, !checking else { return }
        guard updateCheckDue(setting: UserDefaults.standard.bool(forKey: updateCheckKey), viaSteamOption: l.viaSteamOption, quiet: l.quiet,
                             preview: previewMode, record: record, now: Date()) else { return }
        check()
    }

    /// One check off the main thread (Check for Updates..., or due); the result is kept and shown. `then`: on the main
    /// thread once this check has ended (not called when a check already runs).
    func check(then: (() -> Void)? = nil) {
        guard appUpdatesEnabled, !checking, !previewMode else { return } // Intel port: never
        checking = true
        changed()
        let previous = record
        DispatchQueue.global(qos: .utility).async {
            let found = fetchLatestRelease()
            let stored = storeCheck(previous, found)
            DispatchQueue.main.async {
                self.record = stored
                self.checking = false
                self.changed()
                then?()
            }
        }
    }

    /// The menu and the window's line follow (the window's refresh posts nothing while work runs, so this posts itself).
    func changed() {
        launcher?.updateWarnings()
        AppUpdateMenu.shared.update()
        NotificationCenter.default.post(name: .appUpdateChanged, object: nil)
    }

    /// The preview's records: the latest; a newer one available; a failed check (after an earlier successful one); none.
    static func previewRecord(_ state: String) -> AppUpdateRecord? {
        let now = Date()
        let newer = sampleNewerVersion(appVersion)
        let available = ReleaseInfo(version: newer, tag: "v" + newer, page: "https://github.com/\(updateRepository)/releases/tag/v\(newer)",
                                    zipName: "Dota2Launcher-\(newer).zip",
                                    zipURL: "https://github.com/\(updateRepository)/releases/download/v\(newer)/Dota2Launcher-\(newer).zip",
                                    zipBytes: 76_547_009, sha256: String(repeating: "0", count: 64))
        let latest = ReleaseInfo(version: appVersion, tag: "v" + appVersion, page: "https://github.com/\(updateRepository)/releases/tag/v\(appVersion)")
        switch state {
        case "available", "installing": return AppUpdateRecord(checked: now.addingTimeInterval(-300), release: available, releaseChecked: now.addingTimeInterval(-300))
        case "failed": return AppUpdateRecord(checked: now.addingTimeInterval(-1800), failure: "offline", release: latest, releaseChecked: now.addingTimeInterval(-90_000))
        case "never": return nil
        default: return AppUpdateRecord(checked: now.addingTimeInterval(-7200), release: latest, releaseChecked: now.addingTimeInterval(-7200))
        }
    }
}

/// A version one minor step above `v` (the preview's sample of a newer release).
func sampleNewerVersion(_ v: String) -> String {
    guard let n = parseAppVersion(v) else { return "9.9.0" }
    return "\(n[0]).\(n[1] + 1).0"
}

func readUpdateRecord() -> AppUpdateRecord? { updateRecordParse(try? Data(contentsOf: updateRecordFile)) }

/// Keeps the check's result in update/latest.json and logs it; returns the new record.
func storeCheck(_ previous: AppUpdateRecord?, _ found: (release: ReleaseInfo?, failure: String?)) -> AppUpdateRecord {
    let record = updateRecordAfterCheck(previous, found: found.release, failure: found.failure, now: Date())
    try? fm.createDirectory(at: updateDir, withIntermediateDirectories: true)
    try? updateRecordData(record).write(to: updateRecordFile, options: .atomic)
    if let failure = found.failure { log("update check failed: \(failure)") }
    else if let r = found.release {
        log("update check: latest \(r.version), this \(appVersion)\(r.zipURL == nil ? ", no zip" : r.sha256 == nil ? ", no digest" : "")")
    }
    return record
}

/// The window's line while a newer version is known, with what its links do: "Install" (the gate and the confirmation)
/// and "What's new" (the release page) (main.swift, updateWarnings).
func appUpdateMainLine() -> (text: String, open: (() -> Void)?, install: (() -> Void)?)? {
    guard appUpdatesEnabled else { return nil } // Intel port: no update line
    let record = AppUpdater.shared.record
    guard AppUpdater.shared.installing == nil else { return nil } // the bar and the text line say it then
    guard let text = updateMainLine(record, current: appVersion), let rel = newerRelease(record, current: appVersion) else { return nil }
    let installed = AppUpdater.shared.installedVersion == rel.version // in place already: it opens next time
    return (text, { openReleasePage(rel.page) },
            installed ? nil : { if let l = AppUpdater.shared.launcher { AppUpdateFeature.installClicked(l) } })
}

func openReleasePage(_ page: String) {
    let checked = releasePageURL(page, repository: updateRepository)
    if previewMode { AppUpdater.shared.launcher?.detail.stringValue = "Preview: \"What's new\" would open \(checked)."; return }
    if let url = URL(string: checked) { NSWorkspace.shared.open(url) }
}

// MARK: - Requests

/// The session's delegate: redirects only to the allowed hosts (updateRedirectAllowed), status 200 only, at most `limit`
/// bytes, the body kept in memory or written to `file`.
private final class UpdateRequest: NSObject, URLSessionDataDelegate {
    let api: Bool, limit: Int
    let file: FileHandle?
    var data = Data()
    var received = 0
    var failure: String?
    var status = 0
    let done = DispatchSemaphore(value: 0)
    var onProgress: ((Int) -> Void)?

    init(api: Bool, limit: Int, file: FileHandle?) { self.api = api; self.limit = limit; self.file = file }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard updateRedirectAllowed(request.url, api: api) else {
            failure = "github.com redirected to another host (\(request.url?.host ?? "none"))"
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            failure = status == 404 ? "no release is published" : status == 403 || status == 429
                ? "github.com refused: too many checks from this address" : "github.com answered HTTP \(status)"
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(limit) { failure = "the answer is larger than expected"; completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        received += chunk.count
        guard received <= limit else { failure = "the answer is larger than expected"; dataTask.cancel(); return }
        if let file = file {
            do { try file.write(contentsOf: chunk) } catch { failure = "the download could not be written (\(error.localizedDescription))"; dataTask.cancel(); return }
        } else { data.append(chunk) }
        onProgress?(received)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil, let error = error { failure = networkFailureText(error) }
        done.signal()
    }
}

/// A short reason for a failed request (the row's "could not check (...)", the install's failure).
func networkFailureText(_ error: Error) -> String {
    guard let e = error as? URLError else {
        let ns = error as NSError // a connection refused below URLSession (a firewall, a sandbox): POSIX errors
        return ns.domain == NSPOSIXErrorDomain ? "github.com could not be reached (\(String(cString: strerror(Int32(ns.code)))))" : ns.localizedDescription
    }
    switch e.code {
    case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: return "offline"
    case .timedOut: return "timed out"
    case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return "github.com could not be reached"
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
         .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired: return "the secure connection to github.com failed"
    case .cancelled: return "stopped"
    default: return e.localizedDescription
    }
}

/// One GET with the session's fixed headers; waits on this thread. `stopped` is asked every quarter second (the install:
/// Skip, Quit, Dota appearing); the request is cancelled then.
private func runRequest(_ url: URL, _ request: UpdateRequest, timeout: TimeInterval, resource: TimeInterval,
                        stopped: () -> Bool = { false }) {
    let config = URLSessionConfiguration.ephemeral
    config.httpAdditionalHeaders = ["User-Agent": updateUserAgent, "Accept-Language": "en"]
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = resource
    config.waitsForConnectivity = false
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    let session = URLSession(configuration: config, delegate: request, delegateQueue: queue)
    var get = URLRequest(url: url)
    get.httpMethod = "GET"
    get.setValue(updateUserAgent, forHTTPHeaderField: "User-Agent")
    let task = session.dataTask(with: get)
    task.resume()
    while request.done.wait(timeout: .now() + 0.25) == .timedOut {
        if stopped() { queue.addOperation { request.failure = request.failure ?? "stopped" }; task.cancel() }
    }
    session.finishTasksAndInvalidate()
}

/// GET the latest release (15 s, at most 2 MB): the parsed release, or why there is none.
func fetchLatestRelease() -> (release: ReleaseInfo?, failure: String?) {
    guard appUpdatesEnabled else { return (nil, appUpdatesOffText) } // Intel port: no request is ever made
    let request = UpdateRequest(api: true, limit: 2_000_000, file: nil)
    runRequest(updateAPI, request, timeout: 15, resource: 30)
    if let failure = request.failure { return (nil, failure) }
    let parsed = parseRelease(request.data)
    return (parsed.release, parsed.problem)
}

// MARK: - The install

/// Where the zip comes from: GitHub (the window), or a local file (--update-from, tests only).
enum UpdateSource { case download(URL), local(URL) }

/// Downloads, checks, unpacks, verifies and puts the release in place of `bundle`, on this thread (a row job). nil: done,
/// the new version is at `bundle` and the running one at ".<name>.previous.app" beside it; else the failure, with
/// nothing changed or the running version put back (the text says which). The zip and the unpacked folder are removed
/// in every case. `failSwap` (tests only) makes the second move of the swap fail, to show that the old app goes back.
func installUpdate(_ rel: ReleaseInfo, source: UpdateSource, bundle: URL, failSwap: Bool = false,
                   progress: @escaping (RebuildProgress) -> Void) -> String? {
    guard appUpdatesEnabled else { return appUpdatesOffText } // Intel port: nothing is ever installed over this app
    guard let name = rel.zipName, let expected = rel.zipBytes, let digest = rel.sha256 else { return "the release has no zip with a digest" }
    func interrupted() -> String? { Work.stopped ? "stopped" : isRunning("dota2") ? "Dota 2 is running" : nil }
    if let stop = interrupted() { return stop }
    let paths = updatePaths(bundle: bundle.path)
    let parent = bundle.deletingLastPathComponent()
    do { try fm.createDirectory(at: updateDir, withIntermediateDirectories: true) } catch {
        return "the update folder could not be made (\(error.localizedDescription)); nothing was changed"
    }
    // the unpacked app must be on the bundle's volume (the swap is two renames): in update/ when the data folder is there,
    // else in a hidden folder next to the app
    let unpack = sameVolume(updateDir, parent) ? updateDir.appendingPathComponent("unpacked") : URL(fileURLWithPath: paths.unpackNextToApp)
    let zip = updateDir.appendingPathComponent(name), partial = updateDir.appendingPathComponent(name + ".partial")
    func cleanUp() { for url in [zip, partial, unpack] { try? fm.removeItem(at: url) } }
    cleanUp() // a run that was cut before
    defer { cleanUp() }
    log("update: installing \(rel.version) over \(appVersion) at \(bundle.path)")

    // 1. the zip, with the bar
    let unchanged = "; nothing was changed"
    progress(.measured(downloadText(version: rel.version, done: 0, total: expected), 0))
    var lastShown = Date.distantPast
    let show: (Int) -> Void = { done in
        guard Date().timeIntervalSince(lastShown) > 0.2 || done >= expected else { return }
        lastShown = Date()
        progress(.measured(downloadText(version: rel.version, done: done, total: expected), 0.85 * Double(done) / Double(max(expected, 1))))
    }
    if let failure = fetchZip(source, to: partial, limit: expected, progress: show) {
        return failure == "stopped" || failure == "Dota 2 is running" ? failure : "the download failed (\(failure))\(unchanged)"
    }
    if let stop = interrupted() { return stop }

    // 2. size and SHA-256 against the API's
    progress(.measured("Checking the download of version \(rel.version)...", 0.87))
    let size = fileSize(partial)
    guard size == expected else { return "the download is \(size) bytes, GitHub says \(expected)\(unchanged)" }
    guard let sha = sha256Hex(partial) else { return "the download could not be read\(unchanged)" }
    guard sha == digest else { return "the download's SHA-256 does not match GitHub's digest\(unchanged)" }
    do { try fm.moveItem(at: partial, to: zip) } catch { return "the download could not be kept (\(error.localizedDescription))\(unchanged)" }

    // 3. its entries, before anything is unpacked
    guard let data = try? Data(contentsOf: zip, options: .alwaysMapped), let entries = zipCentralDirectory(data) else {
        return "the download is not a zip the app can read\(unchanged)"
    }
    if let problem = zipEntriesProblem(entries, top: updateAppFolder) { return problem + unchanged }

    // 4. unpacked (ditto, as `make dist` zipped it)
    progress(.measured("Unpacking version \(rel.version)...", 0.9))
    do { try fm.createDirectory(at: unpack, withIntermediateDirectories: true) } catch {
        return "the unpack folder could not be made (\(error.localizedDescription))\(unchanged)"
    }
    let unzip = run("/usr/bin/ditto", ["-x", "-k", zip.path, unpack.path], work: true)
    if let stop = interrupted() { return stop }
    guard unzip.status == 0 else { return "unpacking failed (\(unzip.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)))\(unchanged)" }

    // 5. the unpacked app, before anything is moved
    progress(.measured("Checking the new app's signature...", 0.94))
    let app = unpack.appendingPathComponent(updateAppFolder)
    let top = ((try? fm.contentsOfDirectory(atPath: unpack.path)) ?? []).sorted()
    let isFolder = (try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map { $0.isDirectory == true && $0.isSymbolicLink != true } ?? false
    let signature = top == [updateAppFolder] && isFolder ? run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], work: true) : (status: Int32(1), output: "")
    if let stop = interrupted() { return stop }
    if signature.status != 0 && !signature.output.isEmpty { log("update: codesign: \(signature.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))") }
    let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    if let problem = unpackedAppProblem(topItems: isFolder ? top : top.map { $0 == updateAppFolder ? "\($0) (not a folder)" : $0 }, top: updateAppFolder,
                                        info: info, bundleID: Bundle.main.bundleIdentifier ?? "", release: rel.version, current: appVersion,
                                        signatureOK: signature.status == 0,
                                        executableExists: { fm.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\($0)").path) }) {
        return problem + unchanged
    }

    // 6. the swap: a file step (Quit waits for it, Skip cannot cut it)
    if let stop = interrupted() { return stop }
    progress(.measured("Putting version \(rel.version) in place...", 0.98))
    let failure = Work.fileStep { swapInNewApp(app, bundle: bundle, paths: paths, failSwap: failSwap) }
    log(failure.map { "update: \($0)" } ?? "update: \(rel.version) is in place at \(bundle.path); \(appVersion) kept at \(paths.previous)")
    return failure
}

/// The zip into `file`: GitHub's download (30 s without data, 30 min at most) or a local copy, at most `limit` bytes.
private func fetchZip(_ source: UpdateSource, to file: URL, limit: Int, progress: @escaping (Int) -> Void) -> String? {
    guard fm.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
        return "\(file.path) could not be written"
    }
    defer { try? handle.close() }
    switch source {
    case .download(let url):
        let request = UpdateRequest(api: false, limit: limit, file: handle)
        request.onProgress = progress
        // Dota appearing stops the work through Work.stop (the window's game watcher, stopWorkWhenGameAppears without one)
        runRequest(url, request, timeout: 30, resource: 1800, stopped: { Work.stopped })
        if Work.stopped { return "stopped" }
        return request.failure
    case .local(let url): // tests: the same path with a local file in place of the download
        guard let input = try? FileHandle(forReadingFrom: url) else { return "\(url.path) cannot be read" }
        defer { try? input.close() }
        var done = 0
        while true {
            if Work.stopped { return "stopped" }
            guard let chunk = try? input.read(upToCount: 4 << 20), !chunk.isEmpty else { break }
            done += chunk.count
            if done > limit { return "the file is larger than the release says" }
            do { try handle.write(contentsOf: chunk) } catch { return "the copy could not be written (\(error.localizedDescription))" }
            progress(done)
        }
        return nil
    }
}

/// The SHA-256 of a file in lowercase hex, read in pieces.
func sha256Hex(_ url: URL) -> String? {
    guard let input = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? input.close() }
    var hasher = SHA256()
    while true {
        let chunk: Data?
        do { chunk = try input.read(upToCount: 4 << 20) } catch { return nil }
        guard let data = chunk, !data.isEmpty else { break } // nil or empty: the end
        hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Two renames on one volume: the running bundle to ".<name>.previous.app" (an older kept one waits at
/// ".<name>.previous-old.app" and is removed only after success), then the new app into the bundle's path. When the
/// second fails, the running bundle goes back (and the older kept one). nil: done.
func swapInNewApp(_ new: URL, bundle: URL, paths: (previous: String, previousOld: String, unpackNextToApp: String), failSwap: Bool) -> String? {
    func reason() -> String { let code = errno; return String(cString: strerror(code)) }
    let current = bundle.path
    try? fm.removeItem(atPath: paths.previousOld) // left by a swap that was cut
    let hadPrevious = fm.fileExists(atPath: paths.previous)
    if hadPrevious && rename(paths.previous, paths.previousOld) != 0 {
        return "the kept previous version could not be set aside (\(reason())); nothing was changed"
    }
    if rename(current, paths.previous) != 0 {
        let code = errno, why = reason(), denied = code == EPERM || code == EACCES
        if hadPrevious { _ = rename(paths.previousOld, paths.previous) }
        return "the running app could not be moved aside (\(why))" +
            (denied ? "; macOS may need Dota 2 Launcher allowed under System Settings > Privacy & Security > App Management" : "") +
            "; nothing was changed"
    }
    let moved: Int32
    if failSwap { errno = EIO; moved = -1 } else { moved = rename(new.path, current) }
    if moved != 0 {
        let why = failSwap ? "a failure made by the test" : reason()
        if rename(paths.previous, current) == 0 {
            if hadPrevious { _ = rename(paths.previousOld, paths.previous) }
            return "the new version could not be put in place (\(why)); the previous version was put back"
        }
        return "the new version could not be put in place (\(why)), and the previous version could not be put back: it is at " +
            "\(paths.previous); in Terminal: mv '\(paths.previous)' '\(current)'"
    }
    if hadPrevious { try? fm.removeItem(atPath: paths.previousOld) }
    return nil
}

/// What the install gate needs from the running bundle's place.
func installInputs(release: ReleaseInfo?, busy: Bool, stopping: Bool, gameRunning: Bool, launched: Bool, viaSteamOption: Bool,
                   quiet: Bool, bundle: URL = Bundle.main.bundleURL) -> UpdateInstallInputs {
    let parent = bundle.deletingLastPathComponent()
    let readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
    return UpdateInstallInputs(current: appVersion, release: release, busy: busy, stopping: stopping, gameRunning: gameRunning,
                               launched: launched, viaSteamOption: viaSteamOption, quiet: quiet, bundlePath: bundle.path,
                               bundleWritable: access(bundle.path, W_OK) == 0, parentWritable: access(parent.path, W_OK) == 0,
                               readOnlyVolume: readOnly)
}

// MARK: - The app menu and the install

/// The app menu's update items (owner, 2026-12-02; until then the "Updates" group in Advanced settings): "Check for
/// Updates..." (checks now; then the install's confirmation when a newer version is known, else a sheet that says up to
/// date or why the check failed), "Update Automatically" (the daily check, key `updateCheck`) and a greyed status line.
/// The window's line while a newer version is known keeps its "Install" and "What's new" links (main.swift).
final class AppUpdateMenu: NSObject, NSMenuDelegate {
    static let shared = AppUpdateMenu()
    private weak var launcher: Launcher?
    private let check = NSMenuItem(title: checkForUpdatesTitle, action: #selector(checkChosen(_:)), keyEquivalent: "")
    private let automatic = NSMenuItem(title: updateAutomaticallyTitle, action: #selector(automaticChosen(_:)), keyEquivalent: "")
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    /// Adds the items to the app menu after About (its delegate updates them each time it opens) and starts the daily check.
    func install(in menu: NSMenu, at index: Int, launcher: Launcher) {
        self.launcher = launcher
        guard appUpdatesEnabled else { return } // Intel port: no update items in the app menu
        AppUpdater.shared.attach(launcher)
        for item in [check, automatic] { item.target = self }
        automatic.toolTip = updateCheckTip
        status.isEnabled = false
        for (offset, item) in [check, automatic, status].enumerated() { menu.insertItem(item, at: index + offset) }
        menu.autoenablesItems = false
        menu.delegate = self
        update()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { update() }

    func update() {
        let updater = AppUpdater.shared
        let state = updateMenuState(updater.record, current: appVersion, checking: updater.checking, installing: updater.installing,
                                    stopping: launcher?.stopping != nil, setting: UserDefaults.standard.bool(forKey: updateCheckKey), now: Date())
        check.isEnabled = state.checkEnabled
        automatic.state = state.automatic ? .on : .off
        automatic.isEnabled = true
        status.title = state.status
    }

    @objc func checkChosen(_ sender: Any?) {
        guard let launcher = launcher else { return }
        let updater = AppUpdater.shared
        func answer() {
            if let help = updateCheckResultHelp(updater.record, current: appVersion, now: Date()) { showHelp(help, on: launcher.window) }
            else { AppUpdateFeature.installClicked(launcher) } // the gate, then the confirmation (it shows the window first)
        }
        if previewMode { answer(); return } // no network: the preview's record answers
        updater.check { answer() }
    }

    @objc func automaticChosen(_ sender: Any?) {
        if previewMode { launcher?.detail.stringValue = "Preview: the setting is inert; nothing is saved."; return }
        let on = !UserDefaults.standard.bool(forKey: updateCheckKey)
        UserDefaults.standard.set(on, forKey: updateCheckKey)
        log("update check: automatic check turned \(on ? "on" : "off") in the app menu")
        update()
        if on { AppUpdater.shared.checkIfDue() }
    }
}

/// The install (Install in the window's line, or after Check for Updates...), its preview states and sheets.
final class AppUpdateFeature {
    static func gate(_ launcher: Launcher) -> UpdateBlock? {
        updateInstallBlock(installInputs(release: AppUpdater.shared.record?.release, busy: launcher.busy, stopping: launcher.stopping != nil,
                                         gameRunning: launcher.gameRunning || (!previewMode && isRunning("dota2")), launched: launcher.launched,
                                         viaSteamOption: launcher.viaSteamOption, quiet: launcher.quiet))
    }

    /// Install <version>: the gate (a sheet says what to do first), the confirmation, then the install as the window's
    /// work; on success the new version is opened and this one quits.
    static func installClicked(_ launcher: Launcher) {
        guard appUpdatesEnabled, launcher.stopping == nil, AppUpdater.shared.installing == nil,
              let rel = newerRelease(AppUpdater.shared.record, current: appVersion) else { return }
        if let block = gate(launcher), !(previewMode && block != .noNewer) {
            if let help = updateBlockHelp(block, page: rel.page) { showHelp(help, on: launcher.window) }
            return
        }
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
        showConfirm(updateConfirmation(rel, current: appVersion, folder: folder), on: launcher.window) {
            if previewMode { launcher.detail.stringValue = "Preview: \"Install\" is inert; nothing is downloaded."; return }
            // the sheet was up a while: checked again
            if let block = gate(launcher) {
                if let help = updateBlockHelp(block, page: rel.page) { showHelp(help, on: launcher.window) }
                return
            }
            guard let zip = rel.zipURL.flatMap(URL.init(string:)) else { return }
            let bundle = Bundle.main.bundleURL
            log("update: install of \(rel.version) asked for in the window")
            AppUpdater.shared.installing = rel.version
            AppUpdater.shared.changed()
            launcher.startJob(RowJob(title: "Downloading version \(rel.version)...",
                                     run: { progress in
                                         let failure = installUpdate(rel, source: .download(zip), bundle: bundle, progress: progress)
                                         if failure == nil { DispatchQueue.main.async { AppUpdater.shared.installedVersion = rel.version } }
                                         return failure
                                     },
                                     notice: { failure, _ in updateInstallNotice(failure: failure, version: rel.version) },
                                     finished: { failure in
                                         AppUpdater.shared.installing = nil
                                         AppUpdater.shared.changed()
                                         guard failure == nil else {
                                             // Skip and play during the swap (a file step, never cut): the new version is in place
                                             // and opens next time; this one goes on with the game
                                             if AppUpdater.shared.installedVersion == rel.version { log("update: \(rel.version) is in place; it opens next time") }
                                             return
                                         }
                                         relaunchAfterUpdate(bundle, version: rel.version, launcher: launcher)
                                     }))
            // Skip and play or Quit end the job without `finished`: the row must not stay "installing"
            if !launcher.busy { AppUpdater.shared.installing = nil; AppUpdater.shared.changed() }
        }
    }

    /// The new version opens (a new instance; `--after-update`: no automatic start, it says what was installed) and this
    /// one quits. When it cannot be opened, this one stays and says so.
    static func relaunchAfterUpdate(_ bundle: URL, version: String, launcher: Launcher) {
        let opened = run("/usr/bin/open", relaunchArguments(app: bundle.path, extra: ["--after-update"]))
        guard opened.status == 0 else {
            log("update: opening \(bundle.path) failed: \(opened.output.trimmingCharacters(in: .whitespacesAndNewlines))")
            launcher.notice = "Version \(version) is installed; quit and open Dota 2 Launcher again to use it."
            launcher.refresh()
            return
        }
        log("update: opened \(version); this copy (\(appVersion)) quits")
        NSApp.terminate(nil)
    }

    /// --preview-help update | updatemove: the confirmation of Install with the sample newer version, or the sheet when the
    /// app runs from a translocated place.
    static func previewSheet(_ which: String, launcher: Launcher) {
        let rel = newerRelease(AppUpdater.previewRecord("available"), current: appVersion)!
        if which == "updatemove" { if let help = updateBlockHelp(.translocated, page: rel.page) { showHelp(help, on: launcher.window) }; return }
        showConfirm(updateConfirmation(rel, current: appVersion, folder: "/Applications"), on: launcher.window) {
            launcher.detail.stringValue = "Preview: \"Install\" is inert; nothing is downloaded."
        }
    }

    /// --preview-update installing: the window as while the zip downloads (40 %), inert.
    static func preview(_ which: String, launcher: Launcher) {
        guard which == "installing", let rel = AppUpdater.shared.record?.release, let bytes = rel.zipBytes else { return }
        launcher.busy = true
        launcher.refresh()
        launcher.showStep(.measured(downloadText(version: rel.version, done: bytes * 4 / 10, total: bytes), 0.4))
        AppUpdater.shared.changed()
    }
}

// MARK: - Without a window

/// --update-check: this version, the latest release and whether the window could install it (exit 0 also offline).
/// --update-from <release.json> <zip> [fail-swap] (tests only, with --data, never for a bundle in /Applications): the
/// window's install with a local zip and a release record in the API's form, then the new version opened as the window
/// opens it, with --info and the folder flags, its output shown.
func appUpdateCommand(_ action: String, _ arguments: [String]) -> Never {
    guard appUpdatesEnabled else { print(appUpdatesOffText); exit(action == "--update-check" ? 0 : 2) } // Intel port
    switch action {
    case "--update-check":
        print("current: \(appVersion)")
        let found = fetchLatestRelease()
        let record = storeCheck(readUpdateRecord(), found)
        if let failure = found.failure {
            print("latest: could not check (\(failure))")
        }
        if let r = found.release ?? record.release {
            let kept = found.release == nil ? " (kept from the check of \(record.releaseChecked.map { ISO8601DateFormatter().string(from: $0) } ?? "?"))" : ""
            print("latest\(kept): \(r.version), \(r.page)")
            print("zip: " + (r.zipName.map { "\($0), \(r.zipBytes ?? 0) bytes, sha256 \(r.sha256 ?? "none given")" } ?? "none on github.com for this version"))
        }
        let block = updateInstallBlock(installInputs(release: record.release, busy: false, stopping: false, gameRunning: isRunning("dota2"),
                                                     launched: false, viaSteamOption: false, quiet: false))
        print("install: " + (block.map { "not possible: \(updateBlockText($0))" }
                             ?? "possible in the window (Install \(record.release?.version ?? "") in its line, or the app menu's Check for Updates...)"))
        exit(0)
    case "--update-from":
        guard launchFlags["--data"] != nil else { print("--update-from is a test: give --data <scratch folder> too"); exit(2) }
        let bundle = Bundle.main.bundleURL
        guard !realPath(bundle).hasPrefix("/Applications/") else { print("--update-from never replaces an app in /Applications"); exit(2) }
        guard arguments.count >= 2, let json = try? Data(contentsOf: URL(fileURLWithPath: arguments[0])) else {
            print("usage: Dota2Launcher --data <dir> --update-from <release.json> <zip> [fail-swap]"); exit(2)
        }
        let parsed = parseRelease(json)
        guard let rel = parsed.release else { print("release: \(parsed.problem ?? "?")"); exit(1) }
        print("release: \(rel.version), zip \(rel.zipName ?? "none") \(rel.zipBytes ?? 0) bytes, sha256 \(rel.sha256 ?? "none")")
        if let block = updateInstallBlock(installInputs(release: rel, busy: false, stopping: false, gameRunning: isRunning("dota2"),
                                                        launched: false, viaSteamOption: false, quiet: false, bundle: bundle)) {
            print("refused before the download: \(updateBlockText(block))"); exit(1)
        }
        stopWorkWhenGameAppears()
        var lastTenth = -1
        let failure = installUpdate(rel, source: .local(URL(fileURLWithPath: arguments[1])), bundle: bundle,
                                    failSwap: arguments.dropFirst(2).contains("fail-swap")) { step in
            guard case .measured(let text, let fraction) = step else { return }
            if fraction >= 0.86 || Int(fraction * 10) != lastTenth { print(text); lastTenth = Int(fraction * 10) }
        }
        print(updateInstallNotice(failure: failure, version: rel.version))
        guard failure == nil else { exit(1) }
        let out = dataDir.appendingPathComponent("relaunch-test.txt")
        try? fm.removeItem(at: out)
        let flags = launchFlags.folders.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
        let opened = run("/usr/bin/open", relaunchArguments(app: bundle.path, extra: ["--after-update"] + flags + ["--info"], stdout: out.path))
        print("relaunched (open exit \(opened.status)): " + ((try? String(contentsOf: out, encoding: .utf8)) ?? "no output").split(separator: "\n").prefix(1).joined())
        exit(0)
    default:
        exit(2)
    }
}
