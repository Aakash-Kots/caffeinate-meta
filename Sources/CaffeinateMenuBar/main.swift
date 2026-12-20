import AppKit

// caffeinate-meta's menu-bar app. Shows what's keeping the Mac awake, and starts
// the bundled service if none is running.
//
//   caffeinate-meta-menubar                      normal use (LSUIElement: no Dock icon)
//   caffeinate-meta-menubar --self-test <dir>    drive the real menu against the real
//                                                service, write report.json and
//                                                screenshots to <dir>, then quit
//   caffeinate-meta-menubar --record-demo <dir>  walk through the menu against an
//                                                isolated service, saving frames
//                                                of the app's own windows to <dir>

let arguments = CommandLine.arguments
func directoryArgument(_ flag: String) -> URL? {
    arguments.firstIndex(of: flag).map { index in
        let path = index + 1 < arguments.count ? arguments[index + 1] : FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
let selfTestDirectory = directoryArgument("--self-test")
let recordDirectory = directoryArgument("--record-demo")

let app = NSApplication.shared
let delegate = AppDelegate(selfTestDirectory: selfTestDirectory, recordDirectory: recordDirectory)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
