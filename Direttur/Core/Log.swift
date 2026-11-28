import os

/// Unified logging. Shows up in Console.app (filter by subsystem `com.jacquesx.Direttur`)
/// for installed builds, where `print` output goes nowhere.
enum Log {
    private static let subsystem = "com.jacquesx.Direttur"

    static let input = Logger(subsystem: subsystem, category: "input")
    static let windows = Logger(subsystem: subsystem, category: "windows")
    static let strip = Logger(subsystem: subsystem, category: "strip")
    static let config = Logger(subsystem: subsystem, category: "config")
    static let migration = Logger(subsystem: subsystem, category: "migration")
    static let links = Logger(subsystem: subsystem, category: "links")
    static let intents = Logger(subsystem: subsystem, category: "intents")
}
