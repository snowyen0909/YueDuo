#!/bin/bash
# 下載 QuickJS（MIT，書源腳本引擎）的單檔原始碼到 app/src/main/cpp/quickjs，不進版控
set -e
cd "$(dirname "$0")/app/src/main/cpp"
V=v0.18.0
SUM=6c05066a6b62b483e2ba0f83d7a16688c6958182b214bfd693529434cef84a9e
[ -f quickjs/$V ] && exit 0
rm -rf quickjs && mkdir quickjs
curl -fsSL --retry 5 -o quickjs/q.zip https://github.com/quickjs-ng/quickjs/releases/download/$V/quickjs-amalgam.zip
echo "$SUM  quickjs/q.zip" | sha256sum -c -
unzip -q -o -j quickjs/q.zip -d quickjs && rm quickjs/q.zip && touch quickjs/$V
