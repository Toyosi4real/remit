import Foundation
import Testing
@testable import RemitCore

@Suite struct CSVTests {
    @Test func parsesQuotedFieldsAndEveryLineEnding() {
        #expect(CSV.parse("a,b\r\n1,2\r\n") == [["a", "b"], ["1", "2"]])
        #expect(CSV.parse("a,b\r1,2") == [["a", "b"], ["1", "2"]])
        #expect(CSV.parse("\u{FEFF}a,b\n\"x, y\",\"say \"\"hi\"\"\"\n") == [["a", "b"], ["x, y", "say \"hi\""]])
        #expect(CSV.parse("a,b\n\"two\nlines\",2\n\n") == [["a", "b"], ["two\nlines", "2"]])
        #expect(CSV.parse("a;b;c\n1;2,5;3\n") == [["a", "b", "c"], ["1", "2,5", "3"]])
        #expect(CSV.parse("a\tb\n1\t2\n") == [["a", "b"], ["1", "2"]])
        #expect(CSV.parse("a,b\n,\n") == [["a", "b"], ["", ""]])
        #expect(CSV.parse("").isEmpty)
    }

    @Test func exportsAreSafeToOpenInASpreadsheet() {
        #expect(CSV.field("plain") == "plain")
        #expect(CSV.field("a,b") == "\"a,b\"")
        #expect(CSV.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSV.field("=HYPERLINK(\"http://evil\")") == "\"'=HYPERLINK(\"\"http://evil\"\")\"")
        #expect(CSV.field("@cmd") == "'@cmd")
    }
}

@Suite struct MatcherTests {
    private func inv(_ id: Int64, _ number: String, _ customer: Int64, _ name: String, _ balance: Int64, due: String = "2026-03-01") -> OpenInvoice {
        OpenInvoice(id: id, number: number, customerId: customer, customerName: name, balance: balance, dueDay: day(due))
    }

    @Test func aQuotedNumberWithTheExactAmountIsCertain() {
        let s = Matcher.suggest(amount: 10_000, description: "FASTER PAYMENT ACME INV-0042", open: [inv(1, "INV-0042", 1, "Acme Ltd", 10_000), inv(2, "INV-0043", 1, "Acme Ltd", 10_000)])!
        #expect(s.score == 99 && s.auto && s.allocations.map(\.invoiceId) == [1] && s.leftover == 0)
    }

