// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "CopyBar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CopyBar", targets: ["Grab"])],
    targets: [.executableTarget(name: "Grab", linkerSettings: [
        .linkedFramework("AppKit"), .linkedFramework("Vision"),
        .linkedFramework("VisionKit"), .linkedFramework("ScreenCaptureKit"),
        .linkedFramework("Carbon"), .linkedFramework("ServiceManagement")
    ])]
)
