#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift Scripts/GenerateIcons.swift
mkdir -p .build/icons/AppIcon.iconset
cp App/Assets.xcassets/AppIcon.appiconset/*.png .build/icons/AppIcon.iconset/
cp .build/icons/AppIcon-Dev.iconset/icon_512x512@2x.png App/Icons/AppIcon-Dev.png
for name in AppIcon AppIcon-Dev; do
    iconutil --convert icns ".build/icons/$name.iconset" --output ".build/icons/$name.icns"
done
