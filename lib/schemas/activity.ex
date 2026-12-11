defmodule Schemas.Activity do
  @moduledoc """
  One entry in a card's activity log: what happened (`type`), free-form
  details (`meta`, a jsonb map with STRING keys — e.g.
  `%{"from_stage" => "Spec", "to_stage" => "Code"}`), and who did it —
  a user (`actor_type: :user` + `user_id`) or the Hamaca AI agent
  (`actor_type: :agent`, no `user_id`). All fields are set
  programmatically by `Hamaca.Activity.log/2`, never cast from input.
  `:commented` is reserved for future feeds/API use (MMF 09/16) —
  nothing emits it in MMF 07. `:needs_input` (MMF 14) carries
  `meta: %{"question" => ...}` — the AI blocked the card on a human
  question. `:input_answered` (MMF 14) marks the human's answer, with
  empty meta. `:archived` / `:unarchived` (RLY-4) record a card being
  soft-hidden from the board and restored, with empty meta.

  `:moved`, `:approved` and `:rejected` (RE146) also carry `"from_stage_id"` /
  `"to_stage_id"` (integers) beside the `"from_stage"` / `"to_stage"` display-name snapshots:
  the names are what the timeline renders, the ids are what `Hamaca.ValueStream` folds, so a
  renamed stage no longer cuts a card off from its history. For `:rejected`, `from_stage_id`
  is the gate's **main** stage (`Hamaca.Cards.reject/3` logs `current_main_stage`); an in-place
  approve at the terminal stage has `from_stage_id == to_stage_id`. Rows written before RE146
  were backfilled by `BackfillActivityStageIds`, which deleted any whose names no longer
  resolved.

  `:dependencies_changed` (RE93) records a replacement of the card's blocker set, with
  `meta: %{"added" => [ref], "removed" => [ref]}`; a no-op re-set logs nothing.

  `:target_changed` (RE458) records a change to the card's target-branch override, with
  `meta: %{"from" => branch | nil, "to" => branch | nil}` — `nil` meaning "inherit the board
  default"; a no-op re-set logs nothing.

  `:action` (RLY-112) is one runner log line, with the line in `text` and the AI
  session that emitted it in `run_id`; `:failure` (RLY-112) is the agent erroring.
  Both are written in bulk by `Hamaca.Activity.LogSink` via `insert_all`, which
  bypasses `changeset/1` by design — they are best-effort chatter, not audit rows.
  `text`/`run_id` are null on every audit row; a human-triggered Retry (RLY-148)
  writes an `:action` row with `text` set and `run_id` null. `node_job_id` (RLY-134)
  rides alongside `run_id` — same nullable-string shape, not an FK — and identifies
  the node-job (not the run) that emitted the line, keyed off by W6's run panel.
  There is deliberately no `:heartbeat` type: liveness is `cards.agent_heartbeat_at`
  (Q3→B).

  RE520 — `via` (one of `vias/0`, or nil) is the channel a user's action came through:
  `:claude` when written through the MCP server, nil for a direct action. It rides on the
  actor (`{:user, user_id, via: :claude}`) and is set programmatically by `Hamaca.Activity`,
  never cast. `vias/0` is the one definition of the closed set — `Schemas.Comment` reuses it.

  RE529 — `decision_types/0` is the one list of activity types that change a card's version
  token (`Hamaca.Cards.version/1`): a move, a status change, a new question, an approve, a reject
  or an answer. Comments and the `:action` / `:failure` runner chatter deliberately do not.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @typedoc "The channel a user's action came through (RE520)."
  @type via :: :claude

  @vias [:claude]

  @decision_types [:moved, :status_changed, :needs_input, :approved, :rejected, :input_answered]

  @types [
    :created,
    :moved,
    :status_changed,
    :owners_changed,
    :commented,
    :approved,
    :rejected,
    :needs_input,
    :input_answered,
    :archived,
    :unarchived,
    :action,
    :failure,
    # RE93 — the card's blocker set was replaced. meta: %{"added" => [ref], "removed" => [ref]},
    # written only when the set actually changed.
    :dependencies_changed,
    # RE458 — the card's target-branch override changed. meta: %{"from" => branch | nil,
    # "to" => branch | nil}; nil = inherit the board default.
    :target_changed
  ]

  schema "activities" do
    field :type, Ecto.Enum, values: @types
    field :meta, :map, default: %{}
    field :actor_type, Ecto.Enum, values: [:user, :agent]
    field :text, :string
    field :run_id, :string
    field :node_job_id, :string
    # RE520 — nil for a direct action. Never cast — set from the actor by Hamaca.Activity.
    field :via, Ecto.Enum, values: @vias

    belongs_to :card, Schemas.Card
    belongs_to :user, Schemas.User

    timestamps(type: :utc_datetime)
  end

  @doc """
  The channels a user's action may come through (RE520): `:claude`, the MCP server. The one
  definition of the closed set — the `values:` of `via` on both `activities` and `comments`.
  """
  @spec vias() :: [via()]
  def vias, do: @vias

  @doc """
  The activity types that change a card's version token (RE529, `Hamaca.Cards.version/1`): the
  decisions that alter where a card is or what it is waiting on. `:commented`, `:action` and
  `:failure` are deliberately absent, so a comment or agent chatter never makes Claude's view of
  a card stale. Not `Hamaca.Activity.kind/1`'s `:decision` guard — that is timeline styling.
  """
  @spec decision_types() :: [atom()]
  def decision_types, do: @decision_types

  @doc "Validates a programmatically-built activity entry."
  def changeset(activity) do
    activity
    |> change()
    |> validate_required([:card_id, :type, :actor_type])
    |> validate_actor_user()
    |> foreign_key_constraint(:card_id)
    |> foreign_key_constraint(:user_id)
  end

  defp validate_actor_user(changeset) do
    case {get_field(changeset, :actor_type), get_field(changeset, :user_id)} do
      {:user, nil} -> add_error(changeset, :user_id, "can't be blank")
      {:agent, user_id} when not is_nil(user_id) -> add_error(changeset, :user_id, "must be empty for the AI agent")
      _other -> changeset
    end
  end
end
