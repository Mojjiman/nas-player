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
            Section("로그 (최근 \(min(log.lines.count, AppConfig.visibleLogLines))줄)") {
                ForEach(Array(log.lines.suffix(AppConfig.visibleLogLines).reversed().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("진단")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("복사") { UIPasteboard.general.string = log.lines.joined(separator: "\n") }
        }
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }
}
