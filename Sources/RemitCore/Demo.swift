import Foundation

/// A small deterministic generator, so the demo looks the same every time.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum Demo {
    private struct Profile {
        var name: String, email: String, address: String, terms: Int64
        /// Typical days late, and how much that varies.
        var late: Int, spread: Int
        var retainer: Int64?
        var everyDays: Int
        var unreliable = false
    }

    private static let profiles: [Profile] = [
        .init(name: "Calder & Rowe Architects", email: "accounts@calderrowe.example", address: "14 Foundry Lane\nLeeds LS1 4AP", terms: 30, late: 2, spread: 4, retainer: 480_000, everyDays: 0),
        .init(name: "Brightwater Dental Group", email: "finance@brightwaterdental.example", address: "220 Marsh Road\nBristol BS3 2NN", terms: 14, late: -2, spread: 2, retainer: 185_000, everyDays: 45),
        .init(name: "Okafor Logistics", email: "payables@okaforlogistics.example", address: "Unit 7, Eastgate Park\nManchester M12 6JH", terms: 30, late: 16, spread: 9, retainer: nil, everyDays: 21),
        .init(name: "Juniper Street Coffee", email: "hello@juniperstreet.example", address: "3 Juniper Street\nYork YO1 7HX", terms: 7, late: 0, spread: 2, retainer: 62_000, everyDays: 60),
        .init(name: "Halden Marine Services", email: "ap@haldenmarine.example", address: "Dock 4, Harbour Way\nPlymouth PL4 0DW", terms: 30, late: 34, spread: 12, retainer: nil, everyDays: 30, unreliable: true),
        .init(name: "Fernhill Veterinary", email: "office@fernhillvets.example", address: "9 Fernhill Close\nBath BA2 5RT", terms: 14, late: 4, spread: 5, retainer: nil, everyDays: 26),
        .init(name: "Lumen Robotics", email: "billing@lumenrobotics.example", address: "Innovation Centre, Block C\nCambridge CB4 0WS", terms: 45, late: 7, spread: 6, retainer: 925_000, everyDays: 0),
        .init(name: "Sorrel & Finch Bakery", email: "", address: "41 Market Row\nNorwich NR2 1ND", terms: 7, late: 9, spread: 7, retainer: nil, everyDays: 34),
        .init(name: "Northgate Physiotherapy", email: "admin@northgatephysio.example", address: "5 Northgate\nChester CH1 2HT", terms: 14, late: 1, spread: 3, retainer: 95_000, everyDays: 0),
        .init(name: "Tideway Print Works", email: "accounts@tidewayprint.example", address: "88 Wharf Street\nHull HU1 1UU", terms: 30, late: 21, spread: 10, retainer: nil, everyDays: 28),
    ]

    private static let work: [(String, Int64, Int64)] = [
        ("Brand identity refresh", 1000, 320_000), ("Website design, phase one", 1000, 540_000),
        ("Front-end development (hours)", 24_000, 9_500), ("Content strategy workshop", 1000, 145_000),
        ("Photography, half day", 1000, 68_000), ("Product illustration set", 6000, 22_000),
        ("Email campaign design", 3000, 41_000), ("Usability testing, five sessions", 5000, 36_000),
        ("Packaging artwork", 1000, 210_000), ("Motion graphics (hours)", 12_500, 11_000),
        ("Print production management", 1000, 87_500), ("Accessibility audit", 1000, 164_000),
    ]

    /// Fills an empty ledger with about seven months of history by replaying it day by day through the real
    /// engine: schedules generate invoices, reminders go out, payments arrive, and the last week's deposits
    /// come in as a bank statement, with a few left for a person to review.
    public static func seed(_ ledger: Ledger) throws {
        try ledger.acting(as: "demo") { try replay(ledger) }
    }

    private static func replay(_ ledger: Ledger) throws {
        var rng = SplitMix(state: 20_260_314)
        let realNow = ledger.now
        var s = Settings()
        s.businessName = "Harbour & Pine Studio"
        s.businessAddress = "2 Pine Quay\nLiverpool L3 4BX"
        s.businessEmail = "accounts@harbourandpine.example"
        s.taxNumber = "GB 000 0000 00"
        s.currency = "GBP"
        s.timezone = "Europe/London"
        s.defaultTermsDays = 14
        s.defaultTaxBp = 2000
        s.paymentInstructions = "Pay by bank transfer to Harbour & Pine Studio, sort code 00-00-00, account 00000000. Please quote the invoice number as the reference."
        try ledger.updateSettings(s)

        let end = Day.at(realNow, zone: s.timezone)
        let start = end.adding(days: -215)
        defer { ledger.nowOverride = nil }
        func at(_ day: Day, hour: Int64 = 9) { ledger.nowOverride = Int64(day.n) * 86_400 + hour * 3600 }
        at(start)

        var ids: [Int64] = []
        for (i, p) in profiles.enumerated() {
            let c = try ledger.createCustomer(.init(name: p.name, email: p.email, address: p.address, currency: "GBP", termsDays: p.terms))
            ids.append(c.id)
            if let retainer = p.retainer {
                try ledger.createSchedule(.init(
                    customerId: c.id, name: "Monthly retainer", interval: "monthly",
                    nextDay: start.adding(days: 3 + i * 2), termsDays: p.terms, autoSend: true,
                    lines: [LineInput(description: "Design retainer", qtyMilli: 1000, unitMinor: retainer, taxBp: 2000)]))
            }
        }

        /// invoice id -> (day the customer will pay, share paid in the first instalment)
        var plans: [Int64: (day: Day, firstShare: Int64)] = [:]
        var views: [Int64: Day] = [:]
        var planned: Set<Int64> = []
        var deposits: [(Day, Int64, String)] = []
        var banked: Set<Int64> = []
        let bankFrom = end.adding(days: -6)

        var day = start
        while day <= end {
            at(day)
            for (i, p) in profiles.enumerated() where p.everyDays > 0 && (day.n - start.n + i * 5) % p.everyDays == 0 && day < end {
                var lines: [LineInput] = []
                for _ in 0..<Int.random(in: 1...3, using: &rng) {
                    let w = work[Int.random(in: 0..<work.count, using: &rng)]
                    lines.append(LineInput(description: w.0, qtyMilli: w.1, unitMinor: w.2, taxBp: 2000))
                }
                let discount: Discount = Int.random(in: 0..<6, using: &rng) == 0 ? .percent(1000) : .none
                let created = try ledger.createInvoice(.init(customerId: ids[i], issueDay: day, lines: lines, discount: discount))
                try ledger.sendInvoice(created.invoice.id, deliver: !p.email.isEmpty)
            }
            try ledger.tick()

            for inv in try ledger.invoices(state: "unpaid") where !planned.contains(inv.id) {
                planned.insert(inv.id)
                guard let i = ids.firstIndex(of: inv.customerId) else { continue }
                let p = profiles[i]
                let late = p.late + Int.random(in: -p.spread...p.spread, using: &rng)
                plans[inv.id] = (inv.dueDay.adding(days: late), Int.random(in: 0..<7, using: &rng) == 0 ? 50 : 100)
                if !p.email.isEmpty, Int.random(in: 0..<5, using: &rng) > 0 {
                    views[inv.id] = Day.at(inv.sentAt ?? ledger.now, zone: s.timezone).adding(days: Int.random(in: 0...3, using: &rng))
                }
            }
            for (id, viewDay) in views where viewDay <= day {
                at(day, hour: 14)
                _ = try? ledger.publicInvoice(token: try ledger.invoice(id).invoice.token)
                views[id] = nil
            }
            at(day, hour: 16)
            for (id, plan) in plans.sorted(by: { $0.key < $1.key }) where plan.day <= day {
                let d = try ledger.invoice(id)
                guard d.invoice.status == "open" else { plans[id] = nil; continue }
                let amount = plan.firstShare == 100 ? d.invoice.balance : d.invoice.balance * plan.firstShare / 100
                if day >= bankFrom {
                    banked.insert(id)
                    let style = Int.random(in: 0..<4, using: &rng)
                    let payer = d.customer.name.uppercased().replacingOccurrences(of: "&", with: "AND")
                    deposits.append((day, amount, style == 0 ? "FASTER PAYMENT \(payer)" : "FASTER PAYMENT \(payer) \(d.invoice.number ?? "")"))
                } else {
                    try ledger.recordPayment(id, .init(amount: amount, day: day, method: "bank transfer", reference: d.invoice.number))
                }
                if plan.firstShare == 100 { plans[id] = nil } else { plans[id] = (day.adding(days: Int.random(in: 6...20, using: &rng)), 100) }
            }
            day = day.adding(days: 1)
        }

        // The last week arrives the way it does in real life: as a statement export, descriptions and all.
        at(end, hour: 8)
        deposits.append((end.adding(days: -2), 124_800, "FASTER PAYMENT M HARGREAVES CONSULTING"))
        deposits.append((end.adding(days: -1), 2_350, "INTEREST PAID"))
        // Three deposits that need a person: a part payment, an amount that fits two invoices, and one that covers several.
        let unpaid = try ledger.invoices(state: "unpaid").filter { !banked.contains($0.id) }
        func owing(_ i: Int) -> [Invoice] { unpaid.filter { $0.customerId == ids[i] }.sorted { $0.dueDay < $1.dueDay } }
        if let inv = owing(2).first, let number = inv.number {
            deposits.append((end.adding(days: -1), inv.balance / 2, "FASTER PAYMENT OKAFOR LOGISTICS \(number) PART"))
        }
        if owing(6).count >= 2 { deposits.append((end, owing(6)[0].balance, "BACS LUMEN ROBOTICS LTD")) }
        let several = owing(9)
        if several.count >= 3 { deposits.append((end, several[0].balance + several[1].balance, "FASTER PAYMENT TIDEWAY PRINT WORKS")) }
        var csv = "Date,Description,Paid in,Paid out\n"
        for d in deposits.sorted(by: { $0.0 < $1.0 }) {
            let c = d.0.civil
            csv += String(format: "%02d/%02d/%04d", c.day, c.month, c.year) + "," + CSV.field(d.2) + "," + Money.plain(d.1, currency: "GBP") + ",\n"
        }
        csv += String(format: "%02d/%02d/%04d", end.civil.day, end.civil.month, end.civil.year) + ",CARD PAYMENT ADOBE SYSTEMS,,54.99\n"
        try ledger.importStatement(name: "current-account.csv", csv: csv, currency: "GBP", dateOrder: "dmy")

        // Two drafts waiting to go out.
        at(end, hour: 9)
        try ledger.createInvoice(.init(customerId: ids[2], lines: [
            LineInput(description: "Fleet livery design", qtyMilli: 1000, unitMinor: 380_000, taxBp: 2000),
            LineInput(description: "Vehicle wrap templates", qtyMilli: 4000, unitMinor: 45_000, taxBp: 2000),
        ]))
        try ledger.createInvoice(.init(customerId: ids[5], lines: [
            LineInput(description: "Clinic signage refresh", qtyMilli: 1000, unitMinor: 142_500, taxBp: 2000),
        ], discount: .fixed(10_000)))
    }
}
