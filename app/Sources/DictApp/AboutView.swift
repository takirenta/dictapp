import SwiftUI
import AppKit
import Foundation

struct AboutView: View {
    private var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private var buildVersion: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)

            Text("DictApp")
                .font(.title2.bold())

            Text("バージョン \(shortVersion)（\(buildVersion)）")
                .font(.callout)
                .foregroundStyle(.secondary)

            Text("EPWING / MDict 辞書ビューア（macOS）")
                .font(.body)
                .multilineTextAlignment(.center)

            Text("クレジット: EB Library (libeb) — Motoyuki Kasahara (BSD-3-Clause) ／ wodix (MIT)")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Link("GitHub リポジトリ", destination: URL(string: "https://github.com/takirenta/dictapp")!)
                .font(.callout)
        }
        .padding(24)
        .frame(width: 320)
    }
}

enum UpdateChecker {
    private static let currentVersion: String = {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }()

    static func check() {
        let url = URL(string: "https://api.github.com/repos/takirenta/dictapp/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DictApp", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                DispatchQueue.main.async {
                    showAlert(message: "確認できませんでした: \(error.localizedDescription)")
                }
                return
            }

            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String
            else {
                DispatchQueue.main.async {
                    showAlert(message: "確認できませんでした: 不正なレスポンス")
                }
                return
            }

            let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:))
            let latest = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName

            DispatchQueue.main.async {
                if latest == currentVersion {
                    showAlert(message: "最新です（\(tagName)）")
                } else {
                    showUpdateAlert(tagName: tagName, url: htmlURL)
                }
            }
        }.resume()
    }

    private static func showAlert(message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func showUpdateAlert(tagName: String, url: URL?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "新しい版があります: \(tagName)"
        alert.addButton(withTitle: "開く")
        alert.addButton(withTitle: "閉じる")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn, let url {
            NSWorkspace.shared.open(url)
        }
    }
}
