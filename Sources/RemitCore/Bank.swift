import Foundation

public enum CSV {
    /// Parses delimited text: quoted fields, doubled quotes, line breaks inside quotes, and LF, CRLF or CR endings.
    /// The delimiter is whichever of comma, semicolon or tab the first line uses most.
    public static func parse(_ input: String) -> [[String]] {
        var text = Substring(input)
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        let firstLine = text.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }
        let delimiter: Character = [",", ";", "\t"].max { a, b in
            firstLine.filter { $0 == a }.count < firstLine.filter { $0 == b }.count
        } ?? ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var wasQuoted = false
        var i = text.startIndex
        func endRow() {
            row.append(field)
            if !(row.count == 1 && row[0].isEmpty && !wasQuoted) { rows.append(row) }
            row = []; field = ""; wasQuoted = false
        }
        while i < text.endIndex {
            let ch = text[i]
            if quoted {
                if ch == "\"" {
                    let next = text.index(after: i)
                    if next < text.endIndex, text[next] == "\"" { field.append("\""); i = next } else { quoted = false }
                } else { field.append(ch) }
            } else if ch == "\"" && field.isEmpty {
                quoted = true; wasQuoted = true
            } else if ch == delimiter {
                row.append(field); field = ""
            } else if ch == "\n" || ch == "\r" || ch == "\r\n" {
                endRow()
            } else { field.append(ch) }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    public static func field(_ s: String) -> String {
        // A leading = + - @ would run as a formula when the export is opened in a spreadsheet. A plain negative amount is only a number.
        var v = s
        if let first = v.first, "=+-@\t\r".contains(first), !(first == "-" && v.dropFirst().allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }) { v = "'" + v }
        return v.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }
}

public struct Allocation: Codable, Equatable, Sendable {
    public var invoiceId: Int64
    public var number: String
    public var customerName: String
    public var amount: Int64
    public var balance: Int64
}

public struct AllocationInput: Codable, Sendable {
    public var invoiceId: Int64
    public var amount: Int64
    public init(invoiceId: Int64, amount: Int64) { self.invoiceId = invoiceId; self.amount = amount }
}

public struct Suggestion: Codable, Equatable, Sendable {
    public var allocations: [Allocation]
    /// 0 to 100. 90 and above, with nothing left over and no rival, is applied without asking.
    public var score: Int
    public var reasons: [String]
    public var auto: Bool
    public var leftover: Int64
}

public struct BankLine: Codable, Sendable {
    public var id: Int64
    public var day: Day
    public var amount: Int64
    public var currency: String
    public var description: String
    /// unmatched, partial, matched or ignored.
    public var state: String
    public var allocated: Int64
    public var remaining: Int64
    public var payments: [Payment]
    public var suggestion: Suggestion?
    /// A payment already entered by hand that looks like this same money: from the same payer, for the same amount, within days.
    public var alreadyEntered: Payment?
}

public struct ImportResult: Codable, Equatable, Sendable {
    public var added = 0
    public var duplicates = 0
    public var skippedDebits = 0
    public var autoMatched = 0
    public var errors: [String] = []
}

/// One imported file, and how many of its deposits are in the books.
public struct Statement: Codable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var importedAt: Int64
    public var deposits: Int64
    /// Of those, how many have paid an invoice, in full or in part.
    public var placed: Int64
}

public struct LearnedPayer: Codable, Equatable, Sendable {
    public var id: Int64
    /// The payer as the bank writes them, with references and bank jargon removed.
    public var payer: String
    public var customerId: Int64
    public var customerName: String
    public var uses: Int64
    public var learnedAt: Int64
}

public struct OpenInvoice: Equatable, Sendable {
    public var id: Int64
    public var number: String
    public var customerId: Int64
    public var customerName: String
    public var balance: Int64
    public var dueDay: Day
    public var issueDay: Day?
    /// The number and name as the matcher compares them, worked out once and not again for every deposit.
    let reference: Matcher.Reference
    let nameWords: [String]
    public init(id: Int64, number: String, customerId: Int64, customerName: String, balance: Int64, dueDay: Day, issueDay: Day? = nil) {
        self.id = id; self.number = number; self.customerId = customerId; self.customerName = customerName
        self.balance = balance; self.dueDay = dueDay; self.issueDay = issueDay
        reference = Matcher.Reference(number); nameWords = Matcher.nameWords(customerName)
    }
}

/// Works out which invoices a bank deposit pays, from nothing but its amount and its description.
public enum Matcher {
    static let noise: Set<String> = ["LTD", "LIMITED", "INC", "LLC", "LLP", "PLC", "GMBH", "CORP", "CO", "COMPANY", "THE", "AND",
                                     "GROUP", "HOLDINGS", "PAYMENT", "TRANSFER", "FROM", "FOR", "REF", "INVOICE", "BACS", "ACH", "FPS", "WIRE"]

