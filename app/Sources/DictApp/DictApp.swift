import SwiftUI
import AppKit
import Foundation

@main
struct DictApp: App {
    init() {
        HotKey.install()
    }

    var body: some Scene {
        WindowGroup("DictApp") {
            ContentView()
        }
        .defaultSize(width: 1040, height: 640)
        .commands {
            ReadingModeCommands()
        }

        Settings {
            SettingsView()
        }

        MenuBarExtra("DictApp", systemImage: "character.book.closed") {
            Button("検索パレットを開く　⌃⌥K") {
                PaletteController.shared.show()
            }
            Button("DictApp を開く") {
                NSApp.activate(ignoringOtherApps: true)
            }
            if SelectionReader.isTrusted {
                Text("選択テキストで引く: 有効")
            } else {
                Button("アクセシビリティ許可を開く（選択テキストで引く）") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Divider()
            Button("終了") {
                NSApp.terminate(nil)
            }
        }
    }
}

struct ReadingModeCommands: Commands {
    @AppStorage("readingMode") private var readingMode = false

    var body: some Commands {
        CommandMenu("表示") {
            Button("読書モード") {
                readingMode.toggle()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }
}
