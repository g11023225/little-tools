#!/bin/sh
# 在 Debian 12 ARM64 构建环境中运行，版本由 debian/changelog 指定。
set -eu
cd "$(dirname "$0")"

if [ "$(dpkg --print-architecture)" != arm64 ]; then
    echo "请在 Debian 12 ARM64 环境中构建，详见 README.md。" >&2
    exit 1
fi

dpkg-buildpackage -us -uc -b
version=$(dpkg-parsechangelog -S Version)
mkdir -p output
install -m 0644 "../ty1100-usb-display_${version}_arm64.deb" output/ty1100-usb-display.deb
echo "生成完成：$PWD/output/ty1100-usb-display.deb"