    static func tokens(_ s: String) -> [String] {
        s.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Words a bank adds to a line that say nothing about who paid.
    static let bankWords: Set<String> = ["FASTER", "PAYMENTS", "CREDIT", "DEPOSIT", "TFR", "FPI", "BGC", "SEPA", "DIRECT", "ONLINE",
                                         "BANK", "BANKING", "RECEIVED", "INCOMING", "GIRO", "CHAPS", "SWIFT", "INV", "PART", "FULL", "BALANCE"]

    /// What is left of a bank line when references, dates and bank jargon are taken away: the payer, as that
    /// bank writes them. Two lines from the same payer give the same key even when the reference differs.
    public static func payerKey(_ description: String) -> String {
        let words = tokens(description).filter { word in
            word.count >= 2 && !word.contains(where: \.isNumber) && !noise.contains(word) && !bankWords.contains(word)
        }
        guard words.contains(where: { $0.count >= 4 }) else { return "" }      // initials alone identify nobody
        return words.joined(separator: " ")
    }

    static func squash(_ s: String) -> String { String(s.uppercased().filter { $0.isLetter || $0.isNumber }) }

    /// An invoice number, taken apart the way it is looked for.
    struct Reference: Equatable, Sendable {
        let needle: [Character]
        let letters: String
        let sequence: Int?
        init(_ number: String) {
            let target = squash(number)
            let digits = String(target.reversed().prefix { $0.isNumber }.reversed())
            needle = Array(target)
            letters = String(target.dropLast(digits.count))
            sequence = Int(digits)
        }
    }

    /// A bank description, taken apart once for all the invoices it is held against.
    struct Reading {
        let squashed: String
        let hay: [Character]
        let words: Set<String>
        /// The words that end in digits: what comes before them, how many digits, and the number they make.
        let numbered: [(letters: String, digits: Int, value: Int)]
        init(_ description: String) {
            squashed = squash(description)
            hay = Array(squashed)
            words = Set(tokens(description))
            // Words are split on spaces only, so "PO-0042" stays one word and its PO prefix rules it out.
            numbered = description.uppercased().split(whereSeparator: { $0.isWhitespace || ",;:()[]".contains($0) }).compactMap {
                let token = squash(String($0))
                let digits = String(token.reversed().prefix { $0.isNumber }.reversed())
                guard !digits.isEmpty, digits.count <= 12, let value = Int(digits) else { return nil }
                return (String(token.dropLast(digits.count)), digits.count, value)
            }
        }
    }

    /// 2 when the description carries the invoice number itself, 1 when it carries just its digits, else 0.
    static func referenceStrength(number: String, description: String) -> Int { strength(of: Reference(number), in: Reading(description)) }

    static func strength(of reference: Reference, in text: Reading) -> Int {
        let needle = reference.needle, hay = text.hay
        guard let first = needle.first else { return 0 }
        if hay.count >= needle.count {
            for start in 0...(hay.count - needle.count) where hay[start] == first && hay[start..<start + needle.count].elementsEqual(needle) {
                // INV-0042 must not match inside INV-00421, nor 0042 inside 10042.
                let after = start + needle.count
                if after < hay.count, hay[after].isNumber { continue }
                if first.isNumber, start > 0, hay[start - 1].isNumber { continue }
                return 2
            }
        }
        guard let sequence = reference.sequence else { return 0 }
        for word in text.numbered where word.value == sequence {
            if !word.letters.isEmpty { if word.letters == reference.letters { return 2 } else { continue } }
            if word.digits >= 3 { return 1 }
        }
        return 0
    }

    /// The words of a customer's name that tell them from another.
    static func nameWords(_ name: String) -> [String] { tokens(name).filter { $0.count >= 3 && !noise.contains($0) } }

    /// The share of the customer's distinctive name words that appear in the description, and nothing at all
    /// unless the first of them does.
    static func nameScore(name: String, description: String) -> Double { score(nameWords(name), in: Reading(description)) }

    /// The word that opens a name is the one that is theirs: the rest is often what they do or where they are.
    /// "SMILE DENTAL CARE" shares a word with Brightwater Dental Group and is somebody else.
    static func score(_ words: [String], in text: Reading) -> Double {
        func found(_ word: String) -> Bool { text.words.contains(word) || (word.count >= 5 && text.squashed.contains(word)) }
        guard let first = words.first, found(first) else { return 0 }
        return Double(words.filter(found).count) / Double(words.count)
    }

    /// `knownPayer` is the customer a person has matched this payer to before, if any. `day` is when the money arrived.
    public static func suggest(amount: Int64, description: String, open: [OpenInvoice], knownPayer: Int64? = nil, day: Day? = nil) -> Suggestion? {
        guard amount > 0, !open.isEmpty else { return nil }
        var candidates: [Suggestion] = []
        func alloc(_ inv: OpenInvoice, _ amount: Int64) -> Allocation {
            Allocation(invoiceId: inv.id, number: inv.number, customerName: inv.customerName, amount: amount, balance: inv.balance)
        }
        func add(_ allocations: [Allocation], _ score: Int, _ reasons: [String]) {
            let used = allocations.reduce(Int64(0)) { $0 + $1.amount }
            candidates.append(Suggestion(allocations: allocations, score: score, reasons: reasons, auto: false, leftover: amount - used))
        }
        let byDue = open.sorted { $0.dueDay != $1.dueDay ? $0.dueDay < $1.dueDay : $0.id < $1.id }
        let text = Reading(description)
        let strength = Dictionary(uniqueKeysWithValues: byDue.map { ($0.id, self.strength(of: $0.reference, in: text)) })
        var names: [Int64: Double] = [:]
        for inv in byDue where names[inv.customerId] == nil { names[inv.customerId] = score(inv.nameWords, in: text) }
        var learned: Int64?
        if let knownPayer, let score = names[knownPayer], score < 0.5 {
            names[knownPayer] = 1
            learned = knownPayer
        }
        func who(_ inv: OpenInvoice) -> String {
            inv.customerId == learned ? "you matched this payer to \(inv.customerName) before" : "payer name matches \(inv.customerName)"
        }

        // 1. The description quotes invoice numbers.
        let quoted = byDue.filter { strength[$0.id] == 2 }
        if !quoted.isEmpty {
            let owed = quoted.reduce(Int64(0)) { $0 + $1.balance }
            let refs = quoted.map { "quotes \($0.number)" }
            if amount == owed {
                add(quoted.map { alloc($0, $0.balance) }, 99, refs + ["amount matches exactly"])
            } else if amount < owed {
                var left = amount
                var parts: [Allocation] = []
                for inv in quoted where left > 0 {
                    let take = min(left, inv.balance)
                    parts.append(alloc(inv, take))
                    left -= take
                }
                add(parts, quoted.count == 1 ? 80 : 70, refs + ["amount is less than the balance: a part payment"])
            } else {
                add(quoted.map { alloc($0, $0.balance) }, 60, refs + ["amount is more than the balance"])
            }
        }

        // 2. The amount equals one invoice's balance.
        let exact = byDue.filter { $0.balance == amount }
        for inv in exact {
            if strength[inv.id] == 1 {
                add([alloc(inv, amount)], 90, ["mentions \(inv.number.filter(\.isNumber))", "amount matches exactly"])
            } else if (names[inv.customerId] ?? 0) >= 0.5 {
                let rivals = exact.filter { (names[$0.customerId] ?? 0) >= 0.5 }.count
                add([alloc(inv, amount)], rivals == 1 ? 92 : 75,
                    [who(inv), rivals == 1 ? "amount matches exactly" : "amount matches \(rivals) invoices; the oldest is suggested"])
            } else {
                add([alloc(inv, amount)], exact.count == 1 ? 70 : 45,
                    [exact.count == 1 ? "the only unpaid invoice for this amount" : "one of \(exact.count) unpaid invoices for this amount"])
            }
        }

        // 3. The payer is recognised and the amount covers several of their invoices.
        let groups = Dictionary(grouping: byDue.filter { (names[$0.customerId] ?? 0) >= 0.5 }, by: \.customerId)
        for (_, invoices) in groups.sorted(by: { $0.key < $1.key }) {
            let name = who(invoices[0])
            let owed = invoices.reduce(Int64(0)) { $0 + $1.balance }
            if invoices.count >= 2, owed == amount {
                add(invoices.map { alloc($0, $0.balance) }, 93, [name, "amount pays all \(invoices.count) of their unpaid invoices"])
            } else if invoices.count >= 3, invoices.count <= 16, amount < owed {
                let sets = subsets(of: invoices, summingTo: amount, limit: 3)
                if let first = sets.first {
                    add(first.map { alloc($0, $0.balance) }, sets.count == 1 ? 88 : 65,
                        [name, sets.count == 1 ? "amount pays exactly \(first.count) of their invoices" : "amount fits more than one set of their invoices"])
                }
            }
            if !exact.contains(where: { $0.customerId == invoices[0].customerId }), quoted.isEmpty {
                let oldest = invoices[0]
                add([alloc(oldest, min(amount, oldest.balance))], 40, [name, "amount matches no invoice; the oldest is suggested"])
            }
        }

        guard var best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        let chosen = Set(best.allocations.map(\.invoiceId))
        // A second good explanation that points at different invoices means a person should decide.
        let rival = candidates.contains { $0.score >= 85 && Set($0.allocations.map(\.invoiceId)) != chosen }
        best.auto = best.score >= 90 && best.leftover == 0 && !rival
        // A number the payer wrote is a claim about what the money is for. When the best explanation leaves that
        // invoice unpaid, the number or the amount is a slip, and which one is not the matcher's to guess.
        let passedOver = quoted.filter { !chosen.contains($0.id) }
        if !passedOver.isEmpty {
            best.auto = false
            best.reasons += passedOver.map { "quotes \($0.number), which this would not pay" }
        }
        // Money that came in before an invoice existed most likely paid an earlier one for the same amount: last month's
        // retainer, in a statement that reaches back. Only the invoice's own number is proof enough against the dates.
        if let day, let early = byDue.first(where: { inv in chosen.contains(inv.id) && strength[inv.id] != 2 && (inv.issueDay.map { day < $0 } ?? false) }) {
            best.auto = false
            best.reasons.append("arrived before \(early.number) was issued")
        }
        return best
    }

    /// Sets of two or more invoices whose balances add up to `target`, oldest first. Stops after `limit` sets.
    static func subsets(of invoices: [OpenInvoice], summingTo target: Int64, limit: Int) -> [[OpenInvoice]] {
        var found: [[OpenInvoice]] = []
        var picked: [OpenInvoice] = []
        var suffix = [Int64](repeating: 0, count: invoices.count + 1)
        for i in stride(from: invoices.count - 1, through: 0, by: -1) { suffix[i] = suffix[i + 1] + invoices[i].balance }
        func walk(_ i: Int, _ left: Int64) {
            if found.count >= limit { return }
            if left == 0 { if picked.count >= 2 { found.append(picked) }; return }
            if i == invoices.count || left < 0 || suffix[i] < left { return }
            picked.append(invoices[i])
            walk(i + 1, left - invoices[i].balance)
            picked.removeLast()
            walk(i + 1, left)
        }
        walk(0, target)
        return found
    }
}

extension Ledger {
    static func column(_ header: [String], _ names: [String], not other: String = "\n") -> Int? {
        for name in names { if let i = header.firstIndex(of: name) { return i } }
        for name in names { if let i = header.firstIndex(where: { $0.contains(name) && !$0.contains(other) }) { return i } }
        return nil
    }

