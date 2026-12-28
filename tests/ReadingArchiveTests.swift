import Foundation

@main
struct ReadingArchiveTests {
    static func main() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let store = ReadingArchive(url: dir.appendingPathComponent("readings.sqlite"))
        let now = Date()
        let cutoff = Calendar.current.startOfDay(for: now.addingTimeInterval(-86400))
        let old = cutoff.addingTimeInterval(-35 * 86400)
        let last = cutoff.addingTimeInterval(-60)
        var data = Snapshot()
        data.series["co2"] = [Point(date: old, value: 710), Point(date: last, value: 810)]
        data.series["temp"] = [Point(date: last, value: 20), Point(date: cutoff, value: 22)]
        data.values["co2"] = data.series["co2"]!.last
        let original = try JSONEncoder().encode(data)
        precondition(!String(decoding: original, as: UTF8.self).contains("archivedBefore"))
        var duplicate = try JSONDecoder().decode(Snapshot.self, from: original)
        try store.archive(&data, now: now)
        precondition(data.archivedBefore == cutoff && data.series["co2"]!.isEmpty)
        precondition(data.series["temp"]!.count == 1 && data.values["co2"]?.value == 810)
        try store.archive(&duplicate, now: now)
        let all = try store.series(from:old, to:cutoff)
        precondition(all["co2"]?.map(\.value) == [710,810] && all["temp"]?.count == 1)
        let recent = try store.series(from:last, to:cutoff)
        precondition(recent["co2"]?.map(\.value) == [810])
        let days = try store.days(before: cutoff)
        precondition(days == Set([old,last].map { Calendar.current.startOfDay(for:$0) }))
        var legacy = data
        legacy.archivedBefore = nil
        try store.restoreBoundary(in: &legacy)
        precondition(legacy.archivedBefore == cutoff)
        let recoveredDays = try store.days(before: legacy.archivedBefore!)
        precondition(recoveredDays == days)
        var replay = try JSONDecoder().decode(Snapshot.self, from: original)
        try store.restoreBoundary(in: &replay)
        precondition(replay.archivedBefore == old)
        try store.archive(&replay, now: now)
        precondition(replay.archivedBefore == cutoff)
        try checkSnapshotRecovery(dir, store: store, now: now, cutoff: cutoff)
        var bad = try JSONDecoder().decode(Snapshot.self, from:original)
        do {
            try ReadingArchive(url: dir).archive(&bad, now:now)
            preconditionFailure("Expected archive failure")
        } catch {
            precondition(bad.series["co2"]?.count == 2 && bad.archivedBefore == nil)
        }
        try store.archive(&data, now:now.addingTimeInterval(86400 * 3))
        let rolled = try store.series(from:old, to:now)
        precondition(rolled["co2"]?.count == 2 && rolled["temp"]?.count == 2)
        try widget(dir, now:now)
        print("Legacy archive, replay, damaged snapshots, boundary recovery, rollover, dates and widget endpoints OK")
    }

    static func checkSnapshotRecovery(_ dir: URL, store: ReadingArchive, now: Date, cutoff: Date) throws {
        let files = FileManager.default
        let url = dir.appendingPathComponent("snapshot.json")
        let compact = dir.appendingPathComponent("widget.json")
        let fresh = try Snapshot.loadPrimary(from: url, compact: compact, forWriting: true)
        precondition(fresh.series.isEmpty && !files.fileExists(atPath: url.path))
        var source = Snapshot()
        let points = [20.0, 30.0, 23.0].enumerated().map { index, value in
            Point(date: now.addingTimeInterval(Double(index - 2) * 60), value: value)
        }
        source.series["temp"] = points
        source.values["temp"] = points.last
        let light = source.widgetSnapshot(at: now)
        precondition(light.series["temp"]?.map(\.value) == [20, 30, 23])
        precondition(light.series["temp"]?.last?.date == light.latest)
        try JSONEncoder().encode(light).write(to: compact)
        let damaged = Data("{invalid".utf8)
        try damaged.write(to: url)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(10)], ofItemAtPath: url.path)
        precondition(Snapshot.readWidget(compact: compact, full: url).display("temp") == "23.0")
        func backups() throws -> [URL] {
            try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("snapshot-damaged-") }
        }
        let view = try Snapshot.loadPrimary(from: url, compact: compact, forWriting: false)
        let before = try backups()
        precondition(view.latest == source.latest && before.isEmpty)
        var restored = try Snapshot.loadPrimary(from: url, compact: compact, forWriting: true)
        try store.restoreBoundary(in: &restored)
        precondition(restored.archivedBefore == cutoff && restored.display("temp") == "23.0")
        try JSONEncoder().encode(restored).write(to: url, options: .atomic)
        let after = try backups()
        precondition(after.count == 1)
        let original = try Data(contentsOf: after[0])
        precondition(original == damaged)
        let missing = dir.appendingPathComponent("missing.json")
        for (primary, fallback) in [(dir, compact), (missing, dir)] {
            do {
                _ = try Snapshot.loadPrimary(from: primary, compact: fallback, forWriting: true)
                preconditionFailure("A read failure must prevent writing")
            } catch is CocoaError {}
        }
        let lost = try Snapshot.loadPrimary(from: missing, compact: compact, forWriting: true)
        precondition(lost.latest == source.latest && lost.display("temp") == "23.0")
    }

    static func widget(_ dir:URL, now:Date) throws {
        let full = dir.appendingPathComponent("snapshot.json")
        let compact = dir.appendingPathComponent("widget.json")
        var source = Snapshot()
        let start = now.addingTimeInterval(-86400)
        let points = (0..<1500).map { i in
            Point(date: start.addingTimeInterval(Double(i-60)*60), value: Double(i%15))
        }
        source.series["humidity"] = points
        source.values["humidity"] = points.last
        try JSONEncoder().encode(source).write(to:full)
        let light = source.widgetSnapshot(at:now)
        let trace = light.series["humidity"]!
        precondition(trace.count == 192 && trace.first?.date == start && trace.last?.date == points.last?.date)
        precondition(trace.allSatisfy { $0.value == 0 || $0.value == 14 })
        precondition(Snapshot.readWidget(compact:compact,full:full).display("humidity") == "14")
        try JSONEncoder().encode(light).write(to:compact)
        let read = Snapshot.readWidget(compact:compact,full:full)
        precondition(read.series["humidity"]?.count == 192 && read.latest == source.latest)
        try Data("bad".utf8).write(to:compact)
        precondition(Snapshot.readWidget(compact:compact,full:full).latest == source.latest)
    }
}
