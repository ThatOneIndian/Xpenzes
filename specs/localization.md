# Localization (Japanese, Simplified Chinese, Traditional Chinese)

Status: REVIEWED (decisions from the owner, 2026-12-08; slice 2 spec 2026-12-09)
Legacy reference: none (the Expo app was English-only)

## Purpose
Show the whole app in English, Japanese, Simplified Chinese (mainland) or Traditional Chinese
(Taiwan), following the phone's language unless the user picks one in Settings.

Built in two slices, each its own PR:
- **Slice 1 – UI** (this spec, rules 1–9): every screen, alert, error the app writes itself,
  category names, the language picker, date formatting, the iOS permission prompts.
- **Slice 2 – Notifications** (rules 10–15): notifications stored as a type plus data, rendered
  on the reader's phone in the reader's language; push text in the recipient's saved language.

## Languages
| Language | iOS (`.lproj`) | Android (`values-…`) | Picker label |
| --- | --- | --- | --- |
| English (base) | `en` | `values` | English |
| Japanese | `ja` | `values-ja` | 日本語 |
| Simplified Chinese | `zh-Hans` | `values-b+zh+Hans` | 简体中文 |
| Traditional Chinese (Taiwan wording) | `zh-Hant` | `values-b+zh+Hant` | 繁體中文 |

Traditional uses Taiwan vocabulary (帳號, 設定, 新增, 訊息, 匯出). Hong Kong / Macau phones get it too.
A phone in a language we don't ship falls back to English. Android (7+) resolves zh-CN / zh-SG to
`b+zh+Hans` and zh-TW / zh-HK / zh-MO to `b+zh+Hant` by likely script, so no region folders are
needed. Play language splits are off: the in-app picker needs every language installed.

## Behavior
1. **Picker.** Settings has a "Language" row (`language_picker`) showing the current choice:
   "System default", English, 日本語, 简体中文, 繁體中文. Each language is listed in its own
   language, never translated. "System default" is translated ("跟隨系統" etc.).
2. **System default** follows the phone: iOS preferred languages / the iOS per-app language in
   Settings › Xpenzes › Language; Android system locales / App languages (Android 13+).
   Choosing a language in the app overrides that; choosing "System default" removes the override.
   The two stay in sync: a choice made in the app shows in the OS per-app setting and vice versa
   (iOS `AppleLanguages`, Android `LocaleManager` / app locales).
3. **Applies immediately**, no restart: the app rebuilds its screens in the new language and
   lands on the Settings tab (its screens reload their data). The choice is per device, not per account
   (slice 2 also saves it on the profile, for push; rule 14).
4. **What is translated:** every string the app itself shows: titles, buttons, labels,
   placeholders, empty states, alerts, validation and error messages the app writes, tab names,
   category names (General, Food & Drink, …, Settlement), relative times, the iOS camera and
   photo permission prompts, and accessibility labels.
5. **What is not translated:** user data (names, group names, expense descriptions), currency
   codes (USD, JPY, …), amounts, invite codes, the app name "Xpenzes", the email the server
   sends, and error text that comes from the server verbatim (shown as-is; known ones are
   mapped to app strings where the app already maps them). Accessibility identifiers never change.
6. **Money format stays as today** in every language: symbol, fixed decimals, no grouping
   ("¥1200", "NT$350", "$12.50"). JPY and TWD keep 0 decimals. Amount entry still accepts "." or
   ",". Nothing about money math changes.
7. **Dates** use the chosen language's format (e.g. ja "2026年12月8日", zh-Hant "2026年12月8日",
   en "Dec 8, 2026"); relative times too ("3 分鐘前"). CSV export keeps its fixed machine format
   (ISO dates, English headers, plain amounts) so spreadsheets parse it the same everywhere; the
   category column shows the category name in the app language, as on screen.
8. **Plurals and word order** come from the string files (format arguments, not concatenation),
   so "3 members" / "3 位成員" / "メンバー3人" each read naturally.
9. **Fonts:** Outfit / Cormorant Garamond have no CJK glyphs; the system CJK font fills in. The
   text's locale must match the chosen language so Japanese renders with Japanese glyph shapes and
   Chinese with Chinese ones (Han unification). Layouts must not clip the longer English or the
   denser CJK strings at the largest Dynamic Type / font scale we support today.