    private static func dateWords(_ raw: String) -> [Substring] {
        raw.split(whereSeparator: { $0 == "/" || $0 == "." || $0 == "-" || $0 == "," || $0.isWhitespace })
    }

    /// 3 for "Mar", "march" or "MARCH"; nil for anything that is not the start of an English month's name.
    private static func month(named word: Substring) -> Int? {
        guard word.count >= 3, word.allSatisfy(\.isLetter) else { return nil }
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        return names.firstIndex { $0.hasPrefix(word.lowercased()) || word.lowercased() == "sept" && $0 == "september" }.map { $0 + 1 }
    }

    static func parseDate(_ raw: String, order: String) -> Day? {
        let s = raw.trimmingCharacters(in: .whitespaces).prefix(10)
        if let d = Day(String(s)) { return d }
        let words = dateWords(raw)
        guard words.count >= 3 else { return nil }
        var year: Int, m: Int, d: Int
        if let at = words.prefix(2).firstIndex(where: { month(named: $0) != nil }) {
            // "14 Mar 2026", "14-MAR-26" or "March 14, 2026": the name settles the order.
            guard let day = Int(words[1 - at]), let y = Int(words[2]) else { return nil }
            (year, m, d) = (y, month(named: words[at])!, day)
        } else {
            let parts = words.prefix(3).compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            if words[0].count == 4 { (year, m, d) = (parts[0], parts[1], parts[2]) }           // "2026/03/14"
            else if order == "mdy" { (year, m, d) = (parts[2], parts[0], parts[1]) }
            else { (year, m, d) = (parts[2], parts[1], parts[0]) }
        }
        if year < 100 { year += 2000 }
        guard year >= 1970, year <= 2200, m >= 1, m <= 12, d >= 1, d <= Day.daysIn(year: year, month: m) else { return nil }
        return Day(year: year, month: m, day: d)
    }

