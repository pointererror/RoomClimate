#!/bin/zsh
set -eu
cd "${0:A:h:h}"
umask 077
mkdir -p .local
python3 Native/prepare.py
export MACOSX_DEPLOYMENT_TARGET=14.0
target="arm64-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
ssl=$(zsh Native/prepare-crypto.sh)
swiftc -target "$target" -module-cache-path .local/swift -application-extension -Xlinker -e -Xlinker _NSExtensionMain Native/Shared.swift Native/Widget.swift -o .local/widget-test
swiftc -target "$target" -module-cache-path .local/swift -F .local/deps/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -D NATIVE -I "$ssl/include" -import-objc-header Beacon.h Beacon.swift MiBeaconScan.swift HistorySync.swift Native/Shared.swift Native/App.swift Native/ReadingArchive.swift Native/AutomaticHistory.swift Native/CollectionRecovery.swift Native/Updates.swift Native/WidgetRefresh.swift Native/WidgetRecovery.swift Native/Background.swift Native/Trend.swift Native/HistoryCalendar.swift Native/HistoryView.swift "$ssl/lib/libcrypto.a" -o .local/app-test
swift -module-cache-path .local/swift Native/Icon.swift
iconutil -c icns .local/Room.iconset
ROOM_OPENSSL="$ssl" python3 Native/package.py
