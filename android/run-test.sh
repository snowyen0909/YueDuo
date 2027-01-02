#!/bin/bash
# 在已開機的模擬器上安裝、操作一遍、把截圖拉回來
A=android/app/build/outputs/apk
P=com.yueduo.reader.test
adb shell settings put global hide_error_dialogs 1
adb shell settings put secure immersive_mode_confirmations confirmed
adb install -r -g $A/debug/app-debug.apk && adb install -r $A/androidTest/debug/app-debug-androidTest.apk || exit 1
adb logcat -c
adb shell rm -rf /sdcard/Android/data/$P/files/shots
adb shell am instrument -w ${1:+-e class com.yueduo.reader.RunTest#$1} $P.test/androidx.test.runner.AndroidJUnitRunner | tee result.txt
mkdir -p shots
adb pull /sdcard/Android/data/$P/files/shots/. shots
[ -n "$1" ] && { adb logcat -d -v time > shots/logcat.txt; cp result.txt shots/; grep -q "OK (1 test)" result.txt; exit; }
# 真正要給人裝的是壓縮過的版本：蓋上去，開 App、開書、翻頁，看有沒有閃退
adb install -r $A/release/app-release.apk || echo "正式版裝不上" >> result.txt
adb shell am start -W -n $P/com.yueduo.reader.MainActivity | grep -E "Status|TotalTime" | tee -a shots/log.txt
sleep 4; adb exec-out screencap -p > shots/40-release-shelf.png
W=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1); X=${W%x*}; Y=${W#*x}
adb shell input tap $((X/2)) $((Y*28/100)); sleep 4
adb shell input tap $((X*85/100)) $((Y/2)); sleep 2
adb exec-out screencap -p > shots/41-release-page.png
adb shell pidof $P > /dev/null && echo "RELEASE OK" >> result.txt
# 壓縮版的書源腳本：發現頁的分類是用 JS 產生的
adb shell input keyevent 4; sleep 3
see() { adb shell uiautomator dump /sdcard/u.xml > /dev/null; adb shell cat /sdcard/u.xml | tr '>' '\n'; }
hit() { set -- $(see | grep "text=\"$1\"" | grep -oE '[0-9]+,[0-9]+' | tr ',\n' '  '); [ -n "$4" ] && adb shell input tap $((($1+$3)/2)) $((($2+$4)/2)); }
hit 發現; sleep 7
adb exec-out screencap -p > shots/42-release-explore.png
# 測試最後停在 Aidoku 書源：分頁出得來，代表壓縮版也跑得動
# 載入圈還在轉時抓不到畫面內容，多試幾次
for i in 1 2 3 4 5 6; do see | grep -q '篩選' && { echo "RELEASE WASM OK" >> result.txt; break; }; sleep 3; done
for i in 1 2 3 4 5 6; do hit 一般書源; sleep 5; see | grep -q '懸疑' && { echo "RELEASE JS OK" >> result.txt; break; }; done
adb exec-out screencap -p > shots/43-release-explore.png
# 正式版的編號：和測試版並存，第一次打開要看到免責協議
adb install -r $A/formal.apk && adb shell am start -W -n com.yueduo.reader/com.yueduo.reader.MainActivity > /dev/null; sleep 6
adb exec-out screencap -p > shots/44-formal.png
[ -n "$(adb shell pidof com.yueduo.reader)" ] && echo "FORMAL OK" >> result.txt
adb logcat -d -v time > shots/logcat.txt
cp result.txt shots/
grep -q "OK (10 tests)" result.txt && grep -q "RELEASE OK" result.txt && grep -q "RELEASE JS OK" result.txt && grep -q "RELEASE WASM OK" result.txt && grep -q "FORMAL OK" result.txt
