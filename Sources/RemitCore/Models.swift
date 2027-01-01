import Foundation

public struct Settings: Codable, Equatable, Sendable {
    public var businessName = "Your business"
    public var businessAddress = ""
    public var businessEmail = ""
    public var currency = "USD"
    public var timezone = "UTC"
    public var numberPrefix = "INV-"
    public var nextNumber: Int64 = 1
    public var defaultTermsDays: Int64 = 14
    public var defaultTaxBp: Int64 = 0
    /// Where customers reach this server, used to build the link in emails.
    public var baseUrl = "http://127.0.0.1:7900"
    public var paymentInstructions = "Pay by bank transfer and quote the invoice number as the reference."
    public var sendReceipts = true
    /// The business's tax registration (a VAT, GST or EIN number), printed on every invoice when set.
    public var taxNumber = ""
    /// The hour, in the business's time zone, before which no reminder goes out. A day begins at midnight, and an email
    /// about money that arrives at one minute past reads like a machine wrote it. 0 sends as soon as the day begins.
    public var remindFromHour: Int64 = 8
    /// A copy of the books is written once a day, and this many of those copies are kept. 0 writes none.
    public var dailyBackupsKept: Int64 = 14
    public init() {}

    /// Settings saved before the tax number existed, or sent by a client that does not know it, still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessName = try c.decode(String.self, forKey: .businessName)
        businessAddress = try c.decode(String.self, forKey: .businessAddress)
        businessEmail = try c.decode(String.self, forKey: .businessEmail)
        currency = try c.decode(String.self, forKey: .currency)
        timezone = try c.decode(String.self, forKey: .timezone)
        numberPrefix = try c.decode(String.self, forKey: .numberPrefix)
        nextNumber = try c.decode(Int64.self, forKey: .nextNumber)
        defaultTermsDays = try c.decode(Int64.self, forKey: .defaultTermsDays)
        defaultTaxBp = try c.decode(Int64.self, forKey: .defaultTaxBp)
        baseUrl = try c.decode(String.self, forKey: .baseUrl)
        paymentInstructions = try c.decode(String.self, forKey: .paymentInstructions)
        sendReceipts = try c.decode(Bool.self, forKey: .sendReceipts)
        taxNumber = try c.decodeIfPresent(String.self, forKey: .taxNumber) ?? ""
        remindFromHour = try c.decodeIfPresent(Int64.self, forKey: .remindFromHour) ?? 0       // books from before this keep their timing
        dailyBackupsKept = try c.decodeIfPresent(Int64.self, forKey: .dailyBackupsKept) ?? Settings().dailyBackupsKept
    }
}

extension Settings {
    /// The public address to use when the server starts on `host` and `port`, or nil to keep the one saved.
    ///
    /// An address on this machine was filled in by a server, not chosen by a person, so it follows the server: books
    /// first opened on port 8000 must not keep sending links to 8000 from a server that now runs on 7900.
    public func addressToFollow(host: String, port: Int) -> String? {
        guard let saved = URLComponents(string: baseUrl), HostGuard.isLoopback(saved.host ?? "") || saved.host == "0.0.0.0", saved.path.isEmpty else { return nil }
        // 0.0.0.0 means "every address of this machine", which is not somewhere a browser can go.
        let current = "http://\(host == "0.0.0.0" ? "127.0.0.1" : host):\(port)"
        return current == baseUrl ? nil : current
    }
}

/// Who the invoices are from: the part of the settings a customer sees, and how invoices are numbered.
public struct BusinessProfile: Codable, Equatable, Sendable {
    public var businessName: String
    public var businessAddress: String
    public var businessEmail: String
    public var taxNumber: String
    public var paymentInstructions: String
    public var defaultTermsDays: Int64
    public var currency: String
    public var numberPrefix: String
    public var nextNumber: Int64

    public init(_ s: Settings) {
        businessName = s.businessName; businessAddress = s.businessAddress; businessEmail = s.businessEmail
        taxNumber = s.taxNumber; paymentInstructions = s.paymentInstructions; defaultTermsDays = s.defaultTermsDays
        currency = s.currency; numberPrefix = s.numberPrefix; nextNumber = s.nextNumber
    }

    /// These fields laid over the settings they belong to; everything else is left as it was.
    public func applied(to settings: Settings) -> Settings {
        var s = settings
        s.businessName = businessName; s.businessAddress = businessAddress; s.businessEmail = businessEmail
        s.taxNumber = taxNumber; s.paymentInstructions = paymentInstructions; s.defaultTermsDays = defaultTermsDays
        s.currency = currency; s.numberPrefix = numberPrefix; s.nextNumber = nextNumber
        return s
    }
}

