import Foundation
import SQLite3

final class DeskCatStatisticsStore: @unchecked Sendable {

    private struct Bucket: Hashable {
        let time: Int64
        let category: String
        let name: String
        let source: String
    }

    private let url: URL
    private let queue = DispatchQueue(
        label: "deskcat.statistics.sqlite",
        qos: .utility
    )

    private var db: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var pending: [Bucket: Int64] = [:]
    private var pendingEvents = 0
    private var closed = false
    private var origin = UUID().uuidString
    private var partitionCalendar = Calendar(identifier: .gregorian)
    private var needsDrain = true
    private var lastRowsOK = true
    private var rangeReadFailed = false
    private static let previewLimit = 1000
    private var dailyFolder: URL { url.deletingPathExtension().appendingPathExtension("daily") }

    private let transient = unsafeBitCast(
        -1, to: sqlite3_destructor_type.self
    )

    init(url: URL) {
        self.url = url

        queue.async { [weak self] in
            _ = self?.openDatabase()
        }

        let timer = DispatchSource.makeTimerSource(
            queue: queue
        )

        timer.schedule(
            deadline: .now() + 1,
            repeating: 1,
            leeway: .milliseconds(100)
        )

        timer.setEventHandler { [weak self] in
            _ = self?.flush()
        }

        self.timer = timer
        timer.resume()
    }

    private func execute(_ sql: String) -> Bool {
        guard let db else { return false }

        return sqlite3_exec(
            db, sql, nil, nil, nil
        ) == SQLITE_OK
    }

    private func openDatabase() -> Bool {
        guard !closed else { return false }
        if db != nil { return true }

        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return false
        }

        var connection: OpaquePointer?

        let result = sqlite3_open_v2(
            url.path,
            &connection,
            SQLITE_OPEN_READWRITE |
            SQLITE_OPEN_CREATE |
            SQLITE_OPEN_FULLMUTEX,
            nil
        )

        guard result == SQLITE_OK,
              let connection else {
            if let connection {
                sqlite3_close(connection)
            }
            return false
        }

        db = connection
        sqlite3_busy_timeout(connection, 3000)

        let version = rows("PRAGMA user_version")
            .first?["user_version"] as? Int64 ?? 0

        guard version <= 3 else {
            sqlite3_close(connection)
            db = nil
            return false
        }

        guard execute("PRAGMA journal_mode=WAL;"),
              execute("PRAGMA synchronous=NORMAL;"),
              execute("PRAGMA foreign_keys=ON;")
        else {
            sqlite3_close(connection)
            db = nil
            return false
        }

        let schema = """
            BEGIN IMMEDIATE;

            CREATE TABLE IF NOT EXISTS input_counts (
                bucket_ms INTEGER NOT NULL,
                category TEXT NOT NULL,
                name TEXT NOT NULL,
                source TEXT NOT NULL,
                count INTEGER NOT NULL CHECK(count > 0),

                PRIMARY KEY(
                    bucket_ms,
                    category,
                    name,
                    source
                )
            );

            CREATE INDEX IF NOT EXISTS input_category_time
            ON input_counts(category, bucket_ms);

            CREATE INDEX IF NOT EXISTS input_source_time
            ON input_counts(source, bucket_ms);

            CREATE TABLE IF NOT EXISTS metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            INSERT OR IGNORE INTO metadata(key, value)
            VALUES(
                'started_ms',
                CAST(strftime('%s','now') AS INTEGER)*1000
            );

            CREATE TABLE IF NOT EXISTS input_events (
                time_ms INTEGER NOT NULL,
                category TEXT NOT NULL,
                name TEXT NOT NULL,
                source TEXT NOT NULL,
                origin TEXT NOT NULL,
                count INTEGER NOT NULL CHECK(count > 0),
                PRIMARY KEY(time_ms,category,name,source,origin)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS events_category_time ON input_events(category,time_ms);
            CREATE INDEX IF NOT EXISTS events_source_time ON input_events(source,time_ms);
            DROP VIEW IF EXISTS statistics_records;
            CREATE VIEW statistics_records AS
                SELECT bucket_ms AS time_ms,category,name,source,count,60000 AS precision_ms,'legacy' AS origin FROM input_counts
                UNION ALL
                SELECT time_ms,category,name,source,count,
                    CASE WHEN category GLOB 'char_daily_*' THEN 86400000
                         WHEN category GLOB 'physical_distance_*' OR category GLOB 'raw_distance_*' THEN 1000
                         ELSE 1 END AS precision_ms,
                    origin FROM input_events;
            CREATE TABLE IF NOT EXISTS cat_daily_rewards (
                day TEXT PRIMARY KEY NOT NULL,
                key_count INTEGER NOT NULL CHECK(key_count >= 0),
                fish_count INTEGER GENERATED ALWAYS AS (key_count / 300) STORED,
                observed_ms INTEGER NOT NULL CHECK(observed_ms >= 0)
            ) WITHOUT ROWID;
            PRAGMA user_version=3;

            COMMIT;
            """

        guard execute(schema) else {
            _ = execute("ROLLBACK;")
            sqlite3_close(connection)
            db = nil
            return false
        }

