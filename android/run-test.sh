#!/bin/bash
# 在已開機的模擬器上安裝、操作一遍、把截圖拉回來
A=android/app/build/outputs/apk
P=com.yueduo.reader.test
adb shell settings put global hide_error_dialogs 1
adb shell settings put secure immersive_mode_confirmations confirmed
adb install -r -g $A/debug/app-debug.apk && adb install -r $A/androidTest/debug/app-debug-androidTest.apk || exit 1
adb logcat -c
adb shell am instrument -w $P.test/androidx.test.runner.AndroidJUnitRunner | tee result.txt
mkdir -p shots
adb pull /sdcard/Android/data/$P/files/shots/. shots
adb logcat -d -v time > shots/logcat.txt
cp result.txt shots/
grep -q "OK (1 test)" result.txt
