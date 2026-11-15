import AppKit
import Darwin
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

    /// Result of asking the shell to go to a folder.
    enum ChangeResult { case changed, busy, missing }

    /// Takes the shell to `path`. Clears whatever is typed at the prompt first (Control-U) so the command
    /// is clean, and does nothing while a program is running in the shell, where the text would go to
    /// that program instead.
    func changeDirectory(to path: String) -> ChangeResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        startIfNeeded()
        guard !hasRunningProgram else { return .busy }
        view.send(txt: "\u{15}cd \(Self.shellQuoted(path))\r")
        return .changed
    }

    /// The folder the shell is in now, read from the system (the shell itself need not report it).
    var currentDirectory: String? {
        guard isRunning, let pid = shellPid else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    private var shellPid: pid_t? {
        let pid = view.process.shellPid
        return pid > 0 ? pid : nil
    }

    /// True while a program other than the shell owns the terminal (an editor, a build, `ssh`). Background
    /// helpers started by your shell setup don't count: only the foreground process group matters.
    private var hasRunningProgram: Bool {
        guard let pid = shellPid else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        // e_tpgid: the terminal's foreground process group. The shell leads its own group at the prompt.
        return info.e_tpgid != 0 && info.e_tpgid != info.pbi_pgid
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
