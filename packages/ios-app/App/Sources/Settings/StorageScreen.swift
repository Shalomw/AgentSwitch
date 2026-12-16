import AgentSwitchKit
import SwiftUI

// 设置 › Storage (user #1032, #1035; docs/files-v0.md §17, room-files storage-cleanup-1031-brief.md): what the Mac keeps —
// each room's shared folder (its files picked and deleted on a page of their own), its caches and what nobody owns any
// more, named by the app by each one's key (user #1752: in the app's language, no note under it), each cleared or all of
// a group — and what this phone keeps of the Mac's: files
// opened, the pages' last copies, temporary files, the island's pictures, how big each is, cleared at once. A Mac
// without `/storage` gets a line to update it. No footer explains a row (docs/design-rules.md §5.2).

struct StorageView: View {
    @Environment(AppModel.self) private var model
    @State private var sizes: [PhoneStorage.Part: Int64] = [:]
    @State private var report: StorageReport?
    /// The Mac the report is from (review #1149): its ticket (`RoomsStore.turn`) and the way to it, what a clearing is
    /// sent by — never to a Mac chosen after.
    @State private var from: (ticket: Int, api: AgentSwitchAPI)?
    /// The Mac's service has no `/storage`.
    @State private var older = false
    @State private var problem: String?
    @State private var asking: Ask?
    /// What the last clearing came to: what it freed, what stayed and why.
    @State private var said: [String] = []
    @State private var clearing = false

    enum Ask: Equatable {
        case places([StorageReport.Place])
        case phone
    }

    var body: some View {
        LookForm {
            if !said.isEmpty {
                Section {
                    ForEach(said, id: \.self) { line in Text(line).font(.footnote).foregroundStyle(line == said.first ? Color.primary : Theme.failed) }
                }
            }
            if hasMac { mac }
            Section {
                ForEach(PhoneStorage.Part.allCases, id: \.self) { part in
                    LabeledContent(Self.title(part)) { size(sizes[part]) }
                }
                Button("Clear Caches…", role: .destructive) { asking = .phone }
                    // Not by the disk alone: the rooms' pictures held in memory and the system's URL cache count
                    // nothing here and go too (review #1116).
                    .disabled(clearing)
            } header: {
                SectionLabel("This iPhone")
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        // Back from a room's files, some of them deleted: read again.
        .onAppear { if report != nil { Task { await loadMac() } } }
        // Another Mac: nothing of this one's stays to be cleared.
        .onChange(of: model.profile?.fingerprint) { forgetMac(); Task { await loadMac() } }
        .confirmationDialog(question.title, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible,
                            presenting: asking) { ask in
            Button(goWord(ask), role: .destructive) { Task { await clear(ask) } }
        } message: { _ in
            Text(question.message)
        }
    }

    // MARK: the Mac's

    private var hasMac: Bool {
        #if DEBUG
        if DemoRooms.isDemo { return true }
        #endif
        return model.api != nil
    }

    @ViewBuilder private var mac: some View {
        if let report {
            Section {
                ForEach(report.roomsBySize) { room in
                    NavigationLink(value: SettingsRoute.storageRoom(room, ticket: from?.ticket ?? model.rooms.turn.ticket)) {
                        LabeledContent(room.name) { Text(StorageWords.room(room)).mono(13).foregroundStyle(.secondary) }
                    }
                }
                if report.rooms.isEmpty { Text("No channels.").foregroundStyle(.secondary) }
            } header: {
                SectionLabel("Channels")
            }
            places(report.caches, title: "Mac Caches")
            places(report.orphans, title: "Orphaned")
        } else if older {
            Section { Text(StorageWords.older).font(.footnote).foregroundStyle(.secondary) }
        } else if let problem {
            Section { Text(problem).font(.footnote).foregroundStyle(Theme.failed) }
        } else {
            Section { HStack(spacing: 8) { BrailleSpinner(color: .secondary); Text("Measuring…").foregroundStyle(.secondary) } }
        }
    }

    @ViewBuilder private func places(_ places: [StorageReport.Place], title: String) -> some View {
        if !places.isEmpty {
            let clearable = places.filter { $0.busy == nil && $0.bytes > 0 }
            Section {
                ForEach(places) { place in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(place.name)
                            if let busy = place.busyWords { Text(busy).font(.footnote).foregroundStyle(Theme.waiting) }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(FileSize.short(place.bytes)).mono(13).foregroundStyle(.secondary)
                            Button("Clear") { asking = .places([place]) }
                                .font(.system(size: 15))
                                .buttonStyle(.borderless)
                                .disabled(clearing || place.busy != nil || place.bytes == 0)
                        }
                    }
                }
            } header: {
                HStack {
                    SectionLabel(title)
                    Spacer()
                    Button("Clear All") { asking = .places(clearable) }
                        .font(.system(size: 13, weight: .semibold))
                        .buttonStyle(.borderless)
                        .textCase(nil)
                        .disabled(clearing || clearable.isEmpty)
                }
            }
        }
    }

