import Foundation

struct PayrollDeductions: Codable, Equatable {
    static let zero = Self(insuranceCents: 0, housingCents: 0)

    let insuranceCents: Int64
    let housingCents: Int64

    var isValid: Bool {
        (0...PayrollMoney.inputLimit).contains(insuranceCents) &&
        (0...PayrollMoney.inputLimit).contains(housingCents)
    }
    var total: Int64 { insuranceCents + housingCents }
}

/// Manual inputs and reconciliation arithmetic use integer cents, avoiding floating-point subtraction.
enum PayrollMoney {
    static let inputLimit: Int64 = 100_000_000_000 // ¥1 billion, the existing actual-pay limit.

    static func parse(_ input: String, emptyAsZero: Bool = false) -> Int64? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "．", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        if value.isEmpty { return emptyAsZero ? 0 : nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let whole = parts[0].isEmpty ? 0 : Int64(parts[0])
        guard let whole, whole <= inputLimit / 100 else { return nil }
        var cents = whole * 100
        if parts.count == 2 {
            let fraction = parts[1]
            guard (1...2).contains(fraction.count), let digits = Int64(fraction) else { return nil }
            cents += fraction.count == 1 ? digits * 10 : digits
        }
        return cents <= inputLimit ? cents : nil
    }

    /// Convert legacy Double snapshots and cent-rounded server amounts for display and arithmetic.
    static func cents(_ yuan: Double) -> Int64? {
        let scaled = (yuan * 100).rounded()
        // With this boundary, arithmetic with two manual deductions and differences cannot overflow.
        guard scaled.isFinite, abs(scaled) <= 1_000_000_000_000_000 else { return nil }
        return Int64(scaled)
    }

    static func decimal(_ cents: Int64) -> String {
        let magnitude = cents.magnitude
        let fraction = magnitude % 100
        return (cents < 0 ? "-" : "") + String(magnitude / 100) + "." +
            (fraction < 10 ? "0" : "") + String(fraction)
    }

    static func cash(_ cents: Int64) -> String { "¥" + decimal(cents) }
}

struct PayrollEntry: Codable {
    let uid: Int
    let month: String
    let expected: Double // Historical server gross; keep the original key and type.
    let actual: Double
    let note: String
    let savedAt: Date
    let deductions: PayrollDeductions? // Absent in older records; not assumed to be a historical zero.
}

/// No shared defaults or App Group: per-account files in the app's private Application Support.
enum PayrollDisk {
    private struct DeductionRecord: Codable {
        let uid: Int
        let month: String
        let deductions: PayrollDeductions
    }

    private static func url(uid: Int, month: String, suffix: String) throws -> URL {
        guard uid > 0, month.utf8.count == 7,
              month.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var root = support.appendingPathComponent("LocalPayroll", isDirectory: true)
        let account = root.appendingPathComponent("account-\(uid)", isDirectory: true)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: attributes)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        try manager.createDirectory(at: account, withIntermediateDirectories: true, attributes: attributes)
        return account.appendingPathComponent(month + suffix)
    }

    private static func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private static func write<T: Encodable>(_ value: T, to file: URL) throws {
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtection])
    }

    static func load(uid: Int, month: String) throws -> PayrollEntry? {
        let file = try url(uid: uid, month: month, suffix: ".json")
        guard let entry = try read(PayrollEntry.self, from: file) else { return nil }
        guard entry.uid == uid, entry.month == month, PayrollMoney.cents(entry.expected) != nil,
              entry.actual >= 0, PayrollMoney.cents(entry.actual) != nil, entry.deductions?.isValid != false else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entry
    }

    static func save(_ entry: PayrollEntry) throws {
        try write(entry, to: url(uid: entry.uid, month: entry.month, suffix: ".json"))
    }

    static func loadDeductions(uid: Int, month: String) throws -> PayrollDeductions? {
        let file = try url(uid: uid, month: month, suffix: "-deductions.json")
        guard let record = try read(DeductionRecord.self, from: file) else { return nil }
        guard record.uid == uid, record.month == month, record.deductions.isValid else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return record.deductions
    }

    static func saveDeductions(_ deductions: PayrollDeductions, uid: Int, month: String) throws {
        guard deductions.isValid else { throw CocoaError(.fileWriteUnknown) }
        let file = try url(uid: uid, month: month, suffix: "-deductions.json")
        try write(DeductionRecord(uid: uid, month: month, deductions: deductions), to: file)
    }
}
