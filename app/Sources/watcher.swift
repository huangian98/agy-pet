import AppKit
import Foundation

func resolveProjectRoot() -> URL {
    let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    var dir = execURL.deletingLastPathComponent()
    for _ in 0..<5 {
        let candidate = dir.appendingPathComponent("assets/gemini/actions.json")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return dir
        }
        dir = dir.deletingLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
}

final class AntigravityWatcher: NSObject, NSApplicationDelegate {
    private let petBinaryURL: URL
    private var petProcess: Process?

    override init() {
        let root = resolveProjectRoot()
        self.petBinaryURL = root.appendingPathComponent("build/AgyPet")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.prohibited)

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(appDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(appDidTerminate(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )

        if isAntigravityRunning() {
            ensurePetRunning()
        }
    }

    private func isAntigravity(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        if app.bundleURL?.lastPathComponent == "Antigravity.app" { return true }
        if app.localizedName == "Antigravity" { return true }
        if app.bundleIdentifier == "com.google.antigravity" { return true }
        return false
    }

    private func isAntigravityRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { isAntigravity($0) }
    }

    private func isPetRunning() -> Bool {
        if let proc = petProcess, proc.isRunning {
            return true
        }
        return NSWorkspace.shared.runningApplications.contains {
            $0.executableURL?.lastPathComponent == "AgyPet"
        }
    }

    private func ensurePetRunning() {
        guard !isPetRunning() else { return }
        guard FileManager.default.isExecutableFile(atPath: petBinaryURL.path) else { return }

        let proc = Process()
        proc.executableURL = petBinaryURL
        proc.currentDirectoryURL = petBinaryURL.deletingLastPathComponent().deletingLastPathComponent()
        do {
            try proc.run()
            petProcess = proc
        } catch {
            fputs("Failed to launch AgyPet: \(error)\n", stderr)
        }
    }

    private func stopPet() {
        if let proc = petProcess, proc.isRunning {
            proc.terminate()
            petProcess = nil
        }
        for app in NSWorkspace.shared.runningApplications where app.executableURL?.lastPathComponent == "AgyPet" {
            app.terminate()
        }
    }

    @objc private func appDidLaunch(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if isAntigravity(app) {
            ensurePetRunning()
        }
    }

    @objc private func appDidTerminate(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if isAntigravity(app) && !isAntigravityRunning() {
            stopPet()
        }
    }
}

let app = NSApplication.shared
let watcher = AntigravityWatcher()
app.delegate = watcher
app.run()
