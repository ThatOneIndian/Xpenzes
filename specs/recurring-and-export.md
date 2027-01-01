# Recurring expenses and CSV export

Status: REVIEWED
Legacy reference: `app/(app)/group/[id].tsx`, `utils/csv.ts`; server:
`process_recurring_expenses`, cron `process-recurring-expenses`

## Behavior
**Recurring**
1. Choosing weekly or monthly in Add Expense makes the server store a `recurring_expenses`
   row (next run = today + 7 days, or + 1 month). A monthly one keeps its day: added on the 31st it
   runs on 28 February and on 31 March again (`anchor_day`, 2027-01-02).
2. A daily server job (06:00 UTC) creates the due expenses with the same splits, using a
   fresh FX rate when one from the last 3 days exists. The apps do nothing for this.
   2a. It stops when its payer or someone it charges is removed from the group (2027-01-02), as when they
   leave (`leave-group.md` rule 3.3), and the list on the open group screen updates.
3. Group detail lists the group's recurring items. "Stop Repeating" confirms
   (`Stop adding "<desc>" every week|month? Past expenses stay.`) then deletes the row.

**CSV export**
4. Export the group's expenses as CSV and open the system share sheet.
   No expenses → "Nothing to Export".
5. Cell rules are in `csv.json` (quoting, formula-injection guard, CRLF rows). Columns, in
   order (from legacy): Date (UTC, YYYY-MM-DD), Description, Category (label), Paid by (full
   name, "Former member" if gone; several payers: `multiple-payers.md` rule 8), Amount (currency precision), Currency, Rate to USD,
   Amount (USD) (2 decimals), Status ("Pending" for a pending expense, else blank; added 2026-12-14,
   `pending-expenses.md` rule 9), then "<full name> owes" per current member, then per
   former member who still has an expense or share (blank if no split).
   File name `xpenzes-<group-slug>-<date>.csv`; the slug keeps letters and digits of every language.
   The file starts with a UTF-8 mark (BOM), so Excel reads Japanese and Chinese (both 2027-01-02).
6. The group screen shows a "Repeating" section: description, "<amount> weekly|monthly •
   next <date>", and Stop.

## Accessibility IDs
`recurring_list`, `recurring_row_<id>`, `recurring_stop_button_<id>`, `export_csv_button`

## Acceptance flow
1. Add a monthly expense → it appears under recurring in the group.
2. Stop it → row disappears; the original expense stays.
3. Export → share sheet opens with a `.csv` whose rows match the expense list.

## Fixtures
`shared/fixtures/csv.json`

## Parity checklist
- [x] iOS: csv.json + full-row export tests pass
- [x] Android: same tests pass; FileProvider for sharing the file
- [ ] Acceptance flow with a real group
- [x] Spec updated