### Slice 2 – Notifications (separate PR)
10. **Kinds.** `notifications.kind text` and `params jsonb` hold what a notification says, not a
    finished sentence. The kinds are `expense_added`, `settlement`, `reminder` and `comment`, plus `expense_pending_added`
    and `expense_finalized` (`pending-expenses.md` rule 6, added 2026-12-14) (table
    below). The columns landed early with expense comments (migration
    `20261208120000_expense_comments.sql`, kind `comment` only; `expense-comments.md` rule 11).
    All params are JSON. `amount` is a JSON **string** with the currency's fixed decimals and "."
    as separator ("12.50", "1200"), never a number. `currency` is the upper-case code (USD, JPY,
    EUR, GBP, TWD). Ids: uuids are strings, bigint ids are JSON numbers. `sender` is the sender's
    `profiles.full_name` at write time (JSON null if null).
11. **Rendering and fallback (clients).** A client renders `kind` + `params` with its own strings
    when `kind` is known AND every param the sentence needs is present and valid: the `sender`
    KEY present (its value may be null), plus `description`, `amount`, `currency` (`expense_added`);
    `amount`, `currency` (and `group_name` when `is_direct` is not true) for `settlement` and
    `reminder`; the comment rule in `expense-comments.md` for `comment`. `is_direct` absent means
    false. `amount` must parse as a decimal and `currency` must be a supported code. Otherwise
    (unknown kind, kind null, missing or invalid params) the client shows `message`. The title is
    chosen by `kind` when it is known, else by `type` as before ("New Expense", "Payment Received",
    "Payment Reminder", "New Comment", "Update"). Rendering happens at read time, so switching the
    app language re-renders existing rows. Argument {1} is the sender's first name (first word of
    `params.sender`; "Someone" when null or blank; the localized "Deleted user" when it is exactly
    "Deleted user"), the same rule as comments. Money in a sentence uses the app's `Money.format`
    ("$12.50", "¥1200", "NT$350", "€3.00", "£3.00"). Sentences use numbered placeholders
    (`{1}`, `{2}`, `{3}`) from `shared/i18n/strings.json`; user text is only ever an argument.
12. **English message.** `message` is always filled with English so old app versions keep
    working: `expense_added` as before (`<full name or Someone> added "<desc>" — your share is
    12.50 USD`); `settlement`: `<full name or Someone> posted a settlement payment of 30.00 USD
    with you in <group name>.` (direct group: `... with you.`); `reminder`: `<full name or
    Someone> sent a friendly reminder: you owe 30.00 USD in <group name>.` (direct: `... you owe
    30.00 USD.`). The server English uses "<amount> <CODE>". Clients still send an English
    `message` (any text up to 500 characters; the column is NOT NULL for old servers) with their
    settlement and reminder inserts; the server overwrites it when `kind` is set. Direct (friend
    1:1) groups have `groups.is_direct = true` and the name "Direct", so sentences that mention
    the group have a no-group variant used when `is_direct` is true.
13. **Forgery rule (server).** The client-writable kinds are `settlement` and `reminder` only.
    - Policy: "Users notify people they share a group with" keeps all its existing conditions and
      requires `((kind is null and params is null) or (kind = type))`. Clients can therefore write
      kind null (old app versions) or `settlement` / `reminder` matching `type`. `expense_added`
      and `comment` are written by the server only (security definer).
    - Trigger: BEFORE INSERT `notifications_fill_client_params`
      (`public.fill_client_notification_params()`, security definer) runs when `kind` is
      `settlement` or `reminder`. It ignores every client-sent param except the inputs below and
      rebuilds `params` and `message` from server data. It first requires `sender_id` =
      `auth.uid()`, a `group_id`, a recipient other than the sender, and both people accepted
      members of the group (it runs before the policy, so these fail with the same generic error,
      not the RLS error). Then: `sender` / `sender_id` from the sender's
      profile, `group_name` / `is_direct` from the group. `settlement` input is `expense_id` and
      requires an expense with that id, category `settlement`, `group_id` equal to the row's,
      exactly one split, and {paid_by, split user} = {sender, recipient} (either side may be the
      sender); `amount` and `currency` come from that expense. `reminder` input is `amount` (JSON
      string or number, text matching `^[0-9]{1,12}(\.[0-9]{1,4})?$`, above 0 after rounding to
      the currency's decimals; stored rounded, e.g. "30.00", "1200") and `currency` (one of USD,
      JPY, EUR, GBP, TWD). Any failure, or `kind` different from `type`, raises one generic error
      `Invalid notification` (errcode 22023) that reveals nothing about other groups. The
      rebuilt English `message` is cut to 500 characters. Rows with
      kind null pass through untouched. The existing limits (reminder once per 24 h, settlement
      once per 8 h) keep working. Accepted gap: old-app inserts (kind null) still carry
      client-written `message` text.
