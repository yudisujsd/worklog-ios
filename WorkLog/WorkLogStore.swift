import Foundation
import CoreFoundation
import Combine
import Security
import CryptoKit

/// Tolerant read/write JSON value. Missing/null fields resolve to an empty value,
/// zero, false or [] through the convenience properties (never force unwrap).
struct J: Identifiable {
    var raw: Any

    init(_ value: Any = [String: Any]()) { raw = value }
    init(_ dictionary: [String: Any]) { raw = dictionary }

    var dictionary: [String: Any] { raw as? [String: Any] ?? [:] }
    var storage: [String: Any] { dictionary }
    var array: [J] { (raw as? [Any] ?? []).map { J($0) } }
    var isNull: Bool { raw is NSNull }
    var isEmpty: Bool {
        if raw is NSNull { return true }
        if let value = raw as? [String: Any] { return value.isEmpty }
        if let value = raw as? [Any] { return value.isEmpty }
        if let value = raw as? String { return value.isEmpty }
        return false
    }
    var string: String {
        if let value = raw as? String { return value }
        if let value = raw as? NSNumber { return value.stringValue }
        return ""
    }
    var double: Double {
        if let value = raw as? NSNumber { return value.doubleValue }
        return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
    var int: Int {
        let value = double
        guard value.isFinite, value >= Double(Int.min), value < Double(Int.max) else { return 0 }
        return Int(value)
    }
    var bool: Bool {
        if let value = raw as? NSNumber { return value.boolValue }
        return ["true", "1", "yes", "on"].contains(string.lowercased())
    }
    fileprivate var jsonBool: Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
    /// Server IDs are preferred; deterministic JSON fallback supports list rendering.
    /// For arrays of primitive duplicate values use enumerated offsets in the view.
    var id: String {
        if let value = dictionary["id"] { return J(value).string }
        if JSONSerialization.isValidJSONObject(raw),
           let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let value = String(data: data, encoding: .utf8) { return value }
        return string
    }
    subscript(_ key: String) -> J {
        get { J(dictionary[key] ?? NSNull()) }
        set { var result = dictionary; result[key] = newValue.raw; raw = result }
    }
    subscript(_ index: Int) -> J {
        let values = raw as? [Any] ?? []
        return values.indices.contains(index) ? J(values[index]) : J(NSNull())
    }
}

/// Only the declared HTTPS origin is permitted, including redirects.
private final class WorkLogTransport: NSObject, URLSessionTaskDelegate {
    let origin: URL
    init(origin: URL) { self.origin = origin }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Do not let a redirect replay a punch POST or substitute a success response.
        if task.originalRequest?.httpMethod == "POST", task.originalRequest?.url?.path == "/api/punch" {
            completionHandler(nil)
            return
        }
        guard let url = request.url, url.scheme == origin.scheme,
              url.host == origin.host, (url.port ?? 443) == (origin.port ?? 443) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor
final class WorkLogStore: ObservableObject {
    static let baseURL = URL(string: "https://103-207-68-48.sslip.io:9449/")!

