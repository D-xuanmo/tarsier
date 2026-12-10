import Foundation
import SQLite3

final class HistoryStore {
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

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("Tarsier", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dbURL = dir.appendingPathComponent("history.sqlite")
        openDatabase()
    }

    deinit {
        if let insertStmt { sqlite3_finalize(insertStmt) }
        if let db { sqlite3_close(db) }
    }

    private func openDatabase() {
        queue.sync {
            guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { return }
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
                top_json TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_samples_ts ON samples(ts);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
            let insertSQL = "INSERT INTO samples (ts, cpu, mem, disk_mbs, net_down_mbs, gpu, bat_w, top_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
            sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil)
        }
    }

    func record(
        cpu: Double,
        mem: Double,
        diskMBs: Double,
        netDownMBs: Double,
        gpu: Double,
        batteryWatts: Double,
        topProcesses: [HistoryTopProcess]
    ) {
        let ts = Date().timeIntervalSince1970

        queue.async { [weak self] in
            guard let self, let stmt = self.insertStmt else { return }
            let jsonData = (try? self.encoder.encode(topProcesses)) ?? Data("[]".utf8)
            let jsonStr = String(data: jsonData, encoding: .utf8) ?? "[]"

            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_double(stmt, 1, ts)
            sqlite3_bind_double(stmt, 2, cpu)
            sqlite3_bind_double(stmt, 3, mem)
            sqlite3_bind_double(stmt, 4, diskMBs)
            sqlite3_bind_double(stmt, 5, netDownMBs)
            sqlite3_bind_double(stmt, 6, gpu)
            sqlite3_bind_double(stmt, 7, batteryWatts)
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            _ = jsonStr.withCString { cStr in
                sqlite3_bind_text(stmt, 8, cStr, -1, SQLITE_TRANSIENT)
            }
            sqlite3_step(stmt)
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

    func clearAll() {
        queue.async { [weak self] in
            guard let db = self?.db else { return }
            sqlite3_exec(db, "DELETE FROM samples; VACUUM;", nil, nil, nil)
        }
    }
}
