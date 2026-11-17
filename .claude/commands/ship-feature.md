---
description: Build one feature slice on iOS, then Android, from its spec
argument-hint: <spec-name> [ios|android|both]
---
Ship the feature described in `specs/$1.md` (platform: ${2:-both}).

1. Read `CLAUDE.md`, `specs/$1.md`, and the legacy files the spec lists (reference only).
   If the spec is still `Status: DRAFT` or has unanswered open questions that affect the
   work, stop and ask me before coding.
2. Backend first if the spec needs it: add a migration under `supabase/migrations/`, apply it
   to a Supabase branch, and update `supabase/schema.sql`.
3. iOS (skip if platform is android): read `ios/CLAUDE.md`, implement, add unit tests
   (including any fixtures the spec names), build and run tests, launch on the simulator,
   walk the spec's acceptance flow, save screenshots.
4. Android (skip if platform is ios): read `android/CLAUDE.md`. Implement from the spec, not
   by translating the Swift. Same tests, same acceptance flow on the emulator, screenshots.
5. Use the accessibility IDs from the spec on both platforms.
6. Tick the spec's parity checklist and the table in `specs/README.md`, note anything the
   spec got wrong, and summarize what changed and what you could not verify.
