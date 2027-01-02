# Remit

Invoicing that chases its own payments. Remit issues invoices, bills retainers on a schedule, sends reminders before and after the due date, and matches the deposits in a bank statement to the invoices they pay.

It is one self-contained program written in Swift: the ledger, the HTTP server and the console are compiled into a single binary of about 7 MB. Its one direct dependency is Apple's [swift-crypto](https://github.com/apple/swift-crypto), which hashes the passwords. People sign up with a name, an email and a password, and each account's books live in a SQLite file of their own.

![Overview](docs/overview.png)

## What it does

- **Invoices.** Line items with quantity, unit price and tax rate, the customer's purchase order number, percentage or fixed discounts, drafts that get a number only when issued, part payments, void and duplicate. Every customer gets a private link to a printable copy of their invoice, headed with your business name, address and tax number and ending with how to pay.
- **Accounts.** Sign up and you are in, with empty books of your own. An account is a business: its customers, invoices, numbering, bank statements, reminders, settings and audit log are seen by nobody else.
- **Recurring billing.** Weekly, monthly, quarterly or yearly schedules that create the invoice, with the customer's standing purchase order number on it, and, if you want, issue and email it. A schedule anchored on the 31st bills on the last day of shorter months and returns to the 31st afterwards. Switching a paused schedule back on bills the latest date it missed, not every one.
- **Reminders.** Rules set by days before or after the due date. They go out from the hour you choose, on the clock where your business is. When a customer promises a date, pause that invoice's reminders until then. A paid invoice is never chased, and a server that was off for a week sends one message per invoice when it comes back, not four.
- **Bank matching.** Import a CSV statement and Remit pairs each deposit with the invoices it pays. Certain matches are recorded on their own; the rest wait in a review queue with a score and the reason for it.
- **Audit log.** Every change that matters is written down with who made it, when, and what it was before and after: an invoice issued, a payment recorded or removed, a reminder sent, a customer or a setting edited. The line is saved in the same transaction as the change, so the log and the books cannot disagree.
- **Admin.** One page for running the thing: the business profile with a live preview of the invoice heading, the audit log with filters, paging and CSV export, the size and contents of the database with an integrity check and one-click backups, a switch that holds every reminder at once, and a plain statement of how the server is secured.
- **Reports.** Aged receivables, billed against collected by month, days sales outstanding, the tax charged at each rate over any period, a cash forecast that shifts each invoice by how late that customer usually pays, and a statement of account for any customer, ready to print for them.

| | |
|---|---|
| ![Invoice](docs/invoice.png) | ![Bank matching](docs/bank.png) |
| ![Reports](docs/reports.png) | ![Dark theme](docs/overview-dark.png) |

## Run it

Requires Swift 6 and SQLite (already present on macOS; `apt-get install libsqlite3-dev` on Debian or Ubuntu).

```bash
swift build -c release
```

```bash
.build/release/remit serve --demo
```

Open http://127.0.0.1:7900. Create an account to start with empty books, or press **Try the demo** to look round a small design studio with seven months of history, with nothing to type. The demo is an account of its own, shared by everyone who opens it and labelled as sample data. Without `--demo` there is no such button.

```
remit serve [--port 7900] [--host 127.0.0.1] [--data ./remit-data] [--key SECRET] [--demo] [--log]
remit reset-password --email EMAIL [--data ./remit-data]
remit backup [--data ./remit-data] [--account EMAIL] --out FILE
remit backup [--data ./remit-data] --all --out FOLDER
remit restore [--data ./remit-data] [--account EMAIL] --from FILE
remit version
```

`remit backup --out books.sqlite` writes a consistent copy of the first account's books to one file, and is safe to run while the server is up. `--account` names another account, and `--all --out FOLDER` copies every account and all their books to a new folder that a server can be started on. The same copy of one account's books can be taken from the running server, which keeps them in a `backups` folder beside those books, each named for the moment it was taken. A running server also takes one a day and keeps the last 14; Settings changes how many, or switches it off. Copies you take yourself are never deleted for you. A folder on the same disk does not survive the disk, so copy it elsewhere too.

`remit restore --from books.sqlite` puts a copy back, into the first account's books or those of `--account`. Stop the server first. The file is checked before anything is touched (it must be undamaged and hold Remit's books), and the books it replaces are kept in the `backups` folder. A newer Remit upgrades the books when it first opens them, and leaves a copy from before the upgrade in the same folder.

Do not copy a file over `remit.sqlite` by hand: SQLite would replay the old file's write-ahead log into it.

The databases, their backups and any new data folder are readable only by the user who runs the server. Remit listens on 127.0.0.1 unless told otherwise; put it behind a TLS proxy before opening it to anyone else. Anyone who can reach the console can create an account.

The Admin page says whether a key is set (never what it is), which address the server is listening on and the content security policy its pages are served under.

## Accounts

The Account page changes your name or password, signs you out everywhere, and deletes the account with its books and backups once you type the password. Customer invoice links open without signing in, so customers can read what they owe; each carries a long random token, shows that one invoice and leads nowhere else.

