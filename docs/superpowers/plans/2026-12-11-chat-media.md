# Photos and Videos in Party Chat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Anyone in a hunt can send a photo or video in Party chat; everyone sees it inline, can enlarge it to fill their phone or laptop, and the remote holder can put it full screen on the big screen.

**Architecture:** `Message` gains a direct-uploaded `media` attachment that reuses the submission pipeline (client compression, `uploadWithRetries`, on-demand variants with the single-flight lock, `TranscodeVideoJob` for playback). To share that pipeline, the media logic moves out of `Submission` into a `PlayableMedia` concern. A full-screen `<dialog>` viewer enlarges media on phones and laptops. For the big screen, `hunts.spotlight_message_id` drives a presenter overlay that the remote sets and clears, broadcast the same way as slide changes (`broadcast_presentation_update`). The big-screen chat sidebar stops expiring messages.

**Tech Stack:** Rails 8.1, Active Storage direct uploads (S3), libvips variants, ffmpeg via `VideoTranscoder`, GoodJob, Turbo Streams over Solid Cable, Stimulus, Tailwind/daisyUI, RSpec + Capybara (headless Chrome), Flipper.

**Spec:** No separate spec. These decisions come from the conversation of 2026-12-11:

- Everyone in chat can send a photo or video. The organizer's existing "Remove message" also removes the media.
- Video limits are the same as submissions: `MAX_VIDEO_SECONDS = 60`, `MAX_VIDEO_BYTES = 150.megabytes`, transcoded with a poster.
- On the big screen, media shows in the Party chat sidebar. It goes full screen only when the remote holder taps a chat photo or video and picks "Show on big screen". It stays up until they take it down or change slides.
- The big-screen chat keeps its messages for the whole show. There is no 60-second expiry, only the 8-message count limit.
- Any phone or laptop can tap chat media to enlarge it to fill the screen.
- Design approved 2026-12-11: https://claude.ai/artifact/4RiYqsUDQFKq95TiRAUeLk (7 artboards: chat with media, attaching, phone viewer, remote-holder viewer, remote with spotlight bar, big screen sidebar, big screen spotlight). Copy and layout in the tasks below follow it.
- Motivating use: surprise bonus tasks announced mid-game, done and shared in chat so everyone sees them in real time. Scoring stays with the existing bonus points (#406), so no scoring changes are needed.

## Global Constraints

- The whole feature sits behind Flipper flag `:chat_media`, in addition to the existing `:chat`. Specs enable it per example (`before { Flipper.enable(:chat_media) }`).
- No code comments unless they explain genuinely tricky code (user rule).
- Run the relevant specs and see them pass before every commit (user rule). CI runs no tests, so run them locally.
- Captions keep `Message::MAX_CONTENT_LENGTH = 280`. A message needs text, media, or both.
- Accepted media is `Submission::LIBRARY_TYPES`, which becomes `PlayableMedia::LIBRARY_TYPES`, with `Submission::LIBRARY_TYPES` kept as an alias. SVG is never accepted.
- erb_lint/better_html: no multi-line `data:` hashes or `tag.attributes` in templates. Build those in a helper.
- Tailwind arbitrary selectors use hyphenated ids, because an underscore becomes a space.
- System specs that act right after a navigation wait for `turbo-cable-stream-source[connected]` before attaching files.
- In a worktree, run `yarn build && yarn build:css` first, and set `DATABASE_URL` to a worktree-specific test DB.

## Review Focus

1. **Organizer removes a message while it is spotlighted.** The big screen drops the overlay at once, and phones show "Message removed" with no media. Test in Task 7.
2. **A video is still transcoding when it lands in chat or gets spotlighted.** The bubble shows a "Processing video" placeholder and swaps to the playable video when the job finishes, with no reload. Test in Task 2 (broadcast) and Task 5 (placeholder).
3. **The chat frame reloads (cable reconnect, camera return) while an upload is pending or done but not sent.** The attached media and the caption draft survive into the new composer. Test in Task 4.
4. **Escape or the backdrop while the viewer is open inside the chat sheet.** It closes only the viewer, and the chat sheet stays open. Test in Task 5.
5. **The remote changes hands, or a slide changes, while something is spotlighted.** A slide change clears the spotlight. A new remote holder sees "Take it down" for what is showing. Test in Task 7.

---

### Task 1: Extract `PlayableMedia` from `Submission`

No behavior change. Moves the media code so `Message` can reuse it, and makes `TranscodeVideoJob` work on any record that includes the concern.

**Files:**
- Create: `app/models/concerns/playable_media.rb`
- Modify: `app/models/submission.rb`, `app/jobs/transcode_video_job.rb`
- Test: `spec/models/submission_spec.rb`, `spec/jobs/transcode_video_job_spec.rb` (existing specs must keep passing unchanged)

**Interfaces:**
- Produces:
  - `PlayableMedia` constants: `MAX_VIDEO_BYTES`, `MAX_VIDEO_SECONDS`, `POSTER_SIZES`, `PLACEHOLDER_IMAGE`, `LIBRARY_TYPES`. `Submission::X` stay as aliases so views, JS values and specs are untouched.
  - Class macro `playable_media(name)`. It declares `has_one_attached name` with `:small` (500×500) and `:large` (1500×1500) variants, `has_one_attached :playback`, the limits validation, and the after-save/after-commit `refresh_playback` that `Submission` has today.
  - Instance methods (bodies moved from `Submission`): `media_attachment` (the attachment named by the macro), `image?`, `video?`, `processing_video?`, `media_url`, `variant_url(size)`, `small_variant_url`, `large_variant_url`, `poster(size)`, `poster_url(size = :large)`, `media_aspect_ratio`.
  - Hook `media_refused(message)`. The concern's default does nothing. `Submission#media_refused` does today's `LeadChangeJob` plus the team banner broadcast.
  - `Submission#photo_extension` stays on `Submission` (download feature only).
- `TranscodeVideoJob#perform(record)` reads `record.media_attachment` instead of `submission.photo`. `refuse` calls `record.media_refused(message)` after the purge. `Rails.error.report` context becomes `{record: record.to_global_id.to_s}`.

- [ ] **Step 1: Run the current submission and transcode specs to record a green baseline**

Run: `bundle exec rspec spec/models/submission_spec.rb spec/jobs/transcode_video_job_spec.rb spec/requests/submissions_spec.rb`
Expected: all pass

- [ ] **Step 2: Create the concern, include it with `playable_media :photo` in `Submission`, delete the moved code, and generalize the job**

- [ ] **Step 3: Run the same specs plus the presenter specs (they render videos and posters)**

Run: `bundle exec rspec spec/models/submission_spec.rb spec/jobs/transcode_video_job_spec.rb spec/requests/submissions_spec.rb spec/requests/presenter_spec.rb spec/system/presenter_spec.rb`
Expected: all pass, no spec edits needed

- [ ] **Step 4: Commit** — `git commit -m "Move photo and video handling into a PlayableMedia concern"`

---

### Task 2: Media on `Message`

**Files:**
- Create: `db/migrate/<ts>_allow_media_only_messages.rb`
- Modify: `app/models/message.rb`, `spec/factories/message_factory.rb`, `db/schema.rb`
- Test: `spec/models/message_spec.rb`, `spec/jobs/transcode_video_job_spec.rb`

**Interfaces:**
- Consumes: `PlayableMedia` (Task 1).
- Produces:
  - `Message` includes `PlayableMedia` with `playable_media :media`.
  - `Message#media?`, which is true when `media` is attached and the message is not removed.
  - Factory traits `:with_photo` (`spec/fixtures/test.jpg`) and `:with_video` (`spec/fixtures/video.mp4`).
  - `Message#media_refused(_message)`: the job has already purged the media. If the message has no caption, call `remove!` so it shows as "Message removed". Otherwise broadcast the replace so the caption stands alone. This path is rare, because the phone checks size and duration before uploading (Task 4) and only a clip whose duration the browser couldn't read reaches it.
- Migration: `change_column_null :messages, :content, true`.

- [ ] **Step 1: Write the failing model specs**

```ruby
it "is valid with media and no text" do
  expect(build(:message, :with_photo, content: nil)).to be_valid
end

it "needs text or media" do
  message = build(:message, content: "")
  expect(message).not_to be_valid
  expect(message.errors[:base]).to include("Write a message or add a photo or video")
end

it "refuses an SVG" do
  message = build(:message, content: nil)
  message.media.attach(io: file_fixture("../avatar.svg").open, filename: "a.svg", content_type: "image/svg+xml")
  expect(message).not_to be_valid
end

it "refuses a video over the size limit" do
  message = build(:message, :with_video)
  allow(message.media).to receive(:byte_size).and_return(PlayableMedia::MAX_VIDEO_BYTES + 1)
  expect(message).not_to be_valid
end

it "drops a refused video and removes a message that had no caption" do
  message = create(:message, :with_video, content: nil)
  message.media.purge
  message.media_refused("too long")
  expect(message.reload).to be_removed
end

it "is not media? once removed" do
  message = create(:message, :with_photo)
  message.remove!
  expect(message.media?).to be(false)
end
```

And in `spec/jobs/transcode_video_job_spec.rb`:

```ruby
it "broadcasts the chat bubble again once a message video can play" do
  message = create(:message, :with_video)
  expect { described_class.perform_now(message) }
    .to have_broadcasted_to(message.hunt.chat_stream) # turbo stream replace of dom_id(message)
  expect(message.reload.playback).to be_attached
end
```

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/models/message_spec.rb spec/jobs/transcode_video_job_spec.rb`
Expected: FAIL (no `media` attachment, no traits)

- [ ] **Step 3: Implement the migration, the model and the factory traits**

Replace `validates :content, presence: true` with a `content_or_media` validation using the error text above, and keep the length validation (`allow_blank: true`). Add `after_update_commit :broadcast_media_update, if: -> { media.attached? && !saved_change_to_deleted_at? }`, which runs `broadcast_replace_to(hunt.chat_stream, partial: "messages/message", locals: {message: self})`. Make the job `touch` the record after attaching playback, so that `after_update_commit` fires for messages.

- [ ] **Step 4: Run the specs again, plus the existing chat specs**

Run: `bundle exec rspec spec/models/message_spec.rb spec/jobs/transcode_video_job_spec.rb spec/requests/messages_spec.rb`
Expected: PASS

- [ ] **Step 5: Commit** — `git commit -m "Let chat messages carry a photo or video"`

---

### Task 3: Accept media in `MessagesController#create`

**Files:**
- Modify: `app/controllers/messages_controller.rb`
- Test: `spec/requests/messages_spec.rb`

**Interfaces:**
- Consumes: `Message#media` (Task 2).
- Produces: `POST /hunts/:code/messages` accepts `message[media]` as a direct-upload signed id. It is ignored unless `Flipper.enabled?(:chat_media)`. Validation errors are rendered through the existing `composer_error`. `ChatThrottle` applies unchanged.

- [ ] **Step 1: Write the failing request specs**

```ruby
context "with chat_media on" do
  before { Flipper.enable(:chat_media) }

  it "creates a photo-only message" do
    blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("../test.jpg").open, filename: "test.jpg")
    post hunt_messages_path(hunt.code), params: {message: {content: "", media: blob.signed_id}}, as: :turbo_stream
    expect(response).to have_http_status(:ok)
    expect(hunt.messages.last.media).to be_attached
  end

  it "shows the composer error for an SVG" do
    blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("../avatar.svg").open, filename: "a.svg", content_type: "image/svg+xml")
    post hunt_messages_path(hunt.code), params: {message: {content: "", media: blob.signed_id}}, as: :turbo_stream
    expect(response).to have_http_status(:unprocessable_content)
    expect(hunt.messages.count).to eq(0)
  end
end

it "ignores media when chat_media is off" do
  blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("../test.jpg").open, filename: "test.jpg")
  post hunt_messages_path(hunt.code), params: {message: {content: "hi", media: blob.signed_id}}, as: :turbo_stream
  expect(hunt.messages.last.media).not_to be_attached
end
```

Use the file's existing name-cookie setup for these examples.

- [ ] **Step 2: Run them to see them fail** — `bundle exec rspec spec/requests/messages_spec.rb` → FAIL
- [ ] **Step 3: Pass `media:` into `@hunt.messages.new` when the flag is on and the param is present**
- [ ] **Step 4: Run them to see them pass** — same command → PASS
- [ ] **Step 5: Commit** — `git commit -m "Accept a photo or video with a chat message"`

---

### Task 4: Attach button in the chat composer

**Files:**
- Create: `app/javascript/uploads/media.js`, `app/javascript/controllers/chat_media_controller.js`
- Modify: `app/javascript/controllers/submission_controller.js` (import from `uploads/media.js`), `app/views/messages/_composer.html.erb`, `app/javascript/controllers/chat_controller.js` (draft restore), `app/helpers/messages_helper.rb` (composer data attributes)
- Test: `spec/system/chat_spec.rb`

**Interfaces:**
- Produces in `uploads/media.js`, moved from `submission_controller.js` with unchanged behavior:
  - `TYPES_BY_EXTENSION`
  - `mediaType(file, acceptHint)`
  - `mediaProblem(file, {maxVideoBytes, maxVideoSeconds, acceptedTypes, acceptHint})`, which resolves to `string | null`
  - `videoDuration(file)`
  - `compressImage(file)`
- `chat-media` controller, on the composer form:
  - Values: `maxVideoBytes`, `maxVideoSeconds`, `acceptedTypes`, `directUploadUrl`.
  - Targets: `field` (hidden file input), `signedId` (hidden `message[media]`), `preview`, `send`.
  - Actions: `pick` (opens the field), `changed` (check, compress, upload, show preview), `clear`.
  - While uploading: the send button is disabled and the preview shows progress.
  - On failure: `#chat_notice_<id>` shows "Your photo couldn't be uploaded. Check your connection and try again." The caption is kept.
  - Sets `data-capturing` on the composer while the picker is open, so `live_controller`'s capture hold applies.
- Composer UI: a photo icon button left of the text field, shown only when `:chat_media` is on. It opens a native picker with `accept` = `LIBRARY_TYPES` and no `capture`. The text field placeholder becomes "Add a caption" while media is attached, and `required` drops when media is present. One attachment per message.
- `chat_controller` draft restore: it carries `{signedId, previewUrl, kind}` across a frame reload along with the text, and puts them back into the new composer's `chat-media` targets.

- [ ] **Step 1: Write the failing system specs**

```ruby
context "with chat_media on" do
  before { Flipper.enable(:chat_media) }

  it "sends a photo with a caption" do
    visit_hunt_and_open_chat
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    attach_file "chat-media-field", file_fixture("../test.jpg"), make_visible: true
    expect(page).to have_css("[data-testid='chat-media-preview'] img")
    fill_in "Message", with: "Found the inflatable Grinch"
    click_on "Send"
    expect(page).to have_css("[data-testid='chat-message'][data-own] [data-testid='chat-media'] img")
  end

  it "sends a photo with no caption" do
    # same as above without fill_in; asserts the message appears
  end

  it "keeps an attached photo when the chat reloads before sending" do
    # attach, wait for the preview, trigger the frame reload the way the existing
    # draft-restore spec does, then expect the preview and caption are still there and Send works
  end

  it "says why when an upload fails" do
    # intercept the direct upload so it fails (the submission specs' network_conditions helper);
    # expect the notice text above and the caption kept
  end
end

it "has no attach button when chat_media is off" do
  visit_hunt_and_open_chat
  expect(page).to have_no_css("[data-testid='chat-attach']")
end
```

- [ ] **Step 2: Run them to see them fail** — `bundle exec rspec spec/system/chat_spec.rb` → FAIL
- [ ] **Step 3: Extract `uploads/media.js`, build `chat-media`, wire up the composer and the draft restore**
- [ ] **Step 4: Run chat and submission system specs** (the submission specs cover the extraction)

Run: `bundle exec rspec spec/system/chat_spec.rb spec/system/submission*_spec.rb spec/system/hunt_spec.rb`
Expected: PASS

- [ ] **Step 5: Real-device check.** Attach a camera-roll photo and a 20-second video from an Android phone and an iPhone against the dev server on `lvh.me`. Headless Chrome cannot reproduce untyped camera files or the camera-return refresh.
- [ ] **Step 6: Commit** — `git commit -m "Attach a photo or video from the chat composer"`

---

### Task 5: Media in chat bubbles and a full-screen viewer

**Files:**
- Create: `app/views/messages/_media.html.erb`, `app/views/messages/_viewer.html.erb`, `app/javascript/controllers/media_viewer_controller.js`
- Modify: `app/views/messages/_message.html.erb`, `app/views/messages/_chat.html.erb` (render the viewer inside the permanent chat element so hunt, remote and phone-presenter pages all have it), `app/javascript/controllers/chat_controller.js` (Escape guard), `app/helpers/messages_helper.rb`
- Test: `spec/system/chat_spec.rb`, `spec/helpers/messages_helper_spec.rb`

**Interfaces:**
- Consumes: `Message#media?`, `#image?`, `#video?`, `#processing_video?`, `#small_variant_url`, `#large_variant_url`, `#media_url`, `#poster_url`, `#media_aspect_ratio`.
- Produces:
  - `_media.html.erb` (locals `message:`, `size:` = `:bubble` or `:screen`).
    - Photo: a `<button data-testid="chat-media">` holding the small variant image, at most 240 px tall in a bubble or 220 px on the screen sidebar, using `aspect-ratio` from `media_aspect_ratio`.
    - Video: the poster with a play glyph.
    - Processing video: a neutral tile reading "Processing video".
    - The button carries `data-action="media-viewer#open"` plus the data the viewer needs. A helper builds these attributes: `media_viewer_data(message)` returns `{media_viewer_src:, media_viewer_kind: "image"|"video", media_viewer_poster:, media_viewer_caption:, media_viewer_message_id:}`.
  - The caption renders under the media inside the same bubble.
  - `_viewer.html.erb` is a `<dialog data-testid="media-viewer">` that fills the viewport (`w-dvw h-dvh max-w-none max-h-none bg-black`). It has the media at `object-contain`, a close button, and the sender and caption at the bottom. Task 7 adds the remote-holder slot.
  - `media-viewer` controller:
    - `open(event)` builds an `<img>` (large variant) or a `<video controls playsinline autoplay>` (`media_url`, poster), then calls `showModal()`.
    - `close()` pauses and clears the media.
    - The backdrop click closes it.
    - The `close` event re-focuses the opening button.
  - `chat_controller#keydown` ignores Escape while `document.querySelector("[data-testid='media-viewer'][open]")` exists.

- [ ] **Step 1: Write the failing specs**

```ruby
it "enlarges a chat photo to fill the screen and closes back to the chat" do
  create(:message, :with_photo, hunt:, content: "Look")
  visit_hunt_and_open_chat
  find("[data-testid='chat-media']").click
  expect(page).to have_css("[data-testid='media-viewer'][open] img")
  page.driver.browser.action.send_keys(:escape).perform
  expect(page).to have_no_css("[data-testid='media-viewer'][open]")
  expect(page).to have_css("[data-testid='chat-sheet'].modal-open")
end

it "plays a chat video in the viewer" do
  # :with_video message with playback attached; click; expect video[src] in the open viewer
end

it "shows a processing tile until the video can play, then the poster" do
  # :with_video message without playback; expect "Processing video"; run TranscodeVideoJob;
  # expect the poster image to replace it without reloading the page
end
```

Helper spec: `media_viewer_data` returns `kind: "video"` and a poster for a transcoded video, and `kind: "image"` and the large variant path for a photo.

- [ ] **Step 2: Run them to see them fail** — `bundle exec rspec spec/system/chat_spec.rb spec/helpers/messages_helper_spec.rb` → FAIL
- [ ] **Step 3: Build the partials, the helper and the controller, and add the Escape guard**
- [ ] **Step 4: Run them to see them pass, plus `erb_lint`**

Run: `bundle exec rspec spec/system/chat_spec.rb spec/helpers/messages_helper_spec.rb && bundle exec erb_lint app/views/messages`
Expected: PASS, no lint offenses

- [ ] **Step 5: Commit** — `git commit -m "Show chat photos and videos inline and enlarge them to fill the screen"`

---

### Task 6: Keep the big-screen chat for the whole show

**Files:**
- Modify: `app/models/hunt.rb` (`SCREEN_CHAT_TTL` and the time filter in `screen_chat_messages`), `app/views/presentations/_screen_chat.html.erb`, `app/javascript/controllers/screen_chat_controller.js`
- Test: `spec/models/hunt_spec.rb`, `spec/system/screen_chat_spec.rb`

**Interfaces:**
- Produces:
  - `Hunt#screen_chat_messages` returns the newest `SCREEN_CHAT_LIMIT` (8) visible messages with no age filter. `SCREEN_CHAT_TTL` is deleted.
  - `screen-chat` controller drops `ttl` and `now` values, the timers and `leave`. It keeps `admit` (reduced to the welcome check and trim), `prune`, `trim` and `reconcile`.
  - The sidebar renders media with `_media.html.erb` at `size: :screen`. It never autoplays: a video shows its poster.
  - Footer copy: "Chat from your phone. Photos and videos show up here too." (the second sentence only when `:chat_media` is on).

- [ ] **Step 1: Update the specs**

Replace the existing "drops after a minute" examples in `spec/system/screen_chat_spec.rb` and `spec/models/hunt_spec.rb` with:

```ruby
it "keeps an old message on the big screen" do
  create(:message, hunt:, content: "From the start", created_at: 45.minutes.ago)
  visit_big_screen
  expect(page).to have_css("[data-testid='screen-chat-list']", text: "From the start")
end

it "shows only the newest eight" do
  9.times { |i| create(:message, hunt:, content: "m#{i}") }
  visit_big_screen
  expect(page).to have_no_css("[data-testid='screen-chat-list']", text: "m0")
  expect(page).to have_css("[data-testid='screen-chat-list']", text: "m8")
end

it "shows a chat photo in the sidebar" do
  Flipper.enable(:chat_media)
  create(:message, :with_photo, hunt:, content: nil)
  visit_big_screen
  expect(page).to have_css("[data-testid='screen-chat-list'] [data-testid='chat-media'] img")
end
```

- [ ] **Step 2: Run them to see them fail** — `bundle exec rspec spec/system/screen_chat_spec.rb spec/models/hunt_spec.rb` → FAIL
- [ ] **Step 3: Remove the expiry and render the sidebar media**
- [ ] **Step 4: Run them to see them pass, plus the presenter system spec** — `bundle exec rspec spec/system/screen_chat_spec.rb spec/models/hunt_spec.rb spec/system/presenter_spec.rb spec/system/big_screen_fit_spec.rb` → PASS
- [ ] **Step 5: Commit** — `git commit -m "Keep the party chat on the big screen for the whole show"`

---

### Task 7: Put a chat photo or video on the big screen from the remote

**Files:**
- Create: `db/migrate/<ts>_add_spotlight_message_to_hunts.rb`, `app/views/presentations/_spotlight.html.erb`
- Modify: `app/models/hunt.rb`, `app/models/message.rb` (`remove!` clears the spotlight), `app/controllers/presentations_controller.rb`, `config/routes.rb`, `app/views/hunts/presenter.html.erb`, `app/views/presentations/remote.html.erb`, `app/views/messages/_viewer.html.erb`, `app/javascript/controllers/media_viewer_controller.js`
- Test: `spec/models/hunt_spec.rb`, `spec/requests/presentations_spec.rb`, `spec/system/presenter_spec.rb`

**Interfaces:**
- Migration: `add_reference :hunts, :spotlight_message, foreign_key: {to_table: :messages, on_delete: :nullify}, null: true`.
- `Hunt`:
  - `belongs_to :spotlight_message, class_name: "Message", optional: true`.
  - `spotlight!(message)` raises `ArgumentError` unless the message is in this hunt and `media?`. It then calls `update!` and `broadcast_presentation_update`.
  - `clear_spotlight!` does nothing if the spotlight is already clear, else `update!` and broadcast.
  - `present!(slide_key)` also sets `spotlight_message_id: nil`.
- `Message#remove!` calls `hunt.clear_spotlight!` when `hunt.spotlight_message_id == id`.
- Routes, inside `resource :presentation`: `patch :spotlight` and `delete :spotlight, action: :clear_spotlight`. Both sit behind `require_remote`. `PATCH` takes `message_id`; an unknown message or one without media returns 422.
- `_spotlight.html.erb`, rendered by `presenter.html.erb` when `@big_screen && @hunt.spotlight_message&.media?`:
  - A `fixed inset-0 z-40 bg-black` layer over the slide and the sidebar, with `data-testid="spotlight"`.
  - Photo: the large variant, `object-contain`.
  - Video: `video_tag` with the `playback` controller (`follow: true`, `state: "playing"`, `muted: hunt.presentation_muted`), looping, and the existing "Tap to enable sound" fallback.
  - Bottom caption: sender name, team, and caption.
- Viewer (Task 5 dialog): when the viewer holds the remote (`hunt.remote_holder?(cookies[:user_id])`, passed into `_chat` as a data value), the viewer shows "Show on big screen". If that message is already spotlighted, it shows "Take it off the big screen" instead. The buttons send the PATCH or DELETE with the remote controller's `send` pattern (fetch with the CSRF token).
- Remote page: while something is spotlighted, a marigold bar under the top nav (`data-testid="spotlight-bar"`) shows a small thumbnail, an eyebrow "On the big screen", the line "<sender>'s photo, <team>" (or "video"; organizer messages say "Organizer" instead of a team), and a "Take it down" button. Under Next/Previous, while a spotlight is up, a line reads "Next or Previous also takes the photo down." (or "video").
- Overlay layout: the media fills the screen at `object-contain`. The caption block sits bottom-left: an eyebrow "From the party chat" with a chat icon in the flag colour, the caption as a large display line (omitted when there is no caption), then the sender's avatar, name and team.
- Viewer button copy: "Show on big screen" with a TV icon, full width in the flag colour, and under it "You have the remote, so only you see this button." When already spotlighted: "Take it off the big screen".

- [ ] **Step 1: Write the failing specs**

Model (`spec/models/hunt_spec.rb`):

```ruby
it "spotlights a chat photo and clears it on the next slide" do
  message = create(:message, :with_photo, hunt:)
  hunt.spotlight!(message)
  expect(hunt.reload.spotlight_message).to eq(message)
  hunt.present!(hunt.presentation.next_key)
  expect(hunt.reload.spotlight_message).to be_nil
end

it "will not spotlight a text-only message" do
  expect { hunt.spotlight!(create(:message, hunt:)) }.to raise_error(ArgumentError)
end

it "clears the spotlight when the organizer removes that message" do
  message = create(:message, :with_photo, hunt:)
  hunt.spotlight!(message)
  message.remove!
  expect(hunt.reload.spotlight_message_id).to be_nil
end
```

Requests (`spec/requests/presentations_spec.rb`): the remote holder's PATCH returns 204 and sets the spotlight. A non-holder gets the same refusal as the other remote actions. A text-only `message_id` gets 422. DELETE returns 204 and clears it.

System (`spec/system/presenter_spec.rb`):

```ruby
it "puts a chat photo full screen on the big screen from the remote" do
  Flipper.enable(:chat_media)
  message = create(:message, :with_photo, hunt:, content: "Bonus: snow angel")
  big_screen = open_big_screen_window
  as_remote_holder do
    open_chat_on_remote
    find("[data-testid='chat-media']").click
    click_on "Show on big screen"
  end
  within_window(big_screen) do
    expect(page).to have_css("[data-testid='spotlight'] img")
    expect(page).to have_css("[data-testid='spotlight']", text: "Bonus: snow angel")
  end
  as_remote_holder { click_on "Take it down" }
  within_window(big_screen) { expect(page).to have_no_css("[data-testid='spotlight']") }
end

it "drops the spotlight when the organizer removes the message" do
  # spotlight via model, visit big screen, remove! the message, expect no spotlight
end

it "shows a new remote holder what is on the big screen" do
  # spotlight, hand_remote_to!(other), visit remote as other, expect spotlight-bar with Take it down
end
```

`open_big_screen_window`, `as_remote_holder` and `open_chat_on_remote` stand in for the existing two-window and remote helpers in `presenter_spec.rb`. Use those helpers, and add only what is missing. Wait for `turbo-cable-stream-source[connected]` on the big screen before acting on the remote.

- [ ] **Step 2: Run them to see them fail** — `bundle exec rspec spec/models/hunt_spec.rb spec/requests/presentations_spec.rb spec/system/presenter_spec.rb` → FAIL
- [ ] **Step 3: Implement the migration, model, routes, controller actions, overlay, viewer buttons and remote bar**
- [ ] **Step 4: Run them to see them pass, plus everything presenter- and chat-related**

Run: `bundle exec rspec spec/models spec/requests/presentations_spec.rb spec/requests/presenter_spec.rb spec/system/presenter_spec.rb spec/system/screen_chat_spec.rb spec/system/chat_spec.rb`
Expected: PASS

- [ ] **Step 5: Commit** — `git commit -m "Let the remote put a chat photo or video on the big screen"`

---

### Task 8: Full suite and rollout

- [ ] **Step 1: Run the full suite** — `bundle exec rspec` → 0 failures (use `timeout -k 10 1800` in case GoodJob stalls)
- [ ] **Step 2: Lint** — `bundle exec standardrb && bundle exec erb_lint --lint-all` → no offenses
- [ ] **Step 3: Rehearse on real devices.** Run a dev hunt with 2 phones, a laptop as the big screen and a phone as the remote. Send a photo and a 30-second video, enlarge both on a phone, spotlight both, then remove one while it is spotlighted.
- [ ] **Step 4: Open the PR.** After merge, enable `:chat_media` in production Flipper for the holiday hunt only after the rehearsal passes.
