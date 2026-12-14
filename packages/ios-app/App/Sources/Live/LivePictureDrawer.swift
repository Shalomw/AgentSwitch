import AgentSwitchKit
import AgentSwitchLive
import SwiftUI
import UIKit

/// Draws the members for the Live Activity (user #432, #433: 灵动岛上的头像要和群里的一样; #944: every member, as the Mac's
/// island — the two letters of one without an avatar too) into the app group's folder, as the rooms draw them, 96 px: the
/// state names them, the widget reads them. A picture is drawn
/// once (its name is made from what it shows); what the feed no longer shows goes. Where the build has no app group (a
/// signature without it), nothing is drawn and the state names nothing: the activity draws the faces as before.
@MainActor
enum LivePictureDrawer {
    static let side: CGFloat = 32
    static let scale: CGFloat = 3

    /// The names of the pictures now there, after drawing what was missing and taking away the rest (`prune` false: the
    /// rest stays — the island's demo screen, beside what the activity names).
    static func draw(_ pictures: [String: LiveSummary.Drawing], classic: Bool, in folder: URL? = LivePictures.folder, prune: Bool = true) -> Set<String> {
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
            if let png = renderer.uiImage?.pngData(), (try? png.write(to: url, options: .atomic)) != nil { there.insert(name) }
        }
        // Only what is in use stays.
        guard prune else { return there }
        for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !there.contains(url.deletingPathExtension().lastPathComponent) {
            try? files.removeItem(at: url)
        }
        return there
    }
}