**Books from before there were accounts** stay in the file they were in, and nothing is lost. They go to the first account created, and until then nobody can read them, though their recurring billing, reminders and customer links carry on. If the server has an access key, only a sign-up that gives the key gets them (under "I run this server and have its access key"). With no key, Remit refuses to listen on any address but this machine while books are waiting, because the first stranger to sign up would get them. A folder an older version filled with `--demo` counts as such books.

**The access key** (`--key`, or `REMIT_KEY` to keep it out of the process list) still works for scripts that send it as `Authorization: Bearer`. It opens the first account's books and no others, and cannot change that account or its password. It no longer opens the console, which asks people to sign in. The API now always needs a key or a session: a script that called a local server with neither must be given a key.

**How it is secured.** Passwords are stored only as salted PBKDF2-HMAC-SHA256 hashes of 600,000 rounds, and a browser holds a random session token in a cookie scripts cannot read, of which the server keeps only a hash. Changes that another site asks your browser to make are refused, and repeated wrong passwords are slowed by email and by address for up to a minute at a time. Each request is handed one account's database and no other, so there is no query that could forget to ask whose invoice it is.

**A forgotten password** is reset by whoever runs the server. It asks for the new password, and signs the account out everywhere:

```bash
remit reset-password --email ana@example.com
```

Email is simulated: every message is recorded in the outbox on the Reminders page and nothing leaves the machine. Sending for real means supplying one type that conforms to the `Mailer` protocol.

## How the money is kept right

**Amounts are integers.** Everything is stored in the currency's minor unit as a 64-bit integer. Quantity times price and percentage calculations go through a 128-bit intermediate and round half away from zero, so 0.1 + 0.2 is never a problem and nothing overflows quietly.

**Totals add up.** A discount is spread across the lines with the largest-remainder method so the parts always sum to the whole, and tax is rounded once per rate, not once per line, which is what a tax return expects.

**Numbers have no gaps.** A draft has no number. Issuing takes the next one inside the same transaction that changes the invoice, so a failed issue cannot burn a number.

**An issued invoice does not change.** Its lines cannot be edited, and it keeps the names, addresses and tax number it went out with. When you or the customer move, new invoices carry the new address and old ones still say what they said.

**Every change is one transaction.** Recording a payment, updating the balance, writing the history entry and queuing the receipt either all happen or none do. A bank deposit split across three invoices is applied in full or not at all.

**The log cannot drift from the books.** An audit line is written inside the transaction that makes the change. If a deposit split across three invoices fails on the third, the first two payments and their log lines are undone together.

**Dates are civil dates.** An invoice is due on a calendar day in the business's time zone, not at an instant. Remit stores days as day counts and converts from the clock in exactly one place.

## How deposits are matched

Each deposit is scored against the unpaid invoices in its currency:

| Evidence | Score |
|---|---|
| Quotes an invoice number, amount equals the balance | 99 |
| Payer name matches a customer, amount pays everything they owe | 93 |
| Payer name matches, amount equals exactly one invoice | 92 |
| Payer name matches, amount equals one combination of invoices | 88 |
| Quotes an invoice number, amount is less: a part payment | 80 |
| Payer name matches, amount fits more than one invoice | 75 |
| Amount equals one invoice, payer unknown | 70 |

A payer's name matches when the description has the word that opens the customer's name and at least half of its distinctive words; a shared trade word such as DENTAL is not enough. A match is recorded automatically only at 90 or above, with nothing left over and no second explanation that points at different invoices. A deposit that quotes one invoice number while its amount fits a different invoice is never matched automatically. Money that arrived before an invoice was issued is never assumed to pay it unless it quotes the number. Reference matching is strict on purpose: `INV-0042` does not match `INV-00421` or `PO-0042`.