    @Published var state = J()
    @Published var monthData = J()
    @Published var authenticated = false
    @Published var restoringSession = true
    @Published var startupFailed = false
    @Published var loading = false
    @Published var busy = false
    @Published var error = ""
    @Published var toast = ""
    @Published var sampledAt = Date()
    @Published var offline = true
    @Published var lastSync: Date?
    @Published var widgetSyncStatus = "尚未写入小组件"
    @Published private(set) var punching = false
    @Published private(set) var punchReviewMessage = ""
    @Published private(set) var canAcknowledgePunchReview = false
    private var pendingPunch: PendingPunch?
    private var cachedUID = 0
    private var refreshing = false

    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("worklog-state-v1.json")
    }
    private var sessionFingerprint: String {
        let value = (cookies.cookies ?? []).filter { owns($0) && $0.name == "wl_sess" }.map(\.value).sorted().joined()
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func saveCache() {
        guard rememberSession, state["user"]["id"].int > 0 || cachedUID > 0 else { return }
        let uid = cachedUID > 0 ? cachedUID : state["user"]["id"].int
        let payload: [String: Any] = ["uid": uid, "fingerprint": sessionFingerprint, "sampledAt": sampledAt.timeIntervalSince1970, "state": state.raw]
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: payload)
            try data.write(to: cacheURL, options: [.atomic, .completeFileProtection])
        } catch { /* A cache failure must not invalidate a confirmed server operation. */ }
    }
    private func restoreCache() {
        guard (cookies.cookies ?? []).contains(where: { owns($0) && ($0.expiresDate ?? .distantFuture) > Date() }),
              let data = try? Data(contentsOf: cacheURL),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["fingerprint"] as? String == sessionFingerprint,
              let stamp = object["sampledAt"] as? Double, let uid = object["uid"] as? Int, uid > 0,
              let saved = object["state"] as? [String: Any] else { return }
        cachedUID = uid
        state = J(saved)
        sampledAt = Date(timeIntervalSince1970: stamp)
        lastSync = sampledAt
        authenticated = true
        offline = true
        restoringSession = false
        writeWidgetSnapshot(stale: true)
    }