    // MARK: this phone's

    static func title(_ part: PhoneStorage.Part) -> String {
        switch part {
        case .files: "Opened Files"
        case .pages: "Offline Pages"
        case .temporary: "Temporary Files"
        case .island: "Island Pictures"
        }
    }

    private var phoneTotal: Int64 { sizes.values.reduce(0, +) }

    @ViewBuilder private func size(_ bytes: Int64?) -> some View {
        if let bytes { Text(FileSize.short(bytes)).mono(13).foregroundStyle(.secondary) } else { BrailleSpinner(color: .secondary) }
    }

    // MARK: asking, clearing

    private var question: (title: String, message: String) {
        switch asking {
        case .places(let p)?: StorageWords.clearQuestion(p)
        case .phone?: ("Clear Caches on This iPhone?", "About \(FileSize.short(phoneTotal)) will be freed. Copies of opened files and pages are deleted and read from the Mac again when needed.")
        case nil: ("", "")
        }
    }

    private func goWord(_ ask: Ask) -> String {
        if case .places(let p) = ask { return StorageWords.clearWord(p) }
        return "Clear"
    }

    private func load() async {
        await measurePhone()
        await loadMac()
    }

    private func loadMac() async {
        #if DEBUG
        // The sample screens' figures: nothing real is read nor cleared (review #1115).
        if DemoRooms.isDemo { if report == nil { report = DemoStorage.report }; return }
        #endif
        guard let api = model.api else { return }
        let ticket = model.rooms.turn.ticket
        // What is shown is another Mac's: not kept while this one is read.
        if let from, from.ticket != ticket { forgetMac() }
        do {
            let got = try await api.storage()
            guard model.rooms.turn.isNow(ticket) else { return }
            report = got
            from = (ticket, api)
            problem = nil
            older = false
        } catch APIError.http(let status, _) where status == 404 {
            guard model.rooms.turn.isNow(ticket) else { return }
            older = true
        } catch {
            guard model.rooms.turn.isNow(ticket) else { return }
            problem = "Could not read the Mac's storage: \(error.localizedDescription)"
        }
    }

    private func forgetMac() {
        report = nil
        from = nil
        older = false
        problem = nil
        said = []
        if case .places? = asking { asking = nil }
    }

    private func measurePhone() async {
        #if DEBUG
        if DemoRooms.isDemo { if sizes.isEmpty { sizes = DemoStorage.phone }; return }
        #endif
        var got = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: PhoneStorage.Part.allCases.map { ($0, PhoneStorage.bytes(PhoneStorage.folders($0))) })
        }.value
        // The system's cache of the Mac's answers, with the temporary files.
        got[.temporary, default: 0] += Int64(URLCache.shared.currentDiskUsage)
        sizes = got
    }

    private func clear(_ ask: Ask) async {
        clearing = true
        defer { clearing = false }
        switch ask {
        case .places(let places):
            #if DEBUG
            if DemoRooms.isDemo { said = DemoStorage.cleared(places, from: &report); return }
            #endif
            // Sent to the Mac the rows are from, and only while it is still the one (review #1149).
            guard let from, model.rooms.turn.isNow(from.ticket) else { forgetMac(); await loadMac(); return }
            do {
                let done = try await from.api.clearStorage(places.map(\.key))
                guard model.rooms.turn.isNow(from.ticket) else { return }
                report = done.report
                said = [StorageWords.freed(done.freed)] + done.problems(names: Dictionary(uniqueKeysWithValues: places.map { ($0.key, $0.name) }))
            } catch APIError.http(let status, let message) {
                // One clearing at a time (409): said in the app's words; another refusal as the service says it.
                if model.rooms.turn.isNow(from.ticket) { said = [status == 409 ? StorageWords.refused("clearing") ?? message : message] }
            } catch {
                if model.rooms.turn.isNow(from.ticket) { said = ["Not cleared: \(error.localizedDescription)"] }
            }
        case .phone:
            let before = phoneTotal
            #if DEBUG
            if DemoRooms.isDemo { sizes = sizes.mapValues { _ in 0 }; said = [StorageWords.freed(before)]; return }
            #endif
            await Task.detached(priority: .userInitiated) {
                PhoneStorage.clear(PhoneStorage.Part.allCases.flatMap { PhoneStorage.folders($0) })
            }.value
            URLCache.shared.removeAllCachedResponses()
            // The rooms' pictures held small in memory go too: drawn again as their rows show.
            RoomFileStore.shared.forgetPictures()
            await measurePhone()
            said = [StorageWords.freed(max(0, before - phoneTotal))]
        }
    }
}

