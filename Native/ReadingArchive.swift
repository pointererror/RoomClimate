import Foundation
import SQLite3

extension Snapshot {
    /// 仅持有采集锁的写入方可以备份损坏的文件。临时读取错误或备份失败时禁止覆盖原件。
    static func loadPrimary(from url: URL, compact: URL, forWriting: Bool) throws -> Self {
        var damaged = [URL]()
        var snapshot = Self()
        for file in [url, compact] {
            do {
                snapshot = try read(from: file)
                break
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch is DecodingError {
                damaged.append(file)
            }
        }
        if forWriting {
            for file in damaged {
                let name = file.deletingPathExtension().lastPathComponent
                let backup = file.deletingLastPathComponent()
                    .appendingPathComponent("\(name)-damaged-\(UUID().uuidString).json")
                try FileManager.default.copyItem(at: file, to: backup)
            }
        }
        return snapshot
    }
}

/// 供主程序跨日归档、恢复边界和查看历史使用。小组件不打开数据库。
struct ReadingArchive {
    let url: URL
    private enum Failure: Error { case database }

    private func withDatabase<T>(writing: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let flags = writing ? SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let db = handle else {
            throw Failure.database
        }
        sqlite3_busy_timeout(db, 500)
        return try body(db)
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Failure.database
        }
        return stmt
    }

    /// 旧版重写快照或主文件丢失时，从最后一条已提交的分钟记录恢复边界。
    /// 如果上一次只提交了数据库，重叠部分暂时以未裁剪的快照为准，等待归档重放。
    func restoreBoundary(in snapshot: inout Snapshot) throws {
        guard snapshot.archivedBefore == nil, FileManager.default.fileExists(atPath: url.path) else { return }
        let lastMinute: Int64? = try withDatabase(writing: false) { db in
            let stmt = try prepare(db, "SELECT minute FROM readings ORDER BY minute DESC LIMIT 1")
            defer { sqlite3_finalize(stmt) }
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return sqlite3_column_int64(stmt, 0)
            case SQLITE_DONE: return nil
            default: throw Failure.database
            }
        }
        guard let lastMinute else { return }
        let end = Date(timeIntervalSince1970: (Double(lastMinute) + 1) * 60)
        let first = snapshot.series.values.compactMap { $0.first?.date }.min()
        snapshot.archivedBefore = min(end, first ?? end)
    }

    /// 保留最近 24 小时及当天的零头。先提交整批旧读数，再缩小快照。
    /// 归档后若快照写入中断，下次从原快照重放时按指标和分钟去重。
    func archive(_ snapshot: inout Snapshot, now: Date) throws {
        let cutoff = Calendar.current.startOfDay(for: now.addingTimeInterval(-86400))
        guard snapshot.series.values.contains(where: { ($0.first?.date ?? .distantFuture) < cutoff }) else { return }
        try withDatabase(writing: true) { db in
            let schema = """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS readings (
                    minute INTEGER, metric TEXT, stamp REAL NOT NULL, value REAL NOT NULL,
                    PRIMARY KEY (minute, metric)
                ) WITHOUT ROWID;
                """
            guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
            let stmt = try prepare(db, """
                INSERT INTO readings VALUES (?, ?, ?, ?)
                ON CONFLICT(minute, metric) DO UPDATE SET stamp=excluded.stamp, value=excluded.value
                WHERE excluded.stamp > readings.stamp
                """)
            defer { sqlite3_finalize(stmt) }
            for (key, points) in snapshot.series {
                for point in points where point.date < cutoff {
                    let stamp = point.date.timeIntervalSince1970
                    sqlite3_reset(stmt)
                    sqlite3_bind_int64(stmt, 1, Int64(stamp / 60))
                    sqlite3_bind_text(stmt, 2, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    sqlite3_bind_double(stmt, 3, stamp)
                    sqlite3_bind_double(stmt, 4, point.value)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.database }
                }
            }
            // 任一步失败都会关闭连接，SQLite 回滚未提交的事务。
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Failure.database }
        }
        snapshot.series = snapshot.series.mapValues { $0.filter { $0.date >= cutoff } }
        snapshot.archivedBefore = cutoff
    }

    /// 只读快照已确认归档的区间，避免跨进程在数据库提交与快照替换之间重复展示。
    func series(from start: Date, to end: Date) throws -> [String:[Point]] {
        guard start < end else { return [:] }
        return try withDatabase(writing: false) { db in
            let stmt = try prepare(db, """
                SELECT metric, stamp, value FROM readings
                WHERE minute >= ? AND minute < ? ORDER BY minute
                """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(start.timeIntervalSince1970 / 60))
            sqlite3_bind_int64(stmt, 2, Int64(ceil(end.timeIntervalSince1970 / 60)))
            var series = [String:[Point]]()
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return series }
                guard status == SQLITE_ROW else { throw Failure.database }
                let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                guard date >= start && date < end else { continue }
                let key = String(cString: sqlite3_column_text(stmt, 0))
                series[key, default: []].append(Point(date: date, value: sqlite3_column_double(stmt, 2)))
            }
        }
    }

    /// 按索引跳到下一个有读数的自然日，不把全部历史载入日历。
    func days(before end: Date, calendar: Calendar = .current) throws -> Set<Date> {
        try withDatabase(writing: false) { db in
            let stmt = try prepare(db, "SELECT stamp FROM readings WHERE minute >= ? ORDER BY minute LIMIT 1")
            defer { sqlite3_finalize(stmt) }
            var days = Set<Date>()
            var next: Int64 = 0
            while true {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, next)
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return days }
                guard status == SQLITE_ROW else { throw Failure.database }
                let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
                guard date < end else { return days }
                guard let day = calendar.dateInterval(of: .day, for: date) else { throw Failure.database }
                days.insert(day.start)
                next = Int64(ceil(day.end.timeIntervalSince1970 / 60))
            }
        }
    }
}
