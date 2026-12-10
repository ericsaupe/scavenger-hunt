# Bonus Points Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the remote holder give or take points from teams on a "Bonus points" slide right before the finale, show each adjustment live on the big screen, and count adjustments in every score.

**Architecture:** A `ScoreAdjustment` row per adjustment (team, points, optional reason). `Presentation` gains a `"bonus"` key before `"finale"` and a `Presentation::Bonus` slide. A new `ScoreAdjustmentsController` behind the existing remote-holder gate creates and destroys rows; the model's commit callback refreshes the presenter stream (big screen, remote, watchers morph) and the team's score partial. `Hunt#results` and `Team#score` add the sums.

**Tech Stack:** Rails 8, Postgres, Turbo (refresh morph over `hunt.presenter_stream`), Stimulus (`remote_controller.js`), Tailwind v4 + daisyUI, RSpec (request + Selenium system specs), standardrb, erb_lint.

**Spec:** `docs/superpowers/specs/2026-12-09-bonus-points-design.md`

## Global Constraints

- No totals, ranks or margins on the bonus slide (big screen, watchers) or in the remote's bonus panel.
- Points: whole number, not zero, between −999 and 999 (Claude's bound, so a stray keypress can't overflow the integer column).
- Reason: optional, stripped, blank stored as `nil`, at most 60 characters.
- Adjustments never enqueue `LeadChangeJob`.
- Adjustments are never locked: not by the sealed finale, not after `reveal_results!`. The only gate is `hunt.remote_holder?(cookies[:user_id])`.
- Quick-amount chips are exactly `+5`, `+10`, `−5`, `−10`; they only set the points field, which stays freely editable.
- Bonus slide label/title: `"Bonus points"`. Empty state copy: `"Any bonus points will appear here"`. Remote submit button: `"Add to the big screen"`.
- Signed amounts render with a real minus sign: `+10`, `−5` (U+2212).
- No code comments unless explaining something genuinely tricky (user rule).
- Run `yarn build:css` after adding Tailwind classes and before system specs.

## Review Focus

1. **Junk points from the remote** (`"abc"`, `"2.5"`, `"99999999999"`, `""`): expect 422 with no row and no 500. Pinned in Task 1 (model) and Task 4 (request).
2. **A team from another hunt, or an unknown team id**: expect 404, nothing created. Pinned in Task 4.
3. **Removing an adjustment twice** (double tap, or the big screen and remote racing): expect the second DELETE to return 404 without raising, and the remote to stay usable. Pinned in Task 4.
4. **The sealed finale leaking through the bonus slide**: the bonus slide must not print any team's total. Pinned in Task 3 (request spec asserts the score text is absent).
5. **A long list on the big screen** (16 adjustments at 1280×720): every row visible, page does not scroll. Pinned in Task 6.

---

### Task 1: ScoreAdjustment model and team score

**Files:**
- Create: `db/migrate/20261209120000_create_score_adjustments.rb`
- Create: `app/models/score_adjustment.rb`
- Create: `spec/factories/score_adjustment_factory.rb`
- Create: `spec/models/score_adjustment_spec.rb`
- Modify: `app/models/team.rb` (association, `#score`)
- Modify: `app/models/hunt.rb` (association)
- Modify: `spec/models/team_spec.rb`

**Interfaces:**
- Produces: `ScoreAdjustment` (`team_id`, `points:integer`, `reason:string|nil`, timestamps); `ScoreAdjustment::REASON_LIMIT = 60`, `ScoreAdjustment::POINTS_RANGE = -999..999`; `ScoreAdjustment#signed_points -> String` (`"+10"`, `"−5"`); `Team#score_adjustments`; `Hunt#score_adjustments` (through teams); `Team#score` includes adjustments; factory `:score_adjustment` (team, points 5).

- [ ] **Step 1: Write the failing model specs**

