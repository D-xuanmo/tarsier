import Foundation
import SQLite3

/// 初始化完成后，数据库连接、预编译语句和编码器只在 queue 上访问。
final class HistoryStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private var insertStmt: OpaquePointer?
    private let queue = DispatchQueue(label: "com.tarsier.history.sqlite", qos: .utility)
    private let encoder = JSONEncoder()
    let dbURL: URL

    var databaseFileSizeBytes: UInt64 {
        let fm = FileManager.default
        let paths = [dbURL.path, dbURL.path + "-wal", dbURL.path + "-shm"]
        return paths.reduce(0) { sum, p in
            let attrs = try? fm.attributesOfItem(atPath: p)
            return sum + ((attrs?[.size] as? NSNumber)?.uint64Value ?? 0)
        }
    }

    private var setupError: Error?

    convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("Tarsier", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.init(dbURL: dir.appendingPathComponent("history.sqlite"))
    }

    init(dbURL: URL) {
        self.dbURL = dbURL
        do {
            try openDatabase()
        } catch {
            setupError = error
        }
    }

    deinit {
        if let insertStmt { sqlite3_finalize(insertStmt) }
        if let db { sqlite3_close(db) }
    }

    private var databaseError: NSError { Self.error(for: db) }

    private static func error(for db: OpaquePointer?) -> NSError {
        NSError(domain: "Tarsier.History", code: Int(sqlite3_errcode(db)),
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }

    private func openDatabase() throws {
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { throw databaseError }
        sqlite3_busy_timeout(db, 1500)
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts REAL NOT NULL,
            cpu REAL NOT NULL,
            mem REAL NOT NULL,
            disk_mbs REAL NOT NULL,
            net_down_mbs REAL NOT NULL,
            gpu REAL NOT NULL,
            bat_w REAL NOT NULL,
            top_json TEXT NOT NULL,
            performance_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_samples_ts ON samples(ts);
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError }
        if sqlite3_table_column_metadata(db, nil, "samples", "performance_json", nil, nil, nil, nil, nil) != SQLITE_OK {
            guard sqlite3_exec(db, "ALTER TABLE samples ADD COLUMN performance_json TEXT", nil, nil, nil) == SQLITE_OK
            else { throw databaseError }
        }
        let insertSQL = """
        INSERT INTO samples (ts, cpu, mem, disk_mbs, net_down_mbs, gpu, bat_w, top_json, performance_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK else { throw databaseError }
    }

    func record(_ sample: PerformanceSample, topProcesses: [HistoryTopProcess], onError: @escaping @Sendable (Error) -> Void) {
        queue.async { [self] in
            do {
                if let setupError { throw setupError }
                guard let stmt = insertStmt else { throw databaseError }
                let top = try encoder.encode(topProcesses)
                guard let readings = sample.details else { throw CocoaError(.coderValueNotFound) }
                let details = try encoder.encode(readings)
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                let metrics = [sample.timestamp, sample.cpu, sample.memory, sample.diskTotal,
                               sample.netDown, sample.gpu, sample.batteryPower]
                for (index, value) in metrics.enumerated() {
                    // 历史表的基础字段不允许 NULL，缺少采集值时拒绝写入。
                    guard let value else { throw CocoaError(.coderValueNotFound) }
                    sqlite3_bind_double(stmt, Int32(index + 1), value)
                }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                for (index, data) in [(8, top), (9, details)] {
                    let result = data.withUnsafeBytes {
                        sqlite3_bind_text(stmt, Int32(index), $0.baseAddress?.assumingMemoryBound(to: CChar.self),
                                          Int32(data.count), transient)
                    }
                    guard result == SQLITE_OK else { throw databaseError }
                }
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw databaseError }
            } catch {
                onError(error)
            }
        }
    }

    /// 性能页只读指标，不解析每个采样点的 Top 进程。
    func fetchPerformance(through end: TimeInterval) async throws -> [PerformanceSample] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try readPerformance(through: end) })
            }
        }
    }

    private func readPerformance(through end: TimeInterval) throws -> [PerformanceSample] {
        if let setupError { throw setupError }
        var result: [PerformanceSample] = []
        let window = (end - PerformanceRange.oneDay.duration)...end
        try Self.readSamples(on: db, in: window, includingProcesses: false) { sample, _ in
            result.append(sample)
        }
        return result
    }

    private static func readSamples(on db: OpaquePointer?, in window: ClosedRange<TimeInterval>,
                                    includingProcesses: Bool,
                                    consume: (PerformanceSample, [HistoryTopProcess]) -> Void) throws {
        let sql = """
        SELECT ts, cpu, mem, disk_mbs, net_down_mbs, gpu, bat_w, performance_json\(includingProcesses ? ", top_json" : "")
        FROM samples WHERE ts BETWEEN ? AND ? ORDER BY ts, id;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw error(for: db) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, window.lowerBound)
        sqlite3_bind_double(stmt, 2, window.upperBound)
        let decoder = JSONDecoder()

        func decode<T: Decodable>(_ type: T.Type, column: Int32) throws -> T {
            guard let raw = sqlite3_column_text(stmt, column) else { throw CocoaError(.coderValueNotFound) }
            let data = Data(bytes: raw, count: Int(sqlite3_column_bytes(stmt, column)))
            return try decoder.decode(type, from: data)
        }

        while true {
            try Task.checkCancellation()
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return }
            guard step == SQLITE_ROW else { throw error(for: db) }
            let details = sqlite3_column_type(stmt, 7) == SQLITE_NULL
                ? nil : try decode(PerformanceSample.Details.self, column: 7)
            let processes = includingProcesses ? try decode([HistoryTopProcess].self, column: 8) : []
            consume(PerformanceSample(
                timestamp: sqlite3_column_double(stmt, 0), cpu: sqlite3_column_double(stmt, 1),
                memory: sqlite3_column_double(stmt, 2), diskTotal: sqlite3_column_double(stmt, 3),
                netDown: sqlite3_column_double(stmt, 4), gpu: sqlite3_column_double(stmt, 5),
                batteryPower: sqlite3_column_double(stmt, 6), details: details
            ), processes)
        }
    }

    func pruneOlderThan(days: Int) {
        let cutoff = Date().timeIntervalSince1970 - Double(max(1, days)) * 86400.0
        queue.async { [weak self] in
            guard let db = self?.db else { return }
            let sql = "DELETE FROM samples WHERE ts < ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, cutoff)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchSamples(lastHours: Double, maxPoints: Int = 180) -> [HistorySample] {
        let since = Date().timeIntervalSince1970 - lastHours * 3600.0
        return queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, ts, cpu, mem, disk_mbs, net_down_mbs, gpu, bat_w, top_json FROM samples WHERE ts >= ? ORDER BY ts ASC;"
            var stmt: OpaquePointer?
            var raw: [HistorySample] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, since)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let ts = sqlite3_column_double(stmt, 1)
                    let cpu = sqlite3_column_double(stmt, 2)
                    let mem = sqlite3_column_double(stmt, 3)
                    let disk = sqlite3_column_double(stmt, 4)
                    let net = sqlite3_column_double(stmt, 5)
                    let gpu = sqlite3_column_double(stmt, 6)
                    let bat = sqlite3_column_double(stmt, 7)
                    var top: [HistoryTopProcess] = []
                    if let cStr = sqlite3_column_text(stmt, 8) {
                        let s = String(cString: cStr)
                        if let d = s.data(using: .utf8),
                           let decoded = try? JSONDecoder().decode([HistoryTopProcess].self, from: d) {
                            top = decoded
                        }
                    }
                    raw.append(HistorySample(
                        id: id,
                        timestamp: Date(timeIntervalSince1970: ts),
                        cpuPercent: cpu,
                        memPercent: mem,
                        diskMBs: disk,
                        netDownMBs: net,
                        gpuPercent: gpu,
                        batteryWatts: bat,
                        topProcesses: top
                    ))
                }
            }
            sqlite3_finalize(stmt)

            // 均匀降采样至 maxPoints 以保证时间轴渲染流畅
            guard raw.count > maxPoints else { return raw }
            let stride = Double(raw.count - 1) / Double(maxPoints - 1)
            return (0..<maxPoints).map { idx in
                raw[min(raw.count - 1, Int(round(Double(idx) * stride)))]
            }
        }
    }

    func clearAll() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if let setupError {
                    continuation.resume(throwing: setupError)
                } else if sqlite3_exec(db, "DELETE FROM samples;", nil, nil, nil) != SQLITE_OK {
                    continuation.resume(throwing: databaseError)
                } else {
                    sqlite3_exec(db, "VACUUM;", nil, nil, nil)
                    continuation.resume()
                }
            }
        }
    }
}
