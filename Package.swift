// swift-tools-version: 5.9
import PackageDescription

// 运行时二进制直接指向 sherpa-onnx 官方 GitHub Release（不随仓库分发）：
//   - sherpa-onnx v1.13.8 iOS static xcframework  → module SherpaOnnxC
//   - onnxruntime 1.28.2 iOS static xcframework（onnxruntime-libs）
// 二者必须分开链接（把 onnxruntime 合并进 sherpa 静态库会在首个 acceptWaveform 就崩）。
let package = Package(
  name: "DigitsASR",
  platforms: [
    .iOS(.v15)
  ],
  products: [
    .library(name: "DigitsASR", targets: ["DigitsASR"])
  ],
  targets: [
    .binaryTarget(
      name: "SherpaOnnxC",
      url:
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v1.13.8-ios-static.xcframework.zip",
      checksum: "6b8e769cb153343270fdccbe92e3b3db0d1c421d67fa0989ab01fdf5b2fcf2de"
    ),
    .binaryTarget(
      name: "onnxruntime",
      url:
        "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip",
      checksum: "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"
    ),
    .target(
      name: "DigitsASR",
      dependencies: ["SherpaOnnxC", "onnxruntime"],
      path: "Sources/DigitsASR",
      linkerSettings: [
        .linkedLibrary("c++"),
        .linkedFramework("AVFoundation"),
      ]
    ),
    .testTarget(
      name: "DigitsASRTests",
      dependencies: ["DigitsASR"],
      path: "Tests/DigitsASRTests"
    ),
  ]
)
