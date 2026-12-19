defmodule Schemas.Card do
  @moduledoc """
  A card on a board: a titled unit of work living in one stage. `position`
  orders cards within their stage; `ref_number` is the per-board sequence
  behind the human-facing ref (board key + number, e.g. RL12 — see
  `ref/2` / `format_ref/2`). `board_id`, `stage_id`, `position`, and
  `ref_number` are set programmatically, never cast from input. `branch`
  and `plan` (MMF spec 2026-07-08) carry the runner's git branch and
  implementation plan with the card; both nullable, both cast like
  `description`. `pr_url` carries the runner's pull request link with the
  card; nullable, cast like `branch`/`plan`. `spec` (RLY-3) carries the
  design spec authored at the SPEC stage — nullable, cast like
  `description`/`plan`. `acceptance_criteria` (RLY-108) carries the
  numbered acceptance-criteria contract authored at the SPEC stage and run
  by the Code stage's acceptance-tester — nullable, cast like `spec`.
  `archived_at` (RLY-4) soft-hides the card from the
  board; nullable, never cast — set programmatically like `archived_at` on
  boards. `ai_result` (RLY-18) carries the agent's structured result blob
  (summary/changes/screens), nullable, cast like `spec`;
  `sub_tasks` is the card's ordered checklist (RLY-18), written via
  `Hamaca.Cards.set_sub_tasks/2`, never cast here. `public_description`
  (RLY-69) is the optional public-board copy, distinct from the internal
  `description`; nullable, cast like `description`. `posted_by_user_id`
  (RLY-225) records the public poster of an idea; nullable, never cast —
  set programmatically on the public-posting path only; it alone means "came from the public
  board" — read it through `public?/1`. `created_by_user_id` (RE500) records the card's
  **requester** (its creator; nil for an agent-created card); nullable, never cast — set
  programmatically by `Hamaca.Cards.create_card/3` from the `{:user, id}` actor. `mockups` (RE370) is the card's HTML
  mockup list — nullable, never cast here; written via `Hamaca.Cards.set_mockups/2`.
  `done_at` (RE504) records when the card entered its board's terminal stage; nullable, never
  cast — written only from `done_at_after_stage_change/4` by the stage-writing paths.
  `hidden_at` / `hidden_reason` (RE510) hide the card for everyone once it is moderated; nullable,
  never cast — written only by `Hamaca.Moderation`.
  `target_branch` (RE458) is the card's target-branch override (nil = inherit the board's) and
  `target_inherited_from_id` the spawner it was copied from; neither is cast by `changeset/2` —
  the override is written through `target_changeset/2`, both are put on a spawned card's insert
  by `Hamaca.Cards.create_card/3`. `validate_branch_name/2` is the ONE branch-name validator,
  shared with `Schemas.Board`.

  `story_activity_id` / `story_step_id` / `release_id` (RE265) place the card on the story
  map — all three nilable, all three cast **only** through `story_map_changeset/2`, kept
  separate from `changeset/2` and `status_changeset/2` the way the baton is, so a title edit
  can never touch the map and a map edit can never touch the title. Cards start fully
  UNMAPPED.
  `story_map_position` (RE262) orders the card *within* its cell and is independent of
  `position`, which orders it within its stage column — the two never affect each other.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "cards" do
    field :title, :string
    field :description, :string
    field :acceptance_criteria, :string
    field :spec, :string
    field :position, :integer
    # RE262 — the card's order within its story-map CELL, wholly independent of `position` (its
    # order within its stage column). Dragging on the map rewrites this one only; dragging on
    # the board rewrites `position` only. nil = unordered on the map, and nils sort last.
    field :story_map_position, :integer
    field :tag, :string
    field :ref_number, :integer

    field :status, Ecto.Enum,
      values: [:ready, :working, :needs_input, :in_review, :queued, :failed],
      default: :ready

    field :blocked_since, :utc_datetime
    field :agent_heartbeat_at, :utc_datetime
    field :archived_at, :utc_datetime
    # RE504 — when the card entered its board's terminal stage; nil outside it. Never cast —
    # written only through done_at_after_stage_change/4 by the domain.
    field :done_at, :utc_datetime
    field :branch, :string
    field :plan, :string
    field :pr_url, :string
    field :ai_result, :map
    # RE370 — HTML mockups: [%{"url" => "/attachments/<id>", "caption" => String | nil}], nil when
    # none. Never cast by changeset/2 — written only through Hamaca.Cards.set_mockups/2, which
    # validates every url is an HTML or image attachment on this card and REPLACES the whole list.
    field :mockups, {:array, :map}
    field :public_description, :string
    # RE510 — hidden for everyone (one of Schemas.ContentReport.hidden_reasons/0). Never cast —
    # written only by Hamaca.Moderation.
    field :hidden_at, :utc_datetime
    field :hidden_reason, Ecto.Enum, values: Schemas.ContentReport.hidden_reasons()
    # RE458 — the card's target-branch override; nil = inherit the board's `target_branch`.
    # Never cast by changeset/2 — written only through target_changeset/2 (Hamaca.Cards.
    # set_target_branch/3) or put on the insert by Hamaca.Cards.create_card/3's spawn inheritance.
    field :target_branch, :string

    belongs_to :board, Schemas.Board
    belongs_to :stage, Schemas.Stage
    belongs_to :posted_by_user, Schemas.User
    belongs_to :created_by_user, Schemas.User
    belongs_to :story_activity, Schemas.StoryActivity
    belongs_to :story_step, Schemas.StoryStep
    belongs_to :release, Schemas.Release
    # RE458 — the card this card's override was copied from when it was spawned; nil when it
    # set its own or inherits the board's. Never cast; nilified when that card is deleted.
    belongs_to :target_inherited_from, Schemas.Card
    has_many :owners, Schemas.CardOwner
    has_many :sub_tasks, Schemas.SubTask
    # RE93 — the cards this card is BLOCKED BY. Deliberately absent from changeset/2 and from
    # Hamaca.Cards' @list_card_fields: the set is written through Hamaca.Cards.set_dependencies/4
    # and read through unmet_dependencies/2, exactly the way sub_tasks is.
    has_many :dependencies, Schemas.CardDependency
    embeds_one :rejection, Schemas.CardRejection, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  @doc """
  Whether the card came from the public board: `true` iff it carries a non-nil
  `:posted_by_user_id`. Any map without the key (Storybook / test plain maps) is `false`.
  """
  @spec public?(map()) :: boolean()
  def public?(%{posted_by_user_id: poster_id}), do: not is_nil(poster_id)
  def public?(%{}), do: false

  @doc """
  Changeset for user/agent-supplied card attributes (`:title`,
  `:description`, `:public_description`, `:acceptance_criteria`, `:spec`,
  `:tag`, `:branch`, `:plan`, `:pr_url`, `:ai_result`). `board_id`,
  `stage_id`, `position`, and `ref_number` must already be set on the
  struct and are never cast.
  """
  def changeset(card, attrs) do
    card
    |> cast(attrs, [
      :title,
      :description,
      :public_description,
      :acceptance_criteria,
      :spec,
      :tag,
      :branch,
      :plan,
      :pr_url,
      :ai_result
    ])
    |> normalize_tag()
    |> validate_required([:title])
    |> unique_constraint([:board_id, :ref_number], name: :cards_board_id_ref_number_index)
  end

  # "#infra " saves as "infra"; "", "#", and whitespace-only clear to nil. Runs on
  # every write path (drawer, REST PATCH, CLI) so the stored value is always bare.
  defp normalize_tag(changeset) do
    case get_change(changeset, :tag) do
      nil ->
        changeset

      value ->
        normalized = value |> String.trim() |> String.replace_prefix("#", "") |> String.trim()
        put_change(changeset, :tag, if(normalized == "", do: nil, else: normalized))
    end
  end

  @doc """
  Changeset for the card's target-branch override (RE458): casts `:target_branch` only, trims it,
  turns a blank value into `nil` (inherit the board's), validates it with
  `validate_branch_name/2`, and clears `target_inherited_from_id` — an override set by hand is
  the card's own, not a copy. Mirrors `normalize_tag/1`'s trim-then-empty-to-nil rule.
  """
  @spec target_changeset(t(), map()) :: Ecto.Changeset.t()
  def target_changeset(card, attrs) do
    card
    |> cast(attrs, [:target_branch], empty_values: [])
    |> normalize_target_branch()
    |> validate_branch_name(:target_branch)
    |> put_change(:target_inherited_from_id, nil)
  end

  defp normalize_target_branch(changeset) do
    case get_change(changeset, :target_branch) do
      value when is_binary(value) ->
        trimmed = String.trim(value)
        put_change(changeset, :target_branch, if(trimmed == "", do: nil, else: trimmed))

      _nil_or_unchanged ->
        changeset
    end
  end

  @doc "The longest target branch name a board or card accepts (RE458)."
  @spec target_branch_max_length() :: pos_integer()
  def target_branch_max_length, do: 200

  @doc """
  Whether `name` is a usable git branch name (RE458) — git's ref-name rules: no whitespace or
  ASCII control characters, none of `~ ^ : ? * [ \\`, no `..` or `@{`, no leading `-` or `/`, no
  trailing `/`, `.` or `.lock`, and no `//`. A blank name is not a branch name.
  """
  @spec valid_branch_name?(String.t()) :: boolean()
  def valid_branch_name?(name) when is_binary(name) do
    name != "" and
      not String.match?(name, ~r/[\s\x00-\x1f\x7f~^:?*\[\\]/u) and
      not String.contains?(name, ["..", "@{", "//"]) and
      not String.starts_with?(name, ["-", "/"]) and
      not String.ends_with?(name, ["/", ".", ".lock"])
  end

  @doc """
  Validates a non-nil `field` as a git branch name (`valid_branch_name?/1`) no longer than
  `target_branch_max_length/0` (RE458). The ONE branch-name validator: `target_changeset/2` and
  `Schemas.Board.changeset/2` both call it.
  """
  @spec validate_branch_name(Ecto.Changeset.t(), atom()) :: Ecto.Changeset.t()
  def validate_branch_name(changeset, field) do
    changeset
    |> validate_change(field, fn ^field, value ->
      if valid_branch_name?(value), do: [], else: [{field, "is not a valid git branch name"}]
    end)
    |> validate_length(field, max: target_branch_max_length())
  end

  @doc """
  Changeset for the card's baton state: `:status` (enum) only. Progress is
  derived from sub-tasks (`Cards.sub_task_progress/1`), never stored on
  the card (RLY-37). Kept separate from `changeset/2` so title/description
  edits can never touch the baton and vice versa. Also manages
  `:blocked_since` (MMF 14) bookkeeping: stamped when the status changes
  to `:needs_input`, cleared when it changes to anything else, untouched
  otherwise — never cast from input.
  """
  def status_changeset(card, attrs) do
    card
    |> cast(attrs, [:status])
    |> validate_required([:status])
    |> manage_blocked_since()
  end

  # `blocked_since` tracks how long the card has been waiting on a human
  # (MMF 14): stamped when the status *changes to* :needs_input, cleared
  # when it changes to anything else, untouched when the status isn't
  # changing (e.g. a same-status re-set while blocked). Every status
  # path — drawer control, API, approve/reject, request/answer — goes
  # through this changeset, so the invariant holds everywhere. Never cast
  # from user input.
  defp manage_blocked_since(changeset) do
    case fetch_change(changeset, :status) do
      {:ok, :needs_input} ->
        put_change(changeset, :blocked_since, DateTime.truncate(DateTime.utc_now(), :second))

      {:ok, _other} ->
        put_change(changeset, :blocked_since, nil)

      :error ->
        changeset
    end
  end

  @doc """
  Changeset for the card's story-map placement (RE265): `:story_activity_id`,
  `:story_step_id`, `:release_id`, and (RE262) `:story_map_position`. All four are nilable and
  cast **only** here — never by `changeset/2` or `status_changeset/2`. This is the single cast
  path for everything story-map on a card.

  Enforces the one invariant: **if `story_step_id` is set, `story_activity_id` is set**. The
  matching *value* is derived — `Hamaca.StoryMap.assign_card/2` reads the activity off the step
  itself — so this guard exists to stop the direct-changeset path producing a half-state.
  `release_id` is deliberately independent: a card can be mapped to a cell with no release.
  """
  def story_map_changeset(card, attrs) do
    card
    |> cast(attrs, [:story_activity_id, :story_step_id, :release_id, :story_map_position])
    |> validate_step_has_activity()
    |> foreign_key_constraint(:story_activity_id)
    |> foreign_key_constraint(:story_step_id)
    |> foreign_key_constraint(:release_id)
  end

  defp validate_step_has_activity(changeset) do
    if get_field(changeset, :story_step_id) && is_nil(get_field(changeset, :story_activity_id)) do
      add_error(changeset, :story_activity_id, "is required when a story step is set")
    else
      changeset
    end
  end

  @doc """
  The ONE `done_at` rule (RE504): the card's `done_at` after a stage change, given its `current`
  value, whether it was in its board's terminal stage before and whether it is after, and `now`.

    * entering the terminal stage → `now` (truncated to the second)
    * leaving it, or staying outside it → `nil`
    * staying in it → `current`, or `now` when it had none

  Both stage writers call it: `Hamaca.Cards` (move + create) and `Hamaca.Boards` (rehoming
  archived cards on a stage delete), so "what counts as done since when" is decided once.
  """
  @spec done_at_after_stage_change(DateTime.t() | nil, boolean(), boolean(), DateTime.t()) :: DateTime.t() | nil
  def done_at_after_stage_change(_current, _was_terminal?, false, _now), do: nil
  def done_at_after_stage_change(current, true, true, now), do: current || truncate(now)
  def done_at_after_stage_change(_current, false, true, now), do: truncate(now)

  defp truncate(%DateTime{} = at), do: DateTime.truncate(at, :second)

  @doc """
  The card's effective done time (RE504): `done_at`, falling back to `updated_at` for a card
  that became terminal without moving (a stage reorder or a terminal-stage delete). The
  in-memory twin of the Done queries' SQL expression.
  """
  @spec done_time(t()) :: DateTime.t()
  def done_time(%__MODULE__{done_at: done_at, updated_at: updated_at}), do: done_at || updated_at

  @doc "True when the card has been archived (soft-hidden from the board)."
  def archived?(%__MODULE__{archived_at: nil}), do: false
  def archived?(%__MODULE__{}), do: true

  @doc """
  True when the card is blocked on a human answer that can still be given: `:needs_input` and not
  archived (RE325). The ONE definition of "the answer surface is shown" — the drawer's blocked strip
  and its Detail `needs_input_panel` gate on it, and `BoardLive` opens such a card on the Detail tab.
  """
  def awaiting_answer?(%__MODULE__{status: status} = card), do: awaiting_answer?(status, archived?(card))

  @doc """
  `awaiting_answer?/1` for callers holding the status and the archived flag separately — the drawer
  component, whose `card` attr is any card-shaped map and whose archived state is its own attr.
  """
  def awaiting_answer?(status, archived) when is_boolean(archived), do: status == :needs_input and not archived

  @doc """
  True when the card is awaiting a human review decision: `:in_review` (RE388). The ONE definition
  of "awaiting review" — `Hamaca.Cards.next_awaiting_review/4` gates the review drawer's advance on it.
  """
  @spec awaiting_review?(t()) :: boolean()
  def awaiting_review?(%__MODULE__{status: status}), do: status == :in_review

  @doc """
  The card's navigation `kind` — `"in_review"`, `"needs_input"` or `"failed"`, else `nil` (RE532).
  The ONE card-tap kind mapping: `Hamaca.Cards.nav_column/2` stamps it on every column entry, so
  the board's card-tap bridge and `GET /api/all/cards/:ref` can never disagree about it.
  """
  @spec nav_kind(t()) :: String.t() | nil
  def nav_kind(%__MODULE__{status: :in_review}), do: "in_review"
  def nav_kind(%__MODULE__{status: :needs_input}), do: "needs_input"
  def nav_kind(%__MODULE__{status: :failed}), do: "failed"
  def nav_kind(%__MODULE__{}), do: nil

  # RE418: the statuses where a card explicitly waits on a human.
  @awaiting_human_statuses [:needs_input, :in_review]

  @doc """
  The statuses where the card is explicitly waiting on a human: an answer (`awaiting_answer?/1`)
  or a review (`awaiting_review?/1`) (RE418). The ONE definition of this set — the needs-you
  feed (`Hamaca.Cards.needs_you_feed/1`) and the push policy (`Hamaca.Push.notification_statuses/0`)
  call it, never retype it.
  """
  @spec awaiting_human_statuses() :: [atom()]
  def awaiting_human_statuses, do: @awaiting_human_statuses

  @doc """
  The status half of `Hamaca.Cards.needs_you?/3` (RE418): a strict superset of
  `awaiting_human_statuses/0` that adds `:failed`. A dead run also needs a human, but the card is
  not "waiting" — so it is neither pushed nor shown in the needs-you feed. Ready-awaiting-human
  is a separate, stage-dependent predicate (`Hamaca.Cards.ready_awaiting_human?/3`), not a status.
  """
  @spec needs_you_statuses() :: [atom()]
  def needs_you_statuses, do: awaiting_human_statuses() ++ [:failed]

  @doc """
  The dashless human-facing ref for a board `key` + `ref_number`, e.g. `"RL230"` — the one
  definition of the ref format (RE417). Behind `ref/2`, `Hamaca.Cards.format_ref/2`, `Hamaca.Push`,
  and the board-tile render (`HamacaWeb.CoreComponents.stage_column/1`, which holds a key string
  + a plain card map, not `%Card{}` structs). `Hamaca.Activity.LogSink` mirrors it in SQL.
  """
  @spec format_ref(String.t(), integer()) :: String.t()
  def format_ref(key, ref_number), do: "#{key}#{ref_number}"

  @doc """
  The human-facing card ref: the board's key immediately followed by the card's per-board
  ref number, e.g. `"RL230"` (no dash) — via `format_ref/2`, the one definition (RE417).
  Takes the board explicitly so callers that already hold the board don't need `card.board`
  preloaded.
  """
  @spec ref(Schemas.Board.t(), t()) :: String.t()
  def ref(%Schemas.Board{key: key}, %__MODULE__{ref_number: ref_number}), do: format_ref(key, ref_number)

  @doc "The closed set of card statuses — the one definition; the docs generate from it (RE239)."
  def statuses, do: Ecto.Enum.values(__MODULE__, :status)

  @doc """
  The closed set of card fields a flow node may declare in its `reads`/`writes` contract
  (RE244) — the ONE definition; `Schemas.Flow.Node`'s two contract enums are its only
  consumers. `commits` is deliberately absent: "this node must produce commits" is
  `Schemas.Flow.Node.expects_commits`, a separate field with a separate guard (RLY-194).

  `:tasks` (RE367) is the contract name for the card's `sub_tasks` association — the schema and
  table keep their legacy name.
  """
  def contract_fields do
    [:description, :spec, :acceptance_criteria, :plan, :tasks, :branch, :pr_url, :ai_result, :mockups]
  end

  @doc """
  The card's HTML mockups as `[%{id, caption}]` (RE370, RE380) — the ONE reading of the `mockups`
  jsonb column, shared by the drawer, the mockup viewer and `HamacaWeb.BoardLive`.

  `mockups` is validated on write (`Hamaca.Cards.set_mockups/2`), but it is still a jsonb column a
  render must never crash on: an entry not shaped like `%{"url" => "/attachments/<id>"}` is
  skipped, a non-binary caption reads as nil, and a non-list value has no mockups. Order is kept.
  """
  @spec mockup_entries(term()) :: [%{id: String.t(), caption: String.t() | nil}]
  def mockup_entries(mockups) when is_list(mockups) do
    for %{"url" => url} = mockup <- mockups, {:ok, id} <- [Schemas.Attachment.id_from_path(url)] do
      %{id: id, caption: binary_or_nil(mockup["caption"])}
    end
  end

  def mockup_entries(_mockups), do: []

  defp binary_or_nil(value) when is_binary(value), do: value
  defp binary_or_nil(_value), do: nil
end
