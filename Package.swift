// Public manifest template.
//
// This is the canonical target graph with every verification executable
// removed: Verification/ is test-fixture surface and is not published. The
// exporter checks the package identity, dependency pin, product list and
// Swift language mode against the canonical Package.swift, and then compares
// every surviving target whole -- kind, path, and every other labelled
// argument of the declaration, normalised -- across every PackageDescription
// target spelling, so this template is exactly the canonical graph minus its
// Verification/ targets, before mapping this file to the candidate's
// Package.swift.
// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "JustSaid",
  platforms: [
    .macOS(.v15)
  ],
  products: [
    .executable(name: "JustSaid", targets: ["JustSaidApp"])
  ],
  dependencies: [
    .package(
      url: "https://github.com/k2-fsa/sherpa-onnx",
      revision: "11afbd009a7f8c08f4bcf2fc1b265d0df4670fbf"
    ),
    // 应用内更新。只由 JustSaidApp 导入;版本锁定,打包脚本核对解析结果与框架哈希。
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
  ],
  targets: [
    .binaryTarget(
      name: "JustSaidWebRTCApm",
      url:
        "https://github.com/bigbobro/JustSaid-public/releases/download/deps-webrtc-apm-2.1/JustSaidWebRTCApm-2.1-macos-arm64.xcframework.zip",
      checksum: "1b6ba79507ab17caa9bf6ad607286a32bbad667124570c12fed692f4959be9f1"
    ),
    // transcribe.cpp 0.4.0 + 本地补丁(js1)动态 framework(Pro 模式),由 Scripts/build-transcribe-cpp.sh 构建。
    .binaryTarget(
      name: "JustSaidTranscribe",
      url:
        "https://github.com/bigbobro/JustSaid-public/releases/download/deps-transcribe-cpp-0.4.0-js1/JustSaidTranscribe-0.4.0-js1-macos-arm64.xcframework.zip",
      checksum: "630998cc2105902d34539084c22a427125e70e8f62fa47433cc67ae7e50a3a19"
    ),
    .target(
      name: "FluidAudio",
      exclude: ["README.md"],
      swiftSettings: [.define("Diarizer"), .swiftLanguageMode(.v6)]
    ),
    .target(
      name: "JustSaidCore",
      dependencies: [
        "FluidAudio",
        .product(name: "sherpa-onnx", package: "sherpa-onnx"),
        .target(name: "JustSaidWebRTCApm", condition: .when(platforms: [.macOS])),
        .target(name: "JustSaidTranscribe", condition: .when(platforms: [.macOS])),
      ],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [
        .linkedFramework("AudioToolbox"),
        .linkedFramework("AVFoundation"),
        .linkedFramework("AVFAudio"),
        .linkedFramework("CoreAudio"),
        .linkedFramework("CoreMedia"),
        .linkedFramework("Security"),
        .linkedFramework("Speech"),
      ]
    ),
    .target(
      name: "JustSaidUI",
      dependencies: ["JustSaidCore"],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [
        .linkedFramework("Carbon")
      ]
    ),
    // 分发包把 Sparkle.framework 放在 Contents/Frameworks。
    .executableTarget(
      name: "JustSaidApp",
      dependencies: [
        "JustSaidCore",
        "JustSaidUI",
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
      ]
    ),
    // 随 App 装进 Contents/Helpers/justsaid 的命令。target 不能叫 justsaid:系统盘不分大小写,会和 JustSaid 撞名。
    .executableTarget(
      name: "JustSaidCLI",
      dependencies: ["JustSaidCore"],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
        // 命令没有插件。只改它的链接设置，和主程序共用 Core 的编译产物。
        .unsafeFlags(["-Xlinker", "-no_exported_symbols"], .when(configuration: .release))
      ]
    ),
  ],
  swiftLanguageModes: [.v5]
)