    @Test func recognisesTheWaysPeopleWriteAReference() {
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "payment inv 0042 thanks") == 2)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "REF:INV0042") == 2)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "inv42") == 2)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "invoice 0042") == 1)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "invoice 42") == 0)      // two digits alone are too common
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "INV-00421") == 0)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "PO-0042") == 0)
        #expect(Matcher.referenceStrength(number: "INV-0042", description: "ref 10042") == 0)
        #expect(Matcher.referenceStrength(number: "2026-017", description: "paying 2026-017") == 2)
        #expect(Matcher.referenceStrength(number: "2026-017", description: "paying 12026-017") == 0)
    }

    @Test func aQuotedNumberThatTheAmountContradictsIsLeftToAPerson() {
        // The text names INV-0043 and the money fits INV-0044. Either the number or the amount is a slip, and only a person can say which.
        let open = [inv(1, "INV-0043", 1, "Acme Ltd", 2_500), inv(2, "INV-0044", 1, "Acme Ltd", 700)]
        let s = Matcher.suggest(amount: 700, description: "ACME INV-0043", open: open)!
        #expect(!s.auto)
        #expect(s.reasons.contains("quotes INV-0043, which this would not pay"))
        // Paying the quoted invoice along with the rest of what they owe contradicts nothing.
        let all = Matcher.suggest(amount: 3_200, description: "ACME INV-0043", open: open)!
        #expect(all.score == 93 && all.auto && all.allocations.map(\.invoiceId) == [1, 2])
        // Paying the quoted invoice alone is still certain, and so is a deposit that quotes nothing.
        #expect(Matcher.suggest(amount: 2_500, description: "ACME INV-0043", open: open)!.auto)
        let plain = Matcher.suggest(amount: 700, description: "ACME LTD", open: open)!
        #expect(plain.auto && plain.allocations.map(\.invoiceId) == [2] && !plain.reasons.contains { $0.hasPrefix("quotes") })
    }

    @Test func aSharedTradeWordDoesNotNameTheCustomer() {
        let open = [inv(1, "INV-0050", 1, "Brightwater Dental Group", 48_000)]
        // DENTAL is what they do, not who they are: another dentist paying the same amount is not this customer.
        let other = Matcher.suggest(amount: 48_000, description: "SMILE DENTAL CARE", open: open)!
        #expect(other.score == 70 && !other.auto && !other.reasons.contains { $0.hasPrefix("payer name") })
        #expect(Matcher.nameScore(name: "Brightwater Dental Group", description: "SMILE DENTAL CARE") == 0)
        #expect(Matcher.nameScore(name: "Smile Dental Care", description: "BRIGHT DENTAL CARE LTD") == 0)
        // The word that opens the name still recognises them, alone or run together with the rest.
        let own = Matcher.suggest(amount: 48_000, description: "BACS BRIGHTWATER D", open: open)!
        #expect(own.score == 92 && own.auto)
        #expect(Matcher.nameScore(name: "Brightwater Dental Group", description: "FPI BRIGHTWATERDENTAL 0031") == 1)
        #expect(Matcher.nameScore(name: "The Acme Company Ltd", description: "acme") == 1)
    }

    @Test func aQuotedNumberWithLessMoneyIsAPartPayment() {
        let s = Matcher.suggest(amount: 4_000, description: "ACME INV-0042", open: [inv(1, "INV-0042", 1, "Acme Ltd", 10_000)])!
        #expect(s.score == 80 && !s.auto && s.allocations[0].amount == 4_000)
    }

    @Test func aQuotedNumberWithMoreMoneyLeavesTheRestUnplaced() {
        let s = Matcher.suggest(amount: 12_000, description: "ACME INV-0042", open: [inv(1, "INV-0042", 1, "Acme Ltd", 10_000)])!
        #expect(s.score == 60 && !s.auto && s.allocations[0].amount == 10_000 && s.leftover == 2_000)
    }

    @Test func severalQuotedNumbersInOnePayment() {
        let open = [inv(1, "INV-0042", 1, "Acme Ltd", 10_000), inv(2, "INV-0043", 1, "Acme Ltd", 2_500), inv(3, "INV-0044", 1, "Acme Ltd", 700)]
        let s = Matcher.suggest(amount: 12_500, description: "ACME INV-0042 INV-0043", open: open)!
        #expect(s.score == 99 && s.auto && s.allocations.map(\.amount) == [10_000, 2_500])
    }

    @Test func aRecognisedPayerWithAnExactAmount() {
        let open = [inv(1, "INV-0001", 1, "Brightwater Dental Group", 22_000), inv(2, "INV-0002", 2, "Okafor Logistics", 5_000)]
        let s = Matcher.suggest(amount: 22_000, description: "BACS BRIGHTWATER DENTAL", open: open)!
        #expect(s.score == 92 && s.auto && s.allocations[0].invoiceId == 1)
        #expect(Matcher.nameScore(name: "Brightwater Dental Group", description: "BACS BRIGHTWATER DENTAL") == 1)
        #expect(Matcher.nameScore(name: "Calder & Rowe Architects", description: "CALDERROWE ARCH") < 0.5)
        #expect(Matcher.nameScore(name: "The Payment Company Ltd", description: "PAYMENT FROM THE COMPANY") == 0)
    }

    @Test func twoInvoicesForTheSameAmountNeedAPerson() {
        let open = [inv(1, "INV-0001", 1, "Lumen Robotics", 11_100, due: "2026-02-01"), inv(2, "INV-0002", 1, "Lumen Robotics", 11_100, due: "2026-03-01")]
        let s = Matcher.suggest(amount: 11_100, description: "BACS LUMEN ROBOTICS LTD", open: open)!
        #expect(s.score == 75 && !s.auto && s.allocations[0].invoiceId == 1)
    }

    @Test func oneDepositPayingEverythingACustomerOwes() {
        let open = [inv(1, "INV-0001", 1, "Tideway Print Works", 3_000), inv(2, "INV-0002", 1, "Tideway Print Works", 4_500), inv(3, "INV-0003", 2, "Other Co", 7_500)]
        let s = Matcher.suggest(amount: 7_500, description: "TIDEWAY PRINT WORKS", open: open)!
        #expect(s.score == 93 && s.auto && s.allocations.map(\.invoiceId) == [1, 2])
    }

    @Test func oneDepositPayingSomeOfWhatACustomerOwes() {
        let open = [inv(1, "INV-0001", 1, "Tideway Print Works", 3_000, due: "2026-01-01"), inv(2, "INV-0002", 1, "Tideway Print Works", 4_500, due: "2026-02-01"),
                    inv(3, "INV-0003", 1, "Tideway Print Works", 9_999, due: "2026-03-01")]
        let s = Matcher.suggest(amount: 7_500, description: "TIDEWAY PRINT WORKS", open: open)!
        #expect(s.score == 88 && !s.auto && s.allocations.map(\.invoiceId) == [1, 2])
        // 3,000 + 4,500 and 7,500 alone are both possible once a fourth invoice exists: then nothing is certain.
        let more = open + [inv(4, "INV-0004", 1, "Tideway Print Works", 7_500, due: "2026-03-05")]
        #expect(Matcher.suggest(amount: 7_500, description: "TIDEWAY PRINT WORKS", open: more)!.auto == false)
    }

    @Test func anAmountAloneIsOnlyAHint() {
        let s = Matcher.suggest(amount: 5_000, description: "FASTER PAYMENT J SMITH", open: [inv(1, "INV-0001", 1, "Okafor Logistics", 5_000)])!
        #expect(s.score == 70 && !s.auto)
        let two = Matcher.suggest(amount: 5_000, description: "J SMITH", open: [inv(1, "INV-0001", 1, "Okafor Logistics", 5_000), inv(2, "INV-0002", 2, "Halden Marine", 5_000)])!
        #expect(two.score == 45 && !two.auto)
    }

    @Test func nothingToSuggestForAStranger() {
        #expect(Matcher.suggest(amount: 2_350, description: "INTEREST PAID", open: [inv(1, "INV-0001", 1, "Okafor Logistics", 5_000)]) == nil)
        #expect(Matcher.suggest(amount: 100, description: "anything", open: []) == nil)
    }

    @Test func findsSubsetsWithoutTryingEveryCombination() {
        let many = (1...16).map { inv(Int64($0), "INV-\($0)", 1, "Big Co", Int64($0) * 1_000) }
        #expect(Matcher.subsets(of: many, summingTo: 3_000, limit: 3).map { $0.map(\.id) } == [[1, 2]])
        #expect(Matcher.subsets(of: many, summingTo: 500, limit: 3).isEmpty)
        #expect(Matcher.subsets(of: many, summingTo: 136_000, limit: 3).count == 1)
        #expect(Matcher.subsets(of: many, summingTo: 30_000, limit: 3).count == 3)
    }
}

