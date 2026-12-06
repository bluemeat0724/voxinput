// swift-tools-version: 6.0
import PackageDescription

let sherpaLib = ".build/vendor/sherpa-onnx-v2.0.1-osx-arm64-static-no-tts-lib/lib"
let libraries = [
    "sherpa-onnx-c-api", "sherpa-onnx-core", "kaldi-native-fbank-core",
    "kaldi-decoder-core", "sherpa-onnx-kaldifst-core", "sherpa-onnx-fst",
    "sherpa-onnx-fstfar", "kissfft-float", "utf8proc", "ssentencepiece_core",
    "onnxruntime",
]

let package = Package(
    name: "VoxInput",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        .systemLibrary(name: "CSherpaOnnx"),
        .executableTarget(
            name: "VoxInput",
            dependencies: ["CSherpaOnnx", .product(name: "Yams", package: "Yams")],
            path: "Sources/AudioInput",
            resources: [.copy("Resources/correction-models.yaml")],
            linkerSettings: [
                .unsafeFlags(libraries.flatMap { ["-Xlinker", "\(sherpaLib)/lib\($0).a"] }),
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreML"),
            ]
        ),
    ]
)
