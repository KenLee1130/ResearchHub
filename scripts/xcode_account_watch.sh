#!/bin/zsh
# 診斷：Xcode 的 Apple ID 為什麼隔幾天就自己登出（iPhone 續命腳本 weekly_iphone_resign.sh 因此失敗）。
#
# 由 com.researchhub.xcode-account-watch LaunchAgent 每小時跑一次（install-mac.sh 安裝），只讀不改：
#   • 每次記一行：Xcode 裡登入了幾個帳號、Xcode／xcodebuild 有沒有在跑、鑰匙圈與螢幕鎖了沒、上次喚醒時間、
#     續命腳本上次動手的時間 → ~/Library/Logs/researchhub-xcode-account.log
#   • 帳號從「有」變「沒有」的那一次：把前 75 分鐘跟帳號、登入有關的系統紀錄存成
#     ~/Library/Logs/researchhub-xcode-logout-<時間>.log，並跳通知。
# 不讀任何密碼或權杖：帳號數只看 Xcode 偏好設定裡的帳號清單（只數 identifier，不記 Apple ID）。
#
# 已排除（2026-12-02）：「背景跑的時候登入鑰匙圈鎖著」——11/30 那次失敗時鑰匙圈和螢幕都沒鎖。
set -uo pipefail

LOG="$HOME/Library/Logs/researchhub-xcode-account.log"
STATE="$HOME/Library/Logs/researchhub-xcode-account.state"
RESIGN_LOG="$HOME/Library/Logs/researchhub-iphone-resign.log"

now() { date '+%F %T'; }

account_count() {
  defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists 2>/dev/null | grep -c 'identifier ='
}

keychain_state() {
  /usr/bin/osascript -l JavaScript -e '
    ObjC.import("Security");
    var kc = Ref(), st = Ref();
    if ($.SecKeychainCopyDefault(kc) !== 0 || $.SecKeychainGetStatus(kc[0], st) !== 0) "unknown";
    else (st[0] & 1) ? "unlocked" : "locked";' 2>/dev/null || echo unknown
}

screen_state() {
  if /usr/sbin/ioreg -n Root -d1 2>/dev/null | grep -q CGSSessionScreenIsLocked; then echo locked; else echo unlocked; fi
}

running() { pgrep -q -x "$1" && echo yes || echo no; }

# kern.waketime／sleeptime 長這樣：{ sec = 1796188390, usec = 709834 } Wed Dec  2 13:13:10 2026
kern_time() {
  local sec
  sec=$(sysctl -n "$1" 2>/dev/null | sed -nE 's/^\{ sec = ([0-9]+),.*/\1/p')
  [[ -n "$sec" && "$sec" != 0 ]] && date -r "$sec" '+%m-%d %H:%M' || echo "?"
}

last_resign() {
  [[ -s "$RESIGN_LOG" ]] || { echo "?"; return; }
  grep -E '開始重簽|手動安裝成功' "$RESIGN_LOG" | tail -1 | cut -c1-16
}

count=$(account_count)
prev=$(cat "$STATE" 2>/dev/null || echo "?")
echo "$count" > "$STATE"

line="$(now) 帳號 $count｜Xcode $(running Xcode)｜xcodebuild $(running xcodebuild)｜鑰匙圈 $(keychain_state)｜螢幕 $(screen_state)｜上次睡眠 $(kern_time kern.sleeptime)｜上次喚醒 $(kern_time kern.waketime)｜續命腳本上次動手 $(last_resign)"

if [[ "$prev" != "?" && "$prev" -gt 0 && "$count" -eq 0 ]]; then
  stamp=$(date '+%Y%m%d-%H%M')
  dump="$HOME/Library/Logs/researchhub-xcode-logout-$stamp.log"
  echo "$line ← 帳號不見了（前一次 $prev 個），系統紀錄存到 $dump" >> "$LOG"
  {
    echo "# $(now) 偵測到 Xcode 帳號被移除；以下是前 75 分鐘相關的系統紀錄"
    /usr/bin/log show --last 75m --style compact --predicate '
      process == "Xcode" OR process == "xcodebuild" OR process == "akd" OR process == "accountsd"
      OR process == "AuthKitUIService" OR subsystem BEGINSWITH "com.apple.AuthKit"
      OR subsystem BEGINSWITH "com.apple.dt" OR eventMessage CONTAINS[c] "DVTDeveloperAccount"
      OR eventMessage CONTAINS[c] "Xcode-Username" OR eventMessage CONTAINS[c] "Xcode-Token"' 2>&1
  } > "$dump"
  /usr/bin/osascript -e 'display notification "Xcode 的 Apple ID 又被登出了，診斷紀錄已存好" with title "ResearchHub 診斷"' >/dev/null 2>&1 || true
elif [[ "$prev" != "?" && "$prev" -eq 0 && "$count" -gt 0 ]]; then
  echo "$line ← 重新登入" >> "$LOG"
else
  echo "$line" >> "$LOG"
fi
