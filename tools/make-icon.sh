#!/bin/bash
# สร้าง Resources/AppIcon.icns ใหม่จาก Resources/AppIcon-source.png (รูปสี่เหลี่ยม 1024×1024)
# รันเฉพาะตอนเปลี่ยนรูปไอคอน แล้ว commit ไฟล์ AppIcon.icns ที่ได้ (build.sh ใช้ไฟล์นี้เลย ไม่ต้องสร้างใหม่ทุกครั้ง)
# วิธีใช้: bash tools/make-icon.sh
set -e
cd "$(dirname "$0")/.."

SRC="Resources/AppIcon-source.png"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

swift tools/make-icon.swift "$SRC" "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
echo "✓ เสร็จแล้ว: Resources/AppIcon.icns"
