import AgentSwitchKit
import SwiftUI

// 设置 › Storage (user #1032): what this phone keeps of the Mac's — files opened, the pages' last copies, temporary
// files — how big each is, and cleared at once; each read again from the Mac when it is needed. No footer explains a
// row (docs/design-rules.md §5.2).

struct StorageView: View {
    @State private var sizes: [PhoneStorage.Part: Int64] = [:]
    @State private var confirming = false
    @State private var clearing = false

    var body: some View {
        LookForm {
            Section {
                ForEach(PhoneStorage.Part.allCases, id: \.self) { part in
                    LabeledContent(Self.title(part)) { size(sizes[part]) }
                }
            } header: {
                SectionLabel("This iPhone")
            }
            Section {
                Button("Clear Caches…", role: .destructive) { confirming = true }
                    .disabled(clearing || total == 0)
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
        .confirmationDialog("清除这台 iPhone 上的缓存？", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear \(FileSize.short(total))", role: .destructive) { Task { await clear() } }
        } message: {
            Text("打开过的文件和页面副本会删掉，用到时再从 Mac 读取。")
        }
    }

    static func title(_ part: PhoneStorage.Part) -> String {
        switch part {
        case .files: "Opened Files"
        case .pages: "Offline Pages"
        case .temporary: "Temporary Files"
        }
    }

    private var total: Int64 { sizes.values.reduce(0, +) }

    @ViewBuilder private func size(_ bytes: Int64?) -> some View {
        if let bytes { Text(FileSize.short(bytes)).mono(13).foregroundStyle(.secondary) } else { BrailleSpinner(color: .secondary) }
    }

    private func measure() async {
        #if DEBUG
        if DemoRooms.isDemo, sizes.isEmpty { sizes = [.files: 19_293_798, .pages: 2_202_009, .temporary: 655_360]; return }
        #endif
        sizes = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: PhoneStorage.Part.allCases.map { ($0, PhoneStorage.bytes(PhoneStorage.folders($0))) })
        }.value
    }

    private func clear() async {
        clearing = true
        defer { clearing = false }
        await Task.detached(priority: .userInitiated) {
            PhoneStorage.clear(PhoneStorage.Part.allCases.flatMap { PhoneStorage.folders($0) })
        }.value
        // The rooms' pictures held small in memory go too: drawn again as their rows show.
        RoomFileStore.shared.forgetPictures()
        #if DEBUG
        if DemoRooms.isDemo { sizes = [.files: 0, .pages: 0, .temporary: 0]; return }
        #endif
        await measure()
    }
}
