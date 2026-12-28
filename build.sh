#!/bin/bash
# สร้าง MyTools.app โดยไม่ต้องใช้ Xcode (ใช้แค่ Command Line Tools)
# คอมไพล์ทุกไฟล์ .swift ในโฟลเดอร์นี้และโฟลเดอร์ย่อย — เพิ่มเครื่องมือใหม่ได้โดยไม่ต้องแก้สคริปต์
# ยกเว้น HeadMouse/HeadMouseApp.swift ซึ่งเป็นจุดเริ่มของแอป HeadMouse แบบแยก (มี @main ของตัวเอง)
# วิธีใช้: bash build.sh                 (เฉพาะสถาปัตยกรรมของเครื่องนี้ เร็วกว่า ใช้ตอนพัฒนา)
#         UNIVERSAL=1 bash build.sh     (Apple Silicon + Intel ในไฟล์เดียว ใช้ตอนทำ DMG แจก)
set -e
cd "$(dirname "$0")"

NAME="MyTools"
APP="$NAME.app"
ARCH="$(uname -m)"   # arm64 (Apple Silicon) หรือ x86_64 (Intel)
VERSION="$(tr -d '[:space:]' 2>/dev/null < VERSION || echo 0.0.0)"   # เลขเวอร์ชันอยู่ในไฟล์ VERSION
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"           # เลข build = จำนวน commit (เพิ่มขึ้นเอง)
BUILD_ID="$(date +%Y%m%d%H%M%S)"   # ไม่ซ้ำทุกครั้งที่ build — แอปใช้รู้ว่าเป็นการเปิดครั้งแรกหลัง build/อัปเดต (ขอสิทธิ์ Keychain)

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ยังไม่มี Swift compiler — รัน: xcode-select --install แล้วลองใหม่"
  exit 1
fi

echo "→ เตรียมโครงสร้างแอป"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # ไอคอนแอป — เปลี่ยนรูปด้วย tools/make-icon.sh

echo "→ เขียน Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>        <string>$NAME</string>
    <key>CFBundleIconFile</key>          <string>AppIcon</string>
    <key>CFBundleIdentifier</key>        <string>local.mytools</string>
    <key>CFBundleName</key>              <string>$NAME</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key>           <string>$BUILD</string>
    <key>MyToolsBuildID</key>            <string>$BUILD_ID</string>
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
done < <(find . -name '*.swift' ! -path './HeadMouse/HeadMouseApp.swift' ! -path '*.app/*' ! -path './tools/*' | sort)

compile() {   # $1 = arm64 | x86_64, $2 = ไฟล์ปลายทาง
  swiftc -parse-as-library -O -target "$1-apple-macos14.0" "${SOURCES[@]}" -o "$2"
}

if [ "${UNIVERSAL:-0}" = "1" ]; then
  echo "→ คอมไพล์ universal (arm64 + x86_64) เวอร์ชัน $VERSION ($BUILD)"
  TMP="$(mktemp -d)"
  compile arm64 "$TMP/$NAME-arm64"
  compile x86_64 "$TMP/$NAME-x86_64"
  lipo -create "$TMP/$NAME-arm64" "$TMP/$NAME-x86_64" -output "$APP/Contents/MacOS/$NAME"
  rm -rf "$TMP"
else
  echo "→ คอมไพล์ ($ARCH) เวอร์ชัน $VERSION ($BUILD): ${SOURCES[*]}"
  compile "$ARCH" "$APP/Contents/MacOS/$NAME"
fi

echo "→ เซ็นแอปแบบ ad-hoc"
# ผูกตัวตนกับ identifier แทน cdhash เพื่อไม่ให้สิทธิ์ Motion / Accessibility หลุดทุกครั้งที่ build
codesign --force --deep --sign - -r='designated => identifier "local.mytools"' "$APP"

echo ""
echo "✓ เสร็จแล้ว: $(pwd)/$APP"
echo "  เปิดด้วย: open $APP"
