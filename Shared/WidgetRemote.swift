import Foundation

struct WidgetCredential: Codable {
    let token: String
    let expires: Double
    let deviceID: String
    let uid: Int
    var includePay: Bool? = nil
}

/// This shared group is provisioned by the user's signing provider. Only a
/// revocable hours-only credential belongs here; never store login cookies.
enum WidgetCredentialStorage {
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshotStorage.appGroup)?
            .appendingPathComponent("com.worklog.mobile.widget.readonly-v1.json")
    }
    static func read() -> WidgetCredential? {
        guard let url = file, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetCredential.self, from: data)
    }
    static func write(_ value: WidgetCredential) -> Bool {
        guard let url = file else { return false }
        do {
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return read()?.token == value.token
        } catch { return false }
    }
    static func clear() { if let url = file { try? FileManager.default.removeItem(at: url) } }
}

private final class WidgetNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum WidgetRemote {
    struct Result {
        let snapshot: WidgetSnapshot?
        let message: String
        var currentPay: Double? = nil
    }

    struct Diagnostic: Codable {
        let lastAttempt: Date
        let lastSuccess: Date?
        let status: String
        private static var file: URL? {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshotStorage.appGroup)?
                .appendingPathComponent("com.worklog.mobile.widget.diagnostics-v1.json")
        }
        static func read() -> Self? {
            guard let file, let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
        static func record(_ status: String, success: Date? = nil) {
            guard let file else { return }
            let item = Self(lastAttempt: Date(), lastSuccess: success ?? read()?.lastSuccess, status: status)
            try? JSONEncoder().encode(item).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        static func clear() { if let file { try? FileManager.default.removeItem(at: file) } }
    }
    static func fetch() async -> Result {
        let cached = WidgetSnapshotStorage.read()
        guard let credential = WidgetCredentialStorage.read() else { return Result(snapshot: cached, message: "打开 App 开启自动刷新") }
        func report(_ status: String, success: Date? = nil) {
            guard WidgetCredentialStorage.read()?.token == credential.token else { return }
            Diagnostic.record(status, success: success)
        }
        guard credential.expires > Date().timeIntervalSince1970 else {
            report("只读授权已到期")
            return Result(snapshot: cached, message: "自动刷新授权到期 · 打开 App 续期")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        let delegate = WidgetNoRedirect()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://103-207-68-48.sslip.io:9449/api/widget/snapshot")!)
        request.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 401 {
                report("只读授权失效或已撤销")
                return Result(snapshot: cached, message: "授权已失效 · 打开 App 重新开启")
            }
            if http.statusCode != 200 {
                report(http.statusCode == 429 ? "服务器要求稍后重试" : "服务器返回异常（HTTP \(http.statusCode)）")
                return Result(snapshot: cached, message: "更新未完成 · 保留上次数据")
            }
            guard http.statusCode == 200, data.count < 32768,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], obj["ok"] as? Bool == true,
                  let running = obj["running"] as? Bool, let seconds = obj["today_seconds"] as? Double,
                  let hours = obj["month_hours"] as? Double, let stamp = obj["sampled_at"] as? Double,
                  seconds.isFinite, hours.isFinite, stamp.isFinite, seconds >= 0, hours >= 0 else { throw URLError(.badServerResponse) }
            guard WidgetCredentialStorage.read()?.token == credential.token else { return Result(snapshot: WidgetSnapshotStorage.read(), message: "配置已更新") }
            let snapshot = WidgetSnapshot(userName: "", running: running, startDate: nil, todaySeconds: seconds, monthHours: hours, sampledAt: Date(timeIntervalSince1970: stamp), stale: false)
            _ = WidgetSnapshotStorage.write(snapshot)
            report("小组件独立联网成功", success: Date())
            let pay = (obj["current_pay"] as? Double).flatMap { $0.isFinite ? $0 : nil }
            return Result(snapshot: snapshot, message: "自动同步 · 系统调度刷新", currentPay: credential.includePay == true && running ? pay : nil)
        } catch {
            report(error is URLError ? "网络或连接异常" : "无法读取服务器响应")
            return Result(snapshot: cached, message: "更新未完成 · 保留上次数据")
        }
    }
}
