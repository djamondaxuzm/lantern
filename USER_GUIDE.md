# Using Lantern

[← README](README.md) · [Install/update](INSTALL.md) · [Optional bank setup](BANK_SETUP.md)

Lantern tracks **money in, money out, and current account values**. You can use it entirely offline with manual entries and downloaded statements. The current version works in USD.

## Choose your workspace

Open **Settings** to see the active workspace and database path.

| Workspace | Use it for |
| --- | --- |
| **Sample workspace** | Exploring fictional accounts and transactions. Choose **Use my own data** to start personal records. |
| **Personal workspace** | Your own manual records, imports, and optional real bank connections. |
| **Sandbox workspace** | Simulated Plaid bank data in a separate database. Its banner identifies it as Sandbox. |
| **Recovered workspace** | A separate offline copy restored from a backup. Use **Return to main workspace** to leave it. |

Switching between sample and personal data preserves both. **Explore sample data** returns to the demonstration workspace. If a Sandbox backend is configured, the corresponding action is **Open Sandbox workspace**; follow the bank setup guide to configure Production for real institutions.

## Bring in your transactions

### 1. Create the destination account

Open **Accounts → Add account**. In a narrow layout, the button is labeled **Account**. Choose the appropriate checking, savings, credit-card, cash, asset, or loan/debt type.

For an account receiving imported history, enter the **balance immediately before the earliest transaction you will import**. Positive balances mean value you own; negative balances mean money owed. A credit card with $500 owed starts at **`-500.00`**.

For example:

| Recorded value | Amount |
| --- | ---: |
| Balance before the imported period | $1,000.00 |
| Imported income | +$2,000.00 |
| Imported spending | −$300.00 |
| Resulting current balance | **$2,700.00** |

