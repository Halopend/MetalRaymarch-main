// NSOpenPanel grants access to this process, so stage the file here rather
// than returning a protected path for Python to try opening again.
import AppKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("Usage: authorize-scene.swift SOURCE STAGING_FILE")
}
let source = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let staged = URL(fileURLWithPath: CommandLine.arguments[2])
guard ["thresh", "threshx", "threshscene", "threshmp"].contains(source.pathExtension.lowercased()) else {
    fail("Select a Threshold scene file.")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = NSOpenPanel()
panel.title = "Add to Threshold Examples"
panel.message = "macOS requires your permission to read this scene. Select “\(source.lastPathComponent)” to add it to the bundled examples."
panel.prompt = "Allow and Add"
panel.canChooseFiles = true
panel.canChooseDirectories = false
panel.allowsMultipleSelection = false
panel.directoryURL = source.deletingLastPathComponent()
panel.nameFieldStringValue = source.lastPathComponent
app.activate(ignoringOtherApps: true)
guard panel.runModal() == .OK, let selected = panel.url else {
    exit(2)
}
// Never import a different selection under the originally requested filename.
guard selected.standardizedFileURL == source else {
    fail("Please run the action again and select \(source.lastPathComponent). No scene was added.")
}

let scoped = selected.startAccessingSecurityScopedResource()
defer {
    if scoped { selected.stopAccessingSecurityScopedResource() }
}
do {
    let values = try selected.resourceValues(forKeys: [.isRegularFileKey])
    guard values.isRegularFile == true else {
        fail("The selected item is not a regular scene file.")
    }
    // copyItem refuses to replace an existing staging file.
    try FileManager.default.copyItem(at: selected, to: staged)
} catch {
    fail("macOS could not read the selected scene: \(error.localizedDescription)")
}