@Suite struct BankTests {
    @Test func aStatementDoesNotPayTheWrongInvoiceByItself() throws {
        let w = try World("2026-03-20")
        let acme = try w.customer("Acme Ltd"), dentist = try w.customer("Brightwater Dental Group")
        let big = try w.issued(acme, 2_500), small = try w.issued(acme, 700), theirs = try w.issued(dentist, 48_000)
        let r = try w.ledger.importStatement(name: "march.csv", csv: """
            Date,Description,Amount
            2026-03-20,ACME \(big.number!),7.00
            2026-03-20,SMILE DENTAL CARE,480.00
            """)
        // Both arrive on the day the invoices were issued, so the rule about money that came before an invoice is not what holds them.
        // One line names an invoice its amount does not fit, the other comes from a different dentist. Both wait for a person.
        #expect(r.added == 2 && r.autoMatched == 0)
        for id in [big.id, small.id, theirs.id] { #expect(try w.ledger.invoice(id).payments.isEmpty) }
    }

    @Test func importsDepositsAndMatchesTheCertainOnes() throws {
        let w = try World("2026-03-20")
        let acme = try w.customer("Acme Ltd")
        let a = try w.issued(acme, 10_000), b = try w.issued(acme, 2_500)
        let r = try w.ledger.importStatement(name: "march.csv", csv: """
            Date,Description,Paid in,Paid out
            2026-03-12,FASTER PAYMENT ACME \(a.number!),100.00,
            2026-03-13,CARD PAYMENT COFFEE,,4.50
            2026-03-14,MYSTERY DEPOSIT,25.00,
            """)
        #expect(r == ImportResult(added: 2, duplicates: 0, skippedDebits: 1, autoMatched: 1, errors: []))
        let paid = try w.ledger.invoice(a.id)
        #expect(paid.invoice.state == "paid" && paid.invoice.paidDay == day("2026-03-12") && paid.payments[0].bankLineId != nil)
        #expect(try w.reload(b).state == "sent")
        let review = try w.ledger.bankLines(state: "review")
        #expect(review.count == 1 && review[0].description == "MYSTERY DEPOSIT" && review[0].suggestion?.score == 70)
        #expect(try w.ledger.bankLines(state: "matched").count == 1)
    }

    @Test func importingTheSameFileTwiceAddsNothing() throws {
        let w = try World("2026-03-20")
        let csv = "date,description,amount\n2026-03-12,RENT,50.00\n2026-03-12,RENT,50.00\n2026-03-13,OTHER,1.00\n"
        #expect(try w.ledger.importStatement(name: "a", csv: csv).added == 3)       // identical lines in one file are both real
        let again = try w.ledger.importStatement(name: "a", csv: csv)
        #expect(again.added == 0 && again.duplicates == 3)
        let overlap = try w.ledger.importStatement(name: "b", csv: csv + "2026-03-14,NEW,2.00\n")
        #expect(overlap.added == 1 && overlap.duplicates == 3)
    }

    @Test func readsTheColumnLayoutsBanksUse() throws {
        let w = try World("2026-03-20")
        #expect(try w.ledger.importStatement(name: "a", csv: "Transaction Date;Details;Reference;Amount;Currency\n12/03/2026;ACME;X1;1,250.00;EUR\n13/03/2026;FEE;;-2.00;EUR\n31/03/2026;ACME;X2;5.00;EUR\n").added == 2)
        let line = try w.ledger.bankLines().last!
        #expect(line.currency == "EUR" && line.amount == 125_000 && line.description == "ACME X1" && line.day == day("2026-03-12"))
        #expect(try w.ledger.importStatement(name: "b", csv: "Posted,Memo,Credit,Debit\n03/25/2026,US STYLE,10.00,\n").added == 1)
        #expect(try w.ledger.bankLines().first { $0.description == "US STYLE" }?.day == day("2026-03-25"))
    }

    @Test func aValueDateColumnIsNotAnAmount() throws {
        let w = try World("2026-03-20")
        let r = try w.ledger.importStatement(name: "s.csv", csv: "Date,Value Date,Details,Debit,Credit\n2026-03-12,2026-03-13,ACME,,80.00\n2026-03-14,2026-03-14,RENT,500.00,\n")
        #expect(r.added == 1 && r.skippedDebits == 1 && r.errors.isEmpty)
        #expect(failure { try w.ledger.importStatement(name: "s.csv", csv: "Date,Value Date,Details\n2026-03-12,2026-03-13,ACME\n") }?.message.hasPrefix("no amount column") == true)
    }

    @Test func readsDatesWithAMonthsNameOrTheYearFirst() throws {
        for text in ["14 Mar 2026", "14-MAR-26", "14 March 2026", "Mar 14, 2026", "2026/03/14", "2026.3.14", "14/03/2026 09:30", "2026-03-14T09:30:00Z"] {
            #expect(Ledger.parseDate(text, order: "dmy") == day("2026-03-14"), "\(text)")
        }
        #expect(Ledger.parseDate("1 Sept 2026", order: "dmy") == day("2026-09-01"))
        for text in ["31 Feb 2026", "14 Mars 2026", "14 Ma 2026", "Mar 2026", "14 Mar", "2026/13/01", "Mar Mar 2026", ""] {
            #expect(Ledger.parseDate(text, order: "dmy") == nil, "\(text)")
        }
        // 3 April could be 4 March in figures, but not by name: nothing to ask about.
        let w = try World("2026-04-20")
        let r = try w.ledger.importStatement(name: "s.csv", csv: "date,description,amount\n03 Apr 2026,ACME,80.00\n2026/04/05,ACME,90.00\n")
        #expect(r.added == 2)
        #expect(try w.ledger.bankLines().map(\.day) == [day("2026-04-05"), day("2026-04-03")])
    }

    @Test func readsTheSignsBanksWrite() throws {
        let read = { (s: String) in try? Money.parse(Ledger.plainAmount(s), currency: "USD") }
        #expect(read("50.00 DR") == -5_000 && read("50.00dr") == -5_000 && read("1,250.00-") == -125_000 && read("\u{2212}50.00") == -5_000)
        #expect(read("50.00 CR") == 5_000 && read("$1 250.00") == 125_000 && read("(50.00)") == -5_000 && read("-50.00 DR") == -5_000)
        #expect(read("-") == nil && read("CR") == nil && read("5-0") == nil)
        let w = try World("2026-03-20")
        let r = try w.ledger.importStatement(name: "s.csv", csv: "date,description,amount\n2026-03-12,ACME,80.00 CR\n2026-03-13,RENT,500.00 DR\n2026-03-14,FEE,4.00-\n")
        #expect(r.added == 1 && r.skippedDebits == 2 && r.errors.isEmpty)
    }

    @Test func readsAFileWithDecimalCommas() throws {
        let w = try World("2026-03-20")
        let r = try w.ledger.importStatement(name: "s.csv", csv: "date;description;amount\n2026-03-12;ACME;1.234,56\n2026-03-13;BETA;2.000\n2026-03-14;RENT;-500,00\n", currency: "EUR", autoMatch: false)
        #expect(r.added == 2 && r.skippedDebits == 1 && r.errors.isEmpty)
        #expect(try w.ledger.bankLines().map(\.amount) == [200_000, 123_456])          // 2.000 is two thousand in this file
        #expect(!Ledger.usesDecimalComma(["1,234", "2,000"]) && !Ledger.usesDecimalComma(["1,234.50"]) && !Ledger.usesDecimalComma([]))
        // Both kinds in one file: the odd one out is reported, not guessed at.
        let mixed = try w.ledger.importStatement(name: "m.csv", csv: "date,description,amount\n2026-03-15,ACME,\"12,50\"\n2026-03-15,ACME,13.50\n", autoMatch: false)
        #expect(mixed.added == 1 && mixed.errors.count == 1)
    }

    @Test func skipsTheAccountDetailsAboveTheTable() throws {
        let w = try World("2026-03-20")
        let csv = "Account name:,Harbour & Pine, business\r\nStatement date:,20 Mar 2026\r\n\r\nDate;Description;Amount\r\n2026-03-12;ACME;80.00\r\nTotal;;80.00\r\n"
        let r = try w.ledger.importStatement(name: "s.csv", csv: csv, autoMatch: false)
        #expect(r.added == 1 && r.errors == ["row 6: “Total” is not a date"])            // numbered as in the file
        #expect(failure { try w.ledger.importStatement(name: "s.csv", csv: "hello\nworld\n") }?.message.hasPrefix("no date column") == true)
    }

    @Test func anOldDepositIsNotLostBehindNewerOnes() throws {
        let w = try World("2026-03-20")
        let owed = try w.issued(try w.customer(), 7_700)
        var csv = "date,description,amount\n2026-01-02,FORGOTTEN PAYER,77.00\n"
        for i in 0..<2_100 { csv += "2026-03-10,OTHER \(i),1.00\n" }
        try w.ledger.importStatement(name: "s.csv", csv: csv, autoMatch: false)
        #expect(try w.ledger.bankLines(state: "review").count == 2_101 && (try w.ledger.summary()).bankToReview == 2_101)
        let old = try #require(try w.ledger.bankLines().first { $0.description == "FORGOTTEN PAYER" })
        try w.ledger.applyBankLine(old.id, [.init(invoiceId: owed.id, amount: 7_700)])
        #expect(try w.ledger.bankLines(state: "review").count == 2_100 && (try w.ledger.summary()).bankToReview == 2_100)
    }

    @Test func refusesToGuessAmbiguousDates() throws {
        let w = try World("2026-03-20")
        let csv = "date,description,amount\n03/04/2026,A,1.00\n05/06/2026,B,2.00\n"
        #expect(failure { _ = try w.ledger.importStatement(name: "a", csv: csv) }?.message.contains("day-first or month-first") == true)
        #expect(try w.ledger.bankLines().isEmpty)
        _ = try w.ledger.importStatement(name: "a", csv: csv, dateOrder: "mdy")
        #expect(try w.ledger.bankLines().map(\.day).sorted() == [day("2026-03-04"), day("2026-05-06")])
    }

    @Test func reportsBadRowsAndKeepsTheGoodOnes() throws {
        let w = try World("2026-03-20")
        let r = try w.ledger.importStatement(name: "a", csv: "date,description,amount\nnot a date,X,1.00\n2026-03-01,Y,abc\n2026-03-02,Z,3.00\n2026-03-03,Q,1.005\n")
        #expect(r.added == 1 && r.errors.count == 3)
        #expect(r.errors[0] == "row 2: “not a date” is not a date")
        #expect(r.errors[2].contains("more decimal places"))
        #expect(failure { _ = try w.ledger.importStatement(name: "a", csv: "foo,bar\n1,2\n") }?.message.contains("no date column") == true)
        #expect(failure { _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n") } != nil)
        #expect(failure { _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\nbad,X,1\n") }?.message.contains("no row could be read") == true)
    }

    @Test func absurdAllocationsAreRefusedNotAddedUp() throws {
        let w = try World("2026-03-20")
        let c = try w.customer()
        let a = try w.issued(c, 5_000), b = try w.issued(c, 6_000)
        try w.ledger.importStatement(name: "s.csv", csv: "date,description,amount\n2026-03-12,UNKNOWN,70.00\n", autoMatch: false)
        let line = try w.ledger.bankLines()[0]
        for amount in [Int64.max, 0, -5] {
            let refusal = failure { try w.ledger.applyBankLine(line.id, [.init(invoiceId: a.id, amount: amount), .init(invoiceId: b.id, amount: amount)]) }
            #expect(refusal?.kind == .invalid)
        }
        #expect(try w.ledger.bankLine(line.id).allocated == 0)
    }

    @Test func allocationsAreAllOrNothing() throws {
        let w = try World("2026-03-20")
        let c = try w.customer()
        let a = try w.issued(c, 6_000), b = try w.issued(c, 3_000)
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,SOMEONE,80.00\n")
        let line = try w.ledger.bankLines()[0]
        // The second allocation is more than invoice b owes, so the first must not be kept either.
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: a.id, amount: 4_000), .init(invoiceId: b.id, amount: 3_001)]) } != nil)
        #expect(try w.reload(a).paid == 0)
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: a.id, amount: 6_000), .init(invoiceId: b.id, amount: 3_000)]) }?.message.contains("more than the $80.00 left") == true)
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: a.id, amount: 1), .init(invoiceId: a.id, amount: 1)]) } != nil)
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, []) } != nil)
        let partly = try w.ledger.applyBankLine(line.id, [.init(invoiceId: a.id, amount: 5_000)])
        #expect(partly.state == "partial" && partly.remaining == 3_000)
        let full = try w.ledger.applyBankLine(line.id, [.init(invoiceId: b.id, amount: 3_000)])
        #expect(full.state == "matched" && full.payments.count == 2)
        #expect(try w.reload(b).state == "paid" && (try w.reload(a)).balance == 1_000)
    }

    @Test func aDepositInAnotherCurrencyCannotPayAnInvoice() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(currency: "USD"), 5_000)
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,ACME \(inv.number!),50.00\n", currency: "EUR")
        let line = try w.ledger.bankLines()[0]
        #expect(line.state == "unmatched" && line.suggestion == nil)
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: inv.id, amount: 5_000)]) }?.message.contains("is in USD but the deposit is in EUR") == true)
    }

    @Test func twoDepositsCannotBothPayTheSameInvoice() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(), 5_000)
        let r = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,ACME \(inv.number!),50.00\n2026-03-13,ACME \(inv.number!),50.00\n")
        #expect(r.added == 2 && r.autoMatched == 1)
        #expect(try w.reload(inv).paid == 5_000)
        #expect(try w.ledger.bankLines(state: "review").count == 1)
    }

    @Test func removingAPaymentPutsTheDepositBackForReview() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(), 5_000)
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,ACME \(inv.number!),50.00\n")
        let line = try w.ledger.bankLines()[0]
        #expect(line.state == "matched")
        #expect(failure { _ = try w.ledger.setBankLineIgnored(line.id, true) }?.kind == .conflict)
        try w.ledger.deletePayment(line.payments[0].id)
        #expect(try w.ledger.bankLine(line.id).state == "unmatched")
        #expect(try w.ledger.setBankLineIgnored(line.id, true).state == "ignored")
        #expect(try w.ledger.autoMatch() == 0)
        #expect(failure { _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: inv.id, amount: 5_000)]) }?.kind == .conflict)
        #expect(try w.ledger.setBankLineIgnored(line.id, false).suggestion?.auto == true)
        #expect(try w.ledger.autoMatch() == 1)
    }

    @Test func aDepositFromBeforeAnInvoiceExistedIsNotAssumedToPayIt() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer("Juniper Coffee"), 62_000, issue: "2026-03-05")
        // February's retainer, in a statement that reaches back past the invoice for March.
        let r = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-02-09,BACS JUNIPER COFFEE,620.00\n2026-03-09,BACS JUNIPER COFFEE,620.00\n")
        #expect(r.added == 2 && r.autoMatched == 1)
        #expect(try w.reload(inv).paidDay == day("2026-03-09"))
        try w.issued(try w.ledger.customer(inv.customerId), 62_000, issue: "2026-03-20")
        let early = try w.ledger.bankLines(state: "review")[0]
        #expect(early.day == day("2026-02-09") && early.suggestion?.auto == false)
        #expect(early.suggestion?.reasons.last?.hasPrefix("arrived before INV-") == true)
    }

    @Test func aPaymentEnteredByHandIsNotCountedAgainFromTheStatement() throws {
        let w = try World("2026-03-20")
        let c = try w.customer("Juniper Coffee")
        let first = try w.issued(c, 62_000, issue: "2026-02-01"), second = try w.issued(c, 62_000, issue: "2026-03-01")
        try w.ledger.recordPayment(first.id, .init(amount: 62_000, day: day("2026-03-10")))
        // The same money, now on the statement. It must not pay the second invoice.
        #expect(try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-11,BACS JUNIPER COFFEE,620.00\n").autoMatched == 0)
        #expect(try w.reload(second).paid == 0)
        let line = try w.ledger.bankLines()[0]
        #expect(line.alreadyEntered?.invoiceId == first.id && line.suggestion?.auto == false)
        #expect(failure { _ = try w.ledger.linkBankLine(line.id, toPayment: 999) }?.kind == .notFound)
        let paymentId = line.alreadyEntered!.id
        #expect(try w.ledger.linkBankLine(line.id, toPayment: paymentId).state == "matched")
        #expect(try w.ledger.invoice(first.id).payments.count == 1)
        #expect(failure { _ = try w.ledger.linkBankLine(line.id, toPayment: paymentId) }?.kind == .conflict)
        // A deposit quoting the second invoice's number is beyond doubt.
        #expect(try w.ledger.importStatement(name: "b", csv: "date,description,amount\n2026-03-12,BACS JUNIPER COFFEE \(second.number!),620.00\n").autoMatched == 1)
        #expect(try w.reload(second).state == "paid")
    }

    @Test func whatACustomerOverpaidCanBeSetAside() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(), 5_000, issue: "2026-03-01")
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,ACME \(inv.number!),52.00\n")
        let id = try w.ledger.bankLines()[0].id
        let partial = try w.ledger.applyBankLine(id, [.init(invoiceId: inv.id, amount: 5_000)])
        #expect(partial.state == "partial" && partial.remaining == 200)
        #expect(try w.ledger.setBankLineIgnored(id, true).state == "ignored")
        #expect(try w.ledger.bankLines(state: "review").isEmpty && w.ledger.summary().bankToReview == 0)
        #expect(try w.reload(inv).state == "paid")
        // With its payment gone the whole deposit needs a decision again.
        try w.ledger.deletePayment(partial.payments[0].id)
        #expect(try w.ledger.bankLines(state: "review").map(\.remaining) == [5_200])
    }

    @Test func aWrongImportCanBeTakenBack() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(), 5_000, issue: "2026-03-01")
        let csv = "date,description,amount\n03/04/2026,SOMEONE ELSE,12.00\n03/05/2026,ACME \(inv.number!),50.00\n"
        _ = try w.ledger.importStatement(name: "march.csv", csv: csv, dateOrder: "mdy")
        let made = try w.ledger.statements()
        #expect(made.map(\.name) == ["march.csv"] && made[0].deposits == 2 && made[0].placed == 1)
        #expect(failure { try w.ledger.removeStatement(made[0].id) }?.kind == .conflict)
        let paying = try w.ledger.bankLines(state: "matched")[0]
        try w.ledger.deletePayment(paying.payments[0].id)
        let api = API(ledger: w.ledger)
        #expect(api.handle(HTTPRequest(method: "DELETE", path: "/api/bank/statements/\(made[0].id)"))?.status == 200)
        #expect(try w.ledger.bankLines().isEmpty && w.ledger.statements().isEmpty)
        #expect(failure { try w.ledger.removeStatement(made[0].id) }?.kind == .notFound)
        #expect(try w.ledger.importStatement(name: "march.csv", csv: csv, dateOrder: "dmy").added == 2)
    }

    @Test func aBackdatedDepositIsDatedWhenTheMoneyArrived() throws {
        let w = try World("2026-03-20")
        let inv = try w.issued(try w.customer(), 5_000, issue: "2026-03-01", due: "2026-03-10")
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-08,ACME \(inv.number!),50.00\n")
        #expect(try w.reload(inv).paidDay == day("2026-03-08"))
        #expect(try w.ledger.customers()[0].averageDaysLate == -2)
    }
}

