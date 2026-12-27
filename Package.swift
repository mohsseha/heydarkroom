// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HeyDarkroom",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "HeyDarkroomCore", targets: ["HeyDarkroomCore"]),
        .executable(name: "heydarkroom", targets: ["heydarkroom"]),
    ],
    targets: [
        .target(name: "HeyDarkroomCore", dependencies: ["PanoGeometry"], path: "app/Core"),
        // A small C++ wrapper with a plain C header, so no OpenCV type ever reaches Swift.
        .target(name: "PanoGeometry", dependencies: ["opencv2-nodnn"], path: "app/Geometry", linkerSettings: [
            .linkedFramework("AVFoundation"), .linkedFramework("CoreImage"), .linkedFramework("CoreMedia"), .linkedFramework("Accelerate"),
            .linkedFramework("CoreVideo", .when(platforms: [.iOS])), .linkedFramework("OpenCL", .when(platforms: [.macOS])), .linkedLibrary("c++"),
        ]),
        // OpenCV as a ready-made binary (Apache 2.0), used only to line up small copies of photos for stitching.
        // Taken straight from https://github.com/yeatse/opencv-spm 5.1.0, whose own package would also fetch two builds we don't use.
        .binaryTarget(name: "opencv2-nodnn", url: "https://github.com/yeatse/opencv-spm/releases/download/5.1.0/opencv2-nodnn.xcframework.zip",
                      checksum: "27344bad99b8b0579987f4c937baeaeed5d4a220efc511c9dc8e7a2b54e35869"),
        // Builds a fake camera card (macOS only, uses `say` and ffmpeg). Never shipped in the app.
        .target(name: "Fixtures", dependencies: ["HeyDarkroomCore"], path: "app/Fixtures"),
        .executableTarget(name: "heydarkroom", dependencies: ["HeyDarkroomCore", "Fixtures"], path: "app/CLI"),
        .testTarget(name: "CoreTests", dependencies: ["HeyDarkroomCore", "Fixtures"], path: "tests/CoreTests"),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
