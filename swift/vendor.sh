#!/bin/bash
# 下載離線語音與本機翻譯用的原生程式庫到 Vendor/
set -euo pipefail
cd "$(dirname "$0")"
# AdGuard 的規則轉換核心（GPL-3.0），固定版本。只取轉換部分：
# 完整套件把 argument-parser 鎖在 1.5.0，跟 WasmKit 衝突，還要在編譯時跑外掛
if [ ! -d Vendor/AdRules ]; then
  mkdir -p Vendor/AdRules/Sources
  T=$(mktemp -d)
  git clone -q --depth 1 --branch v4.3.4 https://github.com/AdguardTeam/SafariConverterLib "$T/c"
  test "$(git -C "$T/c" rev-parse HEAD)" = 44a3ba4a78f8fa6876e307b8aef3e2ae481f71b8
  cp -R "$T/c/Sources/ContentBlockerConverter" Vendor/AdRules/Sources/
  cp "$T/c/LICENSE" Vendor/AdRules/
  cat > Vendor/AdRules/Package.swift <<'P'
// swift-tools-version:5.6
import PackageDescription

let package = Package(
  name: "AdRules",
  products: [.library(name: "ContentBlockerConverter", targets: ["ContentBlockerConverter"])],
  dependencies: [
    .package(url: "https://github.com/gumob/PunycodeSwift.git", exact: "3.0.0"),
    .package(url: "https://github.com/ameshkov/swift-psl", exact: "1.1.99"),
  ],
  targets: [
    .target(name: "ContentBlockerConverter", dependencies: [.product(name: "Punycode", package: "PunycodeSwift"), .product(name: "PublicSuffixList", package: "swift-psl")])
  ]
)
P
  rm -rf "$T"
fi
[ "${1:-}" = rules ] && exit 0
# 找漫畫氣泡的模型（ogkalu/comic-text-and-bubble-detector，Apache-2.0），打包進 App
if [ ! -f Vendor/bubbles.onnx ]; then
  curl -fsSL --retry 5 -o Vendor/bubbles.tmp https://huggingface.co/ogkalu/comic-text-and-bubble-detector/resolve/main/detector-v4-s_int8.onnx
  echo "5fe9e4f576e49d4e7e8b0e029d6d3cdc252abd4694113e1cae120e62c931ea79  Vendor/bubbles.tmp" | shasum -a 256 -c -
  mv Vendor/bubbles.tmp Vendor/bubbles.onnx
fi
[ -d Vendor/SherpaOnnxC.xcframework ] && [ -d Vendor/llama.xcframework ] && exit 0
rm -rf Vendor/*.xcframework Vendor/tmp && mkdir -p Vendor/tmp && cd Vendor/tmp
curl -fsSL --retry 5 -o s.tgz https://pub.dev/api/archives/sherpa_onnx_ios-2.0.4.tar.gz
echo "80e6a595155acdcf12fa5027668b697979e97ae2b9cda05de640fa5b4e386a07  s.tgz" | shasum -a 256 -c -
tar xzf s.tgz && mv ios/sherpa_onnx_ios/SherpaOnnxC.xcframework ..
curl -fsSL --retry 5 -o l.zip https://github.com/ggml-org/llama.cpp/releases/download/b6602/llama-b6602-xcframework.zip
shasum -a 256 l.zip
unzip -q l.zip && mv "$(find . -name llama.xcframework -type d | head -1)" ..
cd .. && rm -rf tmp && ls
