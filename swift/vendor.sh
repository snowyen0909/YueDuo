#!/bin/bash
# 下載離線語音與本機翻譯用的原生程式庫到 Vendor/
set -euo pipefail
cd "$(dirname "$0")"
[ -d Vendor/SherpaOnnxC.xcframework ] && [ -d Vendor/llama.xcframework ] && exit 0
rm -rf Vendor && mkdir -p Vendor/tmp && cd Vendor/tmp
curl -fsSL --retry 5 -o s.tgz https://pub.dev/api/archives/sherpa_onnx_ios-2.0.4.tar.gz
echo "80e6a595155acdcf12fa5027668b697979e97ae2b9cda05de640fa5b4e386a07  s.tgz" | shasum -a 256 -c -
tar xzf s.tgz && mv ios/sherpa_onnx_ios/SherpaOnnxC.xcframework ..
curl -fsSL --retry 5 -o l.zip https://github.com/ggml-org/llama.cpp/releases/download/b6602/llama-b6602-xcframework.zip
shasum -a 256 l.zip
unzip -q l.zip && mv "$(find . -name llama.xcframework -type d | head -1)" ..
cd .. && rm -rf tmp && ls
