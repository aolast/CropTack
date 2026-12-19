import AppKit
import Security
#if canImport(Sparkle)
import Sparkle
#endif

enum SignedCode {
    static func checked(_ url: URL, requirement: SecRequirement? = nil) throws -> SecStaticCode {
        let strict = SecCSFlags(rawValue:kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        var code: SecStaticCode?
        guard url.isFileURL, try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,
              SecStaticCodeCreateWithPath(url as CFURL,SecCSFlags(rawValue:0),&code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code,strict,requirement) == errSecSuccess else { throw LocalUpdate.Failure.invalid }
        return code
    }
}

enum LocalUpdate {
    enum Failure: Error { case invalid, swap }
    struct Version: Sendable {
        let build: Int
        let name: String
    }

    // Pre-release installations retain their existing components and update directory.
    static func folder(for identifier: String?) -> URL {
        let product: String
        if let identifier, identifier.hasPrefix("org.croptack.CropTack.Dev.") {
            product = identifier
        } else {
            product = identifier?.hasSuffix(".Snapin") == true ? "Snapin" : "CropTack"
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(product, isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    static var folder: URL { folder(for: Bundle.main.bundleIdentifier) }

    // Compare against the installed app's designated requirement, never just its bundle ID.
    static func verify(_ url: URL, against installed: URL) throws -> Version {
        let old = try SignedCode.checked(installed)
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(old,SecCSFlags(rawValue:0),&requirement) == errSecSuccess,
              let requirement else { throw Failure.invalid }
        _ = try SignedCode.checked(url,requirement:requirement)
        let bytes = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let identifier = Bundle(url: installed)?.bundleIdentifier, !identifier.isEmpty,
              let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier,
              let executable = info["CFBundleExecutable"] as? String,
              let build = Int(info["CFBundleVersion"] as? String ?? ""),
              executable == "CropTack" || (build <= 26 && executable == "Snapin"),
              let name = info["CFBundleShortVersionString"] as? String else { throw Failure.invalid }
        return Version(build: build, name: name)
    }

    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.swap }
    }

    static func stage(_ url: URL, for installed: URL, version: Version) throws -> URL {
        let fm = FileManager.default
        let staging = installed.deletingLastPathComponent().appendingPathComponent(".croptack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let copy = staging.appendingPathComponent("CropTack.app")
            try fm.copyItem(at: url, to: copy)
            let actual = try verify(copy, against: installed)
            guard actual.build == version.build, actual.name == version.name else { throw Failure.invalid }
            return copy
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

@MainActor
final class Updates: NSObject {
    private(set) var checking = false
    var changed: () -> Void = {}
    private(set) var available: String?
    private var report: (() -> String)?
    var detail: String {
        if checking { return L10n.checkingUpdate }
        if let report { return report() }
        if let available { return L10n.availableUpdate(available) }
        return L10n.folderDetail(Bundle.main.bundleURL.lastPathComponent)
    }
    private var schedule: Task<Void, Never>?
    var ready: () -> Bool = { false }
    var suspend: () -> Void = {}
    var restore: () -> Void = {}
    #if canImport(Sparkle)
    private lazy var remote = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    var canCheck: Bool { remote.updater.canCheckForUpdates }
    #endif
    var automatic: Bool {
        get {
            #if canImport(Sparkle)
            remote.updater.automaticallyChecksForUpdates
            #else
            !UserDefaults.standard.bool(forKey: "disableUpdateCheck")
            #endif
        }
        set {
            #if canImport(Sparkle)
            remote.updater.automaticallyChecksForUpdates = newValue
            #else
            UserDefaults.standard.set(!newValue, forKey: "disableUpdateCheck")
            start()
            #endif
        }
    }
    func start() {
        #if canImport(Sparkle)
        // Preserve an explicit opt-out from the local updater, without resetting future choices.
        let prefs = UserDefaults.standard
        if prefs.object(forKey: "SUEnableAutomaticChecks") == nil && prefs.bool(forKey: "disableUpdateCheck") {
            prefs.set(false, forKey: "SUEnableAutomaticChecks")
        }
        remote.startUpdater()
        #else
        schedule?.cancel()
        guard automatic else { return }
        schedule = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(8))
                while !Task.isCancelled {
                    self?.check(manual: false)
                    try await Task.sleep(for: .seconds(86400), tolerance: .seconds(120))
                }
            } catch {}
        }
        #endif
    }

    func reveal() {
        do {
            try FileManager.default.createDirectory(at: LocalUpdate.folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(LocalUpdate.folder)
        } catch {
            let reason = error.localizedDescription
            report = { L10n.updateFailure(reason) }
            changed()
            PinFeedback.notify(L10n.updateFailure(reason), kind: .error)
        }
    }

    func check(manual: Bool = true, install: Bool = false) {
        guard !checking else { return }
        #if canImport(Sparkle)
        if manual { remote.checkForUpdates(nil) }
        #else
        let installed = Bundle.main.bundleURL
        let candidate = LocalUpdate.folder.appendingPathComponent(installed.lastPathComponent)
        report = nil
        available = nil
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            if manual { report = { L10n.currentVersion } }
            changed()
            return
        }
        checking = true
        if manual { changed() }
        Task { [self] in
            defer { checking = false; changed() }
            do {
                let version = try await Task.detached(priority: .utility) {
                    try LocalUpdate.verify(candidate, against: installed)
                }.value
                guard let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""),
                      version.build > build else {
                    if manual { report = { L10n.currentVersion } }
                    return
                }
                available = version.name
                guard manual && install else { return }
                guard ready() else { report = { L10n.updateBusy }; return }
                let prompt = NSAlert()
                prompt.messageText = L10n.updateFound(version.name)
                prompt.informativeText = L10n.updateInfo
                prompt.addButton(withTitle: L10n.installUpdate)
                prompt.addButton(withTitle: L10n.later)
                NSApp.activate()
                guard prompt.runModal() == .alertFirstButtonReturn else { return }
                let copy = try await Task.detached(priority: .userInitiated) {
                    try LocalUpdate.stage(candidate, for: installed, version: version)
                }.value
                let temporary = copy.deletingLastPathComponent()
                guard ready() else {
                    try? FileManager.default.removeItem(at: temporary)
                    report = { L10n.updateBusy }
                    return
                }
                suspend()
                do {
                    try LocalUpdate.swap(copy, installed)
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    do {
                        _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: config)
                    } catch {
                        try LocalUpdate.swap(copy, installed)
                        throw error
                    }
                    try? FileManager.default.trashItem(at: temporary, resultingItemURL: nil)
                    NSApp.terminate(nil)
                } catch {
                    restore()
                    throw error
                }
            } catch LocalUpdate.Failure.invalid {
                available = nil
                report = { L10n.badUpdate }
            } catch {
                let reason = error.localizedDescription
                report = { L10n.updateFailure(reason) }
            }
        }
        #endif
    }
}

#if canImport(Sparkle)
extension Updates: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    // Background checks announce the version in the menu. A click brings Sparkle forward.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        available = update.displayVersionString
        changed()
    }

    func standardUserDriverWillFinishUpdateSession() {
        available = nil
        changed()
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard ready() else {
            PinFeedback.notify(L10n.updateBusy, kind: .warning)
            return false
        }
        return true
    }
}
#endif
