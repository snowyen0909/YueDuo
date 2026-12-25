A=android/app/build/outputs/apk
P=com.yueduo.reader.test
adb install -r -g $A/debug/app-debug.apk && adb install -r $A/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -e class com.yueduo.reader.ProbeTest $P.test/androidx.test.runner.AndroidJUnitRunner | tee result.txt
mkdir -p shots; adb pull /sdcard/Android/data/$P/files/shots/. shots; cp result.txt shots/
