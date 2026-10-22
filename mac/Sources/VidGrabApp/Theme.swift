import SwiftUI
import VidGrabCore

extension Color {
    /// VidGrab indigo, shared with the extension and the app icon.
    static let brand = Color(red: 0.36, green: 0.32, blue: 0.93)
}

enum Palette {
    private static let gradients: [[Color]] = [
        [.indigo, .purple],
        [.blue, .teal],
        [.pink, .orange],
        [.teal, .green],
        [.orange, .red],
        [.purple, .pink],
    ]

    /// A stable gradient per site, used behind items that have no thumbnail yet.
    static func gradient(for key: String) -> LinearGradient {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = hash &* 33 &+ UInt64(byte) }
        let colors = gradients[Int(hash % UInt64(gradients.count))]
        return LinearGradient(colors: colors.map { $0.opacity(0.8) }, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension DownloadItem.State {
    var tint: Color {
        switch self {
        case .running: .brand
        case .completed: .green
        case .paused: .orange
        case .failed: .red
        case .queued, .cancelled: .secondary
        }
    }
}