/// A room's shared folder on the Mac (brief §1): its files, the largest picks made easy — `All Pictures`, `Older Than
/// 30 Days` — several deleted at once, each one's outcome shown; the page before reads the Mac again when back.
struct RoomStorageView: View {
    let room: StorageReport.Room
    /// The Mac the room is on (review #1149): its files are read and deleted only while it is the one.
    let ticket: Int
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interfaceLook) private var look
    @State private var files: RoomFiles?
    @State private var picked = Set<String>()
    /// The list could not be read.
    @State private var problem: String?
    /// The last deleting: what it freed, which stayed and why, or why none went (review #1150: kept apart from the list).
    @State private var results: RoomFilesRemoved?
    @State private var refused: String?
    @State private var asking = false
    @State private var working = false

    private var pickedBytes: Int64 { (files?.files ?? []).filter { picked.contains($0.path) }.reduce(0) { $0 + $1.size } }

    var body: some View {
        LookForm {
            Section {
                Button("All Pictures") { picked = StorageWords.pictures(files?.files ?? []) }
                Button("Older Than 30 Days") { picked = StorageWords.older(files?.files ?? []) }
            }
            .disabled(files == nil || working)
            if let problem { Section { Text(problem).font(.footnote).foregroundStyle(Theme.failed) } }
            if let refused { Section { Text(refused).font(.footnote).foregroundStyle(Theme.failed) } }
            if let results {
                Section {
                    Text(StorageWords.freed(results.freed)).font(.footnote)
                    ForEach(results.results.filter { $0.error != nil }) { r in
                        Text("\(r.path): \(r.errorWords ?? "")").font(.footnote).foregroundStyle(Theme.failed)
                    }
                }
            }
            Section {
                if let files {
                    ForEach(files.files) { file in row(file) }
                    if files.files.isEmpty && !files.more { Text("The shared folder is empty.").foregroundStyle(.secondary) }
                    if files.more { Text("Only some files are listed; quick picks apply to this list.").font(.footnote).foregroundStyle(.secondary) }
                } else if problem == nil {
                    BrailleSpinner(color: .secondary)
                }
            } header: {
                SectionLabel(picked.isEmpty ? "Files" : "\(picked.count) Selected · \(FileSize.short(pickedBytes))")
            }
        }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Delete…", role: .destructive) { asking = true }.disabled(picked.isEmpty || working)
            }
        }
        .task { await load() }
        // Another Mac: nothing picked here stays (the page goes as Settings' path is emptied).
        .onChange(of: model.profile?.fingerprint) { picked = []; asking = false; dismiss() }
        .confirmationDialog(StorageWords.removeQuestion(count: picked.count, bytes: pickedBytes).title, isPresented: $asking, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await remove() } }
        } message: {
            Text(StorageWords.removeQuestion(count: picked.count, bytes: pickedBytes).message)
        }
    }

    private func row(_ file: RoomFile) -> some View {
        let on = picked.contains(file.path)
        return Button {
            if on { picked.remove(file.path) } else { picked.insert(file.path) }
        } label: {
            HStack(spacing: 12) {
                if look.isClassic {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(on ? Theme.signal : Theme.inkDim)
                        .font(.system(size: 20))
                } else {
                    Text(on ? "[x]" : "[ ]")
                        .mono(14, weight: on ? .semibold : .regular)
                        .foregroundStyle(on ? Theme.signal : Theme.inkDim)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.path).lineLimit(1).truncationMode(.middle)
                    Text("\(FileSize.short(file.size)) · \(file.modified.formatted(.dateTime.year().month().day()))").mono(12).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func load() async {
        #if DEBUG
        if DemoRooms.isDemo {
            if files == nil { files = DemoStorage.files; picked = UserDefaults.standard.string(forKey: "uiDemoScreen") == "storageroom" ? StorageWords.pictures(DemoStorage.files.files) : [] }
            return
        }
        #endif
        guard let api = model.api, model.rooms.turn.isNow(ticket) else { return }
        do {
            let got = try await api.roomFiles(room.id)
            guard model.rooms.turn.isNow(ticket) else { return }
            files = got
            problem = nil
        } catch {
            guard model.rooms.turn.isNow(ticket) else { return }
            problem = "Could not read the shared folder: \(error.localizedDescription)"
        }
        picked = picked.filter { p in files?.files.contains { $0.path == p } ?? false }
    }

    private func remove() async {
        working = true
        defer { working = false }
        #if DEBUG
        if DemoRooms.isDemo { files = RoomFiles(folder: files?.folder ?? "", files: (files?.files ?? []).filter { !picked.contains($0.path) }); picked = []; return }
        #endif
        results = nil
        refused = nil
        guard let api = model.api, model.rooms.turn.isNow(ticket) else { picked = []; return }
        do {
            let done = try await api.removeRoomFiles(Array(picked).sorted(), in: room.id)
            guard model.rooms.turn.isNow(ticket) else { return }
            results = done
            picked = []
        } catch APIError.http(let status, _) where status == 404 {
            // Said only while the Mac asked is still the one (review #1169).
            guard model.rooms.turn.isNow(ticket) else { return }
            refused = "Update the Mac to delete a channel's files here."
        } catch {
            guard model.rooms.turn.isNow(ticket) else { return }
            refused = "Not deleted: \(error.localizedDescription)"
        }
        await load()
    }
}

#if DEBUG
/// `-uiDemoScreen storage`, `storageroom`: made-up figures; nothing real is read nor cleared.
enum DemoStorage {
    static let phone: [PhoneStorage.Part: Int64] = [.files: 19_293_798, .pages: 2_202_009, .temporary: 655_360, .island: 184_320]

    static let report = StorageReport(
        rooms: [StorageReport.Room(id: DemoRooms.roomId, name: "接口联调", bytes: 176_160_768, files: 214),
                StorageReport.Room(id: "r2", name: "周报", bytes: 12_582_912, files: 31),
                StorageReport.Room(id: "r3", name: "设计评审", bytes: 4_096, files: 1)],
        places: [StorageReport.Place(key: "release-update", group: "cache", label: "下载的更新包", note: "安装完成后就用不到了；下次更新会重新下载。",
                                     bytes: 98_566_144, items: 1, busy: "更新正在下载或等待安装"),
                 StorageReport.Place(key: "kept-pictures", group: "cache", label: "会话图片的副本", note: "原图已经不在的旧会话，里面的图片会显示不出来。", bytes: 41_943_040, items: 320),
                 StorageReport.Place(key: "attachments", group: "orphan", label: "已结束终端收到的附件", note: "终端已经不在了，发给它的图片和文件没人再用。", bytes: 23_068_672, items: 12),
                 StorageReport.Place(key: "uploads", group: "orphan", label: "没发出去的上传", note: "选了文件但一天内没有发出去。", bytes: 3_145_728, items: 4),
                 StorageReport.Place(key: "room-folders", group: "orphan", label: "已删除群留下的共享文件夹", note: "会移到废纸篓，需要时还能找回。", bytes: 67_108_864, items: 3)])

    static let files = RoomFiles(folder: "/Users/me/AgentSwitch/room-files/demo", files: [
        RoomFile(path: "shots/clash-rules.png", size: 1_258_291, modifiedAt: Date().timeIntervalSince1970 * 1000 - 86_400_000),
        RoomFile(path: "mihomo-check.md", size: 4_812, modifiedAt: Date().timeIntervalSince1970 * 1000 - 2 * 86_400_000),
        RoomFile(path: "out/rules-page.png", size: 845_312, modifiedAt: Date().timeIntervalSince1970 * 1000 - 40 * 86_400_000),
        RoomFile(path: "clash-v0.md", size: 18_022, modifiedAt: Date().timeIntervalSince1970 * 1000 - 45 * 86_400_000),
    ])

    /// As the service would answer: the places emptied, what went said.
    static func cleared(_ places: [StorageReport.Place], from report: inout StorageReport?) -> [String] {
        guard let now = report else { return [] }
        let keys = Set(places.map(\.key))
        report = StorageReport(rooms: now.rooms, places: now.places.map {
            keys.contains($0.key) ? StorageReport.Place(key: $0.key, group: $0.group, label: $0.label, note: $0.note, bytes: 0, items: 0, busy: $0.busy) : $0
        })
        return [StorageWords.freed(places.reduce(0) { $0 + $1.bytes })]
    }
}
#endif