        if let device = rows("SELECT value FROM metadata WHERE key='origin_v2'").first?["value"] as? String {
            guard UUID(uuidString: device) != nil else { sqlite3_close(connection); db = nil; return false }
            origin = device
        } else {
            guard lastRowsOK, execute("INSERT OR IGNORE INTO metadata(key,value) VALUES('origin_v2','\(origin)')") else {
                sqlite3_close(connection); db = nil; return false
            }
        }
        let stored = rows("SELECT value FROM metadata WHERE key='daily_partition_timezone'").first?["value"] as? String
        guard lastRowsOK else { sqlite3_close(connection); db = nil; return false }
        let zone = stored ?? TimeZone.current.identifier
        guard let timezone = TimeZone(identifier: zone) else { sqlite3_close(connection); db = nil; return false }
        let escaped = zone.replacingOccurrences(of: "'", with: "''")
        guard execute("INSERT OR IGNORE INTO metadata(key,value) VALUES('daily_partition_timezone','\(escaped)')") else {
            sqlite3_close(connection); db = nil; return false
        }
        partitionCalendar.timeZone = timezone
        do { try FileManager.default.createDirectory(at: dailyFolder, withIntermediateDirectories: true) }
        catch { sqlite3_close(connection); db = nil; return false }
        return true
    }

    // Keep the partition timezone stable across travel and DST transitions.
    private func dayBounds(_ time: Int64) -> (Int64, Int64)? {
        guard time >= 0, time < 253402300799999 else { return nil }
        guard let day = partitionCalendar.dateInterval(of: .day, for: Date(timeIntervalSince1970: Double(time)/1000)) else { return nil }
        return (Int64(day.start.timeIntervalSince1970*1000), Int64(day.end.timeIntervalSince1970*1000))
    }

    private func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = partitionCalendar
        f.timeZone = partitionCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }

    private func dayFile(_ start: Int64) -> URL {
        dailyFolder.appendingPathComponent(dayFormatter().string(from: Date(timeIntervalSince1970: Double(start)/1000)) + ".sqlite")
    }

    private func dailyFiles(bounds: (Int64, Int64)? = nil) throws -> [URL] {
        let f = dayFormatter()
        return try FileManager.default.contentsOfDirectory(at: dailyFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { file in
                let name = file.deletingPathExtension().lastPathComponent
                guard file.pathExtension == "sqlite", let date = f.date(from: name), f.string(from: date) == name,
                      let day = partitionCalendar.dateInterval(of: .day, for: date) else { return false }
                guard let bounds else { return true }
                return Int64(day.start.timeIntervalSince1970*1000) < bounds.1 &&
                    Int64(day.end.timeIntervalSince1970*1000) > bounds.0
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static let dailySchema = """
        CREATE TABLE IF NOT EXISTS daily.input_counts (
            bucket_ms INTEGER NOT NULL,category TEXT NOT NULL,name TEXT NOT NULL,source TEXT NOT NULL,
            count INTEGER NOT NULL CHECK(count>0),PRIMARY KEY(bucket_ms,category,name,source));
        CREATE TABLE IF NOT EXISTS daily.input_events (
            time_ms INTEGER NOT NULL,category TEXT NOT NULL,name TEXT NOT NULL,source TEXT NOT NULL,origin TEXT NOT NULL,
            count INTEGER NOT NULL CHECK(count>0),PRIMARY KEY(time_ms,category,name,source,origin)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS daily.input_category_time ON input_counts(category,bucket_ms);
        CREATE INDEX IF NOT EXISTS daily.input_source_time ON input_counts(source,bucket_ms);
        CREATE INDEX IF NOT EXISTS daily.events_category_time ON input_events(category,time_ms);
        CREATE INDEX IF NOT EXISTS daily.events_source_time ON input_events(source,time_ms);
        CREATE VIEW IF NOT EXISTS daily.statistics_records AS
            SELECT bucket_ms AS time_ms,category,name,source,count,60000 AS precision_ms,'legacy' AS origin FROM input_counts
            UNION ALL SELECT time_ms,category,name,source,count,
                CASE WHEN category GLOB 'char_daily_*' THEN 86400000
                     WHEN category GLOB 'physical_distance_*' OR category GLOB 'raw_distance_*' THEN 1000
                     ELSE 1 END,origin FROM input_events;
        """

    private func run(_ connection: OpaquePointer, _ sql: String) -> Bool {
        sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK
    }

    // One attachment at a time, including all-history queries and exports.
    private func withDay(_ file: URL, connection: OpaquePointer, create: Bool = false, _ body: () -> Bool) -> Bool {
        if !create && !FileManager.default.fileExists(atPath: file.path) { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "ATTACH DATABASE ? AS daily", -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        sqlite3_bind_text(stmt, 1, file.path, -1, transient)
        let attached = sqlite3_step(stmt) == SQLITE_DONE
        sqlite3_finalize(stmt)
        guard attached else { return false }
        defer {
            if !run(connection, "DETACH DATABASE daily") { NSLog("[DeskCat Statistics] Daily detach failed") }
        }
        if create {
            guard run(connection, "PRAGMA daily.synchronous=FULL"), run(connection, Self.dailySchema) else { return false }
        }
        return body()
    }

    private func transaction(_ connection: OpaquePointer, _ body: () -> Bool) -> Bool {
        guard run(connection, "BEGIN IMMEDIATE") else { return false }
        if body() && run(connection, "COMMIT") { return true }
        _ = run(connection, "ROLLBACK")
        return false
    }

    private func copyRows(_ connection: OpaquePointer, from: String, to: String,
                          minuteFilter: String = "1", eventFilter: String = "1") -> Bool {
        run(connection, """
            INSERT INTO \(to).input_counts(bucket_ms,category,name,source,count)
            SELECT bucket_ms,category,name,source,count FROM \(from).input_counts WHERE \(minuteFilter)
            ON CONFLICT(bucket_ms,category,name,source) DO UPDATE SET count=MAX(count,excluded.count)
            """) &&
        run(connection, """
            INSERT INTO \(to).input_events(time_ms,category,name,source,origin,count)
            SELECT time_ms,category,name,source,origin,count FROM \(from).input_events WHERE \(eventFilter)
            ON CONFLICT(time_ms,category,name,source,origin) DO UPDATE SET count=MAX(count,excluded.count)
            """)
    }

    // The old DB is staging for migration and v1-v3 imports. Commit and verify
    // each day before deleting staging rows; MAX makes interrupted retries idempotent.
    private func drainLegacy() -> Bool {
        guard let db else { return false }
        while true {
            let first = rows("SELECT MIN(t) AS t FROM (SELECT MIN(bucket_ms) AS t FROM main.input_counts UNION ALL SELECT MIN(time_ms) FROM main.input_events)").first?["t"] as? Int64
            guard lastRowsOK else { return false }
            guard let first else { needsDrain = false; return true }
            guard let (lo, hi) = dayBounds(first) else { return false }
            let minute = "bucket_ms >= \(lo) AND bucket_ms < \(hi)"
            let event = "time_ms >= \(lo) AND time_ms < \(hi)"
            let copied = withDay(dayFile(lo), connection: db, create: true) {
                guard transaction(db, {
                    copyRows(db, from: "main", to: "daily", minuteFilter: minute, eventFilter: event)
                }) else { return false }
                let verified = rows("""
                    SELECT NOT EXISTS(
                        SELECT 1 FROM main.input_counts m WHERE m.bucket_ms >= \(lo) AND m.bucket_ms < \(hi)
                        AND NOT EXISTS(SELECT 1 FROM daily.input_counts d WHERE d.bucket_ms=m.bucket_ms AND d.category=m.category
                            AND d.name=m.name AND d.source=m.source AND d.count>=m.count)
                    ) AND NOT EXISTS(
                        SELECT 1 FROM main.input_events m WHERE m.time_ms >= \(lo) AND m.time_ms < \(hi)
                        AND NOT EXISTS(SELECT 1 FROM daily.input_events d WHERE d.time_ms=m.time_ms AND d.category=m.category
                            AND d.name=m.name AND d.source=m.source AND d.origin=m.origin AND d.count>=m.count)
                    ) AS ok
                    """).first?["ok"] as? Int64 == 1
                return lastRowsOK && verified
            }
            guard copied, transaction(db, {
                execute("DELETE FROM main.input_counts WHERE \(minute)") && execute("DELETE FROM main.input_events WHERE \(event)")
            }) else { return false }
        }
    }

    private func mergeDays(into snapshot: OpaquePointer) -> Bool {
        guard let files = try? dailyFiles() else { return false }
        for file in files {
            guard withDay(file, connection: snapshot, {
                transaction(snapshot) { copyRows(snapshot, from: "daily", to: "main") }
            }) else { return false }
        }
        return true
    }

    // Input callbacks only enqueue timestamped aggregate counters.
    // Submit high-frequency screenshot pointer samples in one queue job.
    // Unlike second-level motion summaries, keep every original millisecond bucket.
    func recordCaptureDistances(_ samples: [DeskCatCaptureDistanceSample]) {
        guard !samples.isEmpty else { return }
        var allowed: [String: Bool] = [:]
        var batch: [Bucket: Int64] = [:]
        for sample in samples {
            let key = sample.category + ":" + sample.source
            let permitted: Bool
            if let cached = allowed[key] { permitted = cached }
            else {
                permitted = DeskCatFeatures.allowsMetric(sample.category, source: sample.source)
                allowed[key] = permitted
            }
            guard permitted, sample.timeMS >= 0, sample.count > 0, sample.count <= 1_000_000 else { continue }
            let bucket = Bucket(time: sample.timeMS, category: sample.category, name: sample.name, source: sample.source)
            batch[bucket, default: 0] += sample.count
        }
        guard !batch.isEmpty else { return }
        let accepted = batch
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            for (bucket, count) in accepted { self.pending[bucket, default: 0] += count }
            self.pendingEvents += accepted.count
            if self.pendingEvents >= 256 { _ = self.flush() }
        }
    }

    func record(
        _ category: String,
        _ name: String,
        _ source: String,
        timeMS: Int64? = nil,
        count: Int64 = 1
    ) {
        guard DeskCatFeatures.allowsMetric(category, source: source), count > 0, count <= 1000000 else { return }
        let observed = timeMS ?? Int64(Date().timeIntervalSince1970 * 1000)
        guard observed >= 0, observed < 253402300799999 else { return }
        let bucket = Bucket(
            time: observed,
            category: category,
            name: name,
            source: source
        )

        queue.async { [weak self] in
            guard let self, !self.closed else {
                return
            }

            self.pending[bucket, default: 0] += count
            self.pendingEvents += 1

            if self.pendingEvents >= 256 {
                _ = self.flush()
            }
        }
    }

    @discardableResult
    private func flush() -> Bool {
        guard openDatabase(), let db else { return false }
        if needsDrain && !drainLegacy() { return false }
        guard !pending.isEmpty else { return true }
        var groups: [Int64: [Bucket: Int64]] = [:]
        for (bucket, count) in pending {
            guard let day = dayBounds(bucket.time)?.0 else { return false }
            groups[day, default: [:]][bucket] = count
        }
        for day in groups.keys.sorted() {
            guard let records = groups[day] else { continue }
            let written = withDay(dayFile(day), connection: db, create: true) {
                transaction(db) {
                    var stmt: OpaquePointer?
                    let sql = """
                        INSERT INTO daily.input_events(time_ms,category,name,source,count,origin) VALUES(?,?,?,?,?,?)
                        ON CONFLICT(time_ms,category,name,source,origin) DO UPDATE SET count=count+excluded.count
                        """
                    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
                    defer { sqlite3_finalize(stmt) }
                    for (bucket, count) in records {
                        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
                        sqlite3_bind_int64(stmt,1,bucket.time)
                        sqlite3_bind_text(stmt,2,bucket.category,-1,transient)
                        sqlite3_bind_text(stmt,3,bucket.name,-1,transient)
                        sqlite3_bind_text(stmt,4,bucket.source,-1,transient)
                        sqlite3_bind_int64(stmt,5,count)
                        sqlite3_bind_text(stmt,6,origin,-1,transient)
                        guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
                    }
                    return true
                }
            }
            guard written else { pendingEvents = pending.count; return false }
            for bucket in records.keys { pending.removeValue(forKey: bucket) }
        }
        pendingEvents = 0

        return true
    }

    private func rows(
        _ sql: String,
        bounds: (Int64, Int64)? = nil
    ) -> [[String: Any]] {
        lastRowsOK = false
        guard let db else { return [] }

        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(
            db, sql, -1, &statement, nil
        ) == SQLITE_OK,
        let statement else {
            return []
        }

        defer { sqlite3_finalize(statement) }

        if let bounds {
            sqlite3_bind_int64(statement, 1, bounds.0)
            sqlite3_bind_int64(statement, 2, bounds.1)
        }

        var result: [[String: Any]] = []

        var rc = sqlite3_step(statement)
        while rc == SQLITE_ROW {
            var row: [String: Any] = [:]

            for i in 0..<sqlite3_column_count(statement) {
                guard let rawName =
                    sqlite3_column_name(statement, i)
                else { continue }

                let name = String(cString: rawName)

                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER:
                    row[name] = sqlite3_column_int64(
                        statement, i
                    )

                case SQLITE_TEXT:
                    if let value =
                        sqlite3_column_text(statement, i) {
                        row[name] = String(cString: value)
                    }

                default:
                    break
                }
            }

            result.append(row)
            rc = sqlite3_step(statement)
        }
        lastRowsOK = rc == SQLITE_DONE
        return result
    }

    // Each day produces compact SQL aggregates; merge only those aggregates.
    // Raw event previews read newest shards first, and never load all events.
    private func rangeRows(_ sql: String, bounds: (Int64, Int64)) -> [[String: Any]] {
        guard let db, let files = try? dailyFiles(bounds: bounds) else { rangeReadFailed = true; return [] }
        let query = sql.replacingOccurrences(of: "FROM statistics_records", with: "FROM daily.statistics_records")
            .replacingOccurrences(of: "FROM input_counts", with: "FROM daily.input_counts")
        let extent = sql.contains("AS first_ms")
        let legacy = sql.contains("AS n FROM input_counts")
        let grouped = sql.contains("GROUP BY")
        let raw = !extent && !legacy && !grouped
        let order = raw ? Array(files.reversed()) : files
        var first: Int64?, last: Int64?
        var total: Int64 = 0
        var combined: [[String]: [String: Any]] = [:]
        var events: [[String: Any]] = []
        for file in order {
            var daily: [[String: Any]] = []
            guard withDay(file, connection: db, {
                daily = rows(query, bounds: bounds)
                return lastRowsOK
            }) else { rangeReadFailed = true; return [] }
            if extent {
                if let value = daily.first?["first_ms"] as? Int64 { first = min(first ?? value, value) }
                if let value = daily.first?["last_ms"] as? Int64 { last = max(last ?? value, value) }
            } else if legacy {
                total += daily.first?["n"] as? Int64 ?? 0
            } else if grouped {
                for row in daily {
                    let key: [String]
                    if let bucket = row["bucket_ms"] as? Int64 {
                        key = [String(bucket), row["category"] as? String ?? ""]
                    } else if let name = row["name"] as? String {
                        key = [row["category"] as? String ?? "", name, row["source"] as? String ?? ""]
                    } else { key = [row["category"] as? String ?? ""] }
                    if var previous = combined[key] {
                        previous["count"] = (previous["count"] as? Int64 ?? 0) + (row["count"] as? Int64 ?? 0)
                        if let records = row["records"] as? Int64 {
                            previous["records"] = (previous["records"] as? Int64 ?? 0) + records
                        }
                        if let latest = row["last_ms"] as? Int64 {
                            previous["last_ms"] = max(previous["last_ms"] as? Int64 ?? latest, latest)
                        }
                        combined[key] = previous
                    } else { combined[key] = row }
                }
            } else {
                events.append(contentsOf: daily.prefix(max(0, Self.previewLimit + 1 - events.count)))
                if events.count > Self.previewLimit { break }
            }
        }
        if extent {
            var row: [String: Any] = [:]
            if let first { row["first_ms"] = first }
            if let last { row["last_ms"] = last }
            return [row]
        }
        if legacy { return [["n": total]] }
        if raw { return events }
        return combined.values.sorted { a, b in
            if let x = a["bucket_ms"] as? Int64, let y = b["bucket_ms"] as? Int64, x != y { return x < y }
            if sql.contains("ORDER BY count DESC") {
                let x = a["count"] as? Int64 ?? 0, y = b["count"] as? Int64 ?? 0
                if x != y { return x > y }
            }
            for key in ["category", "name", "source"] {
                let x = a[key] as? String ?? "", y = b[key] as? String ?? ""
                if x != y { return x < y }
            }
            return false
        }
    }

    private func dateRange(
        _ range: String
    ) -> (Int64, Int64, String)? {
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)

        let tomorrow = calendar.date(
            byAdding: .day, value: 1, to: today
        ) ?? now

        var start = today
        var end = tomorrow
        var format = "%Y-%m-%d"

        switch range {
        case "today":
            format = "%H:00"

        case "yesterday":
            start = calendar.date(
                byAdding: .day, value: -1, to: today
            ) ?? today
            end = today
            format = "%H:00"

        case "7":
            start = calendar.date(
                byAdding: .day, value: -6, to: today
            ) ?? today

        case "30":
            start = calendar.date(
                byAdding: .day, value: -29, to: today
            ) ?? today

        case "month":
            start = calendar.dateInterval(
                of: .month, for: now
            )?.start ?? today

        case "year":
            start = calendar.dateInterval(
                of: .year, for: now
            )?.start ?? today
            format = "%Y-%m"

        case "all":
            start = Date(timeIntervalSince1970: 0)
            format = "%Y-%m"

        default:
            let parts = range.split(separator: "|")

            guard parts.count == 3,
                  parts[0] == "custom"
            else { return nil }

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.isLenient = false

            guard let first = formatter.date(
                from: String(parts[1])
            ),
            let last = formatter.date(
                from: String(parts[2])
            ),
            first <= last,
            let next = calendar.date(
                byAdding: .day, value: 1, to: last
            ) else { return nil }

            start = first
            end = next

            if end.timeIntervalSince(start) > 90 * 86400 {
                format = "%Y-%m"
            }
        }

        return (
            Int64(start.timeIntervalSince1970 * 1000),
            Int64(end.timeIntervalSince1970 * 1000),
            format
        )
    }


    private func preciseBounds(_ range: String) -> (Int64, Int64)? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if range == "recent15" { return (now - 900000, now + 1) }
        if range == "recent60" { return (now - 3600000, now + 1) }
        if range.hasPrefix("customms|") {
            let fields = range.split(separator: "|")
            guard fields.count == 3, let start = Int64(fields[1]), let end = Int64(fields[2]),
                  start >= 0, end >= start, end < 253402300799999 else { return nil }
            return (start, end + 1)
        }
        guard let old = dateRange(range) else { return nil }
        return (old.0, min(old.1, now + 1))
    }

    // Query on the same serial queue, not on the rendering thread.
    func query(range: String, completion: @escaping (String) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let written = self.flush()
            self.rangeReadFailed = false
            let parts = range.split(separator: "~", omittingEmptySubsequences: false)
            let base = String(parts.first ?? "today")
            let requested = parts.count >= 2 ? String(parts[1]) : "auto"
            // Only fixed, developer-defined predicates are interpolated into SQL.
            // Device selection affects the raw preview, not the range aggregates.
            let previewGroup = parts.count == 3 ? String(parts[2]) : "all"
            let previewPredicates: [String: String] = [
                "all": "",
                "keyboard": " AND category IN ('keyboard','modifier','key_repeat')",
                "shortcut": " AND category = 'shortcut'",
                "mouse": " AND category IN ('mouse_click','mouse_scroll')",
                "trackpad": " AND category IN ('trackpad_click','trackpad_contact','trackpad_gesture')",
                "controller": " AND category = 'controller_button'",
                "other": " AND category NOT IN ('keyboard','modifier','key_repeat','shortcut','mouse_click','mouse_scroll','trackpad_click','trackpad_contact','trackpad_gesture','controller_button')"
            ]
            let previewPredicate = previewPredicates[previewGroup] ?? ""
            let valid = ["auto", "ms", "second", "minute", "hour", "day", "week", "month"]
            var result: [String: Any] = [
                "range": range, "status": self.db == nil ? "unavailable" : written ? "ready" : "pending",
                "summary": [], "details": [], "trend": [], "recent": [], "pending": self.pendingEvents
            ]
            if let bounds = self.preciseBounds(base), self.db != nil, !self.needsDrain, valid.contains(requested), parts.count <= 3, previewPredicates[previewGroup] != nil, bounds.1 > bounds.0 {
                let interval = bounds
                let extent = self.rangeRows("SELECT MIN(time_ms) AS first_ms, MAX(time_ms) AS last_ms FROM statistics_records WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*' AND category NOT GLOB 'char_daily_*'", bounds: interval).first ?? [:]
                let first = extent["first_ms"] as? Int64
                let last = extent["last_ms"] as? Int64
                let span = max(0, (last ?? bounds.1) - (first ?? bounds.0))
                var resolution = requested
                if resolution == "auto" {
                    if span <= 120000 { resolution = "second" }
                    else if span <= 6 * 3600000 { resolution = "minute" }
                    else if span <= 14 * 86400000 { resolution = "hour" }
                    else if span <= 180 * 86400000 { resolution = "day" }
                    else if span <= 730 * 86400000 { resolution = "week" }
                    else { resolution = "month" }
                }
                let cutoff: Int64
                switch resolution {
                case "ms": cutoff = 60000
                case "second": cutoff = 900000
                case "minute": cutoff = 48 * 3600000
                case "hour": cutoff = 90 * 86400000
                case "day": cutoff = 3 * 366 * 86400000
                default: cutoff = Int64.max
                }
                // Fine-resolution charts focus on the most recent recorded activity,
                // not midnight or the current time if the user was inactive.
                let trendEnd = min(bounds.1, (last ?? bounds.1 - 1) + 1)
                let chartFloor = base == "all" ? (first ?? trendEnd - 1) : bounds.0
                let trendStart = max(chartFloor, cutoff == Int64.max ? chartFloor : trendEnd - cutoff)
                let trendBounds = (trendStart, trendEnd)
                result["resolution"] = resolution
                result["from_ms"] = bounds.0
                result["to_ms"] = bounds.1
                result["trend_from_ms"] = trendStart
                result["trend_to_ms"] = trendEnd
                result["limited"] = trendStart > bounds.0 && (first ?? trendStart) < trendStart
                result["first_ms"] = first
                result["last_ms"] = last
                // Character reports are whole local days.
                // A partial-day selection includes the complete
                // daily frequencies and labels that limitation.
                let calendar = Calendar.current

                let charStart = calendar.startOfDay(
                    for: Date(
                        timeIntervalSince1970:
                            Double(bounds.0) / 1000
                    )
                )

                let charLastDay = calendar.startOfDay(
                    for: Date(
                        timeIntervalSince1970:
                            Double(bounds.1 - 1) / 1000
                    )
                )

                let charEnd = calendar.date(
                    byAdding: .day,
                    value: 1,
                    to: charLastDay
                ) ?? charLastDay

                let charBounds = (
                    Int64(charStart.timeIntervalSince1970 * 1000),
                    Int64(charEnd.timeIntervalSince1970 * 1000)
                )

                result["character_frequency"] = self.rangeRows("""
                    SELECT category,name,source,SUM(count) AS count
                    FROM statistics_records
                    WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*'
                      AND category GLOB 'char_daily_*'
                    GROUP BY category,name,source
                    ORDER BY count DESC,category,name
                    """, bounds: charBounds)

                result["character_from_ms"] = charBounds.0
                result["character_to_ms"] = charBounds.1

                result["app_activity"] = self.rangeRows("""
                    SELECT
                        category,
                        name,
                        source,
                        SUM(count) AS count
                    FROM statistics_records
                    WHERE time_ms >= ?
                      AND time_ms < ?
                      AND category GLOB 'app_*'
                    GROUP BY category,name,source
                    ORDER BY count DESC
                    """, bounds: interval)

                result["app_recent"] = self.rangeRows("""
                    SELECT
                        time_ms,
                        category,
                        name,
                        source,
                        count
                    FROM statistics_records
                    WHERE time_ms >= ?
                      AND time_ms < ?
                      AND category GLOB 'app_event_*'
                    ORDER BY time_ms DESC
                    LIMIT \(Self.previewLimit + 1)
                    """, bounds: interval)

                result["summary"] = self.rangeRows("""
                    SELECT category, SUM(count) AS count FROM statistics_records
                    WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*' AND category NOT GLOB 'char_daily_*' GROUP BY category
                    """, bounds: interval)
                result["details"] = self.rangeRows("""
                    SELECT category,name,source,SUM(count) AS count,COUNT(*) AS records,MAX(time_ms) AS last_ms
                    FROM statistics_records WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*' AND category NOT GLOB 'char_daily_*'
                    GROUP BY category,name,source ORDER BY count DESC,category,name
                    """, bounds: interval)
                result["legacy_count"] = self.rangeRows("""
                    SELECT COALESCE(SUM(count),0) AS n FROM input_counts WHERE bucket_ms >= ? AND bucket_ms < ?
                    """, bounds: interval).first?["n"] ?? 0
                result["recent"] = self.rangeRows("""
                    SELECT time_ms,category,name,source,count,precision_ms FROM statistics_records
                    WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*' AND category NOT GLOB 'char_daily_*' AND category NOT GLOB 'physical_distance_*' AND category NOT GLOB 'raw_distance_*' AND category NOT IN ('pointer_distance_mpt','scroll_distance_mpt','scroll_distance_mline')\(previewPredicate) ORDER BY time_ms DESC,category,name LIMIT \(Self.previewLimit + 1)
                    """, bounds: interval)
                let expr: String
                switch resolution {
                case "ms": expr = "time_ms"
                case "second": expr = "(time_ms/1000)*1000"
                case "minute": expr = "(time_ms/60000)*60000"
                case "hour": expr = "(time_ms/3600000)*3600000"
                case "day": expr = "CAST(strftime('%s',time_ms/1000,'unixepoch','start of day') AS INTEGER)*1000"
                case "week": expr = "CAST(strftime('%s',time_ms/1000,'unixepoch','start of day','-6 days','weekday 1') AS INTEGER)*1000"
                default: expr = "CAST(strftime('%s',time_ms/1000,'unixepoch','start of month') AS INTEGER)*1000"
                }
                // No invented second/millisecond values for the old minute buckets.
                let precision = (resolution == "ms" || resolution == "second") ? " AND precision_ms=1" : ""
                result["trend"] = self.rangeRows("""
                    SELECT \(expr) AS bucket_ms, category, SUM(count) AS count
                    FROM statistics_records WHERE time_ms >= ? AND time_ms < ? AND category NOT GLOB 'app_*' AND category NOT GLOB 'char_daily_*'\(precision) AND category NOT GLOB 'physical_distance_*' AND category NOT GLOB 'raw_distance_*' AND category NOT IN ('pointer_distance_mpt','scroll_distance_mpt','scroll_distance_mline')
                    GROUP BY bucket_ms,category ORDER BY bucket_ms,category
                    """, bounds: trendBounds)
                result["started_ms"] = self.rows("SELECT CAST(value AS INTEGER) AS value FROM metadata WHERE key='started_ms'").first?["value"]
                if self.rangeReadFailed {
                    result["status"] = "unavailable"
                    for key in ["summary","details","trend","recent","app_activity","app_recent","character_frequency"] { result[key] = [] }
                } else {
                    for key in ["recent", "app_recent"] {
                        let preview = result[key] as? [[String: Any]] ?? []
                        result[key + "_truncated"] = preview.count > Self.previewLimit
                        result[key] = Array(preview.prefix(Self.previewLimit))
                    }
                }
            } else if self.db != nil && !self.needsDrain { result["status"] = "invalid_range" }
            let files = [self.url] + ((try? self.dailyFiles()) ?? [])
            let paths = files.flatMap { [$0.path, $0.path + "-wal", $0.path + "-shm"] }
            result["bytes"] = paths.reduce(Int64(0)) { total,path in
                let attrs = try? FileManager.default.attributesOfItem(atPath:path)
                return total + ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
            }
            let bytes = try? JSONSerialization.data(withJSONObject:result)
            let json = bytes.flatMap { String(data:$0,encoding:.utf8) } ?? "{}"
            DispatchQueue.main.async { completion(json) }
        }
    }

    func finish() {
        timer?.cancel()

        queue.sync {
            guard !closed else { return }

            if !flush() {
                NSLog("[DeskCat Statistics] Final flush failed")
            }

            closed = true

            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }
}


