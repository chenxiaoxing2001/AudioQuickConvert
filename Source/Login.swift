import AppKit

// The login item launches the app without opening the main window.
let host=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
if !NSRunningApplication.runningApplications(withBundleIdentifier:"local.cxx2001.AudioQuickConvert").isEmpty {exit(0)}
let config=NSWorkspace.OpenConfiguration()
config.arguments=["--background"]
config.activates=false
config.addsToRecentItems=false
NSWorkspace.shared.openApplication(at:host,configuration:config){ app,error in
    exit(app == nil ? 1:0)
}
RunLoop.main.run()