    /// A statement amount with the ways banks mark its sign made plain: "50.00 DR", "50.00-" and "−50.00" are all money
    /// out, "50.00 CR" is money in. Spaces between digits only group them.
    static func plainAmount(_ raw: String) -> String {
        var s = String(raw.filter { !$0.isWhitespace }.map { $0 == "\u{2212}" || $0 == "\u{2013}" ? "-" : $0 })
        var negative = false
        let end = s.suffix(2).uppercased()
        if (end == "DR" || end == "CR"), s.dropLast(2).last.map({ $0.isNumber || $0 == "." }) == true {
            negative = end == "DR"
            s.removeLast(2)
        } else if s.count > 1, s.hasSuffix("-") {
            negative = true
            s.removeLast()
        }
        return negative && !s.hasPrefix("-") ? "-" + s : s
    }

    /// Whether the amounts in a file use a decimal comma ("1.234,56"). One or two digits after the last mark can only
    /// be cents, so a single such amount settles it for the file; if some say comma and some say point, nothing is assumed.
    static func usesDecimalComma(_ amounts: [String]) -> Bool {
        var comma = false, point = false
        for amount in amounts {
            guard let mark = amount.lastIndex(where: { $0 == "," || $0 == "." }) else { continue }
            let after = amount[amount.index(after: mark)...].prefix { $0.isNumber }.count
            guard after == 1 || after == 2 else { continue }
            if amount[mark] == "," { comma = true } else { point = true }
        }
        return comma && !point
    }

