import SwiftUI
import AppKit
import Foundation

@main
struct DictApp: App {
    @Environment(\.openWindow) private var openWindow

    init() {
        Migration.runIfNeeded()
        HotKey.install()
    }

    var body: some Scene {
        Window("Quirel", id: "main") {
            ContentView()
        }
        .defaultSize(width: 1040, height: 640)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Quirel について") {
                    openWindow(id: "about")
                }
            }
            CommandGroup(after: .appInfo) {
                Button("アップデートを確認…") {
                    UpdateChecker.check()
                }
            }
            CommandGroup(replacing: .help) {
                Button("Quirel ヘルプ") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/takirenta/quirel#readme")!)
                }
            }
            DictFolderCommands()
            SearchCommands()
            ReadingModeCommands()
        }

        Window("Quirel について", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
        }

        Window("辞書の並び順", id: "dictOrder") {
            DictOrderEditorView()
        }
        .defaultSize(width: 560, height: 620)

        MenuBarExtra("Quirel", systemImage: "character.book.closed") {
            Button("検索パレットを開く　⌃⌥K") {
                PaletteController.shared.show()
            }
            Button("Quirel を開く") {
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

extension Notification.Name {
    static let dictAppFocusSearch = Notification.Name("DictAppFocusSearch")
    static let dictAppClearSearch = Notification.Name("DictAppClearSearch")
    static let dictAppNewWord = Notification.Name("DictAppNewWord")
}

struct SearchCommands: Commands {
    var body: some Commands {
        CommandMenu("検索") {
            Button("検索フィールドへ") {
                NotificationCenter.default.post(name: .dictAppFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command])

            Button("検索語を消去") {
                NotificationCenter.default.post(name: .dictAppClearSearch, object: nil)
            }
            .keyboardShortcut(.delete, modifiers: [.command])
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

struct DictFolderCommands: Commands {
    var body: some Commands {
        CommandMenu("辞書") {
            Button("EPWING フォルダを追加…") { DictModel.shared.addEpwingFolder() }
            Button("MDict フォルダを追加…") { DictModel.shared.addMDictFolder() }
            Divider()
            Button("再スキャン") { DictModel.shared.scan() }
            Divider()
            Button("新しい語をユーザー辞書に登録…") {
                NotificationCenter.default.post(name: .dictAppNewWord, object: nil)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
        }
    }
}
