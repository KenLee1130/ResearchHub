#!/bin/zsh
# 更新 macOS 版一條龍：build Release → 裝進 /Applications → 清掉 Spotlight 重複 → 重啟 app
#
# 解決兩個工作流痛點：
#   1. DerivedData 裡的 Debug/Release 版會被 Launch Services 註冊，
#      cmd+space 會冒出多個 ResearchHub，容易開錯 → 裝完後反註冊並刪掉。
#   2. 裝完自動重啟，不用手動再開。
set -euo pipefail
setopt null_glob

cd "$(dirname "$0")/.."

echo "▸ Building Release…"
xcodebuild -project ResearchHub.xcodeproj -scheme ResearchHub \
  -configuration Release build -quiet

BUILT_DIR=$(xcodebuild -project ResearchHub.xcodeproj -scheme ResearchHub \
  -configuration Release -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/ BUILT_PRODUCTS_DIR/{print $2; exit}')
APP="$BUILT_DIR/ResearchHub.app"
[[ -d "$APP" ]] || { echo "✗ 找不到建置產物：$APP" >&2; exit 1 }

echo "▸ Quitting running app…"
osascript -e 'tell application "ResearchHub" to quit' >/dev/null 2>&1 || true
for i in {1..20}; do
  pgrep -xq ResearchHub || break
  sleep 0.5
done
pkill -x ResearchHub 2>/dev/null || true

echo "▸ Installing to /Applications…"
rsync -a --delete "$APP/" /Applications/ResearchHub.app/

# 反註冊並刪掉 DerivedData 裡的副本，Spotlight 只留 /Applications 這份
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
for dup in ~/Library/Developer/Xcode/DerivedData/ResearchHub-*/Build/Products/*/ResearchHub.app; do
  "$LSREG" -u "$dup" >/dev/null 2>&1 || true
  rm -rf "$dup"
done
"$LSREG" -f /Applications/ResearchHub.app >/dev/null 2>&1 || true

echo "▸ Relaunching…"
open -a /Applications/ResearchHub.app
echo "✓ 已安裝並重啟 /Applications/ResearchHub.app"

# LaTeX 專案用的沙盒外小幫手：沙盒 app 只能透過 NSUserUnixTask 執行
# ~/Library/Application Scripts/<bundle id>/ 裡的腳本（app 自己不能寫那裡，所以由這裡安裝）
SCRIPTS_DIR="$HOME/Library/Application Scripts/com.ken.ResearchHub"
mkdir -p "$SCRIPTS_DIR"
install -m 755 scripts/researchhub-helper.sh "$SCRIPTS_DIR/researchhub-helper.sh" \
  && install -m 644 scripts/babeldoc-align.py "$SCRIPTS_DIR/babeldoc-align.py" \
  && echo "✓ 小幫手已安裝（LaTeX 編譯、論文問答、BabelDOC 翻譯）"

# 同步 iPhone 重簽用的 repo clone（在 ~/Library，launchd 才讀得到——
# TCC 擋 launchd 碰 ~/Desktop；這裡是終端機環境，有 Desktop 權限可以 pull）
RESIGN_REPO="$HOME/Library/Application Support/ResearchHub/resign/repo"
if [[ -d "$RESIGN_REPO/.git" ]]; then
  git -C "$RESIGN_REPO" pull --ff-only --quiet \
    && echo "✓ 重簽 clone 已同步" \
    || echo "⚠ 重簽 clone 同步失敗（不影響 Mac 版）"
fi

# 診斷 Xcode 為什麼隔幾天就把 Apple ID 登出（每小時記一行，被登出時存下系統紀錄）。
# 腳本放 ~/Library 下（launchd 讀不到 ~/Desktop），LaunchAgent 第一次才載入。
DIAG_DIR="$HOME/Library/Application Support/ResearchHub/diagnostics"
WATCH_PLIST="$HOME/Library/LaunchAgents/com.researchhub.xcode-account-watch.plist"
mkdir -p "$DIAG_DIR"
install -m 755 scripts/xcode_account_watch.sh "$DIAG_DIR/xcode_account_watch.sh"
if [[ ! -f "$WATCH_PLIST" ]]; then
  cat > "$WATCH_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.researchhub.xcode-account-watch</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/zsh</string>
        <string>$DIAG_DIR/xcode_account_watch.sh</string>
    </array>
    <key>StartInterval</key>
    <integer>3600</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/researchhub-xcode-account.log</string>
</dict>
</plist>
PLIST
  launchctl bootstrap "gui/$(id -u)" "$WATCH_PLIST" 2>/dev/null || true
fi
echo "✓ Xcode 帳號監看已安裝（~/Library/Logs/researchhub-xcode-account.log）"
