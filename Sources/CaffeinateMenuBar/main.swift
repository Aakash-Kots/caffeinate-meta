import AppKit

// caffeinate-meta's menu-bar app. Shows what's keeping the Mac awake, and starts
// the bundled service if none is running.
//
//   caffeinate-meta-menubar                      normal use (LSUIElement: no Dock icon)
//   caffeinate-meta-menubar --self-test <dir>    drive the real menu against the real
//                                                service, write report.json and
//                                                screenshots to <dir>, then quit

let arguments = CommandLine.arguments
let selfTestDirectory: URL? = arguments.firstIndex(of: "--self-test").map { index in
    let path = index + 1 < arguments.count ? arguments[index + 1] : FileManager.default.currentDirectoryPath
    return URL(fileURLWithPath: path, isDirectory: true)
}

let app = NSApplication.shared
let delegate = AppDelegate(selfTestDirectory: selfTestDirectory)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