public struct Customer: Codable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var email: String
    public var address: String
    public var currency: String
    public var termsDays: Int64
    public var notes: String
    public var archived: Bool
    public var createdAt: Int64
}

public struct CustomerImport: Codable, Equatable, Sendable {
    public var added = 0
    /// Rows whose name is already in the books.
    public var existing = 0
    public var errors: [String] = []
}

public struct CustomerInput: Codable, Sendable {
    public var name: String
    public var email: String?
    public var address: String?
    public var currency: String?
    public var termsDays: Int64?
    public var notes: String?
    public init(name: String, email: String? = nil, address: String? = nil, currency: String? = nil,
                termsDays: Int64? = nil, notes: String? = nil) {
        self.name = name; self.email = email; self.address = address; self.currency = currency
        self.termsDays = termsDays; self.notes = notes
    }
}

public struct CustomerSummary: Codable, Sendable {
    public var customer: Customer
    public var outstanding: Int64
    public var overdue: Int64
    public var paid: Int64
    public var openCount: Int64
    public var invoiceCount: Int64
    /// Mean days between due date and full payment across paid invoices; negative means early. Nil with no history.
    public var averageDaysLate: Int64?
}

public struct InvoiceLine: Codable, Equatable, Sendable {
    public var description: String
    public var qtyMilli: Int64
    public var unitMinor: Int64
    public var taxBp: Int64
    public var amount: Int64
}

public struct Invoice: Codable, Equatable, Sendable {
    public var id: Int64
    /// Nil while a draft: numbers are given out when an invoice is issued, so the sequence has no gaps.
    public var number: String?
    public var customerId: Int64
    public var customerName: String
    /// What is stored: draft, open, paid or void.
    public var status: String
    /// What a person wants to know: draft, sent, viewed, partial, overdue, paid or void.
    public var state: String
    public var currency: String
    public var issueDay: Day
    public var dueDay: Day
    public var discount: Discount
    public var notes: String
    public var token: String
    public var sentAt: Int64?
    public var viewedAt: Int64?
    public var paidAt: Int64?
    public var paidDay: Day?
    public var voidedAt: Int64?
    public var createdAt: Int64
    public var scheduleId: Int64?
    public var subtotal: Int64
    public var discountAmount: Int64
    public var tax: Int64
    public var total: Int64
    public var paid: Int64
    public var balance: Int64
    public var daysOverdue: Int64
    /// Set while reminders are on hold, for example after the customer promised a payment date.
    public var remindersPausedUntil: Day? = nil
    /// The customer's purchase order number, when they gave one.
    public var poNumber: String = ""
}

public struct InvoiceInput: Codable, Sendable {
    public var customerId: Int64
    public var issueDay: Day?
    public var dueDay: Day?
    public var lines: [LineInput]
    public var discount: Discount?
    public var notes: String?
    public var poNumber: String?
    public init(customerId: Int64, issueDay: Day? = nil, dueDay: Day? = nil, lines: [LineInput],
                discount: Discount? = nil, notes: String? = nil, poNumber: String? = nil) {
        self.poNumber = poNumber
        self.customerId = customerId; self.issueDay = issueDay; self.dueDay = dueDay; self.lines = lines
        self.discount = discount; self.notes = notes
    }
}

public struct Payment: Codable, Equatable, Sendable {
    public var id: Int64
    public var invoiceId: Int64
    public var invoiceNumber: String
    public var customerName: String
    public var amount: Int64
    public var currency: String
    public var day: Day
    public var method: String
    public var reference: String
    public var bankLineId: Int64?
    public var createdAt: Int64
}

public struct PaymentInput: Codable, Sendable {
    public var amount: Int64
    public var day: Day?
    public var method: String?
    public var reference: String?
    public init(amount: Int64, day: Day? = nil, method: String? = nil, reference: String? = nil) {
        self.amount = amount; self.day = day; self.method = method; self.reference = reference
    }
}

public struct Event: Codable, Equatable, Sendable {
    public var id: Int64
    public var invoiceId: Int64
    public var invoiceNumber: String?
    public var customerName: String
    public var at: Int64
    public var kind: String
    public var detail: String
}

