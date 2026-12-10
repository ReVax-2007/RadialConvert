import os

/// Unified-logging channels. Read with:
/// log show --last 1h --predicate 'subsystem == "com.radialconvert.app"'
/// File names and partial-batch details are private (shown as <private> unless a logging profile
/// allows them); actions and error messages are public so a report is useful, though an error
/// message can name the file it is about.
enum Log {
    static let conversion = Logger(subsystem: "com.radialconvert.app", category: "conversion")
    static let app = Logger(subsystem: "com.radialconvert.app", category: "app")
}
