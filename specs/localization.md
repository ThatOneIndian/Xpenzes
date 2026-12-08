# Localization (Japanese, Simplified Chinese, Traditional Chinese)

Status: REVIEWED (decisions from the owner, 2026-12-08)
Legacy reference: none (the Expo app was English-only)

## Purpose
Show the whole app in English, Japanese, Simplified Chinese (mainland) or Traditional Chinese
(Taiwan), following the phone's language unless the user picks one in Settings.

Built in two slices, each its own PR:
- **Slice 1 – UI** (this spec, rules 1–9): every screen, alert, error the app writes itself,
  category names, the language picker, date formatting, the iOS permission prompts.
- **Slice 2 – Notifications** (rules 10–13): notifications stored as a type plus data, rendered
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
   (slice 2 also saves it on the profile, for push).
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
10. `notifications` gains `kind text` and `params jsonb` (e.g. `expense_added` with
    `{sender, description, amount, currency}`). `message` stays filled with the English text for
    old app versions until every client reads `kind`.
    The columns landed early with expense comments (migration
    `20261208120000_expense_comments.sql`, kind `comment` only; see `expense-comments.md`).
    Existing types are still converted in this slice.
11. Clients render `kind` + `params` with their own strings; unknown `kind` or missing params
    falls back to `message`.
12. `profiles.locale` (`en` | `ja` | `zh-Hans` | `zh-Hant`) is saved by the app on sign-in and on
    every language change; the push function builds the push title/body in that language
    (English if null).
13. Settlement / reminder notifications written by the sender's phone send `kind` + `params`
    instead of a finished sentence, so a Japanese sender's reminder reads in Chinese for a
    Chinese recipient.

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
Slice 1: none (the choice is stored on the device). Slice 2: migration adding
`profiles.locale` (RLS: a user updates only their own `locale`), the expense trigger and push
function changes, and converting existing notification types to `kind` + `params`.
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
- [ ] Migration (`profiles.locale`; `kind`/`params` columns already exist from expense comments, convert existing types) + schema.sql + push function
- [ ] iOS and Android render `kind` + `params`, save `profiles.locale`
- [ ] Mixed-language group: Japanese sender, Chinese recipient sees Chinese
