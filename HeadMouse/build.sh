#!/bin/bash
# สร้าง HeadMouse.app โดยไม่ต้องใช้ Xcode (ใช้แค่ Command Line Tools)
# วิธีใช้: วางไฟล์นี้ไว้โฟลเดอร์เดียวกับ HeadMouseApp.swift และ HeadTracker.swift
#          แล้วรัน  bash build.sh
set -e
cd "$(dirname "$0")"

APP="HeadMouse.app"
ARCH="$(uname -m)"   # arm64 (Apple Silicon) หรือ x86_64 (Intel)

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ยังไม่มี Swift compiler — รัน: xcode-select --install แล้วลองใหม่"
  exit 1
fi

echo "→ ปิดตัวเก่าที่เปิดอยู่"
pkill -x HeadMouse || true

echo "→ เตรียมโครงสร้างแอป"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

echo "→ เขียน Info.plist"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>        <string>HeadMouse</string>
    <key>CFBundleIdentifier</key>        <string>local.headmouse</string>
    <key>CFBundleName</key>              <string>HeadMouse</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key>           <string>1</string>
    <key>LSMinimumSystemVersion</key>    <string>14.0</string>
    <key>LSUIElement</key>               <true/>
    <key>NSMotionUsageDescription</key>
    <string>ใช้การหมุนศีรษะจาก AirPods เพื่อคุมเมาส์</string>
    <key>NSCameraUsageDescription</key>
    <string>ใช้กล้องจับตำแหน่งสายตา เพื่อพาเคอร์เซอร์ไปใกล้จุดที่มอง ภาพประมวลผลในเครื่องเท่านั้น</string>
</dict>
</plist>
PLIST

echo "→ คอมไพล์ ($ARCH)"
swiftc -parse-as-library -O \
  -target "$ARCH-apple-macos14.0" \
  HeadMouseApp.swift HeadTracker.swift GazeTracker.swift \
  -o "$APP/Contents/MacOS/HeadMouse"

echo "→ เซ็นแอปแบบ ad-hoc"
# ผูกตัวตนกับ identifier แทน cdhash เพื่อไม่ให้สิทธิ์ Motion / Accessibility หลุดทุกครั้งที่ build
codesign --force --deep --sign - -r='designated => identifier "local.headmouse"' "$APP"

echo ""
echo "✓ เสร็จแล้ว: $(pwd)/$APP"
echo "  เปิดด้วย: open $APP"
