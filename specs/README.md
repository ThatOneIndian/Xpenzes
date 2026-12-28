# Specs

One file per feature. These are the source of truth for both native apps.

**All specs below are first drafts** written from the legacy Expo code on 2026-11-17. Review
each one before building from it: fix anything wrong, and decide the open questions.

Build order (each is one vertical slice, iOS then Android):

| # | Spec | Legacy reference | iOS | Android |
| - | --- | --- | --- | --- |
| 0 | [00-bootstrap](00-bootstrap.md) | `app.json`, `eas.json` | ☑ | ☑ |
| 1 | [auth](auth.md) | `app/_layout.tsx`, `app/(auth)/*`, `components/GoogleSignIn.tsx` | ☑ | ☑ |
| 2 | [balances](balances.md) (backend + logic) | `utils/balances*.ts`, `utils/currency.ts`, `utils/fx.ts` | ☑ | ☑ |
| 3 | [home](home.md) | `app/(app)/(tabs)/index.tsx` | ☑ | ☑ |
| 4 | [groups](groups.md) | `(tabs)/groups.tsx`, `create-group.tsx`, `join/[code].tsx` | ☑ | ☑ |
| 5 | [group-detail](group-detail.md) | `group/[id].tsx` | ☑ | ☑ |
| 6 | [add-expense](add-expense.md) | `group/add-expense.tsx`, `utils/splitMath.ts` | ☑ | ☑ |
| 7 | [friends](friends.md) | `friends.tsx`, `add-friend.tsx` | ☑ | ☑ |
| 8 | [settle-up](settle-up.md) | `group/[id].tsx` (settle + remind) | ☑ | ☑ |
| 9 | [notifications](notifications.md) | `(tabs)/notifications.tsx`, `(tabs)/_layout.tsx`, `utils/push.ts` | ◐ in-app | ◐ in-app |
| 10 | [receipt-scan](receipt-scan.md) | `components/ReceiptScannerModal.tsx`, `utils/receipt*.ts` | ☑ | ☑ |
| 11 | [recurring-and-export](recurring-and-export.md) | `group/[id].tsx`, `utils/csv.ts` | ☑ | ☑ |
| 12 | [account](account.md) | `(tabs)/settings.tsx`, `profile.tsx`, `change-password.tsx`, `delete-account.tsx` | ☑ | ☑ |
| 13 | [invite-links](invite-links.md) (https links + web fallback) | `utils/invite.ts` | ☑ | ☑ |
| 14 | [localization](localization.md) (ja, zh-Hans, zh-Hant) | none | ☑ slice 1, ☐ slice 2 (notifications; spec 2026-12-09) | ☑ slice 1, ☐ slice 2 |
| 15 | [expense-comments](expense-comments.md) | none | ☐ | ☐ |
| 16 | [group-chat](group-chat.md) | none | ☐ | ☐ |
| 17 | [pay-links](pay-links.md) | none | ☐ | ☐ |
| 18 | [pending-expenses](pending-expenses.md) | none | ☑ | ☑ |
| 19 | [leave-group](leave-group.md) | none | ◐ built, not walked | ◐ built, not walked |
| 20 | [group-summary](group-summary.md) (Stats) | none | ☑ | ☑ |
| 21 | [activity-log](activity-log.md) | none | ☑ | ☑ |
| 22 | [reactions-mentions](reactions-mentions.md) | none | ◐ feature-tested, two-account walk not done | ◐ feature-tested, two-account walk not done |
| 23 | [undo-delete](undo-delete.md) | none | ☑ | ☑ |
| 24 | [appearance](appearance.md) (light mode) | none | ☑ | ☑ |
| 25 | [archive-group](archive-group.md) | none | ☑ | ☑ |
| 26 | [balance-widget](balance-widget.md) | none | ☑ | ☑ |
| 27 | [duplicate-expense](duplicate-expense.md) ("Add again") | none | ☑ | ☑ |
| 28 | [expense-notes](expense-notes.md) | none | ☑ | ☑ |
| 29 | [multiple-payers](multiple-payers.md) | none | ☑ | ☑ |
| 30 | [chat-photos](chat-photos.md) | none | ☑ | ☑ |
| 31 | [saved-data](saved-data.md) (open with the last data) | none | ☑ | ☑ |
| 32 | [deleted-groups](deleted-groups.md) (31 days to restore) | none | ☑ | ☑ |
| 34 | [chat-safety](chat-safety.md) (report, block, word filter, terms of use) | none | ◐ built, not walked | ◐ built, not walked |

Legacy paths are relative to `legacy-expo/`.
