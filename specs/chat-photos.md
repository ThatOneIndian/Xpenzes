# Photos in group chat

Status: DRAFT (2026-12-22, written for Beta 7; owner approved "photos in group chat"). The choices
marked *(decision)* are first drafts the owner can change.
Legacy reference: none (new)

## Purpose
Members send photos in a group's chat (the menu, the ticket, the view), with an optional caption.

## Builds on
[group-chat](group-chat.md) (messages, sending, paging, push), [reactions-mentions](reactions-mentions.md)
and the photo handling of [receipt-scan](receipt-scan.md). Rules there apply unless changed here.

## Screens & states
- **Composer:** a photo button (`chat_photo_button`, accessibility label "Add photo") before the
  text field opens a menu: "Take photo" (`chat_photo_take`, only when the device has a camera) and
  "Choose photo" (`chat_photo_choose`, the system photo picker). It is hidden while editing a
  message and disabled while a picked photo is being prepared.
- **Picked photo:** a small preview above the field (`chat_photo_preview`) with a remove button
  (`chat_photo_remove`, label "Remove photo"). Send is enabled with a photo even when the text is
  empty. Picking again replaces the photo.
- **Message with a photo:** the photo (`chat_photo_<message id>`, label "Photo"), rounded, sized
  by rule 4, then the caption in the usual bubble under it (no bubble when there is no caption),
  then time and "(edited)". Long-press opens the usual menu on the photo as well. While loading:
  a placeholder of the final size with a spinner, so the list doesn't jump. Failed: "Couldn't load
  the photo. Tap to retry." in the placeholder; a tap retries.
- **Pending / failed:** the photo from memory, dimmed while sending, with the usual "Sending…" /
  "Not sent. Tap to retry." under it.
- **Viewer:** a tap on a loaded photo opens it full size (`chat_photo_viewer`) on a dark
  background, with pinch to zoom and a "Close" button (`chat_photo_close`).
- **Camera denied:** alert "Camera Access Needed" / "Allow camera access in Settings to take
  photos." A picked file that can't be read: "Couldn't Open Photo" / "That photo couldn't be
  loaded. Try another one."

## Behavior
1. **One photo per message** *(decision)*. Several photos are several messages.
2. **Prepared on the device:** rotated upright, scaled so the long side is at most 1600 px (never
   up), re-encoded as JPEG at quality 0.7. Re-encoding drops the photo's metadata, including where
   it was taken. `ChatPhoto.uploadSize` in the fixture.
3. **Caption:** the message body, same trim and 2000 limit. It may be empty only when the message
   has a photo. Mentions work in captions.
4. **Size in the chat:** fitted into 240 x 300 points / dp keeping the shape; each side at least 80
   (cropped to fill). `ChatPhoto.displaySize` in the fixture.
5. **Sending:** upload the file, then insert the message with its path. A message sent after a
   photo waits until that photo is sent or has failed, so "yum" arrives after the picture. If the upload
   failed, a retry uploads under a new name; if only the insert failed, it reuses the uploaded
   file. When the insert answers `23505` (the first try did arrive), the app fetches that message
   by `photo_path` and treats it as sent. The offline retry and rate limit rules (group-chat 3
   and 4) are unchanged.
6. **Editing** changes only the caption, which may become empty. The photo can't be swapped or
   removed; delete the message instead.
7. **Deleting** the message hides the photo from everyone at once (Storage stops serving it) and
   clears the photo columns. The author's app then removes the file (rule 9).
8. **Who can see a photo:** accepted members of the group, while the message exists. The bucket is
   private and there are no public or signed links; the app downloads with the user's session. The
   uploader can also read their own file. Photos already on screen elsewhere stay until the
   deletion arrives (realtime).
9. **Removing files:** the paths of deleted messages are noted for the person who deleted them
   (`chat_photo_deletions`). The app removes the noted files and then their rows after deleting a
   message, best effort; anything left is tried again the next time. The photos of a deleted group
   stay while it can be restored; the server removes them after that (`deleted-groups.md` rule 5). A file uploaded for a message that never got sent stays, readable only by
   its uploader.
10. **Loading:** a photo downloads when it scrolls into view, and is kept in memory for the session
    (about 64 MB, least recently used goes first). My own sent photo isn't downloaded again.
11. **Push:** a photo with a caption previews as the caption; without one as "📷 Photo", in the
    recipient's language.
12. **Older app versions** show the caption of a photo message, and an empty bubble when there is
    none. Nothing breaks.