The matcher learns. When you place a deposit by hand whose description does not name the customer (a parent company paying a subsidiary's bills, a director paying from a personal account), Remit remembers that payer and recognises them on the next statement. Only a person's decision teaches it; its own automatic matches never do. What it has learned is listed on the Bank page and can be forgotten.

Importing is safe to repeat. Each line is fingerprinted, so importing the same file twice, or two statements that overlap, adds nothing, while two identical lines inside one file are both kept. Amounts may use a decimal point or a decimal comma, and `CR`, `DR` or a trailing minus for the direction. Dates may be written `2026-04-03`, `3 Apr 2026` or in figures. Dates such as `03/04/2026` are read as day-first or month-first from the rest of the file, and when the file cannot settle it Remit asks instead of guessing.

## API

The console is a client of the same JSON API you can call yourself.

| | |
|---|---|
| `GET /api/overview` | Figures for the overview page |
| `GET /api/meta` | Version, merge fields, who is signed in, and whether there is a demo; needs no account |
| `POST /api/signup` `signin` `demo` `signout` | Start or end a session, kept in a cookie. Sign-up takes `name`, `email` and `password` |
| `GET PUT /api/account`, `POST /api/account/password` `signout` `delete` | The signed-in account: read or rename it, change the password, sign out everywhere, delete it |
| `GET PUT /api/settings` | Every setting, including the time zone, when reminders go out and how many daily backups are kept |
| `GET POST /api/customers`, `GET PUT DELETE /api/customers/:id`, `POST /api/customers/:id/restore` | Customers; deleting one that has invoices archives it, and `restore` brings it back |
| `POST /api/customers/import` | Add customers from `{"csv": "..."}`: a `name` column, and if you have them `email`, `address`, `currency`, `terms` and `notes` |
| `GET /api/customers/:id/statement` | What a customer was billed and paid between `from` and `to`, with a running balance |
| `GET POST /api/invoices`, `GET PUT DELETE /api/invoices/:id` | Invoices |
| `POST /api/invoices/:id/send` `email` `link` `void` `duplicate` `payments` `pause` | Issue, email again, replace the customer link, void, copy, record a payment, hold reminders |
| `GET /api/payments`, `DELETE /api/payments/:id` | The latest 100 payments; deleting one makes its amount owed again |
| `POST /api/preview` | Totals for lines that are not saved yet |
| `GET POST /api/schedules`, `PUT DELETE /api/schedules/:id` | Recurring schedules |
| `GET POST /api/reminders`, `PUT DELETE /api/reminders/:id`, `POST /api/reminders/preview` | Reminder rules, the outbox, and a message as a customer would read it |
| `POST /api/bank/import`, `GET /api/bank`, `POST /api/bank/:id/apply` `link` `ignore` `restore`, `GET /api/bank/payers`, `GET /api/bank/statements`, `DELETE /api/bank/statements/:id` | Bank statements and learned payers; deleting a statement undoes its import; `link` joins a deposit to a payment already entered by hand |
| `POST /api/bank/auto` | Match again every deposit still waiting for review |
| `POST /api/tick` | Create the recurring invoices and send the reminders that are due, without waiting for the minute |
| `GET /api/reports/aging` `cash` `forecast` `tax` | Reports; `tax` takes `from` and `to`, which are invoice dates |
| `GET /api/export/customers.csv` `invoices.csv` `payments.csv` `aging.csv` `tax.csv` `statement.csv` `audit.csv` | CSV for a spreadsheet; invoices, payments, tax and the statement take `from` and `to`, the statement also `customer`, the audit log takes the same filters as below |
| `GET /api/admin` | Database size, row counts and schema version, the last automatic run, backups, reminder rules and security status |
| `GET POST /api/admin/backups`, `GET DELETE /api/admin/backups/:name` | List backups, take one now, download or delete one |
| `POST /api/admin/integrity` | Ask SQLite to verify the whole file |
| `POST /api/admin/reminders/pause` `resume` | Hold every reminder, or send them again |
| `GET PUT /api/admin/profile` | The business profile printed on invoices: name, address, email, tax number, payment instructions, default terms and currency, number prefix and next number |
| `GET /api/admin/audit` | The audit log, newest first: filter with `area`, `action`, `who`, `q`, `from`, `to`; page with `offset` and `limit` |
| `GET /healthz` | 200 while the database answers and the automation is running, 503 otherwise |

```bash
curl -s -H "Authorization: Bearer $REMIT_KEY" http://127.0.0.1:7900/api/reports/aging
```

Sending takes `{"deliver": false}` to issue without emailing and `{"redate": true}` to date the draft today.

Amounts are in minor units (`125000` is 1,250.00) and dates are `YYYY-MM-DD`. Errors come back as `{"error": "..."}` with a 400, 401, 403, 404, 409, 429 or 503; where one field of a sign-up or account form is at fault, `field` names it.

## Layout

```
Sources/RemitCore   Money, dates, the ledger, automation, bank matching, reports, accounts, the API
Sources/remit       Command line, the HTTP server, and the console (HTML, CSS, JavaScript)
Sources/CSQLite     Module map for the system SQLite library
Tests               The rules above, checked against a clock the tests control, and the server over real sockets
```

`RemitCore` has no knowledge of sockets or files beyond its databases, and takes its clock and mailer as parameters, which is what lets the tests move time forward a day at a time and check exactly which reminders went out.

## Tests

```bash
swift test
```

## Limits

- One business and one sign-in per account: no teams, and no roles. One server per data folder (a lock file enforces it).
- There is no "forgot password" email, because Remit sends no real email. The operator resets a password from the command line. An email address is not checked to be yours when you sign up.
- Anyone who can reach the console can sign up, and an account has no limit on how much it stores. Every account's database stays open, so the number of accounts is bounded by the files the system lets one program open; past that, sign-up says the server is full.
- Failed sign-ins are counted in memory, so restarting the server clears the count.
- An invoice has one currency and a deposit can only pay invoices in the same currency. There is no exchange-rate handling.
- No online card payments: Remit records payments made by bank transfer or entered by hand.
- The HTTP server speaks plain HTTP/1.1 and closes each connection after one response. It is meant to sit behind a reverse proxy.

## License

MIT
