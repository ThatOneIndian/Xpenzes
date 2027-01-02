# Group stats (spending summary)

Status: REVIEWED (2026-12-15). Owner picked it for Beta 6 (idea 7) and decided that pending
expenses stay out of totals until finalized (`pending-expenses.md` rule 2).
Beta 8 (2026-12-28): the screen becomes **Stats**, with the new stats and a custom date range (rules 8-20).
The owner asked for it 2026-12-26; sharing as a picture is
rules 21-25, comparing two groups is rules 26-30.
Legacy reference: none (new). Builds on `home.md` (spending by category) and
`pending-expenses.md` (stacked on PR 102).

## Purpose
One screen per group that answers "how much did we spend, on what, and who paid what compared
with their share?", plus the fun facts: who spent the most, the priciest day, the biggest expense.

## Screens & states
- **Entry:** a "Stats" button in the group header, next to Chat (`group_summary_button`).
  Direct (1:1) groups have it too.
- **Stats sheet**, titled "Stats". Cards, top to bottom: period, total, highlights, spending over
  time, who paid what, by category. A stat with nothing to say is left out, never shown as "none".
  1. Period picker: **All time** (default) | **This month** | **Custom**. Custom shows two date
     fields under it, "From" (`stats_date_from`) and "To" (`stats_date_to`) (rule 8).
  2. Total card: "Total spent" in the home currency (`summary_total`), "<n> expenses" under it
     (`summary_count`), and the note "In <HOME>. Settle-ups and pending expenses aren't counted."
     When the period has pending expenses, a warning line: "1 pending expense isn't counted
     yet." / "<n> pending expenses aren't counted yet." (`summary_pending_note`).
     When I am a member, a line "You paid <x> · Your share <y>" (`stats_mine`), and when they
     apply "<x> per person" (`stats_per_person`) and "<x> per day over <n> days" (`stats_per_day`).
     When an expense is counted, a toggle "How is this calculated?" (`stats_parts_toggle`), closed at first,
     opens the list behind the total (rules 31-32).
  - **Share as a picture** (`stats_share_button`), under the total card, when at least one expense is
    counted. Opens the share sheet below.
  - **Compare with another group** (`stats_compare_button`), next to it under the same condition. Opens the
    compare sheet below.
  - **Highlights** (`stats_highlights`): one row per stat, label on the left, names or the
    expense's description with the amount on the right: "Spent the most" (`stats_spent_most`),
    "Spent the least" (`stats_spent_least`), "Paid the most" (`stats_paid_most`), "Biggest expense"
    (`stats_biggest`), "Priciest day" (`stats_priciest_day`), "Most expenses added"
    (`stats_most_added`, with the count), "Most talked about" (`stats_most_talked`, with "1
    comment" / "<n> comments"). Under the title: "Spent is each person's share. Paid is what they
    put in up front." Tapping Biggest expense or Most talked about closes Stats and opens that
    expense. The card is left out when it has no rows.
  - **Spending over time** (`stats_timeline`): a bar per day, month or year (rule 15), zero bars
    included. The first and last bar are labelled underneath. One bar is always picked, at first
    the highest (the earliest on a tie); its date and amount show above the bars
    (`stats_timeline_selected`), and tapping another bar picks it.
  3. **Who paid what** (`summary_people_list`): one row per person (`summary_person_<userId>`):
     name ("You" for me, first name for others, "Former member" for someone no longer in the
     group), "Paid <x> · Share <y>", and on the right the difference: green "+<amount>" when
     they paid more than their share, red "-<amount>" when less, muted "<zero>" when even.
     A caption under the title: "Share is each person's part of the spending. Settle-ups aren't
     counted, so this isn't what anyone owes."
  4. **By category** (`summary_category_list`): one row per category
     (`summary_category_<categoryId>`): icon, label, amount, whole percent of the total, a
     bar the width of that percent, and when rule 18 names someone, "Most: <names>".
  5. Empty (no counted expenses in the period): "No spending in this period." (`summary_empty`)
     instead of sections 3 and 4. The total shows zero; the pending note can still show.
- **Share sheet**, titled "Share stats": the picture as it will be sent (`stats_share_preview`),
  switches "Show names" (`stats_share_names`) and "Show amounts" (`stats_share_amounts`), both on at
  first, and a "Share" button (`stats_share_send`) that opens the system share sheet with a PNG.
- **Compare sheet**, titled "Compare groups":
  1. First a list of my other groups (`compare_group_<groupId>`), then the archived ones under
     "Archived (<n>)". None: "You're not in any other groups yet." (`compare_no_groups`).
  2. Then the two groups side by side, this one on the left: the names in full (their text grows less than the rest at large text sizes), one line saying which spent more
     (`compare_difference`), the rows of rule 28 (`compare_<row>`) and "By category"
     (`compare_category_<categoryId>`). "Choose another group" (`compare_change`) goes back to the list.
  3. A spinner while loading; an error shows its message and "Try again" (`compare_retry`).
- Stats itself has no loading or error state of its own: it is computed from the group data the group screen
  already loaded, and it updates when that data refreshes (realtime, pull to refresh).

## Behavior
1. **Counted expenses** are the group's expenses that are not settlements
   (`HomeStats.isSettlement`: `category = 'settlement'` or a description starting with "💸"),
   not pending (`is_pending`), and, for "This month", created on or after the start of the
   device's current calendar month (local time, `created_at`, same as `home.md` rule 3).
2. **Currency:** every amount converts to the user's home currency with that expense's saved
   rate (`balances.md` rule 4, `HomeConverter.value(amount, currency, savedRateToUSD)`), the
   same conversion Home uses. Changing the home currency in Settings re-renders at once.
3. **Total** = sum of the counted expenses' converted amounts. **Count** = number of counted
   expenses.
4. **Per person:**
   1. Paid = sum of converted amounts of counted expenses they paid (`paid_by`; with several
      payers, only their own part: `multiple-payers.md` rule 7).
   2. Share = sum of their converted `expense_splits.amount_owed` in counted expenses.
   3. Paid, share, the total and each category are each summed at full precision, then rounded
      half away from zero to the home currency's minor unit. Difference = rounded paid −
      rounded share, so each row adds up on screen. (Rounded rows may differ from the total by
      a minor unit; that is fine.)
   4. Rows: every current member (even with nothing), plus anyone else with a paid or share
      that rounds to non-zero (a former member).
   5. Order: biggest share first; ties keep the group's member order; former members come after
      current members on a tie, ordered by user id.
5. **By category:** sum of counted expenses' converted amounts per `category` (missing → 
   `general`). Rows that round to zero are hidden. Biggest first; ties in the standard category
   order (`ExpenseCategory.all`). Percent = rounded amount / rounded total, rounded to a whole
   number (display only; percents need not add up to 100).
