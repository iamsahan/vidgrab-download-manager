// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VidGrab",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VidGrab", targets: ["VidGrabApp"]),
        .executable(name: "vidgrab-host", targets: ["VidGrabHost"]),
    ],
    targets: [
        // Wire protocol, validation, framing and socket helpers. Shared by the host and the app,
        // and kept free of app logic so the host binary stays small.
        .target(name: "VidGrabProtocol"),
        // Download engine: queue, yt-dlp process management, probing, persistence, IPC server.
        .target(name: "VidGrabCore", dependencies: ["VidGrabProtocol"]),
        .executableTarget(name: "VidGrabApp", dependencies: ["VidGrabCore", "VidGrabProtocol"]),
        .executableTarget(name: "VidGrabHost", dependencies: ["VidGrabProtocol"]),
        .testTarget(name: "VidGrabProtocolTests", dependencies: ["VidGrabProtocol"]),
        .testTarget(name: "VidGrabCoreTests", dependencies: ["VidGrabCore"]),
    ]
)