@Suite struct LearnedPayerTests {
    @Test func aPayerKeyIgnoresReferencesAndBankJargon() {
        #expect(Matcher.payerKey("FASTER PAYMENT M HARGREAVES CONSULTING 2026-03-12 REF 88123") == "HARGREAVES CONSULTING")
        #expect(Matcher.payerKey("BACS M HARGREAVES CONSULTING INV-0042") == "HARGREAVES CONSULTING")
        #expect(Matcher.payerKey("hargreaves consulting ltd") == "HARGREAVES CONSULTING")
        #expect(Matcher.payerKey("FPI 123456 J S") == "")                      // initials identify nobody
        #expect(Matcher.payerKey("TRANSFER 20260312") == "")
    }

    @Test func aManualMatchTeachesTheNextImport() throws {
        let w = try World("2026-03-20")
        let acme = try w.customer("Acme Ltd")
        let first = try w.issued(acme, 5_000, issue: "2026-03-01"), second = try w.issued(acme, 7_300, issue: "2026-03-01")
        try w.issued(try w.customer("Other Co"), 7_300, issue: "2026-03-01")                         // same amount: the payer has to decide it
        // The parent company pays Acme's bills under its own name.
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,FASTER PAYMENT NORTHWIND HOLDINGS REF 771,50.00\n")
        let line = try w.ledger.bankLines()[0]
        #expect(line.suggestion?.score == 70 && line.suggestion?.auto == false)
        _ = try w.ledger.applyBankLine(line.id, [.init(invoiceId: first.id, amount: 5_000)])
        #expect(try w.ledger.learnedPayers().map(\.payer) == ["NORTHWIND"])
        #expect(try w.ledger.learnedPayers()[0].customerName == "Acme Ltd")

        let next = try w.ledger.importStatement(name: "b", csv: "date,description,amount\n2026-03-19,FASTER PAYMENT NORTHWIND HOLDINGS REF 802,73.00\n")
        #expect(next.autoMatched == 1)                                          // placed on Acme, not on Other Co
        #expect(try w.reload(second).state == "paid")
        let matched = try w.ledger.bankLines(state: "matched").first { $0.amount == 7_300 }
        #expect(matched?.payments.first?.customerName == "Acme Ltd")
    }

