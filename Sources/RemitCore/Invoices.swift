import Foundation

extension Ledger {
    static let invoiceSelect = "SELECT i.*, c.name AS customer_name FROM invoices i JOIN customers c ON c.id = i.customer_id"

    func invoice(from r: Row, today: Day) -> Invoice {
        let status = r.text("status")
        let total = r.int("total"), paid = r.int("paid")
        let due = r.day("due_day")
        let overdue = status == "open" && due < today
        let state: String
        switch status {
        case "open": state = overdue ? "overdue" : paid > 0 ? "partial" : r.optInt("viewed_at") != nil ? "viewed" : "sent"
        default: state = status
        }
        return Invoice(
            id: r.int("id"), number: r.optText("number"), customerId: r.int("customer_id"),
            customerName: r.text("customer_name"), status: status, state: state, currency: r.text("currency"),
            issueDay: r.day("issue_day"), dueDay: due,
            discount: Discount.make(kind: r.text("discount_kind"), value: r.int("discount_value")),
            notes: r.text("notes"), token: r.text("token"), sentAt: r.optInt("sent_at"), viewedAt: r.optInt("viewed_at"),
            paidAt: r.optInt("paid_at"), paidDay: r.optDay("paid_day"), voidedAt: r.optInt("voided_at"),
            createdAt: r.int("created_at"), scheduleId: r.optInt("schedule_id"), subtotal: r.int("subtotal"),
            discountAmount: r.int("discount"), tax: r.int("tax"), total: total, paid: paid,
            balance: status == "open" ? total - paid : 0, daysOverdue: overdue ? Int64(today.n - due.n) : 0,
            remindersPausedUntil: status == "open" ? r.optDay("remind_after").flatMap { $0 > today ? $0 : nil } : nil,
            poNumber: r.text("po_number"))
    }

    func storeParties(_ id: Int64, _ parties: Parties) throws {
        try db.run("UPDATE invoices SET parties = ? WHERE id = ?", [.text(String(decoding: try JSONEncoder().encode(parties), as: UTF8.self)), .int(id)])
    }

    func invoiceRow(_ id: Int64) throws -> Row {
        guard let row = try db.one(Ledger.invoiceSelect + " WHERE i.id = ?", [.int(id)]) else {
            throw RemitError.notFound("no invoice with id \(id)")
        }
        return row
    }

    func label(_ r: Row) -> String { r.optText("number") ?? "the draft" }

    public func invoice(_ id: Int64) throws -> InvoiceDetail {
        try locked { try detail(try invoiceRow(id)) }
    }

    func detail(_ row: Row) throws -> InvoiceDetail {
        let inv = invoice(from: row, today: today)
        let lines = try db.query("SELECT * FROM invoice_lines WHERE invoice_id = ? ORDER BY position", [.int(inv.id)]).map {
            InvoiceLine(description: $0.text("description"), qtyMilli: $0.int("qty_milli"), unitMinor: $0.int("unit_minor"),
                        taxBp: $0.int("tax_bp"), amount: $0.int("amount"))
        }
        let totals = try Totals.compute(
            lines: lines.map { LineInput(description: $0.description, qtyMilli: $0.qtyMilli, unitMinor: $0.unitMinor, taxBp: $0.taxBp) },
            discount: inv.discount)
        let events = try db.query("""
            SELECT e.*, i.number, c.name AS customer_name FROM events e
            JOIN invoices i ON i.id = e.invoice_id JOIN customers c ON c.id = i.customer_id
            WHERE e.invoice_id = ? ORDER BY e.id DESC
            """, [.int(inv.id)]).map(event)
        let customer = try customer(inv.customerId)
        let fixed = try row.optText("parties").map { try JSONDecoder().decode(Parties.self, from: Data($0.utf8)) }
        return InvoiceDetail(invoice: inv, customer: customer, parties: fixed ?? Parties(customer, settings), lines: lines, taxGroups: totals.taxGroups,
                             payments: try payments(where: "p.invoice_id = ?", [.int(inv.id)]), events: events,
                             link: settings.baseUrl + "/i/" + inv.token, nextReminder: try upcomingReminder(for: inv))
    }

