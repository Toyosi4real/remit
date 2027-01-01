import Foundation

extension Ledger {
    // MARK: Recurring schedules

    static let intervals = ["weekly", "monthly", "quarterly", "yearly"]

    private func schedule(from r: Row) throws -> Schedule {
        let lines = try JSONDecoder().decode([LineInput].self, from: Data(r.text("lines").utf8))
        let discount = Discount.make(kind: r.text("discount_kind"), value: r.int("discount_value"))
        var stopped: String?
        if !r.bool("active"), let last = try db.one("SELECT action, summary FROM audit_log WHERE entity = 'schedule' AND entity_id = ? ORDER BY id DESC LIMIT 1", [.int(r.int("id"))]),
           last.text("action") == "schedule.paused" {
            stopped = last.text("summary").replacingOccurrences(of: "Paused: ", with: "")
        }
        return Schedule(id: r.int("id"), customerId: r.int("customer_id"), customerName: r.text("customer_name"),
                        name: r.text("name"), interval: r.text("interval"), nextDay: r.day("next_day"),
                        endDay: r.optDay("end_day"), termsDays: r.int("terms_days"), autoSend: r.bool("auto_send"),
                        lines: lines, discount: discount, notes: r.text("notes"), active: r.bool("active"),
                        currency: r.text("currency"), generated: r.int("generated"),
                        amount: (try? Totals.compute(lines: lines, discount: discount).total) ?? 0,
                        stoppedBecause: stopped, poNumber: r.text("po_number"))
    }

    private static let scheduleSelect = "SELECT s.*, c.name AS customer_name, c.currency FROM schedules s JOIN customers c ON c.id = s.customer_id"

    public func schedules() throws -> [Schedule] {
        try locked { try db.query(Ledger.scheduleSelect + " ORDER BY s.active DESC, s.next_day, s.id").map(schedule) }
    }

    public func schedule(_ id: Int64) throws -> Schedule {
        try locked {
            guard let row = try db.one(Ledger.scheduleSelect + " WHERE s.id = ?", [.int(id)]) else {
                throw RemitError.notFound("no schedule with id \(id)")
            }
            return try schedule(from: row)
        }
    }