```ruby
RSpec.describe ScoreAdjustment do
  let(:hunt) { create(:hunt) }
  let(:team) { create(:team, hunt:) }

  it "accepts a signed whole number and an optional reason" do
    expect(build(:score_adjustment, team:, points: -3, reason: nil)).to be_valid
  end

  it "rejects zero, fractions, text and numbers outside -999..999" do
    [0, 2.5, "abc", "", 1000, -1000, 99_999_999_999].each do |points|
      expect(build(:score_adjustment, team:, points:)).not_to be_valid, "accepted #{points.inspect}"
    end
  end

  it "strips the reason, stores blank as nil and caps it at 60 characters" do
    expect(create(:score_adjustment, team:, reason: "  Best costume ").reason).to eq("Best costume")
    expect(create(:score_adjustment, team:, reason: "   ").reason).to be_nil
    expect(build(:score_adjustment, team:, reason: "x" * 61)).not_to be_valid
  end

  it "formats points with a sign" do
    expect(build(:score_adjustment, points: 10).signed_points).to eq("+10")
    expect(build(:score_adjustment, points: -5).signed_points).to eq("−5")
  end

  it "refreshes the presenter and the team's score without a lead-change push" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    adjustment = create(:score_adjustment, team:, points: 4)
    adjustment.destroy!

    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with(hunt.presenter_stream).twice
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(team, hash_including(partial: "teams/score")).twice
    expect(LeadChangeJob).not_to have_been_enqueued
  end
end
```

In `spec/models/team_spec.rb`, add: `Team#score` for a team with one found 3-point item plus adjustments `+5` and `−2` equals `6`.

- [ ] **Step 2: Run to verify failure**

Run: `bundle exec rspec spec/models/score_adjustment_spec.rb spec/models/team_spec.rb`
Expected: FAIL, `uninitialized constant ScoreAdjustment`.

- [ ] **Step 3: Migration**

`create_table :score_adjustments` with `t.references :team, null: false, foreign_key: {on_delete: :cascade}`, `t.integer :points, null: false`, `t.string :reason`, `t.timestamps`. Run `bin/rails db:migrate` and `RAILS_ENV=test bin/rails db:migrate` and commit `db/schema.rb`.

- [ ] **Step 4: Implement the model and associations**

- `ScoreAdjustment belongs_to :team`; `validates :points, numericality: {only_integer: true, other_than: 0, in: POINTS_RANGE}`; `normalizes :reason, with: ->(r) { r.strip.presence }`; `validates :reason, length: {maximum: REASON_LIMIT}`.
- `after_commit` (create and destroy): `team.hunt.broadcast_presentation_update` and `team.broadcast_replace(partial: "teams/score")`.
- `Team has_many :score_adjustments, dependent: :delete_all`; `Team#score` adds `score_adjustments.sum(:points)`.
- `Hunt has_many :score_adjustments, through: :teams`.
- Factory `:score_adjustment` with `team` and `points { 5 }`.

- [ ] **Step 5: Run to verify pass**

Run: `bundle exec rspec spec/models/score_adjustment_spec.rb spec/models/team_spec.rb`
Expected: all green.

- [ ] **Step 6: Commit** `Add score adjustments for teams`

---

### Task 2: Results count adjustments

**Files:**
- Modify: `app/models/hunt.rb` (`#results`)
- Modify: `app/views/hunts/_leaderboard.html.erb`
- Modify: `spec/models/hunt_spec.rb` (`#results`, `#leader`)
- Modify: `spec/requests/` results coverage (use the existing spec that renders `/results`; `spec/system/results_spec.rb` if no request spec covers the leaderboard table)

**Interfaces:**
- Consumes: `Hunt#score_adjustments`, `ScoreAdjustment#points`.
- Produces: each `Hunt#results` entry gains `adjustments: Integer` (sum, 0 when none); `score` = photo points with points + adjustments; ranking sorts on that `score`. `total_score` and `deductions` keep their current meaning.

- [ ] **Step 1: Write failing specs**

- Update the existing exact-hash expectation in `describe "#results"` to include `adjustments: 0`.
- New example: two teams, team A has 6 photo points and team B 4. Give B `+5` and A `−1`. Expect `results.map { _1[:name] }` to be `[B, A]`, B's `score` to be 9 and `adjustments` to be 5, and A's `score` to be 5 and `adjustments` to be −1.
- New example: a denied photo plus an adjustment on the same team. Expect `score == total_score - deductions + adjustments`.
- `#leader` returns the team that leads only because of an adjustment.
- Results page: when any team has a non-zero adjustment, the table has an `Adjustments` header, a signed value (`+5`) in that column, and a Final Score that includes it. When no team has deductions or adjustments, the table keeps a single `Score` header.

- [ ] **Step 2: Run to verify failure**

Run: `bundle exec rspec spec/models/hunt_spec.rb`
Expected: FAIL on the new examples and the missing `adjustments:` key.

