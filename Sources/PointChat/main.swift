import AppKit

// With arguments the program answers in the terminal and exits (see CLI.swift); without, it is
// the menu bar app. A program starts on the main thread, which is what the window code expects.
MainActor.assumeIsolated {
    if let code = CLI.run(Array(CommandLine.arguments.dropFirst())) {
        exit(code)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
