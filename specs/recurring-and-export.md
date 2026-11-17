# Recurring expenses and CSV export

Status: DRAFT
Legacy reference: `app/(app)/group/[id].tsx`, `utils/csv.ts`; server:
`process_recurring_expenses`, cron `process-recurring-expenses`

## Behavior
**Recurring**
1. Choosing weekly or monthly in Add Expense makes the server store a `recurring_expenses`
   row (next run = today + 7 days, or + 1 month).
2. A daily server job (06:00 UTC) creates the due expenses with the same splits, using a
   fresh FX rate when one from the last 3 days exists. The apps do nothing for this.
3. Group detail lists the group's recurring items. "Stop Repeating" confirms
   (`Stop adding "<desc>" every week|month? Past expenses stay.`) then deletes the row.

**CSV export**
4. Export the group's expenses as CSV and open the system share sheet.
   No expenses → "Nothing to Export".
5. Cell rules are in `csv.json` (quoting, formula-injection guard, CRLF rows). Take the
   column list and order from the legacy export code when building this.

## Accessibility IDs
`recurring_list`, `recurring_row_<id>`, `recurring_stop_button_<id>`, `export_csv_button`

## Acceptance flow
1. Add a monthly expense → it appears under recurring in the group.
2. Stop it → row disappears; the original expense stays.
3. Export → share sheet opens with a `.csv` whose rows match the expense list.

## Fixtures
`shared/fixtures/csv.json`

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
