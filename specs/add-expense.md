# Add / edit expense

Status: REVIEWED. Sub-slices (a)-(f) built; (g) the receipt hook ships with `receipt-scan.md`.
Legacy reference: `app/(app)/group/add-expense.tsx`, `utils/splitMath.ts`, `utils/categories.ts`

## Purpose
Record an expense in a group and split it between members.

## Inputs
Description, amount, currency, payer (default: me), category, who is involved, split mode
(equal / % / shares / custom), optional tax %, repeat (none / weekly / monthly), optional receipt scan,
optional note (`expense-notes.md`).

## Behavior
1. Validation, in order, each with its own message:
   description and amount present → amount is a positive number → tax (when on) is blank or
   a number from 0 to 100 ("Tax must be a number from 0 to 100.") → the total is at least one
   minor unit ("That amount rounds to ¥0. Enter a larger amount.") → at least one member
   involved → in custom mode, every non-blank custom amount is a valid number ("Custom amounts
   must be valid numbers."), no negative amounts ("Custom amounts can't be negative."), at
   least one amount entered, and entered amounts match the total (within 0.01).
   Typed numbers (amount, tax, custom amounts, charged amount, settle-up and receipt fields)
   accept "." or "," as the decimal point and nothing else: no letters, grouping separators or
   second separator, and at most 12 digits before the decimal point. Anything else is not a
   number (never silently truncated: "12,50" is 12.50, "12.50abc" is invalid). The preview
   treats an invalid tax as no tax.
2. Work in integer minor units: `factor` = 100 (or 1 for JPY). The entered amount is the
   subtotal before tax: total units = round((amount × (1 + tax% / 100)) × factor), half away
   from zero (verified in legacy). Custom amounts are entered pre-tax and checked against the
   subtotal.
3. **Equal**: base share = floor(total / n); `remainder` involved members get one extra unit each,
   **taking turns** (rule 18). In a group with no uneven splits yet that is the first members in
   group member order (oldest membership first).
4. **Custom**: `splitUnitsByWeight(totalUnits, entered amounts as weights)`, so shares scale
   with tax and always sum exactly.
5. Send a split row for **every** group member; members not involved get 0.
6. Exchange rate, saved on the expense as `exchange_rate_to_usd` (1 unit = X USD):
   1. When the expense currency differs from the user's home currency, show **"Charged to your
      card"** in the home currency, pre-filled with amount × today's rate (rounded to the home
      currency), with the hint "Paid by card? Enter the amount on your statement."
      (decided 2026-11-18). Hidden when the currency is the home currency, and for USD
      expenses: the saved rate is always 1 for USD (database CHECK), so a charged amount can't
      change anything.
   2. Until the user edits it, the field follows the amount and currency. Once edited, it
      stays as typed. Clearing it, or changing the currency, goes back to following.
   3. On save, the rate is charged ÷ amount (both pre-tax-inclusive totals, i.e. the total
      units), converted to USD with today's home → USD rate (exact when home is USD). With the
      field hidden or untouched, the rate is today's rate for the currency (fallback if
      unknown).
   4. Validation: the charged amount must be a positive number, and the resulting rate must
      pass the database's plausibility band (JPY 0.003-0.02, EUR 0.7-1.6, GBP 0.9-2.0, TWD 0.015-0.06
      USD per unit). Otherwise: "That conversion looks off. Check the charged amount."
   5. Edit: the field starts from the saved rate (amount × saved rate), so reopening an
      expense shows what was charged.
7. Category auto-picks from the description (`guessCategory`) until the user picks one
   manually.
8. Save with `create_expense_with_splits(p_expense, p_splits, p_frequency)`; edit with
   `update_expense_with_splits`. All-or-nothing on the server.
9. Receipt photo: upload first to `receipts/<groupId>/<uuid>.jpg`. If the upload fails, still
   save the expense and tell the user the photo wasn't uploaded. If the save fails, delete
   the uploaded photo. When an edit replaces a photo, delete the old one.
10. Draft autosave (new expenses only): keep the half-entered form per group on the device;
    restore it when the screen reopens; clear it after a successful save. A copy opened with
    "Add again" neither uses nor touches it (`duplicate-expense.md` rule 5).
