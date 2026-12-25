#!/bin/bash
# สร้างไฟล์ DMG สำหรับแจก: build แบบ universal (Apple Silicon + Intel) แล้วแพ็กเป็น dist/MyTools-<เวอร์ชัน>.dmg
# เปิด DMG แล้วจะเห็น MyTools กับทางลัด Applications ให้ลากไปวาง
#
# วิธีใช้: bash make-dmg.sh
# ก่อนออกเวอร์ชันใหม่: แก้เลขในไฟล์ VERSION และเพิ่มหัวข้อใน "ประวัติเวอร์ชัน" ของ README
#
# แอปเซ็นแบบ ad-hoc (ไม่มี Apple Developer ID) คนที่โหลดไปต้องกด "Open Anyway" ครั้งแรก — ดู README หัวข้อ ติดตั้งจาก DMG
set -e
cd "$(dirname "$0")"

NAME="MyTools"
VERSION="$(tr -d '[:space:]' < VERSION)"
DMG="dist/$NAME-$VERSION.dmg"

if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
  echo "⚠️  มีไฟล์ที่ยังไม่ได้ commit — DMG จะรวมการแก้ไขเหล่านั้นด้วย"
fi

UNIVERSAL=1 bash build.sh

echo "→ ตรวจว่าเป็น universal"
lipo -archs "$NAME.app/Contents/MacOS/$NAME"

echo "→ เตรียมไฟล์ใน DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$NAME.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

echo "→ สร้าง $DMG"
mkdir -p dist
rm -f "$DMG"
hdiutil create -quiet -volname "$NAME $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"

echo ""
echo "✓ เสร็จแล้ว: $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"
echo "  SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
