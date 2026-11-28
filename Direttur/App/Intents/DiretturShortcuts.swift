import AppIntents

/// The phrases Spotlight and Siri offer without any setup. Everything else is in the Shortcuts app's
/// action list under Direttur. Every phrase has to contain the application name.
struct DiretturShortcuts: AppShortcutsProvider {

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GrabTextIntent(),
            phrases: ["Grab text with \(.applicationName)", "Read text on screen with \(.applicationName)"],
            shortTitle: "Grab Text",
            systemImageName: "text.viewfinder")
        AppShortcut(
            intent: TogglePauseIntent(change: .toggle),
            phrases: ["Pause or resume \(.applicationName)", "Toggle \(.applicationName)"],
            shortTitle: "Toggle Pause",
            systemImageName: "pause.circle")
        AppShortcut(
            intent: RunStripActionIntent(action: .toggleOverview),
            phrases: ["Show the window overview in \(.applicationName)", "Window overview with \(.applicationName)"],
            shortTitle: "Window Overview",
            systemImageName: "rectangle.3.group")
        AppShortcut(
            intent: RunWindowActionIntent(action: .leftHalf),
            phrases: ["Snap window to the left half with \(.applicationName)", "Left half with \(.applicationName)"],
            shortTitle: "Left Half",
            systemImageName: "rectangle.lefthalf.filled")
    }
}
