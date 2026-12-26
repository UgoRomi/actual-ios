import Foundation

enum JSONValue: Codable, Sendable, Equatable {
    /// Amounts are always exact integers; `double` carries other numbers, such as percentages.
    case null, bool(Bool), number(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .number(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

struct BudgetFile: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let cloudFileId: String?
}

struct Bootstrap: Decodable, Sendable {
    let budgets: [BudgetFile]
    let activeBudgetId: String?
}

struct BudgetListing: Decodable, Sendable { let budgets: [BudgetFile] }

enum LoginMethod: String, Decodable, Sendable { case password, openid }

/// How a server lets people sign in, its active method first.
struct LoginOptions: Decodable, Sendable {
    let methods: [LoginMethod]
    /// False until someone signs in with OpenID; that person becomes the server owner.
    let ownerCreated: Bool
}

struct OpenIDStart: Decodable, Sendable { let url: String }

/// Actual's OpenID callback sends the session token to `returnURL/openid-cb?token=…`.
/// It accepts return addresses on the server's host or localhost.
enum OpenIDCallback {
    static let scheme = "actualnative"
    static let returnURL = "\(scheme)://localhost"

    static func token(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "localhost", url.path == "/openid-cb",
              let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "token" })?.value,
              !token.isEmpty else { return nil }
        return token
    }
}

/// The open budget's metadata, accounts with balances, and payees.
struct BudgetOverview: Decodable, Sendable {
    var localBudgetId: String? = nil
    let budgetName: String
    let cloudFileId: String?
    let currencyCode: String
    let syncWarning: SyncWarning?
    /// Actual's formatting settings for this budget.
    var format: BudgetFormat? = nil
    var accounts: [Account]
    let payees: [Payee]
    /// Payees that pickers list first, as Actual's "Suggested Payees": favorites, then common payees.
    var suggestedPayeeIds: [String] = []
    var tags: [Tag] = []

    /// Local settings follow the budget file, independent of its display name.
    var paymentAccountKey: String? { localBudgetId.map { "paymentAccount.\($0)" } }

    func paymentAccount(preferred: String, register: String?) -> String {
        if let register { return register }
        if preferred.isEmpty { return openAccounts.first?.id ?? "" }
        // Never silently switch accounts if the user's chosen account was closed or deleted.
        return openAccounts.contains { $0.id == preferred } ? preferred : ""
    }

    var openAccounts: [Account] { accounts.filter { !$0.closed } }
}

struct SyncWarning: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable {
        /// Another device's changes were discarded. The user may continue, as in Actual.
        case dropped
        /// Changes from a newer Actual version wait for an app update.
        case newerVersion = "newer-version"
    }
    let kind: Kind
    let message: String
}

struct Account: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    var balance: Int
    let offbudget: Bool
    let closed: Bool
    var bankSyncEnabled: Bool? = nil
    var bankSyncStatus: String? = nil
    var lastBankSync: String? = nil
    var clearedBalance: Int? = nil
    /// The latest balance reported by a linked bank.
    var bankBalance: Int? = nil
    var lastReconciled: String? = nil
    var notes: String? = nil

    var canSyncBank: Bool { bankSyncEnabled == true && !closed }
    var lastBankSyncDate: Date? { Self.date(lastBankSync) }
    var lastReconciledDate: Date? { Self.date(lastReconciled) }
    /// Actual stores these times as milliseconds in a string.
    private static func date(_ milliseconds: String?) -> Date? {
        guard let milliseconds, let value = Double(milliseconds), value.isFinite else { return nil }
        return Date(timeIntervalSince1970: value / 1000)
    }
    var bankSyncNeedsAttention: Bool {
        guard let bankSyncStatus else { return false }
        return !["ok", "pending", "sync-requested"].contains(bankSyncStatus)
    }
}

struct BankSyncResult: Decodable, Sendable {
    let accounts: [BankSyncAccountResult]
}

struct BankSyncAccountResult: Decodable, Identifiable, Sendable {
    let accountId: String
    let added: Int
    let updated: Int
    let error: String?
    var id: String { accountId }
}

struct Payee: Decodable, Identifiable, Sendable { let id: String; let name: String; var favorite = false }

/// The payee picker's lists for a search. It runs on every keystroke, so each list
/// is built once in linear time; a budget can hold thousands of payees.
struct PayeeSearch {
    /// As Actual's payee autocomplete: favorites and common payees first, under "Suggested Payees".
    let suggested: [Payee]
    /// The other matching payees, in their order.
    let others: [Payee]
    /// Actual reuses a payee whose name differs only in case, so do not offer to add one.
    let canAdd: Bool

    init(payees: [Payee], suggestedIDs: [String], query: String) {
        let matches = query.isEmpty ? payees : payees.filter { $0.name.localizedCaseInsensitiveContains(query) }
        let byID = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        suggested = suggestedIDs.compactMap { byID[$0] }
        let suggestedIDs = Set(suggested.map(\.id))
        others = matches.filter { !suggestedIDs.contains($0.id) }
        canAdd = !query.isEmpty && !payees.contains { $0.name.compare(query, options: .caseInsensitive) == .orderedSame }
    }
}

/// A tag for #tags in notes, as Actual's tags page lists them.
struct Tag: Decodable, Identifiable, Sendable, Hashable {
    let id: String
    let tag: String
    /// A hex color, such as #7C3AED; nil uses Actual's default tag color.
    let color: String?
    let description: String?
    let hidden: Bool
}

/// Actual's #tags in notes: a # then anything but whitespace or #, where ## escapes a tag.
enum NoteTags {
    static func extract(_ notes: String?) -> [String] {
        guard let notes, notes.contains("#") else { return [] }
        var tags: [String] = []
        var index = notes.startIndex
        while let hash = notes[index...].firstIndex(of: "#") {
            let next = notes.index(after: hash)
            // A doubled # is an escaped tag.
            if hash > notes.startIndex, notes[notes.index(before: hash)] == "#" { index = next; continue }
            if next < notes.endIndex, notes[next] == "#" { index = notes.index(after: next); continue }
            let end = notes[next...].firstIndex { $0 == "#" || $0.isWhitespace } ?? notes.endIndex
            if end > next {
                let tag = String(notes[next..<end])
                if !tags.contains(tag) { tags.append(tag) }
            }
            index = end
            if index == notes.endIndex { break }
        }
        return tags
    }
}

/// A payee on Actual's payees page: how many rules use it, and whether any transaction does.
struct ManagedPayee: Decodable, Identifiable, Sendable, Hashable {
    let id: String
    let name: String
    let ruleCount: Int
    let unused: Bool
    /// Whether categorizing this payee's transactions updates its category rule, as Actual's payee menu sets.
    let learnCategories: Bool
    /// Favorites lead payee pickers' suggestions.
    let favorite: Bool
    /// A transfer payee stands for an account: only its rules are managed here.
    let isTransfer: Bool

    /// As Actual's payees page labels transfer payees.
    var label: String { isTransfer ? "Transfer: \(name)" : name }
}