    func payments(where clause: String, _ binds: [SQLValue], limit: Int = 1000) throws -> [Payment] {
        try db.query("""
            SELECT p.*, i.number, i.currency, c.name AS customer_name FROM payments p
            JOIN invoices i ON i.id = p.invoice_id JOIN customers c ON c.id = i.customer_id
            WHERE \(clause) ORDER BY p.day DESC, p.id DESC LIMIT \(limit)
            """, binds).map { r in
            Payment(id: r.int("id"), invoiceId: r.int("invoice_id"), invoiceNumber: r.text("number"),
                    customerName: r.text("customer_name"), amount: r.int("amount"), currency: r.text("currency"),
                    day: r.day("day"), method: r.text("method"), reference: r.text("reference"),
                    bankLineId: r.optInt("bank_line_id"), createdAt: r.int("created_at"))
        }
    }

    public func recentPayments(limit: Int = 50) throws -> [Payment] {
        try locked { try payments(where: "1 = 1", [], limit: limit) }
    }

    /// `state` is one of the states an invoice reports, or "unpaid" for everything still owed.
    public func invoices(state: String? = nil, customerId: Int64? = nil, search: String? = nil) throws -> [Invoice] {
        try locked {
            let today = self.today
            var clause = " WHERE 1 = 1"
            var binds: [SQLValue] = []
            // The stored status narrows it down by index; what "viewed" or "overdue" adds to that is worked out below.
            if let state, !state.isEmpty, state != "all" {
                clause += " AND i.status = ?"
                binds.append(.text(["draft", "paid", "void"].contains(state) ? state : "open"))
                if state == "overdue" { clause += " AND i.due_day < ?"; binds.append(.of(today)) }
            }
            if let customerId { clause += " AND i.customer_id = ?"; binds.append(.int(customerId)) }
            var all = try db.query(Ledger.invoiceSelect + clause + " ORDER BY i.issue_day DESC, i.id DESC", binds)
                .map { invoice(from: $0, today: today) }
            if let state, !state.isEmpty, state != "all" {
                all = all.filter { state == "unpaid" ? $0.status == "open" : $0.state == state }
            }
            if let q = search?.trimmingCharacters(in: .whitespaces).lowercased(), !q.isEmpty {
                all = all.filter { ($0.number ?? "draft").lowercased().contains(q) || $0.customerName.lowercased().contains(q)
                    || $0.poNumber.lowercased().contains(q) }
            }
            return all
        }
    }

    private struct CleanInvoice {
        var customer: Customer
        var issue: Day
        var due: Day
        var lines: [LineInput]
        var po: String
        var discount: Discount
        var notes: String
        var totals: Totals
    }

    static func cleanPO(_ raw: String?) throws -> String {
        let po = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard po.count <= 60, !po.contains(where: \.isNewline) else { throw RemitError.invalid("a purchase order number is one line of 60 characters at most") }
        return po
    }

