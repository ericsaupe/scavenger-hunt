# Bonus points before the winner reveal

## Intent

At the end of the show, just before the winners are revealed, the coordinator
wants a moment to award or deduct points from teams: judged extras, penalties,
settled disputes. The audience watches each adjustment land on the big screen,
so when the finale names the winner nobody is surprised by a score they could
not account for. The finale and every other score in the app include the
adjustments.

## Goals

- The coordinator, holding the remote, can give any team a positive or
  negative number of points with an optional short reason.
- Each adjustment appears on the big screen (and on phones watching the
  presenter) as soon as it is saved: team avatar, team name, a large `+10` or
  `−5`, and the reason when there is one.
- A team can receive several adjustments; each is its own line.
- A mistaken adjustment can be removed from the remote, and its line leaves the
  big screen.
- The finale, the results page leaderboard and a team's own score all count
  adjustments.
- Adjustments stay open after the winners are revealed. The coordinator goes
  back to the bonus slide with Previous and makes the change there, in front of
  everyone, and the finale and results page follow.

## Non-goals

- No preview of how an adjustment changes standings or totals, for the
  coordinator or the audience. The bonus slide and the adjustment controls
  never show a total, a rank or a margin.
- No editing an adjustment in place. Remove and add again.
- No adjustments outside the presenter remote (no admin form on the results
  page).
- No coordinator-only or quiet corrections. Every change, before or after the
  reveal, is made on the bonus slide where the audience sees it.
- Adjustments never trigger the lead-change push notification. Whether lead
  notifications exist at all is a separate follow-up (issue #405).

## Anti-goals

- The bonus slide must not leak standings while the finale is sealed.
- Adding points must not feel slow on stage; the remote keeps to one short form.

## Approaches considered

- **A. A `score_adjustments` table (chosen).** One row per adjustment: hunt,
  team, points, optional reason. Several per team, each its own line on screen,
  each removable on its own. `Hunt#results` sums them alongside photo points.
- **B. `bonus_points` and `bonus_reason` columns on `teams`.** Less code, but a
  team gets one number and one reason, and changing it edits a number in place
  rather than landing a new adjustment in front of the audience.

Eric picked A.

## Design

### Data

New model `ScoreAdjustment` (table `score_adjustments`):

- `team_id` (references teams, not null, indexed, `on_delete: :cascade`)
- `points` integer, not null, validated as a non-zero integer
- `reason` string, optional, stripped, blank stored as nil, max length around
  60 characters so it fits on one line of the big screen
- timestamps

`Team has_many :score_adjustments, dependent: :destroy`;
`Hunt has_many :score_adjustments, through: :teams`.

### Scoring

- `Hunt#results` adds each team's adjustment sum to `score`. Each result also
  carries `adjustments:` (the sum) so the results page can show it.
  `total_score` and `deductions` keep their current meaning (photo points
  before and after downvote denials); `score` becomes photo points with
  points + adjustments. Ranking sorts on the new `score`.
- `Hunt#leader` and `LeadChangeJob` use `results`, so a later lead-change
  check counts adjustments, but creating or removing an adjustment does not
  enqueue `LeadChangeJob` (Claude's call: a push naming the leader mid-show
  would spoil the reveal).
- `Team#score` includes the team's adjustments, so the team page matches.
  Creating or removing an adjustment re-broadcasts that team's score partial
  (today only a team update does).
- Scores may go negative; nothing clamps them.

### The slide

`Presentation#keys` gains `"bonus"` immediately before `"finale"` whenever the
deck is non-empty. It is always present, whether or not any adjustments exist,
so the coordinator can add them when they reach it and skip it with Next.

`Presentation::Bonus < Slide`: `label` "Bonus points", `title` "Bonus points",
`subtitle` a count ("3 adjustments" / "None yet"), `partial`
`presentations/bonus`. It lists the hunt's adjustments oldest first with their
teams.

Big screen (`presentations/_bonus.html.erb`): a heading "Bonus points" and the
list of adjustments, each row: team avatar, team name, reason (if any), and the
signed amount large and tabular, green-ish for positive and red-ish for
negative (use the existing theme tokens). With no adjustments it shows a calm
empty state ("Any bonus points will appear here"). No totals anywhere. Rows
drop in quickly when they arrive (Eric likes quick, natural motion; match the
presenter print drop-in feel). Long lists must fit the big screen; the existing
big-screen fit approach applies.

The up-next list and remote thumb get a case for the bonus slide (an icon such
as a plus/sparkle in the flag colour).

### Remote

While the current slide is the bonus slide, the remote shows a "Bonus points"
panel under Previous/Next:

- A short form: team select (all teams in the hunt, by name), points as a
  signed integer number field, optional reason text field, and an "Add to the
  big screen" button. Quick-amount chips (+5, +10, −5, −10) sit under the
  points field. They only fill in the field; it stays editable, so any non-zero
  whole number (2, −3, 25) can be typed in directly.
- Below it, the adjustments already made, newest first, each with a remove
  button. Removing asks for confirmation with a lightweight confirm, since it
  also changes what the audience sees.
- The panel never shows team scores or ranks.

The remote's existing reveal sheet on the sealed finale is unchanged; it
already shows the leader and margin and will reflect adjustments through
`results`.

### Endpoints

Nested under the hunt alongside the presentation routes, gated by the same
`require_remote` check (only the remote holder may add or remove):

- `POST /scavenger_hunts/:hunt_code/score_adjustments`
- `DELETE /scavenger_hunts/:hunt_code/score_adjustments/:id`

Neither is locked by the reveal or by the sealed finale; the only gate is
holding the remote. Both respond the way the other remote actions do (fetch from the remote
Stimulus controller, `head :no_content` / `:unprocessable_content`) or as a
plain form post with Turbo; builder's choice, consistent with
`remote_controller.js`. The team must belong to the hunt.

After a create or destroy the hunt calls `broadcast_presentation_update` so the
big screen, remote and watching phones morph to the new list. Adding an
adjustment does not move the deck; if the remote is on another slide when the
coordinator adds one (not possible through the UI, but via the endpoint) the
screen simply refreshes.

### Results page

`hunts/_leaderboard.html.erb` gains an "Adjustments" column whenever any team
has a non-zero adjustment, showing the signed sum, and Final Score reflects it.
When neither photo deductions nor adjustments exist the table stays a single
Score column as today. Individual adjustment reasons are not listed on the
results page (builder may add a tooltip/title if cheap).

### Tests

- Model: `ScoreAdjustment` validations; `Hunt#results` ranking with positive
  and negative adjustments and alongside denied points; `Team#score`.
- `Presentation`: bonus key sits right before finale; empty deck has neither.
- Requests: create/destroy require the remote holder, reject a team from
  another hunt, reject zero points, broadcast a refresh.
- System: on the remote at the bonus slide, add `+10 Best costume` to a team,
  see it on the big screen; remove it, see it leave; reveal the finale and see
  the adjusted winner.

## Calls made without asking (Claude's)

- Adjustments do not enqueue `LeadChangeJob`.
- `Team#score` on a team's own page includes adjustments.
- Reason limit around 60 characters; points must be non-zero; scores may go
  negative.
- The bonus slide is always in the deck, even with no adjustments.
- The results page shows a summed Adjustments column, not each reason.

## Left to the builder

- Exact copy, colours, icon and animation of the bonus slide and remote panel.
- Fetch vs Turbo form for the remote panel, matching existing remote patterns.
- Reason max length within roughly 40–80 characters.
