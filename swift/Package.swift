// swift-tools-version:5.9
// 只用來在 macOS 上跑核心的單元測試；App 由 project.yml（XcodeGen）產生，直接編譯同一份 Core 原始碼。
import PackageDescription

let package = Package(
  name: "YueduoCore",
  platforms: [.macOS(.v14), .iOS(.v16)],
  products: [.library(name: "YueduoCore", targets: ["YueduoCore"])],
  dependencies: [
    .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.0"),
    .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
    .package(url: "https://github.com/tid-kijyun/Kanna.git", from: "5.2.7"),
    // 0.3 起要 iOS 18，停在 0.2.x
    .package(url: "https://github.com/swiftwasm/WasmKit.git", .upToNextMinor(from: "0.2.2")),
    // WasmKit 0.2 跟 swift-system 1.6 之後的 Stat 撞名
    .package(url: "https://github.com/apple/swift-system.git", exact: "1.5.0"),
    // vendor.sh 準備
    .package(path: "Vendor/AdRules"),
  ],
  targets: [
    .target(name: "YueduoCore", dependencies: ["SwiftSoup", "ZIPFoundation", "Kanna", "WasmKit", .product(name: "SystemPackage", package: "swift-system"), .product(name: "ContentBlockerConverter", package: "AdRules")], path: "Core", resources: [.process("Resources")]),
    .testTarget(name: "CoreTests", dependencies: ["YueduoCore", "ZIPFoundation"], path: "Tests/CoreTests"),
  ]
)