6. **Pending count** = pending, non-settlement expenses in the period.
7. Settle-ups are left out on purpose: the summary is about spending, not balances. Balances
   stay on the group screen.

### Stats (Beta 8)
All of these use the counted expenses of the chosen period (rule 1) in the home currency (rule 2),
summed at full precision and rounded once for display.

8. **Custom range.** From and To are whole days on the device's calendar, both included: counted when
   `created_at` >= the start of From and < the start of the day after To. It opens on the day of the
   group's oldest expense (today with none) to today. Neither can be in the future. Moving From past To
   moves To to the same day, and the reverse. Pending counts (rule 6) follow the range too.
9. **Spent is the share, paid is what was put in.** As in rule 4.
10. **Ties.** Everyone tied is named, in the order of rule 4.4 before sorting (members in group order,
    then former members by id), and the amount shown is the top one's. If everybody in the comparison is
    tied, the stat is left out. For shares, two people are tied when they differ by no more than one
    minor unit per counted expense (that expense's currency, converted), or round to the same amount:
    the leftover cent of an equal split must not make anyone the top spender.
11. **Spent the most:** the biggest share. **Paid the most:** the biggest paid amount (ties: same rounded
    amount). Both compare the rows of rule 4.4, former members included, and need at least two rows and an
    amount above zero.
12. **Spent the least:** the smallest share among current members whose share rounds above zero. Needs at
    least three of them (with two it only repeats rule 11).
13. **Per person:** total / number of people whose share rounds above zero, former members included. Needs two.
14. **Per day:** total / days from the first counted expense's day to the last's, both included, on the
    device's calendar. Left out when that is one day.
15. **Over time:** the same first and last day. Up to 31 days: a bar per day. Longer, touching up to 24
    calendar months: per month. Longer still: per year. Left out when it is one day.
16. **Priciest day:** the day with the biggest rounded sum, the earliest on a tie. Needs spending on two days.
    A day is when the expense was **added** (`created_at`): expenses have no date of their own.
17. **Biggest expense:** the biggest rounded converted amount; on a tie the earliest added, then the lowest
    id. Needs two counted expenses.
18. **Top spender per category:** rule 11's comparison on the shares in that category's counted expenses
    (the tolerance of rule 10 counts only those). Shown on the rows of rule 5.
19. **Most expenses added:** `created_by`, or `paid_by` when that is missing. Compares the rows of rule 4.4
    plus anyone else who added one, by count; same tie rule, exact. Needs two people.
20. **Most talked about:** the counted expense with the most comments, at least one; ties as in rule 17.

### Share as a picture (Beta 8)
21. **What it shows**, for the period chosen in Stats: the group's name; the days from the first counted
    expense to the last ("Dec 1, 2026 – Dec 5, 2026", or one date); the total, the number of expenses and
    the per-person average; the rows Spent the most, Paid the most, Biggest expense, Priciest day and Most
    expenses added, when they apply; the three biggest categories with their percent and amount; and
    "Made with Xpenzes". Spent the least is left out on purpose: it is fine in the group, less so in public.
22. **Names.** People are named by first name, me included: "You" means nothing to whoever gets the
    picture. A friend (1:1) group is titled "<first name> & <first name>".
23. **Show names off** drops the rows that name people, and titles a friend group "Stats". Expense
    descriptions and the group's own name stay: the preview shows them, and they are the user's to check.
24. **Show amounts off** drops every amount: the number of expenses takes the total's place, and
    categories keep their percent.
25. **Nothing leaves the phone** until the user picks an app in the system share sheet. The picture follows
    the app's light or dark mode, ignores the phone's text size (so it always fits), and is made on the
    device. If it can't be made: "Could not create the picture."

### Compare two groups (Beta 8)
26. **The other group** is any group I'm an accepted member of, 1:1 and archived groups included, except
    this one. Its data loads when it is picked, and isn't kept. It is not live: open it again for new numbers.
27. **Always all time**, whatever period Stats shows, because two groups rarely share one ("All time" under
    the names). Both sides are in my home currency (rule 2) and count the same expenses as Stats (rule 1).
28. **Rows:** Total spent (`compare_total`), Expenses (`compare_count`), Per person (`compare_per_person`,
    rule 13), Per day (`compare_per_day`, rule 14), Biggest expense (`compare_biggest`, rule 17, the amount
    only). "–" where the rule gives nothing for that group; the row goes when it gives nothing for both.
29. **Difference:** "<name> spent <amount> more." from the rounded totals, or "Both groups spent the same."
30. **By category:** every category either group used, biggest combined amount first, ties by category id. Zero
    for a group that has none. Each bar is a whole percent of the biggest amount shown for any category on either side.

### How is this calculated? (Beta 8, the owner asked for it 2027-01-02)
31. **The list** (`stats_parts_list`): "Every expense in this total, newest first. Other currencies are converted to
    <HOME>.", then a row per counted expense (rule 1, the chosen period), newest first, ties by highest id
    (`stats_part_<expenseId>`): description, "<date> · <payers> paid" (every payer named), and the original amount when
    it isn't in the home currency; on the right the converted amount and "Your share <y>" (zero when I'm not in
    the split). Tapping a row closes Stats and opens that expense. The first 20 show; "Show more"
    (`stats_parts_more`) adds 50. Under the rows: "Total spent" (`stats_parts_total`), "Your share"
    (`stats_parts_share`) and "You paid" (`stats_parts_paid`), the same numbers as the card (rules 3 and 4).
    When I'm not a member, nothing about my share or payments shows.
