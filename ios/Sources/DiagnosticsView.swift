import MobileVLCKit
import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @ObservedObject private var log = AppLog.shared

    var body: some View {
        List {
            Section("버전") {
                LabeledContent("앱", value: Self.appVersion)
                LabeledContent("libVLC", value: VLCLibrary.shared().version)
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
            }
            section("앱 로그", log.lines)
            section("지난 실행", log.earlier)
            section("VLC 로그", log.vlcLines)
        }
        .navigationTitle("진단")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("복사") { 
                UIPasteboard.general.string = (log.earlier + ["--- 이번 실행"] + log.lines + ["--- VLC"] + log.vlcLines)
                    .joined(separator: "\n")
            }
        }
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        Section("\(title) (최근 \(min(lines.count, AppConfig.visibleLogLines))줄)") {
            ForEach(Array(lines.suffix(AppConfig.visibleLogLines).reversed().enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
            }
        }
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }
}
