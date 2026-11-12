import AppKit
import SwiftTerm

/// The shell behind the shelf's Terminal tab. One session for as long as Conductor runs: closing the
/// shelf only hides it, so you come back to the same shell. If the shell exits, the next time the
/// tab is shown starts a new one.
@MainActor
final class ShelfTerminal: NSObject, LocalProcessTerminalViewDelegate {

    /// The terminal's title (set by the shell or the program running in it), for the tray header.
    var onTitleChange: (@MainActor (String) -> Void)?

    private(set) lazy var view: LocalProcessTerminalView = makeView()
    private var isRunning = false

    /// Starts the shell the first time, or again after it exited.
    func startIfNeeded() {
        guard !isRunning else { return }
        let shell = Self.loginShell
        var environment = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        environment.append("SHELL=\(shell)")
        environment.append("TERM_PROGRAM=Conductor")
        // A login shell runs path_helper and your profile, which build the full PATH from this.
        environment.append("PATH=/usr/bin:/bin:/usr/sbin:/sbin")
        view.startProcess(executable: shell, args: ["-l"], environment: environment,
                          execName: nil, currentDirectory: NSHomeDirectory())
        isRunning = true
    }

    /// Types dropped files into the shell: their paths, quoted, at the prompt. A single folder becomes
    /// `cd <folder>` and runs, so dropping a folder takes you there.
    func insert(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        startIfNeeded()
        if urls.count == 1, (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            view.send(txt: "cd \(Self.shellQuoted(urls[0].path))\r")
        } else {
            view.send(txt: urls.map { Self.shellQuoted($0.path) }.joined(separator: " ") + " ")
        }
    }

    /// Types text into the shell as if pasted (no Return).
    func insert(text: String) {
        startIfNeeded()
        view.send(txt: text)
    }

    /// Single-quotes a path for the shell, so spaces and special characters survive.
    nonisolated static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A fresh session: ends the shell, clears the screen and scrollback, and starts a new shell.
    func restart() {
        terminate()
        view.feed(text: "\u{1b}c")      // full terminal reset (RIS)
        onTitleChange?("")
        startIfNeeded()
    }

    /// Ends the shell (when Conductor quits).
    func terminate() {
        guard isRunning else { return }
        view.terminate()
        isRunning = false
    }

    /// Your login shell from the user database (GUI apps don't always have $SHELL), else zsh.
    private nonisolated static var loginShell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    private func makeView() -> LocalProcessTerminalView {
        let terminal = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 300))
        terminal.processDelegate = self
        terminal.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.nativeBackgroundColor = NSColor(white: 0.07, alpha: 1)
        terminal.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
        terminal.caretColor = .systemGreen
        // Option types special characters (like Terminal.app's default) instead of acting as Meta.
        terminal.optionAsMetaKey = false
        return terminal
    }

    // MARK: - LocalProcessTerminalViewDelegate

    // SwiftTerm may call these from outside the main actor, so they hop over to it.

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.onTitleChange?(title) }
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.isRunning = false
            self.view.feed(text: "\r\n[Shell ended. A new one starts the next time you open the terminal.]\r\n")
            self.onTitleChange?("")
        }
    }
}
