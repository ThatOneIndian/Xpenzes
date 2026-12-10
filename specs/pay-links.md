# Pay links ("How to pay me")

Status: REVIEWED (owner decisions 2026-12-09)
Legacy reference: none

## Purpose
Each person lists how they like to be paid (Venmo, Cash App, PayPal.me). When someone settles up with
them, Settle Up offers those options so the debtor can open the payment app with the amount filled in
where the app allows it, then record the settlement as usual. Xpenzes never holds, moves or
processes money and never asks for bank details: it stores only a public username and links out.

## Screens & states
**Settings -> Account -> "How to pay me"** (`pay_methods_button`, a row in the Settings list near
Profile) opens `pay_methods_screen`:
- A fixed note at the top (`pay_methods_bank_note`): "Xpenzes never asks for bank details. We only
  store your public username and link to the app."
- **Loading**: spinner. **Error**: "Couldn't load your payment methods." (`pay_methods_error_text`)
  with "Try again" (`pay_methods_retry`).
- **Empty**: "No payment methods yet. Add one so people in your groups can pay you."
  (`pay_methods_empty_text`).
- **List**: one row per method in sort order (`pay_method_row_<kind>`): the brand name (Venmo, Cash
  App, PayPal) and the handle as `displayHandle` (rule 4). Tapping the row edits it. Each row has
  Remove (`pay_method_delete_<kind>`), Move up (`pay_method_move_up_<kind>`, disabled on the first
  row) and Move down (`pay_method_move_down_<kind>`, disabled on the last). Same buttons on both
  platforms, no drag.