/// The two names and addresses printed on an invoice. While it is a draft they follow the customer and the
/// business profile; issuing fixes them, so a later change of address never rewrites a document already sent.
public struct Parties: Codable, Equatable, Sendable {
    public var customerName: String
    public var customerAddress: String
    public var businessName: String
    public var businessAddress: String
    public var businessEmail: String
    public var taxNumber: String
    public init(_ c: Customer, _ s: Settings) {
        customerName = c.name; customerAddress = c.address
        businessName = s.businessName; businessAddress = s.businessAddress; businessEmail = s.businessEmail; taxNumber = s.taxNumber
    }
}

public struct InvoiceDetail: Codable, Sendable {
    public var invoice: Invoice
    /// The customer as they are now: where the next email goes. What the invoice itself says is in `parties`.
    public var customer: Customer
    public var parties: Parties
    public var lines: [InvoiceLine]
    public var taxGroups: [TaxGroup]
    public var payments: [Payment]
    public var events: [Event]
    public var link: String
    /// The next reminder that will go out, if any.
    public var nextReminder: UpcomingReminder?
}

public struct UpcomingReminder: Codable, Equatable, Sendable {
    public var day: Day
    public var subject: String
}

public struct Schedule: Codable, Equatable, Sendable {
    public var id: Int64
    public var customerId: Int64
    public var customerName: String
    public var name: String
    /// weekly, monthly, quarterly or yearly.
    public var interval: String
    public var nextDay: Day
    public var endDay: Day?
    public var termsDays: Int64
    public var autoSend: Bool
    public var lines: [LineInput]
    public var discount: Discount
    public var notes: String
    public var active: Bool
    public var currency: String
    public var generated: Int64
    public var amount: Int64
    /// Why the schedule was stopped automatically: its invoice could not be created. Nil once someone has saved it again.
    public var stoppedBecause: String?
    /// The customer's standing purchase order, copied onto every invoice.
    public var poNumber: String = ""
}

public struct ScheduleInput: Codable, Sendable {
    public var customerId: Int64
    public var name: String
    public var interval: String
    public var nextDay: Day
    public var endDay: Day?
    public var termsDays: Int64?
    public var autoSend: Bool?
    public var lines: [LineInput]
    public var discount: Discount?
    public var notes: String?
    public var active: Bool?
    public var poNumber: String?
    public init(customerId: Int64, name: String, interval: String, nextDay: Day, endDay: Day? = nil,
                termsDays: Int64? = nil, autoSend: Bool? = nil, lines: [LineInput], discount: Discount? = nil,
                notes: String? = nil, active: Bool? = nil, poNumber: String? = nil) {
        self.poNumber = poNumber
        self.customerId = customerId; self.name = name; self.interval = interval; self.nextDay = nextDay
        self.endDay = endDay; self.termsDays = termsDays; self.autoSend = autoSend; self.lines = lines
        self.discount = discount; self.notes = notes; self.active = active
    }
}

public struct ReminderRule: Codable, Equatable, Sendable {
    public var id: Int64
    /// Days relative to the due date: -3 is three days before, 7 is a week after.
    public var offsetDays: Int64
    public var subject: String
    public var body: String
    public var active: Bool
}

public struct ReminderRuleInput: Codable, Sendable {
    public var offsetDays: Int64
    public var subject: String
    public var body: String
    public var active: Bool?
    public init(offsetDays: Int64, subject: String, body: String, active: Bool? = nil) {
        self.offsetDays = offsetDays; self.subject = subject; self.body = body; self.active = active
    }
}

public struct OutboxMessage: Codable, Equatable, Sendable {
    public var id: Int64
    public var at: Int64
    public var recipient: String
    public var subject: String
    public var body: String
    /// invoice, reminder or receipt.
    public var kind: String
    public var invoiceId: Int64
    public var invoiceNumber: String?
    /// sent or failed.
    public var status: String
    public var error: String
}

public struct TickResult: Codable, Equatable, Sendable {
    public var invoicesGenerated: Int = 0
    public var remindersSent: Int = 0
    public var remindersFailed: Int = 0
    public var remindersSkipped: Int = 0
    public init() {}
}

public struct Health: Codable, Equatable, Sendable {
    public var ok: Bool
    public var problem: String?
}

public struct ReminderPreview: Codable, Equatable, Sendable {
    public var subject: String
    public var body: String
    public var recipient: String
    /// The real invoice the figures came from; nil when they are made up.
    public var invoiceNumber: String?
    public var sample: Bool
}