    @Test func whatIsAndIsNotLearned() throws {
        let w = try World("2026-03-20")
        let acme = try w.customer("Acme Ltd"), other = try w.customer("Other Co")
        let a = try w.issued(acme, 5_000, issue: "2026-03-01"), b = try w.issued(other, 2_000), c = try w.issued(acme, 900)
        _ = try w.ledger.importStatement(name: "a", csv: """
            date,description,amount
            2026-03-12,ACME LTD PAYMENT,50.00
            2026-03-13,GLOBEX TREASURY,29.00
            2026-03-14,FPI 993,9.00
            """)
        // The first line names the customer and matches on its own: the matcher's own work teaches nothing.
        #expect(try w.reload(a).state == "paid" && (try w.ledger.learnedPayers()).isEmpty)
        let lines = try w.ledger.bankLines(state: "review")
        let globex = lines.first { $0.description == "GLOBEX TREASURY" }!, bare = lines.first { $0.description == "FPI 993" }!
        // One deposit shared by two customers says nothing about who the payer is.
        _ = try w.ledger.applyBankLine(globex.id, [.init(invoiceId: b.id, amount: 2_000), .init(invoiceId: c.id, amount: 900)])
        #expect(try w.ledger.learnedPayers().isEmpty)
        try w.ledger.deletePayment(try w.ledger.bankLine(globex.id).payments.first { $0.invoiceId == c.id }!.id)
        _ = try w.ledger.applyBankLine(bare.id, [.init(invoiceId: c.id, amount: 900)])       // no payer in the description
        #expect(try w.ledger.learnedPayers().isEmpty)
    }