32. **Rounding.** Each row is rounded on its own; the totals are not the sum of rounded rows (rule 4.3). When
    all rows together differ from the total, or from my share, a note says so: "Amounts are rounded, so the list can
    differ slightly from the totals." (`stats_parts_rounding`).

## Data
No backend change. Reads what `GroupDetailAPI.load` already selects: `expenses` (with
`is_pending` from PR 102, `exchange_rate_to_usd`), `expense_splits`, accepted `group_members`.
RLS already limits these to members of the group.
Stats also use `created_by` and `expense_comments(count)`, already selected.
Known limit: the group's expenses load in one request, so a group past the server's row cap (Supabase's
default is 1,000) would be counted short, here and on the group screen.

## Accessibility IDs
`group_summary_button`, `summary_period_all`, `summary_period_month`, `summary_period_custom`, `summary_total`,
`summary_count`, `summary_pending_note`, `summary_people_list`, `summary_person_<userId>`,
`summary_category_list`, `summary_category_<categoryId>`, `summary_empty`

`stats_date_from`, `stats_date_to`, `stats_mine`, `stats_per_person`, `stats_per_day`, `stats_highlights`,
`stats_spent_most`, `stats_spent_least`, `stats_paid_most`, `stats_biggest`, `stats_priciest_day`,
`stats_most_added`, `stats_most_talked`, `stats_timeline`, `stats_timeline_selected`,
`stats_share_button`, `stats_share_preview`, `stats_share_names`, `stats_share_amounts`, `stats_share_send`,
`stats_compare_button`, `compare_group_<groupId>`, `compare_no_groups`, `compare_difference`, `compare_total`,
`compare_count`, `compare_per_person`, `compare_per_day`, `compare_biggest`, `compare_category_<categoryId>`,
`compare_change`, `compare_retry`

