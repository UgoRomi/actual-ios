import Foundation
import Synchronization

/// Actual's formatting settings, which sync between devices. Unset ones follow the device.
struct BudgetFormat: Decodable, Sendable, Equatable {
    /// comma-dot, dot-comma, space-comma, apostrophe-dot, or comma-dot-in.
    var numberFormat: String?
    var hideFraction: Bool
    /// Such as MM/dd/yyyy.
    var dateFormat: String?
    /// 0 is Sunday.
    var firstDayOfWeekIdx: Int?
    /// How far ahead registers list upcoming scheduled transactions: 1, 7, 14, oneMonth, or currentMonth.
    var upcomingLength: String? = nil
    /// Actual's category learning: categorizing transactions updates each payee's category rule.
    var learnCategories = true

    static let numberFormats: [(value: String, label: String)] = [
        ("comma-dot", "1,000.33"), ("dot-comma", "1.000,33"), ("space-comma", "1\u{202F}000,33"),
        ("apostrophe-dot", "1’000.33"), ("comma-dot-in", "1,00,000.33"),
    ]
    static let dateFormats = ["MM/dd/yyyy", "dd/MM/yyyy", "yyyy-MM-dd", "MM.dd.yyyy", "dd.MM.yyyy", "dd-MM-yyyy"]

    /// The locale Actual formats numbers with for this setting (shared/util.ts getNumberFormat).
    var locale: Locale? {
        switch numberFormat {
        case "comma-dot": Locale(identifier: "en_US")
        case "dot-comma": Locale(identifier: "de_DE")
        case "space-comma": Locale(identifier: "fr_FR")
        case "apostrophe-dot": Locale(identifier: "de_CH")
        case "comma-dot-in": Locale(identifier: "en_IN")
        default: nil
        }
    }
}

enum Money {
    private static let preference = Mutex<(locale: Locale?, hideFraction: Bool)>((nil, false))

    /// Formats amounts as the budget's settings ask, as Actual does on every device.
    static func configure(_ format: BudgetFormat?) {
        preference.withLock { $0 = (format?.locale, format?.hideFraction ?? false) }
    }
    /// The budget's number format, or the device's.
    static var locale: Locale { preference.withLock { $0.locale } ?? .current }
    static var hidesFraction: Bool { preference.withLock { $0.hideFraction } }

    static func formatted(_ minorUnits: Int, currency: String = "", locale: Locale = Money.locale) -> String {
        formatted(minorUnits, formatter: formatter(currency: currency, locale: locale))
    }

    static func formatter(currency: String, locale: Locale) -> NumberFormatter {
        let digits = hidesFraction ? 0 : 2
        return FormatterCache.shared.formatter("display-\(digits)", currency, locale) {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = currency.isEmpty ? .decimal : .currency
            if !currency.isEmpty { formatter.currencyCode = currency }
            formatter.minimumFractionDigits = digits
            formatter.maximumFractionDigits = digits
            return formatter
        }
    }

    static func formatted(_ minorUnits: Int, formatter: NumberFormatter) -> String {
        return formatter.string(from: NSDecimalNumber(decimal: Decimal(minorUnits) / 100)) ?? "—"
    }

    /// An amount for an amount field, with thousands separators as Actual's amount inputs show it.
    static func editable(_ minorUnits: Int, locale: Locale = Money.locale) -> String {
        let formatter = FormatterCache.shared.formatter("editable", "", locale) {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
            return formatter
        }
        return formatter.string(from: NSDecimalNumber(decimal: Decimal(minorUnits) / 100)) ?? ""
    }

    /// Parse the whole localized input: a number, or a calculation with + − × ÷ and parentheses,
    /// as Actual's amount fields accept. Arithmetic is exact, without floating-point rounding.
    /// As in Actual, a calculation's result is rounded to the cent; a lone number may not have fractional cents.
    static func parse(_ text: String, locale: Locale = Money.locale) -> Int? {
        let formatter = FormatterCache.shared.formatter("parse", "", locale) {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.generatesDecimalNumbers = true
            return formatter
        }
        // As Actual does, ignore spaces, including a space used as the grouping separator.
        var input = text.replacingOccurrences(of: formatter.minusSign ?? "-", with: "-")
        input.unicodeScalars.removeAll { CharacterSet.whitespacesAndNewlines.contains($0) }
        let symbols: [Character: Character] = ["−": "-", "×": "*", "÷": "/"]
        var calculation = Calculation(characters: input.map { symbols[$0] ?? $0 }) { number($0, formatter: formatter) }
        guard let value = calculation.expression(), calculation.isAtEnd, !value.isNaN else { return nil }
        var cents = value * 100
        // Actual's Math.round: to the nearest cent, halves upward.
        var shifted = cents + Decimal(sign: .plus, exponent: -1, significand: 5)
        NSDecimalRound(&cents, &shifted, 0, .down)
        guard calculation.calculated || cents == value * 100 else { return nil }
        // Actual stores exact JS integers; stay within that range at the bridge boundary.
        guard cents >= -9_007_199_254_740_991, cents <= 9_007_199_254_740_991 else { return nil }
        return NSDecimalNumber(decimal: cents).intValue
    }

