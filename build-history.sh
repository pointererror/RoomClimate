#!/bin/zsh
set -eu
cd "${0:A:h}"
umask 077
mkdir -p .local
ssl=/opt/homebrew/opt/openssl@3
swiftc -module-cache-path .local/swift -I "$ssl/include" -L "$ssl/lib" -lcrypto \
    -import-objc-header Beacon.h MiBeaconScan.swift HistorySync.swift Beacon.swift -o .local/history-sync