    private func clean(_ input: InvoiceInput) throws -> CleanInvoice {
        let customer = try customer(input.customerId)
        guard !customer.archived else { throw RemitError.conflict("\(customer.name) is archived; restore them to invoice them") }
        let issue = input.issueDay ?? today
        let due = input.dueDay ?? issue.adding(days: Int(customer.termsDays))
        guard due >= issue else { throw RemitError.invalid("the due date cannot be before the issue date") }
        guard due.n - issue.n <= 3660 else { throw RemitError.invalid("the due date is more than ten years after the issue date") }
        let lines = try input.lines.enumerated().map { i, line in
            var l = line
            l.description = l.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !l.description.isEmpty, l.description.count <= 500 else {
                throw RemitError.invalid("line \(i + 1): a description is required (500 characters at most)")
            }
            return l
        }
        let discount = input.discount ?? .none
        let notes = (input.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard notes.count <= 2000 else { throw RemitError.invalid("notes can be 2,000 characters at most") }
        let po = try Ledger.cleanPO(input.poNumber)
        return CleanInvoice(customer: customer, issue: issue, due: due, lines: lines, po: po, discount: discount, notes: notes,
                            totals: try Totals.compute(lines: lines, discount: discount))
    }

    private func writeLines(_ id: Int64, _ c: CleanInvoice) throws {
        try db.run("DELETE FROM invoice_lines WHERE invoice_id = ?", [.int(id)])
        for (i, line) in c.lines.enumerated() {
            try db.run("INSERT INTO invoice_lines(invoice_id, position, description, qty_milli, unit_minor, tax_bp, amount) VALUES(?,?,?,?,?,?,?)",
                       [.int(id), .of(i), .text(line.description), .int(line.qtyMilli), .int(line.unitMinor), .int(line.taxBp), .int(c.totals.lineAmounts[i])])
        }
    }

    @discardableResult
    public func createInvoice(_ input: InvoiceInput, scheduleId: Int64? = nil) throws -> InvoiceDetail {
        try write {
            let c = try clean(input)
            let id = try db.run("""
                INSERT INTO invoices(customer_id, status, currency, issue_day, due_day, discount_kind, discount_value, notes,
                  token, created_at, schedule_id, subtotal, discount, tax, total, po_number)
                VALUES(?, 'draft', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.int(c.customer.id), .text(c.customer.currency), .of(c.issue), .of(c.due), .text(c.discount.kind),
                      .int(c.discount.value), .text(c.notes), .text(Ledger.token()), .int(now), .of(scheduleId),
                      .int(c.totals.subtotal), .int(c.totals.discount), .int(c.totals.tax), .int(c.totals.total), .text(c.po)])
            try writeLines(id, c)
            try log(id, "created", scheduleId == nil ? "Draft created" : "Draft created by a recurring schedule")
            try audit("invoice.created", id: id, label: "Draft",
                      "Draft for \(c.customer.name), \(Money.display(c.totals.total, currency: c.customer.currency))" + (scheduleId == nil ? "" : ", from a recurring schedule"))
            return try detail(try invoiceRow(id))
        }
    }

    @discardableResult
    public func updateInvoice(_ id: Int64, _ input: InvoiceInput) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") == "draft" else {
                throw RemitError.conflict("\(label(row)) has been issued and cannot be edited; void it and issue a corrected copy")
            }
            let c = try clean(input)
            try db.run("""
                UPDATE invoices SET customer_id=?, currency=?, issue_day=?, due_day=?, discount_kind=?, discount_value=?, notes=?,
                  subtotal=?, discount=?, tax=?, total=?, po_number=? WHERE id=?
                """, [.int(c.customer.id), .text(c.customer.currency), .of(c.issue), .of(c.due), .text(c.discount.kind),
                      .int(c.discount.value), .text(c.notes), .int(c.totals.subtotal), .int(c.totals.discount),
                      .int(c.totals.tax), .int(c.totals.total), .text(c.po), .int(id)])
            try writeLines(id, c)
            let currency = row.text("currency")
            try audit("invoice.edited", id: id, label: "Draft", "Draft for \(c.customer.name) edited",
                      before: "\(row.text("customer_name")), \(Money.display(row.int("total"), currency: currency)), due \(row.day("due_day"))",
                      after: "\(c.customer.name), \(Money.display(c.totals.total, currency: c.customer.currency)), due \(c.due)")
            return try detail(try invoiceRow(id))
        }
    }

    public func deleteInvoice(_ id: Int64) throws {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") == "draft" else {
                throw RemitError.conflict("\(label(row)) has been issued; it can be voided but not deleted")
            }
            try db.run("DELETE FROM events WHERE invoice_id = ?", [.int(id)])
            try db.run("DELETE FROM invoices WHERE id = ?", [.int(id)])
            try audit("invoice.deleted", id: id, label: "Draft",
                      "Draft for \(row.text("customer_name")) deleted, \(Money.display(row.int("total"), currency: row.text("currency")))")
        }
    }

    /// Issues a draft: gives it the next number and makes it payable. With `deliver`, also emails the customer.
    /// The number and the status change are one transaction, so a failed issue never burns a number.
    /// `redate` dates it today and keeps the same number of days to pay, for a draft that waited longer than it meant to.
    @discardableResult
    public func sendInvoice(_ id: Int64, deliver: Bool = true, redate: Bool = false) throws -> InvoiceDetail {
        try write {
            var row = try invoiceRow(id)
            guard row.text("status") == "draft" else { throw RemitError.conflict("\(label(row)) has already been issued") }
            guard try db.scalar("SELECT COUNT(*) FROM invoice_lines WHERE invoice_id = ?", [.int(id)]) > 0 else {
                throw RemitError.invalid("add at least one line before issuing")
            }
            guard row.int("total") > 0 else { throw RemitError.invalid("an invoice with nothing to pay cannot be issued") }
            let customer = try customer(row.int("customer_id"))
            guard !customer.archived else { throw RemitError.conflict("\(customer.name) is archived; restore them to issue this invoice") }
            if deliver, customer.email.isEmpty {
                throw RemitError.invalid("\(customer.name) has no email address; add one, or issue without emailing")
            }
            let written = row.day("issue_day")
            if redate, written != today {
                try db.run("UPDATE invoices SET issue_day = ?, due_day = ? WHERE id = ?",
                           [.of(today), .of(today.adding(days: row.day("due_day").n - written.n)), .int(id)])
                try log(id, "redated", "Dated \(today.long) instead of \(written.long)")
                row = try invoiceRow(id)
            }
            var s = settings
            var number = Ledger.formatNumber(prefix: s.numberPrefix, n: s.nextNumber)
            while try db.scalar("SELECT COUNT(*) FROM invoices WHERE number = ?", [.text(number)]) > 0 {
                s.nextNumber += 1
                number = Ledger.formatNumber(prefix: s.numberPrefix, n: s.nextNumber)
            }
            s.nextNumber += 1
            try storeSettings(s)
            try db.run("UPDATE invoices SET status = 'open', number = ?, sent_at = ? WHERE id = ?", [.text(number), .int(now), .int(id)])
            try storeParties(id, Parties(customer, s))
            try log(id, "issued", "Issued as \(number)")
            var delivery = "not emailed"
            if deliver {
                delivery = try deliverInvoice(id, to: customer) ? "emailed to \(customer.email)" : "email to \(customer.email) failed"
            }
            try audit("invoice.sent", id: id, label: number,
                      "Issued to \(customer.name) for \(Money.display(row.int("total"), currency: row.text("currency"))), due \(row.day("due_day").long), \(delivery)",
                      before: "draft", after: "sent")
            return try detail(try invoiceRow(id))
        }
    }

    /// Emails an issued invoice and notes how that went in its history. Returns whether it was delivered.
    private func deliverInvoice(_ id: Int64, to customer: Customer) throws -> Bool {
        let inv = invoice(from: try invoiceRow(id), today: today)
        let ok = try mail(to: customer.email, subject: "Invoice \(inv.number ?? "") from \(settings.businessName)",
                          body: Template.render(Ledger.invoiceEmail, fields(inv, customer)), kind: "invoice", invoiceId: id)
        try log(id, ok ? "emailed" : "email_failed", ok ? "Emailed to \(customer.email)" : "Email to \(customer.email) failed")
        return ok
    }

    /// Emails an unpaid invoice again: the first attempt failed, it was issued without emailing, or the customer lost it.
    /// Goes to the address the customer has now.
    @discardableResult
    public func emailInvoice(_ id: Int64) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") == "open" else {
                throw RemitError.conflict(row.text("status") == "draft" ? "a draft has to be issued before it can be emailed" : "\(label(row)) is \(row.text("status")); there is nothing to ask for")
            }
            let customer = try customer(row.int("customer_id"))
            guard !customer.email.isEmpty else { throw RemitError.invalid("\(customer.name) has no email address; add one first") }
            let ok = try deliverInvoice(id, to: customer)
            try audit("invoice.emailed", id: id, label: label(row), ok ? "Emailed again to \(customer.email)" : "Email to \(customer.email) failed")
            return try detail(try invoiceRow(id))
        }
    }

    /// Gives an issued invoice a new private link. The old one stops working at once, for when it reached the wrong person.
    @discardableResult
    public func replaceLink(_ id: Int64) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") != "draft" else { throw RemitError.conflict("a draft has no customer link yet") }
            try db.run("UPDATE invoices SET token = ? WHERE id = ?", [.text(Ledger.token()), .int(id)])
            try log(id, "link_replaced", "Customer link replaced; the old one no longer opens")
            // The tokens themselves are secrets, so the log says that they changed and not what they are.
            try audit("invoice.link_replaced", id: id, label: label(row), "The customer link was replaced; the old one no longer opens")
            return try detail(try invoiceRow(id))
        }
    }

    static let invoiceEmail = "Hi {{customer.name}},\n\nHere is invoice {{invoice.number}} for {{invoice.total}}, due on {{due_date}}.\n\nView it here: {{link}}\n\nThank you,\n{{business.name}}"
    static let receiptEmail = "Hi {{customer.name}},\n\nWe have received your payment for invoice {{invoice.number}}. It is now paid in full.\n\nThank you,\n{{business.name}}"

    func fields(_ inv: Invoice, _ customer: Customer) -> [String: String] {
        let s = settings
        return [
            "customer.name": customer.name,
            "invoice.number": inv.number ?? "draft",
            "invoice.total": Money.display(inv.total, currency: inv.currency),
            "amount_due": Money.display(inv.balance, currency: inv.currency),
            "due_date": inv.dueDay.long,
            "days_overdue": String(inv.daysOverdue),
            "link": s.baseUrl + "/i/" + inv.token,
            "business.name": s.businessName,
            "po_number": inv.poNumber,
        ]
    }

    @discardableResult
    /// Holds reminders for an invoice until a day, or resumes them with nil. The invoice stays overdue in every
    /// report: only the chasing stops. When the hold ends, one reminder goes out, not the backlog.
    public func pauseReminders(_ id: Int64, until: Day?) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") == "open" else { throw RemitError.conflict("\(label(row)) is not awaiting payment") }
            if let until {
                guard until > today else { throw RemitError.invalid("choose a day after today") }
                guard until.n - today.n <= 90 else { throw RemitError.invalid("reminders can be paused for at most 90 days") }
                try db.run("UPDATE invoices SET remind_after = ? WHERE id = ?", [.of(until), .int(id)])
                try log(id, "reminders_paused", "Reminders paused until \(until.long)")
                try audit("reminder.paused", id: id, label: label(row), "Reminders for \(row.text("customer_name")) paused until \(until.long)",
                          before: row.optDay("remind_after").flatMap { $0 > today ? "paused until \($0.long)" : nil } ?? "sending", after: "paused until \(until.long)")
            } else {
                guard row.optDay("remind_after").map({ $0 > today }) == true else { return try detail(row) }
                try db.run("UPDATE invoices SET remind_after = NULL WHERE id = ?", [.int(id)])
                try log(id, "reminders_resumed", "Reminders resumed")
                try audit("reminder.resumed", id: id, label: label(row), "Reminders for \(row.text("customer_name")) resumed",
                          before: "paused until \(row.day("remind_after").long)", after: "sending")
            }
            return try detail(try invoiceRow(id))
        }
    }

    public func voidInvoice(_ id: Int64) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(id)
            guard row.text("status") == "open" else {
                throw RemitError.conflict(row.text("status") == "draft" ? "a draft can be deleted, not voided" : "\(label(row)) is \(row.text("status")) and cannot be voided")
            }
            guard row.int("paid") == 0 else {
                throw RemitError.conflict("\(label(row)) has payments recorded; remove them before voiding")
            }
            try db.run("UPDATE invoices SET status = 'void', voided_at = ? WHERE id = ?", [.int(now), .int(id)])
            try log(id, "voided", "Voided")
            try audit("invoice.voided", id: id, label: label(row),
                      "Voided: \(row.text("customer_name")) no longer owes \(Money.display(row.int("total"), currency: row.text("currency")))",
                      before: invoice(from: row, today: today).state, after: "void")
            return try detail(try invoiceRow(id))
        }
    }

    /// A new draft with the same customer, lines, discount and notes, dated today.
    @discardableResult
    public func duplicateInvoice(_ id: Int64) throws -> InvoiceDetail {
        try write {
            let d = try detail(try invoiceRow(id))
            return try createInvoice(InvoiceInput(
                customerId: d.invoice.customerId,
                lines: d.lines.map { LineInput(description: $0.description, qtyMilli: $0.qtyMilli, unitMinor: $0.unitMinor, taxBp: $0.taxBp) },
                discount: d.invoice.discount, notes: d.invoice.notes))     // a new order needs its own PO number
        }
    }

    /// Records money received. A payment can never take an invoice past its total.
    @discardableResult
    public func recordPayment(_ invoiceId: Int64, _ input: PaymentInput, bankLineId: Int64? = nil) throws -> InvoiceDetail {
        try write {
            let row = try invoiceRow(invoiceId)
            guard row.text("status") == "open" else {
                throw RemitError.conflict("\(label(row)) is \(row.text("status")); payments can only be recorded on an unpaid invoice")
            }
            let currency = row.text("currency")
            let balance = row.int("total") - row.int("paid")
            guard input.amount > 0 else { throw RemitError.invalid("the payment amount must be more than zero") }
            guard input.amount <= balance else {
                throw RemitError.invalid("\(Money.display(input.amount, currency: currency)) is more than the \(Money.display(balance, currency: currency)) still owed on \(label(row))")
            }
            let day = input.day ?? today
            guard day <= today.adding(days: 1) else { throw RemitError.invalid("the payment date is in the future") }
            // A slip like 2016 for 2026 would count as ten years early and bend every forecast for this customer.
            guard bankLineId != nil || day >= row.day("issue_day").adding(days: -366) else {
                throw RemitError.invalid("the payment date is more than a year before the invoice was issued; check the year")
            }
            let method = (input.method ?? "bank transfer").trimmingCharacters(in: .whitespaces)
            let reference = (input.reference ?? "").trimmingCharacters(in: .whitespaces)
            guard method.count <= 40 else { throw RemitError.invalid("the payment method can be 40 characters at most") }
            guard reference.count <= 200 else { throw RemitError.invalid("the reference can be 200 characters at most") }
            try db.run("INSERT INTO payments(invoice_id, amount, day, method, reference, bank_line_id, created_at) VALUES(?,?,?,?,?,?,?)",
                       [.int(invoiceId), .int(input.amount), .of(day), .text(method), .text(reference), .of(bankLineId), .int(now)])
            try log(invoiceId, "payment", "Payment of \(Money.display(input.amount, currency: currency)) recorded")
            try audit("payment.recorded", id: invoiceId, label: label(row),
                      "\(Money.display(input.amount, currency: currency)) from \(row.text("customer_name")) by \(method.isEmpty ? "unknown method" : method)"
                        + (bankLineId == nil ? "" : ", matched from a bank statement"),
                      before: "\(Money.display(balance, currency: currency)) owed", after: "\(Money.display(balance - input.amount, currency: currency)) owed")
            try settle(invoiceId)
            return try detail(try invoiceRow(invoiceId))
        }
    }

    /// Recomputes what has been paid from the payment rows, and moves the invoice between open and paid to match.
    private func settle(_ invoiceId: Int64) throws {
        let row = try invoiceRow(invoiceId)
        let sums = try db.one("SELECT COALESCE(SUM(amount), 0) AS paid, MAX(day) AS last FROM payments WHERE invoice_id = ?", [.int(invoiceId)])!
        let paid = sums.int("paid")
        if paid >= row.int("total") {
            try db.run("UPDATE invoices SET paid = ?, status = 'paid', paid_at = ?, paid_day = ? WHERE id = ?",
                       [.int(paid), .int(now), .of(sums.optDay("last")), .int(invoiceId)])
            if row.text("status") != "paid" {
                try log(invoiceId, "paid", "Paid in full")
                try audit("invoice.paid", id: invoiceId, label: label(row),
                          "Paid in full by \(row.text("customer_name")): \(Money.display(row.int("total"), currency: row.text("currency")))",
                          before: invoice(from: row, today: today).state, after: "paid")
                let customer = try customer(row.int("customer_id"))
                if settings.sendReceipts, !customer.email.isEmpty {
                    let inv = invoice(from: try invoiceRow(invoiceId), today: today)
                    try mail(to: customer.email, subject: "Receipt for invoice \(inv.number ?? "")",
                             body: Template.render(Ledger.receiptEmail, fields(inv, customer)), kind: "receipt", invoiceId: invoiceId)
                }
            }
        } else {
            try db.run("UPDATE invoices SET paid = ?, status = 'open', paid_at = NULL, paid_day = NULL WHERE id = ?", [.int(paid), .int(invoiceId)])
            if row.text("status") == "paid" {
                try log(invoiceId, "reopened", "Reopened: a payment was removed")
                try audit("invoice.reopened", id: invoiceId, label: label(row), "Owed again after a payment was removed", before: "paid", after: "unpaid")
            }
        }
    }

    /// Removes a payment recorded by mistake. The invoice reopens if it was paid; a matched bank line is freed.
    @discardableResult
    public func deletePayment(_ id: Int64) throws -> InvoiceDetail {
        try write {
            guard let p = try db.one("SELECT * FROM payments WHERE id = ?", [.int(id)]) else {
                throw RemitError.notFound("no payment with id \(id)")
            }
            let row = try invoiceRow(p.int("invoice_id"))
            try db.run("DELETE FROM payments WHERE id = ?", [.int(id)])
            // If what was left of its deposit had been set aside, all of it is in question again.
            if let line = p.optInt("bank_line_id") { try db.run("UPDATE bank_lines SET ignored = 0 WHERE id = ?", [.int(line)]) }
            try log(row.int("id"), "payment_removed", "Payment of \(Money.display(p.int("amount"), currency: row.text("currency"))) removed")
            let owed = row.text("status") == "open" ? row.int("total") - row.int("paid") : 0
            try audit("payment.removed", id: row.int("id"), label: label(row),
                      "\(Money.display(p.int("amount"), currency: row.text("currency"))) from \(row.text("customer_name")) removed"
                        + (p.optInt("bank_line_id") == nil ? "" : "; the bank deposit needs matching again"),
                      before: "\(Money.display(owed, currency: row.text("currency"))) owed",
                      after: "\(Money.display(owed + p.int("amount"), currency: row.text("currency"))) owed")
            try settle(row.int("id"))
            return try detail(try invoiceRow(row.int("id")))
        }
    }

    /// Whether an issued invoice in these books answers to this link. It only reads, so looking through every account's
    /// books for the one a link belongs to writes to none of the others.
    func answers(to token: String) throws -> Bool {
        guard token.count >= 16 else { return false }
        return try locked { try db.scalar("SELECT COUNT(*) FROM invoices WHERE token = ? AND status != 'draft'", [.text(token)]) > 0 }
    }

    /// What a customer sees through their private link. The first visit is recorded; drafts and unknown tokens are not found.
    /// `opened` is false when a program only asked whether the page exists.
    public func publicInvoice(token: String, opened: Bool = true) throws -> InvoiceDetail {
        try write {
            guard token.count >= 16, let row = try db.one(Ledger.invoiceSelect + " WHERE i.token = ?", [.text(token)]),
                  row.text("status") != "draft"
            else { throw RemitError.notFound("this invoice link is not valid") }
            if opened, row.optInt("viewed_at") == nil, row.text("status") == "open" {
                try db.run("UPDATE invoices SET viewed_at = ? WHERE id = ?", [.int(now), .int(row.int("id"))])
                try log(row.int("id"), "viewed", "Viewed by the customer")
                try acting(as: "customer") {
                    try audit("invoice.viewed", id: row.int("id"), label: label(row), "Opened by \(row.text("customer_name")) for the first time", before: "sent", after: "viewed")
                }
            }
            return try detail(try invoiceRow(row.int("id")))
        }
    }
}