    /// One number of an amount entry, in the locale's format.
    private static func number(_ text: String, formatter: NumberFormatter) -> Decimal? {
        let decimalSeparator = formatter.decimalSeparator ?? "."
        let groupingSeparator = formatter.groupingSeparator ?? ","
        var normalized = text.replacingOccurrences(of: groupingSeparator, with: "")
        normalized = normalized.replacingOccurrences(of: decimalSeparator, with: ".")
        normalized = normalized.map { character in
            character.wholeNumberValue.map(String.init) ?? String(character)
        }.joined()
        guard normalized.range(of: "^(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)$", options: .regularExpression) != nil,
              formatter.number(from: text) != nil else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// Quick amounts for a split's parts, in minor units.
enum SplitAmounts {
    /// The total shared among `count` parts. As in Actual's Distribute, leftover cents go to the first parts.
    static func even(_ total: Int, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let share = total / count, extra = total - share * count
        return (0..<count).map { share + ($0 < abs(extra) ? extra.signum() : 0) }
    }

    /// What one part needs for the parts to add up to the total, given the other parts' amounts.
    static func remaining(_ total: Int, others: [Int]) -> Int {
        total - others.reduce(0, +)
    }
}

/// Actual's amount arithmetic (loot-core's `evalArithmetic`) with exact decimals. Like Actual's
/// calculator keypad, it offers + - * / and parentheses, but not `^`.
private struct Calculation {
    let characters: [Character]
    let number: (String) -> Decimal?
    var index = 0
    /// Whether the input used an operator or parentheses, rather than being a lone number.
    var calculated = false

    var isAtEnd: Bool { index == characters.count }
    private var next: Character? { index < characters.count ? characters[index] : nil }

    mutating func expression() -> Decimal? {
        guard var value = term() else { return nil }
        while let operation = next, operation == "+" || operation == "-" {
            index += 1
            calculated = true
            guard let right = term() else { return nil }
            value = operation == "+" ? value + right : value - right
        }
        return value
    }

    private mutating func term() -> Decimal? {
        guard var value = factor() else { return nil }
        while let operation = next, operation == "*" || operation == "/" {
            index += 1
            calculated = true
            guard let right = factor() else { return nil }
            value = operation == "*" ? value * right : value / right
        }
        return value
    }

    private mutating func factor() -> Decimal? {
        switch next {
        case "-":
            index += 1
            return factor().map { -$0 }
        case "+":
            index += 1
            return factor()
        case "(":
            index += 1
            calculated = true
            guard let value = expression(), next == ")" else { return nil }
            index += 1
            return value
        default:
            let start = index
            while let character = next, !"+-*/()".contains(character) { index += 1 }
            return start == index ? nil : number(String(characters[start..<index]))
        }
    }
}

/// Number formatters are costly to create, and every amount on screen needs one.
/// Cached formatters are configured once and never changed afterward.
private final class FormatterCache: Sendable {
    static let shared = FormatterCache()
    private let formatters = Mutex<[String: NumberFormatter]>([:])

    func formatter(_ purpose: String, _ currency: String, _ locale: Locale, make: () -> NumberFormatter) -> NumberFormatter {
        // Separators too: a changed number format need not change the identifier.
        let key = [purpose, currency, locale.identifier, locale.decimalSeparator ?? "", locale.groupingSeparator ?? ""]
            .joined(separator: "|")
        return formatters.withLock { formatters in
            if let formatter = formatters[key] { return formatter }
            let formatter = make()
            formatters[key] = formatter
            return formatter
        }
    }
}

enum BudgetDate {
    // Fixed formats in the Gregorian calendar; configured once, then only read.
    private static let monthFormatter = formatter("yyyy-MM")
    private static let dayFormatter = formatter("yyyy-MM-dd")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
    private static let preference = Mutex<(dateFormatter: DateFormatter?, firstWeekday: Int?)>((nil, nil))

    /// Shows dates and weeks as the budget's settings ask.
    static func configure(_ format: BudgetFormat?) {
        let dateFormatter = format?.dateFormat.map { pattern in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = pattern
            return formatter
        }
        preference.withLock {
            $0 = (dateFormatter, format?.firstDayOfWeekIdx.map { $0 + 1 })
        }
    }

    /// The device's calendar, starting the week on the budget's first day.
    static var calendar: Calendar {
        var calendar = Calendar.autoupdatingCurrent
        if let weekday = preference.withLock({ $0.firstWeekday }) { calendar.firstWeekday = weekday }
        return calendar
    }

    /// A day as the budget's date format writes it, or in the device's medium style.
    static func display(_ day: String) -> String {
        guard let date = Self.date(day) else { return day }
        guard let formatter = preference.withLock({ $0.dateFormatter }) else {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return formatter.string(from: date)
    }

    static func month(_ date: Date) -> String { monthFormatter.string(from: date) }
    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    static func date(_ string: String) -> Date? { dayFormatter.date(from: string) }
}
