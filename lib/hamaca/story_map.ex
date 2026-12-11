defmodule Hamaca.StoryMap do
  @moduledoc """
  The StoryMap context (RE265): the board's **second lens**, orthogonal to stages.
  Activities and their Steps form the backbone across the top, Releases are the swimlanes
  down the left, and real board cards fill the cells — story-map cards ARE board cards, not a
  separate entity.

  Three board-scoped structures (`Schemas.StoryActivity`, `Schemas.StoryStep`,
  `Schemas.Release`), each ordered by `position` ascending with ties broken by `id`. Cards
  carry three nilable FKs and start fully **UNMAPPED**.

  **The card→cell invariant** — if `story_step_id` is set, `story_activity_id` is set and
  equals that step's activity — is enforced by *derivation*, not by trusting the caller:
  `assign_card/2` looks the step up board-scoped and takes the activity from it, ignoring any
  activity passed alongside; `update_step/2` closes the other half — moving a step to another
  activity drags its mapped cards' `story_activity_id` along in the same transaction.
  `Schemas.Card.story_map_changeset/2` rejects the half-state on
  the direct-changeset path. `release_id` is genuinely independent: a card can be mapped to a
  cell with no release, and the artboard's "an activity with no release renders in the last
  lane" is a *display* rule owned by the story-map view (RE264), never a stored default.
  `move_step/3` is the single step-repositioning entry point the web layer calls — activity
  change plus renumber in one transaction — and it composes `update_step/2`'s derivation
  rather than repeating it.

  **Two independent orderings (RE262).** `cards.position` orders a card within its stage
  column; `cards.story_map_position` orders it within its story-map **cell**. They never touch
  each other — `assign_card/2` rewrites only the latter, `Cards.move_card/3` only the former.
  `story_map_position` is nullable and unbackfilled on purpose: nil means "nobody has ordered
  this card on the map yet", and the display sort (ascending, nils last) makes that total
  rather than an edge case.

  **Realtime.** Every structure write broadcasts `{:story_map_changed, board_id}` — coarse on
  purpose, mirroring `{:stages_changed, board_id}`; receivers refetch the structure. Card
  assignment emits no new event: it reuses `{:card_upserted, card}` through
  `Hamaca.Cards.notify_upserted/1`, so the card arrives with `owners`/`sub_tasks` preloaded
  exactly as that contract requires.

  **Shared view settings (RE257, RE259).** The map's view state is board-wide, not per
  socket: `view_defaults/0` is the one definition of the key set (`"tray_open"`, `"zoom"`,
  `"hide_steps"`, `"owner_filter"`, `"needs_input_filter"`, `"collapsed"`, `"focus"`,
  `"hide_complete"`), `filter_keys/0` is which of those are filters and `filters_active?/1`
  answers whether they differ from the defaults (RE276),
  `view/1` merges it under the stored `boards.story_map_view` column dropping unknown keys,
  and every write goes through `merge_view/2` — `put_view/3` is one key, `toggle_view/2`
  flips a boolean and `toggle_view_member/4` flips one member of a list, both computed on the
  committed row so fast clicks cannot collapse into one. A write persists once and broadcasts
  `{:story_map_view_changed, board_id, view}` on `"story_map_view:<board_id>"` once.
  Deliberately **not** through `Hamaca.Events`: that bumps the board version on every call,
  and a view toggle is not a domain mutation. Persisted rather than in ETS so a late joiner
  and a post-deploy reload both see the view everyone else is on. Deliberately NOT shared:
  `story_map_draft`, `story_map_draft_name` and `story_map_compose` stay per-tab (RE263), so
  another tab's refresh can never eat what you are typing.

  **Deleting structure is refused while it still holds cards.** `delete_activity/1`,
  `delete_step/1` and `delete_release/1` return `{:error, :not_empty}` when any **non-archived**
  card on the board still points at them, checked inside the delete's own transaction. The
  `is_nil(archived_at)` filter is not optional: `Hamaca.Cards.list_cards/1` never shows archived
  cards, so a structure holding only archived ones renders an enabled ✕ that the server must
  honour. There is no "last release" guard — that one is a display rule owned by the view.

  **Seeding.** The three seeded swimlanes are `Schemas.Release.seed_names/0` — the one
  definition. `Hamaca.Boards.create_board/2` inserts them inside its own transaction
  (`Hamaca.Boards` must not depend on this context: `StoryMap -> Boards` already exists, so
  the reverse edge would be a boundary cycle). The
  `backfill_story_map_releases` migration carries the one deliberate frozen copy of that list.
  """

  use Boundary, deps: [Hamaca.Boards, Hamaca.Cards, Hamaca.Events, Hamaca.Repo, Schemas]

  import Ecto.Query

  alias Ecto.Changeset
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Events
  alias Hamaca.Repo
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.Release
  alias Schemas.Stage
  alias Schemas.StoryActivity
  alias Schemas.StoryStep

  @pubsub Hamaca.PubSub

  @typedoc """
  Where an activity, step or release lands relative to a sibling (RE526): before or after that
  sibling's **id**, or `nil` for "append last". Always validated against the siblings before
  anything is written, so a bad anchor leaves the map unchanged.
  """
  @type anchor :: nil | {:before | :after, integer()}

  @typedoc "Where a card lands in its cell: before or after a sibling **card**, or `nil` to append."
  @type card_anchor :: nil | {:before | :after, Card.t()}

  # RE257 — the ONE definition of the shared story-map view key set and its defaults
  # (AGENTS.md: a magic value is defined exactly once). Nothing anywhere else re-types the
  # key list, and the SHAPE of a key's default is load-bearing: boolean keys toggle through
  # `toggle_view/2`, list keys flip a member through `toggle_view_member/4`, everything goes
  # through the one `merge_view/2` writer.
  #
  # "zoom" and "hide_steps" are RE260's chrome controls, shared for the same reason the tray
  # is: RE257's cursors ship raw pixel coordinates in the map's scroll space, and both
  # settings change the grid's GEOMETRY — hide_steps collapses each activity to one merged
  # column and zoom resizes every cell — so two viewers who disagree see each other's cursor
  # over the wrong card, not merely a few pixels off. The column is jsonb, so zoom is stored
  # as a STRING and comes back through `HamacaWeb.StoryMapComponents.parse_zoom/1`, never
  # `String.to_atom/1`.
  #
  # RE259's four filter/focus keys are shared for a HARDER version of that reason: collapse
  # and focus change grid geometry more violently than zoom does — a whole band becomes a
  # 50px stub — so per-socket filters would put every other viewer's cursor on the wrong
  # card. The cost is real and deliberate: one viewer's filter narrows the map for everyone,
  # which is the point on a shared planning surface ("everyone look at Checkout").
  # "owner_filter" holds `HamacaWeb.StoryMapFilter`'s owner keys, "collapsed" holds
  # story_activity ids, and "focus" holds one story_activity id or nil.
  #
  # RE276's "hide_complete" is the first key whose default is ON: the map opens showing only
  # incomplete cards. It is shared for the same geometry reason as the rest — a filter that
  # empties a band changes what every other viewer's cursor is over. Its default being `true`
  # is what makes `filter_keys/0` and `filters_active?/1` below necessary: "off" and "default"
  # are no longer the same place, so "is a filter on" has to mean "does it differ from the
  # board's defaults".
  @view_defaults %{
    "tray_open" => true,
    "zoom" => "compact",
    "hide_steps" => false,
    "owner_filter" => [],
    "needs_input_filter" => false,
    "collapsed" => [],
    "focus" => nil,
    "hide_complete" => true
  }

  # RE276 — which of the view keys are FILTERS: the subset `Clear` resets to `view_defaults/0`
  # and the subset `filters_active?/1` compares against it. Collapse, focus, zoom, hide_steps
  # and the tray narrow or resize the view but are not filters — RE259 drew that line and it
  # stands. Written here so `HamacaWeb.BoardLive`'s `clear_story_map_filters` stops re-typing a
  # literal of filter keys, which would be a second place to forget one.
  @filter_keys ["owner_filter", "needs_input_filter", "hide_complete"]

  @doc "The board's activities in `position` order. Takes a board or a board id."
  def list_activities(board) do
    id = board_id(board)

    Repo.all(from a in StoryActivity, where: a.board_id == ^id, order_by: [asc: a.position, asc: a.id])
  end

  @doc "All of the board's steps, ordered by `(story_activity_id, position)`."
  def list_steps(board) do
    id = board_id(board)

    Repo.all(
      from t in StoryStep,
        where: t.board_id == ^id,
        order_by: [asc: t.story_activity_id, asc: t.position, asc: t.id]
    )
  end

  @doc "The board's releases (swimlanes) in `position` order."
  def list_releases(board) do
    id = board_id(board)

    Repo.all(from r in Release, where: r.board_id == ^id, order_by: [asc: r.position, asc: r.id])
  end

  @doc """
  One of `board`'s activities by id, or `nil` — another board's activity is `nil` too, so a
  caller (the agent API, RE526) never needs a second ownership check.
  """
  @spec get_activity(Board.t() | integer(), integer()) :: StoryActivity.t() | nil
  def get_activity(board, id), do: Repo.get_by(StoryActivity, id: id, board_id: board_id(board))

  @doc "`get_activity/2` for a step."
  @spec get_step(Board.t() | integer(), integer()) :: StoryStep.t() | nil
  def get_step(board, id), do: Repo.get_by(StoryStep, id: id, board_id: board_id(board))

  @doc "`get_activity/2` for a release."
  @spec get_release(Board.t() | integer(), integer()) :: Release.t() | nil
  def get_release(board, id), do: Repo.get_by(Release, id: id, board_id: board_id(board))

  @doc """
  The `position` a newly appended activity, step or release takes: one past the highest in
  `list`, or 1 when the list is empty. Ties are harmless — no structure has a unique index on
  `position` and every read breaks ties by `id`.

  Pure and query-free: it is called with lists the caller has already loaded (for a step, with
  **that activity's** steps only). `create_activity/2`, `create_step/2` and `create_release/2`
  all *require* `position`, so this is the one definition of "goes at the end" — no call site
  re-types `max + 1`.
  """
  def next_position(list), do: Enum.reduce(list, 0, &max(&1.position, &2)) + 1

  @drop_sides [:before, :after]

  @doc """
  The closed set of sides a header drop lands on relative to its target (RE272). The single
  source of truth: `parse_drop_side/1` and `insert_at/4` both take their values from it, and the
  web layer never re-types the list.
  """
  def drop_sides, do: @drop_sides

  @doc """
  Parses a drop side off the wire. Explicit clauses, never `String.to_atom/1` — this is client
  input. Anything that is not a known side (`nil` from a stale client that sends no side, `""`,
  an unknown word, a non-string) is `:before`, so there is one parse and one default.

      parse_drop_side("after")  #=> :after
      parse_drop_side(nil)      #=> :before
  """
  def parse_drop_side("before"), do: :before
  def parse_drop_side("after"), do: :after
  def parse_drop_side(_other), do: :before

  @doc """
  The artboard's `reorder/3` (`docs/designs/Relay Story Map.dc.html`, line ~679) with a side,
  pure and query-free like `next_position/1`: remove every copy of `id` from `ids` and
  re-insert it immediately **before** or **after** `target_id`, appending when the target is not
  in the list. Dropping something on itself is the identity — `ids` comes back verbatim.

  All three header drops (activity, step, release) order through this, so the insert rule has
  one home and no call site re-types it.

      insert_at([1, 2, 3], 3, 1, :before) #=> [3, 1, 2]
      insert_at([1, 2, 3], 1, 3, :after)  #=> [2, 3, 1]
      insert_at([1, 2, 3], 1, 9, :after)  #=> [2, 3, 1]
  """
  def insert_at(ids, id, target_id, side) when is_list(ids) and side in @drop_sides do
    if id == target_id do
      ids
    else
      rest = Enum.reject(ids, &(&1 == id))

      case Enum.find_index(rest, &(&1 == target_id)) do
        nil -> rest ++ [id]
        index -> List.insert_at(rest, index + side_offset(side), id)
      end
    end
  end

  defp side_offset(:before), do: 0
  defp side_offset(:after), do: 1

  @doc "Creates an activity on `board`. `board_id` comes from the board, never from `attrs`."
  def create_activity(board, attrs) do
    id = board_id(board)

    %StoryActivity{board_id: id}
    |> StoryActivity.changeset(attrs)
    |> Repo.insert()
    |> broadcast_changed(id)
  end

  @doc "Renames/repositions an activity."
  def update_activity(%StoryActivity{} = activity, attrs) do
    activity
    |> StoryActivity.changeset(attrs)
    |> Repo.update()
    |> broadcast_changed(activity.board_id)
  end

  @doc """
  Deletes an activity — **refused with `{:error, :not_empty}` while any non-archived card on
  this board still points at it**. On success the database cascade deletes its steps and
  **unmaps** every card that pointed at either; `release_id` is untouched.
  """
  def delete_activity(%StoryActivity{} = activity) do
    guarded_delete(activity)
  end

  @doc "Rewrites the given activities' `position` to `1..n`; ids not on this board are ignored."
  def reorder_activities(board, ids) when is_list(ids), do: reorder(StoryActivity, board_id(board), ids)

  @doc "Creates a step under `activity` (a struct or an id); `board_id` comes from the parent."
  def create_step(%StoryActivity{} = activity, attrs) do
    %StoryStep{board_id: activity.board_id, story_activity_id: activity.id}
    |> StoryStep.changeset(attrs)
    |> Repo.insert()
    |> broadcast_changed(activity.board_id)
  end

  def create_step(activity_id, attrs) when is_integer(activity_id) do
    create_step(Repo.get!(StoryActivity, activity_id), attrs)
  end

  @doc """
  Renames/repositions a step, and may move it to another activity **on the same board**.
  A cross-board move is rejected with `{:error, changeset}`.

  A move drags every card mapped to this step along with it: their `story_activity_id` is
  rewritten in the same transaction, so the card→cell invariant holds by derivation on this
  write path too. Each card that actually moved also gets its own `{:card_upserted, card}`
  (broadcast after the transaction commits) — `{:story_map_changed, board_id}` only tells
  receivers to refetch the *structure*.
  """
  def update_step(%StoryStep{} = step, attrs) do
    changeset =
      step
      |> StoryStep.changeset(attrs)
      |> validate_activity_on_board(step.board_id)

    result =
      Repo.transaction(fn ->
        case Repo.update(changeset) do
          {:ok, updated} -> {updated, resync_mapped_cards(updated)}
          {:error, failed} -> Repo.rollback(failed)
        end
      end)

    case result do
      {:ok, {updated, cards}} ->
        Enum.each(cards, &Cards.notify_upserted/1)
        broadcast_changed({:ok, updated}, step.board_id)

      {:error, failed} ->
        {:error, failed}
    end
  end

  # The card→cell invariant is derived, never trusted: a step that changes activity drags its
  # mapped cards' `story_activity_id` with it. `IS DISTINCT FROM` so a card left in the
  # half-state (step set, activity nil) is repaired rather than skipped by NULL comparison.
  defp resync_mapped_cards(%StoryStep{} = step) do
    {_count, cards} =
      Repo.update_all(
        from(c in Card,
          where:
            c.story_step_id == ^step.id and
              fragment("? IS DISTINCT FROM ?", c.story_activity_id, ^step.story_activity_id),
          select: c
        ),
        set: [story_activity_id: step.story_activity_id, updated_at: DateTime.truncate(DateTime.utc_now(), :second)]
      )

    cards
  end

  @doc """
  Repositions a step, and may move it to another activity **on the same board** — the single
  entry point the web layer calls, so no call site branches on "did the activity change".

  `ordered_step_ids` is the TARGET activity's full desired step order, including the moved
  step. In one transaction: the activity change (reusing `update_step/2`'s own
  `resync_mapped_cards/1`, so the card→cell invariant keeps holding by derivation), then a
  renumber of `ordered_step_ids` to `1..n`, board-scoped. Within one activity this degenerates
  to a pure renumber and moves no card.

  Broadcasts one `{:story_map_changed, board_id}` after commit, plus one
  `{:card_upserted, card}` per card the activity change actually moved — exactly the contract
  `update_step/2` already honours. A cross-board target is rejected with `{:error, changeset}`
  by `validate_activity_on_board/2`, which this inherits.
  """
  def move_step(%StoryStep{} = step, target_activity_id, ordered_step_ids) when is_list(ordered_step_ids) do
    changeset =
      step
      |> StoryStep.changeset(%{story_activity_id: target_activity_id})
      |> validate_activity_on_board(step.board_id)

    result =
      Repo.transaction(fn ->
        case Repo.update(changeset) do
          {:ok, updated} ->
            cards = resync_mapped_cards(updated)
            renumber(StoryStep, step.board_id, ordered_step_ids)
            # The renumber is an update_all, so the in-memory struct's position is stale.
            {Repo.reload!(updated), cards}

          {:error, failed} ->
            Repo.rollback(failed)
        end
      end)

    case result do
      {:ok, {updated, cards}} ->
        Enum.each(cards, &Cards.notify_upserted/1)
        broadcast_changed({:ok, updated}, step.board_id)

      {:error, failed} ->
        {:error, failed}
    end
  end

  @doc """
  Deletes one step — **refused with `{:error, :not_empty}` while any non-archived card on this
  board still points at it**. On success, cards that pointed at it would keep
  `story_activity_id` and fall into that activity's "No step yet" column; the guard means there
  are none.
  """
  def delete_step(%StoryStep{} = step) do
    guarded_delete(step)
  end

  @doc "Creates a release (swimlane) on `board`."
  def create_release(board, attrs) do
    id = board_id(board)

    %Release{board_id: id}
    |> Release.changeset(attrs)
    |> Repo.insert()
    |> broadcast_changed(id)
  end

  @doc "Renames/repositions a release."
  def update_release(%Release{} = release, attrs) do
    release
    |> Release.changeset(attrs)
    |> Repo.update()
    |> broadcast_changed(release.board_id)
  end

  @doc """
  Deletes a release (swimlane) — **refused with `{:error, :not_empty}` while any non-archived
  card on this board still carries its `release_id`**. Cards keep their cell either way; only
  `release_id` is nilified.

  There is deliberately no "last release" guard here: that rule is a *display* one (the ✕ is
  not rendered at all when the board has a single release, the artboard's
  `canDelete: rels.length > 1`), and `HamacaWeb.StoryMapGrid` already renders a board with zero
  releases as one synthetic `(No release)` lane.
  """
  def delete_release(%Release{} = release) do
    guarded_delete(release)
  end

  # The count and the delete run in ONE transaction, so a card assigned concurrently cannot
  # slip through the gap between them. `{:error, :not_empty}` is a deliberately new shape
  # alongside the existing `{:ok, _} | {:error, changeset}`: the greyed ✕ is UI only, and a
  # forged event must not delete a structure that still holds cards.
  defp guarded_delete(record) do
    fn ->
      if Repo.exists?(holding_query(record)), do: Repo.rollback(:not_empty), else: delete_or_rollback(record)
    end
    |> Repo.transaction()
    |> broadcast_changed(record.board_id)
  end

  defp delete_or_rollback(record) do
    case Repo.delete(record) do
      {:ok, deleted} -> deleted
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc """
  How many cards still hold `structure` (RE526): the non-archived cards on its board pointing at
  it. The **same** rule `delete_activity/1`, `delete_step/1` and `delete_release/1` refuse on —
  both read one query — so the number a refusal quotes is the number that refused it.
  """
  @spec count_cards(StoryActivity.t() | StoryStep.t() | Release.t()) :: non_neg_integer()
  def count_cards(structure), do: structure |> holding_query() |> Repo.aggregate(:count)

  @doc """
  The one sentence a `:not_empty` refusal is reported with (RE526) — the agent API returns it
  and `./hamaca map` prints it after `refused: `.

      not_empty_message("MVP", 2) #=> ~s("MVP" still holds 2 cards — move them first)
  """
  @spec not_empty_message(String.t(), non_neg_integer()) :: String.t()
  def not_empty_message(name, count), do: ~s("#{name}" still holds #{count} cards — move them first)

  # "Non-empty" is ONE rule for all three structures: any non-archived card on this board
  # pointing at it. `is_nil(archived_at)` is not optional — `Hamaca.Cards.list_cards/1` never
  # shows archived cards, so the story map counts 0 and renders an ENABLED ✕; without the
  # filter the server would then refuse that click, which is a dead button.
  defp holding_query(%{id: id, board_id: board_id} = structure) do
    field = holding_field(structure)

    from c in Card,
      where: c.board_id == ^board_id and is_nil(c.archived_at) and field(c, ^field) == ^id
  end

  defp holding_field(%StoryActivity{}), do: :story_activity_id
  defp holding_field(%StoryStep{}), do: :story_step_id
  defp holding_field(%Release{}), do: :release_id

  @doc "Rewrites the given releases' `position` to `1..n`; ids not on this board are ignored."
  def reorder_releases(board, ids) when is_list(ids), do: reorder(Release, board_id(board), ids)

  @doc """
  Creates an activity placed relative to a sibling (RE526). `attrs` holds only `name` (string
  or atom key); the position is `next_position/1` — the append — and a non-nil `anchor` then
  moves the new row with `insert_at/4` + `reorder_activities/2`. The anchor is validated
  **before** the insert: one that is not an activity of this board is
  `{:error, :invalid_anchor}` and writes nothing. The returned struct carries its final
  `position`.
  """
  @spec create_activity_at(Board.t() | integer(), map(), anchor()) ::
          {:ok, StoryActivity.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor}
  def create_activity_at(board, attrs, anchor) do
    siblings = list_activities(board)

    create_at(ids(siblings), anchor, fn -> create_activity(board, name_attrs(attrs, siblings)) end, &reorder_activity/2)
  end

  @doc "`create_activity_at/3` for a release (swimlane): the anchor must be a release of this board."
  @spec create_release_at(Board.t() | integer(), map(), anchor()) ::
          {:ok, Release.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor}
  def create_release_at(board, attrs, anchor) do
    siblings = list_releases(board)

    create_at(ids(siblings), anchor, fn -> create_release(board, name_attrs(attrs, siblings)) end, &reorder_release/2)
  end

  @doc """
  `create_activity_at/3` for a step under `activity`: the anchor must be a step **of that
  activity** (a step of a sibling activity is `{:error, :invalid_anchor}`). The new step is
  placed with `move_step/3`, given the activity's full order including the new step.
  """
  @spec create_step_at(StoryActivity.t(), map(), anchor()) ::
          {:ok, StoryStep.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor}
  def create_step_at(%StoryActivity{} = activity, attrs, anchor) do
    siblings = activity_steps(activity.board_id, activity.id)

    create_at(ids(siblings), anchor, fn -> create_step(activity, name_attrs(attrs, siblings)) end, &reorder_step/2)
  end

  @doc """
  Checks a rename of an activity, step or release **without writing it** (RE526): `:ok`, or the
  `{:error, changeset}` the matching `update_*` would return. A caller that both moves and
  renames checks the name first, so a refused name never leaves a committed move behind.
  """
  @spec validate_rename(StoryActivity.t() | StoryStep.t() | Release.t(), term()) :: :ok | {:error, Changeset.t()}
  def validate_rename(%schema{} = record, name) when schema in [StoryActivity, StoryStep, Release] do
    case record |> schema.changeset(%{name: name}) |> Changeset.apply_action(:update) do
      {:ok, _valid} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  Moves `activity` before or after a sibling activity — `insert_at/4` over the board's current
  order, then `reorder_activities/2`. A `nil` anchor is a no-op `{:ok, activity}`; an anchor that
  is not an activity of this board is `{:error, :invalid_anchor}`.
  """
  @spec reposition_activity(StoryActivity.t(), anchor()) :: {:ok, StoryActivity.t()} | {:error, :invalid_anchor}
  def reposition_activity(%StoryActivity{} = activity, anchor) do
    reposition_at(activity, ids(list_activities(activity.board_id)), anchor, &reorder_activity/2)
  end

  @doc "`reposition_activity/2` for a release."
  @spec reposition_release(Release.t(), anchor()) :: {:ok, Release.t()} | {:error, :invalid_anchor}
  def reposition_release(%Release{} = release, anchor) do
    reposition_at(release, ids(list_releases(release.board_id)), anchor, &reorder_release/2)
  end

  @doc """
  Moves `step` into `target_activity_id` (its own or another on this board) before or after a
  step of that activity, or last when `anchor` is `nil`, through `move_step/3` — so its mapped
  cards follow it by derivation. An anchor that is not a step of the target activity is
  `{:error, :invalid_anchor}`; a target activity on another board is `move_step/3`'s
  `{:error, changeset}`.
  """
  @spec reposition_step(StoryStep.t(), integer(), anchor()) ::
          {:ok, StoryStep.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor}
  def reposition_step(%StoryStep{} = step, target_activity_id, anchor) do
    ids = ids(activity_steps(step.board_id, target_activity_id))

    with :ok <- validate_anchor(ids, anchor) do
      move_step(step, target_activity_id, order_with(ids, step.id, anchor))
    end
  end

  # Validate first, then create (appended), then — anchored — move the new row into place. A bad
  # anchor therefore never leaves an appended row behind.
  defp create_at(sibling_ids, anchor, create, reorder) do
    with :ok <- validate_anchor(sibling_ids, anchor),
         {:ok, created} <- create.() do
      reposition(created, sibling_ids ++ [created.id], anchor, reorder)
    end
  end

  defp reposition_at(record, sibling_ids, anchor, reorder) do
    with :ok <- validate_anchor(sibling_ids, anchor), do: reposition(record, sibling_ids, anchor, reorder)
  end

  defp reposition(record, _ids, nil, _reorder), do: {:ok, record}
  defp reposition(record, ids, anchor, reorder), do: reorder.(record, order_with(ids, record.id, anchor))

  # `nil` appends: a target not in the list is insert_at/4's own "append" rule, so the order has
  # one definition whether or not there is an anchor.
  defp order_with(ids, id, nil), do: insert_at(ids, id, nil, :after)
  defp order_with(ids, id, {side, target_id}), do: insert_at(ids, id, target_id, side)

  defp validate_anchor(_ids, nil), do: :ok
  defp validate_anchor(ids, {side, id}) when side in @drop_sides, do: if(id in ids, do: :ok, else: invalid_anchor())
  defp validate_anchor(_ids, _anchor), do: invalid_anchor()

  defp invalid_anchor, do: {:error, :invalid_anchor}

  defp reorder_activity(%StoryActivity{} = activity, ids) do
    :ok = reorder_activities(activity.board_id, ids)
    {:ok, Repo.reload!(activity)}
  end

  defp reorder_release(%Release{} = release, ids) do
    :ok = reorder_releases(release.board_id, ids)
    {:ok, Repo.reload!(release)}
  end

  defp reorder_step(%StoryStep{} = step, ids), do: move_step(step, step.story_activity_id, ids)

  defp activity_steps(board_id, activity_id) do
    Repo.all(
      from t in StoryStep,
        where: t.board_id == ^board_id and t.story_activity_id == ^activity_id,
        order_by: [asc: t.position, asc: t.id]
    )
  end

  # The API sends string keys and `cast` refuses a map mixing string and atom keys, so the
  # create attrs are rebuilt rather than `Map.put/3`-ed onto.
  defp name_attrs(attrs, siblings) do
    %{name: Map.get(attrs, "name", Map.get(attrs, :name)), position: next_position(siblings)}
  end

  defp ids(records), do: Enum.map(records, & &1.id)

  @doc """
  Places `card` on the story map. `attrs` is an atom-keyed map of `:story_activity_id`,
  `:story_step_id` and `:release_id` — it sets the **whole** placement, so anything omitted is
  cleared (`unassign_card/1` is the all-nil case) — plus an optional `:position`.

  `:position` is a **0-based index among the target cell's other cards** — the same contract
  `Hamaca.Cards.move_card/3` uses, so there is one meaning of "index" in the app. Omitted, the
  card is appended last. The whole target cell is renumbered `1..n` inside the transaction,
  exactly as `Cards.place_at/3` renumbers a stage: renumbering *all* of it is required for
  correctness, because on the first-ever drag into a cell every other card is still `nil` and
  writing only the moved card's position would slam it to the top however far down the user
  dropped it.

  `story_activity_id` is **derived** from `story_step_id` when a step is given, so a
  conflicting activity passed alongside is ignored rather than trusted. Every id is checked
  against the card's own board; a foreign activity, step or release is rejected with
  `{:error, changeset}` and nothing is written — including no renumber. Broadcasts
  `{:card_upserted, card}` via `Hamaca.Cards.notify_upserted/1` for the moved card **only**:
  every receiver's story-map refresh refetches the board's whole card list, so the renumbered
  siblings arrive with it, and broadcasting them individually would be N redundant re-renders
  per drop. The renumbered siblings also keep their `updated_at`: only the moved card is
  re-stamped, so a map drag cannot reorder the board-lens surfaces that sort on recency.
  """
  def assign_card(%Card{} = card, attrs) when is_map(attrs) do
    case resolve_placement(card, attrs) do
      {:ok, placement} ->
        card
        |> write_placement(placement, Map.get(attrs, :position))
        |> notify_card()

      {:error, field, message} ->
        {:error, placement_error(card, field, message)}
    end
  end

  @doc """
  Re-places `cards` on one axis of the story map (RE502's bulk Release / Step move), keeping
  the other axis:

    * `:release` — each card keeps its step and activity and gets `release_id: value`; `nil`
      is "(No release)".
    * `:step` — each card keeps its release and gets `story_step_id: value`, with the activity
      derived from the step exactly as `assign_card/2` derives it. `nil` is not a step.

  A card already on `value` is left untouched — no renumber, no re-stamp — and is not in the
  returned list. The rest are written in the order given, each appended at the end of its new
  cell (each later card's renumber sees the earlier writes), all in **one** transaction: a
  foreign or unknown id rolls back every card and returns `{:error, changeset}`. Only after the
  commit is `{:card_upserted, card}` broadcast, once per changed card — broadcasting from
  inside the transaction would let listeners refetch rows that are not committed yet.
  """
  @spec replace_cards([Card.t()], :release | :step, integer() | nil) ::
          {:ok, [Card.t()]} | {:error, Changeset.t()}
  def replace_cards(cards, :release, release_id) when is_list(cards) and (is_integer(release_id) or is_nil(release_id)) do
    cards
    |> Enum.reject(&(&1.release_id == release_id))
    |> write_placements(fn card ->
      %{story_step_id: card.story_step_id, story_activity_id: card.story_activity_id, release_id: release_id}
    end)
  end

  def replace_cards(cards, :step, step_id) when is_list(cards) and is_integer(step_id) do
    cards
    |> Enum.reject(&(&1.story_step_id == step_id))
    |> write_placements(fn card -> %{story_step_id: step_id, release_id: card.release_id} end)
  end

  defp write_placements(cards, attrs_fun) do
    result = Repo.transaction(fn -> Enum.map(cards, &resolve_and_place!(&1, attrs_fun.(&1))) end)

    with {:ok, placed} <- result do
      Enum.each(placed, &notify_card({:ok, &1}))
      result
    end
  end

  # Appends `card` to its new cell inside the caller's transaction; a bad id rolls it all back.
  defp resolve_and_place!(%Card{} = card, attrs) do
    case resolve_placement(card, attrs) do
      {:ok, placement} -> place!(card, placement, nil)
      {:error, field, message} -> Repo.rollback(placement_error(card, field, message))
    end
  end

  defp placement_error(%Card{} = card, field, message) do
    card |> Card.story_map_changeset(%{}) |> Changeset.add_error(field, message)
  end

  @doc """
  Takes `card` off the story map entirely — all three columns **and** `story_map_position` nil.
  So the invariant is plain: a card in the tray has no story-map position, and re-placing it
  earns a fresh one. Broadcasts like `assign_card/2`.
  """
  def unassign_card(%Card{} = card) do
    assign_card(card, %{})
  end

  @doc """
  Places `card` in a cell relative to a sibling card (RE526) — `assign_card/2` with the
  `:position` computed from `:anchor`. `placement` is `assign_card/2`'s attrs plus an optional
  `:anchor` (`t:card_anchor/0`).

  The anchor must be a non-archived card on this board, in the **target** cell, and not `card`
  itself — anything else is `{:error, :invalid_anchor}` and writes nothing. The index is the
  anchor's 0-based index among the cell's *other* cards (the cell's display order), +1 for
  `:after`. With no anchor the card is appended.
  """
  @spec place_card(Card.t(), %{
          required(:story_step_id) => integer(),
          required(:release_id) => integer() | nil,
          optional(:anchor) => card_anchor()
        }) :: {:ok, Card.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor}
  def place_card(%Card{} = card, placement) when is_map(placement) do
    {anchor, placement} = Map.pop(placement, :anchor)

    with {:ok, index} <- anchor_index(card, placement, anchor) do
      assign_card(card, Map.put(placement, :position, index))
    end
  end

  @doc """
  Creates a card straight into a story-map cell — the one write behind both `HamacaWeb.BoardLive`'s
  inline ＋ composer and the agent API (RE526).

  `card_attrs` are `Hamaca.Cards.create_card/3`'s (string keys from the web: `"title"`,
  `"description"`); `placement` is `assign_card/2`'s attrs plus an optional `:anchor`
  (`t:card_anchor/0`). In order:

    1. the anchor is resolved to an index — an invalid one is `{:error, :invalid_anchor}` and
       nothing is written;
    2. the card is created in the board's intake stage (`Hamaca.Boards.intake_stage/1`; a board
       with no stage is `{:error, :no_intake_stage}`, a bad title `{:error, changeset}`) — a card
       must exist before it can be placed;
    3. it is placed with `assign_card/2`.

  Step 3 is **soft**: the placement's ids came off a rendered grid or an agent's earlier read,
  so the only way it fails is a race (the structure was deleted in between). The card still
  exists in the intake stage and simply shows up in the tray — `{:ok, created_card}` with
  `story_activity_id: nil` — rather than an error for a card that was in fact created. On
  success the **placed** card is returned. Both writes broadcast `{:card_upserted, card}`, so
  the board column and the map update live.
  """
  @spec create_card_in_cell(Board.t(), map(), map(), Cards.actor()) ::
          {:ok, Card.t()} | {:error, Changeset.t()} | {:error, :invalid_anchor} | {:error, :no_intake_stage}
  def create_card_in_cell(%Board{} = board, card_attrs, placement, actor) when is_map(placement) do
    {anchor, placement} = Map.pop(placement, :anchor)

    with {:ok, index} <- anchor_index(%Card{board_id: board.id}, placement, anchor),
         {:ok, stage} <- intake_stage(board),
         {:ok, card} <- Cards.create_card(stage, card_attrs, actor) do
      case assign_card(card, Map.put(placement, :position, index)) do
        {:ok, placed} -> {:ok, placed}
        {:error, _race} -> {:ok, card}
      end
    end
  end

  defp intake_stage(board) do
    case Boards.intake_stage(board) do
      %Stage{} = stage -> {:ok, stage}
      nil -> {:error, :no_intake_stage}
    end
  end

  # The anchor's 0-based slot among the target cell's OTHER cards (`card` excluded, so an
  # in-cell move does not shift by one), +1 for `:after` — `assign_card/2`'s `:position`. The
  # cell is resolved the way assign_card/2 resolves it, so "same cell" has one meaning; a
  # placement that does not resolve has no cell, so no anchor can be in it.
  defp anchor_index(_card, _placement, nil), do: {:ok, nil}

  defp anchor_index(%Card{} = card, placement, {side, %Card{id: anchor_id}}) when side in @drop_sides do
    with {:ok, cell} <- resolve_placement(card, placement),
         cell_ids = Repo.all(from c in cell_query(struct(card, cell)), select: c.id),
         index when is_integer(index) <- Enum.find_index(cell_ids, &(&1 == anchor_id)) do
      {:ok, index + side_offset(side)}
    else
      _invalid -> invalid_anchor()
    end
  end

  defp anchor_index(_card, _placement, _anchor), do: invalid_anchor()

  @doc """
  The board's non-archived **mapped** cards (`story_activity_id` set), cell by cell: ordered by
  activity id, step id, release id, then within a cell by the cell's display order — the one
  `assign_card/2` renumbers against (a nil `story_map_position` sorts after the set ones).
  """
  @spec list_mapped_cards(Board.t()) :: [Card.t()]
  def list_mapped_cards(%Board{id: board_id}) do
    query =
      from c in Card,
        where: c.board_id == ^board_id and is_nil(c.archived_at) and not is_nil(c.story_activity_id),
        order_by: [asc: c.story_activity_id, asc: c.story_step_id, asc: c.release_id]

    query |> cell_order() |> Repo.all()
  end

  @doc "How many of the board's non-archived cards are **unmapped** (in the tray)."
  @spec count_unmapped(Board.t()) :: non_neg_integer()
  def count_unmapped(%Board{id: board_id}) do
    Repo.aggregate(
      from(c in Card, where: c.board_id == ^board_id and is_nil(c.archived_at) and is_nil(c.story_activity_id)),
      :count
    )
  end

  # The placement write and the cell renumber are one transaction, so a failure leaves neither.
  defp write_placement(%Card{} = card, placement, index) do
    Repo.transaction(fn -> place!(card, placement, index) end)
  end

  # The write + renumber body, run inside the caller's transaction; a failure rolls it back.
  defp place!(%Card{} = card, placement, index) do
    case card |> Card.story_map_changeset(placement) |> Repo.update() do
      {:ok, moved} -> renumber_cell(moved, index)
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # Unmapped: a card in the tray carries no position.
  defp renumber_cell(%Card{story_activity_id: nil} = card, _index), do: set_story_map_position(card, nil)

  defp renumber_cell(%Card{id: moved_id} = card, index) do
    others = Repo.all(cell_query(card))
    index = clamp_index(index, length(others))

    others
    |> List.insert_at(index, card)
    |> Enum.with_index(1)
    |> Enum.map(fn
      {%Card{id: ^moved_id} = moved, position} -> set_story_map_position(moved, position)
      {sibling, position} -> set_sibling_position(sibling, position)
    end)
    |> Enum.find(&(&1.id == moved_id))
  end

  # The renumbered set is the **DB cell** — same board, same activity, same step, same release,
  # nil-safe (`IS NOT DISTINCT FROM`, matching the `IS DISTINCT FROM` already in
  # resync_mapped_cards/1). It is deliberately NOT the *display* cell: the last-lane fallback
  # for a release-less card is a display rule owned by HamacaWeb.StoryMapGrid, and this context
  # may not reach into the web layer. The two differ only for a card with an activity and no
  # release, which renders in the last lane beside cards explicitly in it; those strays sort
  # last (nil position) and keep their board order — and every drop writes a release
  # explicitly, so a stray stops being one the first time anyone touches it.
  #
  # Ordering before the renumber is the order the grid displays (Postgres ASC is nulls last),
  # so a renumber never reshuffles what the user is looking at. Archived cards are excluded:
  # `Cards.list_cards/1` never shows them, so letting one consume an index would shift the
  # visible order for no reason. `type/2` because Ecto cannot infer a nil parameter's type
  # inside a fragment. A card not yet created (`id: nil`, create_card_in_cell/4's anchor lookup)
  # has nothing to exclude.
  defp cell_query(%Card{} = card) do
    query =
      from c in Card,
        where:
          c.board_id == ^card.board_id and is_nil(c.archived_at) and
            fragment("? IS NOT DISTINCT FROM ?", c.story_activity_id, type(^card.story_activity_id, :integer)) and
            fragment("? IS NOT DISTINCT FROM ?", c.story_step_id, type(^card.story_step_id, :integer)) and
            fragment("? IS NOT DISTINCT FROM ?", c.release_id, type(^card.release_id, :integer))

    query = if card.id, do: where(query, [c], c.id != ^card.id), else: query

    cell_order(query)
  end

  # The ONE within-cell display order — cell_query/1 renumbers against it and
  # list_mapped_cards/1 reads with it, so what the API lists is what the grid shows.
  defp cell_order(query), do: order_by(query, [c], asc: c.story_map_position, asc: c.stage_id, asc: c.position, asc: c.id)

  defp clamp_index(nil, count), do: count
  defp clamp_index(index, count) when is_integer(index), do: index |> max(0) |> min(count)

  # A sibling is renumbered with a bare UPDATE of the one column, deliberately NOT the changeset
  # path the moved card takes, so its `updated_at` is left alone. This diverges from
  # `Cards.place_at/3`, on purpose: `updated_at` is this app's recency proxy behind orderings
  # that live in the *board* lens — `coalesce(blocked_since, updated_at)` in
  # `Cards.needs_you_feed/1`, and the terminal Done column's fallback for a card with no
  # `done_at` (it orders by `coalesce(done_at, updated_at)`, RE504). A story-map cell spans every
  # stage by construction, so re-stamping a sibling would reorder every member's needs-you feed
  # (and any `done_at`-less Done card) off a drag those surfaces never show. Returns the struct it
  # was given with the new position applied, so renumber_cell/2 still gets a full row back for
  # the moved card's neighbours.
  defp set_sibling_position(%Card{} = card, position) do
    Repo.update_all(from(c in Card, where: c.id == ^card.id), set: [story_map_position: position])
    %{card | story_map_position: position}
  end

  # The moved card DOES go through the changeset: it genuinely changed, so the `updated_at` bump
  # is correct, and `Cards.notify_upserted/1` needs the reloaded struct.
  # force_change so the UPDATE always writes, even when a caller-held struct's in-memory value
  # coincidentally matches — the same guard Hamaca.Cards.reposition/2 uses.
  defp set_story_map_position(%Card{} = card, position) do
    changeset =
      card
      |> Changeset.change()
      |> Changeset.force_change(:story_map_position, position)

    case Repo.update(changeset) do
      {:ok, updated} -> updated
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # Derivation, not trust: the step supplies its own activity, so the pair written to the card
  # can never disagree. Each id is fetched board-scoped, which is also the cross-board check.
  defp resolve_placement(%Card{board_id: board_id}, attrs) do
    with {:ok, step} <- fetch_scoped(StoryStep, Map.get(attrs, :story_step_id), board_id, :story_step_id),
         {:ok, activity} <-
           fetch_scoped(StoryActivity, Map.get(attrs, :story_activity_id), board_id, :story_activity_id),
         {:ok, release} <- fetch_scoped(Release, Map.get(attrs, :release_id), board_id, :release_id) do
      {:ok,
       %{
         story_step_id: step && step.id,
         story_activity_id: (step && step.story_activity_id) || (activity && activity.id),
         release_id: release && release.id
       }}
    end
  end

  defp fetch_scoped(_schema, nil, _board_id, _field), do: {:ok, nil}

  defp fetch_scoped(schema, id, board_id, field) do
    case Repo.get_by(schema, id: id, board_id: board_id) do
      nil -> {:error, field, "does not belong to this card's board"}
      record -> {:ok, record}
    end
  end

  defp validate_activity_on_board(changeset, board_id) do
    case Changeset.get_change(changeset, :story_activity_id) do
      nil ->
        changeset

      activity_id ->
        if Repo.exists?(from a in StoryActivity, where: a.id == ^activity_id and a.board_id == ^board_id) do
          changeset
        else
          Changeset.add_error(changeset, :story_activity_id, "must belong to the same board")
        end
    end
  end

  # One transaction, positions rewritten to 1..n in the order given, then the broadcast.
  defp reorder(schema, board_id, ids) do
    {:ok, :ok} = Repo.transaction(fn -> renumber(schema, board_id, ids) end)

    Events.broadcast(board_id, {:story_map_changed, board_id})
    :ok
  end

  # The renumber itself: no transaction, no broadcast, so `move_step/3` can compose it into its
  # own. A `where` on board_id means an id from another board simply matches nothing — no
  # error, no cross-board write.
  defp renumber(schema, board_id, ids) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    ids
    |> Enum.with_index(1)
    |> Enum.each(fn {id, position} ->
      schema
      |> where([r], r.id == ^id and r.board_id == ^board_id)
      |> Repo.update_all(set: [position: position, updated_at: now])
    end)
  end

  @doc """
  The shared story-map view settings and their defaults — the single source of truth for the
  key set. `view/1` merges over it and `put_view/3` validates against it, so a key can only
  ever be added in one place.
  """
  def view_defaults, do: @view_defaults

  @doc """
  `board`'s shared story-map view: `view_defaults/0` with the stored map merged over it, and
  any stored key that is no longer in the default set **dropped** — so a setting removed from
  `view_defaults/0` can never resurrect from an old row.
  """
  def view(%Board{} = board) do
    stored = board.story_map_view || %{}

    Map.merge(@view_defaults, Map.take(stored, Map.keys(@view_defaults)))
  end

  @doc """
  The subset of `view_defaults/0`'s keys that are FILTERS — the keys `Clear` resets and
  `filters_active?/1` compares.

  The one definition: `HamacaWeb.BoardLive`'s `clear_story_map_filters` merges
  `Map.take(view_defaults(), filter_keys())` rather than re-typing a literal, so adding a
  fourth filter later needs no change there.
  """
  def filter_keys, do: @filter_keys

  @doc """
  Whether `view`'s filters differ from the board's defaults — what drives the `Clear` link.

  Deliberately **not** "any filter is on". With `hide_complete` defaulting to `true`, "off"
  and "default" are no longer the same place, and the default is the one worth one-clicking
  back to. So `Clear` appears once hide-complete is switched OFF, reached without
  special-casing an unchecked box as "a filter".

  It lives here, beside the two things it derives from, rather than in
  `HamacaWeb.StoryMapFilter` — which is why that module's `active?/2` is gone: two answers to
  "is a filter on" is exactly the drift the one-definition rule exists to stop.
  """
  def filters_active?(view) when is_map(view) do
    Map.take(view, @filter_keys) != Map.take(@view_defaults, @filter_keys)
  end

  @doc """
  Writes several shared view settings **in one row write and one broadcast**, and is the
  single writer every other one composes.

  Board-wide and shared on purpose: every viewer of a board looks at the *same* map, which is
  what makes RE257's raw-pixel cursors land on the right card for everyone.

  Validates **every** key against `view_defaults/0` before touching the row: one unknown key
  refuses the whole batch with `{:error, :unknown_key}` and writes nothing, so a stale or
  forged client cannot inject arbitrary keys into the board row. The board row is **re-read**
  rather than trusted from the caller's struct: with eight keys in the set, merging into a
  stale in-memory view would silently clobber another session's write.

  One write means "expand this activity **and** turn Hide steps off" is atomic and sends ONE
  `{:story_map_view_changed, board_id, view}` on `"story_map_view:<board_id>"`, not three —
  deliberately NOT through `Hamaca.Events`, which bumps the board version on every call. A
  view change is not a domain mutation and must never make the CLI refetch the board.
  """
  def merge_view(%Board{id: id}, changes) when is_map(changes) do
    if known_keys?(Map.keys(changes)) do
      write_view(id, &Map.merge(&1, changes))
    else
      {:error, :unknown_key}
    end
  end

  @doc """
  Writes one shared view setting — `merge_view/2` with a single key, kept because it is the
  shape most call sites want and its contract predates the batch writer.
  """
  def put_view(%Board{} = board, key, value) when is_binary(key) do
    merge_view(board, %{key => value})
  end

  @doc """
  Flips one **boolean** shared view setting — the read-modify-write done **inside one call**,
  on the committed row.

  Not `put_view(board, key, not assigns.thing)`: a LiveView's assign only catches up when it
  processes the `{:story_map_view_changed, ...}` message the write sent, which `send/2` puts
  at the TAIL of its mailbox — behind any click that already arrived. Two fast clicks would
  both compute the flip from the same stale value and write it twice, so two clicks made one
  toggle.

  A key whose default is not a boolean is refused with `{:error, :not_a_toggle}` and writes
  nothing. Without that guard one wrong call site would replace the `"collapsed"` LIST with
  `true` and every viewer's map would break — `flip/1`'s "anything not `true` is off"
  fallback would do it silently. The closed set is therefore self-describing: boolean keys
  toggle, list keys toggle a member, everything else is a `put`.
  """
  def toggle_view(%Board{id: id}, key) when is_binary(key) do
    with :ok <- known_key(key),
         :ok <- expect_default(key, &is_boolean/1, :not_a_toggle) do
      write_view(id, &Map.put(&1, key, flip(Map.fetch!(&1, key))))
    end
  end

  @doc """
  Flips one member in and out of a **list-valued** shared view setting — the owner chips and
  the collapsed set — on the committed row, for exactly the reason `toggle_view/2` gives: an
  assign lags a render behind, so two fast clicks computed from it would both flip from the
  same stale value.

  `extra` is merged into the **same** write, so a toggle that must also clear another key is
  one row write and one broadcast. Collapsing uses it: the artboard's `toggleCollapse` clears
  focus in the same update (`docs/designs/Relay Story Map.dc.html`, line ~659), and it must —
  while focusing, `▾` on the focused band would otherwise collapse the only expanded activity.

  A key whose default is not a list is refused with `{:error, :not_a_list}`; an unknown key,
  in `key` or anywhere in `extra`, with `{:error, :unknown_key}`. Neither writes anything.
  """
  def toggle_view_member(%Board{id: id}, key, member, extra \\ %{}) when is_binary(key) and is_map(extra) do
    with :ok <- known_key(key),
         :ok <- known_keys(Map.keys(extra)),
         :ok <- expect_default(key, &is_list/1, :not_a_list) do
      write_view(id, fn current ->
        current
        |> Map.put(key, toggle_member(List.wrap(Map.fetch!(current, key)), member))
        |> Map.merge(extra)
      end)
    end
  end

  defp toggle_member(list, member) do
    if member in list, do: List.delete(list, member), else: list ++ [member]
  end

  defp known_key(key), do: if(Map.has_key?(@view_defaults, key), do: :ok, else: {:error, :unknown_key})

  defp known_keys(keys), do: if(known_keys?(keys), do: :ok, else: {:error, :unknown_key})

  defp known_keys?(keys), do: Enum.all?(keys, &Map.has_key?(@view_defaults, &1))

  # The DEFAULT's shape is what types a key, not the stored value: a row hand-edited to hold
  # a string under "hide_steps" must still toggle rather than be reclassified.
  defp expect_default(key, predicate, error) do
    if predicate.(Map.fetch!(@view_defaults, key)), do: :ok, else: {:error, error}
  end

  defp flip(value) when is_boolean(value), do: not value
  # Only reachable if a non-boolean was written to a boolean key by hand; treat anything that
  # is not `true` as off so a toggle can never crash a viewer's socket.
  defp flip(_other), do: true

  # The one row write: re-read, apply, persist, broadcast. Every public writer above is a
  # different way of building `fun`, so validation and the re-read exist exactly once.
  defp write_view(id, fun) do
    board = Repo.get!(Board, id)
    updated = fun.(view(board))

    case board |> Board.story_map_view_changeset(%{story_map_view: updated}) |> Repo.update() do
      {:ok, _board} ->
        broadcast_view(id, updated)
        {:ok, updated}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc "Subscribes the calling process to `board_id`'s shared story-map view topic."
  def subscribe_view(board_id), do: Phoenix.PubSub.subscribe(@pubsub, view_topic(board_id))

  @doc "The shared story-map view topic for `board_id`."
  def view_topic(board_id), do: "story_map_view:#{board_id}"

  # Fire-and-forget, mirroring Hamaca.Events.broadcast/2's contract: a PubSub failure can never
  # fail the interaction that triggered it.
  defp broadcast_view(board_id, view) do
    _ = Phoenix.PubSub.broadcast(@pubsub, view_topic(board_id), {:story_map_view_changed, board_id, view})
    :ok
  end

  defp broadcast_changed({:ok, _record} = result, board_id) do
    Events.broadcast(board_id, {:story_map_changed, board_id})
    result
  end

  defp broadcast_changed({:error, _reason} = result, _board_id), do: result

  defp notify_card({:ok, %Card{} = card} = result) do
    :ok = Cards.notify_upserted(card)
    result
  end

  defp notify_card({:error, _changeset} = result), do: result

  defp board_id(%Board{id: id}), do: id
  defp board_id(id) when is_integer(id), do: id
end