- **Add** (`pay_method_add`): hidden once all three kinds exist. Opens the editor.
- **Editor** (`pay_method_editor`, sheet): when adding, a kind picker of the kinds not yet used
  (`pay_method_kind_venmo`, `pay_method_kind_cashapp`, `pay_method_kind_paypal`; the first free kind
  is preselected); when editing, the kind is fixed (shown, not pickable). A handle field
  (`pay_method_handle_field`, placeholder per kind: "Venmo username", "Cash App $cashtag", "PayPal.me
  link name"; ASCII keyboard, no autocorrect, no auto-capitalization), an inline error
  (`pay_method_error_text`), Save (`pay_method_save`) and Cancel (`pay_method_cancel`).
- **Remove confirm** (`pay_method_delete_confirm`): "Remove {1}?" / "People in your groups won't see it
  in Settle Up any more." with Remove and Cancel.

**Settle Up sheet** (`settle-up.md`), only when the signed-in user is the debtor: section
"Pay {1} with" (`settle_pay_with_section`, {1} = the creditor's first name) under the amount field.
- **Loading**: a small spinner row (`settle_pay_loading`).
- **List**: per method in the creditor's sort order, an "Open {1}" button (`settle_pay_with_<kind>`)
  next to a copy button (`settle_copy_handle_<kind>`) that shows the handle as `displayHandle`. When
  the link cannot carry the amount (rule 12) a small line under the button explains why
  (`settle_pay_amount_note_<kind>`).
- **Empty**: "{1} hasn't added payment methods yet" (`settle_pay_empty_text`).
- **Error**: "Couldn't load payment options." (`settle_pay_error_text`); everything else on the sheet
  works as before.
- **After a link was opened**: "Paid {1}? Record it below so your balance updates."
  (`settle_paid_prompt`, {1} = first name) appears under the section until the sheet closes.

**Profile card** (`member_card`, sheet): in Group detail's Members list every accepted member other
than the signed-in user gets a small button (`member_card_button_<userId>`, lowercase UUID,
accessibility label "How {1} likes to be paid"); not shown for yourself or for the "Deleted user"
member. The sheet shows the member's full name (`member_card_name`), the header "How {1} likes to be
paid", and per method a row with "Open {1}" (`member_card_pay_<kind>`, opens the profile link with no
amount and no note) and a copy button (`member_card_copy_<kind>`). Empty: "{1} hasn't added payment
methods yet" (`member_card_empty_text`). Error: "Couldn't load payment options."
(`member_card_error_text`). Done button (`member_card_done`). Existing Members-row behaviour (remove
member, friend controls) is unchanged; `group-detail.md` only needs a pointer to this card.

## Behavior
1. **Kinds.** `venmo`, `cashapp`, `paypal`. Fixed list, one method per kind per user. Zelle and PayPay
   are not in v1. Taiwan (LINE Pay Money, JKOPAY) is deferred until testers say which app they use
   (Open questions).
2. **No bank data, ever.** No bank account, routing, card or bank-code field or column exists in the
   UI, the schema or the RPC, not even optional. The note in `pay_methods_bank_note` is always shown on
   the screen.
3. **Handle normalization and validation** (identical in iOS, Android, the database check and
   `shared/fixtures/payLinks.json` `handles`). On save the typed text is:
   1. trimmed of ASCII whitespace (U+0009-U+000D, U+0020);
   2. stripped of ONE leading `@` (Venmo) or `$` (Cash App); PayPal strips nothing;
   3. checked in this order, the first failure is the error key: `empty` (nothing left),
      `invalid_characters` (any character outside the allowed set), `too_long`, `too_short`,
      `needs_letter`.

   | Kind | Allowed characters | Length | Extra | Stored regex (server check) |
   | --- | --- | --- | --- | --- |
   | venmo | A-Z a-z 0-9 `_` `-` | 5-30 | none | `^[A-Za-z0-9_-]{5,30}$` |
   | cashapp | A-Z a-z 0-9 | 1-20 | at least one letter | `^[A-Za-z0-9]{1,20}$` and `[A-Za-z]` |
   | paypal | A-Z a-z 0-9 | 1-20 | none | `^[A-Za-z0-9]{1,20}$` |

   ASCII only: `é`, full-width letters, Japanese text, spaces, `.`, `/`, a second `@` or `$` are all
   `invalid_characters`. The stored value has no sigil and keeps the typed case. The server
   (`_payment_handle_ok`) checks the stored value only, so the clients must normalize first. Error
   texts: `empty` "Enter a username."; `invalid_characters` "Use only letters and numbers." (Venmo:
   "Use only letters, numbers, - and _."); `too_short` "Must be at least {1} characters." ({1} = 5);
   `too_long` "Can be at most {1} characters." ({1} = 30 or 20); `needs_letter` "Must include at least
   one letter." The error shows under the field after Save is tapped and clears when the text changes.
4. **Display text** (`displayHandle`, also what the copy buttons copy): Venmo `@<handle>`, Cash App
   `$<handle>`, PayPal `paypal.me/<handle>`. The brand names are not translated.
5. **Order.** Methods are listed by `sort_order`, then `kind`. A new method gets `sort_order` = the
   highest existing `sort_order` + 1, or 0 when there are none (appended; a removal leaves a gap,
   so the count of rows would collide); ties in `sort_order` fall back to the kind code
   (`cashapp` < `paypal` < `venmo`, as the RPC orders). Move up / down swaps the row with its neighbour, then the
   client writes `sort_order = 0..n-1` for the rows whose value changed (updates, optimistic, reverted
   on failure with "Something went wrong. Please try again."). Order is per user and is the order
   others see.
6. **Save / edit / remove** go straight to the table `payment_methods` (own rows, RLS), never through
   a server function: add = insert `(kind, handle, sort_order)`; edit = update `handle`; remove =
   delete. `user_id` is never sent (the column default is `auth.uid()` and clients have no privilege on
   it). A duplicate kind (added on another device meanwhile, SQLSTATE 23505) or any other failure shows
   "Something went wrong. Please try again." (a system alert with OK) and reloads the list.
7. **Who can see a method.** Only the owner (direct select, RLS) and people who share at least one
   group with the owner, both accepted members (RPC `get_payment_methods`, Data). Pending invitees,
   former members, strangers and signed-out callers get an empty list; deleted accounts have none. A
   method is never shown in search, friends, notifications or anywhere other than the three places
   in Screens & states.
8. **Loading others' methods.** Settle Up (debtor only) and the profile card call
   `get_payment_methods(<other user id>)` each time the sheet opens. No caching across sessions.
9. **Opening a link.** Only `https` links are used (no `venmo://` or other custom schemes): the
   system opens the payment app if it is installed (universal / app links), else the web page. iOS
   `UIApplication.open`, Android `ACTION_VIEW`. Opening a link records nothing in Xpenzes.
10. **Settle Up section** is shown only when the signed-in user is the debtor of the pair being
    settled (never to the creditor, never when viewing someone else's debt). Amount used = the
    value currently in the settle amount field when it is a valid positive amount no larger than
    the debt (parsed and rounded to the currency's decimals as in `settle-up.md` rule 3; strictly `<=` here, without the one-minor-unit slack rule 4
    allows when recording); otherwise the full debt. It is read when a button is tapped,
    so typing a different amount changes the next link. Currency = the debt's currency, USD for a
    mixed-currency debt (whose amount is already USD, `settle-up.md` rule 4). The group name for the
    note is the group's name.
11. **Amount format** (`formatAmount`): from `Decimal` / `BigDecimal`, never Double/Float; the
    currency's decimals (JPY and TWD 0; USD, EUR, GBP 2), `.` as decimal separator, no grouping, no
    symbol, rounded HALF_UP if more decimals are given (which should not happen). `12.5` USD ->
    `12.50`; `1200.5` JPY -> `1201`.
12. **Links per kind** (`buildPayLink(kind, handle, amount, currency, groupName, context)`, see
    Sources for why). `H` = the stored handle (ASCII only, no encoding needed), `A` = `formatAmount`,
    `N` = `percentEncode(noteText)`:

    | Kind | context `settle` | context `card` |
    | --- | --- | --- |
    | venmo | USD: `https://venmo.com/H?txn=pay&amount=A&note=N`, amount prefilled. Any other currency: `https://venmo.com/H?txn=pay&note=N`, amount not prefilled, reason `usd_only` | `https://venmo.com/H` |
    | cashapp | always `https://cash.app/$H` (no amount, no note), reason `not_supported` | `https://cash.app/$H` |
    | paypal | USD, EUR, GBP, JPY, TWD: `https://paypal.me/H/A<CUR>` (e.g. `/30.00USD`, `/1200JPY`), amount prefilled; no note (PayPal.Me documents none) | `https://paypal.me/H` |

    `amountPrefilled` is true only when the link carries the amount. `amountNote` is `null`,
    `usd_only` or `not_supported`. PayPal supports all five app currencies; adding an app currency
    means deciding its PayPal behaviour here first. The `card` context never carries an amount or a
    note, whatever the currency.
13. **Why-not line.** When `amountPrefilled` is false in `settle` context, the section shows under
    that button: `usd_only` -> "Venmo only takes USD: enter {1} yourself"; `not_supported` ->
    "Cash App can't take an amount from a link: enter {1} yourself"; {1} = the amount used, formatted
    with the currency symbol like the rest of the app (`Money.format`: e.g. "¥1200", "$30.00"; no grouping, like the reminder text).
14. **Note text** (`noteText(groupName)`): trim ASCII whitespace from the group name, collapse each
    run of ASCII whitespace (U+0009-U+000D, U+0020) to one space; `"Xpenzes: " + name`, or just
    `Xpenzes` when the name is empty; cut to at most 100 Unicode code points (never splitting one).
    Only Venmo carries a note. The note is not localized.
15. **Percent-encoding** (`percentEncode`): encode the UTF-8 bytes of the text; keep only RFC 3986
    unreserved characters `A-Z a-z 0-9 - . _ ~`; everything else, including space, `&`, `#`, `?`, `+`,
    `=`, `/`, `%`, `:` and non-ASCII, becomes `%XX` with uppercase hex (a space is `%20`, never `+`).
    The same encoder on both platforms, written by hand or with a strict allowed set, never a
    platform URL-query default. URLs are built from parts, never by interpolating user text into a
    format string. `shared/fixtures/payLinks.json` `encoding` pins it.
16. **After opening.** Once any pay button was tapped in this sheet visit, show `settle_paid_prompt`
    ("Paid {1}? Record it below so your balance updates."). Recording stays the existing Settle Up
    flow (`settle-up.md`); there is no "I paid" shortcut and nothing is recorded automatically.
17. **Copy** puts `displayHandle` on the clipboard and shows "Copied" (toast on Android, inline label
    or toast on iOS, reusing the app's existing "Copied" string).
18. **Account deletion.** `delete_my_account` anonymizes the profile and does not delete it, so the
    foreign key's cascade alone would not remove the rows. The migration adds a trigger on `profiles`
    that deletes the user's payment methods when the profile becomes "Deleted user" with no username,
    and the RPC skips deleted accounts anyway. The foreign key still cascades if a profile is ever
    really deleted.
19. **User text is data.** Handles and group names are never interpolated into SQL, format strings or
    URLs except through `percentEncode` / the validated ASCII handle; the RPC takes one uuid.
20. **Offline / errors.** Own list: error state with "Try again". Others' lists: the small error text,
    the rest of the sheet keeps working. Saves, moves and removals show the generic error and reload.

## Data
Migration `supabase/migrations/20261210120000_payment_methods.sql`; test
`supabase/tests/payment_methods_test.sql`.

**Table `public.payment_methods`**
- `id` uuid pk (`gen_random_uuid()`); `user_id` uuid not null default `auth.uid()` -> `profiles(id)`
  on delete cascade; `kind` text not null (check `payment_methods_kind_valid`: venmo, cashapp,
  paypal); `handle` text not null; `sort_order` int not null default 0 (check >= 0); `created_at`,
  `updated_at` timestamptz not null default `now()`.
- Unique `(user_id, kind)`; check `payment_methods_handle_valid` = `public._payment_handle_ok(kind,
  handle)` (immutable, ASCII regexes of rule 3, `set search_path = ''`).
- BEFORE UPDATE trigger stamps `updated_at` and keeps `id`, `user_id`, `created_at`.
- No bank-like columns (the test asserts it).

**RLS (enabled)**: select / insert / update / delete only where `user_id = (select auth.uid())`.
Grants: anon none; authenticated select and delete; insert `(kind, handle, sort_order)`; update
`(handle, sort_order)` only, so `user_id`, `kind` and `created_at` cannot be written by a client.
No policy lets anyone read another user's rows.

**RPC `get_payment_methods(target uuid)`** returns `(kind text, handle text, sort_order int)`,
security definer, stable, `set search_path = ''`, ordered by `sort_order, kind`. Rows only when the
caller is signed in, the target's account is not deleted, and `target = auth.uid()` or the target has
an accepted membership in a group where `_is_group_member(group, auth.uid())` is true. EXECUTE
revoked from public and anon, granted to authenticated. Direct "You & X" groups count.

**Account deletion**: rule 18 (trigger `profiles_clear_payment_methods`). Note: the live
`delete_my_account` and `supabase/schema.sql` differ today only because the unapplied
`notification-language` migration also redefines it; this feature does not redefine it.

## Accessibility IDs
Settings and list: `pay_methods_button`, `pay_methods_screen`, `pay_methods_bank_note`,
`pay_methods_empty_text`, `pay_methods_error_text`, `pay_methods_retry`, `pay_method_row_<kind>`,
`pay_method_delete_<kind>`, `pay_method_delete_confirm`, `pay_method_move_up_<kind>`,
`pay_method_move_down_<kind>`, `pay_method_add`.
Editor: `pay_method_editor`, `pay_method_kind_<kind>`, `pay_method_handle_field`,
`pay_method_error_text`, `pay_method_save`, `pay_method_cancel`.
Settle Up: `settle_pay_with_section`, `settle_pay_loading`, `settle_pay_with_<kind>`,
`settle_copy_handle_<kind>`, `settle_pay_amount_note_<kind>`, `settle_pay_empty_text`,
`settle_pay_error_text`, `settle_paid_prompt`.
Profile card: `member_card_button_<userId>`, `member_card`, `member_card_name`,
`member_card_pay_<kind>`, `member_card_copy_<kind>`, `member_card_empty_text`, `member_card_loading` (spinner), `pay_methods_loading` (How to pay me spinner),
`member_card_error_text`, `member_card_done`.
`<kind>` is `venmo`, `cashapp` or `paypal`; `<userId>` is a lowercase UUID.

## Acceptance flow
Users A (creditor) and B (debtor) share the group "Tokyo Trip"; B owes A $30.00.
1. A: Settings -> How to pay me. The bank note shows and the list is empty. Add Venmo with
   `@Alice-V1` -> row "Venmo @Alice-V1". Add Cash App with `$AliceCash`, then PayPal with
   `AlicePP` -> `pay_method_add` disappears. Order: Venmo, Cash App, PayPal.
2. A: try Venmo `abcd` -> "Must be at least 5 characters."; Cash App `12345` -> "Must include at
   least one letter."; PayPal `alice-pp` -> "Use only letters and numbers."; empty -> "Enter a
   username." Nothing is saved.
3. A: move PayPal up once -> Venmo, PayPal, Cash App. Remove it again with the confirm, add it back.
4. B: opens Tokyo Trip -> Settle Up on the debt to A. "Pay Alice with" shows in A's order with an
   Open and a Copy button each.
5. B taps Venmo -> opens `https://venmo.com/Alice-V1?txn=pay&amount=30.00&note=Xpenzes%3A%20Tokyo%20Trip`.
   "Paid Alice? Record it below so your balance updates." appears. Nothing is recorded yet.
6. B taps Cash App -> `https://cash.app/$AliceCash`; the line "Cash App can't take an amount from a
   link: enter $30.00 yourself" is under it. PayPal -> `https://paypal.me/AlicePP/30.00USD`.
7. B types 12.5 in the amount field, taps Venmo -> `...&amount=12.50&...`; PayPal -> `/12.50USD`.
   Types 40 (over the debt): the links use the full debt, 30.00.
8. B taps Copy on Venmo -> "Copied", clipboard `@Alice-V1`.
9. B records the payment with the normal Settle Up flow -> debt gone (unchanged behaviour).
10. A opens Settle Up on a debt to A: no "Pay ... with" section (A is the creditor).
11. A removes all methods. B opens Settle Up on a new debt to A: "Alice hasn't added payment methods
    yet".
12. Group in JPY, B owes A ¥1200: Venmo shows "Venmo only takes USD: enter ¥1200 yourself" and opens
    `https://venmo.com/Alice-V1?txn=pay&note=Xpenzes%3A%20<group>`; PayPal opens
    `https://paypal.me/AlicePP/1200JPY`.
13. B: Group detail -> Members -> A's card button -> sheet with "How Alice likes to be paid": Open
    opens `https://venmo.com/Alice-V1` (no amount, no note); Copy works. No card button on B's own
    row.
14. C is not in any group with A: C cannot see A's methods anywhere (RPC returns nothing).
15. A deletes the account (throwaway) -> the payment_methods rows are gone.

## Fixtures
`shared/fixtures/payLinks.json`, passed by both platforms (and checked in `PayLinksFixtureTests` /
the Android equivalent): `handles` (normalizeHandle + validation, at least 18 cases per kind),
`display`, `encoding`, `amounts` (formatAmount), `notes` (noteText), `links` (buildPayLink: every
kind, USD / JPY / TWD / EUR / GBP, mismatches, notes with spaces, emoji, `& # ? + = / %`, Japanese,
Chinese, empty and whitespace-only group names, newline, a 120-letter name, and the `card` context).
SQL: `supabase/tests/payment_methods_test.sql` (RLS, RPC, constraints, cascade; run in a
transaction that rolls back).

## Strings
New English keys (keys are the English text, `{1}` = argument), with ja, zh-Hans and zh-Hant
(Taiwan). Existing keys reused unchanged: "Copied", "Cancel", "Save", "Remove", "Edit", "Done",
"Try again", "Something went wrong. Please try again.". Brand names (Venmo, Cash App, PayPal) are not
translated. Machine-translated; the owner reviews them in `review.csv` like the other languages.
The same table as JSON for `shared/i18n/strings.json` was handed to the lead.

| English (key) | ja | zh-Hans | zh-Hant (TW) | Used for |
| --- | --- | --- | --- | --- |
| How to pay me | 支払い方法 | 如何向我付款 | 如何向我付款 | Settings row and screen title |
| Xpenzes never asks for bank details. We only store your public username and link to the app. | Xpenzes は銀行情報を一切求めません。公開ユーザー名のみを保存し、アプリへのリンクを表示します。 | Xpenzes 绝不会索取银行信息。我们只保存你的公开用户名，并链接到对应的应用。 | Xpenzes 絕不會索取銀行資訊。我們只儲存你的公開使用者名稱，並連結到對應的 App。 | `pay_methods_bank_note` |
| No payment methods yet. Add one so people in your groups can pay you. | 支払い方法はまだありません。追加すると、グループのメンバーが支払えるようになります。 | 还没有收款方式。添加后，群组里的人就能向你付款。 | 還沒有收款方式。新增後，群組中的人就能向你付款。 | `pay_methods_empty_text` |
| Add payment method | 支払い方法を追加 | 添加收款方式 | 新增收款方式 | `pay_method_add`, editor title (add) |
| Venmo username | Venmo ユーザー名 | Venmo 用户名 | Venmo 使用者名稱 | editor field label/placeholder, Venmo |
| Cash App $cashtag | Cash App の $cashtag | Cash App 的 $cashtag | Cash App 的 $cashtag | editor field label/placeholder, Cash App |
| PayPal.me link name | PayPal.me のリンク名 | PayPal.me 链接名称 | PayPal.me 連結名稱 | editor field label/placeholder, PayPal |
| Move up | 上へ移動 | 上移 | 上移 | `pay_method_move_up_<kind>` accessibility label |
| Move down | 下へ移動 | 下移 | 下移 | `pay_method_move_down_<kind>` accessibility label |
| Remove {1}? | {1}を削除しますか？ | 要移除 {1} 吗？ | 要移除 {1} 嗎？ | delete confirm title ({1} = Venmo / Cash App / PayPal) |
| People in your groups won't see it in Settle Up any more. | グループのメンバーには、精算画面に表示されなくなります。 | 群组里的人将不会再在结算页面看到它。 | 群組中的人將不會再在結清畫面看到它。 | delete confirm message |
| Couldn't load your payment methods. | 支払い方法を読み込めませんでした。 | 无法加载你的收款方式。 | 無法載入你的收款方式。 | `pay_methods_error_text` |
| Enter a username. | ユーザー名を入力してください。 | 请输入用户名。 | 請輸入使用者名稱。 | error `empty` |
| Use only letters and numbers. | 英数字のみ使用できます。 | 只能使用字母和数字。 | 只能使用字母和數字。 | error `invalid_characters` (Cash App, PayPal) |
| Use only letters, numbers, - and _. | 英数字、- と _ のみ使用できます。 | 只能使用字母、数字、- 和 _。 | 只能使用字母、數字、- 和 _。 | error `invalid_characters` (Venmo) |
| Must be at least {1} characters. | {1}文字以上で入力してください。 | 至少需要 {1} 个字符。 | 至少需要 {1} 個字元。 | error `too_short` ({1} = 5) |
| Can be at most {1} characters. | {1}文字以内で入力してください。 | 最多 {1} 个字符。 | 最多 {1} 個字元。 | error `too_long` ({1} = 30 / 20) |
| Must include at least one letter. | 英字を1文字以上含めてください。 | 至少包含一个字母。 | 至少包含一個字母。 | error `needs_letter` (Cash App) |
| Pay {1} with | {1}さんへの支払い方法 | 用以下方式向{1}付款 | 用以下方式向{1}付款 | `settle_pay_with_section` header ({1} = first name) |
| Open {1} | {1}を開く | 打开 {1} | 開啟 {1} | `settle_pay_with_<kind>`, `member_card_pay_<kind>` ({1} = Venmo / Cash App / PayPal) |
| Copy | コピー | 复制 | 複製 | `settle_copy_handle_<kind>`, `member_card_copy_<kind>` accessibility label |
| {1} hasn't added payment methods yet | {1}さんはまだ支払い方法を追加していません | {1}还没有添加收款方式 | {1}還沒有新增收款方式 | `settle_pay_empty_text`, `member_card_empty_text` |
| Couldn't load payment options. | 支払いオプションを読み込めませんでした。 | 无法加载付款选项。 | 無法載入付款選項。 | `settle_pay_error_text`, `member_card_error_text` |
| Venmo only takes USD: enter {1} yourself | Venmo は米ドルのみ対応です。{1}を自分で入力してください | Venmo 仅支持美元：请自行输入 {1} | Venmo 僅支援美元：請自行輸入 {1} | `settle_pay_amount_note_venmo` ({1} = formatted amount with symbol) |
| Cash App can't take an amount from a link: enter {1} yourself | Cash App はリンクから金額を入力できません。{1}を自分で入力してください | Cash App 无法通过链接带入金额：请自行输入 {1} | Cash App 無法透過連結帶入金額：請自行輸入 {1} | `settle_pay_amount_note_cashapp` |
| Paid {1}? Record it below so your balance updates. | {1}さんに支払いましたか？残高に反映されるよう、下で記録してください。 | 已向{1}付款？请在下方记录，这样你的余额才会更新。 | 已向{1}付款？請在下方記錄，這樣你的餘額才會更新。 | `settle_paid_prompt` ({1} = first name) |
| How {1} likes to be paid | {1}さんの希望する支払い方法 | {1}希望的收款方式 | {1}偏好的收款方式 | member card section header and `member_card_button_<userId>` accessibility label |

## Sources
Checked 2026-12-09. Rule used: a parameter is used only if an official (or clearly authoritative)
source documents it; otherwise the method is "Open the profile link + Copy the handle".

| Kind | What | Source | Finding |
| --- | --- | --- | --- |
| Venmo | Username rules | https://help.venmo.com/hc/en-us/articles/235432448-Check-or-Edit-Your-Username | "Your Venmo username must be between 5 and 30 characters (no special characters other than - and _)." Fetched directly. |
| Venmo | Payment link format: path = recipient username; `txn=pay`; `amount` (decimal, no `$`); `note` (URL-escaped) | Venmo Developer "Payment Links" page, https://venmo.com/paymentlinks/ (retired: it now shows the Business page). Archived copy read: https://web.archive.org/web/20211020200547/https://venmo.com/paymentlinks/ | Official but retired documentation (the Venmo developer / payouts APIs were retired; this URL format was part of it). Examples: `https://venmo.com/cassidoo?txn=pay&amount=10&note=for+tix`. The amount is "a transaction dollar amount", so USD only. |
| Venmo | Does the format still work? | Live check with `curl -I` on 2026-12-09 (observation, not documentation) | `https://venmo.com/cassidoo?txn=pay&amount=10.00&note=Xpenzes%3A%20Trip` answers 302 to `account.venmo.com/cassidoo?...` then 307 to `account.venmo.com/payment-link?amount=10.00&note=Xpenzes%3A%20Trip&recipients=cassidoo&txn=pay`, HTTP 200: Venmo's own server still handles `txn`, `amount`, `note` and decodes `%20`. `https://venmo.com/cassidoo` -> `account.venmo.com/cassidoo` -> `/u/cassidoo` (the profile). |
| Cash App | $cashtag link | https://cash.app/help/us/en-US/3123-what-is-a-cashtag | "Choosing a $cashtag automatically creates a shareable URL (https://cash.app/$yourcashtag) where friends, family, and customers can make payments to you". |
| Cash App | Cashtag rules | https://cash.app/help/us/en-us/5504-cashtag-requirements; the help site's own error strings ("cashtags can only contain letters and numbers", "cashtags must contain letters") | At least 1 letter, at most 20 characters, letters and numbers only. No minimum length documented, so 1. |
| Cash App | Payment links | https://cash.app/press/cash-app-launches-payment-links | Links created inside Cash App by the person requesting money (amount and note inside the link Cash App generates). Not constructible from a handle; no URL format published. |
| PayPal | PayPal.Me link, amount, currency, name rules | PayPal Help "What is PayPal.Me?" https://www.paypal.com/au/cshelp/article/what-is-paypalme-help432 and "PayPal.Me FAQs" https://www.paypal.com/us/cshelp/article/paypalme-frequently-asked-questions-help432 | Read through search-result excerpts of these PayPal pages (the pages return HTTP 403 to automated fetches, so not read in full): amount appended to the link (`PayPal.Me/DiaRusso/25`), a currency code after the amount (`PayPal.Me/DiaRusso/25AUD`), default currency when none; link name only letters and numbers (no symbols, dashes or spaces), 20 characters max, not case sensitive; no minimum length documented, so 1. No note parameter is documented. |
| PayPal | Supported currencies | https://developer.paypal.com/docs/reports/reference/paypal-supported-currencies/ | USD, EUR, GBP, JPY and TWD are all listed; JPY and TWD are zero-decimal ("whole numbers"), matching the app's decimals. |

**Decisions per kind**

| Kind | Amount prefilled? | Currencies | Note? | Profile link |
| --- | --- | --- | --- | --- |
| Venmo | yes (`amount`) | USD only; other currencies open without amount and say why | yes (`note`, percent-encoded) | `https://venmo.com/<handle>` |
| Cash App | no (no official amount parameter) | n/a | no | `https://cash.app/$<handle>` |
| PayPal | yes (appended `<amount><CUR>`) | USD, EUR, GBP, JPY, TWD | no (none documented) | `https://paypal.me/<handle>` |

**Rejected, and why**
- `venmo://` and other custom schemes: undocumented; https opens the app anyway.
- Venmo `https://venmo.com/u/<handle>` as the link we build: only third-party sources document it
  (it is what `venmo.com/<handle>` redirects to); we use the officially documented path form.
- Venmo `audience`, `share`, `recipients`, `txn=charge`: not needed.
- Cash App `https://cash.app/$<handle>/<amount>`: only third-party guides mention it, no official
  page documents it, so it is not used (Cash App = open profile + copy).
- PayPal `?currency=` / `amount=` query parameters: appear only in a third-party QR-code guide
  (QuickChart), not on PayPal's pages.
- Zelle, PayPay: out of v1 (owner decision); LINE Pay Money and JKOPAY (Taiwan): deferred.

## Open questions
- **Taiwan** (LINE Pay Money, JKOPAY) is a known gap: ask the testers which app they use before
  researching their link formats.
- **Venmo prefill** relies on a retired official page plus the live redirect behaviour above. If
  Venmo stops honoring `txn` / `amount` / `note`, drop to the profile link and copy only (a one-line
  change in `buildPayLink` and the fixture). Verify on a real phone with the Venmo app installed
  during the owner's TestFlight pass. Seen 2026-12-09: in the iOS **simulator** (no Venmo app),
  Safari shows "address is invalid" for `venmo.com/<h>?txn=pay...` (Venmo redirects to an app
  scheme); the plain profile link loads, and Android Chrome follows the same URL to
  `account.venmo.com/payment-link`. Real-device check needed before release.
- **PayPal.Me** pages were not fetched in full (HTTP 403); the amount-and-currency format comes from
  PayPal's own help excerpts. A receiver whose PayPal account cannot accept a currency will see
  PayPal's own message; not handled by Xpenzes.
- Minimum handle length for Cash App and PayPal.Me is not documented; the server accepts 1.
- Later, if wanted: Zelle (copy only), PayPay, an "I paid" prompt that records the settlement.
- Premium ideas stay parked (free core stays free).

## Parity checklist
- [x] iOS implemented, unit tests pass (incl. `payLinks.json`), acceptance flow passes on simulator
  (2026-12-09, iPhone 17 Pro Max; `PayLinksUITests` covers steps 1-3; Venmo query link not loadable
  in simulator Safari, see Open questions)
- [x] Android implemented, unit tests pass (incl. `payLinks.json`), acceptance flow passes on emulator
  (2026-12-09, QA_Pixel)
- [x] Backend: migration applied to production 2026-12-09, `tests/payment_methods_test.sql` passes
  (before and after the apply, rolled back)
- [x] Screenshots of both attached to the PR
- [x] Spec updated with anything learned (sort_order after a removal, link amount rounding, ids)
