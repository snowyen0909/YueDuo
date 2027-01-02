#!/bin/bash
# 在模擬器上自動跑一遍並截圖到 shots/
set -x
cd "$(dirname "$0")/../.."
mkdir -p shots
python3 Tests/smoke/server.py > shots/server.log 2>&1 &
SERVER=$!
APP=build-sim/Build/Products/Debug-iphonesimulator/YueduoSwift.app
ID=com.yueduo.reader
UDID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
l=[x['udid'] for k in sorted(d) if 'iOS' in k for x in d[k] if x['name'].startswith('iPhone') and 'SE' not in x['name']]
print(l[-1])")
xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant photos-add $ID
shot() { xcrun simctl io "$UDID" screenshot "shots/$1.png" > /dev/null 2>&1; }
run() { xcrun simctl terminate "$UDID" $ID 2>/dev/null; SIMCTL_CHILD_YD_SMOKE=$1 xcrun simctl launch "$UDID" $ID; }
if [ "$1" = engines ]; then
  run engines
  F="$(xcrun simctl get_app_container "$UDID" $ID data)/Documents/smoke.txt"
  for i in $(seq 1 100); do sleep 10; grep -q "DONE engines" "$F" 2>/dev/null && break; done
  run mangatr; for i in $(seq 1 45); do sleep 5; grep -q "TRANS" "$F" && break; done; shot trans; sleep 10; shot trans-sheet; sleep 8
  cp "$F" shots/smoke.txt
  UDID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for k in sorted(d) if 'iOS' in k for x in d[k] if x['name'].startswith('iPad')][-1])")
  xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b > /dev/null
  xcodebuild test-without-building -project YueduoSwift.xcodeproj -scheme YueduoSwift -destination "id=$UDID" -derivedDataPath build-sim -only-testing:YueduoUITests/TapTests/testPadSpread > shots/ui.log 2>&1
  cp /tmp/ui-* shots/; cat "$(xcrun simctl get_app_container "$UDID" $ID data)/Documents/smoke.txt" >> shots/smoke.txt
  cat shots/smoke.txt; cp ~/Library/Logs/DiagnosticReports/Yueduo* shots/ 2>/dev/null
  ! grep FAIL shots/smoke.txt && grep -q "DONE engines" shots/smoke.txt && grep -q "DONE mangapad" shots/smoke.txt; exit
fi
# 只跑一項：每 3 秒拍一張，跑完就停
if [ -n "$1" ] && [ "$1" != pages ]; then
  run "$1"
  F="$(xcrun simctl get_app_container "$UDID" $ID data)/Documents/smoke.txt"
  for i in $(seq 10 80); do sleep 3; shot "$1-$i"; grep -q "DONE $1" "$F" 2>/dev/null && break; done
  cp "$F" shots/; cat shots/smoke.txt
  cp ~/Library/Logs/DiagnosticReports/Yueduo* shots/ 2>/dev/null && echo "FAIL 閃退" >> shots/smoke.txt
  kill $SERVER
  ! grep FAIL shots/smoke.txt && grep -q "DONE $1" shots/smoke.txt; exit
fi
run explore; sleep 14; shot 1-explore
run discover; sleep 3; shot 1b-entry; sleep 2.5; for i in home done fresh rank category settings; do shot 1b-$i; sleep 6.6; done; sleep 7
run similar; sleep 9; shot 1d-similar; sleep 5
run many; sleep 24; shot 1f-many; sleep 88
run fanqie; sleep 9; shot 1e-fanqie-web; sleep 7; shot 1e-fanqie-folders; sleep 3; shot 1e-fanqie-list; sleep 7; shot 1e-fanqie-done; sleep 20
run cover; sleep 10; shot 1f-vague; sleep 4; shot 1f-edit; sleep 5; shot 1f-cover; sleep 6; shot 1f-web; sleep 13
run companion; sleep 10.6; shot 1g-menu; sleep 0.8; shot 1g-menu2; sleep 0.8; shot 1g-menu3; sleep 2.5; shot 1g-welcome; sleep 9; shot 1g-recap; sleep 6; shot 1g-ask; sleep 14
# 畫面好了 App 會寫一行 SHOT
run batch
sleep 3; LOG="$(xcrun simctl get_app_container "$UDID" $ID data)/Documents/smoke.txt"; LAST=""
for i in $(seq 1 300); do
  S=$(grep "^SHOT" "$LOG" | tail -1 | cut -d' ' -f2)
  if [ -n "$S" ] && [ "$S" != "$LAST" ]; then shot "$S"; LAST="$S"; fi
  grep -q "DONE batch" "$LOG" && break; sleep 0.7