- [ ] **Step 3: Implement**

- In `Hunt#results`, add one grouped query: `ScoreAdjustment.where(team: teams).group(:team_id).sum(:points)`.
- In `_leaderboard.html.erb`, switch the multi-column layout on `with_deductions || with_adjustments`. When adjustments exist, add an `Adjustments` column between Deductions and Final Score: signed value, `text-success` when positive and `text-error` when negative. Render the Deductions column only when deductions exist.

- [ ] **Step 4: Run to verify pass.** Same command plus the results spec you touched.

- [ ] **Step 5: Commit** `Count score adjustments in results`

---

### Task 3: The bonus slide in the deck

**Files:**
- Modify: `app/models/presentation.rb`
- Create: `app/views/presentations/_bonus.html.erb`
- Modify: `app/views/presentations/_up_next.html.erb`, `app/views/presentations/_remote_thumb.html.erb`, `app/views/presentations/remote.html.erb` (current-slide thumb block)
- Modify: `spec/requests/presentations_spec.rb`, `spec/requests/presenter_spec.rb`, `spec/system/presenter_spec.rb`, `spec/system/chat_spec.rb` (slide counts)

**Interfaces:**
- Consumes: `Hunt#score_adjustments`, `ScoreAdjustment#signed_points`.
- Produces: `Presentation::BONUS = "bonus"`. `keys` ends `[..., "bonus", "finale"]` when non-empty and stays `[]` when empty. `Presentation::Bonus < Slide` has `partial` (`"presentations/bonus"`), `label` and `title` (`"Bonus points"`), `subtitle` (`"None yet"` / `"3 adjustments"`) and `adjustments` (the hunt's adjustments with `:team`, oldest first, memoized).

- [ ] **Step 1: Write failing specs**

- `presentations_spec.rb` "walks title card, photos and finale in order": the expected keys gain `"bonus"` before `"finale"`.
- `presenter_spec.rb`, new example "shows the bonus slide with adjustments and no totals":
  - Set `presentation_slide: "bonus"` and add one adjustment `+10 "Best costume"` and one `−5` with no reason.
  - GET the big screen.
  - Body includes `"Bonus points"`, both team names, `"+10"`, `"Best costume"`, `"−5"` and `data-testid="bonus"`.
  - Body has one `data-testid="bonus-entry"` per adjustment, each with `id="score_adjustment_<id>"`.
  - Body does **not** include `"#{team.score} point"`.
- `presenter_spec.rb`: with no adjustments, the bonus slide body includes `"Any bonus points will appear here"`.
- Update every hard-coded `"N of M"` count in the four spec files above to M+1. Find them with `grep -rn 'of [0-9]' spec/requests spec/system`. Where a spec presses Next from the last photo expecting the finale, it now expects `"Bonus points"` first.

- [ ] **Step 2: Run to verify failure**

Run: `bundle exec rspec spec/requests/presentations_spec.rb spec/requests/presenter_spec.rb`
Expected: FAIL.

- [ ] **Step 3: Implement**

- `keys` appends `BONUS, FINALE`. `slide(key)` maps `BONUS` to `Bonus.new(self, key)`.
- `_bonus.html.erb` follows the finale's structure: `#current_slide`, `static_confetti` at low opacity, and a card `id="bonus_card" data-print` so the transition controller drops it in like other slides. It has a "Before the reveal" kicker in `text-flag`, an `h2.display` "Bonus points", a subline "Extra points and penalties from the organizer.", and the entries list (`data-testid="bonus"`).
- Each entry (`data-testid="bonus-entry"`, `id` from `dom_id(adjustment)`) shows the `team_avatar`, the team name, the reason when present, and `signed_points` large in `.display tabular-nums`: `text-success` for positive, `text-error` for negative. Entries carry `animate-pop`. Morph keeps existing ids, so only new rows pop.
- With no entries, show the dashed empty state with the fixed copy.
- Up next, the remote thumb and the remote's current thumb each get a `Presentation::Bonus` branch with a `:plus` icon (or the closest existing icon helper name) on `bg-flag`. In up next, the subtitle is `slide.subtitle`.

- [ ] **Step 4: `yarn build:css`, then run the specs above plus `spec/system/presenter_spec.rb spec/system/chat_spec.rb`.** Expected: green.

- [ ] **Step 5: Commit** `Add a bonus points slide before the finale`

---

### Task 4: Endpoints for adding and removing

**Files:**
- Create: `app/controllers/concerns/remote_control.rb`
- Modify: `app/controllers/presentations_controller.rb` (use the concern)
- Create: `app/controllers/score_adjustments_controller.rb`
- Modify: `config/routes.rb`
- Create: `spec/requests/score_adjustments_spec.rb`

**Interfaces:**
- Produces: `RemoteControl` concern holding the existing `set_hunt` and `require_remote` (moved verbatim from `PresentationsController`). Routes are `POST /scavenger_hunts/:hunt_code/score_adjustments` (`hunt_score_adjustments_path`) and `DELETE /scavenger_hunts/:hunt_code/score_adjustments/:id` (`hunt_score_adjustment_path`), declared as `resources :score_adjustments, only: %i[create destroy]` inside `resources :hunts`. Create takes JSON `{score_adjustment: {team_id, points, reason}}`. Responses: `201` with `{id:}` on create, `204` on destroy, `422` with `{errors: [full messages]}` for an invalid adjustment, `404` for an unknown team or adjustment, `403` without the remote.

- [ ] **Step 1: Write failing request specs**

- Create as the remote holder: 201, one row with the given points and reason, and `broadcast_refresh_to` received with the presenter stream.
- Create as a viewer (`cookies[:user_id] = "viewer"`): 403, no row.
- Create with `points` of `"abc"`, `"2.5"`, `"99999999999"`, `""` or `0`: 422, `errors` non-empty, no row.
- Create with a team from another hunt, or `team_id: 0`: 404, no row.
- Create while the finale is sealed (`lock_password` set) and again after `hunt.reveal_results!`: 201 both times.
- Destroy as the remote holder: 204, row gone. Destroy the same id again: 404.
- Destroy an adjustment belonging to another hunt's team: 404, row still there.
- Existing `presentations_spec.rb` still passes unchanged after the concern extraction.

- [ ] **Step 2: Run to verify failure.** `bundle exec rspec spec/requests/score_adjustments_spec.rb` should FAIL with a routing error.

- [ ] **Step 3: Implement**

- Look up the team and adjustment only through `@hunt.teams.find` and `@hunt.score_adjustments.find`, so another hunt's records 404.
- Use `params.expect(score_adjustment: [:team_id, :points, :reason])`.
- Handle `ActiveRecord::RecordNotFound` the way Rails already does (404).

- [ ] **Step 4: Run to verify pass.** `bundle exec rspec spec/requests/score_adjustments_spec.rb spec/requests/presentations_spec.rb`

- [ ] **Step 5: Commit** `Let the remote add and remove bonus points`

---

### Task 5: The remote's bonus panel

**Files:**
- Create: `app/views/presentations/_bonus_panel.html.erb`
- Modify: `app/views/presentations/remote.html.erb` (render the panel when `@slide.is_a?(Presentation::Bonus)`)
- Modify: `app/helpers/presentation_helper.rb` (`remote_data` gains `remote_adjustments_url_value: hunt_score_adjustments_path(code)`)
- Modify: `app/javascript/controllers/remote_controller.js`
- Create: `spec/system/bonus_points_spec.rb`

**Interfaces:**
- Consumes: the Task 4 routes and response shapes, and `Presentation::Bonus#adjustments`.
- Produces: Stimulus actions `remote#addAdjustment` (form submit), `remote#quickAmount` (chip click; reads `data-amount`) and `remote#removeAdjustment` (reads `data-url` and `data-label`). Targets: `adjustmentForm`, `points`, `adjustmentError`.

- [ ] **Step 1: Write the failing system spec** (`spec/system/bonus_points_spec.rb`)

Set up a hunt with two teams, a found photo each and `lock_password`. Take the remote with the password, as the existing reveal spec does. Open a `using_session(:big_screen)` on `?screen=big` and wait for `turbo-cable-stream-source[connected]`. Then:

1. **Adds a bonus that lands on the big screen:**
   - Navigate the remote to "Bonus points".
   - Select team B, tap the `+10` chip, then change points to `3`. This proves the chips only suggest.
   - Fill in the reason "Best costume" and click "Add to the big screen".
   - The big screen shows a `bonus-entry` with team B, `+3` and "Best costume".
   - The remote's list shows it, and the points and reason fields are cleared.
   - The remote shows no `"point"` totals.
2. **Rejects zero inline:**
   - Clear the points field, type `0` and submit.
   - The remote shows "Points must be other than 0" (or the model's message) in `adjustmentError`, and nothing is added.
3. **Removes a bonus everywhere:**
   - Click Remove, accept the confirm, and expect the entry gone on both screens.
4. **Corrects after the reveal:**
   - Before the reveal, team A leads.
   - Reveal the winners; the big screen names A.
   - Press Previous to reach "Bonus points" and add enough points to B to overtake A.
   - Press Next; the big screen's `winner-name` is B, and the results page lists B first.

- [ ] **Step 2: Run to verify failure.** `bundle exec rspec spec/system/bonus_points_spec.rb`

- [ ] **Step 3: Implement**

- **Panel layout.** Wrap the panel in the reveal panel's frame (`rounded-3xl border-[1.5px] border-flag/50 bg-white/5 p-4`, `data-testid="bonus-panel"`). Inside the form:
  - A team `<select>` (labelled "Team", `@hunt.teams.order(:name)`).
  - A points `<input type="number" step="1" inputmode="numeric">` (labelled "Points").
  - A reason `<input maxlength="60">` (labelled "Reason (optional)").
  - The four chips (`data-amount="5|10|-5|-10"`).
  - The error line.
  - The submit button.
- **Adjustments list.** Below the form, list the adjustments newest first. Each row shows the team, the reason, `signed_points`, and a Remove button with `data-url` set to `hunt_score_adjustment_path(...)` and `data-label` set to "Remove +10 for The Otters from every screen?".
- **`send` changes.** Make `send` return the `Response` (still `false` on a network failure or when a request is already in flight). Update the existing callers that test truthiness (`screenChat`) to check `response?.ok`.
- **`addAdjustment`.**
  1. `preventDefault`.
  2. POST the JSON body.
  3. On ok, reset the points and reason fields.
  4. On a 422, show `errors.join(" ")` in `adjustmentError`.
  5. The list itself updates through the broadcast refresh.
- **`removeAdjustment`.** `confirm(label)`, then DELETE. A 404 is treated as done.
- **Keyboard.** The keydown guard already ignores `input` and `textarea`. Add `select` so arrow keys in the team picker don't change slides.

- [ ] **Step 4: `yarn build && yarn build:css`, then run the spec.** Expected: green.

- [ ] **Step 5: Commit** `Give and take bonus points from the remote`

---

### Task 6: Fit a long list on the big screen

**Files:**
- Modify: `app/views/presentations/_bonus.html.erb`
- Modify: `spec/system/big_screen_fit_spec.rb` (or a new example in `bonus_points_spec.rb`)

**Interfaces:**
- Consumes: Task 3's partial and `Presentation::Bonus#adjustments`.

- [ ] **Step 1: Write the failing spec.** Create 16 adjustments across teams, some with 60-character reasons and a 40-character team name. Set `presentation_slide: "bonus"`, use `emulate_viewport(1280, 720)` and visit the big screen. Then assert:
  - all 16 `bonus-entry` rows have `getBoundingClientRect().bottom <= innerHeight`;
  - `document.documentElement.scrollHeight <= innerHeight + 1`;
  - no entry's text overflows its row (`scrollWidth <= clientWidth` on the name and reason).

- [ ] **Step 2: Run to verify failure.**

- [ ] **Step 3: Implement.**
  - Above 6 entries, use two columns at `@5xl`.
  - Above 8 entries, use a compact row size: smaller avatar, amount and padding.
  - Truncate the name and reason with `truncate`.
  - Keep the heading beside the list at `@3xl` and above, and stacked on phones.

- [ ] **Step 4: `yarn build:css`, then run to verify pass.**

- [ ] **Step 5: Commit** `Fit a long bonus list on the big screen`

---

### Task 7: Full verification

- [ ] **Step 1:** `bundle exec standardrb` should report no offenses.
- [ ] **Step 2:** `bundle exec erb_lint --lint-all` should report no errors (multi-line data hashes belong in a helper; see `remote_data`).
- [ ] **Step 3:** `bundle exec rspec`. The full suite should be green. If an unrelated failure appears, check whether it also fails on a clean `main` before touching it.
- [ ] **Step 4:** Commit any lint fixes as `Tidy bonus points for the linters`.
