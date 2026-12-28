#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p .local
ssl=/opt/homebrew/opt/openssl@3
swiftc -module-cache-path .local/swift -I "$ssl/include" -L "$ssl/lib" -lcrypto \
    -import-objc-header Beacon.h tests/BeaconTests.swift Beacon.swift -o .local/verify
frame=$(node <<'JS'
const crypto=require('crypto')
const pair=Buffer.from(Array.from({length:22},(_,i)=>i))
const header=Buffer.from([0x48,0x59,0xb9,0x9a,0x22]), counter=Buffer.from([1,2,3])
const nonce=Buffer.concat([pair.subarray(0,6),header.subarray(2),counter])
const plain=Buffer.from('015c0400000000025c010e1d60023e030348015a','hex')
plain.writeFloatLE(24.1,3)
const cipher=crypto.createCipheriv('aes-128-ccm',pair.subarray(6),nonce,{authTagLength:4})
cipher.setAAD(Buffer.from([17]),{plaintextLength:plain.length})
console.log(Buffer.concat([header,cipher.update(plain),cipher.final(),counter,cipher.getAuthTag()]).toString('base64'))
JS
)
.local/verify "$frame"
sed -n '/^<script>$/,/^<\/script>$/p' index.html | sed '1d;$d' | node --check
python3 -m py_compile monitor.py
python3 -m unittest discover -s tests
swiftc -module-cache-path .local/swift Native/WidgetRefresh.swift tests/WidgetRefreshTests.swift -o .local/checkRefresh
.local/checkRefresh
swiftc -module-cache-path .local/swift Native/Shared.swift tests/SignalTests.swift -o .local/checkSignal
.local/checkSignal
swiftc -module-cache-path .local/swift Native/CollectionRecovery.swift tests/CollectionRecoveryTests.swift -o .local/checkRecovery
.local/checkRecovery
swiftc -module-cache-path .local/swift Native/WidgetRecovery.swift tests/WidgetRecoveryTests.swift -o .local/checkWidgetRecovery
.local/checkWidgetRecovery
swiftc -module-cache-path .local/swift -D NATIVE MiBeaconScan.swift HistorySync.swift Native/AutomaticHistory.swift tests/AutomaticHistoryTests.swift -o .local/checkAutomaticHistory
.local/checkAutomaticHistory
swiftc -module-cache-path .local/swift Native/Shared.swift Native/Trend.swift tests/TrendTests.swift -o .local/checkTrend
.local/checkTrend
swiftc -module-cache-path .local/swift Native/Shared.swift Native/Trend.swift Native/HistoryCalendar.swift tests/HistoryCalendarTests.swift -o .local/checkCalendar
.local/checkCalendar
swiftc -module-cache-path .local/swift Native/Shared.swift Native/ReadingArchive.swift tests/ReadingArchiveTests.swift -o .local/checkArchive
.local/checkArchive