Entering today's $2,700 balance **and then** importing that same activity would count it twice and produce $4,400. If you already did that, inspect the imported records first, then use the manual account's **Update balance → Save balance** to correct its current signed total. A balance correction does not create income or spending. [Check a statement](#check-a-statement) to verify the imported period separately.

Offline imports go into manual accounts. They do not merge into linked bank accounts. If you later connect the same real account through Plaid, avoid keeping both copies in your totals without resolving the overlap.

### 2. Import a CSV

Download a transaction CSV from your bank, then:

1. Choose **Transactions → Import CSV**, or **Settings → Local data tools → Import CSV**.
2. Choose the file and its separator. Select **Import into account**.
3. Map the date and description columns. Select the date format actually used by the file: US, day-first, or ISO. Lantern does not guess ambiguous dates for you.
4. Map either a signed amount column or separate debit/credit columns. Enable **Positive amounts mean money out** only if that matches the bank's export. Check a familiar deposit and purchase in the file sample.
5. Optionally map category, note, kind, or status columns. **Save current mapping** lets you reuse a bank's column layout; always check it against a new file.
6. Choose **Review import**. Review the signs, dates, financial classifications, warnings, and selected rows on every page.
7. Select **Import _N_ selected** when the selection is correct.

Invalid or unresolved rows cannot be imported until corrected/classified. **Select rows without warnings** helps select eligible records. Possible duplicates stay excluded until you explicitly confirm **Import this row**; confirm only when it represents a separate real transaction.

Import receipts prevent exact-file row replays, including after a record is deleted or an import is undone. Different files can describe the same activity, so still review duplicate warnings. If you select a suspected duplicate and then deselect it, it will not be imported.

### 3. Import an OFX/QFX statement

Choose **Import OFX / QFX**, select the file, choose its **Statement account**, and select the corresponding **Import into manual account** destination. Review the rows and classifications before importing the selected records.

OFX/QFX supplies its own dates, signed amounts, and bank transaction IDs; there is no CSV-style column mapping. Existing IDs are not inserted again or silently overwritten. Source amounts/dates remain read-only after import; you can review their financial classification, category, and notes.

Only supported USD banking and credit-card statements are accepted. Investment statements, correction records, conflicting IDs, unsupported encodings/currencies, and malformed data require review or another export format. An import adds transactions; it does not replace the account's opening balance with a balance printed in the file.

### 4. Add or correct an entry manually

Choose **Add transaction** from Overview or Transactions (**Add** in a narrow layout). Select the account, date, payee, financial type, category, and amount. Use the refund/reversal controls when appropriate; a refund is not ordinary income.

Use a transaction's menu to edit supported manual/CSV records. Bank-linked and OFX facts are read-only; their review form changes classification, category, and notes. A pending entry is excluded from posted totals. Manual entries can be marked posted when they clear; provider-owned pending status comes from its source.

## Read the numbers

| Figure | Meaning |
| --- | --- |
| **Money in** | Posted income, less income reversals. |
| **Net spending** | Posted expenses, less refunds. It can be negative if refunds exceed purchases in the selected period. |
| **Net cash flow** | Money in minus net spending. |
| **Current net worth** | Positive account balances minus negative balances across all accounts. It is independent of the cash-flow date/account filters. |
| **Bank-reported balance** | The balance saved from the provider. Its retrieval timestamp does not promise a live institution update. |
| **Recorded activity balance** | Opening balance plus recorded posted movements; imported bank history may be incomplete. |

Transfers/card payments, pending entries, and transactions requiring financial classification do not enter income/spending totals. Pending/review counts explain excluded records. Classification does not change a bank's reported balance.

**Last 30 days** includes today and the previous 29 calendar dates. Use date/account filters and search in Transactions to narrow the list. **Export CSV** exports that filtered view; check the filters first. A CSV is readable data, not a full encrypted backup.

On **Overview → Explore insights & history**, you can:

- Compare the selected period with the immediately preceding **equal number of calendar days**. This is not necessarily the previous complete month/year. All time has no previous-period comparison. Incomplete imported history can affect either period.
- Tap a merchant or category to inspect included transactions. Category drilldowns show the relevant split allocation alongside the original transaction total when they differ.
- View net-worth points captured on days Lantern actually observed balances. Gaps stay gaps; no history is reconstructed before recording began. Corrections or added accounts can change the series, so it is not an investment-return chart.
- Review current cards/debt and recurring-payment evidence. Lantern does not infer APRs, payment deadlines, or minimum card payments.

Manual assets and debts need manual valuation updates. There is no automatic property, vehicle, or investment valuation.

## Handle transfers and credit-card payments

A purchase on a card is an **expense**. Paying that card from your checking account is a **transfer**, not another expense. Moving money between your own accounts is also a transfer.

For a new manual movement, choose **Transactions → Transfer money**; it writes both account sides together. Do not add a new transfer if both sides already exist in imported history.

For existing records:

1. Open one transaction's menu and choose **Match transfer**.
2. Review the proposed other side: a different account, opposite amount, and nearby date. Equal amounts alone do not prove that two records belong together.
3. Select the correct candidate, inspect both sides, and choose **Confirm match**.

Matching classifies the existing records as transfers without changing their source dates, amounts, or balances. Use **Review match**, or **Accounts → Check statements & transfers → Matched transfers**, to inspect saved matches. If a bank correction changes a source record, the match can require review. Removing a match preserves the transactions and restores earlier classifications when safe.

If only one side is present, classify it as a transfer/card payment when you know what it is. Lantern will not invent the missing side.

## Split categories and automate categorization

**Split a purchase:** open its menu → **Split categories**. Enter positive amounts for at least two categories, making their sum exactly equal the original transaction's magnitude, then **Save split**. Lantern keeps the original direction, date, and total. **Remove split** returns to the parent category. Source corrections can require a split to be repaired.

**Create a merchant rule:** open **Settings → Category rules → Add rule**. Choose exact/contains matching, a category, optional account, and enabled state. Order rules by priority; the first matching enabled rule wins.

Manually chosen and file-supplied categories are protected. For a protected entry you want rules to control, open its editor, keep it free of unsaved changes, and choose **Allow matching rules**. Then use **Preview existing transactions** on the rules page, review the scope and proposed changes, select the intended records, and apply them. Rules change categories only—not amounts, dates, financial types, or unresolved review status.

## Check a statement

Open **Accounts → Check statements & transfers → Check a statement**.

1. Choose the account and the inclusive start/end dates printed on the statement.
2. Enter its opening balance **immediately before** that period and its closing balance. Use negative balances for debt owed on a credit card.
3. Choose **Check balances**. Lantern compares the opening balance plus posted movements with the closing balance; pending entries are excluded.
4. If the difference is not zero, inspect dates, missing records, duplicates, and amounts. Lantern does not insert a balancing transaction.
5. Once the difference is exactly zero, compare the actual posted entries with the statement and choose **Save verification**.

A matching total alone cannot prove every individual transaction is correct. Saved verifications indicate when the underlying recorded activity changes and needs a recheck.

## Plan future cash

Open **Planning → Add plan** for a bill or expected income. Set its amount, checking/savings/cash account, recurrence, first date, and optional end date. Choose **30 days** or **90 days** to view the estimate.

The forecast starts from saved liquid-account balances and includes only the plans shown. It excludes unentered variable spending, unknown future income, credit limits, and optional asset values. Same-day outflows are considered before inflows for the low-point estimate. Stale bank balances also make the starting point stale.

- Use the plan menu to edit, pause, or delete a plan without changing actual transactions.
- **Skip occurrence** removes that occurrence from the forecast when it is already reflected in the current balance or will not happen. It does not pay a bill or mark a transaction paid. Restore it from the plan's skipped dates if necessary.
- Plan card payments from the paying cash account; avoid forecasting both a card purchase and the payment that covers it.
- Monthly/yearly dates preserve their original day through short months and leap years.

**Insights → Review evidence → Review a new plan** lets you turn a detected pattern into a plan after checking it. Suggestions need repeated posted observations and show amount changes. They do not automatically know whether a subscription has ended. Month-end suggestions may retain a past calendar anchor to avoid date drift; dates before today do not enter the forecast.

### Try a purchase or income change first

Open **Planning > Try a what-if**. Choose one checking, savings or cash account,
then a 30, 90 or 180 day preview. The starting balance and recurring plans are
copied when you open the dialog.

Use **Add change** for a hypothetical purchase, income or refund, and optionally
enter a cash buffer. Compare the baseline and scenario curves, ending balance,
lowest **day-end** balance and first day below your buffer. Same-day movements
are combined; this view does not predict the order in which a bank will post them.
Other accounts cannot cover a shortfall in the selected account automatically.

Edit or remove assumptions to compare choices. **Reset** clears them; closing the
dialog discards them. Nothing creates a transaction, pays a bill or changes a
saved plan. Reopen the dialog after syncing to use newer balances. Estimates
include only saved plans and your temporary changes, so allow for variable
spending and bank delays.

## Estimate annual taxes

Open **Overview > Tax estimate** or **Planning > Tax estimate**. It works offline and does not request your location or send financial information to a tax service.

1. Select **2025 or 2026**, your full-year resident state and filing status. Personal tax years here mean January 1 through December 31.
2. Use **recorded income** from included accounts, or enter a full annual income amount. Under the chosen assumption, posted income is treated as ordinary taxable income. Review the category totals. Transfers, pending/review records, retired imports and excluded duplicate accounts stay out; income reversals reduce the total.
3. When using recorded income, add income you expect or know is missing. Manual annual income replaces both the recorded amount and those additions. Lantern does not extrapolate a partial import into a full year. Bank payroll deposits are often net of withholding; use gross taxable wages from payroll records when that applies.
4. If all the selected income is **your own business income**, enable **self-employment** and use automatic income. Lantern uses the income above without making you reenter it, and recalculates when recorded income refreshes. You can enter an optional **business-expense total**; it reduces business profit and federal/California income once. Do not enter those same expenses again in personal deduction totals. Personal spending is not automatically treated as a business expense. The visible profit and self-employment tax show the calculation's basis.
5. Choose the basic standard deduction or enter a **total personal deduction amount**, separately for federal and state. A custom total replaces the standard deduction; it is not added to it. These deductions do not reduce self-employment profit. Eligibility, itemized limits, QBI, additional age/blindness deductions and state adjustments are your responsibility.
6. Enter federal and state withholding/estimated payments separately, if any. These fields are amounts already paid, not taxes you must calculate yourself. Optional nonrefundable credits reduce regular income tax, not self-employment tax or California's high-income surcharge.
7. Save the year's inputs. Reopening loads them from the encrypted workspace and refreshes recorded income. Reset removes only this year's tax profile.

For **mixed income**—such as wages, interest, or a spouse's business earnings—choose manual self-employment details. Enter net business profit already included in the income total, each spouse separately for joint filers, Social Security wages per person and combined Medicare wages. This applies each person's remaining wage cap and the household Additional Medicare threshold without treating wages or a spouse's business as your own business income. The separate automatic business-expense field does not apply in manual mode; include net business profit in the total income you use. The half-SE-tax deduction is automatic in either mode; do not add it again to deduction fields. Include Additional Medicare withholding in federal payments.

Previously saved self-employment profiles retain their manual amounts and calculation mode after updating. Select automatic income to use the new flow; Lantern does not silently replace an existing estimate or change ledger entries.

The result shows estimated annual tax, then each authority's remaining balance or potential refund. A federal overpayment does not automatically settle a state bill.

### Rule coverage and limits

Automatic 2025/2026 ordinary-income calculations cover U.S. federal tax and California. Alaska, Florida, Nevada, New Hampshire, South Dakota, Tennessee, Texas, Washington and Wyoming have no general individual ordinary-income tax for these years; separate business, local and investment taxes remain outside this calculation. Washington capital-gains tax is not included. Other states stay explicitly incomplete until you enter a verified annual state-tax amount after credits.

This is a planning estimate using progressive rate schedules, not a filed return or a payment instruction. Tax-table rounding, refundable credits, AMT, preferential capital gains/dividends, NIIT, corporate taxes, local taxes, part-year/multistate allocation, penalties and payment deadlines are not modeled. The ordinary-income assumption may not fit investment sales, gifts or reimbursements. Automatic self-employment covers the regular method, not optional farm/church methods, special exemptions or loss carryforwards. Unsupported tax years never reuse another year's rates.

Rule links are available within the screen: [IRS 2025/2026 federal schedules](https://www.irs.gov/irb/2025-45_IRB), [California 2026 rate schedules](https://www.ftb.ca.gov/forms/2026/2026-540-tax-rate-schedules.pdf), [California 2025 rate schedules](https://www.ftb.ca.gov/forms/2025/2025-540-tax-rate-schedules.pdf), [Schedule SE](https://www.irs.gov/instructions/i1040sse), and [Additional Medicare Tax](https://www.irs.gov/instructions/i8959).

## Review changes or undo a mistake

Open **Transactions → Change history**. Supported changes made in this version appear with their affected-entry count. Choose **Undo change** and confirm after reading the description.

Undo checks whether the records or their dependencies have changed. It refuses unsafe overwrites and never replaces bank-owned facts. Some actions are recorded without undo support. Import receipts remain after undo, so reimporting the same file will not silently recreate an undone batch. Change history is not a substitute for a backup.

## Back up and recover

### Create a portable backup

1. Open **Settings → Local data tools → Encrypted backup**.
2. Enter and confirm a passphrase of at least 12 characters, then choose **Create backup**.
3. Choose the destination. Lantern displays the saved location; keep that `.lantern-backup` outside the original device as well.
4. Keep the passphrase separately. A forgotten passphrase cannot be recovered by Lantern.

The backup includes financial records and saved planning/import metadata. Backend pairing credentials and bank access tokens are excluded. Manual backup passphrases are not saved by the app. The current UI limits manually picked/saved backup documents to 64 MiB; see [security details](SECURITY.md) for format limits.

### Enable automatic local backups

Choose **Automatic backups → Choose backup folder**, choose the cadence and number of verified backups to retain, enter/confirm a backup passphrase, then **Save and verify backup**.

Checks run when Lantern opens and after successful changes. “Once a day,” for example, means no more than that cadence when checks occur—not a background job that runs with the app closed. **Back up now** requests a current copy. **Turn off** preserves existing backup files.

The passphrase is stored in this device's protected credential store so automatic backups can run; keep your own separate copy for another computer. Changing the folder or passphrase starts a new collection and keeps the old collection. Rotation only manages verified files owned by that policy. A folder on the same disk alone does not protect against losing the computer.

### Restore without replacing current data

Choose **Restore backup**, select the `.lantern-backup`, enter its passphrase, choose **Verify backup**, and inspect the summary. **Open recovered copy** creates a separate verified workspace. Your original workspace is preserved.

The recovered copy stays offline; saved bank balances may be old. Use **Return to main workspace** for your existing live connections. Reopen restored copies through **Recovered workspaces**. Recovery is also available from the startup error screen if the original database cannot open. See [moving computers and recovery](INSTALL.md#use-another-computer).

## Update without losing bank connections

Close Lantern, extract the complete new Windows ZIP into a new folder, and run its `Lantern.exe` under the **same Windows user account**. Keep the `data`, `backend`, and `runtime` folders beside the executable. Lantern reopens the separate profile storage and saved bank authorization automatically; the brief app restart pauses refreshes but does not disconnect your banks.

Do not use **Disconnect all banks**, clear app data, or restore a backup to perform an update. If the connector is still finishing work in an older copy, let that copy close and retry the saved setup. A bank may independently require renewed authorization; an update by itself should not. See [the complete update steps](INSTALL.md#update-an-existing-copy).

## Optional live bank sync

The **Bank sync** panel appears on Accounts/Settings. **Set up bank sync** guides Windows users through saving their own Plaid API credentials and starts the bundled local connector. The secure browser flow then lets you authorize your bank. Return to Lantern to select accounts and confirm the import; **Complete connection** remains available if you finish later.

This local approach requires your own Plaid account, but the app handles connector configuration and startup. Existing remote connectors remain under Advanced; no hosted service is included. No real bank has been connected in development, and institution availability remains to be verified.

Lantern checks on open/resume and periodically while open. **Refresh banks** requests available updates; the provider and bank control how fresh that data is. Failed sync retains saved records and displays the error. Use **Repair access / add accounts** for an existing authorization rather than repeatedly creating new connections. **Disconnect all banks** explicitly revokes backend access while retaining imported local history.

## When something looks wrong

| What you see | Start here |
| --- | --- |
| Balance too high after importing | Check the opening-balance example, duplicated files/accounts, and whether the same activity was entered manually. |
| Income/spending differs from the account balance | They measure different things: period activity versus a current balance. Check opening balance, filters, pending/review counts, transfers, and refunds. |
| Credit-card payment inflates spending | Review both sides and classify/match the payment as a transfer. Keep card purchases as expenses. |
| A category edit does not apply through rules | Its category may be protected. Use **Allow matching rules**, then review the existing-history preview. |
| Forecast repeats a bill already handled | Skip that planned occurrence if it is already included in today's balance. |
| A bank balance looks old | Check its retrieval timestamp and sync status; updates can be delayed. |
| The database cannot open | Preserve the database, key storage, and recovery files. Follow [recovery instructions](SECURITY.md#if-the-database-cannot-open). |

For verification scope and measured performance, see [VALIDATION.md](VALIDATION.md). For technical data flow, see [IMPLEMENTATION.md](IMPLEMENTATION.md).

## Spending categories and monthly limits

Overview → **Where it went** shows your spending by category for the selected period and account. Select **View all categories** to see the full breakdown. Refunds subtract from spending; a category with more refunds than expenses appears separately rather than as a negative slice.

Overview → **Monthly spending goals → Add limit** sets an optional category limit that repeats each calendar month. Goals include reviewed, posted expense allocations across all included accounts through today. They exclude transfers, pending entries, future entries, and items needing review. Overview date/account filters do not change a monthly goal. Changing or removing a limit never changes transactions or account balances. Unused allowance does not carry into the next month. If refunds exceed purchases, the negative spending amount remains visible and increases this month's remaining allowance.

Bank imports use detailed provider categories when available, with readable labels such as **Groceries**, **Restaurants**, **Coffee**, **Rent**, **Utilities**, and **Shopping**. Missing detail falls back to the broader provider category. New and refreshed records receive these labels; unchanged older records are not guessed or silently relabeled. In **Transactions**, edit a category to correct it; future syncs preserve the correction. **Create merchant rule** opens a reviewed exact-merchant rule, initially scoped to that account. **Category rules** lets you manage priority and preview applying rules to older entries. Creating a rule does not silently recategorize history.

**Loan proceeds are borrowed money, not earned income.** High-confidence bank loan-disbursement records are treated as transfers. Uncertain loan-proceeds or cash-advance records need review before they enter income/spending totals. Loan repayments are not automatically treated as transfers: principal, interest, and fees may need different classifications.

On the first upgrade to this version, older unconfirmed records whose provider hints indicate loan proceeds may be marked **Needs review**. Their original amounts, dates, categories, and balances stay intact; only their inclusion in income/spending reports changes until you confirm the classification. Records with manual classifications, manual/file/rule categories, or saved splits keep those decisions.

## Missing loans or duplicate bank connections

For a loan that is missing entirely, choose **Accounts → Bank sync → Repair access / add accounts** for that bank. Share the additional account in the bank/Plaid flow, return, and select the loan. Supported USD loans contribute their signed current balance to debt and net worth; their transaction history is not imported. If the provider does not expose the loan even in this authorization, Lantern cannot manufacture that balance; a clearly labeled manual debt account is the fallback.

Choose **Manage bank connections -> Check missing accounts** to inspect what Plaid is actually returning for an existing bank. The check changes no authorization or financial records. It shows account and loan counts, whether Lantern can import them, and connection errors. The transaction-update timestamp is not a promise that a loan balance is current. **Select accounts**, when offered, reuses the existing authorization; choose the loan and confirm to include it in normal automatic balance updates. If Plaid does not return it, **Copy support report** provides account-type counts and support identifiers without credentials, balances, account numbers, or transactions. Product permissions alone do not prove that a bank supports an auto loan.

To remove a single link, use **Disconnect bank** beside that bank in the bank-sync panel or its management card. The confirmation identifies the selected connection, including its number when two links share a bank name. Only that bank stops updating and has its access removed. Saved accounts, balances, transactions and classifications remain; their balances still count unless already excluded. This is different from **Exclude duplicate**, which removes duplicate records from totals while retaining their authorization. A removed link appears as disconnected saved history, not an active connection. If removal fails, that bank is paused and its protected credentials remain available for retry; other banks continue normally. If access was removed but unfinished-setup cleanup failed, resolve the secure-storage issue and use **Cancel unfinished setup** as directed.

If a disconnect finished but its reply was interrupted, retry it. Lantern keeps
a small encrypted removal receipt so the retry can finish the same setup cleanup
without removing another bank. After restarting, **Complete unfinished setup**
also recognizes an already-disconnected link and clears its stale pending step.

**Disconnect all** stops before revoking anything if an unfinished authorization cannot be checked. Complete or cancel that setup and retry, or disconnect known links individually.

When a new link resembles accounts already saved, Lantern asks whether they are
separate real accounts. **Go back** keeps the selection open. If this is a relink,
use **Manage bank connections** to review a replacement; disconnected saved
accounts can also be replaced. Confirm **These are separate accounts** only for
different real accounts that should both count. Matching names alone are not
proof of a duplicate, and this confirmation applies only to that reviewed
selection. Replacement imports first and excludes the old connection only after
success; all old accounts become excluded, including any missing from the new
selection. Their history is retained, not merged.

Use **Manage bank connections** to compare current accounts, saved accounts and connection errors. If you previously authorized the same accounts twice, verify which connection works and choose **Exclude duplicate**, selecting the working connection to keep. The kept connection must have a successful import. Exclusion is reversible and removes duplicate balances and spending from current totals without deleting the original history or revoking either bank authorization. Any unique history in the excluded connection is retained but hidden from current reports; it is not copied into the keeper. The history chart also excludes these accounts using their originally recorded per-account observations. Raw snapshots remain intact; restoring the connection restores its recorded history. Days with no remaining observed accounts are omitted.

A possible-duplicate badge is a prompt to review, not proof. Provider identities are used where available; a broken older connection may only have matching saved account names at the same institution. Review balances and account details before confirming. To add another account at the same bank, repair the existing connection instead of authorizing the same bank again.

If balances refresh but transaction history is unavailable, Lantern keeps the previous transactions and sync position and shows a warning. This does not mean the financial institution refreshed its own balances at that moment.

## A small lantern to play with

Click the Lantern icon or **Settings → Play with the storm lantern**. Grab the handle or body and release it to swing. Turn the brass wick wheel (or drag from its center) to adjust brightness; flick the side lever to ignite or extinguish the flame; twist the top crown to change the wind. You can scroll over the wheel/crown, or Tab to a part and use the arrow keys. Enter/Space activates a focused part. Wipe the glass with your finger or mouse to clear mist. The glass also has a keyboard-accessible clear/mist action. Ignition grows the flame; extinguishing leaves brief smoke, and reflections move with the swinging lantern. Reset is in the title bar. It never touches financial data or a network. Motion pauses when the dialog is hidden or the app backgrounds; reduced-motion settings disable automatic swinging.