11. Edit mode: load the expense and its splits; if missing, "Not Found" with an OK button
    that goes back (an alert on Android; on iOS part of the screen, because the alert never showed
    when this screen was opened from the expense sheet).
    No draft, no recurring option.
12. After saving, go back to the group.
13. **Maths in the amount** (decided 2026-11-29): the amount field accepts an expression, e.g.
    `12.50+7.50`, `100/4`, `10+2×5`.
    1. Keyboard: keep the number pad; while the amount is focused, a bar on top of the keyboard
       has **+ − × ÷** (and Done) as key-sized buttons: at least 44 pt / 48 dp tall with a visible
       key background (small text buttons were easy to miss, beta feedback 2026-11-30). No "=" key. Typing `* / -` (paste, hardware keyboard) works too.
    2. Grammar: numbers (rule 1's number rules each) joined by + − × ÷, optional parentheses,
       × and ÷ before + and −. No unary signs ("+5", "12+", "12++3" are invalid). Exact
       `Decimal` / `BigDecimal` maths (division to 34+ significant digits), never Double or
       eval. Division by zero, or a result with more than 12 whole digits, is invalid.
    3. The expression's value is its result rounded half away from zero to the currency's minor
       unit (`10/3` → 3.33, ¥`1000/3` → 333). A plain number keeps rule 1/2 as before.
    4. While the text has an operator and its result is valid and positive, show "= <formatted
       result>" under the field; otherwise (incomplete `12+`, or `5-10`) show nothing (no error until
       Save). The preview, remaining
       and charged amount all use the result.
    5. Leaving the field replaces a valid expression with a positive result by that result ("3.33");
       anything else stays as typed so it can be fixed. Save validates the same way: anything invalid, or a
       result ≤ 0 (`5-5`), gives "Please enter a valid positive number for the expense amount."
    6. Drafts keep whatever text is in the field.
