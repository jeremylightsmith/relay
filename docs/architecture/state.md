# State reference

Four state machines drive a card through a flow. They live in four different modules, and
the seams between them are where the bugs are. This page brings them together.

## Closed vocabularies

The closed sets that move a card and its run through a flow, generated from the schema that owns
each one by `mix hamaca.gen_vocab` (a stale block fails `mix precommit`). **This table is the
authority on what values these sets take.** [`../glossary.md`](../glossary.md) is the authority on
what each term *means*; the sections below say what each value *does*.

<!-- BEGIN generated: vocabularies -->
| Vocabulary | Values | Owner |
| --- | --- | --- |
| Activity decision type | `moved` · `status_changed` · `needs_input` · `approved` · `rejected` · `input_answered` | `Schemas.Activity.decision_types/0` |
| Billing admin action | `comp` · `uncomp` · `hold` · `lift_hold` · `extend` · `retry_charge` | `Schemas.BillingAdminEntry.actions/0` |
| Billing admin refusal | `already_comped` · `not_comped` · `reason_required` · `already_held` · `not_held` · `invalid_days` · `no_paid_through` · `not_retryable` | `Hamaca.Billing.admin_refusals/0` |
| Billing attempt kind | `trial_end` · `renewal` · `returned` | `Schemas.BillingPaymentAttempt.kinds/0` |
| Billing attempt outcome | `paid` · `declined` · `unknown` · `not_charged` | `Hamaca.Billing.attempt_outcomes/0` |
| Billing attempt source | `clock` · `card_saved` · `admin` · `upgrade` | `Schemas.BillingPaymentAttempt.sources/0` |
| Billing attempt status | `pending` · `succeeded` · `failed` · `unknown` · `not_charged` | `Schemas.BillingPaymentAttempt.statuses/0` |
| Billing notice kind | `card_declined` · `dropped_to_free` | `Schemas.BillingNotice.kinds/0` |
| Billing pause reason | `hold` | `Hamaca.Billing.Standing.pause_reasons/0` |
| Billing promo refusal | `already_redeemed` · `unknown` · `disabled` · `expired` · `full` | `Hamaca.Billing.promo_refusals/0` |
| Billing standing kind | `free` · `active` · `past_due` · `cancelled` · `comped` · `paused` | `Hamaca.Billing.Standing.kinds/0` |
| Card status | `ready` · `working` · `needs_input` · `in_review` · `queued` · `failed` | `Schemas.Card.statuses/0` |
| Content report reason | `spam` · `harassment` · `sexual_violent` · `other` | `Schemas.ContentReport.reasons/0` |
| Content report resolution | `dismissed` · `hidden` · `suspended` | `Schemas.ContentReport.resolutions/0` |
| Moderation hidden reason | `auto_reports` · `admin` · `owner` | `Schemas.ContentReport.hidden_reasons/0` |
| Node outcome | `succeeded` · `failed` · `partial` · `needs_input` · `blocked` | `Schemas.NodeExecution.outcomes/0` |
| Node-job kind | `node` · `talk` | `Schemas.NodeJob.kinds/0` |
| Node-job state | `queued` · `claimed` · `done` · `revoked` | `Schemas.NodeJob.states/0` |
| Run branch state | `queued` · `running` · `parked` · `ended` | `Schemas.RunBranch.states/0` |
| Run parked reason | `needs_input` · `claimed` · `runner_gone` | `Schemas.Run.parked_reasons/0` |
| Run resume-refusal reason | `no_isolation` · `pin_unresolved` · `pinned_runner_absent` · `no_free_slot` | `Schemas.Run.resume_refusal_reasons/0` |
| Run status | `running` · `parked` · `done` · `failed` · `cancelled` | `Schemas.Run.statuses/0` |
| Setup step status | `pending` · `active` · `waiting` · `done` · `failed` · `skipped` | `Schemas.BoardSetupStep.statuses/0` |
| Stage category | `unstarted` · `planning` · `in_progress` · `complete` | `Schemas.Stage.categories/0` |
| Stage type | `queue` · `work` · `planning` · `review` · `done` | `Schemas.Stage.types/0` |
| Talk event kind | `user` · `tool` · `out` · `error` | `Schemas.TalkEvent.kinds/0` |
| Talk turn status | `queued` · `claimed` · `done` · `stopped` · `failed` | `Schemas.TalkTurn.statuses/0` |
<!-- END generated: vocabularies -->

