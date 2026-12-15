import AgentSwitchKit
import AgentSwitchLive
import AgentSwitchLiveUI
import SwiftUI

/// Draws the members for the Live Activity (user #432, #433: 灵动岛上的头像要和群里的一样; #944: every member, as the Mac's
/// island — the two letters of one without an avatar too) into the app group's folder, as the rooms draw them, 96 px: the
/// state names them, the widget reads them. A picture is drawn
/// once (its name is made from what it shows); what is no longer kept goes (`LivePictureKeeping`). Where the build has no
/// app group (a signature without it), nothing is drawn and the state names nothing: the activity draws the faces as before.
@MainActor
enum LivePictureDrawer {
    static let side = CGFloat(LivePicture.pixels) / LivePicture.scale
    static let scale = LivePicture.scale

    /// The names of the pictures now there, after drawing what was missing: those wanted and those still `kept` (lead
    /// #2224: drawn before, for a member not on the card now). The rest taken away (`prune` false: it stays — the island's
    /// demo screen, beside what the activity names).
    static func draw(_ pictures: [String: LiveSummary.Drawing], classic: Bool, kept: Set<String> = [], in folder: URL? = LivePictures.folder,
                     prune: Bool = true) -> Set<String> {
        guard let folder else { return [] }
        let files = FileManager.default
        if !pictures.isEmpty { try? files.createDirectory(at: folder, withIntermediateDirectories: true) }
        var there: Set<String> = []
        for (name, drawing) in pictures {
            guard let url = LivePictures.url(name, in: folder) else { continue }
            if files.fileExists(atPath: url.path) { there.insert(name); continue }
            let view = RoomFaceView(face: drawing.face, you: drawing.you, side: side, avatar: drawing.avatar, handle: drawing.handle)
                .environment(\.interfaceLook, classic ? .classic : .pixel)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            // 8 bits in sRGB, 96 px (user #1418: the iPhone's lock screen drew these blank); nothing written for a blank one.
            if let image = renderer.cgImage, let png = LivePicture.png(image), (try? png.write(to: url, options: .atomic)) != nil { there.insert(name) }
        }
        for name in kept where !there.contains(name) {
            if let url = LivePictures.url(name, in: folder), files.fileExists(atPath: url.path) { there.insert(name) }
        }
        // Only what is wanted or kept stays.
        guard prune else { return there }
        for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !there.contains(url.deletingPathExtension().lastPathComponent) {
            try? files.removeItem(at: url)
        }
        return there
    }
}