done
run srccheck
LOG="$(xcrun simctl get_app_container "$UDID" $ID data)/Documents/smoke.txt"
for i in $(seq 1 70); do sleep 1; grep -q "CHECK 關站的" "$LOG" && break; done; shot 1i-check; sleep 6; shot 1i-duoyue; sleep 6
run bubble; sleep 8; shot R-bubble; sleep 3.5; shot R-bubble-pic; sleep 2.5; shot R-bubble-set; sleep 6
run mixaidoku; sleep 7; shot 1c-home; sleep 6; shot 1c-category; sleep 9
for m in photo photoscroll; do run $m; sleep 9; shot R-$m; sleep 5; shot R-$m-set; sleep 6; done
run detail; sleep 12; shot 2-detail
run reader; sleep 7; shot 3-reader-a; sleep 1.35; shot 4-reader-b; sleep 0.3; shot 5-reader-c; sleep 14; shot 6-reader-end
for m in slide cover-dark none scroll; do run read-$m; sleep 6.5; shot R-$m-page; sleep 5; shot R-$m-menu; sleep 3; done
run shelf; sleep 14; shot 7-shelf
run list; sleep 9; shot 8-list
run backup; sleep 9; shot 9-backup
run splash; sleep 3; shot X-splash1; sleep 4; shot X-splash-set; sleep 13
# 照平常的方式打開，要先看到開屏再淡出
xcrun simctl terminate "$UDID" $ID 2>/dev/null; xcrun simctl launch "$UDID" $ID; sleep 3; shot X-splash-real; sleep 6; shot X-splash-gone
run epub; sleep 12; shot A-epub
run local; sleep 6; shot S-txt; sleep 6; shot S-pdf; sleep 4
run manga; sleep 7; shot B-manga-a; sleep 3; shot C-manga-b; sleep 11.5; shot C-manga-menu; sleep 4
run mangartl; sleep 6.3; shot D-manga-rtl; sleep 2.6; shot E-manga-rtl2; sleep 14; shot E-manga-menu; sleep 4
run aidoku; sleep 9; shot F-aidoku
run aidokuset; sleep 9; shot G-aidoku-settings
run sources; sleep 9; shot H-sources
run aidokuread; sleep 14; shot I-aidoku-read
run aidokuhome; sleep 9; shot J-aidoku-home; sleep 26; shot K-aidoku-novel; sleep 5
run sniff; sleep 24
run txtdl; sleep 22
run ads; sleep 40; shot Z-ads-a; sleep 4; shot Z-ads-b; sleep 14
run search; sleep 10; shot Y-search1; sleep 5; shot Y-search2; sleep 3
run font; sleep 9; shot W-font-read; sleep 4; shot W-font-set; sleep 4; shot W-history; sleep 6
run curlback; sleep 11; for i in 1 2 3; do shot V-curl$i; sleep 1; done; sleep 9
run webzoom; sleep 8; shot U-zoom1; sleep 6; shot U-zoom2; sleep 13
run audio; sleep 10; shot U-audio; sleep 8; shot U-capsule; sleep 12; shot U-sleep; sleep 4
for m in video rss web webread editor transset voices2 clone; do run $m; sleep 10; shot U-$m; sleep 5; done
run me; sleep 9; shot L-me
run select; sleep 9; shot M-select
run stats; sleep 8; shot N-stats
run look; sleep 8; shot O-look
run speak; sleep 9.5; shot T-speak; sleep 14; shot T-voices; sleep 6
for m in listen sheet pick cast; do run speak$m; sleep 14; shot T-$m; sleep 5; done
# 真的去按畫面
xcrun simctl terminate "$UDID" $ID 2>/dev/null
xcodebuild test-without-building -project YueduoSwift.xcodeproj -scheme YueduoSwift -destination "id=$UDID" -derivedDataPath build-sim -resultBundlePath shots/ui.xcresult > shots/ui.log 2>&1 || echo "FAIL 點按測試" > shots/uifail.txt
grep -E "Test Case.*(passed|failed)|error:" shots/ui.log | sort -u | head -40
rm -rf shots/ui.xcresult; cp /tmp/ui-* shots/ 2>/dev/null
xcrun simctl ui "$UDID" appearance dark; run shelf; sleep 11; shot P-dark
DATA=$(xcrun simctl get_app_container "$UDID" $ID data)
cp "$DATA/Documents/smoke.txt" shots/ ; cat shots/uifail.txt >> shots/smoke.txt 2>/dev/null; cat shots/smoke.txt
ls -la ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -i yueduo && cp ~/Library/Logs/DiagnosticReports/Yueduo* shots/ && echo "FAIL 閃退" >> shots/smoke.txt
kill $SERVER
! grep FAIL shots/smoke.txt && [ $(grep -c DONE shots/smoke.txt) -ge 60 ]
