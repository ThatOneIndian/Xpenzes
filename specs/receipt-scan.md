# Receipt scanning

Status: DRAFT — 1,756 lines in the legacy app. Sub-slices: (a) parser + split logic ports
(pure, fixture-tested), (b) capture, (c) OCR → rows, (d) review/edit items, (e) assign
members, (f) hand the result to Add Expense.
Legacy reference: `components/ReceiptScannerModal.tsx`, `utils/receiptScanner.ts`,
`utils/receiptOcr.ts`, `utils/receiptImage.ts`, `utils/receiptStorage.ts`

## Purpose
Photograph a receipt, read it on the device, assign line items to people, and fill in the
expense.

## Behavior
1. Sources: camera, photo library, or typing/pasting receipt text. Handle denied camera and
   photo permissions with a clear message.
2. OCR runs **on the device**; the photo is never sent to an OCR service.
   iOS: Apple Vision text recognition. Android: ML Kit. Run Latin first; if the text contains
   `¥`, `円` or kana, re-run with Japanese and use that result if non-empty.
3. Rebuild rows from OCR line boxes (`rowsFromOcrLines`): lines whose vertical centers are
   within 0.6 × the median line height are one row, ordered left to right, joined with three
   spaces. Lines with no box go last.
4. Parse rows (`parseReceiptText`): merchant, items, tax, tip, total, currency
   (¥/JPY/円 → JPY, € → EUR, £ → GBP, else USD). Skip payment/footer lines and
   suggested-tip lines. If there's no total line, total = items + tax + tip.
5. No readable text → "Could not detect any readable text on the receipt. Try a clearer
   photo with good lighting."
6. Review: user can edit, add and remove items, tax and tip, then assign each item to one or
   more members. At least one item and at least one assignee are required.
7. Shares (`calculateMemberSplits`): shared items split equally among their assignees;
   tax and tip spread proportionally to item spend (or equally if chosen); leftover minor
   units distributed so shares sum exactly; unassigned items are ignored.
8. Result fills Add Expense: total, currency, custom split amounts, description = merchant,
   category guessed from the merchant, and the photo to upload with the expense.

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
`shared/fixtures/receipt.json`

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