14. **Locale save.** `profiles.locale text null`, constraint `profiles_locale_valid` (`locale is
    null or locale in ('en','ja','zh-Hans','zh-Hant')`); null means never saved and counts as
    English. Clients save it with RPC `set_my_locale(p_locale text) returns void` (security
    definer; 'You need to be signed in' if signed out; 'Unsupported language', errcode 22023, for
    any other value; updates only the caller's own profile; executable by `authenticated` only).
    Fire and forget: errors are ignored and it never blocks the UI. Clients call it right after
    sign-in, on app start with a restored session, and on every language change. The value is the
    EFFECTIVE app language (the picker choice, or for "System default" the language the app
    resolved: `en`, `ja`, `zh-Hans` or `zh-Hant`, English when the phone language is not
    shipped). Sign-out does not clear it. A direct update of one's own `locale` also works (the
    "Users update own profile" policy; RLS keeps other rows untouched), but clients use the RPC.
    `delete_my_account` sets `locale` to null when it anonymizes the profile.
15. **Push.** The push function `send_push_for_notification()` (trigger `notifications_send_push`,
    Expo path, never blocks the insert) takes the recipient's `profiles.locale` (null means `en`)
    and calls the server-only `render_notification(kind, params, locale)`, which applies the same
    argument and fallback rules as rule 11 using the server table `notification_strings` (seeded
    from `shared/i18n/strings.json`; English is the key itself). When it returns a body, the push
    title is the localized title and the body the rendered sentence; when it returns nothing
    (unknown kind, missing params) the title is the sender's full name and the body is `message`,
    as before. Push `data` also carries `kind`. A future native `send-push` function (APNs/FCM,
    `notifications.md`) must reuse `render_notification`, not write its own sentences. Open item:
    `chat_message` pushes (queued in `group_chat_push_queue`, payload kind `chat_message`) are
    sent by that future function; their strings are not defined here.

