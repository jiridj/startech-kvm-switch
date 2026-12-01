import AppKit
import Foundation

/// Silent Stream Deck launcher (LSUIElement).
/// Self-contained: runs Contents/MacOS/kvm-switch next to this agent.
/// No osascript (avoids extra TCC prompts). Logs to ~/Library/Logs/kvm-switch.log.

private let logURL: URL = {
    let logs = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs", isDirectory: true)
    try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    return logs.appendingPathComponent("kvm-switch.log")
}()

private func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: logURL)
        }
    }
}

private func appBundleURL() -> URL {
    var url = Bundle.main.bundleURL
    if url.pathExtension == "app" {
        return url
    }
    url = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    while url.pathExtension != "app" && url.path != "/" {
        url = url.deletingLastPathComponent()
    }
    return url
}

private func kvmBinaryURL() -> URL {
    // Embedded next to the agent: kvm-switch.app/Contents/MacOS/kvm-switch
    let embedded = appBundleURL().appendingPathComponent("Contents/MacOS/kvm-switch")
    if FileManager.default.isExecutableFile(atPath: embedded.path) {
        return embedded
    }
    // Dev fallback: ../bin/kvm-switch beside the .app
    return appBundleURL()
        .deletingLastPathComponent()
        .appendingPathComponent("bin/kvm-switch")
}

private func runKvmSwitch(arguments: [String]) -> (Int32, String) {
    let binary = kvmBinaryURL()
    log("exec \(binary.path) \(arguments.joined(separator: " "))")
    guard FileManager.default.isExecutableFile(atPath: binary.path) else {
        log("binary missing at \(binary.path)")
        return (4, "Missing kvm-switch binary — run make")
    }

    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    let errPipe = Pipe()
    let outPipe = Pipe()
    process.standardError = errPipe
    process.standardOutput = outPipe
    do {
        try process.run()
        process.waitUntilExit()
    } catch {
        log("spawn failed: \(error.localizedDescription)")
        return (4, error.localizedDescription)
    }

    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let combined = String(data: outData + errData, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    log("exit=\(process.terminationStatus) output=\(combined)")
    return (process.terminationStatus, combined)
}

private func lastLine(_ output: String) -> String {
    output.split(separator: "\n").last.map(String.init) ?? output
}

// Prove the app launched even when UI notifications are blocked.
NSSound.beep()
log("agent start")

var (status, output) = runKvmSwitch(arguments: ["--wait", "--timeout", "6"])

if status == 2 || status == 1 {
    log("retry after status \(status)")
    Thread.sleep(forTimeInterval: 0.5)
    (status, output) = runKvmSwitch(arguments: ["--wait", "--timeout", "6"])
}

if status == 0 {
    // Two beeps = success
    NSSound.beep()
    Thread.sleep(forTimeInterval: 0.12)
    NSSound.beep()
    log("success")
} else {
    // Low system sound path: three quick beeps = failure
    NSSound.beep()
    Thread.sleep(forTimeInterval: 0.08)
    NSSound.beep()
    Thread.sleep(forTimeInterval: 0.08)
    NSSound.beep()
    log("failure: \(lastLine(output))")
}

Thread.sleep(forTimeInterval: 0.15)
exit(status)