## Data
Migration `supabase/migrations/20261222130000_chat_photos.sql`; test
`supabase/tests/chat_photos_test.sql`. Applied to production on 2026-12-22, which the
apps need: they ask for the new columns when sending and editing.

- **Bucket `chat-photos`:** private, 5 MB, `image/jpeg`. Path `<group_id>/<author_id>/<uuid>.jpg`,
  all lowercase. Policies: insert into my own folder of a group I'm an accepted member of; select
  by rule 8 (`_may_read_chat_photo`); delete only noted paths (`_may_remove_chat_photo`); no update.
- **`group_messages`** gains `photo_path text`, `photo_width int`, `photo_height int` (pixels,
  1-10000): all set or all null (`group_messages_photo_valid`), null once deleted. The body may be
  empty when `photo_path` is set. Unique index on `photo_path`. The insert trigger rejects a path
  outside `<group_id>/<caller>/` ("That photo can't be sent here", 23514). No update grant on them.
- **`chat_photo_deletions`** (`path` primary key, `user_id`, `created_at`): RLS, own rows, select
  and delete only. Written by the soft delete and by a BEFORE DELETE trigger on `groups`.
- `get_group_messages` returns the three photo columns (dropped and recreated).
- Chat push payloads carry `photo` (boolean); `_render_chat_push` renders rule 11.

**Client calls**
```
Upload:   storage.from("chat-photos").upload(<path>, <jpeg>, contentType "image/jpeg")   (no upsert)
Send:     from("group_messages").insert({"group_id", "body", "mentions", "photo_path", "photo_width", "photo_height"})
          .select("id, group_id, author_id, body, mentions, created_at, edited_at, deleted_at, photo_path, photo_width, photo_height")
Download: storage.from("chat-photos").download(<path>)   (authenticated)
Clean up: from("chat_photo_deletions").select("path")
          storage.from("chat-photos").remove([paths])
          from("chat_photo_deletions").delete().in("path", [paths])
```

## Accessibility IDs
`chat_photo_button`, `chat_photo_take`, `chat_photo_choose`, `chat_photo_preview`,
`chat_photo_remove`, `chat_photo_<message id>`, `chat_photo_viewer`, `chat_photo_close`

## Strings
New: "Photo" (also a server push string), "Add photo", "Remove photo", "Close", "Couldn't load the
photo. Tap to retry.", "Allow camera access in Settings to take photos.", and the two permission
texts, which now mention the chat. Reused: "Take photo", "Choose photo", "Camera Access Needed",
"Couldn't Open Photo", "That photo couldn't be loaded. Try another one."

## Acceptance flow
A and B are accepted members of group "Photo test"; both have the chat open.
1. A taps the photo button -> "Choose photo" -> picks a landscape photo -> a preview shows and Send
   is enabled with an empty field. Remove -> the preview is gone and Send is disabled.
2. A picks it again and sends -> it shows dimmed with "Sending…", then normally. B sees it live.
3. A sends a portrait photo with the caption "Lunch!" and right after it the text "yum" -> both
   phones show the photo with its caption, then "yum".
4. B taps the photo -> full size; pinch zooms; Close returns to the same place in the chat.
5. B long-presses the photo -> reactions only; A long-presses it -> Edit and Delete too. A edits
   the caption to nothing -> the photo stays without a bubble, "(edited)" shows.
6. A deletes the photo message -> "Message deleted" on both phones.
7. Airplane mode: A sends a photo -> "Not sent. Tap to retry."; back online -> it is sent once.
8. B closes the chat; A sends a photo without a caption -> B's push reads "<A>: 📷 Photo".
9. On a real phone: "Take photo" -> the camera -> the photo is upright in the chat.
10. Reopen the chat, scroll through a page of photos -> the list doesn't jump while they load.

## Fixtures
`shared/fixtures/chatPhoto.json` (native only): `uploadSize`, `displaySize`.

## Open questions
- Several photos in one message? Saving or sharing a photo from the viewer? Videos?
- Smaller thumbnails to save data (a photo is roughly 200-500 KB)?

## Parity checklist
- [x] Backend: migration + `schema.sql` + SQL test (local)
- [x] Migration applied to live (2026-12-22, version 20261222151641)
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-27, full Beta 7 test; steps 8 and 9 need a real phone)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-27, full Beta 7 test; steps 8 and 9 need a real phone)
- [ ] Screenshots of both attached to the PR
- [x] Strings added to `shared/i18n/strings.json`
- [ ] Spec updated with anything learned
