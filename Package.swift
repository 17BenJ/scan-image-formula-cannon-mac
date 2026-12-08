// swift-tools-version:5.9
import PackageDescription

// ScanDuo — application macOS native de numérisation (double sortie PDF + JPG).
// L'application principale est compilée avec SwiftPM ; le pont TWAIN (Helper/TwainBridge)
// est compilé séparément en x86_64 par Scripts/build_app.sh, car le pilote Canon est Intel.
let package = Package(
    name: "ScanDuo",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ScanDuo",
            path: "Sources/ScanDuo"
        ),
        .testTarget(
            name: "ScanDuoTests",
            dependencies: ["ScanDuo"],
            path: "Tests/ScanDuoTests"
        ),
    ]
)