### Notification kinds
| kind | type | writer | params | title key | strings.json key(s) | English sentence |
| --- | --- | --- | --- | --- | --- | --- |
| `expense_added` | `expense` | server: `create_expense_with_splits` (one row per split member with share > 0 except the caller; none for category `settlement`; never blocks the expense) | `sender` (string or null), `sender_id` (string), `expense_id` (number), `group_id` (string), `group_name` (string or null), `is_direct` (bool), `description` (string), `amount` (string, the recipient's share), `currency` (string) | "New Expense" | `{1} added "{2}" — your share is {3}` | `<sender> added "<description>" — your share is $12.50` ({1} sender first name, {2} description, {3} money(amount, currency)) |
| `expense_pending_added` | `expense` | server: `create_expense_with_splits` for a pending expense (same recipients as `expense_added`; `pending-expenses.md` rule 6.1) | same as `expense_added` | "New Expense" | `{1} added "{2}" (pending) — your share will be about {3}` | `<sender> added "<description>" (pending) — your share will be about ¥4000` |
| `expense_finalized` | `expense` | server: `finalize_expense` (every split member with share > 0 except the caller; never blocks finalizing; rule 6.2) | as `expense_added`, plus `old_amount` (string, the share of the quote) | "Expense Finalized" | `{1} finalized "{2}" — your share is {3} (quoted {4})`, or without the bracket when money(old_amount) = money(amount) or `old_amount` is missing/invalid | `<sender> finalized "<description>" — your share is ¥4400 (quoted ¥4000)` |
| `settlement` | `settlement` | client inserts `kind` + `{"expense_id": n}`; trigger fills the rest (rule 13) | `sender`, `sender_id`, `expense_id` (number), `group_id`, `group_name`, `is_direct`, `amount` (the settlement expense's amount, string), `currency` | "Payment Received" | `{1} posted a settlement payment of {2} with you in {3}.`; direct: `{1} posted a settlement payment of {2} with you.` | `<sender> posted a settlement payment of $30.00 with you in <group>.` ({1} sender first name, {2} money(amount, currency), {3} group_name) |
| `reminder` | `reminder` | client inserts `kind` + `{"amount": "30.00", "currency": "USD"}`; trigger fills the rest (rule 13) | `sender`, `sender_id`, `group_id`, `group_name`, `is_direct`, `amount` (string), `currency` | "Payment Reminder" | `{1} sent a friendly reminder: you owe {2} in {3}.`; direct: `{1} sent a friendly reminder: you owe {2}.` | `<sender> sent a friendly reminder: you owe $30.00 in <group>.` ({1} sender first name, {2} money(amount, currency), {3} group_name) |
| `comment` | `comment` | server: `notify_expense_comment` (unchanged; `expense-comments.md` rule 11) | `sender`, `sender_id`, `expense_id`, `comment_id`, `description`, `group_id`, `group_name`, `preview` | "New Comment" | `{1} commented on "{2}": {3}` | `<sender> commented on "<description>": <preview>` ({1} sender first name, {2} description, {3} preview) |

Fallback title for rows with no known kind: by `type`, else "Update" (all titles and "Someone" /
"Deleted user" already exist in `strings.json`).

#### Not notification rows
Pending friend requests (`friends`) and pending group invites (`group_members`) show in the
Notifications tab but are not `notifications` rows; they are client strings from slice 1 and have
no push today. Group chat is not a notification row either (see rule 15, open item).
`process_recurring_expenses` and `update_expense_with_splits` write no notifications.

### Client calls
PostgREST calls the two clients make (the settlement and reminder inserts keep sending an
English `message`):
- Save language: `rpc("set_my_locale", {"p_locale": "ja"})` (value one of `en`, `ja`,
  `zh-Hans`, `zh-Hant`).
- Settlement: first `create_expense_with_splits` for the settlement; then insert into
  `notifications` `{user_id, sender_id, type: "settlement", kind: "settlement",
  params: {"expense_id": <id returned by create_expense_with_splits>}, message: <English>,
  group_id}`.
  If the id can't be read from the `create_expense_with_splits` result (should not happen; the
  payment is saved either way), the app still notifies: it inserts the row the old way, without
  `kind` and `params` (`{user_id, sender_id, type: "settlement", message: <English>,
  group_id}`), so the other member gets the English `message` (rule 11) instead of nothing.
  Both platforms do this. If the server later requires `kind`, that insert is rejected and
  ignored like any other settlement notify failure.
- Reminder: insert `{user_id, sender_id, type: "reminder", kind: "reminder",
  params: {"amount": "30.00", "currency": "USD"}, message: <English>, group_id}`.
- Reading: the `notifications` select must include `kind` and `params`.
- Errors: `Invalid notification` (22023) is treated like any other notify failure: the
  settlement notification is ignored as today; the reminder shows the existing "Couldn't Send"
  alert.

## Glossary (use these everywhere, both platforms)
| English | 日本語 | 简体中文 | 繁體中文 (台灣) |
| --- | --- | --- | --- |
| Group | グループ | 群组 | 群組 |
| Expense | 支出 | 支出 | 支出 |
| Add expense | 支出を追加 | 添加支出 | 新增支出 |
| Split | 割り勘 / 分割 | 分摊 | 分攤 |
| Paid by | 支払った人 | 付款人 | 付款人 |
| Balance | 残高 | 余额 | 餘額 |
| You owe | あなたの支払い | 你欠 | 你欠 |
| owes you | があなたに借りています | 欠你 | 欠你 |
| Settle up | 精算 | 结算 | 結清 |
| Remind | リマインド | 提醒 | 提醒 |
| Friend | 友達 | 好友 | 好友 |
| Member | メンバー | 成员 | 成員 |
| Home currency | 基準通貨 | 主要货币 | 主要貨幣 |
| Receipt | レシート | 收据 | 收據 |
| Scan receipt | レシートをスキャン | 扫描收据 | 掃描收據 |
| Notifications | 通知 | 通知 | 通知 |
| Settings | 設定 | 设置 | 設定 |
| Account | アカウント | 账号 | 帳號 |
| Sign in / Sign out | サインイン / サインアウト | 登录 / 退出登录 | 登入 / 登出 |
| Invite link | 招待リンク | 邀请链接 | 邀請連結 |
| Recurring | 定期 | 定期 | 定期 |
| Export CSV | CSVを書き出す | 导出 CSV | 匯出 CSV |

## Data
Slice 1: none (the choice is stored on the device).

Slice 2: migration `supabase/migrations/20261209120000_notification-language.sql` (test
`supabase/tests/notification_language_test.sql`), also reflected in `supabase/schema.sql`:
- `profiles.locale` + constraint `profiles_locale_valid`; RPC `set_my_locale(p_locale text)`.
- Insert policy "Users notify people they share a group with" tightened (rule 13) and trigger
  `notifications_fill_client_params` (`fill_client_notification_params()`).
- `create_expense_with_splits` writes `kind` `expense_added` + `params` (message unchanged);
  `delete_my_account` also nulls `locale`.
- Server-only table `notification_strings (key, locale, value, primary key (key, locale))`, RLS
  on, no policies, no grants to anon / authenticated, seeded from `shared/i18n/strings.json`
  (script `supabase/scripts/gen_notification_strings.py`); functions `_l10n`, `_fill_placeholders`,
  `_money_text`, `render_notification`; `send_push_for_notification()` uses them (rule 15).
Existing rows keep kind null and show their English `message`.
`notifications.kind` and `notifications.params` already exist (added early by
`20261208120000_expense_comments.sql`, used by kind `comment` only).

## Accessibility IDs
`language_picker` — Settings row that opens the language list.
`language_option_<system|en|ja|zh-Hans|zh-Hant>` — each choice in the list.

## Acceptance flow
1. Phone in English, app on System default → app is English.
2. Settings → Language → 日本語 → the Settings screen is Japanese at once, tab bar included.
   Home, a group, Add Expense (category names), Settle Up, Notifications and the empty states
   are Japanese. Amounts read "¥1200", "$12.50" unchanged. Dates read "12月8日"-style.
3. Language → 简体中文 → same screens in Simplified (设置, 群组, 添加支出).
4. Language → 繁體中文 → same screens in Traditional with Taiwan wording (設定, 群組, 新增支出).
5. Kill and relaunch → still 繁體中文. The OS per-app language shows 繁體中文.
6. Language → System default → English again (phone is English).
7. Phone language set to 日本語 with the app on System default → app launches in Japanese.
8. Validation: Add Expense with splits that don't add up → the error is in the chosen language.
9. Sign out → the sign-in screen is in the chosen language.

## Fixtures
None (no shared logic). Each platform has a unit test that every key in the base language has a
non-empty translation in ja, zh-Hans and zh-Hant, and that format placeholders match.

## Open questions
- Japanese / Chinese keywords for the category guesser (Category `guess`) — later.
- Localized App Store / Play listing text and screenshots — owner's call, separate from the app.
- Translations are machine-written by Claude; a native speaker reviews
  `shared/i18n/review.csv` before the next beta (owner decided 2026-12-08).

## Parity checklist
Slice 1
- [x] iOS: String Catalog with en/ja/zh-Hans/zh-Hant, picker, live switch, completeness test
- [x] Android: string resources for all four, picker, live switch, completeness test
- [x] Acceptance flow 1–9 on simulator and emulator, screenshots in ja / zh-Hans / zh-Hant
- [x] Review sheet exported to `shared/i18n/review.csv` (native-speaker review still to do)

Slice 2
- [x] Migration (`profiles.locale`, `set_my_locale`, forgery policy + trigger, `expense_added` kind, `notification_strings` + `render_notification`, push function) + schema.sql + SQL test
- [x] iOS and Android render `kind` + `params`, save `profiles.locale`
- [x] Mixed-language group: Japanese sender, Chinese recipient sees Chinese

Slice 2 acceptance (two accounts, A's app in 日本語, B's app in 繁體中文; run each line on iOS and on Android)
1. [x] iOS: B adds an expense with A's share -> A sees the Japanese sentence and title. (test-reports/2026-12-09-notif-acceptance/01-ios-expense-A-ja.png)
2. [x] Android: same as 1. (test-reports/2026-12-09-notif-acceptance/02-android-expense-A-ja.png)
3. [x] iOS: A adds an expense with B's share -> B sees the Traditional Chinese sentence. (test-reports/2026-12-09-notif-acceptance/03-ios-expense-B-zhHant.png)
4. [x] Android: same as 3. (test-reports/2026-12-09-notif-acceptance/04-android-expense-B-zhHant.png)
5. [x] iOS: A records a settlement in a normal group -> B sees Traditional Chinese with the group name; B records one -> A sees Japanese. (test-reports/2026-12-09-notif-acceptance/05-ios-settlement-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/05-ios-settlement-B-to-A-ja.png)
6. [x] Android: same as 5. (test-reports/2026-12-09-notif-acceptance/06-android-settlement-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/06-android-settlement-B-to-A-ja.png)
7. [x] iOS: A records a settlement in a direct (friend) group -> B sees the variant without a group name; and the reverse. (test-reports/2026-12-09-notif-acceptance/07-ios-settlement-direct-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/07-ios-settlement-direct-B-to-A-ja.png)
8. [x] Android: same as 7. (test-reports/2026-12-09-notif-acceptance/08-android-settlement-direct-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/08-android-settlement-direct-B-to-A-ja.png)
9. [x] iOS: B sends a reminder -> A sees Japanese (normal group, and the direct-group variant); A reminds B -> B sees Traditional. (test-reports/2026-12-09-notif-acceptance/09-ios-reminder-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/09-ios-reminder-direct-B-to-A-ja.png)
10. [x] Android: same as 9. (test-reports/2026-12-09-notif-acceptance/10-android-reminder-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/10-android-reminder-direct-B-to-A-ja.png)
11. [x] iOS: comments both ways (A comments -> B Traditional; B comments -> A Japanese). (test-reports/2026-12-09-notif-acceptance/11-ios-comment-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/11-ios-comment-B-to-A-ja.png)
12. [x] Android: same as 11. (test-reports/2026-12-09-notif-acceptance/12-android-comment-A-to-B-zhHant.png, test-reports/2026-12-09-notif-acceptance/12-android-comment-B-to-A-ja.png)
13. [x] iOS: A switches the app to 简体中文 -> existing rows re-render in Simplified Chinese at once. (test-reports/2026-12-09-notif-acceptance/13-ios-switch-zhHans-rerender.png)
14. [x] Android: same as 13. (test-reports/2026-12-09-notif-acceptance/14-android-switch-zhHans-rerender.png)
15. [x] iOS: an old row with kind null shows its English `message`. (test-reports/2026-12-09-notif-acceptance/15-ios-old-row-english.png)
16. [x] Android: same as 15. (test-reports/2026-12-09-notif-acceptance/16-android-old-row-english.png)
17. [x] iOS: `profiles.locale` is saved on sign-in and changes on each language switch (check in the database; "System default" saves the resolved language). (database checks, test-reports/2026-12-09-notif-acceptance/results.md)
18. [x] Android: same as 17. (database checks, test-reports/2026-12-09-notif-acceptance/results.md)
19. [x] iOS: Japanese sender's reminder reads in Chinese for a Chinese reader (mixed-language group). (test-reports/2026-12-09-notif-acceptance/09-ios-reminder-A-to-B-zhHant.png)
20. [x] Android: same as 19. (test-reports/2026-12-09-notif-acceptance/20-android-mixed-language-ja-sender-zhHant-reader.png)
21. [x] SQL test `notification_language_test.sql` passes (forgery rejected with `Invalid notification`, push text localized, English when locale is null). (test-reports/2026-12-09-notif-sql/live-sql-test.txt, rolled-back transaction on live)
