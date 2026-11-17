#!/bin/bash
# สร้าง MyTools.app โดยไม่ต้องใช้ Xcode (ใช้แค่ Command Line Tools)
# คอมไพล์ทุกไฟล์ .swift ในโฟลเดอร์นี้และโฟลเดอร์ย่อย — เพิ่มเครื่องมือใหม่ได้โดยไม่ต้องแก้สคริปต์
# ยกเว้น HeadMouse/HeadMouseApp.swift ซึ่งเป็นจุดเริ่มของแอป HeadMouse แบบแยก (มี @main ของตัวเอง)
# วิธีใช้: bash build.sh
set -e
cd "$(dirname "$0")"

NAME="MyTools"
APP="$NAME.app"
ARCH="$(uname -m)"   # arm64 (Apple Silicon) หรือ x86_64 (Intel)

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ยังไม่มี Swift compiler — รัน: xcode-select --install แล้วลองใหม่"
  exit 1
fi

echo "→ เตรียมโครงสร้างแอป"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

echo "→ เขียน Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>        <string>$NAME</string>
    <key>CFBundleIdentifier</key>        <string>local.mytools</string>
    <key>CFBundleName</key>              <string>$NAME</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key>           <string>1</string>
    <key>LSMinimumSystemVersion</key>    <string>14.0</string>
    <key>LSUIElement</key>               <true/>
    <key>NSMotionUsageDescription</key>
    <string>ใช้การหมุนศีรษะจาก AirPods เพื่อคุมเมาส์</string>
    <key>NSCameraUsageDescription</key>
    <string>HeadMouse ใช้กล้องจับตำแหน่งสายตา และ IntruderDetect ใช้ตรวจว่าคนหน้าเครื่องเป็นเจ้าของหรือไม่ ภาพประมวลผลในเครื่องเท่านั้น</string>
    <key>NSContactsUsageDescription</key>
    <string>อ่านเบอร์และอีเมลจาก My Card เพื่อให้เลือกเป็นผู้รับแจ้งเตือน ไม่มีการบันทึกหรือส่งรายชื่อออกไป</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>IntruderDetect (โหมด Sonar + กล้อง) ใช้ไมค์ในตัวรับเสียงสะท้อนความถี่สูงเพื่อจับการเคลื่อนไหว ประมวลผลในเครื่องเท่านั้น ไม่มีการบันทึกเสียง</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Batteries อ่านระดับแบตของ AirPods และอุปกรณ์ Apple ที่อยู่ใกล้ ข้อมูลอยู่ในเครื่องเท่านั้น</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>สั่งแอป Messages ให้ส่งแจ้งเตือน iMessage เข้ามือถือของคุณ</string>
</dict>
</plist>
PLIST

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find . -name '*.swift' ! -path './HeadMouse/HeadMouseApp.swift' ! -path '*.app/*' | sort)

echo "→ คอมไพล์ ($ARCH): ${SOURCES[*]}"
swiftc -parse-as-library -O \
  -target "$ARCH-apple-macos14.0" \
  "${SOURCES[@]}" \
  -o "$APP/Contents/MacOS/$NAME"

echo "→ เซ็นแอปแบบ ad-hoc"
# ผูกตัวตนกับ identifier แทน cdhash เพื่อไม่ให้สิทธิ์ Motion / Accessibility หลุดทุกครั้งที่ build
codesign --force --deep --sign - -r='designated => identifier "local.mytools"' "$APP"

echo ""
echo "✓ เสร็จแล้ว: $(pwd)/$APP"
echo "  เปิดด้วย: open $APP"