The **Billing** rows (RE460, RE462, RE464) are a board owner's plan, not a card's motion: the standing
kinds and pause reasons are owned by the pure `Hamaca.Billing.Standing` (standing is derived from a
`Schemas.BillingAccount`'s facts and never stored — see [`domain.md`](domain.md)), the attempt
sets by `Schemas.BillingPaymentAttempt`, whose `open_statuses/0` (pending · unknown) is the
"at most one open attempt per account" subset, and the notice kinds by
`Schemas.BillingNotice.kinds/0` — one `billing_notices` row per email sent, the unique index
`billing_notices_once` on `(billing_account_id, kind, period_key)` making each email
once-per-period. The daily idea-summary email (RE533) follows the same pattern: one
`idea_summaries` row per member, board and summary date, made once-only by the unique index
`idea_summaries_once` on `(board_id, user_id, summary_date)`. The promo refusal row (RE462) is owned by
`Hamaca.Billing.promo_refusals/0`, listed in the order `Hamaca.Billing.redeem_code/3` checks them —
first match wins, so an account that already holds a code is `already_redeemed` whatever it typed.
The admin rows (RE463) are the superadmin's side panel on `/admin/users`: each admin action
(`Schemas.BillingAdminEntry.actions/0`) writes one append-only `billing_admin_entries` row; a
refused one answers one of `Hamaca.Billing.admin_refusals/0` and writes nothing. The attempt
outcome row is how the admin pages read an attempt's status — `Hamaca.Billing.attempt_outcome/1`
is the one status → outcome map (pending and unknown both read `unknown`) — and the attempt
source `admin` marks a "Retry charge now" charge, which never sends the card-declined email.

These are the *runtime* vocabularies, not every closed set in the codebase. The flow-**definition**
vocabularies — isolation class (`Schemas.Flow.isolation_classes/0`), node type and edge condition
(`Schemas.Flow.Node`, `Schemas.Flow.Edge`) — describe a flow rather than a card in motion; they are
owned exactly the same way, by one accessor or `Ecto.Enum` on their schema, and are documented in
[`runner.md`](runner.md). The rule does not vary: the schema owns the set, nothing re-types it.

The board's **shared story-map view settings** are a closed key set of the same kind:
`Hamaca.StoryMap.view_defaults/0` owns both the keys and their defaults —

| key | default | shape | written by |
|---|---|---|---|
| `tray_open` | `true` | boolean | `toggle_view/2` |
| `zoom` | `"compact"` | string | `put_view/3` |
| `hide_steps` | `false` | boolean | `toggle_view/2` |
| `owner_filter` | `[]` | list of `HamacaWeb.StoryMapFilter` owner keys | `toggle_view_member/4` |
| `needs_input_filter` | `false` | boolean | `toggle_view/2` |
| `collapsed` | `[]` | list of `story_activity` ids | `toggle_view_member/4` |
| `focus` | `nil` | one `story_activity` id or nil | `merge_view/2` |
| `hide_complete` | `true` | boolean | `toggle_view/2` |

— `view/1` drops any stored key outside the set, and every writer refuses one. The **shape
of a key's default is load-bearing**: `toggle_view/2` refuses a key whose default is not a
boolean (`{:error, :not_a_toggle}`) and `toggle_view_member/4` one whose default is not a
list (`{:error, :not_a_list}`), so a wrong call site cannot replace the `collapsed` list
with `true` and break every viewer's map. All three writers compose the single
`merge_view/2`, which validates every key, re-reads the committed row, writes once and
broadcasts once — so a multi-key change ("expand this activity **and** turn Hide steps
off") is atomic. They live in the `boards.story_map_view` jsonb column — a bag rather than
a column per setting, which is why RE259 (filter & focus) added four keys and RE276
(`hide_complete`) an eighth, all with no migration. Values are jsonb, so `zoom` is stored as
a string and read back through `HamacaWeb.StoryMapComponents.parse_zoom/1`.

Three of the eight are **filters** — `Hamaca.StoryMap.filter_keys/0` owns that subset
(`owner_filter`, `needs_input_filter`, `hide_complete`), so `Clear` resets exactly them by
merging `Map.take(view_defaults(), filter_keys())` rather than re-typing a literal.
`hide_complete` defaults to **`true`**, which is why "is a filter on" is
`Hamaca.StoryMap.filters_active?/1` — *do these keys differ from the defaults* — rather than
"is any of them truthy": with a default-on filter, "off" and "default" are different places
and the default is the one `Clear` returns to.

## Card status

A card's status says whose turn it is and whether anything is holding it. Which statuses are
valid depends on the **stage type** it sits on (ADR 0003) — the stage type also fixes the
status a card takes on entry.

Every arrow below is a status change, and each goes through one writer — `Hamaca.Cards.set_status/3`
— **never as a silent side effect of a move**. A cross-stage move re-snaps status only when the
carried value is *invalid* for the destination stage type (`snap_status/3`, `cards.ex:2167`); a
status still valid for the new stage rides across unchanged. That **valid-but-stale** branch is the
seam where a card arrives in a new stage still reading `working`, `needs_input`, or `failed` from
the last one. Only two writers correct status around a move: `start_run` forces `working` on
entering the work lane (`runs.ex:1403`), and `reject` forces `ready` on sending a card back
(`cards.ex:2374`). `approve` and every plain drag trust the snap alone.

Each box's second line is the **stage types** that status is valid on (`Stage.valid_status?/2`).

```mermaid
stateDiagram-v2
    direction TB
    state "ready<br/>(in queue, work, planning, done)" as ready
    state "queued<br/>(in queue, done)" as queued
    state "working<br/>(in work, planning)" as working
    state "needs_input<br/>(in work, planning)" as needs_input
    state "in_review<br/>(in review)" as in_review
    state "failed<br/>(in work, planning)" as failed

    [*] --> ready

    ready --> queued: no runner slot
    queued --> ready: pull withdrawn
    ready --> working: run starts
    queued --> working: run starts

    working --> needs_input: needs input · parks
    working --> failed: run dies
    working --> in_review: done → review
    working --> ready: done · mark done

    needs_input --> working: answered
    failed --> working: retry
    in_review --> working: approve → work
    in_review --> in_review: approve → review
    in_review --> ready: reject

    note right of ready
        ready on the terminal
        done stage = Done (derived)
    end note
```

### Manual moves and the other triggers

The run flow above isn't the only thing that moves a card's status. A human **dragging a card
between columns** changes status through the *same* snap rule: if the carried status is invalid for
the destination stage type it snaps to that type's default; if it is still valid, the card just
moves and its status is untouched. Because the snap only ever writes a stage type's *default*, the
result depends solely on the destination:

```mermaid
flowchart LR
    Q["drag onto a queue / done column"] --> R(["snaps to ready"])
    W["drag onto a work / planning column"] --> K(["snaps to working"])
    V["drag onto a review column"] --> I(["snaps to in_review"])
```

So a drag produces edges the lifecycle diagram doesn't: `failed → in_review` or
`needs_input → in_review` (dropped on Review), `working → ready` or `in_review → ready` (dropped on
a queue/done column), `in_review → working` (dropped on a work stage). A `failed` card dropped on
another work/planning stage **stays `failed`** — the status is valid there, so nothing snaps (the
seam above). The snap never yields `needs_input`, `failed`, or `queued`; those come only from their
own writers.

Two more triggers complete the set:

- **Editing a stage's type** re-snaps every card already sitting in it (`snap_cards_in/1`,
  `cards.ex:2244`) — the same rule fired by an admin change instead of a move.
- **The untrusted API write** `PATCH /api/cards/:ref` (`set_status_snapped/3`, `cards.ex:1430`)
  coerces the requested status to one valid for the card's *current* stage type — so `failed` can
  be set directly on a card in a work/planning stage, making `failed` reachable from
  `ready`/`needs_input`, not only from `working`.

That is the whole set. A card's status changes through exactly these paths — the run engine
(start / park / finish / fail), the review gate (approve / reject), a human answer / retry /
mark-done, the scheduler's capacity marking (`ready ↔ queued`), a manual drag or a stage-type edit
(the snap rule), and the untrusted API write. Nothing else writes `card.status`.

| Stage type | Valid statuses | Default on entry |
| --- | --- | --- |
| `queue` | `ready`, `queued` | `ready` |
| `work` / `planning` | `working`, `ready`, `needs_input`, `failed` | `working` |
| `review` | `in_review` | `in_review` |
| `done` | `ready`, `queued` | `ready` |

| Status | Meaning | Typical transition into it |
| --- | --- | --- |
| `ready` | Nothing is running; the card is available. | A run finishes, or a human drops the card on a queue stage. |
| `queued` | Capacity-blocked: the scheduler would start a run but no runner has a free isolation slot. Still pullable — the moment a slot frees it dispatches to `working`. | The scheduler finds the card eligible with WIP room but no free runner slot (`Scheduler.place_fresh/4`). A WIP-full column leaves the card `ready`, not `queued`. |
| `working` | A run is executing a node against this card. | The run starts, or resumes after a park. |
| `needs_input` | Blocked on a human. The card shows in the "needs you" rollup. | A node reports the `needs_input` outcome. |
| `in_review` | Waiting at a review gate for a human to approve or reject. | The card lands on a `review` stage. |
| `failed` | A run ended terminally. Set by `Hamaca.Cards.mark_failed/3`, never by a human. Valid in `work`/`planning` stages only. Distinct from `needs_input`: answering cannot resume a dead run, so the drawer offers no composer. `blocked_since` is not stamped; `needs_you?/2` counts it anyway. | A run fails terminally (no route left for its outcome, loop budget exhausted, visit cap exceeded, or the circuit breaker trips). |

`needs_input` is the only status that both blocks the card **and** parks its run; the
scheduler skips `needs_input` and `failed` cards by rule, so nothing else can pick the card up
while a question is outstanding or a run has died.

## Run status

A run is one traversal of a flow for one card.

| Status | Meaning | Leaves it by |
| --- | --- | --- |
| `running` | A node is executing, or the next one is about to be dispatched. | Any of the four below. |
| `parked` | Suspended, carrying a `parked_reason`. Resumable. | The reason clearing — a human answers, a runner claims, a runner returns — or the reaper giving up on an unresumable refusal (`Hamaca.Runs.abandon_unresumable_runs/1`, RE297), which fails it. |
| `done` | The flow reached its `done` target. Terminal. | — |
| `failed` | The engine decided the run cannot continue. | A human retry (`Hamaca.Runs.retry_run/2`, RLY-189) — the only way back to `running`. |
| `cancelled` | A human stopped the run, or it was closed as a leak. Terminal. | — |

`failed` is the one non-terminal-looking terminal: nothing in the engine ever leaves it, but a
human can. A retry revives the SAME run row rather than starting a new one, so the history rows
stay append-only and "it failed here, then a human retried" is fully reconstructable from
`node_executions` plus the `retries` counter.

A run is closed `:cancelled` — never relabelled `:done` — when its card reaches a terminal-type
stage (`Schemas.Stage.terminal_types/0`) **or is archived** (`archived_at` set, RE335) while the
run is still active (`running`/`parked`, any `parked_reason`, RLY-233): the card-event `Hamaca.Runs.Listener`'s first reconcile rule closes it within one event,
and the `Hamaca.Runs.RunnerReaper`'s 30s sweep (`Hamaca.Runs.close_orphaned_runs/0`) catches
anything the event path missed. A legitimately completed run is already `:done` before its card
moves off the stage, so it is never selected by either path and never relabelled. Run dispatch
(`Hamaca.Runs.start_run/3`) moves the card into the flow's work lane and inserts the run row in one
transaction, so no committed state ever has an active run sitting on a terminal-type stage except
a genuine leak. Both paths judge that leak from a single `run → card → stage` snapshot
(`Hamaca.Runs.leak_reason/1`, the reaper's join) — never a card stage read apart from the run — so a
concurrent `Spec:Done → Plan` dispatch landing between two reads can't make the Listener mistake a
freshly-dispatched run for a leak and cancel it (RLY-233 / RE239). No grace window or time
threshold is needed to tell the two apart.
Archiving from the board is not guarded, so the archived half of the rule is what stops a
parked run on a hidden card from pinning its `exclusive` worktree forever: once the run is
`:cancelled`, `Hamaca.Runs.releasable_held/2` names the ref on the next heartbeat and the
runner removes the worktree (auto-salvaging dirty edits; the branch stays). The timeline reads
`run cancelled — card archived` or `run cancelled — card already completed`, chosen once by
`Hamaca.Runs.leak_reason/1`. Unarchiving never revives the cancelled run.

A human can also free a parked run's `exclusive` worktree **without** ending the run (RE337):
*Release worktree* on the runners page records the ref in `runners.release_requests`, the next
heartbeat's `release_held` carries it with a remove disposition, and the run stays `:parked`.
When it resumes, the runner rebuilds the worktree from the card's branch (committed work
survives; uncommitted edits were stashed as `auto-salvage`). The request is cleared once a beat
reports the ref absent or `running`. The card timeline records `worktree released on runner <name>`.

The from → to edges of that machine — the source of truth is `Hamaca.Runs.Transitions`'
`@transitions` data, and this table is generated from it by `mix hamaca.gen_state` (a stale block
fails `mix precommit`). Every run-status write goes through `Hamaca.Runs.Transitions.transition/4`,
a guarded `UPDATE` that refuses (and logs) a transition from an unexpected state.

<!-- BEGIN generated: run-transitions -->
| From | To | Meaning |
| --- | --- | --- |
| `failed` | `running` | human retry / `revive_run` (RLY-189) |
| `parked` | `cancelled` | human cancelled a parked run |
| `parked` | `failed` | scheduler gave up on an unresumable parked run (RE297) |
| `parked` | `running` | resume |
| `running` | `cancelled` | human cancelled a live run |
| `running` | `done` | flow reached its `done` target |
| `running` | `failed` | engine gave up (no route / caps / breaker) |
| `running` | `parked` | park (reason: `needs_input` \| `claimed` \| `runner_gone`) |
<!-- END generated: run-transitions -->

**A run freezes its target branch (RE458).** When `Hamaca.Runs` inserts a run it writes
`"target" => Hamaca.Cards.effective_target(board, card)` (the card's `target_branch` override,
else the board's default) into `run.context`; that snapshot wins over any caller-supplied
`"target"`. `build_payload/4` merges `run.context` into every job's `vars`, so each job carries
`vars.target` — the runner's `{target}` placeholder — for the run's whole life: a later change to
the board default or the card's override reaches only the **next** run. While a run is active
(`running`/`parked`), `Cards.set_target_branch/3` refuses with `:run_active` (409 over the API).
A run started before the snapshot existed has no `"target"` key; `build_payload/4` falls back to
the card's current effective target (`Map.put_new`).

`parked_reason` says *why* a parked run is waiting:

| `parked_reason` | Waiting on |
| --- | --- |
| `needs_input` | A human to answer the node's question in the card drawer. |
| `claimed` | A runner that has claimed the node-job to report its outcome. |
| `runner_gone` | A runner that stopped heartbeating; the reaper parks the run so it can be re-dispatched rather than lost — and fails it if the resume stays refused past `Hamaca.Runs.unresumable_after_s/0` (RE297). |

Whether an agent may work a card at all — the human-baton gate, the fresh-pull gate, and the
`:runner_gone` resume gate — is decided by `Hamaca.Runs.Policy` (`agent_may_hold?/1`,
`pullable?/1`, `resumable?/2`), one shared definition the scheduler, the run listener, and the
board card face all call. It is a set of predicates, not a closed data table, so there is nothing
to generate; the drift protection there is the shared-predicate test suite.

### Run branch state (RE437)

A run inside a fan-out region also holds one `run_branches` row per branch
([runtime.md](runtime.md#fan-out-regions-re437)). Its `state` (`Schemas.RunBranch.states/0`) walks
`queued → running ⇄ parked → ended`:

- **`queued → running`**: a slot under the `fan_out`'s `max_parallel` frees up, and the branch's
  head node is enqueued.
- **`running → parked`**: the branch waits on a human or a usage limit. The run parks too, but its
  `running` siblings carry on.
- **`parked → running`**: the run resumes, and the branch gets a fresh attempt of the same visit.
- **`running`/`parked`/`queued` → `ended`**: the branch reaches the `fan_in` or fails. The engine
  sets its `outcome`. A cancel or close also ends it, with `outcome` left nil.

The `fan_in` joins once every row is `ended`. `ended` is terminal for that region entry; a
re-entered region gets fresh rows.

## Node-job state

A node-job is one unit of work handed to a runner. The engine writes the job; a runner
claims it, runs it, and reports back.

| State | Meaning | Next |
| --- | --- | --- |
| `queued` | Written by the engine; no runner holds it. | `claimed` (a runner takes it) or `revoked`. |
| `claimed` | A runner holds the job and is executing the node — it claims and starts its worker in one step, so there is no separate started state (RE255). | `done` or `revoked`. |
| `done` | The runner reported a typed outcome. Terminal. | — |
| `revoked` | Withdrawn — the run was cancelled (`cancel_run`); a human took the card over (`park_claimed/1`); an exclusive run's runner went stale (`park_for_reclaim/1`); or a re-entry withdrew the leftover job — a needs-input resume, a hand-back, a retry, or a boot resume of a run with no active job (`RunServer.reenter/2`). A stale runner's `shared_clean` job is **requeued** to `queued` (`requeue_job/3`), not revoked, and a server restart adopts a live job rather than revoking it (RE410). Terminal. | — |

A revoked job never produces an outcome; a re-entry starts a fresh attempt of the node instead. A same-node re-entry is capped at `Hamaca.Runs.max_outcomeless_reentries/0` consecutive outcome-less attempts, after which the run parks `needs_input` instead of starting another (RE410, failures A12).

### Node-job kind

RE268 / ADR 0014: `node_jobs` is the dispatch table for two dispatchers, distinguished by
`kind`. `:node` is written by the flow engine and always carries a `run_id` and
`node_execution_id`. `:talk` is one turn of a person-driven Talk session — it carries neither,
because a talk turn deliberately synthesises no `Run` (a `Run` would make every card with an
open conversation read as having an active run).

`card_id` is set on **every** row, flow or talk, backfilled from the run for existing rows — it
is the one board-scoping join both kinds share, the same deliberate denormalisation
`story_steps.board_id` already uses.

A talk job never refreshes the card's `agent_heartbeat_at` (a talk turn is not the agent
working the card — the baton does not move) and is never requeued by the orphan reaper (a
resumed `claude` session must land back on the runner that holds it, never a different
machine); it ends only when a human presses Stop or it reports an outcome.

## Talk turn status

A talk turn is one human message and the work it caused (RE268 / ADR 0014), tracked separately
from the `node_jobs` row that carries it to a runner.

| Status | Meaning | Next |
| --- | --- | --- |
| `queued` | Written when the person hits Enter; no runner holds the turn's job yet. | `claimed` (a runner takes it) or `stopped` (the person hits Stop before it is claimed). |
| `claimed` | A runner is running Claude Code for this turn, resuming the session when an earlier turn finished `done`. | `done`, `stopped` or `failed`. |
| `done` | The turn finished normally; the runner's `claude_session_id` is persisted so the next turn resumes it. Terminal. | — |
| `stopped` | The person hit Stop. A normal, **non-error** end state — the job is revoked and the turn's partial output stays in the transcript. Terminal. | — |
| `failed` | The runner reported an error. Terminal. | — |

`queued` and `claimed` are the turn's *active* statuses (`Schemas.TalkTurn.active_statuses/0`):
the pane shows Stop **in place of** the composer, which is removed while a turn is live, and a
second `post_message/3` on the same session is refused while one is active.

`queued → claimed` is written by `HamacaWeb.Api.NodeJobController` (via `Hamaca.Talk.mark_claimed/1`)
off the claim it just granted, not by `Hamaca.Runs.claim_next_job/1` — the run lifecycle claims a
job and only Talk knows a job can carry a turn. Only a `:queued` turn moves, so a claim landing
just after Stop cannot drag a `:stopped` turn back to live.

### Talk isolation (RE366)

Each turn's job payload carries `"isolation"` — a `Schemas.Flow.isolation_classes/0` value chosen
at post time by `Hamaca.Runs.talk_isolation/1`: `exclusive` when the card has an active run of an
`exclusive` flow or a runner on the board declares it holds the card's worktree, else
`shared_clean`. `talk_sessions.claude_session_isolation` (nullable `Ecto.Enum` over the same
classes) is the class the stored `claude_session_id` was created under; `finish_turn/3` writes it
together with the session id on `:done` (and leaves it alone when the job's payload has no
`isolation`). The migration backfilled `exclusive` for every row that already had a session id.

| Stored session | Chosen isolation | Turn's `resume_session` | Server line |
| --- | --- | --- | --- |
| no `claude_session_id` | any | `nil` | none |
| same class | — | the stored id | none |
| different class | the other | `nil` (fresh session; the pin stays) | one `:out`, dim line naming the tree |
| pin gone (RE493) + different class | the other | `nil` | ONE `:error` line: the RE493 text + the switch sentence |

## Node outcomes

Every node declares exactly one outcome. This is the contract between a node and the engine:
an agent node writes it to the file named by `$HAMACA_NODE_OUTCOME`, a shell/gate node's exit
status maps onto it. **A node that declares nothing is reported as `failed`** — a node that
declared nothing cannot be distinguished from one that did nothing.

| Outcome | What it does to the run | What it does to the card |
| --- | --- | --- |
| `succeeded` | Routes on the `{from, on: :succeeded}` edge. A target of `done` finishes the run. | Follows the target node's stage; stays `working` while the run continues. |
| `failed` | Retries the same node while its `max_retries` budget lasts, then routes on the `failed` edge; with no `failed` edge, and when the circuit breaker trips on a repeated failure signature, the run **fails**. | Left where it is; on run failure the card is marked `failed` with the failure detail recorded on it. |
| `partial` | Routes on the `{from, on: :partial}` edge like any other outcome — it is *not* a failure and does not consume retry budget. | As for `succeeded`. |
| `needs_input` | **Parks immediately — no edge is consulted.** The run becomes `parked` with `parked_reason: :needs_input` and resumes at the same node once answered. | Set to `needs_input`, which blocks it and surfaces it in the "needs you" rollup. |
| `blocked` | Reported **only by the runner** (RE308) when the agent could not run at all — an expired login or a usage limit. **No edge is consulted.** With a `resume_at` (a usage limit whose reset the runner knows, RE267) the node is requeued — the run stays `running` — for up to `Engine.max_usage_limit_waits/0` (3) consecutive waits; otherwise it parks, and it never spends `max_retries`, counts toward the circuit breaker, or consumes `max_loops`. Agents cannot declare it and flows cannot route on it (`Schemas.NodeExecution.routable_outcomes/0`). | Unchanged while the node is requeued; on a park, set to `needs_input` with the cause as its question; the drawer offers Retry, not an answer box. |

An outcome with no matching edge **degrades onto the node's `failed` edge** and follows it
exactly as a real `failed` would, including that edge's `max_loops` budget — so a node that
never declares a `partial` edge does not kill the run the first time it reports one. Only a
`failed` outcome that is itself unrouted — nowhere left to fall back to — fails the run.
`partial` is reportable but unrouted by default; a flow that wants a genuine three-way branch
must declare a `partial` edge explicitly.

Two engine-level guards sit above per-node routing, and both **fail the run** rather than
loop it: the **failure-signature circuit breaker** (the same failure detail repeating N times
fails the run even when retries or loops technically remain) and the **visit cap** on an edge
target (the backstop under unlimited loops). Under a `foreach`, retry and loop budgets are
accounted **per iteration**, so a churny plan task cannot spend a later task's budget; the
breaker deliberately keeps the whole run's history.

A `needs_input` park and resume, shown against the Plan flow's brainstorm node:

```mermaid
flowchart LR
    start([card pulled from Next up]) --> b["agent: brainstorm<br/>(repo skill)"]
    b -- needs_input --> h{{"human answers<br/>in the drawer"}}
    h -- resume --> b
    b -- succeeded --> r([move to Spec:Review])
```

## Usage visits (RE475)

Not a card machine, but state that changes over time: a `usage_visits` row is one visit, keyed
by `(user_id, started_at)` (a unique index). `Hamaca.Usage.Tracker` holds the open visit per user
in memory and upserts it on that key — `last_at`, `seconds`, `board_id`, `card_refs` and
`updated_at` are replaced in place; `started_at` never changes. A touch more than
`Hamaca.Usage.idle_gap/0` after the last one closes the visit (written on the next flush) and
opens a new row; an out-of-order earlier touch only extends the open visit. Nothing else writes
or prunes the table.

## Where these meet

- A node reporting `needs_input` moves **two** machines at once: the run parks and the card
  blocks. Reconciliation self-heals either ordering, so neither write depends on the other
  landing first.
- A run reaching `failed` marks the card `failed` (`Hamaca.Cards.mark_failed/3`) — a dead run
  always ends up in front of a human, never silently, but never as an unanswerable question
  either. This is a different path from `needs_input`: `ensure_card_blocked/2` handles the
  genuine question, `card_fail_effects/2` handles the terminal failure, and the two never
  overlap.
- A revoked node-job produces no outcome at all, so the run's history stays clean and the
  node is simply re-dispatched.

See also: [Runner](runner.md) for how node-jobs reach a runner, and
[Domain model](domain.md) for the schemas these fields live on.
