import SwiftUI

struct BackupView: View {
    @EnvironmentObject private var backups: BackupStore
    @State private var isPicking = false

    var body: some View {
        Form {
            Section {
                Toggle("NAS에 자동으로 백업", isOn: $backups.usesNAS)
                if backups.usesNAS {
                    if let name = backups.nasPlaceName {
                        LabeledContent("위치", value: name)
                        BackupStateRow(target: .nas)
                    } else {
                        Text("NAS 폴더를 추가하면 시작합니다.").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("NAS")
            }
            Section {
                if backups.hasFolder {
                    LabeledContent("폴더", value: backups.folderName ?? "열 수 없음")
                    BackupStateRow(target: .folder)
                    Button("다른 폴더 고르기", systemImage: "folder") { isPicking = true }
                    Button("이 폴더에는 그만 백업", role: .destructive) { backups.forgetFolder() }
                } else {
                    Button("폴더 고르기", systemImage: "icloud") { isPicking = true }
                }
            } header: {
                Text("iCloud Drive 또는 다른 폴더")
            } footer: {
                Text("iCloud Drive에서 폴더를 한 번 고르면 그 뒤로는 자동으로 백업합니다.")
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): backups.use(folder: url)
                case .failure(let error): backups.note = "폴더를 고르지 못했습니다: \(error.localizedDescription)"
                }
            }
            Section {
                Button("지금 백업", systemImage: "arrow.up.doc") { Task { await backups.backUp(isAsked: true) } }
                    .disabled(backups.isRunning || (!backups.hasFolder && (!backups.usesNAS || backups.nasPlaceName == nil)))
                NavigationLink { BackupListView() } label: {
                    Label("백업에서 되살리기", systemImage: "clock.arrow.circlepath")
                }
            } footer: {
                Text("""
                    태그, 시청 기록, NAS 폴더 목록, 고른 폴더 그림, 재생 설정을 담습니다. 비밀번호와 API 키는 담지 않습니다.
                    바뀐 것이 있는 날마다 파일이 하나씩 생기고, 앱이 지난 백업을 지우지는 않습니다.
                    """)
            }
        }
        .navigationTitle("백업")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// When it was last saved, or why not.
struct BackupStateRow: View {
    let target: BackupStore.Target
    @EnvironmentObject private var backups: BackupStore

    var body: some View {
        LabeledContent("마지막 백업") {
            if backups.isRunning {
                ProgressView()
            } else if let done = backups.done[target.rawValue] {
                Text("\(done.date.formatted(date: .abbreviated, time: .shortened)) · 태그 \(done.tagCount)개")
            } else {
                Text("아직 없음")
            }
        }
        if let problem = backups.problems[target] {
            Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
    }
}

private struct BackupListView: View {
    @EnvironmentObject private var backups: BackupStore
    @State private var found: [BackupStore.Found]?
    @State private var opening: String?
    @State private var chosen: Backup?

    var body: some View {
        List(found ?? []) { one in
            Button { open(one) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(one.name.day).foregroundStyle(.primary)
                        Text(one.place.name).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if opening == one.id { ProgressView() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(opening != nil)
        }
        .overlay {
            if found == nil {
                ProgressView()
            } else if found?.isEmpty == true {
                ContentUnavailableView("백업이 없습니다", systemImage: "clock.arrow.circlepath")
            }
        }
        .navigationTitle("백업에서 되살리기")
        .navigationBarTitleDisplayMode(.inline)
        .task { if found == nil { found = await backups.all() } }
        .restoreQuestion($chosen, no: "취소") { backup, isWanted in if isWanted { backups.restore(backup) } }
    }

    private func open(_ one: BackupStore.Found) {
        opening = one.id
        Task {
            chosen = await backups.open(one)
            opening = nil
        }
    }
}

extension View {
    /// Asks before a backup is brought back.
    func restoreQuestion(
        _ backup: Binding<Backup?>, title: String = "이 백업을 되살릴까요?", no: String,
        answer: @escaping (Backup, Bool) -> Void
    ) -> some View {
        alert(
            title, isPresented: Binding(get: { backup.wrappedValue != nil }, set: { if !$0 { backup.wrappedValue = nil } }),
            presenting: backup.wrappedValue
        ) { found in
            Button("되살리기") { answer(found, true) }
            Button(no, role: .cancel) { answer(found, false) }
        } message: { found in
            Text("""
                \(found.madeAt.formatted(date: .long, time: .shortened))
                태그 \(found.tags.tagCount)개, 시청 기록 \(found.history.videos.count)개, NAS 폴더 \(found.nas.folders.count)개

                지금 있는 것은 그대로 두고 없는 것만 더합니다.
                """)
        }
    }
}
