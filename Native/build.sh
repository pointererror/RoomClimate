#!/bin/zsh
set -eu
cd "${0:A:h:h}"
umask 077
mkdir -p .local
ssl=/opt/homebrew/opt/openssl@3
swiftc -module-cache-path .local/swift -application-extension -Xlinker -e -Xlinker _NSExtensionMain Native/Shared.swift Native/Widget.swift -o .local/widget-test
swiftc -module-cache-path .local/swift -D NATIVE -I "$ssl/include" -import-objc-header Beacon.h Beacon.swift HistorySync.swift Native/Shared.swift Native/App.swift Native/WidgetRefresh.swift Native/Background.swift Native/HistoryView.swift "$ssl/lib/libcrypto.a" -o .local/app-test
swift -module-cache-path .local/swift Native/Icon.swift
iconutil -c icns .local/Room.iconset
python3 Native/package.py