14. **Split remaining** (custom mode, decided 2026-11-29: blanks first): a "Split remaining" button
    next to the remaining text. Shown only when the amount is valid, at least one member is
    involved, every typed custom amount is a valid non-negative number, and at least one minor
    unit is left (subtotal minus the typed amounts, rounded down to whole units).
    1. If any involved member's amount is blank, the units left are split evenly among those
       blank members. Otherwise they are added evenly on top of every involved member's amount.
    2. Odd units go by turn (rule 18), so it always ends at
       "All allocated ✓" (anything below one unit, from amounts typed with extra decimals, is
       within rule 1's 0.01 tolerance). JPY stays whole.
    3. Amounts stay pre-tax (rule 2); typed amounts with extra decimals keep them.
15. **Split by percentage** (decided 2026-11-29): split modes are **Equal | % | Custom**.
    1. In % mode each involved member has a percentage field (rule 1's number rules; "." or ",")
       with the share it makes, tax included, beside it: total × % while the percentages don't add
       up to 100% (66.67% of $60 shows $40.00 even with the other field blank), and exactly the
       saved share once they do. Members not involved get 0.
    2. Validation (after "at least one member"): every non-blank percentage is a number from 0 to
       100 ("Percentages must be numbers from 0 to 100."); at least one is above 0, and they add
       up to 100% within 0.01 ("The percentages don't add up to 100%. Remaining: <x>%"). Blank
       counts as 0%.
    3. Shares = `splitUnitsByWeight(totalUnits, percentages)` (rule 4), so they always sum exactly
       to the total, tax included, and JPY stays whole. 66.67 / 33.33 of $60 = 40.00 / 20.00.
    4. The remaining line reads "Remaining: 33.33%" / "100% allocated ✓", and **Split remaining**
       (rule 14, same blanks-first rule) works in hundredths of a percent: three blanks →
       33.34 / 33.33 / 33.33.
    5. Only the amounts are saved, so editing a %-split expense opens in Custom with those amounts
       (no schema change). New-expense drafts keep the mode and the percentages.
16. **Maths in the custom shares** (decided 2026-12-22): in Custom mode each member's amount accepts
    an expression too, e.g. `10+1` for someone who had a $10 main and a $1 side.
    1. Keyboard, grammar and rounding are rule 13.1-13.3: the same **+ − × ÷** bar shows while a
       custom amount is focused, and works on that field, which stays visible above the bar. The share's value is the rounded result;
       a plain number keeps rules 1, 2 and 14.3 as before.
    2. While the text has an operator and its result is valid and 0 or more, show "= <formatted
       result>" under that field. The remaining text and **Split remaining** use the result; an
       incomplete expression (`10+`) counts as 0 in the remaining text and hides Split remaining.
    3. Leaving the field replaces a valid expression whose result is 0 or more by that result
       ("11.00"; a share may be 0, so `5-5` becomes "0.00"). Anything else stays as typed.
    4. Save uses rule 1's checks on the results: `10+` or `10/0` → "Custom amounts must be valid
       numbers."; `5-10` → "Custom amounts can't be negative."
    5. Percentages, tax and the charged amount stay plain numbers. Drafts keep the text as typed.
17. **Split by shares** (decided 2026-12-22): split modes are **Equal | % | Shares | Custom**, on their
    own line under the "Split" title so four fit on a small phone.
    1. In Shares mode each involved member has a "number of shares" field (rule 1's number rules; "."
       or ",") with the amount it makes, tax included, beside it: 2 for a couple, 1 for each single.
       **Blank counts as 1**, which is what the placeholder shows, so only the people who differ need
       typing. Half shares (0.5) are fine; 0 pays nothing. Members not involved get 0. The focused
       field stays visible above the keyboard and its bar (the % fields too).
    2. Validation (after "at least one member"): every non-blank number is from 0 to 1000 ("Shares
       must be numbers from 0 to 1000."), and at least one is above 0 ("At least one person needs a
       share above 0."). No maths in these fields. An invalid number counts as 0 in the preview.
    3. Amounts = `splitUnitsByWeight(totalUnits, numbers of shares)` (rule 4), so they always sum
       exactly to the total, tax included, and JPY stays whole. All blank is the same as Equal.
    4. Under the members: "Total shares: 4". There is nothing left to allocate, so no remaining text
       and no Split remaining.
    5. Only the amounts are saved, so editing opens in Custom (or Equal) with those amounts, like
       rule 15.5. New-expense drafts keep the mode and the numbers.
18. **Taking turns with the extra unit** (decided 2026-12-27; before, it always went to the first
    members): when a total doesn't divide evenly, the extra cent (or yen) goes to whoever is
    furthest behind in this group and currency.
    1. *Extra so far* = the sum, over the group's saved expenses in that currency, of a member's share
       minus their exact share, in minor units. After 3.34 / 3.33 / 3.33 it is +0.67 / -0.33 / -0.33.
       Nothing is stored: `get_extra_units` works it out, so edits, deletes, expenses from older app
       versions and everything from before this rule count. Pending expenses count too; payments don't.
    2. The split mode isn't saved, so members of one expense whose shares are **within one unit of each
       other** are taken to have had the same exact share (their average): all of 3.34 / 3.33 / 3.33,
       or only the two singles of 5.01 / 2.51 / 2.50. A chain (1.00 / 1.01 / 1.02) doesn't count.
    3. *Turn order* = lowest extra so far first, ties in group member order. Equal splits and Split
       remaining (rule 14, also in %) give their odd units in that order; in %, Shares, Custom and
       receipts the largest fractional remainder still comes first and turn order only breaks ties.
    4. **Editing** leaves the expense itself out of the extra so far. An equal split whose people,
       currency and total are unchanged keeps its saved shares, so fixing a typo never moves a cent.
    5. The preview shows what will be saved. The turn is read when the screen opens; if that fails
       (offline), member order is used. Two people adding at the same moment may give the
       same person the extra unit twice; later expenses even it out.
    6. **Repeating** expenses take turns as well: the server swaps the extra units between
       members with (almost) equal shares each time it creates one.
19. **Deleted accounts** still in the group ("Deleted user") start unticked on a new expense, since
    nobody would pay their share; everyone else starts ticked. They can still be ticked, and a draft
    keeps what was ticked. Editing an existing expense keeps its people as saved.
- **Several people paying**: the "Paid by" picker's last entry; see [multiple-payers](multiple-payers.md).

## Data
`group_members` (accepted) + `profiles`, `expenses`, `expense_splits`, storage `receipts`;
RPCs `create_expense_with_splits`, `update_expense_with_splits`, `get_extra_units`.

## Accessibility IDs
`expense_description_field`, `expense_amount_field`, `currency_picker`, `charged_amount_field`, `payer_picker`,
`category_picker`, `member_toggle_<userId>`, `split_mode_equal`, `split_mode_custom`,
`custom_amount_field_<userId>`, `tax_field`, `repeat_picker`, `scan_receipt_button`,
`save_expense_button`, `remaining_balance_text`, `category_<categoryId>`,
`repeat_<none|weekly|monthly>` (Android chips; iOS uses one segmented `repeat_picker`),
`split_mode_percent`, `percent_field_<userId>`, `split_mode_shares`, `shares_field_<userId>`, `total_shares_text`, `split_remaining_button`, `expense_amount_preview`, `amount_op_plus`, `amount_op_minus`, `amount_op_times`, `amount_op_divide`
`custom_amount_preview_<userId>`
(the `amount_op_*` keys serve the amount and the custom amounts; `amount_operator_bar` is the Android bar; on iOS the keys sit in the bar above the keyboard),
`expense_not_found_ok_button`, screen `add_expense_screen`

## Acceptance flow
1. In a new 3-person USD group add "Pizza" 10.00, equal → shares 3.34 / 3.33 / 3.33, first
   member gets the extra cent. Add it twice more → the second member, then the third. Edit the
   second one's description → its shares don't change.
2. Add 1000 JPY three ways → 334 / 333 / 333 (yen take turns separately), no decimals shown anywhere.
3. Custom 33.33 / 33.33 / 33.34 with 8.25% tax → total 108.25, shares sum to 108.25.
4. Type a description, leave, come back → draft restored. Save → draft gone.
5. Custom amounts that don't add up → "Unbalanced Split" with the remaining amount.
6. Amount `12.50` + `7.50` with the + key → "= $20.00" under the field → tap elsewhere → the field
   reads 20.00. `10/3` → 3.33. JPY `500+300` → 800. `12+`, `10/0` and `5-10` can't be saved.
7. Custom, $60 among three, type 15 for one → Split remaining → the other two get 22.50 each →
   "All allocated ✓". $10 among three with none typed → 3.34 / 3.33 / 3.33; ¥1000 → 334 / 333 / 333.
8. % mode, $60, 66.67 for one and Split remaining for the other → 33.33% → shares $40.00 / $20.00 →
   save. 60% / 30% can't be saved ("Remaining: 10%"). With 8.25% tax, 50 / 50 → 32.48 / 32.47.
9. Custom, $30 among three: `10+1` for one with the + key → "= $11.00" under the field and
   "Remaining: $19.00" → tap another member's field → the first reads 11.00 → `2×4.50` there →
   9.00 → Split remaining → the third gets 10.00 → "All allocated ✓" → save. `10+` can't be saved.
10. Shares mode, $80 among three, type 2 for one → $40.00 / $20.00 / $20.00, "Total shares: 4" → save.
   ¥1000 with 2 / blank / 3 → 333 / 167 / 500. All 0, or 1001 for one, can't be saved. Leave and come
   back → still Shares with the 2.

## Fixtures
`shared/fixtures/splitMath.json`, `shared/fixtures/categories.json`, `shared/fixtures/amountMath.json`, `shared/fixtures/customSplit.json`

## Notes from the build
- Money is sent to the RPCs as text ("3.34"), which Postgres parses into numeric exactly.
- Receipt photos (rule 9) are wired with the receipt-scan slice; edits keep the existing photo
  because `update_expense_with_splits` coalesces `receipt_path`.

## Parity checklist
- [x] iOS: splitMath.json + acceptance numbers 1/2/3/5 + validation order + drafts tested
- [x] Android: the same tests pass
- [x] Rule 17 (shares): fixtures pass on both; step 10 walked on simulator and emulator 2026-12-22, except saving a three-person split
- [x] Rule 18 (turns): extraUnits.json passes on both; walked on simulator and emulator with a three-person group on the local backend 2026-12-26
- [ ] Acceptance flow on devices with a real group (needs accounts)
- [x] Spec updated
