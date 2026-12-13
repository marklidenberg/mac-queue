#!/bin/zsh
# - Built, installed to ~/.local/bin, its daemon run at login by a LaunchAgent

set -e
cd "${0:A:h}"

# - The binary

swift build -c release
mkdir -p ~/.local/bin
rm -f ~/.local/bin/mac-queue  # a new file: one copied over in place is killed by its stale code signature
cp .build/release/mac-queue ~/.local/bin/mac-queue

# - The LaunchAgent, (re)started

plist=~/Library/LaunchAgents/com.marklidenberg.mac-queue.plist
cat > $plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.marklidenberg.mac-queue</string>
  <key>ProgramArguments</key><array><string>$HOME/.local/bin/mac-queue</string><string>daemon</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict>
</plist>
PLIST
launchctl bootout gui/$UID $plist 2>/dev/null || true
launchctl bootstrap gui/$UID $plist