    @Test func aLaterDecisionReplacesAnEarlierOneAndCanBeForgotten() throws {
        let w = try World("2026-03-20")
        let acme = try w.customer("Acme Ltd"), other = try w.customer("Other Co")
        let a = try w.issued(acme, 1_000), b = try w.issued(other, 2_000)
        _ = try w.ledger.importStatement(name: "a", csv: "date,description,amount\n2026-03-12,NORTHWIND HOLDINGS,10.00\n2026-03-13,NORTHWIND HOLDINGS,20.00\n", currency: "USD")
        let lines = try w.ledger.bankLines().sorted { $0.amount < $1.amount }
        _ = try w.ledger.applyBankLine(lines[0].id, [.init(invoiceId: a.id, amount: 1_000)])
        _ = try w.ledger.applyBankLine(lines[1].id, [.init(invoiceId: b.id, amount: 2_000)])
        let learned = try w.ledger.learnedPayers()
        #expect(learned.count == 1 && learned[0].customerName == "Other Co" && learned[0].uses == 1)
        let api = API(ledger: w.ledger)
        #expect(api.handle(HTTPRequest(method: "GET", path: "/api/bank/payers"))?.text.contains("NORTHWIND") == true)
        #expect(api.handle(HTTPRequest(method: "DELETE", path: "/api/bank/payers/\(learned[0].id)"))?.status == 200)
        #expect(api.handle(HTTPRequest(method: "DELETE", path: "/api/bank/payers/\(learned[0].id)"))?.status == 404)
        #expect(try w.ledger.learnedPayers().isEmpty)
    }
}

@Suite struct ReportTests {
    @Test func agingPutsEachInvoiceInOneColumn() throws {
        let w = try World("2026-06-01")
        let c = try w.customer()
        // Due today, then 1, 30, 31, 60, 61, 90 and 91 days ago.
        for (late, amount) in [(0, 1), (1, 10), (30, 100), (31, 1_000), (60, 10_000), (61, 100_000), (90, 1_000_000), (91, 10_000_000)] {
            let due = day("2026-06-01").adding(days: -late)
            try w.issued(c, Int64(amount), issue: due.adding(days: -14).description, due: due.description)
        }
        let a = try w.ledger.aging()
        #expect(a.rows.count == 1)
        #expect(a.totals.current == 1 && a.totals.d30 == 110 && a.totals.d60 == 11_000 && a.totals.d90 == 1_100_000 && a.totals.older == 10_000_000)
        #expect(a.totals.total == 11_111_111)
        #expect(a.rows[0].total == a.totals.total)
    }

    @Test func agingCountsOnlyWhatIsStillOwed() throws {
        let w = try World("2026-06-01")
        let c = try w.customer(), eur = try w.customer("Euro Co", currency: "EUR")
        let part = try w.issued(c, 10_000, issue: "2026-05-01", due: "2026-05-15")
        try w.ledger.recordPayment(part.id, .init(amount: 2_500))
        try w.ledger.voidInvoice(try w.issued(c, 999).id)
        _ = try w.draft(c, 777)
        try w.issued(eur, 4_000)
        #expect(try w.ledger.aging().totals.total == 7_500)
        #expect(try w.ledger.aging(currency: "EUR").totals.total == 4_000)
        #expect(try w.ledger.currencies() == ["EUR", "USD"])
    }

    @Test func summaryNumbers() throws {
        let w = try World("2026-06-01")
        let c = try w.customer()
        let old = try w.issued(c, 30_000, issue: "2026-03-20", due: "2026-04-03")   // inside 90 days, outside 30
        let recent = try w.issued(c, 60_000, issue: "2026-05-20", due: "2026-06-03")
        _ = try w.draft(c)
        try w.ledger.recordPayment(old.id, .init(amount: 30_000, day: day("2026-04-13")))
        try w.ledger.recordPayment(recent.id, .init(amount: 15_000, day: day("2026-05-25")))
        let s = try w.ledger.summary()
        #expect(s.outstanding == 45_000 && s.overdue == 0 && s.openCount == 1 && s.draftCount == 1)
        #expect(s.invoiced30 == 60_000 && s.collected30 == 15_000 && s.collectedPrev30 == 30_000)
        #expect(s.dso == 45)                     // 45,000 owed against 90,000 billed in 90 days
        #expect(s.averageDaysToPay == 24)
        w.go("2026-06-04")
        #expect(try w.ledger.summary().overdue == 45_000)
    }

