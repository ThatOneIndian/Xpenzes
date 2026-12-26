# Local test backend

A throwaway copy of the Supabase backend on this machine, with made-up accounts, for signed-in tests
of simulator and emulator builds. It holds no production data or credentials, sends no pushes, and can
be wiped at any time. **Sign test builds in here, not on the live backend.**

It uses the Supabase CLI's native runtime: no Docker. Services start on demand and stop when idle.
Needs the CLI (3.6 or later), `psql` and `python3`.

## Start it

```bash
supabase/local/backend.sh start     # http://127.0.0.1:54321, about 10 s (longer the first time: downloads)
supabase/local/backend.sh check     # signs in and exercises the API, chat and photo storage
supabase/local/backend.sh stop      # keeps the data
```

| Account | Password | |
| --- | --- | --- |
| `alex@local.test` | `local-test-pass` | owner of "Local Trip"; paid the 30.00 USD "Dinner" |
| `blair@local.test` | `local-test-pass` | member; owes Alex 10.00 |
| `casey@local.test` | `local-test-pass` | member; owes Alex 10.00 |

All three are accepted members of "Local Trip" (invite code `localtrip1`); Alex is friends with the
other two. These accounts exist only here, so an agent may type them into the local builds.

## Schema: which branch?

`start` loads the working tree's `supabase/schema.sql` the first time. After that it keeps the database
and only adds migrations it doesn't have yet, so run it again after switching to a newer branch. If a
migration was edited, or you want clean data, rebuild (wipes the data, and signs the apps out):

```bash
supabase/local/backend.sh reset                                   # working tree, uncommitted changes included
supabase/local/backend.sh reset origin/main origin/branch-a ...   # main plus the migrations each branch adds
```

The second form reads git refs without checking anything out (`git fetch` first), so one backend can
serve several unmerged features at once. It needs a real git checkout, not an exported folder.

An app newer than the database fails on the missing columns, for example "Not sent. Tap to retry." in
the chat. An older app on a newer database is fine.

There is one backend per machine. Threads testing at the same time share it: don't `reset` while another
one is using it.

## Test builds

**iOS simulator:** `ios/scripts/local-app.sh` builds and prints the path of "Xpenzes Local" (bundle ID
`com.hoshizora.xpenzes.app.local`); given an existing simulator `Xpenzes.app` it converts that instead
of building. Then:

```bash
xcrun simctl install <udid> ios/build/local/Xpenzes.app
xcrun simctl launch <udid> com.hoshizora.xpenzes.app.local
```

**Android emulator:** the `local` build type, "Xpenzes Local" (`com.hoshizora.xpenzes.local`):

```bash
cd android && ./gradlew assembleLocal
adb -s <serial> install -r app/build/outputs/apk/local/app-local.apk
adb -s <serial> shell am start -n com.hoshizora.xpenzes.local/com.hoshizora.xpenzes.MainActivity
```

CI also keeps this APK for 7 days, so it can be installed without building:
`gh run download <run id> -n xpenzes-local-apk`.

Both install beside the normal test app and don't touch its sign-in. Debug, Release, TestFlight and Play
builds are unaffected: they still read `ios/Secrets.xcconfig` / `android/local.properties`.

## What it doesn't cover

- Push notifications, Google and Apple sign-in, emails (password-reset codes), and real phones.
- Universal links and `hoshizora-xpenzes://` links: both apps claim them, so either may open.
- `schema.sql` is a snapshot kept by hand. A migration still needs its own test before production.
- The apps fetch live exchange rates themselves; the backend's `fx_rates` are fixed made-up values.
