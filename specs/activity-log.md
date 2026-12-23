# Group activity log

Status: DRAFT (2026-12-15). Owner asked for it for Beta 6 (idea 5: "shows who added, edited or
settled what"). Decisions below marked *(proposed)* are defaults chosen while building; change
them here first if the owner disagrees.
Legacy reference: none (new)

## Purpose
Each group gets an **Activity** list: who added, edited, deleted, finalized or settled what, and
when. It answers "who changed the dinner to $80?" and "where did that expense go?" without
asking around.

## Screens & states
- **Group detail**: a toolbar icon button labelled "Activity" (`group_activity_button`; iOS
  `clock.arrow.circlepath`, Android `Icons.Filled.List`), shown in every group, direct (friend)
  groups included.
- **Activity sheet** (`group_activity_screen`): title "Activity", a "Done" button
  (`group_activity_done`), the list newest first.
  - **Loading:** spinner.
  - **Empty:** "No activity yet" (`group_activity_empty`).
  - **Error:** "Couldn't load activity." and "Try again" (`group_activity_error`,
    `group_activity_retry`). A failed "Load more" keeps the list and shows the same message
    under it, with "Try again" retrying the page.
  - **List** (`group_activity_list`): one row per entry (`group_activity_row_<id>`): an icon by
    action, the sentence (rule 4), detail lines for edits (rule 5), and the relative time with
    the existing strings ("just now", "{1} min ago", "{1} h ago", "{1} d ago", then the localized
    medium date, exactly as comments show it).
  - **Paging:** 50 entries per page. When a page comes back full, a "Load more" button
    (`group_activity_load_more`) ends the list and loads the next 50 older ones.
  - The sheet loads each time it opens; it is not live and has no pull to refresh (in a sheet the
    pull gesture closes the sheet on Android).

## Behavior
1. **Who can read:** accepted members of the group, the whole history (also what happened
   before they joined). Nobody can write, edit or delete entries from the apps; only the expense
   RPCs write them.
2. **What is logged** (one entry per action, written in the same transaction as the change):
   | Action | Written by | Entry |
   | --- | --- | --- |
   | Add expense / settlement | `create_expense_with_splits` | `added` |
   | Edit | `update_expense_with_splits` | `edited`, only if something changed (rule 5) |
   | Finalize a pending expense | `finalize_expense` | `finalized` |
   | Delete | `delete_expense` | `deleted` |
   | Repeating expense created by the daily job | `process_recurring_expenses` | `added`, no actor, `is_recurring` |
   Comments, chat messages, members joining or leaving and group edits are not logged in this
   slice. Deleting a group deletes its log (cascade).
3. **Never blocks:** a failure while writing the log entry never blocks the expense change
   (same rule as notifications). *(proposed)*
4. **Sentences.** {actor}, {payer}, {recipient} are first names (first word of
   `profiles.full_name`); a missing profile or exactly "Deleted user" shows the localized
   "Deleted user"; another blank name shows "Unknown member" (same rule as comments); no id at
   all (an old row with neither creator nor payer) shows "Someone". The current
   user is shown by first name too (the Japanese templates add さん, so "You" would read wrong).
   Money is `Money.format(amount, currency)` ("$60.00", "¥12000": no thousands separators; no `≈`
   prefix, the pending sentence says "about").
   An unsupported currency code shows `<amount> <CODE>`.
   - Expense added: `{actor} added "{desc}" ({money})`
   - Pending expense added: `{actor} added "{desc}" (pending, about {money})`
   - Repeating expense: `Repeating expense "{desc}" was added ({money})`
   - Edited: `{actor} edited "{desc}"` (the description after the edit)
   - Deleted: `{actor} deleted "{desc}" ({money})`
   - Finalized: `{actor} finalized "{desc}" at {money} (quoted {old money})`; without the
     "(quoted …)" part when both amounts are equal.
   - Settlement added, actor is the payer: `{payer} paid {recipient} {money}`
   - Settlement added by someone else: `{actor} recorded that {payer} paid {recipient} {money}`
   - Settlement edited: `{actor} edited a payment: {payer} paid {recipient} {money}`
   - Settlement deleted: `{actor} deleted a payment: {payer} paid {recipient} {money}`
   A settlement is `category = 'settlement'` or a description starting with "💸" (legacy), as
   everywhere else. Its payer is `paid_by`; its recipient is the person with the largest share
   (a settlement has exactly one).
5. **Edit details.** `changes` lists what the edit changed, in this order, one detail line each:
   - `amount` or `currency`: `Amount: {old money} → {new money}`
   - `description`: `Renamed from "{old desc}"`
   - `payer`: `Payer changed`
   - `split`: `Split changed` (any person's share added, removed or different)
   - `category`: `Category changed`
   - `receipt`: `Receipt changed`
   - `note`: `Note changed` (never the text; `expense-notes.md`)
   Saving an edit that changes none of these writes no entry.
6. **Icons** (iOS / Android, material-icons-core only): added `plus.circle` / `Add`; edited
   `pencil` / `Edit`; deleted `trash` / `Delete`; finalized `checkmark.seal` / `CheckCircle`;
   any settlement `banknote` / `Send`. Deleted rows are tinted danger, settlements success.
7. **Backfill** *(proposed)*: the migration writes one `added` entry per existing expense, dated
   at its `created_at`, by `created_by` (or the payer for rows older than `created_by`), with the
   expense as it is now; finalized pending expenses also get their `finalized` entry (added with
   the quote, finalized with the final amount). Edits and deletes from before the migration are
   not known and don't appear.
8. **Tapping a row:** nothing in this slice.
9. **Offline / network error:** the error state above; nothing is cached.

## Data
Migration `supabase/migrations/20261215180000_group_activity.sql`; test
`supabase/tests/group_activity_test.sql`.

**Table `public.group_activity`**
- `id` bigint identity, primary key (newest = highest id; paging key)
- `group_id` uuid not null -> `groups(id)` on delete cascade
- `expense_id` bigint null, no FK (the expense may be gone)
- `actor_id` uuid null -> `profiles(id)` (FK `group_activity_actor_id_fkey`); null for the
  daily recurring job
- `action` text not null, check in (`added`, `edited`, `deleted`, `finalized`)
- `is_settlement` boolean not null default false
- `is_pending` boolean not null default false (true on `added` of a pending expense)
- `is_recurring` boolean not null default false
- `description` text (after the action; for `deleted`, at deletion)
- `amount` numeric not null, `currency` text not null (after the action)
- `old_amount` numeric, `old_currency` text (`edited` when amount or currency changed;
  `finalized`: the quote)
- `old_description` text (`edited` when renamed)
- `payer_id` uuid -> `profiles(id)` (FK `group_activity_payer_id_fkey`)
- `recipient_id` uuid -> `profiles(id)` (FK `group_activity_recipient_id_fkey`; settlements)
- `changes` text[] not null default '{}' (`edited` only, values from rule 5)
- `created_at` timestamptz not null default now()
- Index `(group_id, id desc)`; indexes on `actor_id`, `payer_id`, `recipient_id` (FK covering).

**RLS (enabled):** select `_is_group_member(group_id, auth.uid())`. Grants: anon none;
authenticated select only. Writes come from `_log_expense_activity(...)` (security definer,
EXECUTE revoked from public / anon / authenticated), called by the five functions in rule 2.

**Client call (PostgREST)**
```
from("group_activity")
  .select("id, action, expense_id, is_settlement, is_pending, is_recurring, description, amount::text, currency, old_amount::text, old_currency, old_description, changes, created_at, actor_id, payer_id, recipient_id, actor:profiles!group_activity_actor_id_fkey(full_name), payer:profiles!group_activity_payer_id_fkey(full_name), recipient:profiles!group_activity_recipient_id_fkey(full_name)")
  .eq("group_id", <groupId>)
  [.lt("id", <smallest id shown>)]      -- Load more
  .order("id", ascending: false)
  .limit(50)
```
`amount::text` arrives as a string (`"12.50"`); parse it to `Decimal` / `BigDecimal`, never a
floating type. An embed is null when the id is null or the profile row is missing.

## Accessibility IDs
- `group_activity_button` — toolbar button on group detail
- `group_activity_screen` — the sheet
- `group_activity_done` — Done
- `group_activity_list` — the list
- `group_activity_row_<id>` — one entry
- `group_activity_empty` — "No activity yet"
- `group_activity_error` — load error message
- `group_activity_retry` — "Try again"
- `group_activity_load_more` — "Load more"

## Strings
New keys in `shared/i18n/strings.json` (ja, zh-Hans, zh-Hant Taiwan):

| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| Activity | アクティビティ | 动态 | 動態 |
| No activity yet | まだアクティビティはありません | 还没有动态 | 還沒有動態 |
| Couldn't load activity. | アクティビティを読み込めませんでした。 | 无法加载动态。 | 無法載入動態。 |
| Load more | さらに読み込む | 加载更多 | 載入更多 |
| {1} added "{2}" ({3}) | {1}さんが「{2}」を追加しました（{3}） | {1} 添加了“{2}”（{3}） | {1} 新增了「{2}」（{3}） |
| {1} added "{2}" (pending, about {3}) | {1}さんが「{2}」を追加しました（未確定、約{3}） | {1} 添加了“{2}”（待定，约 {3}） | {1} 新增了「{2}」（待定，約 {3}） |
| Repeating expense "{1}" was added ({2}) | 定期的な支出「{1}」が追加されました（{2}） | 已添加定期支出“{1}”（{2}） | 已新增定期支出「{1}」（{2}） |
| {1} edited "{2}" | {1}さんが「{2}」を編集しました | {1} 编辑了“{2}” | {1} 編輯了「{2}」 |
| {1} deleted "{2}" ({3}) | {1}さんが「{2}」を削除しました（{3}） | {1} 删除了“{2}”（{3}） | {1} 刪除了「{2}」（{3}） |
| {1} finalized "{2}" at {3} | {1}さんが「{2}」を{3}で確定しました | {1} 将“{2}”确定为 {3} | {1} 將「{2}」確定為 {3} |
| {1} finalized "{2}" at {3} (quoted {4}) | {1}さんが「{2}」を{3}で確定しました（見積もり{4}） | {1} 将“{2}”确定为 {3}（报价 {4}） | {1} 將「{2}」確定為 {3}（報價 {4}） |
| {1} paid {2} {3} | {1}さんが{2}さんに{3}を支払いました | {1} 向 {2} 支付了 {3} | {1} 付給 {2} {3} |
| {1} recorded that {2} paid {3} {4} | {1}さんが記録：{2}さんが{3}さんに{4}を支払いました | {1} 记录了：{2} 向 {3} 支付了 {4} | {1} 記錄了：{2} 付給 {3} {4} |
| {1} edited a payment: {2} paid {3} {4} | {1}さんが支払いを編集しました：{2}さんが{3}さんに{4} | {1} 编辑了一笔付款：{2} 向 {3} 支付了 {4} | {1} 編輯了一筆付款：{2} 付給 {3} {4} |
| {1} deleted a payment: {2} paid {3} {4} | {1}さんが支払いを削除しました：{2}さんが{3}さんに{4} | {1} 删除了一笔付款：{2} 向 {3} 支付了 {4} | {1} 刪除了一筆付款：{2} 付給 {3} {4} |
| Amount: {1} → {2} | 金額：{1} → {2} | 金额：{1} → {2} | 金額：{1} → {2} |
| Renamed from "{1}" | 「{1}」から名前を変更 | 原名称“{1}” | 原名稱「{1}」 |
| Payer changed | 支払った人を変更 | 付款人已更改 | 付款人已變更 |
| Split changed | 割り勘を変更 | 分摊已更改 | 分攤已變更 |
| Category changed | カテゴリーを変更 | 类别已更改 | 類別已變更 |
| Receipt changed | レシートを変更 | 收据已更改 | 收據已變更 |

Already in `strings.json` (reuse): "Done", "Try again", "Deleted user", "Unknown member", "Someone",
"just now", "{1} min ago", "{1} h ago", "{1} d ago".

## Acceptance flow
Two accounts A and B in group G (A owner), USD unless noted.
1. A opens G → toolbar "Activity" → the sheet lists the backfilled history (one "added" per
   existing expense), newest first.
2. A adds "Dinner" $60, split equally → Activity's top row: "A added "Dinner" ($60.00)", "just now".
3. A edits Dinner to $80 and renames it "Team dinner" → top row: "A edited "Team dinner"" with
   "Amount: $60.00 → $80.00", "Renamed from "Dinner"" and, with an equal split, "Split changed"
   (each share went from $30 to $40). Saving again unchanged adds nothing.
4. B settles up with A for $40 → "B paid A $40.00" (banknote icon).
5. A deletes "Team dinner" → "A deleted "Team dinner" ($80.00)".
6. A adds a pending ¥12000 expense "Car rental", then finalizes it at ¥13201 →
   "A added "Car rental" (pending, about ¥12000)" then
   "A finalized "Car rental" at ¥13201 (quoted ¥12000)".
7. On B's phone the same entries show with the same text (B sees "A …").
8. A group with more than 50 entries shows "Load more"; tapping it appends older entries, no
   duplicates; the last page has no button.
9. Switch the app to 日本語 → the sentences, detail lines and times are Japanese.
10. Airplane mode → open Activity → "Couldn't load activity." + "Try again".
11. Someone outside G (direct REST call) reads no rows; an authenticated insert into
    `group_activity` is refused.

## Fixtures
None (no money math). Each platform unit-tests the sentence builder: every action, settlement
variants, finalized with equal / different amounts, edit detail lines, name fallbacks, an
unsupported currency.

## Open questions
Non-blocking:
- Tap a row to open its expense (needs the expense sheet outside group detail).
- Log member joins / leaves / removals and group renames.
- Realtime updates while the sheet is open.

## Parity checklist
- [x] Backend: migration + `schema.sql` + SQL test (local run passes 2026-12-15); applied to live 2026-12-16 (owner approved; backfill wrote 161 entries)
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-16; step 8 Load more and step 10 offline not run)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-16; step 8 Load more not run)
- [ ] Screenshots of both attached to the PR (saved on the owner's Mac: Xpenzes-activity-log/test-reports/2026-12-16-0047/)
- [x] Strings added to `shared/i18n/strings.json` (iOS catalog + Android strings.xml regenerated)
- [x] Spec updated with anything learned (edit example also shows "Split changed")