// P1: snapshot, export and non-destructive restore. Same serial queue as writes.
private enum DeskCatArchiveFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

extension DeskCatStatisticsStore {
    private func archiveError(_ text: String) -> DeskCatArchiveFailure { .message(text) }

    private func makePortableSnapshot(_ db: OpaquePointer, to file: URL) -> Bool {
        var vacuum: OpaquePointer?
        guard sqlite3_prepare_v2(db, "VACUUM main INTO ?", -1, &vacuum, nil) == SQLITE_OK, let vacuum else { return false }
        sqlite3_bind_text(vacuum, 1, file.path, -1, transient)
        let copied = sqlite3_step(vacuum) == SQLITE_DONE
        sqlite3_finalize(vacuum)
        guard copied else { return false }
        var snapshot: OpaquePointer?
        guard sqlite3_open_v2(file.path, &snapshot, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let snapshot else {
            if let snapshot { sqlite3_close(snapshot) }
            return false
        }
        defer { sqlite3_close(snapshot) }
        return run(snapshot, "PRAGMA journal_mode=DELETE") && mergeDays(into: snapshot)
    }

    func archiveIntegrity(completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        queue.async { [self] in
            let result: Result<String, Error>
            if flush(), let db, let files = try? dailyFiles(),
               let main = rows("PRAGMA main.integrity_check").first?["integrity_check"] as? String, lastRowsOK {
                var messages = main == "ok" ? [] : ["metadata: " + main]
                for file in files {
                    let ok = withDay(file, connection: db) {
                        let check = rows("PRAGMA daily.integrity_check").first?["integrity_check"] as? String
                        if let check, check != "ok" { messages.append(file.lastPathComponent + ": " + check) }
                        return lastRowsOK && check != nil
                    }
                    if !ok { messages.append(file.lastPathComponent + ": 无法检查") }
                }
                result = .success(messages.isEmpty ? "ok" : messages.joined(separator: "\n"))
            } else { result = .failure(archiveError("无法检查数据库")) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func archiveCSV(to target: URL, completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        queue.async { [self] in
            let result = Result<String, Error> {
                guard flush(), let db else { throw archiveError("存在未提交数据，取消导出") }
                let snapshotFile = FileManager.default.temporaryDirectory.appendingPathComponent("DeskCatCSV-\(UUID().uuidString).sqlite")
                defer { try? FileManager.default.removeItem(at: snapshotFile) }
                guard makePortableSnapshot(db, to: snapshotFile) else { throw archiveError("无法整理每日统计") }
                var snapshot: OpaquePointer?
                guard sqlite3_open_v2(snapshotFile.path, &snapshot, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let snapshot else {
                    if let snapshot { sqlite3_close(snapshot) }
                    throw archiveError("无法打开 CSV 快照")
                }
                defer { sqlite3_close(snapshot) }
                var statement: OpaquePointer?
                let sql = "SELECT time_ms,category,name,source,count,precision_ms,origin FROM statistics_records ORDER BY time_ms,category,name,source"
                guard sqlite3_prepare_v2(snapshot, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    throw archiveError("CSV 查询失败")
                }
                defer { sqlite3_finalize(statement) }
                let temp = target.deletingLastPathComponent().appendingPathComponent(".DeskCatCSV-\(UUID().uuidString).tmp")
                defer { try? FileManager.default.removeItem(at: temp) }
                guard FileManager.default.createFile(atPath: temp.path, contents: nil) else { throw archiveError("无法创建 CSV") }
                let out = try FileHandle(forWritingTo: temp)
                defer { try? out.close() }
                func csv(_ s: String) -> String {
                    // Neutralize spreadsheet formulas in any imported names.
                    let first = s.trimmingCharacters(in: .whitespacesAndNewlines).first
                    let safe = first.map { "=+-@".contains($0) } == true ? "'" + s : s
                    return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                func write(_ line: String) throws { try out.write(contentsOf: Data(line.utf8)) }
                try write("\u{FEFF}time_ms,category,name,source,count,precision_ms,origin\r\n")
                var rc = sqlite3_step(statement)
                while rc == SQLITE_ROW {
                    let fields = (1...3).map { i -> String in
                        sqlite3_column_text(statement, Int32(i)).map { csv(String(cString: $0)) } ?? "\"\""
                    }
                    try write(String(sqlite3_column_int64(statement, 0)) + "," + fields.joined(separator: ",") + "," + String(sqlite3_column_int64(statement, 4)) + "," + String(sqlite3_column_int64(statement, 5)) + "," + (sqlite3_column_text(statement, 6).map { csv(String(cString: $0)) } ?? "\"\"") + "\r\n")
                    rc = sqlite3_step(statement)
                }
                guard rc == SQLITE_DONE else { throw archiveError("CSV 读取中断") }
                try out.synchronize()
                try out.close()
                if FileManager.default.fileExists(atPath: target.path) {
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
                } else { try FileManager.default.moveItem(at: temp, to: target) }
                return target.path
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func archiveBackup(to target: URL, scope: URL, memory: String,
                       completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        queue.async { [self] in
            let result = Result<String, Error> {
                guard flush(), let db else { throw archiveError("存在未提交数据，取消备份") }
                let fm = FileManager.default
                let local = fm.temporaryDirectory.appendingPathComponent("DeskCatBackup-\(UUID().uuidString).sqlite")
                defer { try? fm.removeItem(at: local) }
                guard makePortableSnapshot(db, to: local) else { throw archiveError("无法创建每日统计快照") }
                // Add cat memory to the static copy only, never to live stats.
                var snapshot: OpaquePointer?
                guard sqlite3_open_v2(local.path, &snapshot, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let snapshot else {
                    if let snapshot { sqlite3_close(snapshot) }
                    throw archiveError("无法打开快照")
                }
                do {
                    defer { sqlite3_close(snapshot) }
                    guard sqlite3_exec(snapshot, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else { throw archiveError("无法整理快照") }
                    var stmt: OpaquePointer?
                    guard sqlite3_prepare_v2(snapshot, "INSERT OR REPLACE INTO metadata(key,value) VALUES('memory_json',?)", -1, &stmt, nil) == SQLITE_OK, let stmt else { throw archiveError("无法写入猫咪记忆") }
                    sqlite3_bind_text(stmt, 1, memory, -1, transient)
                    let written = sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                    guard written == SQLITE_DONE else { throw archiveError("猫咪记忆写入失败") }
                    var check: OpaquePointer?
                    guard sqlite3_prepare_v2(snapshot, "PRAGMA quick_check(1)", -1, &check, nil) == SQLITE_OK, let check else { throw archiveError("快照检查失败") }
                    let ok = sqlite3_step(check) == SQLITE_ROW && sqlite3_column_text(check, 0).map { String(cString: $0) } == "ok"
                    sqlite3_finalize(check)
                    guard ok else { throw archiveError("快照完整性检查失败") }
                }
                let access = scope.startAccessingSecurityScopedResource()
                defer { if access { scope.stopAccessingSecurityScopedResource() } }
                let folder = target.deletingLastPathComponent()
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let stage = folder.appendingPathComponent(".DeskCatBackup-\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: stage) }
                try fm.copyItem(at: local, to: stage)
                if fm.fileExists(atPath: target.path) {
                    _ = try fm.replaceItemAt(target, withItemAt: stage)
                } else { try fm.moveItem(at: stage, to: target) }
                return target.path
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func archiveRestore(from source: URL,
                        completion: @escaping @MainActor (Result<String?, Error>) -> Void) {
        queue.async { [self] in
            let result = Result<String?, Error> {
                guard source.resolvingSymlinksInPath().standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL,
                      flush(), let db else { throw archiveError("不能恢复正在使用的数据库，或当前写入尚未完成") }
                let access = source.startAccessingSecurityScopedResource()
                defer { if access { source.stopAccessingSecurityScopedResource() } }
                let attrs = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                      let size = attrs.fileSize, size > 0, size <= 250 * 1024 * 1024 else {
                    throw archiveError("仅支持不超过 250 MB 的常规快照文件")
                }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("DeskCatRestore-\(UUID().uuidString).sqlite")
                defer { try? FileManager.default.removeItem(at: temp) }
                try FileManager.default.copyItem(at: source, to: temp)
                var src: OpaquePointer?
                guard sqlite3_open_v2(temp.absoluteString + "?immutable=1", &src, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let src else {
                    if let src { sqlite3_close(src) }
                    throw archiveError("无法读取快照")
                }
                defer { sqlite3_close(src) }
                func scalar(_ sql: String) throws -> String? {
                    var q: OpaquePointer?
                    guard sqlite3_prepare_v2(src, sql, -1, &q, nil) == SQLITE_OK, let q else { throw archiveError("备份结构不正确") }
                    defer { sqlite3_finalize(q) }
                    guard sqlite3_step(q) == SQLITE_ROW else { return nil }
                    return sqlite3_column_text(q, 0).map { String(cString: $0) }
                }
                let version = try scalar("PRAGMA user_version")
                guard ["1", "2", "3"].contains(version ?? ""), try scalar("PRAGMA quick_check(1)") == "ok" else { throw archiveError("不兼容或损坏的备份") }
                // Require a DeskCat-created archive, and validate memory before modifying live data.
                guard let memory = try scalar("SELECT value FROM metadata WHERE key='memory_json'"), memory.utf8.count <= 8 * 1024 * 1024 else { throw archiveError("不是 DeskCat 备份文件") }
                var restoredMemory: String? = nil
                if memory != "null" {
                    guard let bytes = memory.data(using: .utf8),
                          let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                          let clean = try? JSONSerialization.data(withJSONObject: object),
                          let json = String(data: clean, encoding: .utf8) else { throw archiveError("猫咪记忆格式无效") }
                    restoredMemory = json
                }
                let started = try scalar("SELECT value FROM metadata WHERE key='started_ms'").flatMap { Int64($0) }
                var query: OpaquePointer?
                guard sqlite3_prepare_v2(src, "SELECT bucket_ms,category,name,source,count FROM input_counts", -1, &query, nil) == SQLITE_OK, let query else { throw archiveError("备份缺少统计表") }
                defer { sqlite3_finalize(query) }
                let sql = "INSERT INTO input_counts(bucket_ms,category,name,source,count) VALUES(?,?,?,?,?) ON CONFLICT(bucket_ms,category,name,source) DO UPDATE SET count=MAX(count,excluded.count)"
                var insert: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &insert, nil) == SQLITE_OK, let insert else { throw archiveError("无法准备恢复") }
                defer { sqlite3_finalize(insert) }
                guard execute("BEGIN IMMEDIATE") else { throw archiveError("无法开始恢复事务") }
                var committed = false
                defer { if !committed { _ = execute("ROLLBACK") } }
                var rc = sqlite3_step(query)
                while rc == SQLITE_ROW {
                    let bucket = sqlite3_column_int64(query, 0)
                    let count = sqlite3_column_int64(query, 4)
                    guard sqlite3_column_type(query, 0) == SQLITE_INTEGER, sqlite3_column_type(query, 4) == SQLITE_INTEGER,
                          bucket >= 0, bucket % 60000 == 0, count > 0, count <= 1_000_000_000_000 else { throw archiveError("备份计数无效") }
                    var labels = [String]()
                    for i in 1...3 {
                        guard sqlite3_column_type(query, Int32(i)) == SQLITE_TEXT,
                              let p = sqlite3_column_text(query, Int32(i)), sqlite3_column_bytes(query, Int32(i)) <= 512 else { throw archiveError("备份字段无效") }
                        labels.append(String(cString: p))
                    }
                    sqlite3_reset(insert); sqlite3_clear_bindings(insert)
                    sqlite3_bind_int64(insert, 1, bucket)
                    for (i, value) in labels.enumerated() { sqlite3_bind_text(insert, Int32(i + 2), value, -1, transient) }
                    sqlite3_bind_int64(insert, 5, count)
                    guard sqlite3_step(insert) == SQLITE_DONE else { throw archiveError("恢复写入失败") }
                    rc = sqlite3_step(query)
                }
                guard rc == SQLITE_DONE else { throw archiveError("备份读取中断") }
                if version == "2" || version == "3" {
                    var eventQuery: OpaquePointer?
                    guard sqlite3_prepare_v2(src, "SELECT time_ms,category,name,source,count,origin FROM input_events", -1, &eventQuery, nil) == SQLITE_OK, let eventQuery else { throw archiveError("备份缺少毫秒事件表") }
                    defer { sqlite3_finalize(eventQuery) }
                    var eventInsert: OpaquePointer?
                    let sql = "INSERT INTO input_events(time_ms,category,name,source,count,origin) VALUES(?,?,?,?,?,?) ON CONFLICT(time_ms,category,name,source,origin) DO UPDATE SET count=MAX(count,excluded.count)"
                    guard sqlite3_prepare_v2(db, sql, -1, &eventInsert, nil) == SQLITE_OK, let eventInsert else { throw archiveError("无法准备毫秒事件恢复") }
                    defer { sqlite3_finalize(eventInsert) }
                    var eventRC = sqlite3_step(eventQuery)
                    while eventRC == SQLITE_ROW {
                        let time = sqlite3_column_int64(eventQuery,0)
                        let count = sqlite3_column_int64(eventQuery,4)
                        guard sqlite3_column_type(eventQuery,0) == SQLITE_INTEGER, sqlite3_column_type(eventQuery,4) == SQLITE_INTEGER,
                              time >= 0, time < 253402300799999, count > 0, count <= 1_000_000_000_000 else { throw archiveError("毫秒事件数值无效") }
                        var labels = [String]()
                        for i: Int32 in [1,2,3,5] {
                            guard sqlite3_column_type(eventQuery,i) == SQLITE_TEXT, let p = sqlite3_column_text(eventQuery,i), sqlite3_column_bytes(eventQuery,i) <= 512 else { throw archiveError("毫秒事件字段无效") }
                            labels.append(String(cString:p))
                        }
                        guard UUID(uuidString: labels[3]) != nil else { throw archiveError("事件来源标识无效") }
                        sqlite3_reset(eventInsert); sqlite3_clear_bindings(eventInsert)
                        sqlite3_bind_int64(eventInsert,1,time)
                        for i in 0..<3 { sqlite3_bind_text(eventInsert,Int32(i+2),labels[i],-1,transient) }
                        sqlite3_bind_int64(eventInsert,5,count)
                        sqlite3_bind_text(eventInsert,6,labels[3],-1,transient)
                        guard sqlite3_step(eventInsert) == SQLITE_DONE else { throw archiveError("毫秒事件恢复失败") }
                        eventRC = sqlite3_step(eventQuery)
                    }
                    guard eventRC == SQLITE_DONE else { throw archiveError("毫秒事件读取中断") }
                }
                if version == "3" {
                    var q: OpaquePointer?
                    guard sqlite3_prepare_v2(src, "SELECT day,key_count,observed_ms FROM cat_daily_rewards", -1, &q, nil) == SQLITE_OK, let q else {
                        throw archiveError("备份缺少每日小鱼干表")
                    }
                    defer { sqlite3_finalize(q) }
                    var insert: OpaquePointer?
                    guard sqlite3_prepare_v2(db, Self.dailyRewardSQL, -1, &insert, nil) == SQLITE_OK, let insert else {
                        throw archiveError("无法准备每日奖励恢复")
                    }
                    defer { sqlite3_finalize(insert) }
                    var rc = sqlite3_step(q)
                    while rc == SQLITE_ROW {
                        guard sqlite3_column_type(q,0) == SQLITE_TEXT, let text = sqlite3_column_text(q,0),
                              sqlite3_column_type(q,1) == SQLITE_INTEGER, sqlite3_column_type(q,2) == SQLITE_INTEGER else {
                            throw archiveError("每日奖励格式无效")
                        }
                        let day = String(cString:text), keys = sqlite3_column_int64(q,1), observed = sqlite3_column_int64(q,2)
                        guard Self.validRewardDay(day), keys >= 0, keys <= 1_000_000_000_000, observed >= 0,
                              writeDailyReward(insert, day:day, keys:keys, observed:observed) else {
                            throw archiveError("每日奖励恢复失败")
                        }
                        rc = sqlite3_step(q)
                    }
                    guard rc == SQLITE_DONE else { throw archiveError("每日奖励读取中断") }
                }
                if let started, started > 0 {
                    guard execute("UPDATE metadata SET value=CAST(MIN(CAST(value AS INTEGER),\(started)) AS TEXT) WHERE key='started_ms'") else { throw archiveError("无法恢复统计起始时间") }
                }
                guard execute("COMMIT") else { throw archiveError("恢复提交失败") }
                committed = true
                needsDrain = true
                // The next flush migrates committed staging data, after statements are finalized.
                return restoredMemory
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}


// The original cat memory is the source of truth for reward counts.
// Never use shortcut/mouse/repeat statistics to reconstruct fish.
extension DeskCatStatisticsStore {
    private static var dailyRewardSQL: String {
        """
        INSERT INTO cat_daily_rewards(day,key_count,observed_ms) VALUES(?,?,?)
        ON CONFLICT(day) DO UPDATE SET key_count=excluded.key_count, observed_ms=excluded.observed_ms
        WHERE excluded.key_count > cat_daily_rewards.key_count
        """
    }
    private static func validRewardDay(_ day: String) -> Bool {
        day.utf8.count == 10 && day.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil
    }
    private func writeDailyReward(_ stmt: OpaquePointer, day: String, keys: Int64, observed: Int64) -> Bool {
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
        guard sqlite3_bind_text(stmt,1,day,-1,transient) == SQLITE_OK,
              sqlite3_bind_int64(stmt,2,keys) == SQLITE_OK,
              sqlite3_bind_int64(stmt,3,observed) == SQLITE_OK else { return false }
        return sqlite3_step(stmt) == SQLITE_DONE
    }
    func saveDailyRewards(memory: [String: Any]) {
        guard DeskCatFeatures.enabled(.dailyRewards) else { return }
        guard let days = memory["days"] as? [String: Any] else { return }
        // Decode the JSON into plain values before crossing onto the SQLite queue.
        var snapshot: [String: Int64] = [:]
        for (day, raw) in days {
            guard Self.validRewardDay(day), let fields = raw as? [String: Any],
                  let value = fields["keys"] as? NSNumber else { continue }
            let n = value.doubleValue
            guard n.isFinite, n >= 0, n <= 1_000_000_000_000 else { continue }
            snapshot[day] = Int64(n)
        }
        guard !snapshot.isEmpty else { return }
        let captured = snapshot
        let observed = Int64(Date().timeIntervalSince1970 * 1000)
        queue.async { [self] in
            guard openDatabase(), let db, execute("BEGIN IMMEDIATE") else { return }
            var committed = false
            defer { if !committed { _ = execute("ROLLBACK") } }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, Self.dailyRewardSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            for (day,keys) in captured {
                guard writeDailyReward(stmt,day:day,keys:keys,observed:observed) else { return }
            }
            committed = execute("COMMIT")
        }
    }
    func queryDailyRewards(completion: @escaping (String) -> Void) {
        guard DeskCatFeatures.enabled(.dailyRewards) else { DispatchQueue.main.async { completion("null") }; return }
        queue.async { [self] in
            guard openDatabase() else {
                DispatchQueue.main.async { completion("null") }
                return
            }
            let values = rows("SELECT day,key_count,fish_count,observed_ms FROM cat_daily_rewards ORDER BY day DESC")
            let bytes = try? JSONSerialization.data(withJSONObject:values)
            let json = bytes.flatMap { String(data:$0,encoding:.utf8) } ?? "null"
            DispatchQueue.main.async { completion(json) }
        }
    }
}