`stats_parts_toggle`, `stats_parts_list`, `stats_part_<expenseId>`, `stats_parts_more`, `stats_parts_total`,
`stats_parts_share`, `stats_parts_paid`, `stats_parts_rounding`

## Acceptance flow
Group "Tokyo trip" with A (home USD), B and C:
1. A adds "Dinner" $90.00 food, paid by A, equal split → Summary: total $90.00, "1 expense";
   A Paid $90.00 · Share $30.00 +$60.00; B and C Share $30.00 -$30.00; Food & Drink $90.00 100%.
2. B adds "Taxi" ¥3000 transport (saved rate 0.0065), split A and B → total $109.50; B Paid
   $19.50 · Share $39.75 -$20.25; Transport $19.50 18%.
3. A settles up with C ($30.00) → nothing in the summary changes.
4. A adds a pending ¥12000 "Car rental" → nothing counted changes; "1 pending expense isn't
   counted yet." shows. Finalizing it adds it to the totals and the note goes away.
5. Switch to "This month" → only this month's expenses; an older expense drops out.
6. Change home currency to JPY in Settings → every amount re-renders in yen with no decimals.
7. Remove C from the group → C's row reads "Former member" and still shows their share.
8. Stats: with "Dinner" and "Taxi" from steps 1-2 → "Spent the most: A, B $39.75", "Spent the least:
   C $30.00", "Paid the most: A $90.00", "Biggest expense: Dinner $90.00", "$36.50 per person", and no
   "Spent the most" while only the equally split Dinner exists. Tapping Biggest expense opens Dinner.
9. Custom: From and To on the day of an expense → it counts; From set to the day after → To moves
   along and "No spending in this period." shows.
10. Share as a picture: the preview shows A by name, not "You". Show names off → the people rows go; Show
    amounts off → no money anywhere in the picture. Share → the system sheet has the same picture.
11. Compare: with a second group "Osaka" holding one $20.00 food expense, compare Tokyo trip with it → both
    totals, "Tokyo trip spent $89.50 more.", and Food & Drink with an amount on both sides. Archive Osaka →
    it is still offered, under Archived.
12. How is this calculated, as A after steps 1-2 → Taxi first ("B paid", ¥3000, $19.50, Your share $9.75), then
    Dinner ($90.00, Your share $30.00); Total spent $109.50, Your share $39.75, You paid $90.00, no rounding
    note. Tapping Dinner opens it. The pending "Car rental" and the settle-up are not in the list.

## Fixtures
`shared/fixtures/groupSummary.json`, function `SpendingSummary.compute(expenses, shares, members,
since, toHome)`. Each expense carries `homeRate` (home units per unit of its currency), so the
test's converter is `amount × homeRate`. `expected.parts` is `SpendingSummary.parts` for user a (rule 31).
`shared/fixtures/groupStats.json`, function `GroupStats.compute`, for rules 8-20: the time zone decides the days.

## Open questions
None.

## Parity checklist
- [ ] iOS implemented, unit tests pass (CI), acceptance flow on simulator
- [ ] Android implemented, unit tests pass (CI), acceptance flow on emulator
- [ ] Screenshots of both attached to the PR
- [x] Stats (Beta 8) on iOS: fixture tests, acceptance steps 8-9 (simulator, 2026-12-28)
- [x] Stats (Beta 8) on Android: fixture tests, acceptance steps 8-9 (emulator, 2026-12-28)
- [x] Share as a picture on iOS: unit tests, acceptance step 10 (simulator, 2026-12-28)
- [x] Share as a picture on Android: unit tests, acceptance step 10 (emulator, 2026-12-28)
- [x] Compare two groups on iOS: unit tests, acceptance step 11 (simulator, 2027-01-02)
- [x] Compare two groups on Android: unit tests, acceptance step 11 (emulator, 2027-01-02)
- [x] How is this calculated on iOS: fixture tests, acceptance step 12 (simulator, 2027-01-02)
- [x] How is this calculated on Android: fixture tests, acceptance step 12 (emulator, 2027-01-02)
- [x] Spec updated with anything learned
