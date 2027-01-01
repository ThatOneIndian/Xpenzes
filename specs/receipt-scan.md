# Receipt scanning

Status: REVIEWED. Sub-slices (a)-(f) built on both platforms.
Legacy reference: `components/ReceiptScannerModal.tsx`, `utils/receiptScanner.ts`,
`utils/receiptOcr.ts`, `utils/receiptImage.ts`, `utils/receiptStorage.ts`

## Purpose
Photograph a receipt, read it on the device, assign line items to people, and fill in the
expense.

## Behavior
1. Sources: camera, photo library, or typing/pasting receipt text. On Android the scanner comes back
   with the photo even if the system closed the app while the camera was open. Handle denied camera and
   photo permissions with a clear message.
2. OCR runs **on the device**; the photo is never sent to an OCR service.
   iOS: Apple Vision text recognition. Android: ML Kit. Run both Latin and Japanese. Use the
   Japanese result when the Latin text has `¥`, `円` or kana, or when the Japanese text reads like a
   Japanese receipt (合計, 小計, 消費税, 税込, 領収, お釣, a number + 円, or 5+ kana); the Latin pass often
   misreads `¥`. Receipts in NT$ keep the Latin result. Photos are read at most 4000 px on the long
   side on Android (memory).
3. Rebuild rows from OCR line boxes (`rowsFromOcrLines`): lines whose vertical centers are
   within 0.6 × the median line height are one row, ordered left to right, joined with three
   spaces. Lines with no box go last.
4. Parse rows (`parseReceiptText`): merchant, items, tax, tip, total, currency
   (NT$/NTD/TWD/新台幣 → TWD, ¥/JPY/円 → JPY, € → EUR, £ → GBP, else USD). `NT$250` is read as
   the price 250; JPY and TWD prices may have no decimals and are rounded to whole units. Skip payment/footer lines and
   suggested-tip lines ("18% Tip"); an auto or mandatory gratuity or a service charge counts as tip even
   with a percentage. A single Japanese or Chinese character can be an item name (茶), except column
   marks like 計. If there's no total line, total = items + tax + tip.
   4a. Japanese receipts: the same parser also knows 小計 (subtotal), 消費税 / 外税 (tax), サービス料
   (tip) and 合計 / 総計 / お会計 (total), and skips payment and footer lines (お預り, お釣り, 現金,
   クレジット, ポイント, 点数, 値引, …) and the per-rate base lines (8%対象). Tax that is already inside
   the prices is not added again: 内消費税 / 内税 lines are skipped, and tax is never more than
   total − items − tip. Full-width digits and half-width kana are read as normal ones, `1,200円`
   and `¥160軽` are prices, and Japanese text with no currency sign and no dollar-like price is JPY.
   Spaces or a dot inside a price (`¥ 3, 162`) are OCR noise, and common misreadings of the key words
   count as the word (音計 = 合計, 対譲 = 対象). When the price is on the 単価 (unit
   price) line, as on fuel receipts, the item is named after the line above it (レギュラー).
   A receipt with 値引 (discount) still needs the discount taken off by hand in the review.
   4b. If only the total can be read, it becomes one item for total − tax − tip, named after the merchant.
5. No readable text → "Could not detect any readable text on the receipt. Try a clearer
   photo with good lighting." Text but no price → "The text was read, but no prices were found.
   Take a straight, close photo, or type the receipt text."
6. Review: user can edit, add and remove items, tax and tip, then assign each item to one or
   more members. At least one item and at least one assignee are required.
   Item prices, tax and tip that aren't a positive number count as 0 (never negative).
7. Shares (`calculateMemberSplits`): shared items split equally among their assignees;
   tax and tip spread proportionally to item spend (or equally if chosen); leftover minor
   units go to the largest remainders, ties by turn (`add-expense.md` rule 18), so shares sum exactly; unassigned items are ignored.
8. Result fills Add Expense: total, currency, custom split amounts, description = merchant,
   category guessed from the merchant, and the photo to upload with the expense. A "Charged to your
   card" amount typed before the scan is cleared: it was for the old amount.

## Accessibility IDs
`receipt_take_photo_button`, `receipt_choose_photo_button`, `receipt_enter_text_button`,
`receipt_text_field`, `receipt_item_row_<index>`, `receipt_item_name_<index>`,
`receipt_item_price_<index>`, `receipt_item_assign_<index>_<userId>`, `receipt_add_item_button`,
`receipt_tax_field`, `receipt_tip_field`, `receipt_tax_mode_toggle`, `receipt_confirm_button`

## Acceptance flow
(Simulators have no camera: use the pasted-text path and a library photo.)
1. Paste the "typical US restaurant receipt" text from `receipt.json` → three items, tax 3.34,
   tip 8.00, total 51.84.
2. Assign items as in the first `calculateMemberSplits` case → shares 27.35 and 32.01.
3. Confirm → Add Expense is filled with the total and custom amounts.

## Fixtures
`shared/fixtures/receipt.json` (`parseJapaneseReceiptText` is native only: the legacy parser is English)

## Notes from the build
- The pure logic is Decimal/BigDecimal (legacy used floats with a 1e-9 fudge); regexes are the
  legacy patterns on ICU (iOS) and java.util.regex (Android).
- Items default to "assigned to me" so a solo receipt needs no taps.
- Photos are resized to at most 2000 px and JPEG ~70% before upload, then stored at
  `receipts/<groupId>/<uuid>.jpg` when the expense is saved (add-expense rule 9).
- Extra IDs: `receipt_merchant_field`, `receipt_read_text_button`.
- iOS: while the paste editor is open, "Read text" is pinned in a bottom safe-area inset, so it stays
  visible and tappable right above the keyboard however long the pasted text gets (Beta 4 report
  row 10). `ReceiptScanUITests` checks this on iPhone 17 and 17e in en, ja, zh-Hans and zh-Hant
  and then taps it with the keyboard still up.

## Parity checklist
- [x] iOS: all receipt.json cases pass; scanner UI built
- [x] Android: all receipt.json cases pass; scanner UI built (ML Kit 16.0.1, Latin + Japanese)
- [ ] OCR on real photos and the camera, on devices (simulators/emulators have no camera)
- [ ] Acceptance flow 1-3 in a real group
- [x] Spec updated
