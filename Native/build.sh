#!/bin/zsh
set -eu
cd "${0:A:h:h}"
umask 077
mkdir -p .local
python3 Native/prepare.py
ssl=/opt/homebrew/opt/openssl@3
swiftc -module-cache-path .local/swift -application-extension -Xlinker -e -Xlinker _NSExtensionMain Native/Shared.swift Native/Widget.swift -o .local/widget-test
swiftc -module-cache-path .local/swift -F .local/deps/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -D NATIVE -I "$ssl/include" -import-objc-header Beacon.h Beacon.swift MiBeaconScan.swift HistorySync.swift Native/Shared.swift Native/App.swift Native/AutomaticHistory.swift Native/CollectionRecovery.swift Native/Updates.swift Native/WidgetRefresh.swift Native/WidgetRecovery.swift Native/Background.swift Native/Trend.swift Native/HistoryCalendar.swift Native/HistoryView.swift "$ssl/lib/libcrypto.a" -o .local/app-test
swift -module-cache-path .local/swift Native/Icon.swift
iconutil -c icns .local/Room.iconset
python3 Native/package.py
