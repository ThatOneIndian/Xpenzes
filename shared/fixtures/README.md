# Shared fixtures

Golden test cases for the pure logic. The iOS app, the Android app and the legacy Expo app
(`legacy-expo/utils/__tests__/fixtures.test.ts`) must all pass every case.

Conventions:

- Decimal money values are **strings** (`"14.50"`), so no JSON parser turns them into floats.
  Parse them as `Decimal` / `BigDecimal`.
- Integer minor units (cents, whole yen) are plain numbers.
- `null` means "no value" (e.g. mixed-currency debt has `"currency": null`).
- Add a case here first whenever you fix a logic bug, then fix both platforms.

| File | Function(s) | Legacy source |
| --- | --- | --- |
| `splitMath.json` | `splitUnitsByWeight` | `utils/splitMath.ts` |
| `balances.json` | `computePairDebts` (now the `get_pair_debts` RPC: `supabase/tests/get_pair_debts_test.sql`), `summarizeForUser` (clients), `netByPerson` (native only, home.md rule 5) | `utils/balances.ts` |
| `currency.json` | `formatMoney`, `getExpenseRate` | `utils/currency.ts` |
| `csv.json` | `csvCell`, `toCsv` | `utils/csv.ts` |
| `categories.json` | `guessCategory`, `getCategory` | `utils/categories.ts` |
| `invite.json` | `buildInviteUrl`, `parseInviteCode` | `utils/invite.ts` |
| `receipt.json` | `parseReceiptText`, `calculateMemberSplits`, `rowsFromOcrLines`; `parseJapaneseReceiptText` (same parser, native only, 2026-12-28, `specs/receipt-scan.md` rule 4a) | `utils/receiptScanner.ts` |
| `amountMath.json` | `AmountExpression.evaluate`, `hasOperator` (native only, 2026-11-29) | none (new) |
| `customSplit.json` | `ExpenseMath.splitRemaining`, `percentSplitRemaining`, % mode `validate` + `splitsForSave` (native only, 2026-11-29); maths in custom shares: `evaluatedShareText`, custom mode `validate` + `splitsForSave` (2026-12-22); shares mode `validate` + `splitsForSave` (2026-12-22) | none (new) |
| `duplicateExpense.json` | `ExpenseCopy.form`, `ExpenseCopy.keepsPayers` (native only, 2026-12-22, `specs/duplicate-expense.md` rules 3-4) | none (new) |
| `payLinks.json` | `normalizeHandle`, `displayHandle`, `percentEncode`, `formatAmount`, `noteText`, `buildPayLink` (native only, 2026-12-09) | none (new) |
| `pendingExpense.json` | `finalizeShares` (native only, 2026-12-14, `specs/pending-expenses.md` rule 5.3) | none (new) |
| `extraUnits.json` | `ExtraUnits.turnOrder` with `splitsForSave`, `finalizeShares` and `SavedEqualShares` (native only, 2026-12-27, `specs/add-expense.md` rule 18; server side: `supabase/tests/extra_unit_turns_test.sql`) | none (new) |
| `leaveGroup.json` | `leaveCheck` (native only, 2026-12-15, `specs/leave-group.md` rules 2-4) | none (new) |
| `groupSummary.json` | `SpendingSummary.compute` (native only, 2026-12-15, `specs/group-summary.md`) | none (new) |
| `mentions.json` | `MentionText.query`, `insert`, `resolve`, `ranges`, `matches` (native only, 2026-12-15, `specs/reactions-mentions.md` M2-M3) | none (new) |
| `payers.json` | `Payers.resolve` (native only, 2026-12-22, `specs/multiple-payers.md` rules 2-3) | none (new) |
| `chatPhoto.json` | `ChatPhoto.uploadSize`, `ChatPhoto.displaySize` (native only, 2026-12-22, `specs/chat-photos.md` rules 2 and 4) | none (new) |