    /// A schedule is checked as strictly as the invoices it will create. Anything an invoice would refuse is
    /// refused here, while a person is looking, and not months later when the invoice comes due overnight.
    /// `existing` is the date an edited schedule already has: leaving that alone is always allowed.
    private func check(_ input: ScheduleInput, existing: Day? = nil) throws -> (name: String, terms: Int64, lines: String, notes: String, po: String) {
        let customer = try customer(input.customerId)
        guard !customer.archived else { throw RemitError.conflict("\(customer.name) is archived") }
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120 else { throw RemitError.invalid("a schedule name is required (120 characters at most)") }
        guard Ledger.intervals.contains(input.interval) else { throw RemitError.invalid("interval must be weekly, monthly, quarterly or yearly") }
        // A slip like 2016 for 2026 would otherwise bill ten years of invoices, a few dozen at a time.
        guard input.nextDay == existing || input.nextDay >= today.adding(days: -366) else {
            throw RemitError.invalid("the next invoice date is more than a year ago; check the year")
        }
        if let end = input.endDay, end < input.nextDay { throw RemitError.invalid("the end date is before the next invoice date") }
        let terms = input.termsDays ?? customer.termsDays
        guard terms >= 0, terms <= 365 else { throw RemitError.invalid("payment terms must be 0 to 365 days") }
        guard !input.lines.isEmpty else { throw RemitError.invalid("add at least one line") }
        let lines = try input.lines.enumerated().map { i, line in
            var l = line
            l.description = l.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !l.description.isEmpty, l.description.count <= 500 else {
                throw RemitError.invalid("line \(i + 1): a description is required (500 characters at most)")
            }
            return l
        }
        let notes = (input.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard notes.count <= 2000 else { throw RemitError.invalid("notes can be 2,000 characters at most") }
        guard try Totals.compute(lines: lines, discount: input.discount ?? .none).total > 0 else {
            throw RemitError.invalid("a schedule must bill more than zero")
        }
        return (name, terms, String(decoding: try JSONEncoder().encode(lines), as: UTF8.self), notes, try Ledger.cleanPO(input.poNumber))
    }

    @discardableResult
    public func createSchedule(_ input: ScheduleInput) throws -> Schedule {
        try write {
            let c = try check(input)
            let discount = input.discount ?? .none
            let id = try db.run("""
                INSERT INTO schedules(customer_id, name, interval, anchor, next_day, end_day, terms_days, auto_send, lines,
                  discount_kind, discount_value, notes, active, created_at, po_number) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [.int(input.customerId), .text(c.name), .text(input.interval), .of(input.nextDay.civil.day),
                      .of(input.nextDay), .of(input.endDay), .int(c.terms), .of(input.autoSend ?? true), .text(c.lines),
                      .text(discount.kind), .int(discount.value), .text(c.notes), .of(input.active ?? true), .int(now), .text(c.po)])
            let made = try schedule(id)
            try audit("schedule.created", id: id, label: c.name, "\(made.customerName) billed \(Money.display(made.amount, currency: made.currency)) \(made.interval), starting \(made.nextDay.long)")
            return made
        }
    }

    @discardableResult
    public func updateSchedule(_ id: Int64, _ input: ScheduleInput) throws -> Schedule {
        try write {
            let existing = try schedule(id)
            let c = try check(input, existing: existing.nextDay)
            let discount = input.discount ?? .none
            // Moving the next date re-anchors the schedule; leaving it alone keeps the original day of the month.
            // A weekly schedule has no day of the month to keep, so one that stops being weekly takes its next date's.
            let keep = input.nextDay == existing.nextDay && (existing.interval != "weekly" || input.interval == "weekly")
            let anchor = keep ? Int(try db.scalar("SELECT anchor FROM schedules WHERE id = ?", [.int(id)])) : input.nextDay.civil.day
            // Switched back on after a pause: only the latest missed date is billed, not every one the pause covered.
            var next = input.nextDay
            if !existing.active, input.active == true, next == existing.nextDay {
                while true {
                    let following = Ledger.advance(next, interval: input.interval, anchor: anchor)
                    if following > today { break }
                    next = following
                }
                if let end = input.endDay, next > end { throw RemitError.invalid("this schedule ended on \(end.long); move its end date before switching it on") }
            }
            try db.run("""
                UPDATE schedules SET customer_id=?, name=?, interval=?, anchor=?, next_day=?, end_day=?, terms_days=?, auto_send=?,
                  lines=?, discount_kind=?, discount_value=?, notes=?, active=?, po_number=? WHERE id=?
                """, [.int(input.customerId), .text(c.name), .text(input.interval), .of(anchor), .of(next), .of(input.endDay),
                      .int(c.terms), .of(input.autoSend ?? existing.autoSend), .text(c.lines), .text(discount.kind),
                      .int(discount.value), .text(c.notes), .of(input.active ?? existing.active), .text(c.po), .int(id)])
            let saved = try schedule(id)
            let describe = { (s: Schedule) in "\(s.customerName), \(Money.display(s.amount, currency: s.currency)) \(s.interval), next \(s.nextDay), \(s.active ? "active" : "paused")" }
            try audit("schedule.edited", id: id, label: saved.name, "Recurring schedule edited", before: describe(existing), after: describe(saved))
            return try schedule(id)              // read again: being saved is what clears an automatic stop
        }
    }

    public func deleteSchedule(_ id: Int64) throws {
        try write {
            let s = try schedule(id)
            try db.run("DELETE FROM schedules WHERE id = ?", [.int(id)])
            try audit("schedule.deleted", id: id, label: s.name, "Recurring schedule for \(s.customerName) deleted after \(s.generated) invoice\(s.generated == 1 ? "" : "s")")
        }
    }

    static func advance(_ day: Day, interval: String, anchor: Int) -> Day {
        switch interval {
        case "weekly": day.adding(days: 7)
        case "quarterly": day.adding(months: 3, anchor: anchor)
        case "yearly": day.adding(months: 12, anchor: anchor)
        default: day.adding(months: 1, anchor: anchor)
        }
    }

    /// Creates every invoice that has fallen due on a schedule. After downtime it catches up one period at a
    /// time, each dated for its own period, and at most 36 in one run so a long gap cannot hold everything else up.
    ///
    /// A schedule that cannot bill is paused and written up in the audit log, and the run carries on: one bad
    /// schedule must never stop everyone else's invoices and reminders.
    func runSchedules() throws -> Int {
        let today = self.today
        var made = 0
        for row in try db.query("SELECT s.*, c.archived FROM schedules s JOIN customers c ON c.id = s.customer_id WHERE s.active = 1 AND s.next_day <= ?", [.of(today)]) {
            if row.bool("archived") { continue }
            let id = row.int("id")
            do {
                made += try step { try bill(id, anchor: Int(row.int("anchor")), today: today) }
            } catch let problem as RemitError {
                try db.run("UPDATE schedules SET active = 0 WHERE id = ?", [.int(id)])
                try audit("schedule.paused", id: id, label: row.text("name"), "Paused: its invoice could not be created (\(problem.message))",
                          before: "active", after: "paused")
            } catch is DecodingError {
                try db.run("UPDATE schedules SET active = 0 WHERE id = ?", [.int(id)])
                try audit("schedule.paused", id: id, label: row.text("name"), "Paused: its saved lines cannot be read", before: "active", after: "paused")
            }
        }
        return made
    }

    /// Bills one schedule up to today and moves it on. Returns how many invoices it created.
    private func bill(_ id: Int64, anchor: Int, today: Day) throws -> Int {
        let s = try schedule(id)
        var next = s.nextDay
        var rounds = 0
        var active = true
        while active, next <= today, rounds < 36 {
            let created = try createInvoice(
                InvoiceInput(customerId: s.customerId, issueDay: next, dueDay: next.adding(days: Int(s.termsDays)),
                             lines: s.lines, discount: s.discount, notes: s.notes, poNumber: s.poNumber),
                scheduleId: id)
            if s.autoSend {
                let hasEmail = !(try customer(s.customerId)).email.isEmpty
                try sendInvoice(created.invoice.id, deliver: hasEmail)
            }
            rounds += 1
            next = Ledger.advance(next, interval: s.interval, anchor: anchor)
            if let end = s.endDay, next > end { active = false }
        }
        try db.run("UPDATE schedules SET next_day = ?, active = ?, generated = generated + ? WHERE id = ?",
                   [.of(next), .of(active), .of(rounds), .int(id)])
        return rounds
    }

    // MARK: Reminder rules

    private func rule(from r: Row) -> ReminderRule {
        ReminderRule(id: r.int("id"), offsetDays: r.int("offset_days"), subject: r.text("subject"), body: r.text("body"), active: r.bool("active"))
    }

    /// "3 days before due", "on the due date", "7 days after due".
    static func when(_ offset: Int64) -> String {
        offset == 0 ? "on the due date" : "\(abs(offset)) day\(abs(offset) == 1 ? "" : "s") \(offset < 0 ? "before" : "after") due"
    }

    public func reminderRules() throws -> [ReminderRule] {
        try locked { try db.query("SELECT * FROM reminder_rules ORDER BY offset_days, id").map(rule) }
    }

    private func check(_ input: ReminderRuleInput, excluding id: Int64?) throws {
        guard input.offsetDays >= -60, input.offsetDays <= 365 else { throw RemitError.invalid("a reminder can be from 60 days before to 365 days after the due date") }
        guard !input.subject.trimmingCharacters(in: .whitespaces).isEmpty, input.subject.count <= 200, !input.subject.contains(where: \.isNewline) else {
            throw RemitError.invalid("a one-line subject is required (200 characters at most)")
        }
        guard !input.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, input.body.count <= 5000 else {
            throw RemitError.invalid("a message is required (5,000 characters at most)")
        }
        let unknown = Template.unknownFields(in: input.subject + "\n" + input.body)
        guard unknown.isEmpty else {
            throw RemitError.invalid(unknown == ["{{"] ? "a {{ is never closed with }}" : "unknown merge field\(unknown.count == 1 ? "" : "s"): " + unknown.map { "{{\($0)}}" }.joined(separator: ", "))
        }
        if try db.scalar("SELECT COUNT(*) FROM reminder_rules WHERE offset_days = ? AND id != ?", [.int(input.offsetDays), .int(id ?? 0)]) > 0 {
            throw RemitError.conflict("there is already a reminder for that day")
        }
    }

    /// A reminder as a customer would receive it, filled in from the invoice most in need of chasing,
    /// or from made-up figures when nothing is owed. Nothing is sent or stored.
    /// With `offsetDays` it reads as it will on the day a rule with that timing goes out.
    public func previewReminder(subject: String, body: String, offsetDays: Int64? = nil) throws -> ReminderPreview {
        try locked {
            let unknown = Template.unknownFields(in: subject + "\n" + body)
            guard unknown.isEmpty else {
                throw RemitError.invalid(unknown == ["{{"] ? "a {{ is never closed with }}" : "unknown merge field\(unknown.count == 1 ? "" : "s"): " + unknown.map { "{{\($0)}}" }.joined(separator: ", "))
            }
            let today = self.today
            if let row = try db.one(Ledger.invoiceSelect + " WHERE i.status = 'open' ORDER BY i.due_day, i.id LIMIT 1") {
                var inv = invoice(from: row, today: today)
                if let offsetDays { inv.daysOverdue = max(0, offsetDays) }
                let customer = try customer(inv.customerId)
                let values = fields(inv, customer)
                return ReminderPreview(subject: Template.render(subject, values), body: Template.render(body, values),
                                       recipient: customer.email, invoiceNumber: inv.number, sample: false)
            }
            let s = settings
            let offset = min(max(offsetDays ?? 7, -60), 365)
            let values = ["customer.name": "Sample Customer", "invoice.number": s.numberPrefix + "0001", "invoice.total": Money.display(125_000, currency: s.currency),
                          "amount_due": Money.display(125_000, currency: s.currency), "due_date": today.adding(days: -Int(offset)).long, "days_overdue": String(max(0, offset)),
                          "link": s.baseUrl + "/i/…", "business.name": s.businessName, "po_number": "PO-1234"]
            return ReminderPreview(subject: Template.render(subject, values), body: Template.render(body, values),
                                   recipient: "customer@example.com", invoiceNumber: nil, sample: true)
        }
    }

    @discardableResult
    public func createReminderRule(_ input: ReminderRuleInput) throws -> ReminderRule {
        try write {
            try check(input, excluding: nil)
            let id = try db.run("INSERT INTO reminder_rules(offset_days, subject, body, active) VALUES(?,?,?,?)",
                                [.int(input.offsetDays), .text(input.subject.trimmingCharacters(in: .whitespaces)), .text(input.body), .of(input.active ?? true)])
            let made = rule(from: try db.one("SELECT * FROM reminder_rules WHERE id = ?", [.int(id)])!)
            try audit("reminder.rule_added", id: id, label: Ledger.when(made.offsetDays), "Reminder rule added: \(made.subject)", after: made.active ? "on" : "off")
            return made
        }
    }

    @discardableResult
    public func updateReminderRule(_ id: Int64, _ input: ReminderRuleInput) throws -> ReminderRule {
        try write {
            guard let existing = try db.one("SELECT * FROM reminder_rules WHERE id = ?", [.int(id)]) else {
                throw RemitError.notFound("no reminder with id \(id)")
            }
            try check(input, excluding: id)
            try db.run("UPDATE reminder_rules SET offset_days=?, subject=?, body=?, active=? WHERE id=?",
                       [.int(input.offsetDays), .text(input.subject.trimmingCharacters(in: .whitespaces)), .text(input.body),
                        .of(input.active ?? existing.bool("active")), .int(id)])
            let old = rule(from: existing), new = rule(from: try db.one("SELECT * FROM reminder_rules WHERE id = ?", [.int(id)])!)
            let changes = [Ledger.change("timing", Ledger.when(old.offsetDays), Ledger.when(new.offsetDays)), Ledger.change("subject", old.subject, new.subject),
                           Ledger.change("message", old.body, new.body), Ledger.change("state", old.active ? "on" : "off", new.active ? "on" : "off")].compactMap { $0 }
            if !changes.isEmpty {
                try audit("reminder.rule_edited", id: id, label: Ledger.when(new.offsetDays), "Reminder rule changed: " + Ledger.list(changes.map(\.field)),
                          before: changes.map { "\($0.field): \($0.before)" }.joined(separator: "\n"),
                          after: changes.map { "\($0.field): \($0.after)" }.joined(separator: "\n"))
            }
            return new
        }
    }

    public func deleteReminderRule(_ id: Int64) throws {
        try write {
            let existing = try db.one("SELECT * FROM reminder_rules WHERE id = ?", [.int(id)]).map(rule)
            try db.run("DELETE FROM reminder_rules WHERE id = ?", [.int(id)])
            guard db.changes > 0, let existing else { throw RemitError.notFound("no reminder with id \(id)") }
            try db.run("DELETE FROM reminders_sent WHERE rule_id = ?", [.int(id)])
            try audit("reminder.rule_deleted", id: id, label: Ledger.when(existing.offsetDays), "Reminder rule deleted: \(existing.subject)")
        }
    }

    // MARK: Sending reminders

    /// Whether a rule may fire for an invoice on `today`, ignoring whether it already has.
    ///
    /// Two cases are held back on purpose. A "due soon" note is pointless once the invoice is overdue. And a rule
    /// whose day had already arrived when the invoice went out would land minutes after the invoice itself.
    private func eligible(_ rule: ReminderRule, due: Day, sentDay: Day, today: Day) -> Bool {
        let day = due.adding(days: Int(rule.offsetDays))
        if day > today { return false }
        if rule.offsetDays <= 0 && today > due { return false }
        if day <= sentDay { return false }
        return true
    }

    func upcomingReminder(for inv: Invoice) throws -> UpcomingReminder? {
        guard inv.status == "open", let sentAt = inv.sentAt, remindersPausedAt == nil else { return nil }
        let sentDay = Day.at(sentAt, zone: settings.timezone)
        let done = Set(try db.query("SELECT rule_id FROM reminders_sent WHERE invoice_id = ? AND outcome != 'retry'", [.int(inv.id)]).map { $0.int("rule_id") })
        let waiting = try reminderRules().filter { $0.active && !done.contains($0.id) }
        // The first day anything can go out. Whatever has come due by then, a pause included, goes as one message:
        // the latest. Otherwise it is the next rule whose day arrives.
        let start = max(today, inv.remindersPausedUntil ?? today)
        let backlog = waiting.last { eligible($0, due: inv.dueDay, sentDay: sentDay, today: start) }
        let next = waiting.first { inv.dueDay.adding(days: Int($0.offsetDays)) > max(start, sentDay) }
        guard let rule = backlog ?? next else { return nil }
        let day = backlog == nil ? inv.dueDay.adding(days: Int(rule.offsetDays)) : start
        var then = inv
        then.daysOverdue = Int64(max(0, day.n - inv.dueDay.n))          // as the message will say on that day, not today
        return UpcomingReminder(day: day, subject: Template.render(rule.subject, fields(then, try customer(inv.customerId))))
    }

    /// Sends the reminders that are due.
    ///
    /// When several rules have come due for one invoice (the server was off for a week), only the latest is sent
    /// and the earlier ones are marked skipped: a customer gets one message, not a burst. A delivery failure is
    /// retried up to three times, an hour or more apart, and then recorded as failed.
    ///
    /// Nothing goes out before the hour chosen in the settings, unless a person asked for this run.
    func runReminders(byHand: Bool) throws -> TickResult {
        var result = TickResult()
        guard byHand || hourOfDay() >= settings.remindFromHour else { return result }
        guard remindersPausedAt == nil else { return result }        // every reminder is on hold from the admin page
        let allRules = try reminderRules()
        let rules = allRules.filter(\.active)
        guard !rules.isEmpty else { return result }
        let today = self.today
        let zone = settings.timezone
        for row in try db.query(Ledger.invoiceSelect + " WHERE i.status = 'open' AND i.sent_at IS NOT NULL") {
            let inv = invoice(from: row, today: today)
            if inv.remindersPausedUntil != nil { continue }
            let sentDay = Day.at(inv.sentAt ?? now, zone: zone)
            var state: [Int64: (outcome: String, at: Int64, attempts: Int64)] = [:]
            for r in try db.query("SELECT * FROM reminders_sent WHERE invoice_id = ?", [.int(inv.id)]) {
                state[r.int("rule_id")] = (r.text("outcome"), r.int("at"), r.int("attempts"))
            }
            let due = rules.filter { rule in
                guard eligible(rule, due: inv.dueDay, sentDay: sentDay, today: today) else { return false }
                guard let s = state[rule.id] else { return true }
                return s.outcome == "retry"
            }
            guard let latest = due.last else { continue }
            // A rule added or switched on late must not follow a firmer message with a gentler one: once the 21-day
            // notice has gone out, a new 5-day rule has nothing left to say about this invoice.
            let furthest = allRules.filter { ["sent", "failed"].contains(state[$0.id]?.outcome) }.map(\.offsetDays).max()
            let overtaken = furthest.map { latest.offsetDays < $0 } ?? false
            for rule in overtaken ? due[...] : due.dropLast() {
                try db.run("INSERT INTO reminders_sent(invoice_id, rule_id, at, outcome) VALUES(?,?,?,'skipped') ON CONFLICT(invoice_id, rule_id) DO UPDATE SET outcome = 'skipped'",
                           [.int(inv.id), .int(rule.id), .int(now)])
                result.remindersSkipped += 1
            }
            if overtaken { continue }
            let previous = state[latest.id]
            if let p = previous, now < p.at + 3600 * p.attempts { continue }
            let customer = try customer(inv.customerId)
            let values = fields(inv, customer)
            let ok = try mail(to: customer.email, subject: Template.render(latest.subject, values),
                              body: Template.render(latest.body, values), kind: "reminder", invoiceId: inv.id)
            let attempts = (previous?.attempts ?? 0) + 1
            // No address is not worth retrying; a delivery error is, a few times.
            let outcome = ok ? "sent" : (customer.email.isEmpty || attempts >= 3) ? "failed" : "retry"
            try db.run("""
                INSERT INTO reminders_sent(invoice_id, rule_id, at, outcome, attempts) VALUES(?,?,?,?,?)
                ON CONFLICT(invoice_id, rule_id) DO UPDATE SET at = excluded.at, outcome = excluded.outcome, attempts = excluded.attempts
                """, [.int(inv.id), .int(latest.id), .int(now), .text(outcome), .int(attempts)])
            if ok {
                result.remindersSent += 1
                try log(inv.id, "reminder", "Reminder sent: \(Template.render(latest.subject, values))")
                try audit("reminder.sent", id: inv.id, label: inv.number ?? "", "Sent to \(customer.email), \(Ledger.when(latest.offsetDays)): \(Template.render(latest.subject, values))")
            } else {
                result.remindersFailed += 1
                if outcome == "failed" {
                    try log(inv.id, "reminder_failed", customer.email.isEmpty ? "Reminder not sent: no email address" : "Reminder could not be delivered")
                    try audit("reminder.failed", id: inv.id, label: inv.number ?? "",
                              customer.email.isEmpty ? "Not sent: \(customer.name) has no email address" : "Could not be delivered to \(customer.email) after \(attempts) attempts")
                }
            }
        }
        return result
    }

    /// 0 to 23 on the clock where the business is.
    private func hourOfDay() -> Int64 {
        let offset = (TimeZone(identifier: settings.timezone) ?? TimeZone(identifier: "UTC")!).secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(now)))
        return (now + Int64(offset) - Int64(today.n) * 86_400) / 3600
    }

    /// One pass of everything that happens on its own: recurring invoices, then reminders.
    @discardableResult
    public func tick(byHand: Bool = false) throws -> TickResult {
        let result = try acting(as: "automation") {
            try write {
                let made = try runSchedules()
                var result = try runReminders(byHand: byHand)
                result.invoicesGenerated = made
                return result
            }
        }
        locked { lastTick = now }
        return result
    }

    /// What a load balancer or uptime check needs to know: can the books be read, and is the automation still running?
    public func health(staleAfter seconds: Int64 = 300) -> Health {
        locked {
            guard (try? db.scalar("SELECT COUNT(*) FROM settings")) != nil else { return Health(ok: false, problem: "the database cannot be read") }
            if let last = lastTick, now - last > seconds {
                return Health(ok: false, problem: "recurring invoices and reminders last ran \((now - last) / 60) minutes ago")
            }
            return Health(ok: true, problem: nil)
        }
    }
}