    @Test func cashByMonth() throws {
        let w = try World("2026-06-15")
        let c = try w.customer()
        let a = try w.issued(c, 10_000, issue: "2026-04-30", due: "2026-05-14")
        try w.issued(c, 5_000, issue: "2026-06-01", due: "2026-06-15")
        try w.ledger.recordPayment(a.id, .init(amount: 4_000, day: day("2026-05-31")))
        try w.ledger.recordPayment(a.id, .init(amount: 6_000, day: day("2026-06-01")))
        let months = try w.ledger.cash(months: 3)
        #expect(months == [CashMonth(month: "2026-04", invoiced: 10_000, collected: 0), CashMonth(month: "2026-05", invoiced: 0, collected: 4_000),
                           CashMonth(month: "2026-06", invoiced: 5_000, collected: 6_000)])
        #expect(try w.ledger.cash(months: 12).count == 12)
    }

    @Test func forecastShiftsByHowLateEachCustomerPays() throws {
        let w = try World("2026-06-01")
        let slow = try w.customer("Slow Co"), prompt = try w.customer("Prompt Co"), new = try w.customer("New Co")
        let s1 = try w.issued(slow, 1_000, issue: "2026-04-01", due: "2026-04-15")
        try w.ledger.recordPayment(s1.id, .init(amount: 1_000, day: day("2026-05-05")))     // 20 days late
        let p1 = try w.issued(prompt, 1_000, issue: "2026-04-01", due: "2026-04-15")
        try w.ledger.recordPayment(p1.id, .init(amount: 1_000, day: day("2026-04-11")))     // early counts as on time
        try w.issued(slow, 50_000, issue: "2026-05-20", due: "2026-06-03")      // expected 23 June: week 3
        try w.issued(prompt, 7_000, issue: "2026-05-20", due: "2026-06-03")     // expected 3 June: week 0
        try w.issued(new, 300, issue: "2026-05-20", due: "2026-06-03")          // no history: average of 20 and 0 is 10, so 13 June: week 1
        try w.issued(prompt, 90, issue: "2026-05-01", due: "2026-05-15")        // already past its expected day
        try w.issued(prompt, 5, issue: "2026-05-20", due: "2026-09-30")         // beyond the window
        let f = try w.ledger.forecast(weeks: 4)
        #expect(f.weeks.map(\.expected) == [7_090, 300, 0, 50_000])
        #expect(f.weeks[0].late == 90 && f.weeks[0].count == 2)
        #expect(f.later == 5 && f.total == 57_395)
        #expect(f.weeks.map(\.start) == [day("2026-06-01"), day("2026-06-08"), day("2026-06-15"), day("2026-06-22")])
    }

    @Test func taxIsReportedByRateAndAddsUpToTheInvoices() throws {
        let w = try World("2026-06-30")
        let c = try w.customer()
        func bill(_ on: String, _ lines: [LineInput], _ discount: Discount = .none) throws -> Invoice {
            let made = try w.ledger.createInvoice(.init(customerId: c.id, issueDay: day(on), lines: lines, discount: discount))
            return try w.ledger.sendInvoice(made.invoice.id, deliver: false).invoice
        }
        let a = try bill("2026-04-01", [w.line(10_000, tax: 2000), w.line(3_333, tax: 500), w.line(1_000)], .percent(1000))
        let b = try bill("2026-06-30", [w.line(999, tax: 2000)])
        _ = try bill("2026-03-31", [w.line(50_000, tax: 2000)])                 // the day before the quarter
        _ = try w.ledger.voidInvoice(try bill("2026-05-01", [w.line(7_000, tax: 2000)]).id)
        _ = try w.draft(c, 8_000, issue: "2026-05-02")
        let t = try w.ledger.taxReport(from: day("2026-04-01"), to: day("2026-06-30"))
        #expect(t.rows.map(\.taxBp) == [2000, 500, 0] && t.rows.map(\.invoices) == [2, 1, 1])
        #expect(t.tax == a.tax + b.tax && t.base + t.tax == a.total + b.total)
        #expect(t.rows[0].base == 9_999 && t.rows[2] == TaxRow(taxBp: 0, base: 900, tax: 0, invoices: 1))
        #expect(try w.ledger.taxReport().base > t.base && w.ledger.taxReport(currency: "EUR").rows.isEmpty)
        #expect(failure { _ = try w.ledger.taxReport(from: day("2026-06-30"), to: day("2026-04-01")) }?.kind == .invalid)
        let csv = API(ledger: w.ledger).handle(HTTPRequest(method: "GET", path: "/api/export/tax.csv", query: ["from": "2026-06-01"]))!
        #expect(csv.text == "rate,currency,billed before tax,tax,invoices\n20%,USD,9.99,2.00,1\nTotal,USD,9.99,2.00,\n")
    }

    @Test func invoicesExportCoversARangeOfDays() throws {
        let w = try World("2026-06-30")
        let c = try w.customer()
        for date in ["2026-04-30", "2026-05-01", "2026-05-31", "2026-06-01"] { try w.issued(c, issue: date) }
        let numbers = { (csv: String) in csv.split(separator: "\n").dropFirst().map { $0.prefix(8) } }
        #expect(numbers(try w.ledger.exportInvoicesCSV(from: day("2026-05-01"), to: day("2026-05-31"))) == ["INV-0003", "INV-0002"])
        #expect(numbers(try w.ledger.exportInvoicesCSV(from: day("2026-06-01"))) == ["INV-0004"])
        #expect(numbers(try w.ledger.exportInvoicesCSV()).count == 4)
        #expect(failure { _ = try w.ledger.exportInvoicesCSV(from: day("2026-06-01"), to: day("2026-05-01")) }?.kind == .invalid)
    }

    @Test func aStatementRunsFromTheOpeningToTheClosingBalance() throws {
        let w = try World("2026-06-30")
        let c = try w.customer(), other = try w.customer("Other Co")
        let a = try w.issued(c, 10_000, issue: "2026-04-10"), b = try w.issued(c, 20_000, issue: "2026-05-05")
        try w.issued(c, 5_000, issue: "2026-06-20")
        try w.issued(other, 99_000, issue: "2026-05-06")
        _ = try w.ledger.voidInvoice(try w.issued(c, 7_000, issue: "2026-05-07").id)
        _ = try w.draft(c, 8_000, issue: "2026-05-08")
        try w.ledger.recordPayment(a.id, .init(amount: 4_000, day: day("2026-04-20")))
        try w.ledger.recordPayment(b.id, .init(amount: 20_000, day: day("2026-05-05"), method: "card"))
        try w.ledger.recordPayment(a.id, .init(amount: 6_000, day: day("2026-06-25")))

        let may = try w.ledger.accountStatement(customerId: c.id, from: day("2026-05-01"), to: day("2026-05-31"))
        #expect(may.opening == 6_000 && may.closing == 6_000 && may.billed == 20_000 && may.received == 20_000)
        #expect(may.entries.map(\.kind) == ["invoice", "payment"] && may.entries.map(\.balance) == [26_000, 6_000])
        let all = try w.ledger.accountStatement(customerId: c.id)
        #expect(all.opening == 0 && all.entries.count == 6 && all.to == day("2026-06-30"))
        #expect(all.closing == (try w.ledger.customers().first { $0.customer.id == c.id }!.outstanding))
        #expect(failure { _ = try w.ledger.accountStatement(customerId: c.id, from: day("2026-07-01")) }?.kind == .invalid)

        let api = API(ledger: w.ledger)
        #expect(api.handle(HTTPRequest(method: "GET", path: "/api/customers/99/statement"))?.status == 404)
        #expect(api.handle(HTTPRequest(method: "GET", path: "/api/export/statement.csv"))?.status == 404)
        let csv = api.handle(HTTPRequest(method: "GET", path: "/api/export/statement.csv", query: ["customer": String(c.id), "from": "2026-05-01", "to": "2026-05-31"]))!
        #expect(CSV.field("-5.00") == "-5.00" && CSV.field("-5+A1") == "'-5+A1")
        #expect(csv.text.hasPrefix("date,entry,invoice,detail,currency,billed,paid,balance\n2026-05-01,opening balance,,,USD,,,60.00\n"))
        #expect(csv.text.hasSuffix("2026-05-31,closing balance,,,USD,200.00,200.00,60.00\n"))
    }

    @Test func customersExportHasWhatEachOwes() throws {
        let w = try World("2026-06-30")
        let c = try w.ledger.createCustomer(.init(name: "Smith, Jones & Co", email: "ap@smith.example", address: "1 Yard\nLeeds", currency: "USD", termsDays: 14))
        let paid = try w.issued(c, 3_000, issue: "2026-05-01", due: "2026-05-15")
        try w.ledger.recordPayment(paid.id, .init(amount: 3_000, day: day("2026-05-19")))
        try w.issued(c, 12_345, issue: "2026-06-01", due: "2026-06-15")
        let csv = API(ledger: w.ledger).handle(HTTPRequest(method: "GET", path: "/api/export/customers.csv"))!.text
        let rows = CSV.parse(csv)
        #expect(rows.count == 2 && rows[1] == ["Smith, Jones & Co", "ap@smith.example", "1 Yard\nLeeds", "USD", "14", "123.45", "123.45", "30.00", "2", "4", "no", ""])
    }

    @Test func theSearchForAHandEnteredPaymentUsesItsIndex() throws {
        let plan = try World().ledger.db.query("EXPLAIN QUERY PLAN SELECT p.* FROM payments p JOIN invoices i ON i.id = p.invoice_id WHERE p.bank_line_id IS NULL AND p.amount = 1 AND i.currency = 'USD' AND p.day BETWEEN 1 AND 9")
        #expect(plan.contains { $0.text("detail").contains("payments_amount (amount=? AND day>? AND day<?)") })
    }

    @Test func lineBreaksOfEveryKindStayInsideTheirCell() {
        for text in ["1 Yard\nLeeds", "1 Yard\r\nLeeds", "1 Yard\rLeeds"] {
            #expect(CSV.parse("a,b\n" + CSV.field(text) + ",x\n") == [["a", "b"], [text, "x"]])
        }
    }

    @Test func paymentsExportCoversARangeOfDays() throws {
        let w = try World("2026-06-15")
        let inv = try w.issued(try w.customer(), 10_000, issue: "2026-04-30", due: "2026-05-14")
        try w.ledger.recordPayment(inv.id, .init(amount: 4_000, day: day("2026-05-31"), method: "card", reference: "ch_1"))
        try w.ledger.recordPayment(inv.id, .init(amount: 6_000, day: day("2026-06-01")))
        let all = CSV.parse(try w.ledger.exportPaymentsCSV())
        #expect(all.count == 3 && all[0][0] == "date" && all[1] == ["2026-05-31", "INV-0001", "Acme Ltd", "USD", "40.00", "card", "ch_1", "entered"])
        #expect(all[2][0] == "2026-06-01")                                                  // oldest first
        #expect(CSV.parse(try w.ledger.exportPaymentsCSV(from: day("2026-06-01"))).count == 2)
        #expect(CSV.parse(try w.ledger.exportPaymentsCSV(to: day("2026-05-31"))).count == 2)
        #expect(CSV.parse(try w.ledger.exportPaymentsCSV(from: day("2026-05-31"), to: day("2026-06-01"))).count == 3)
        #expect(failure { _ = try w.ledger.exportPaymentsCSV(from: day("2026-06-02"), to: day("2026-06-01")) } != nil)
    }

    @Test func agingExportMatchesTheReport() throws {
        let w = try World("2026-06-01")
        try w.issued(try w.customer("Slow, Co"), 5_000, issue: "2026-04-01", due: "2026-04-15")
        try w.issued(try w.customer("New Co"), 700)
        let rows = CSV.parse(try w.ledger.exportAgingCSV())
        #expect(rows.count == 4 && rows[1] == ["Slow, Co", "USD", "0.00", "0.00", "50.00", "0.00", "0.00", "50.00"])
        #expect(rows[3] == ["Total", "USD", "7.00", "0.00", "50.00", "0.00", "0.00", "57.00"])
    }

    @Test func theExportEscapesWhatCustomersTyped() throws {
        let w = try World("2026-06-01")
        try w.issued(try w.customer("=cmd|' /C calc'!A0, Ltd"), 123_456)
        let rows = CSV.parse(try w.ledger.exportInvoicesCSV())
        #expect(rows.count == 2 && rows[1][0] == "INV-0001" && rows[1][1] == "'=cmd|' /C calc'!A0, Ltd" && rows[1][9] == "1234.56")
    }
}