    /// Reads a bank statement export and keeps the money that came in.
    ///
    /// Importing the same file twice adds nothing the second time, while two identical deposits inside one file
    /// are both kept. A row that cannot be read is reported with its row number and the rest still import.
    /// `dateOrder` is "auto", "dmy" or "mdy"; auto refuses a file whose dates could be read either way.
    @discardableResult
    public func importStatement(name: String, csv: String, currency: String? = nil, dateOrder: String = "auto", autoMatch: Bool = true) throws -> ImportResult {
        // Many exports begin with the account's name and number. The table starts at the first line that names its columns.
        var skipped = 0
        var table = Substring(csv)
        var rest = table
        for n in 0..<30 {
            let line = rest.prefix { !$0.isNewline }
            let names = (CSV.parse(String(line)).first ?? []).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if names.count >= 3, Ledger.column(names, ["date", "posted"]) != nil,
               Ledger.column(names, ["amount", "value", "credit", "paid in", "money in", "deposit"], not: "date") != nil {
                skipped = n; table = rest
                break
            }
            guard line.endIndex < rest.endIndex else { break }
            rest = rest[rest.index(after: line.endIndex)...]
        }
        let rows = CSV.parse(String(table))
        guard rows.count >= 2 else { throw RemitError.invalid("the file needs a header row and at least one transaction") }
        guard rows.count <= 20_001 else { throw RemitError.invalid("a statement can have at most 20,000 rows") }
        let header = rows[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let dateCol = Ledger.column(header, ["date", "transaction date", "posted", "booking date", "value date"]) else {
            throw RemitError.invalid("no date column found; a row must name the columns (date, description, amount)")
        }
        let amountCol = Ledger.column(header, ["amount", "value"], not: "date")      // "value date" is not an amount
        let creditCol = Ledger.column(header, ["credit", "paid in", "money in", "deposit"])
        let debitCol = Ledger.column(header, ["debit", "paid out", "money out", "withdrawal"])
        guard amountCol != nil || creditCol != nil else { throw RemitError.invalid("no amount column found (amount, or credit and debit)") }
        let textCols = header.indices.filter { i in
            ["description", "details", "narrative", "memo", "reference", "payee", "name", "counterparty"].contains { header[i].contains($0) }
        }
        guard !textCols.isEmpty else { throw RemitError.invalid("no description column found") }
        let currencyCol = Ledger.column(header, ["currency"])
        let fallback = (currency ?? settings.currency).uppercased()
        guard Money.isCurrency(fallback) else { throw RemitError.invalid("currency must be a three-letter code like USD") }

        var order = dateOrder
        if order == "auto" {
            var dayFirst = false, monthFirst = false, slashed = false
            for row in rows.dropFirst() where dateCol < row.count {
                let raw = row[dateCol].trimmingCharacters(in: .whitespaces)
                if Day(String(raw.prefix(10))) != nil { continue }
                let words = Ledger.dateWords(raw)
                let p = words.prefix(2).compactMap { Int($0) }
                guard p.count == 2, words[0].count <= 2 else { continue }        // a month's name or a leading year is clear already
                slashed = true
                if p[0] > 12 { dayFirst = true }
                if p[1] > 12 { monthFirst = true }
            }
            if slashed && dayFirst == monthFirst {
                throw RemitError.invalid("the dates could be day-first or month-first; choose which and import again")
            }
            order = monthFirst ? "mdy" : "dmy"
        }
        guard order == "dmy" || order == "mdy" else { throw RemitError.invalid("date order must be auto, dmy or mdy") }

        let moneyCols = [creditCol, amountCol, debitCol].compactMap { $0 }
        let decimalComma = Ledger.usesDecimalComma(rows.dropFirst().flatMap { row in moneyCols.filter { $0 < row.count }.map { Ledger.plainAmount(row[$0]) } })
        // With the marks swapped, the usual reading applies, including its check that thousands are grouped in threes.
        let swapped: [Character: Character] = [",": ".", ".": ","]
        func amountIn(_ text: String, _ currency: String) throws -> Int64 {
            let plain = Ledger.plainAmount(text)
            return try Money.parse(decimalComma ? String(plain.map { swapped[$0] ?? $0 }) : plain, currency: currency)
        }

        return try write {
            var result = ImportResult()
            let importId = try db.run("INSERT INTO bank_imports(name, at, added, duplicates) VALUES(?,?,0,0)", [.text(String(name.prefix(200))), .int(now)])
            var seen: [String: Int] = [:]
            for (index, row) in rows.dropFirst().enumerated() {
                let n = index + 2 + skipped
                func cell(_ i: Int?) -> String { i.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "" }
                func problem(_ m: String) { if result.errors.count < 20 { result.errors.append("row \(n): \(m)") } }
                guard let day = Ledger.parseDate(cell(dateCol), order: order) else { problem("“\(cell(dateCol))” is not a date"); continue }
                let cur = currencyCol.map { cell($0).uppercased() }.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
                guard Money.isCurrency(cur) else { problem("“\(cur)” is not a currency"); continue }
                var amount: Int64
                do {
                    if let creditCol, !cell(creditCol).isEmpty {
                        amount = try amountIn(cell(creditCol), cur)
                    } else if let amountCol, !cell(amountCol).isEmpty {
                        amount = try amountIn(cell(amountCol), cur)
                    } else if let debitCol, !cell(debitCol).isEmpty {
                        amount = -abs(try amountIn(cell(debitCol), cur))
                    } else { problem("no amount"); continue }
                } catch let e { problem("\(e)"); continue }
                guard amount > 0 else { result.skippedDebits += 1; continue }
                let description = textCols.map { cell($0) }.filter { !$0.isEmpty }.joined(separator: " ")
                let key = "\(day.n)|\(amount)|\(cur)|\(description.lowercased())"
                seen[key, default: 0] += 1
                try db.run("INSERT OR IGNORE INTO bank_lines(import_id, day, amount, currency, description, fingerprint) VALUES(?,?,?,?,?,?)",
                           [.int(importId), .of(day), .int(amount), .text(cur), .text(String(description.prefix(500))), .text("\(key)|\(seen[key]!)")])
                if db.changes > 0 { result.added += 1 } else { result.duplicates += 1 }
            }
            if result.added == 0 && result.duplicates == 0 && result.skippedDebits == 0 {
                throw RemitError.invalid("no row could be read. " + result.errors.prefix(3).joined(separator: "; "))
            }
            try db.run("UPDATE bank_imports SET added = ?, duplicates = ? WHERE id = ?", [.of(result.added), .of(result.duplicates), .int(importId)])
            try audit("bank.imported", id: importId, label: String(name.prefix(200)),
                      "Statement imported: \(result.added) deposit\(result.added == 1 ? "" : "s") added, \(result.duplicates) already imported, \(result.skippedDebits) payment\(result.skippedDebits == 1 ? "" : "s") out ignored")
            if autoMatch { result.autoMatched = try self.autoMatch() }
            return result
        }
    }

    /// The statements that brought in deposits, newest first.
    public func statements() throws -> [Statement] {
        try locked {
            try db.query("""
                SELECT b.id, b.name, b.at, COUNT(l.id) AS deposits,
                  COALESCE(SUM(EXISTS(SELECT 1 FROM payments p WHERE p.bank_line_id = l.id)), 0) AS placed
                FROM bank_imports b JOIN bank_lines l ON l.import_id = b.id GROUP BY b.id ORDER BY b.id DESC LIMIT 500
                """).map { Statement(id: $0.int("id"), name: $0.text("name"), importedAt: $0.int("at"), deposits: $0.int("deposits"), placed: $0.int("placed")) }
        }
    }

    /// Takes back an import that was a mistake: the wrong file, currency or date order. Every deposit it added goes, and
    /// the file can be imported again. Refused once any of them has paid an invoice, because that payment would lose its source.
    public func removeStatement(_ id: Int64) throws {
        try write {
            guard let row = try db.one("SELECT name FROM bank_imports WHERE id = ?", [.int(id)]) else { throw RemitError.notFound("no statement with id \(id)") }
            let placed = try db.scalar("SELECT COUNT(DISTINCT p.bank_line_id) FROM payments p JOIN bank_lines l ON l.id = p.bank_line_id WHERE l.import_id = ?", [.int(id)])
            guard placed == 0 else {
                throw RemitError.conflict("\(placed) deposit\(placed == 1 ? "" : "s") from this statement \(placed == 1 ? "has" : "have") paid invoices; remove those payments first")
            }
            try db.run("DELETE FROM bank_lines WHERE import_id = ?", [.int(id)])
            let gone = db.changes
            try db.run("DELETE FROM bank_imports WHERE id = ?", [.int(id)])
            try audit("bank.import_undone", id: id, label: row.text("name"), "Import undone: \(gone) deposit\(gone == 1 ? "" : "s") removed")
        }
    }

    func openInvoices(currency: String) throws -> [OpenInvoice] {
        try db.query(Ledger.invoiceSelect + " WHERE i.status = 'open' AND i.currency = ?", [.text(currency)]).map {
            OpenInvoice(id: $0.int("id"), number: $0.text("number"), customerId: $0.int("customer_id"),
                        customerName: $0.text("customer_name"), balance: $0.int("total") - $0.int("paid"), dueDay: $0.day("due_day"), issueDay: $0.day("issue_day"))
        }
    }

    private func bankLine(from r: Row, open: inout [String: [OpenInvoice]]) throws -> BankLine {
        let payments = try payments(where: "p.bank_line_id = ?", [.int(r.int("id"))])
        let allocated = payments.reduce(Int64(0)) { $0 + $1.amount }
        let remaining = r.int("amount") - allocated
        let ignored = r.bool("ignored")
        let state = ignored ? "ignored" : remaining == 0 ? "matched" : allocated > 0 ? "partial" : "unmatched"
        var suggestion: Suggestion?, entered: Payment?
        if !ignored, remaining > 0 {
            let currency = r.text("currency")
            if open[currency] == nil { open[currency] = try openInvoices(currency: currency) }
            let key = Matcher.payerKey(r.text("description"))
            let known = key.isEmpty ? nil : try db.one("SELECT customer_id FROM payer_aliases WHERE key = ?", [.text(key)])?.int("customer_id")
            suggestion = Matcher.suggest(amount: remaining, description: r.text("description"), open: open[currency]!, knownPayer: known, day: r.day("day"))
            entered = try enteredByHand(amount: remaining, currency: currency, day: r.day("day"), description: r.text("description"), knownPayer: known)
            // Counting it again would pay the customer's next invoice for the same amount with money that came in once.
            if entered != nil, let score = suggestion?.score, score < 99 { suggestion?.auto = false }
        }
        return BankLine(id: r.int("id"), day: r.day("day"), amount: r.int("amount"), currency: r.text("currency"),
                        description: r.text("description"), state: state, allocated: allocated, remaining: remaining,
                        payments: payments, suggestion: suggestion, alreadyEntered: entered)
    }

    /// The payment a person already entered for this deposit, if there seems to be one. People date a payment a little
    /// before or after the bank does, so a few days either way still count.
    private func enteredByHand(amount: Int64, currency: String, day: Day, description: String, knownPayer: Int64?) throws -> Payment? {
        try payments(where: "p.bank_line_id IS NULL AND p.amount = ? AND i.currency = ? AND p.day BETWEEN ? AND ?",
                     [.int(amount), .text(currency), .of(day.adding(days: -5)), .of(day.adding(days: 5))], limit: 20)
            .filter { p in
                if Matcher.referenceStrength(number: p.invoiceNumber, description: description) == 2 || Matcher.nameScore(name: p.customerName, description: description) >= 0.5 { return true }
                return try knownPayer != nil && invoiceRow(p.invoiceId).int("customer_id") == knownPayer
            }
            .min { abs($0.day.n - day.n) < abs($1.day.n - day.n) }
    }

    /// True in SQL for a deposit that still needs someone: not set aside, with money left to place.
    private static let toReview = "ignored = 0 AND amount > (SELECT COALESCE(SUM(p.amount), 0) FROM payments p WHERE p.bank_line_id = bank_lines.id)"

    /// Newest first. Of the finished deposits only the latest 2,000 are listed, but one that still needs a decision
    /// is always here, however old it is.
    public func bankLines(state: String? = nil) throws -> [BankLine] {
        try locked {
            var open: [String: [OpenInvoice]] = [:]
            let latest = "id IN (SELECT id FROM bank_lines ORDER BY day DESC, id DESC LIMIT 2000)"
            let which = state == "review" ? Ledger.toReview : latest + " OR (" + Ledger.toReview + ")"
            let lines = try db.query("SELECT * FROM bank_lines WHERE \(which) ORDER BY day DESC, id DESC").map { try bankLine(from: $0, open: &open) }
            guard let state, !state.isEmpty, state != "all", state != "review" else { return lines }
            return lines.filter { $0.state == state }
        }
    }

    public func depositsToReview() throws -> Int64 { try locked { try bankLinesToReview() } }

    func bankLinesToReview() throws -> Int64 { try db.scalar("SELECT COUNT(*) FROM bank_lines WHERE " + Ledger.toReview) }

    public func bankLine(_ id: Int64) throws -> BankLine {
        try locked {
            guard let row = try db.one("SELECT * FROM bank_lines WHERE id = ?", [.int(id)]) else {
                throw RemitError.notFound("no bank line with id \(id)")
            }
            var open: [String: [OpenInvoice]] = [:]
            return try bankLine(from: row, open: &open)
        }
    }

    /// Records a deposit against one or more invoices. All of the allocations succeed or none do.
    @discardableResult
    public func applyBankLine(_ id: Int64, _ allocations: [AllocationInput], learn: Bool = true) throws -> BankLine {
        try write {
            let line = try bankLine(id)
            guard line.state != "ignored" else { throw RemitError.conflict("this line is ignored; restore it first") }
            guard !allocations.isEmpty else { throw RemitError.invalid("choose at least one invoice") }
            guard Set(allocations.map(\.invoiceId)).count == allocations.count else { throw RemitError.invalid("an invoice is listed twice") }
            // Each amount is bounded before they are added up, so no request can overflow the sum.
            guard allocations.allSatisfy({ $0.amount > 0 && $0.amount <= line.remaining }), allocations.count <= 1000 else {
                throw RemitError.invalid("each amount must be more than zero and no more than the \(Money.display(line.remaining, currency: line.currency)) left on this deposit")
            }
            let sum = allocations.reduce(Int64(0)) { $0 + $1.amount }
            guard sum <= line.remaining else {
                throw RemitError.invalid("\(Money.display(sum, currency: line.currency)) is more than the \(Money.display(line.remaining, currency: line.currency)) left on this deposit")
            }
            for a in allocations {
                let row = try invoiceRow(a.invoiceId)
                guard row.text("currency") == line.currency else {
                    throw RemitError.invalid("\(label(row)) is in \(row.text("currency")) but the deposit is in \(line.currency)")
                }
                try recordPayment(a.invoiceId, PaymentInput(amount: a.amount, day: min(line.day, today), method: "bank transfer",
                                                           reference: String(line.description.prefix(200))), bankLineId: id)
            }
            if learn { try learnPayer(line.description, invoices: allocations.map(\.invoiceId)) }
            return try bankLine(id)
        }
    }

    /// Says that a deposit is a payment already entered by hand, so the two become one and nothing is counted twice.
    @discardableResult
    public func linkBankLine(_ id: Int64, toPayment paymentId: Int64) throws -> BankLine {
        try write {
            let line = try bankLine(id)
            guard line.state != "ignored" else { throw RemitError.conflict("this line is ignored; restore it first") }
            guard let payment = try payments(where: "p.id = ?", [.int(paymentId)]).first else { throw RemitError.notFound("no payment with id \(paymentId)") }
            guard payment.bankLineId == nil else { throw RemitError.conflict("that payment already came from a bank deposit") }
            guard payment.currency == line.currency else { throw RemitError.invalid("that payment is in \(payment.currency) but the deposit is in \(line.currency)") }
            guard payment.amount <= line.remaining else {
                throw RemitError.invalid("that payment is more than the \(Money.display(line.remaining, currency: line.currency)) left on this deposit")
            }
            try db.run("UPDATE payments SET bank_line_id = ? WHERE id = ?", [.int(id), .int(paymentId)])
            try log(payment.invoiceId, "payment_confirmed", "Payment of \(Money.display(payment.amount, currency: payment.currency)) found on a bank statement")
            try audit("payment.confirmed", id: payment.invoiceId, label: payment.invoiceNumber,
                      "\(Money.display(payment.amount, currency: payment.currency)) from \(payment.customerName), entered by hand, is the deposit of \(line.day.long)",
                      before: "entered by hand", after: "on a bank statement")
            return try bankLine(id)
        }
    }

    @discardableResult
    public func setBankLineIgnored(_ id: Int64, _ ignored: Bool) throws -> BankLine {
        try write {
            let line = try bankLine(id)
            if ignored, line.remaining == 0 { throw RemitError.conflict("this deposit has payments recorded against all of it; remove them first") }
            try db.run("UPDATE bank_lines SET ignored = ? WHERE id = ?", [.of(ignored), .int(id)])
            if ignored != (line.state == "ignored") {
                try audit(ignored ? "bank.ignored" : "bank.restored", id: id, label: Ledger.clip(line.description.isEmpty ? "Deposit" : line.description, 80),
                          (line.allocated > 0 ? "The \(Money.display(line.remaining, currency: line.currency)) left on a deposit" : "Deposit of \(Money.display(line.amount, currency: line.currency))")
                            + " on \(line.day.long) " + (ignored ? "set aside as not a customer payment" : "put back for matching"),
                          before: ignored ? "to review" : "ignored", after: ignored ? "ignored" : "to review")
            }
            return try bankLine(id)
        }
    }

    /// Remembers which customer a payer is, when a person placed a deposit whose description did not name them.
    private func learnPayer(_ description: String, invoices: [Int64]) throws {
        let key = Matcher.payerKey(description)
        guard !key.isEmpty, key.count <= 120 else { return }
        var customers = Set<Int64>()
        for id in invoices { customers.insert(try invoiceRow(id).int("customer_id")) }
        guard customers.count == 1, let customerId = customers.first else { return }     // a deposit shared by two customers teaches nothing
        let name = try customer(customerId).name
        guard Matcher.nameScore(name: name, description: description) < 0.5 else { return }
        let known = try db.one("SELECT a.customer_id, c.name FROM payer_aliases a JOIN customers c ON c.id = a.customer_id WHERE a.key = ?", [.text(key)])
        try db.run("""
            INSERT INTO payer_aliases(key, customer_id, uses, learned_at) VALUES(?, ?, 1, ?)
            ON CONFLICT(key) DO UPDATE SET uses = CASE WHEN customer_id = excluded.customer_id THEN uses + 1 ELSE 1 END,
              customer_id = excluded.customer_id, learned_at = excluded.learned_at
            """, [.text(key), .int(customerId), .int(now)])
        // Seeing the same payer again for the same customer teaches nothing new, so it is not worth a line.
        if known?.int("customer_id") != customerId {
            try audit("payer.learned", id: customerId, label: key, "Deposits from this payer are now matched to \(name)",
                      before: known.map { $0.text("name") } ?? "unknown payer", after: name)
        }
    }

    public func learnedPayers() throws -> [LearnedPayer] {
        try locked {
            try db.query("""
                SELECT a.id, a.key, a.customer_id, a.uses, a.learned_at, c.name FROM payer_aliases a
                JOIN customers c ON c.id = a.customer_id ORDER BY c.name, a.key
                """).map { LearnedPayer(id: $0.int("id"), payer: $0.text("key"), customerId: $0.int("customer_id"),
                                        customerName: $0.text("name"), uses: $0.int("uses"), learnedAt: $0.int("learned_at")) }
        }
    }

    public func forgetPayer(_ id: Int64) throws {
        try write {
            guard let known = try db.one("SELECT a.key, a.customer_id, c.name FROM payer_aliases a JOIN customers c ON c.id = a.customer_id WHERE a.id = ?", [.int(id)]) else {
                throw RemitError.notFound("not found")
            }
            try db.run("DELETE FROM payer_aliases WHERE id = ?", [.int(id)])
            try audit("payer.forgotten", id: known.int("customer_id"), label: known.text("key"), "No longer matched to \(known.text("name")) automatically",
                      before: known.text("name"), after: "unknown payer")
        }
    }

    /// Applies every suggestion that is certain enough. Balances change as each one lands, so the next
    /// deposit is judged against what is still owed, not against a stale list.
    @discardableResult
    public func autoMatch() throws -> Int {
        try acting(as: "automation") { try write {
            var matched = 0
            var open: [String: [OpenInvoice]] = [:]
            for row in try db.query("SELECT * FROM bank_lines WHERE " + Ledger.toReview + " ORDER BY day, id") {
                let line = try bankLine(from: row, open: &open)
                guard line.remaining > 0, let s = line.suggestion, s.auto else { continue }
                // Only a person's decision teaches the matcher; its own guesses must not reinforce themselves.
                try applyBankLine(line.id, s.allocations.map { AllocationInput(invoiceId: $0.invoiceId, amount: $0.amount) }, learn: false)
                open[line.currency] = nil           // what is owed has changed for the deposits that follow
                matched += 1
            }
            return matched
        } }
    }
}