    @Published private(set) var widgetLocalWriteAt = UserDefaults.standard.object(forKey: "widget.local.write") as? Date
    @Published var widgetRemoteBusy = false
    @discardableResult private func writeWidgetSnapshot(stale: Bool) -> Bool {
        let saved = WidgetBridge.update(state: state, sampledAt: sampledAt, stale: stale)
        if saved {
            widgetLocalWriteAt = Date()
            UserDefaults.standard.set(widgetLocalWriteAt, forKey: "widget.local.write")
        }
        return saved
    }
    @Published var widgetRemoteMessage = ""
    private var widgetDeviceID: String {
        if let saved = UserDefaults.standard.string(forKey: "widget.device.id") { return saved }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "widget.device.id")
        return id
    }
    func configureWidgetRemote(enabled: Bool, includePay: Bool = false) async {
        guard authenticated, !offline, !busy, !widgetRemoteBusy else { widgetRemoteMessage = "请先联网同步后操作"; return }
        let generation = authGeneration
        widgetRemoteBusy = true
        defer { widgetRemoteBusy = false }
        do {
            if enabled {
                guard WidgetSnapshotStorage.available else { widgetRemoteMessage = "无法访问共享组，请检查签名"; return }
                let result = try await json("/api/widget/token", body: ["device_id": widgetDeviceID, "include_pay": includePay])
                let token = result["token"].string
                let expires = result["expires"].double
                guard token.hasPrefix("wlw_"), expires > Date().timeIntervalSince1970 else { throw APIError.invalidResponse }
                guard generation == authGeneration, authenticated else { return }
                guard result["include_pay"].jsonBool == includePay else {
                    _ = try? await json("/api/widget/revoke", body: ["device_id": widgetDeviceID])
                    throw APIError.server("服务器未确认请求的收入权限")
                }
                let saved = WidgetCredentialStorage.write(WidgetCredential(token: token, expires: expires, deviceID: widgetDeviceID, uid: state["user"]["id"].int, includePay: includePay))
                guard saved else {
                    _ = try? await json("/api/widget/revoke", body: ["device_id": widgetDeviceID])
                    throw APIError.server("只读授权无法保存，已尝试撤销服务器凭据")
                }
                widgetRemoteMessage = "已开启；系统决定实际刷新时机"
            } else {
                _ = try await json("/api/widget/revoke", body: ["device_id": widgetDeviceID])
                WidgetCredentialStorage.clear()
                widgetRemoteMessage = "已关闭并撤销本设备只读授权"
            }
            WidgetRemote.Diagnostic.clear()
            writeWidgetSnapshot(stale: offline)
        } catch { widgetRemoteMessage = error.localizedDescription }
    }

    var settings: J { state["settings"] }
    private(set) var selectedMonth: String?
    private let transport = WorkLogTransport(origin: WorkLogStore.baseURL)
    private let cookies = HTTPCookieStorage.shared
    private var rememberSession = true
    private var didRestoreCookies = false
    private var loadCount = 0
    private var authGeneration = 0
    private let cookieNames: Set<String> = ["wl_sess", "panel_sess", "gate_sess"]
    private let keychainService = "com.worklog.mobile.api-session"
    private let keychainAccount = "worklog-cookies-v1"

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = cookies
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration, delegate: transport, delegateQueue: nil)
    }()

    private enum APIError: LocalizedError {
        case invalidPath, invalidResponse, unauthorized, server(String)
        var errorDescription: String? {
            switch self {
            case .invalidPath: return "无效的接口地址"
            case .invalidResponse: return "服务器响应格式不正确"
            case .unauthorized: return "登录已过期，请重新登录"
            case .server(let message): return message
            }
        }
    }

    enum PunchAction: String { case `in`, out }

    private struct PunchState {
        struct Shift: Equatable {
            let start: String
            let end: String
        }

        let uid: Int
        let day: String
        let running: Bool
        let shifts: [Int: Shift]

        init?(_ value: J) {
            let uid = value["user"]["id"].int
            let day = value["today"].string
            guard uid > 0, !day.isEmpty, let running = value["running"].jsonBool,
                  let rows = value["shifts"].raw as? [[String: Any]] else { return nil }
            var shifts: [Int: Shift] = [:]
            for row in rows where row["date"] as? String == day {
                let id = J(row)["id"].int
                guard id > 0, shifts[id] == nil, let start = row["start"] as? String,
                      !start.isEmpty, let end = row["end"] as? String else { return nil }
                shifts[id] = Shift(start: start, end: end)
            }
            let open = shifts.values.filter { $0.end.isEmpty }
            guard running == !open.isEmpty,
                  !running || open.contains(where: { $0.start == value["running_start"].string }) else { return nil }
            self.uid = uid
            self.day = day
            self.running = running
            self.shifts = shifts
        }

        var openID: Int? { shifts.filter { $0.value.end.isEmpty }.keys.max() }
    }

    private struct PendingPunch {
        let action: PunchAction
        let before: PunchState
    }

    /// Restore only this service's Keychain cookies, then require whoami.uid > 0.
    func bootstrap() async {
        guard !busy else { return }
        restoringSession = true
        startupFailed = false
        beginLoading()
        defer { endLoading(); restoringSession = false }
        error = ""
        if !didRestoreCookies { restoreCookies(); didRestoreCookies = true; restoreCache() }
        do {
            let identity = try await json("/api/whoami")
            guard identity["uid"].int > 0 else {
                clearAuthentication()
                return
            }
            if cachedUID > 0 && cachedUID != identity["uid"].int {
                state = J(); monthData = J(); lastSync = nil
                try? FileManager.default.removeItem(at: cacheURL)
            }
            cachedUID = identity["uid"].int
            authenticated = true
            await refresh()
        } catch {
            if case APIError.unauthorized = error {
                startupFailed = false
            } else {
                startupFailed = !authenticated
                offline = true
            }
            report(error)
        }
    }

    func login(user: String, password: String, remember: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = ""
        toast = ""
        // Avoid accidentally persisting a previous account while changing users.
        clearCookies()
        try? FileManager.default.removeItem(at: cacheURL)
        cachedUID = 0; lastSync = nil; offline = true
        rememberSession = remember
        didRestoreCookies = true
        authGeneration += 1
        state = J()
        monthData = J()
        selectedMonth = nil
        authenticated = false
        do {
            let result = try await json("/api/login", body: [
                "user": user.trimmingCharacters(in: .whitespacesAndNewlines),
                "pass": password, "days": remember ? 365 : 1
            ])
            guard result["ok"].bool else { throw APIError.server(message(result, fallback: "登录失败")) }
            authenticated = true
            await refresh()
            if authenticated && error.isEmpty { toast = "登录成功" }
        } catch {
            clearAuthentication()
            report(error)
        }
    }

    /// Always remove local credentials, even if the server cannot be reached.
    func logout() async {
        guard !busy, !widgetRemoteBusy else { return }
        busy = true
        defer { busy = false }
        error = ""
        toast = ""
        if WidgetCredentialStorage.read() != nil {
            _ = try? await json("/api/widget/revoke", body: ["device_id": widgetDeviceID])
        }
        do { _ = try await json("/api/logout", body: [:]) }
        catch { report(error) }
        clearAuthentication()
        toast = "已退出登录"
    }

    /// Fetch state and refresh the previously selected calendar month, if any.
    func refresh() async { await refresh(allowDuringPunch: false) }

    private func refresh(allowDuringPunch: Bool) async {
        guard authenticated, !refreshing, (!punching || allowDuringPunch) else { return }
        refreshing = true
        beginLoading()
        defer { endLoading(); refreshing = false }
        error = ""
        let generation = authGeneration
        do {
            let result = try await json("/api/state")
            guard generation == authGeneration, authenticated else { return }
            if let pending = pendingPunch {
                guard let snapshot = PunchState(result), snapshot.uid == pending.before.uid else {
                    throw APIError.invalidResponse
                }
                updatePunchReview(pending, after: snapshot)
            }
            applyState(result)
            if let ym = selectedMonth { await loadMonth(ym) }
        } catch {
            markStateStale()
            if let pending = pendingPunch { updatePunchReview(pending, after: nil) }
            report(error)
        }
    }

    private func applyState(_ result: J) {
        var sample = result
        // earn.secs is rounded to whole minutes by the API; now carries the
        // missing server seconds. Preserve those before restarting the UI clock.
        let serverSecond = Int(result["now"].string.split(separator: ":").last.map(String.init) ?? "") ?? 0
        if result["running"].bool && (0...59).contains(serverSecond) {
            sample["earn"]["secs"] = J(result["earn"]["secs"].double + Double(serverSecond))
        }
        state = sample
        sampledAt = Date()
        lastSync = sampledAt
        cachedUID = result["user"]["id"].int
        offline = false
        saveCache()
        if rememberSession {
            let uid = state["user"]["id"].int
            let ym = state["month"]["ym"].string
            if uid > 0, validMonth(ym) {
                let summary: [String: Any] = ["ym": ym, "shifts": state["shifts"].raw, "leaves": state["leaves"].raw, "month": state["month"].raw, "prev": state["prev"].raw]
                let url = cacheURL.deletingLastPathComponent().appendingPathComponent("month-\(uid)-\(ym).json")
                if let data = try? JSONSerialization.data(withJSONObject: summary) { try? data.write(to: url, options: [.atomic, .completeFileProtection]) }
            }
        }
        let widgetSaved = writeWidgetSnapshot(stale: false)
        widgetSyncStatus = widgetSaved ? "小组件快照已写入并回读成功" : "小组件共享空间不可写，请检查重签权限"
    }

    private func markStateStale() {
        offline = true
        writeWidgetSnapshot(stale: true)
    }

    func fetchMonth(_ ym: String) async -> J? {
        guard authenticated, validMonth(ym) else { return nil }
        let uid = state["user"]["id"].int
        let file = cacheURL.deletingLastPathComponent().appendingPathComponent("month-\(uid)-\(ym).json")
        if offline {
            if let data = try? Data(contentsOf: file), let value = try? JSONSerialization.jsonObject(with: data) { return J(value) }
            error = "离线且此月份尚未缓存，请联网后重试"
            return nil
        }
        let generation = authGeneration
        do {
            let result = try await json("/api/month", query: [URLQueryItem(name: "ym", value: ym)])
            guard generation == authGeneration, authenticated else { return nil }
            if rememberSession, let data = try? JSONSerialization.data(withJSONObject: result.raw) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: [.atomic, .completeFileProtection])
            }
            return result
        } catch { report(error); return nil }
    }

    /// Calendar response: ym, shifts, leaves, month, prev. Does not replace state.
    func loadMonth(_ ym: String) async {
        guard authenticated else { return }
        guard validMonth(ym) else { error = "月份格式应为 YYYY-MM"; return }
        selectedMonth = ym
        beginLoading()
        defer { endLoading() }
        error = ""
        let generation = authGeneration
        do {
            guard let result = await fetchMonth(ym) else { return }
            guard generation == authGeneration, authenticated, selectedMonth == ym else { return }
            monthData = result
        } catch { report(error) }
    }

    var punchDisabled: Bool {
        !authenticated || busy || refreshing || offline || !punchReviewMessage.isEmpty
    }

    /// Compare a fresh preflight with the state shown at tap/confirmation time,
    /// then send at most one POST. A later observation is not a POST receipt.
    func punch(_ action: PunchAction, from displayedState: J) async {
        guard !punchDisabled else { return }
        guard let displayed = PunchState(displayedState) else {
            error = "当前打卡状态不完整，未提交。请刷新后核对。"
            return
        }
        busy = true
        punching = true
        defer { punching = false; busy = false }
        error = ""
        toast = ""
        let generation = authGeneration
        let before: PunchState
        do {
            let result = try await json("/api/state")
            guard generation == authGeneration, authenticated else { return }
            guard let snapshot = PunchState(result), snapshot.uid == displayed.uid else {
                throw APIError.invalidResponse
            }
            applyState(result)
            guard snapshot.day == displayed.day, snapshot.running == displayed.running,
                  snapshot.running == (action == .out), snapshot.shifts == displayed.shifts else {
                error = "服务器上的打卡状态已变化，本次未提交。请核对最新记录后再操作。"
                return
            }
            before = snapshot
        } catch {
            markStateStale()
            if case APIError.unauthorized = error { report(error) }
            else { self.error = "无法核对服务器状态，本次未提交打卡。请联网刷新后再操作。" }
            return
        }
        guard !Task.isCancelled else { return }

        let result: J
        do {
            result = try await json("/api/punch", body: ["action": action.rawValue], acceptBusinessRejection: true)
            guard result["ok"].jsonBool != nil else { throw APIError.invalidResponse }
        } catch APIError.unauthorized {
            error = "登录已过期，请重新登录后核对打卡记录。"
            return
        } catch {
            guard generation == authGeneration, authenticated else { return }
            let pending = PendingPunch(action: action, before: before)
            pendingPunch = pending
            updatePunchReview(pending, after: nil)
            // An unstructured read-only task can still check the server if the
            // original task was cancelled while awaiting the POST response.
            let check = Task { await self.reconcilePunch(pending, generation: generation) }
            await check.value
            return
        }

        guard generation == authGeneration, authenticated else { return }
        await refresh(allowDuringPunch: true)
        guard generation == authGeneration, authenticated else { return }
        if result["ok"].jsonBool == true {
            toast = message(result, fallback: "打卡成功")
        } else {
            error = message(result, fallback: "服务器拒绝了打卡请求")
        }
    }

    private func reconcilePunch(_ pending: PendingPunch, generation: Int) async {
        do {
            let result = try await json("/api/state")
            guard generation == authGeneration, authenticated else { return }
            guard let after = PunchState(result), after.uid == pending.before.uid else {
                throw APIError.invalidResponse
            }
            applyState(result)
            updatePunchReview(pending, after: after)
        } catch APIError.unauthorized {
            error = "打卡结果未确认，且登录已过期。请重新登录后先核对打卡记录，不要直接补打。"
        } catch {
            guard generation == authGeneration, authenticated else { return }
            markStateStale()
            updatePunchReview(pending, after: nil)
        }
    }

    private func updatePunchReview(_ pending: PendingPunch, after: PunchState?) {
        canAcknowledgePunchReview = after != nil
        guard let after else {
            punchReviewMessage = "未收到打卡确认，暂时无法核对服务器状态。请刷新并核对记录，不要重复打卡。"
            return
        }
        let before = pending.before
        let suffix = "无法确认是否由本次请求产生。请核对记录，不要直接补打。"
        guard after.day == before.day else {
            punchReviewMessage = "未收到打卡确认，服务器日期已变化。请核对 \(before.day) 与今日的记录，不要直接补打。"
            return
        }
        if pending.action == .in, !before.running, after.running,
           let id = after.openID, before.shifts[id] == nil, let shift = after.shifts[id] {
            punchReviewMessage = "未收到打卡确认；服务器现有新的上班记录（\(shift.start)）。" + suffix
        } else if pending.action == .out, let id = before.openID,
                  let prior = before.shifts[id], let shift = after.shifts[id],
                  shift.start == prior.start, !shift.end.isEmpty {
            punchReviewMessage = "未收到打卡确认；服务器显示原班次已结束（\(shift.end)）。" + suffix
        } else if after.running == before.running && after.shifts == before.shifts {
            punchReviewMessage = "未收到打卡确认；服务器暂未显示变化，不代表打卡失败。请核对记录，不要直接补打。"
        } else {
            punchReviewMessage = "未收到打卡确认；服务器记录有变化，但无法核实本次打卡。请核对记录，不要直接补打。"
        }
    }

    func acknowledgePunchReview() {
        guard !busy, !refreshing, !offline, canAcknowledgePunchReview else { return }
        clearPunchReview()
    }

    private func clearPunchReview() {
        pendingPunch = nil
        punchReviewMessage = ""
        canAcknowledgePunchReview = false
    }

    /// POST a same-origin API mutation; false for HTTP/business/network failures.
    /// Successful mutations refresh state and selected calendar month. A refresh
    /// failure does not change the returned mutation success (avoid duplicate POST).
    @discardableResult
    func mutate(_ path: String, body: [String: Any]) async -> Bool {
        guard authenticated, !busy, path != "/api/punch" else { return false }
        guard !offline else { error = "当前为离线缓存，请联网刷新后再操作"; return false }
        busy = true
        defer { busy = false }
        error = ""
        toast = ""
        do {
            let result = try await json(path, body: body)
            guard result["ok"].bool else { throw APIError.server(message(result, fallback: "操作失败")) }
            let notice = message(result, fallback: "已保存")
            await refresh()
            toast = notice
            return true
        } catch { report(error); return false }
    }

    /// GET /api/export?month=YYYY-MM; returns a private temporary XLSX file URL
    /// suitable for ShareLink / UIActivityViewController. Caller may delete it
    /// after sharing. No credentials or financial data are stored in UserDefaults.
    func export(_ ym: String) async -> URL? {
        guard authenticated, !busy else { return nil }
        guard validMonth(ym) else { error = "月份格式应为 YYYY-MM"; return nil }
        busy = true
        defer { busy = false }
        error = ""
        toast = ""
        do {
            let (data, response) = try await request("/api/export", query: [URLQueryItem(name: "month", value: ym)])
            let type = response.mimeType?.lowercased() ?? ""
            if type.contains("json") {
                let result = J(try JSONSerialization.jsonObject(with: data))
                throw APIError.server(message(result, fallback: "导出失败"))
            }
            // XLSX is a ZIP container. Reject HTML/login pages saved as spreadsheets.
            guard data.count >= 4, data.prefix(2) == Data([0x50, 0x4b]) else { throw APIError.invalidResponse }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("WorkLog-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("工时-\(ym).xlsx")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            toast = "报表已生成"
            return file
        } catch { report(error); return nil }
    }

    private func validMonth(_ ym: String) -> Bool {
        let parts = ym.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]) else { return false }
        return (1900...9999).contains(year) && (1...12).contains(month)
    }

    private func beginLoading() { loadCount += 1; loading = true }
    private func endLoading() { loadCount = max(0, loadCount - 1); loading = loadCount > 0 }
    private func message(_ result: J, fallback: String) -> String {
        if !result["msg"].string.isEmpty { return result["msg"].string }
        if !result["err"].string.isEmpty { return result["err"].string }
        return fallback
    }
    private func report(_ failure: Error) {
        if failure is CancellationError || (failure as NSError).code == NSURLErrorCancelled { return }
        error = failure.localizedDescription
    }
    private func clearAuthentication() {
        authGeneration += 1
        clearPunchReview()
        authenticated = false
        offline = true
        lastSync = nil
        cachedUID = 0
        try? FileManager.default.removeItem(at: cacheURL)
        WidgetCredentialStorage.clear()
        WidgetRemote.Diagnostic.clear()
        widgetLocalWriteAt = nil
        UserDefaults.standard.removeObject(forKey: "widget.local.write")
        WidgetBridge.clear()
        state = J()
        monthData = J()
        selectedMonth = nil
        clearCookies()
    }

    private func json(_ path: String, body: [String: Any]? = nil,
                      query: [URLQueryItem] = [], acceptBusinessRejection: Bool = false) async throws -> J {
        let (data, _) = try await request(path, body: body, query: query)
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: data) }
        catch { throw APIError.invalidResponse }
        guard object is [String: Any] else { throw APIError.invalidResponse }
        let result = J(object)
        if !acceptBusinessRejection, let success = result.dictionary["ok"] as? Bool, !success {
            throw APIError.server(message(result, fallback: "操作失败"))
        }
        return result
    }

    private func request(_ path: String, body: [String: Any]? = nil,
                         query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        // Caller cannot send credentials to another host or traverse out of /api/.
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("?"), !path.contains("#"),
              var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false) else { throw APIError.invalidPath }
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw APIError.invalidPath }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if path == "/api/state", body == nil { req.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control") }
        if let body = body {
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        // Explicit capture in addition to URLSession's normal cookie storage.
        var fields: [String: String] = [:]
        for (key, value) in http.allHeaderFields { fields[String(describing: key)] = String(describing: value) }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) where owns(cookie) {
            cookies.setCookie(cookie)
        }
        if http.statusCode == 401 {
            clearAuthentication()
            throw APIError.unauthorized
        }
        persistCookies()
        guard (200...299).contains(http.statusCode) else {
            let result = (try? JSONSerialization.jsonObject(with: data)).map { J($0) } ?? J()
            throw APIError.server(message(result, fallback: "请求失败（HTTP \(http.statusCode)）"))
        }
        return (data, http)
    }

    // Keychain contains cookies only, never the user's password. ThisDeviceOnly
    // prevents migration/synchronization; when-unlocked prevents background access.
    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }
    private func owns(_ cookie: HTTPCookie) -> Bool {
        cookieNames.contains(cookie.name) && cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == Self.baseURL.host
    }
    private func clearCookies() {
        for cookie in cookies.cookies ?? [] where owns(cookie) { cookies.deleteCookie(cookie) }
        SecItemDelete(keychainQuery as CFDictionary)
    }
    private func persistCookies() {
        guard rememberSession else { SecItemDelete(keychainQuery as CFDictionary); return }
        let records: [[String: Any]] = (cookies.cookies ?? []).filter {
            owns($0) && ($0.expiresDate ?? .distantFuture) > Date()
        }.map { cookie in
            var record: [String: Any] = ["name": cookie.name, "value": cookie.value,
                "domain": cookie.domain, "path": cookie.path, "secure": cookie.isSecure]
            if let expiration = cookie.expiresDate { record["expires"] = expiration.timeIntervalSince1970 }
            return record
        }
        guard !records.isEmpty, let data = try? JSONSerialization.data(withJSONObject: records) else {
            SecItemDelete(keychainQuery as CFDictionary)
            return
        }
        let status = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var entry = keychainQuery
            entry[kSecValueData as String] = data
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(entry as CFDictionary, nil)
        }
    }
    private func restoreCookies() {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let records = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        for record in records {
            guard let name = record["name"] as? String, let value = record["value"] as? String,
                  let domain = record["domain"] as? String, let path = record["path"] as? String else { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path,
                .secure: (record["secure"] as? Bool ?? true) ? "TRUE" : "FALSE"]
            if let stamp = record["expires"] as? Double {
                let expiration = Date(timeIntervalSince1970: stamp)
                guard expiration > Date() else { continue }
                properties[.expires] = expiration
            }
            if let cookie = HTTPCookie(properties: properties), owns(cookie) { cookies.setCookie(cookie) }
        }
    }
}
