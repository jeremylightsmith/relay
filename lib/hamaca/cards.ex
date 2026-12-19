defmodule Hamaca.Cards do
  @moduledoc """
  The Cards context: cards on a board, per-board ref allocation
  (RL1, RL2, ...), and per-stage ordering.

  An "actor" is either the single Hamaca AI agent (`:agent`) or a user
  (`{:user, user_id}`) — the same concept later reused for comments
  (MMF 07) and API attribution (MMF 09). RE520 — `{:user, user_id, via: :claude}` is a user
  acting through Claude (the MCP server): `create_card/3` attributes the card to the user and
  its `:created` entry stores the via (`Hamaca.Activity.actor/0`).
  """

  use Boundary,
    deps: [
      Hamaca.Activity,
      Hamaca.Boards,
      Hamaca.Brand,
      Hamaca.Events,
      Hamaca.Flows,
      Hamaca.Members,
      Hamaca.Moderation,
      Hamaca.Push,
      Hamaca.Repo,
      Hamaca.Setup,
      Hamaca.Votes,
      Schemas
    ],
    exports: [DoneWeeks]

  import Ecto.Query

  alias Hamaca.Activity
  alias Hamaca.Boards
  alias Hamaca.Cards.DoneWeeks
  alias Hamaca.Events
  alias Hamaca.Flows
  alias Hamaca.Members
  alias Hamaca.Moderation
  alias Hamaca.Push
  alias Hamaca.Repo
  alias Hamaca.Setup
  alias Hamaca.Votes
  alias Schemas.Attachment
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.CardDependency
  alias Schemas.CardOwner
  alias Schemas.CardRejection
  alias Schemas.Flow
  alias Schemas.Run
  alias Schemas.Stage
  alias Schemas.SubTask
  alias Schemas.User

  require Stage

  @typedoc "Who a change is attributed to: the Hamaca AI agent or a user (RE520: optionally via Claude)."
  @type actor :: Activity.actor()

  # Approve/reject append the card to the bottom of the target stage;
  # move_card/4 clamps this into range.
  @append_index 1_000_000

  # RE356 — a markdown code fence. Built rather than typed so the fence never has to appear
  # literally in source (it would close any markdown block quoting this file).
  @code_fence String.duplicate("`", 3)

  # Every Card column EXCEPT the heavy text bodies (:description,
  # :acceptance_criteria, :spec, :plan).
  # list_cards/1,2 loads only these so a whole-board render (LiveView columns + the
  # API index) never drags multi-KB spec/plan/description text it doesn't show
  # (RLY-67). :rejection is an inline embeds_one column and rides along in the struct;
  # anything needing the omitted text must go through get_card_by_ref/2.
  @list_card_fields [
    :id,
    :title,
    :position,
    :tag,
    :ref_number,
    :status,
    :blocked_since,
    :agent_heartbeat_at,
    :archived_at,
    # RE504 — when the card entered the terminal stage; the Done column pages by it.
    :done_at,
    :branch,
    :pr_url,
    :ai_result,
    :board_id,
    :stage_id,
    # RE264 — the story map's placement, read straight off this list by
    # HamacaWeb.StoryMapGrid.build/7. Without them every card comes back unplaced.
    :story_activity_id,
    :story_step_id,
    :release_id,
    # RE262 — the card's order within its cell. Without it every cell falls back to board order.
    :story_map_position,
    :posted_by_user_id,
    # RE500 — the requester. Without it the created_by_user preload has nothing to join.
    :created_by_user_id,
    # RE458 — the target-branch override and its spawner; the board tile's chip reads them.
    :target_branch,
    :target_inherited_from_id,
    :rejection,
    :inserted_at,
    :updated_at
  ]

  @doc """
  Creates a card in `stage` from user-supplied `attrs` (`:title`, optional
  `:tag`), attributed to `actor` (`:agent | {:user, user_id} | {:user, user_id, via: :claude}`, defaults to
  `:agent` — the API identity; web callers pass the signed-in user),
  returning `{:ok, card}` or `{:error, changeset}`.

  The next per-board `ref_number` is allocated by locking the board row
  (`SELECT ... FOR UPDATE`) and bumping `Board.card_seq` inside the
  transaction, so refs are sequential and gap-free even under concurrent
  creates. The card is inserted at the top of the stage (RLY-1 item 5). A
  successful create logs a `:created` activity entry (MMF 07) attributed to
  `actor`.

  `attrs` may carry `"spawned_from"` / `:spawned_from` (RE458): the ref of a card on the same
  board this one was spawned from. When that card's target (its active run's snapshot, else
  `effective_target/2`) differs from the board default, the child copies it as its override and
  points `target_inherited_from_id` at it; a spawner on the default records nothing. An unknown ref is `{:error, {:unknown_spawned_from, ref}}`, checked before a ref
  number is allocated.
  """
  def create_card(%Stage{} = stage, attrs, actor \\ :agent) do
    # RE458 — resolved BEFORE the transaction, so an unknown spawner never allocates a ref.
    with {:ok, inherited} <- spawn_inheritance(stage, attrs) do
      result = Repo.transaction(fn -> create_card_in_transaction(stage, attrs, inherited, actor) end)

      # After the commit: a card that never landed must never tick setup step 5.8.
      with {:ok, card} <- result, do: :ok = Setup.observe_card_created(card)
      broadcast_upserted(result)
    end
  end

  defp create_card_in_transaction(stage, attrs, inherited, actor) do
    ref_number = allocate_ref_number(stage.board_id)

    case insert_card(stage, ref_number, attrs, inherited, actor) do
      {:ok, card} ->
        {:ok, _entry} = Activity.log(card, %{type: :created, actor: actor})
        preload_owners(card)

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  # RE458 — the target a card spawned from another inherits: the spawner's target — its active
  # run's snapshot when it has one, else effective_target/2 — copied only when it differs from
  # the board's current default (a target equal to the default adds nothing, and copying it would
  # pin every card a node spawns to today's default). Copied ONCE — a later change to the spawner does not follow.
  # Returns the fields to put on the insert, never cast.
  defp spawn_inheritance(%Stage{} = stage, attrs) do
    case Map.get(attrs, "spawned_from", Map.get(attrs, :spawned_from)) do
      nil ->
        {:ok, %{}}

      ref ->
        board = Repo.get!(Board, stage.board_id)

        case spawner(board, ref) do
          nil -> {:error, {:unknown_spawned_from, ref}}
          %Card{} = spawner -> {:ok, inherited_target(board, spawner)}
        end
    end
  end

  defp spawner(%Board{} = board, ref) when is_binary(ref) do
    case parse_ref_number(board, ref) do
      {:ok, ref_number} -> Repo.get_by(Card, board_id: board.id, ref_number: ref_number)
      :error -> nil
    end
  end

  defp spawner(%Board{}, _ref), do: nil

  defp inherited_target(%Board{} = board, %Card{} = spawner) do
    target = active_run_target(spawner) || effective_target(board, spawner)

    if target == board.target_branch,
      do: %{},
      else: %{target_branch: target, target_inherited_from_id: spawner.id}
  end

  defp active_run_target(%Card{} = spawner) do
    case active_run_context(spawner) do
      %{"target" => target} when is_binary(target) -> target
      _no_snapshot -> nil
    end
  end

  # The context of the card's active (`:running`/`:parked`) run, or nil when it has none.
  # Boundary: like stranded_run/2, Cards reads Schemas.Run directly — Runs depends on Cards.
  defp active_run_context(%Card{id: card_id}) do
    Repo.one(from r in Run, where: r.card_id == ^card_id and r.status in ^Run.active_statuses(), select: r.context)
  end

  defp active_run?(%Card{id: card_id}) do
    Repo.exists?(from r in Run, where: r.card_id == ^card_id and r.status in ^Run.active_statuses())
  end

  @doc """
  The branch `card`'s work targets (RE458): its own `target_branch` override, else `board`'s
  default. The ONLY place that resolution is made — the run snapshot, the API and the UI all
  call it.
  """
  @spec effective_target(Board.t(), Card.t()) :: String.t()
  def effective_target(%Board{target_branch: default}, %Card{target_branch: override}), do: override || default

  @doc """
  Sets (a string) or clears (`nil` / blank — inherit the board default) `card`'s target-branch
  override (RE458), attributed to `actor`. The name is validated first
  (`Schemas.Card.target_changeset/2`, `{:error, changeset}`); then a card with an active
  (`:running`/`:parked`) run is refused with `{:error, :run_active}` — its run already froze its
  target. A real change clears `target_inherited_from_id`, logs a `:target_changed` activity
  (`%{"from" => old, "to" => new}`) and broadcasts `{:card_upserted, card}`; a no-op re-set
  writes, logs and broadcasts nothing.
  """
  @spec set_target_branch(Card.t(), String.t() | nil, actor()) ::
          {:ok, Card.t()} | {:error, :run_active} | {:error, Ecto.Changeset.t()}
  def set_target_branch(%Card{} = card, target_branch, actor) do
    changeset = Card.target_changeset(card, %{target_branch: target_branch})

    cond do
      not changeset.valid? ->
        {:error, %{changeset | action: :update}}

      active_run?(card) ->
        {:error, :run_active}

      changeset.changes == %{} ->
        {:ok, preload_owners(card)}

      true ->
        fn ->
          updated = Repo.update!(changeset)
          meta = %{"from" => card.target_branch, "to" => updated.target_branch}
          {:ok, _entry} = Activity.log(updated, %{type: :target_changed, actor: actor, meta: meta})
          preload_owners(updated)
        end
        |> Repo.transaction()
        |> broadcast_upserted()
    end
  end

  @doc """
  The ref of the card `card`'s target override was copied from when it was spawned (RE458), or
  `nil` when it was not (or that card is gone, or is not on `board`).
  """
  @spec target_inherited_from_ref(Board.t(), Card.t()) :: String.t() | nil
  def target_inherited_from_ref(%Board{}, %Card{target_inherited_from_id: nil}), do: nil

  def target_inherited_from_ref(%Board{} = board, %Card{target_inherited_from_id: spawner_id}) do
    from(c in Card, where: c.id == ^spawner_id and c.board_id == ^board.id, select: c.ref_number)
    |> Repo.one()
    |> case do
      nil -> nil
      ref_number -> Card.format_ref(board.key, ref_number)
    end
  end

  @doc """
  Orchestrates one public-board idea submission (RLY-225): resolves the board's
  `public_intake_stage_id`, enforces the per-account rate limit, creates the card
  attributed to the poster with `posted_by_user_id` stamped programmatically, and
  applies the poster's first vote.

  A poster the board owner blocked (`Hamaca.Moderation.blocked?/2`, RE523) is refused first,
  before the intake-stage and rate-limit checks.

  Returns `{:ok, card}` or `{:error, :blocked | :no_intake_stage | :rate_limited | changeset}`.
  The `create_card` upsert broadcast and the `Votes.toggle_vote` vote-changed
  broadcast both fire on the board topic, so open boards update live.
  """
  def post_public_idea(%Board{} = board, %User{} = user, attrs) do
    cond do
      Moderation.blocked?(board, user) ->
        {:error, :blocked}

      is_nil(board.public_intake_stage_id) ->
        {:error, :no_intake_stage}

      not within_public_post_limit?(user) ->
        {:error, :rate_limited}

      true ->
        stage = Repo.get!(Stage, board.public_intake_stage_id)

        case create_card(stage, public_idea_attrs(attrs), {:user, user.id}) do
          {:ok, card} ->
            {:ok, card} = stamp_poster(card, user)
            {:ok, _added} = Votes.toggle_vote(user, card)
            {:ok, card}

          {:error, changeset} ->
            {:error, changeset}
        end
    end
  end

  @doc """
  The public-post rate-limit policy (RLY-225): a list of `{window_seconds, max_count}`
  windows. The single source of truth for the caps — every consumer calls this; the
  literal numbers are never re-typed (AGENTS.md magic-value discipline).
  """
  def public_post_limits, do: [{3600, 5}, {86_400, 20}]

  @doc """
  True when `user` may post another public idea — i.e. for every
  `{window, max}` in `public_post_limits/0`, the user has posted fewer than
  `max` cards (`posted_by_user_id == user.id`) inside that window. The count is
  global per account, across all boards.
  """
  def within_public_post_limit?(%User{id: user_id}) do
    now = DateTime.utc_now()

    Enum.all?(public_post_limits(), fn {window_seconds, max_count} ->
      since = DateTime.add(now, -window_seconds, :second)

      count =
        Repo.aggregate(
          from(c in Card, where: c.posted_by_user_id == ^user_id and c.inserted_at > ^since),
          :count
        )

      count < max_count
    end)
  end

  @doc """
  Returns all of `board`'s non-archived cards, ordered by stage then
  `position` — the render order within each stage column. Archived cards
  (RLY-4) are excluded, so they drop out of every stage/category/WIP count
  for free.

  **Loads a trimmed projection (RLY-67):** `description`, `acceptance_criteria`,
  `spec`, and `plan` come back `nil` — a whole-board view never renders them. Anything needing
  those heavy text bodies must fetch the full card via `get_card_by_ref/2`
  (the drawer already does). Every other column, the `owners: :user` and
  ordered `sub_tasks` preloads, and the `rejection` embed are populated.
  That includes the three story-map columns (`story_activity_id`, `story_step_id`,
  `release_id`), which `HamacaWeb.StoryMapGrid` places the card by (RE264).

  `opts`:
    * `:exclude_stage_ids` — a list of stage ids to drop from the result
      (the API index passes the board's top-level Done stage ids by default).
  """
  def list_cards(%Board{id: board_id}, opts \\ []) do
    exclude_stage_ids = Keyword.get(opts, :exclude_stage_ids, [])

    Card
    |> where([c], c.board_id == ^board_id and is_nil(c.archived_at))
    |> exclude_stages(exclude_stage_ids)
    |> order_by([c], asc: c.stage_id, asc: c.position, asc: c.id)
    |> select([c], struct(c, @list_card_fields))
    |> Repo.all()
    |> Repo.preload(card_preloads())
  end

  defp exclude_stages(query, []), do: query
  defp exclude_stages(query, ids), do: where(query, [c], c.stage_id not in ^ids)

  @doc """
  The cards on `board` whose ref or title matches `query` — the ONE definition of what
  "matches" means (RE198). Every surface calls this: `GET /api/cards?q=`, `./hamaca search`,
  and the board header's results popover. There is deliberately no second predicate anywhere.

  Ranking is two-tier:

    1. **The exact ref hit, if any.** A query that names a card on this board — `RLY198`,
       `rly198`, `RLY-198`, or a bare `198` — puts that card at position 0. A ref for another
       board's key does not parse and simply falls through to text matching; `board_id`
       scoping means a ref can never resolve across boards, which is also the authorization
       check (the same reasoning `get_card_by_ref/2` records).
    2. **Then title matches, in board order** (`stage_id asc, position asc, id asc` — the
       order `list_cards/1` renders). The ref hit is excluded from this second query, so it
       can never appear twice.

  Matching is **token-AND and case-insensitive**: the query splits on whitespace and a card
  matches when *every* token appears in its title, so `story map` and `map story` both find
  "Story map filter focus". A blank or whitespace-only query returns `[]` — never the whole
  board.

  **Corpus:** every non-archived card on the board, Done included — finished work is exactly
  what the terminal column's bounded window hides, so search must not hide it too.

  `opts`:
    * `:archived` — `true` **widens** the corpus so archived cards join the results (it does
      not switch to archived-only). Defaults to `false`.
    * `:limit` — caps the total returned, the ref hit counting toward it. Defaults to `nil`
      (all).

  Results carry the same trimmed projection and preloads as `list_cards/1`, so a result
  renders like any board card and the heavy `description`/`spec`/`plan`/`acceptance_criteria`
  bodies stay unloaded.
  """
  @spec search(Board.t(), String.t(), keyword()) :: [Card.t()]
  def search(%Board{} = board, query, opts \\ []) when is_binary(query) do
    archived? = Keyword.get(opts, :archived, false)
    limit = Keyword.get(opts, :limit)
    trimmed = String.trim(query)

    case String.split(trimmed) do
      [] ->
        []

      tokens ->
        ref_hits = search_ref_hits(board, trimmed, archived?)
        title_hits = search_title_hits(board, tokens, archived?, Enum.map(ref_hits, & &1.id), limit)

        (ref_hits ++ title_hits)
        |> take_limit(limit)
        |> Repo.preload(card_preloads())
    end
  end

  # The exact-ref half of search/3. A 0- or 1-element list rather than `card | nil` so the
  # caller concatenates instead of juggling a nil.
  defp search_ref_hits(board, query, archived?) do
    with {:ok, ref_number} <- search_ref_number(board, query),
         %Card{} = card <-
           Card
           |> where([c], c.board_id == ^board.id and c.ref_number == ^ref_number)
           |> archived_scope(archived?)
           |> select([c], struct(c, @list_card_fields))
           |> Repo.one() do
      [card]
    else
      _ -> []
    end
  end

  # The ref a search query names, if any. `parse_ref_number/2` stays the ONE ref parser; this
  # only widens what reaches it — a bare positive integer (the ref number on its own), and a
  # ref typed in lower case, which a human searching absolutely will do. Scans every
  # whitespace token rather than only the query as a whole, so a compound query like
  # "198 widget" still finds the ref (its title tokens are matched separately, in
  # search_title_hits/5).
  defp search_ref_number(board, query) do
    query
    |> String.split()
    |> Enum.find_value(&token_ref_number(board, &1))
    |> case do
      nil -> :error
      ref_number -> {:ok, ref_number}
    end
  end

  defp token_ref_number(board, token) do
    case Integer.parse(token) do
      {ref_number, ""} when ref_number > 0 ->
        ref_number

      _ ->
        case parse_ref_number(board, token) do
          {:ok, ref_number} -> ref_number
          :error -> upcased_ref_number(board, token)
        end
    end
  end

  defp upcased_ref_number(board, token) do
    case parse_ref_number(board, String.upcase(token)) do
      {:ok, ref_number} -> ref_number
      :error -> nil
    end
  end

  defp search_title_hits(board, tokens, archived?, exclude_ids, limit) do
    Card
    |> where([c], c.board_id == ^board.id and c.id not in ^exclude_ids)
    |> archived_scope(archived?)
    |> title_token_filter(tokens)
    |> order_by([c], asc: c.stage_id, asc: c.position, asc: c.id)
    |> select([c], struct(c, @list_card_fields))
    |> limit_query(limit)
    |> Repo.all()
  end

  defp title_token_filter(query, tokens) do
    Enum.reduce(tokens, query, fn token, acc ->
      pattern = "%" <> escape_like(token) <> "%"
      where(acc, [c], ilike(c.title, ^pattern))
    end)
  end

  # `%` and `_` are ILIKE wildcards: left unescaped, `search %` would return the entire board.
  # Postgres's default LIKE escape character is a backslash, so the backslash itself is
  # escaped first — otherwise a title containing one would be unsearchable.
  defp escape_like(token) do
    token
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  # `:archived` WIDENS the corpus rather than switching to archived-only, so `true` drops the
  # filter entirely instead of inverting it.
  defp archived_scope(query, true), do: query
  defp archived_scope(query, false), do: where(query, [c], is_nil(c.archived_at))

  defp limit_query(query, nil), do: query
  defp limit_query(query, max), do: limit(query, ^max)

  defp take_limit(cards, nil), do: cards
  defp take_limit(cards, max), do: Enum.take(cards, max)

  # A card's **effective done time** (RE504): when it entered the terminal stage (`done_at`),
  # falling back to `updated_at` for a card that became terminal without moving (a stage
  # reorder or a promoted stage). The one SQL definition every Done query orders, filters and
  # buckets on; `Schemas.Card.done_time/1` is its in-memory twin.
  defmacrop effective_done_at(card) do
    quote do
      coalesce(unquote(card).done_at, unquote(card).updated_at)
    end
  end

  # The ISO week start (Monday) of a card's effective done time, read in `zone` (a bound
  # parameter): `utc_datetime` columns are `timestamp without time zone` holding UTC, hence the
  # double `AT TIME ZONE`. Postgres' `date_trunc('week', …)` on a local timestamp is ISO Monday.
  defmacrop local_done_week(card, zone) do
    quote do
      type(
        fragment(
          "date_trunc('week', (? AT TIME ZONE 'UTC') AT TIME ZONE ?)::date",
          effective_done_at(unquote(card)),
          ^unquote(zone)
        ),
        :date
      )
    end
  end

  defp done_scope(stage_id), do: where(Card, [c], c.stage_id == ^stage_id and is_nil(c.archived_at))

  defp newest_done_first(query), do: order_by(query, [c], desc: effective_done_at(c), desc: c.id)

  @doc """
  Returns the newest `limit` non-archived cards in `stage`, ordered by **effective done time**
  (`done_at`, else `updated_at` — `Schemas.Card.done_time/1`) desc, then `id` desc (RLY-53,
  RE504). It backs the terminal Done column's bounded reads: the legacy count page and
  `stage_column/2`'s `done_column_window/0`. Owners (`:user`) and position-ordered sub_tasks are
  preloaded exactly like `list_cards/1`, so the board columns can render the result directly.
  """
  def list_stage_cards(%Stage{id: stage_id}, limit) when is_integer(limit) and limit >= 0 do
    stage_id
    |> done_scope()
    |> newest_done_first()
    |> limit(^limit)
    |> Repo.all()
    |> Repo.preload(card_preloads())
  end

  @doc """
  Every non-archived card in the terminal `stage` whose effective done time is at or after
  `cutoff`, newest first (effective done time desc, `id` desc), preloaded like
  `list_stage_cards/2` (RE504). The Done column's week-paged read: `cutoff` is a week start from
  `latest_done_cutoff/2` or `older_done_cutoff/4`.
  """
  @spec list_done_cards(Stage.t(), DateTime.t()) :: [Card.t()]
  def list_done_cards(%Stage{id: stage_id}, %DateTime{} = cutoff) do
    stage_id
    |> done_scope()
    |> where([c], effective_done_at(c) >= type(^cutoff, :utc_datetime))
    |> newest_done_first()
    |> Repo.all()
    |> Repo.preload(card_preloads())
  end

  @doc """
  The start (`DoneWeeks.cutoff/2`) of the week, in `zone`, holding the newest effective done
  time among `stage`'s non-archived cards — the Done column's first page (RE504). `nil` when
  the stage has none.
  """
  @spec latest_done_cutoff(Stage.t(), String.t()) :: DateTime.t() | nil
  def latest_done_cutoff(%Stage{id: stage_id}, zone) do
    zone = DoneWeeks.zone(zone)

    stage_id
    |> done_scope()
    |> select([c], type(max(effective_done_at(c)), :utc_datetime))
    |> Repo.one()
    |> case do
      nil -> nil
      newest -> newest |> DoneWeeks.week_start(zone) |> DoneWeeks.cutoff(zone)
    end
  end

  @doc """
  The cutoff that reveals the next `n` **non-empty** weeks, in `zone`, older than `cutoff`
  (RE504): one query for the distinct local week starts of `stage`'s non-archived cards done
  before `cutoff`, newest first, `LIMIT n`, then `DoneWeeks.cutoff/2` of the last one returned
  (the `n`-th, or the oldest when fewer remain). Empty weeks are skipped. `nil` when nothing
  older remains.
  """
  @spec older_done_cutoff(Stage.t(), DateTime.t(), String.t(), pos_integer()) :: DateTime.t() | nil
  def older_done_cutoff(%Stage{id: stage_id}, %DateTime{} = cutoff, zone, n) when is_integer(n) and n > 0 do
    zone = DoneWeeks.zone(zone)

    weeks =
      stage_id
      |> done_scope()
      |> where([c], effective_done_at(c) < type(^cutoff, :utc_datetime))
      |> select([c], %{week: local_done_week(c, zone)})

    from(w in subquery(weeks), distinct: true, order_by: [desc: w.week], limit: ^n, select: w.week)
    |> Repo.all()
    |> List.last()
    |> case do
      nil -> nil
      oldest -> DoneWeeks.cutoff(oldest, zone)
    end
  end

  @doc """
  Whether any non-archived card in `stage` has an effective done time before `cutoff` — the
  Done column's "anything older to show?" check (RE504).
  """
  @spec done_before?(Stage.t(), DateTime.t()) :: boolean()
  def done_before?(%Stage{id: stage_id}, %DateTime{} = cutoff) do
    stage_id
    |> done_scope()
    |> where([c], effective_done_at(c) < type(^cutoff, :utc_datetime))
    |> Repo.exists?()
  end

  @done_weeks_per_page 4

  @doc """
  How many non-empty weeks the terminal Done column reveals per batch (RE504). The single
  source of truth for the batch size — the board's week paging and its "Show more" label both
  read it here; the literal is never re-typed (AGENTS.md magic-value discipline).
  """
  @spec done_weeks_per_page() :: pos_integer()
  def done_weeks_per_page, do: @done_weeks_per_page

  @done_column_window 200

  @doc """
  The cap on `stage_column/2`'s terminal Done read (RE504): how many of the newest cards
  neighbor navigation (`stage_neighbors/2`) and the native swipe bridge see. The single source
  of truth for that bound — every consumer calls this.
  """
  @spec done_column_window() :: pos_integer()
  def done_column_window, do: @done_column_window

  @doc """
  Refs of the cards immediately before/after `card` within its own stage column,
  in the same order the board renders that column (RLY-227). Returns
  `%{prev: ref | nil, next: ref | nil}`; `nil` at either end of the column.

  Reuses the board's own ordered reads so neighbor order can never drift from the
  rendered order: a non-terminal stage follows `list_cards/1`'s position order; the
  terminal Done column follows `list_stage_cards/2`'s effective-done-time order, capped at
  `done_column_window/0`. Requires `board.stages` preloaded.
  """
  def stage_neighbors(%Board{} = board, %Card{stage_id: stage_id} = card) do
    board
    |> stage_column(stage_id)
    |> neighbors_around(board, card.id)
  end

  @doc """
  The ordered, non-archived cards the board renders for `stage_id`: the terminal
  Done column's newest cards by effective done time (capped at `done_column_window/0`), else the
  position-ordered slice of `list_cards/1`. The single source of column order —
  `stage_neighbors/2` (desktop chevrons/arrow keys) and the embed card-tap
  bridge's tapped-column payload (RLY-234, native swipe) both read it, so the
  two can never disagree about a column's order. Requires `board.stages`
  preloaded.
  """
  def stage_column(%Board{} = board, stage_id) do
    case Boards.terminal_stage(board.stages) do
      %Stage{id: ^stage_id} = terminal -> list_stage_cards(terminal, done_column_window())
      _other -> board |> list_cards() |> Enum.filter(&(&1.stage_id == stage_id))
    end
  end

  @doc """
  The card's stage column as navigation entries, `%{ref:, kind:}` each, in `stage_column/2`
  order with `Schemas.Card.nav_kind/1` as the kind (RE532). The single source of the native
  ‹ › list — the embed card-tap bridge's `cards` payload and `GET /api/all/cards/:ref`'s
  `column` both read it, so the two can never disagree. Requires `board.stages` preloaded.
  """
  @spec nav_column(Board.t(), Card.t()) :: [%{ref: String.t(), kind: String.t() | nil}]
  def nav_column(%Board{} = board, %Card{stage_id: stage_id}) do
    board
    |> stage_column(stage_id)
    |> Enum.map(&%{ref: ref(board, &1), kind: Card.nav_kind(&1)})
  end

  @doc """
  The ref of the next card awaiting review in the decided card's lane, in
  `stage_column/2` order — what the review drawer advances to after an Approve or
  Request changes (RE388). `nil` when no other card in the lane awaits review.

  `before_ids` is the lane's card ids in `stage_column/2` order, captured BEFORE the
  decision. The scan starts just below `decided_card_id` and wraps to the top (from the
  start when the decided card is absent), never returning the decided card itself. A
  candidate must still be in the lane's post-decision `stage_column/2` and satisfy
  `Schemas.Card.awaiting_review?/1`; cards that arrived after the decision are ignored.
  Reads `stage_column/2` once, so order can never drift from the rendered order.
  Requires `board.stages` preloaded.
  """
  @spec next_awaiting_review(Board.t(), integer(), [integer()], integer()) :: String.t() | nil
  def next_awaiting_review(%Board{} = board, stage_id, before_ids, decided_card_id) do
    lane = Map.new(stage_column(board, stage_id), &{&1.id, &1})

    {above, below} =
      case Enum.find_index(before_ids, &(&1 == decided_card_id)) do
        nil -> {before_ids, []}
        idx -> Enum.split(before_ids, idx + 1)
      end

    (below ++ above)
    |> Enum.reject(&(&1 == decided_card_id))
    |> Enum.map(&Map.get(lane, &1))
    |> Enum.find(&(&1 && Card.awaiting_review?(&1)))
    |> case do
      %Card{} = next -> ref(board, next)
      nil -> nil
    end
  end

  defp neighbors_around(column, board, card_id) do
    case Enum.find_index(column, &(&1.id == card_id)) do
      nil -> %{prev: nil, next: nil}
      idx -> %{prev: neighbor_ref(column, board, idx - 1), next: neighbor_ref(column, board, idx + 1)}
    end
  end

  defp neighbor_ref(_column, _board, idx) when idx < 0, do: nil

  defp neighbor_ref(column, board, idx) do
    case Enum.at(column, idx) do
      %Card{} = neighbor -> ref(board, neighbor)
      nil -> nil
    end
  end

  @doc """
  Archives `card` (RLY-4): a reversible soft-hide. Stamps `archived_at`
  (truncated UTC, like boards), attributes an `:archived` activity to
  `actor` (`:agent | {:user, user_id}`, defaults to `:agent`), and
  broadcasts `{:card_archived, card}` so open boards drop it from its
  column. Idempotent-friendly: archiving an already-archived card is a
  harmless re-stamp that logs nothing new (only the active→archived
  transition logs `:archived`). Returns `{:ok, card}` with owners
  preloaded.

  Also deletes the dependency rows pointing AT the card (RE93 decision 2), permanently freeing
  its dependents; the card's own blocked-by rows survive an archive/unarchive round trip.

  RE496 — archiving an active card that counted toward the badge (needs-you, or agent-stalled)
  sends the board's members one silent badge-only push (`badge_changed/1`).
  """
  def archive_card(%Card{} = card, actor \\ :agent) do
    was_active? = is_nil(card.archived_at)
    # RE496 — decided on the pre-archive card: archiving drops a counting card out of the badge.
    badge_drops? = was_active? and card |> preload_owners() |> counts_toward_badge?()

    {:ok, archived} =
      card
      |> Ecto.Changeset.change(archived_at: DateTime.truncate(DateTime.utc_now(), :second))
      |> Repo.update()

    archived = preload_owners(archived)

    if was_active? do
      {:ok, _entry} = Activity.log(archived, %{type: :archived, actor: actor})
    end

    # RE93 decision 2: archiving a card deletes the dependency rows pointing AT it, freeing its
    # dependents permanently — unarchiving does NOT restore them. The card's own OUTGOING rows
    # (what it was waiting on) are untouched, so unarchiving restores its own blocked-by list.
    # Runs BEFORE the broadcast so every open board recomputes and frees the dependents in the
    # same beat.
    Repo.delete_all(from d in CardDependency, where: d.depends_on_card_id == ^archived.id)

    Events.broadcast(archived.board_id, {:card_archived, archived})
    if badge_drops?, do: :ok = badge_changed(Repo.get!(Board, archived.board_id))
    {:ok, archived}
  end

  @doc """
  Restores an archived `card` (RLY-4): clears `archived_at`, attributes an
  `:unarchived` activity to `actor`, and broadcasts the existing
  `{:card_upserted, card}` so open boards re-insert it through the current
  upsert handler (no dedicated restore event). Only the archived→active
  transition logs and broadcasts; restoring an already-active card is a
  no-op. Returns `{:ok, card}` with owners preloaded.
  """
  def unarchive_card(%Card{} = card, actor \\ :agent) do
    was_archived? = not is_nil(card.archived_at)

    {:ok, restored} =
      card
      |> Ecto.Changeset.change(archived_at: nil)
      |> Repo.update()

    restored = preload_owners(restored)

    if was_archived? do
      {:ok, _entry} = Activity.log(restored, %{type: :unarchived, actor: actor})
      Events.broadcast(restored.board_id, {:card_upserted, restored})
    end

    {:ok, restored}
  end

  @doc """
  The board's archived cards, most-recently-archived first, with `:stage`
  and `owners` preloaded — the "Archived cards" modal's list.
  """
  def list_archived_cards(%Board{id: board_id}) do
    Repo.all(
      from c in Card,
        where: c.board_id == ^board_id and not is_nil(c.archived_at),
        order_by: [desc: c.archived_at, desc: c.id],
        preload: [:stage, owners: :user]
    )
  end

  @doc """
  The distinct tags in use on the board's non-archived cards, sorted
  alphabetically — the drawer tag editor's datalist suggestions (RLY-114).
  """
  def list_board_tags(board_id) do
    Repo.all(
      from c in Card,
        where: c.board_id == ^board_id and is_nil(c.archived_at) and not is_nil(c.tag),
        distinct: true,
        order_by: c.tag,
        select: c.tag
    )
  end

  @doc "How many of the board's cards are archived (the header button's badge)."
  def count_archived_cards(%Board{id: board_id}) do
    Repo.aggregate(from(c in Card, where: c.board_id == ^board_id and not is_nil(c.archived_at)), :count)
  end

  @doc "Delegates to `Schemas.Card.format_ref/2`, the single definition of the ref format (RE417)."
  defdelegate format_ref(key, ref_number), to: Card

  @doc "Delegates to `Schemas.Card.ref/2`, the single definition of the ref format (RE417)."
  defdelegate ref(board, card), to: Card

  @doc """
  Updates a card's user/agent-editable attributes (`:title`, `:description`,
  `:acceptance_criteria`, `:spec`, `:tag`, `:branch`, `:plan`), returning
  `{:ok, card}` or `{:error, changeset}`. The programmatic fields (`board_id`,
  `stage_id`, `position`, `ref_number`) are never cast and cannot be changed here.
  """
  def update_card(%Card{} = card, attrs) do
    card
    |> Card.changeset(attrs)
    |> Repo.update()
    |> preload_owners_result()
    |> broadcast_upserted()
  end

  @doc """
  Sets or clears a card's `public_description` (RLY-69, owner action from the drawer).
  A blank/whitespace-only string clears it to `nil`. Broadcasts `{:card_upserted, card}`
  so open boards and the public board re-render. Returns `{:ok, card}` (owners preloaded).
  """
  def set_public_description(%Card{} = card, text) do
    value =
      case text do
        t when is_binary(t) -> if String.trim(t) == "", do: nil, else: t
        _ -> nil
      end

    card
    |> Ecto.Changeset.change(public_description: value)
    |> Repo.update()
    |> preload_owners_result()
    |> broadcast_upserted()
  end

  @doc """
  Replaces the card's whole sub-task checklist with `attrs_list` (a list of
  `%{"title" => ..., "done" => bool?}` maps) inside a transaction: deletes the
  card's existing sub_tasks and inserts the new list with `position` 0..n. Used by
  the Plan stage to write the checklist. Returns `{:ok, card}` (sub_tasks preloaded
  in position order) or `{:error, changeset}`; broadcasts `{:card_upserted, card}`.
  """
  def set_sub_tasks(%Card{} = card, attrs_list) when is_list(attrs_list) do
    result =
      Repo.transaction(fn ->
        Repo.delete_all(from st in SubTask, where: st.card_id == ^card.id)

        attrs_list
        |> Enum.with_index()
        |> Enum.each(fn {attrs, position} -> insert_sub_task!(card, attrs, position) end)

        reload_with_owners(card)
      end)

    broadcast_upserted(result)
  end

  @doc """
  Sets one sub-task's `done` flag, scoped to `card`. Used by the Code stage (mark an
  item complete) and the drawer toggle. Returns `{:ok, card}` (reloaded, preloaded)
  or `{:error, :not_found}` when the id isn't one of the card's sub_tasks; broadcasts
  `{:card_upserted, card}`.
  """
  def set_sub_task_done(%Card{} = card, sub_task_id, done) when is_integer(sub_task_id) and is_boolean(done) do
    case Repo.get_by(SubTask, id: sub_task_id, card_id: card.id) do
      %SubTask{} = sub_task ->
        {:ok, _updated} = sub_task |> SubTask.changeset(%{done: done}) |> Repo.update()
        broadcast_upserted({:ok, reload_with_owners(card)})

      nil ->
        {:error, :not_found}
    end
  end

  @doc """
  A card's tasks — its `sub_tasks` rows — in `position` order (RE355).

  Tasks are addressable one row at a time through `get_task/2`, `add_tasks/2`, `update_task/3`,
  `move_task/3` and `delete_task/2`. None of them rewrites another row's id, title, body or `done`, so a
  surviving row keeps every `node_executions.sub_task_id` bound to it — unlike
  `set_sub_tasks/2`, the full replace (`./hamaca sub-tasks`), which deletes and re-inserts the whole set.
  """
  def list_tasks(%Card{} = card) do
    Repo.all(from st in SubTask, where: st.card_id == ^card.id, order_by: st.position)
  end

  @doc "How many tasks (`sub_tasks` rows) `card` has — a count query, no bodies loaded."
  def task_count(%Card{id: card_id}) do
    Repo.aggregate(from(st in SubTask, where: st.card_id == ^card_id), :count)
  end

  @doc """
  One of `card`'s tasks by id: `{:ok, %SubTask{}}`, or `{:error, :not_found}` when the id is
  not one of `card`'s rows (another card's task included).
  """
  def get_task(%Card{} = card, id) when is_integer(id) do
    case Repo.get_by(SubTask, id: id, card_id: card.id) do
      %SubTask{} = task -> {:ok, task}
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Appends `attrs_list` (maps carrying `title` and an optional `body`; nothing else is read) to
  `card`'s tasks in ONE transaction and broadcasts `{:card_upserted, card}`.

  **Ordering:** the batch lands at `max(position) + 1 …` (0 on an empty card), in argument
  order; existing rows are not touched. The card row is locked `FOR UPDATE` first, so two
  concurrent appends cannot compute the same `max(position)`.

  All-or-nothing: any invalid attrs (e.g. a blank title) rolls the whole batch back →
  `{:error, changeset}`. `[]` → `{:error, :empty}` — nothing to add is a caller bug, not a
  no-op. Returns `{:ok, tasks}`, the inserted rows in argument order.
  """
  def add_tasks(%Card{}, []), do: {:error, :empty}

  def add_tasks(%Card{} = card, attrs_list) when is_list(attrs_list) do
    result =
      Repo.transaction(fn ->
        lock_card!(card)

        attrs_list
        |> Enum.with_index(next_task_position(card))
        |> Enum.map(fn {attrs, position} -> insert_sub_task!(card, task_attrs(attrs), position) end)
      end)

    notify_task_write(result, card)
  end

  @doc """
  Updates ONLY the `title` and/or `body` of one of `card`'s tasks — `attrs` is filtered to those
  two keys, so this path can neither flip `done` (that is `set_sub_task_done/3`) nor move
  `position`. Broadcasts `{:card_upserted, card}`. Returns `{:ok, task}`,
  `{:error, :not_found}`, or `{:error, changeset}` (e.g. a blank title).
  """
  def update_task(%Card{} = card, id, attrs) when is_integer(id) and is_map(attrs) do
    with {:ok, task} <- get_task(card, id),
         {:ok, updated} <- task |> SubTask.changeset(task_attrs(attrs)) |> Repo.update() do
      :ok = notify_upserted(card)
      {:ok, updated}
    end
  end

  @doc """
  Deletes one of `card`'s tasks and closes the gap: every row of `card` with a higher
  `position` is decremented by 1 in the same transaction (under a `FOR UPDATE` lock on the card
  row), so positions stay `0..n-1`. Executions bound to the deleted row get their
  `sub_task_id` nilified by the FK — correct, the task is gone. Broadcasts
  `{:card_upserted, card}`. Returns `{:ok, deleted_task}` (with its pre-delete `position`) or
  `{:error, :not_found}`.
  """
  def delete_task(%Card{} = card, id) when is_integer(id) do
    result =
      Repo.transaction(fn ->
        lock_card!(card)

        with {:ok, task} <- get_task(card, id),
             {:ok, deleted} <- Repo.delete(task) do
          Repo.update_all(
            from(st in SubTask, where: st.card_id == ^card.id and st.position > ^task.position),
            inc: [position: -1]
          )

          deleted
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    notify_task_write(result, card)
  end

  @doc """
  Moves one of `card`'s tasks to `to_position` — a position-only reorder (RE507). The target is
  clamped to `0..count-1` (the count read under the lock, not from the caller's possibly-stale
  `card.sub_tasks`), and the rows between the old and new slot shift by ±1 in the same
  transaction, under the same `FOR UPDATE` card lock as `delete_task/2`, so positions stay
  `0..n-1`. No row's id, title, body or `done` is written, so every `node_executions.sub_task_id`
  binding survives. Not exposed on the agent `/api` or `./hamaca` — it backs the drawer's human
  editing surface.

  Broadcasts `{:card_upserted, card}` (a same-position move included). Returns `{:ok, task}`,
  the moved row with its new `position`, or `{:error, :not_found}` when `id` is not one of
  `card`'s tasks — nothing written, nothing broadcast.
  """
  @spec move_task(Card.t(), integer(), integer()) :: {:ok, SubTask.t()} | {:error, :not_found}
  def move_task(%Card{} = card, id, to_position) when is_integer(id) and is_integer(to_position) do
    result =
      Repo.transaction(fn ->
        lock_card!(card)

        case get_task(card, id) do
          {:ok, task} ->
            new_position = to_position |> min(task_count(card) - 1) |> max(0)
            shift_tasks_between(card, task.position, new_position)
            task |> Ecto.Changeset.change(position: new_position) |> Repo.update!()

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)

    notify_task_write(result, card)
  end

  # move_task/3's gap shuffle: moving down pulls the rows in (old, new] up one slot; moving up
  # pushes the rows in [new, old) down one slot. A same-position move touches nothing.
  defp shift_tasks_between(%Card{id: card_id}, old, new) when old < new do
    Repo.update_all(
      from(st in SubTask, where: st.card_id == ^card_id and st.position > ^old and st.position <= ^new),
      inc: [position: -1]
    )
  end

  defp shift_tasks_between(%Card{id: card_id}, old, new) when new < old do
    Repo.update_all(
      from(st in SubTask, where: st.card_id == ^card_id and st.position >= ^new and st.position < ^old),
      inc: [position: 1]
    )
  end

  defp shift_tasks_between(%Card{}, same, same), do: {0, nil}

  @doc """
  Replaces `card`'s blocker set with the cards named by `refs` (board-scoped), mirroring
  `set_sub_tasks/2`: it is a FULL replace, and `[]` clears the set.

  All-or-nothing on unknown refs: **any** ref that does not resolve to a card on `board` rejects
  the whole call, because a half-applied agent batch is worse than a rejected one. Duplicate refs
  collapse. Self-reference and cycles are rejected before the write, naming the ref path the edge
  would close (e.g. `["RE93", "RE94", "RE93"]`); a self-reference reads as `["RE93", "RE93"]`.

  On a real change it logs a `:dependencies_changed` activity with
  `meta: %{"added" => [ref], "removed" => [ref]}` and broadcasts `{:card_upserted, card}`;
  a no-op re-set writes, logs and broadcasts nothing.
  """
  @spec set_dependencies(Board.t(), Card.t(), [String.t()], :agent | {:user, integer()}) ::
          {:ok, Card.t()}
          | {:error, {:unknown_refs, [String.t()]}}
          | {:error, {:dependency_cycle, [String.t()]}}
  def set_dependencies(%Board{} = board, %Card{} = card, refs, actor \\ :agent) when is_list(refs) do
    wanted_refs = Enum.uniq(refs)
    resolved = card_ids_by_ref(board, wanted_refs)

    case unresolved(wanted_refs, resolved) do
      [] -> apply_dependencies(board, card, wanted_refs, resolved, actor)
      unknown -> {:error, {:unknown_refs, unknown}}
    end
  end

  @doc """
  The `refs` that name no card on `board`, in the order given — the same all-or-nothing rule
  `set_dependencies/4` refuses on, exposed so a caller can refuse BEFORE it writes anything.

  `POST /api/cards` needs exactly that: it commits the card and only then applies its blockers,
  and the web layer cannot open a transaction around the pair, so a create carrying a bad ref
  would otherwise answer 422 to a caller whose card is already on the board. A brand new card
  has no dependents, so an unknown ref is the only refusal that create can hit.
  """
  @spec unknown_refs(Board.t(), [String.t()]) :: [String.t()]
  def unknown_refs(%Board{} = board, refs) when is_list(refs) do
    wanted_refs = Enum.uniq(refs)
    unresolved(wanted_refs, card_ids_by_ref(board, wanted_refs))
  end

  defp unresolved(wanted_refs, resolved), do: Enum.reject(wanted_refs, &Map.has_key?(resolved, &1))

  @doc """
  Board-wide `%{card_id => [unsatisfied blocker card_id]}` in ONE query — the single definition
  of "is this card blocked", read by the scheduler, the board, the drawer and `./hamaca why`. Cards
  with no unmet blocker are absent from the map.

  **Satisfied** is `Hamaca.Boards.top_level_done_stage_ids/1`: the blocker's *status is
  irrelevant*, only its column, and that function is already the ONE definition of that set —
  this is its third caller, not a fourth definition. Consequence, knowingly accepted: a blocker
  in a *substage* of a complete stage is NOT satisfied, because that function returns top-level
  ids only. An archived blocker never blocks (belt-and-braces with `archive_card/2`, which
  deletes the rows pointing at it).

  Deliberately a query rather than a fold over an in-memory card list: the callers' card lists
  are variously filtered (`exclude_stage_ids`, the Done column's page window), and a fold would
  have to carry a fragile "you must have passed me every non-complete card" contract.
  """
  @spec unmet_dependencies(Board.t(), [Stage.t()]) :: %{integer() => [integer()]}
  def unmet_dependencies(%Board{} = board, stages) when is_list(stages) do
    board.id
    |> unmet_dependencies_query(Boards.top_level_done_stage_ids(stages))
    |> select([d, b], {d.card_id, d.depends_on_card_id})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The ONE unmet-blocker predicate (RE93): dependency edges whose blocker is a live card of
  # the board outside every top-level Done stage. Read by `unmet_dependencies/2` and
  # `list_scheduler_cards/2`, so "blocked" cannot mean two things.
  defp unmet_dependencies_query(board_id, done_ids) do
    CardDependency
    |> join(:inner, [d], b in Card, on: b.id == d.depends_on_card_id)
    |> where([d, b], b.board_id == ^board_id and is_nil(b.archived_at) and b.stage_id not in ^done_ids)
  end

  @doc """
  The board's non-archived cards projected to `Hamaca.Runs.Scheduler.Snapshot.card/0` in ONE
  query (RE402) — `%{id, ref, stage_id, status, active_owner, position, blocked_by}`, ordered
  like `list_cards/1` (`stage_id, position, id`; the planner's tie-breaks rely on it).

  `ref` joins the board's key in the same query; `active_owner` is `active_owner_type/1` over
  the card's aggregated owner actor types; `blocked_by` is the card's unmet blocker ids, sorted
  ascending, from the same predicate as `unmet_dependencies/2`, with `done_stage_ids` the
  board's `Hamaca.Boards.top_level_done_stage_ids/1`.
  """
  @spec list_scheduler_cards(integer(), [integer()]) :: [Hamaca.Runs.Scheduler.Snapshot.card()]
  def list_scheduler_cards(board_id, done_stage_ids) when is_list(done_stage_ids) do
    owners =
      from o in CardOwner,
        join: oc in Card,
        on: oc.id == o.card_id,
        where: oc.board_id == ^board_id,
        group_by: o.card_id,
        select: %{card_id: o.card_id, actor_types: fragment("array_agg(DISTINCT ?)", o.actor_type)}

    blockers =
      from [d, _b] in unmet_dependencies_query(board_id, done_stage_ids),
        group_by: d.card_id,
        select: %{
          card_id: d.card_id,
          ids: fragment("array_agg(DISTINCT ? ORDER BY ?)", d.depends_on_card_id, d.depends_on_card_id)
        }

    from(c in Card,
      join: bd in Board,
      on: bd.id == c.board_id,
      left_join: o in subquery(owners),
      on: o.card_id == c.id,
      left_join: bl in subquery(blockers),
      on: bl.card_id == c.id,
      where: c.board_id == ^board_id and is_nil(c.archived_at),
      order_by: [asc: c.stage_id, asc: c.position, asc: c.id],
      select: %{
        id: c.id,
        key: bd.key,
        ref_number: c.ref_number,
        stage_id: c.stage_id,
        status: c.status,
        position: c.position,
        actor_types: o.actor_types,
        blocked_by: bl.ids
      }
    )
    |> Repo.all()
    |> Enum.map(&scheduler_card/1)
  end

  defp scheduler_card(row) do
    %{
      id: row.id,
      ref: format_ref(row.key, row.ref_number),
      stage_id: row.stage_id,
      status: row.status,
      active_owner: active_owner_type(%{owners: Enum.map(row.actor_types || [], &%{actor_type: load_actor_type(&1)})}),
      position: row.position,
      blocked_by: row.blocked_by || []
    }
  end

  # `array_agg` returns the enum's raw strings; load them through the schema's own field type
  # rather than re-typing the actor set here.
  defp load_actor_type(raw) do
    {:ok, actor_type} = Ecto.Type.load(CardOwner.__schema__(:type, :actor_type), raw)
    actor_type
  end

  @doc """
  The drawer's **Blocked by** list for `card`, ordered by ref number. Includes SATISFIED
  blockers (shown ticked, so the whole chain is visible) — `unmet_dependencies/2` is what gates
  dispatch, this is what a human reads.
  """
  @spec list_dependencies(Board.t(), Card.t()) :: [%{ref: String.t(), title: String.t(), satisfied?: boolean()}]
  def list_dependencies(%Board{} = board, %Card{} = card) do
    done_ids = Boards.top_level_done_stage_ids(Boards.list_stages(board))

    CardDependency
    |> join(:inner, [d], b in Card, on: b.id == d.depends_on_card_id)
    |> where([d, _b], d.card_id == ^card.id)
    |> order_by([_d, b], asc: b.ref_number)
    |> select([_d, b], {b.ref_number, b.title, b.stage_id, b.archived_at})
    |> Repo.all()
    |> Enum.map(fn {number, title, stage_id, archived_at} ->
      %{
        ref: format_ref(board.key, number),
        title: title,
        satisfied?: not is_nil(archived_at) or stage_id in done_ids
      }
    end)
  end

  @doc "The drawer's read-only **Blocks** list for `card` — the cards waiting on it, ref-ordered."
  @spec list_dependents(Board.t(), Card.t()) :: [%{ref: String.t(), title: String.t()}]
  def list_dependents(%Board{} = board, %Card{} = card) do
    CardDependency
    |> join(:inner, [d], dep in Card, on: dep.id == d.card_id)
    |> where([d, dep], d.depends_on_card_id == ^card.id and is_nil(dep.archived_at))
    |> order_by([_d, dep], asc: dep.ref_number)
    |> select([_d, dep], {dep.ref_number, dep.title})
    |> Repo.all()
    |> Enum.map(fn {number, title} -> %{ref: format_ref(board.key, number), title: title} end)
  end

  @doc """
  The human sentence for a `set_dependencies/4` refusal — the ONE rendering, read by both the
  API's `FallbackController` (as the 422 body) and the card drawer (as inline text under the
  add-blocker input), so the two surfaces cannot word the same refusal differently.
  """
  @spec dependency_error_message({:unknown_refs, [String.t()]} | {:dependency_cycle, [String.t()]}) :: String.t()
  def dependency_error_message({:unknown_refs, refs}), do: "this board has no card with ref: #{Enum.join(refs, ", ")}"

  def dependency_error_message({:dependency_cycle, path}),
    do: "that would create a dependency cycle: #{Enum.join(path, " → ")}"

  defp apply_dependencies(board, card, wanted_refs, resolved, actor) do
    wanted_ids = wanted_refs |> Enum.map(&Map.fetch!(resolved, &1)) |> Enum.uniq()
    existing_ids = existing_dependency_ids(card)

    with :ok <- check_dependency_cycles(board, card, wanted_ids) do
      added = wanted_ids -- existing_ids
      removed = existing_ids -- wanted_ids

      if added == [] and removed == [] do
        {:ok, reload_with_owners(card)}
      else
        write_dependencies(card, added, removed)

        {:ok, _entry} =
          Activity.log(card, %{
            type: :dependencies_changed,
            actor: actor,
            meta: %{"added" => refs_for_ids(board, added), "removed" => refs_for_ids(board, removed)}
          })

        broadcast_upserted({:ok, reload_with_owners(card)})
      end
    end
  end

  defp existing_dependency_ids(%Card{} = card) do
    CardDependency
    |> where([d], d.card_id == ^card.id)
    |> select([d], d.depends_on_card_id)
    |> Repo.all()
  end

  defp write_dependencies(%Card{} = card, added, removed) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    {:ok, _} =
      Repo.transaction(fn ->
        if removed != [] do
          Repo.delete_all(from d in CardDependency, where: d.card_id == ^card.id and d.depends_on_card_id in ^removed)
        end

        if added != [] do
          Repo.insert_all(
            CardDependency,
            Enum.map(added, &%{card_id: card.id, depends_on_card_id: &1, inserted_at: now})
          )
        end
      end)

    :ok
  end

  # Adding "card depends_on blocker" closes a cycle exactly when `blocker` already depends on
  # `card`, transitively. So walk the board's existing DEPENDS-ON edges from each proposed
  # blocker and see whether the walk reaches `card`. A board's edge count is small, so the edge
  # list is loaded once and the walk runs in Elixir — testable, and no recursive CTE. A
  # self-reference is the degenerate case: the walk starts on the target and returns immediately.
  defp check_dependency_cycles(board, %Card{} = card, wanted_ids) do
    edges = dependency_edges(board)

    Enum.reduce_while(wanted_ids, :ok, fn blocker_id, :ok ->
      case dependency_path(edges, blocker_id, card.id) do
        nil -> {:cont, :ok}
        path -> {:halt, {:error, {:dependency_cycle, refs_for_ids(board, [card.id | path])}}}
      end
    end)
  end

  # %{dependent_card_id => [blocker_card_id]} — every dependency edge on `board`.
  defp dependency_edges(%Board{id: board_id}) do
    CardDependency
    |> join(:inner, [d], c in Card, on: c.id == d.card_id)
    |> where([_d, c], c.board_id == ^board_id)
    |> select([d, _c], {d.card_id, d.depends_on_card_id})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # Breadth-first from `start` along depends-on edges: the id path to `target`, or nil.
  defp dependency_path(edges, start, target), do: dependency_bfs(edges, [{start, [start]}], MapSet.new([start]), target)

  defp dependency_bfs(_edges, [], _seen, _target), do: nil

  defp dependency_bfs(edges, [{id, path} | rest], seen, target) do
    if id == target do
      Enum.reverse(path)
    else
      next = edges |> Map.get(id, []) |> Enum.reject(&MapSet.member?(seen, &1))
      dependency_bfs(edges, rest ++ Enum.map(next, &{&1, [&1 | path]}), Enum.into(next, seen), target)
    end
  end

  defp refs_for_ids(_board, []), do: []

  defp refs_for_ids(%Board{} = board, ids) do
    numbers =
      Card
      |> where([c], c.id in ^ids)
      |> select([c], {c.id, c.ref_number})
      |> Repo.all()
      |> Map.new()

    for id <- ids, number = Map.get(numbers, id), do: format_ref(board.key, number)
  end

  @doc """
  Reloads `card` (owners + sub_tasks preloaded) and broadcasts `{:card_upserted,
  card}`. For a caller that already wrote a card-owned row (e.g. a sub_task's
  `done` flag) inside its own transaction and must defer the broadcast until
  after that transaction commits — Hamaca.Runs.RunServer's foreach check-off
  is the motivating case (W13): the row write has to land before the run's
  `Engine.decide` runs, but a PubSub push must never leave the process ahead
  of the commit it describes.
  """
  def notify_upserted(%Card{} = card) do
    {:ok, _card} = broadcast_upserted({:ok, reload_with_owners(card)})
    :ok
  end

  @doc """
  Sets the card's `ai_result` blob (a string-keyed map) via `update_card/2` (which
  broadcasts). Plan/Code write the summary + changes + screens.

  The blob is validated against the one documented shape first — see
  `validate_ai_result/1`.
  """
  def update_ai_result(%Card{} = card, ai_result) when is_map(ai_result) do
    with :ok <- validate_ai_result(ai_result) do
      update_card(card, %{ai_result: ai_result})
    end
  end

  # The `ai_result` blob's vocabulary, spelled once (hamaca.md § "The AI result blob" quotes
  # these, and the drawer reads exactly these). RE322/TH153: an agent that invented its own
  # spelling — the screenshot under `screens[].image`, the deployed page under `url` — uploaded
  # every attachment fine and then rendered twelve broken images, and nobody found out for days.
  @ai_result_keys ~w(summary changes screens)
  @ai_result_screen_keys ~w(url caption)

  @doc "The keys an `ai_result` blob may carry."
  def ai_result_keys, do: @ai_result_keys

  @doc "The keys one entry of `ai_result[\"screens\"]` may carry."
  def ai_result_screen_keys, do: @ai_result_screen_keys

  @doc """
  Whether a blob matches the documented `ai_result` shape:

      %{"summary" => "…", "changes" => ["…"], "screens" => [%{"url" => "…", "caption" => "…"}]}

  Every key is optional; anything not in `ai_result_keys/0` (or, inside a screen, not in
  `ai_result_screen_keys/0`) is refused. `{:error, {:invalid_ai_result, message}}` carries a
  sentence that names the offending key and the ones that exist, because the reader is the
  agent that just wrote the file.
  """
  def validate_ai_result(ai_result) when is_map(ai_result) do
    with :ok <- validate_ai_result_keys(ai_result),
         :ok <- validate_ai_summary(Map.get(ai_result, "summary")),
         :ok <- validate_ai_changes(Map.get(ai_result, "changes")) do
      validate_ai_screens(Map.get(ai_result, "screens"))
    end
  end

  defp validate_ai_result_keys(ai_result) do
    case Map.keys(ai_result) -- @ai_result_keys do
      [] ->
        :ok

      unknown ->
        invalid_ai_result(
          "unknown #{key_word(unknown)} #{quoted(unknown)} — the blob takes only #{quoted(@ai_result_keys)}"
        )
    end
  end

  defp validate_ai_summary(nil), do: :ok
  defp validate_ai_summary(summary) when is_binary(summary), do: :ok
  defp validate_ai_summary(_summary), do: invalid_ai_result(~s("summary" must be a string — a markdown bullet list))

  defp validate_ai_changes(nil), do: :ok

  defp validate_ai_changes(changes) when is_list(changes) do
    case Enum.find_index(changes, &(not is_binary(&1))) do
      nil -> :ok
      index -> invalid_ai_result(~s(changes[#{index}] must be a string — "changes" is a list of short verb phrases))
    end
  end

  defp validate_ai_changes(_changes), do: invalid_ai_result(~s("changes" must be a list of strings))

  defp validate_ai_screens(nil), do: :ok

  defp validate_ai_screens(screens) when is_list(screens) do
    screens
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {screen, index}, :ok ->
      case validate_ai_screen(screen, index) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp validate_ai_screens(_screens),
    do: invalid_ai_result(~s("screens" must be a list of objects, each #{quoted(@ai_result_screen_keys)}))

  defp validate_ai_screen(screen, index) when is_map(screen) do
    with :ok <- validate_ai_screen_keys(screen, index),
         :ok <- validate_ai_screen_url(Map.get(screen, "url"), index) do
      validate_ai_screen_caption(Map.get(screen, "caption"), index)
    end
  end

  defp validate_ai_screen(_screen, index),
    do: invalid_ai_result(~s(screens[#{index}] must be an object with #{quoted(@ai_result_screen_keys)}))

  defp validate_ai_screen_keys(screen, index) do
    case Map.keys(screen) -- @ai_result_screen_keys do
      [] ->
        :ok

      unknown ->
        invalid_ai_result(
          "screens[#{index}]: unknown #{key_word(unknown)} #{quoted(unknown)} — a screen takes only #{quoted(@ai_result_screen_keys)}"
        )
    end
  end

  # `url` is the image itself, not the page it was taken on: `hamaca attach` uploads the file and
  # prints the `/attachments/<id>` path to put here.
  defp validate_ai_screen_url(url, _index) when is_binary(url) and url != "", do: :ok

  defp validate_ai_screen_url(_url, index),
    do:
      invalid_ai_result(
        ~s(screens[#{index}]: "url" is required and must be the image itself — upload it with `hamaca attach` and use the /attachments/… path it prints)
      )

  defp validate_ai_screen_caption(nil, _index), do: :ok
  defp validate_ai_screen_caption(caption, _index) when is_binary(caption), do: :ok

  defp validate_ai_screen_caption(_caption, index),
    do: invalid_ai_result(~s(screens[#{index}]: "caption" must be a string))

  defp invalid_ai_result(message), do: {:error, {:invalid_ai_result, message}}

  defp key_word([_one]), do: "key"
  defp key_word(_many), do: "keys"

  defp quoted(keys), do: Enum.map_join(keys, ", ", &~s("#{&1}"))

  # RE370 — one mockup entry's vocabulary, spelled once (hamaca.md and priv/docs/api.md quote it).
  @mockup_keys ~w(url caption)

  @doc "The keys one entry of a card's `mockups` list may carry (RE370)."
  def mockup_keys, do: @mockup_keys

  @doc """
  REPLACES the card's whole `mockups` list (RE370) with `mockups` — string-keyed maps
  `%{"url" => "/attachments/<id>", "caption" => "…"}` (`caption` optional; blank → nil). `[]`
  clears the field to `nil`. Attachments a previous list pointed at stay in storage.

  Every entry is validated before anything is written: only `mockup_keys/0`, a string caption,
  and a url that is an `/attachments/<id>` path (`Schemas.Attachment.id_from_path/1`) of an
  **HTML or image attachment on this card** (`Schemas.Attachment.mockup_types/0`, RE390). The
  first offending entry is refused as
  `{:error, {:invalid_mockups, message}}`, the message naming its index — the caller is an
  agent that just wrote the list. On success returns `{:ok, card}` (owners preloaded) and
  broadcasts `{:card_upserted, card}` so an open drawer updates live.
  """
  def set_mockups(%Card{} = card, mockups) when is_list(mockups) do
    with {:ok, entries} <- validate_mockups(card, mockups) do
      card
      |> Ecto.Changeset.change(mockups: stored_mockups(entries))
      |> Repo.update()
      |> preload_owners_result()
      |> broadcast_upserted()
    end
  end

  @doc """
  APPENDS `mockups` to the card's list (RE499) — the same string-keyed entries as
  `set_mockups/2`, validated by the same rules with the same messages, stored as
  `existing ++ new` in request order.

  Runs in a transaction that locks the card row `FOR UPDATE` and appends to the LOCKED row's
  list, never to the caller's possibly-stale `card.mockups`, so two concurrent writers cannot
  wipe each other's mockups. Also refused as `{:error, {:invalid_mockups, message}}`: `[]`
  (nothing to add), an attachment already in the card's list, and the same attachment twice in
  one request (the viewer addresses mockups by attachment id, so a duplicate is ambiguous).
  On success returns `{:ok, card}` (owners preloaded) and broadcasts `{:card_upserted, card}`.
  """
  def append_mockups(%Card{}, []), do: invalid_mockups("mockups must list at least one mockup to add")

  def append_mockups(%Card{} = card, mockups) when is_list(mockups) do
    fn ->
      locked = lock_card_row!(card)
      existing = locked.mockups || []

      with {:ok, entries} <- validate_mockup_entries(card, mockups),
           :ok <- refuse_listed_mockups(entries, existing),
           :ok <- refuse_repeated_mockups(entries) do
        write_mockups!(locked, existing ++ Enum.map(entries, &stored_mockup/1))
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end
    |> Repo.transaction()
    |> preload_owners_result()
    |> broadcast_upserted()
  end

  @doc """
  UNLISTS the mockup whose url names attachment `attachment_id` (RE499); the attachment row and
  its bytes stay in storage. Like `append_mockups/2` it rewrites the card row's list under a
  `FOR UPDATE` lock, so a stale `card` cannot clobber a concurrent write. An emptied list is
  stored as `nil`. An id that is not in the list (including a non-UUID) → `{:error, :not_found}`.
  On success returns `{:ok, card}` (owners preloaded) and broadcasts `{:card_upserted, card}`.
  """
  def remove_mockup(%Card{} = card, attachment_id) when is_binary(attachment_id) do
    case Ecto.UUID.cast(attachment_id) do
      {:ok, id} ->
        fn -> unlist_mockup!(card, id) end
        |> Repo.transaction()
        |> preload_owners_result()
        |> broadcast_upserted()

      :error ->
        {:error, :not_found}
    end
  end

  # Inside remove_mockup/2's transaction: drop the entry naming attachment `id` from the
  # LOCKED row's list, or roll back with :not_found when no entry names it.
  defp unlist_mockup!(%Card{} = card, id) do
    locked = lock_card_row!(card)

    case Enum.split_with(locked.mockups || [], &(stored_mockup_id(&1) == {:ok, id})) do
      {[], _kept} -> Repo.rollback(:not_found)
      {_removed, kept} -> write_mockups!(locked, kept)
    end
  end

  # The one entry validator set_mockups/2 and append_mockups/2 share: parses every entry, then
  # checks each url is a mockup-type attachment on `card`. Returns the parsed entries
  # (`%{index:, id:, url:, caption:}`).
  defp validate_mockup_entries(%Card{} = card, mockups) do
    with {:ok, entries} <- mockup_entries(mockups) do
      mockup_ids = card_mockup_attachment_ids(card, Enum.map(entries, & &1.id))

      case Enum.find(entries, &(&1.id not in mockup_ids)) do
        nil ->
          {:ok, entries}

        %{index: index} ->
          invalid_mockups(
            ~s(mockups[#{index}]: "url" must be an HTML or image attachment on this card — upload it with `hamaca mockups` and use the /attachments/… path it prints)
          )
      end
    end
  end

  defp validate_mockups(%Card{} = card, mockups) do
    with {:ok, entries} <- validate_mockup_entries(card, mockups) do
      {:ok, Enum.map(entries, &stored_mockup/1)}
    end
  end

  defp stored_mockup(entry), do: %{"url" => entry.url, "caption" => entry.caption}

  defp stored_mockups([]), do: nil
  defp stored_mockups(entries), do: entries

  # The attachment id a STORED entry's url names, cast like mockup_attachment_id/2 casts it.
  defp stored_mockup_id(%{"url" => url}) do
    with {:ok, id} <- Attachment.id_from_path(url), do: Ecto.UUID.cast(id)
  end

  defp stored_mockup_id(_entry), do: :error

  defp refuse_listed_mockups(entries, existing) do
    listed = MapSet.new(existing, &stored_mockup_id/1)

    case Enum.find(entries, &MapSet.member?(listed, {:ok, &1.id})) do
      nil -> :ok
      %{index: index, url: url} -> invalid_mockups(~s(mockups[#{index}]: "#{url}" is already one of this card's mockups))
    end
  end

  defp refuse_repeated_mockups(entries) do
    entries
    |> Enum.reduce_while(MapSet.new(), fn %{id: id} = entry, seen ->
      if MapSet.member?(seen, id), do: {:halt, entry}, else: {:cont, MapSet.put(seen, id)}
    end)
    |> case do
      %{index: index, url: url} -> invalid_mockups(~s(mockups[#{index}]: "#{url}" appears twice in this request))
      %MapSet{} -> :ok
    end
  end

  # Inside append_mockups/2's or remove_mockup/2's transaction: write `mockups` onto the locked
  # row; a failed update rolls the transaction back.
  defp write_mockups!(%Card{} = locked, mockups) do
    case locked |> Ecto.Changeset.change(mockups: stored_mockups(mockups)) |> Repo.update() do
      {:ok, card} -> card
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp mockup_entries(mockups) do
    mockups
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {mockup, index}, {:ok, acc} ->
      case mockup_entry(mockup, index) do
        {:ok, entry} -> {:cont, {:ok, [entry | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp mockup_entry(%{} = mockup, index) do
    with :ok <- validate_mockup_keys(mockup, index),
         {:ok, id} <- mockup_attachment_id(Map.get(mockup, "url"), index),
         {:ok, caption} <- mockup_caption(Map.get(mockup, "caption"), index) do
      {:ok, %{index: index, id: id, url: Map.fetch!(mockup, "url"), caption: caption}}
    end
  end

  defp mockup_entry(_mockup, index),
    do: invalid_mockups("mockups[#{index}] must be an object with #{quoted(@mockup_keys)}")

  defp validate_mockup_keys(mockup, index) do
    case Map.keys(mockup) -- @mockup_keys do
      [] ->
        :ok

      unknown ->
        invalid_mockups(
          "mockups[#{index}]: unknown #{key_word(unknown)} #{quoted(unknown)} — a mockup takes only #{quoted(@mockup_keys)}"
        )
    end
  end

  defp mockup_attachment_id(url, index) do
    with {:ok, id} <- Attachment.id_from_path(url),
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      {:ok, uuid}
    else
      _ ->
        invalid_mockups(
          ~s(mockups[#{index}]: "url" must be an /attachments/<id> path — upload the file with `hamaca mockups`)
        )
    end
  end

  defp mockup_caption(nil, _index), do: {:ok, nil}

  defp mockup_caption(caption, _index) when is_binary(caption),
    do: {:ok, if(String.trim(caption) == "", do: nil, else: caption)}

  defp mockup_caption(_caption, index), do: invalid_mockups(~s(mockups[#{index}]: "caption" must be a string))

  # The ids among `ids` that are mockup-type (HTML or image) attachments on `card` — one query
  # for the whole list.
  defp card_mockup_attachment_ids(_card, []), do: []

  defp card_mockup_attachment_ids(%Card{id: card_id}, ids) do
    mockup_types = Attachment.mockup_types()

    Attachment
    |> where([a], a.card_id == ^card_id and a.id in ^ids and a.content_type in ^mockup_types)
    |> select([a], a.id)
    |> Repo.all()
  end

  defp invalid_mockups(message), do: {:error, {:invalid_mockups, message}}

  @doc """
  Pure helper: `%{done: d, total: t}` from a map with a **loaded** `sub_tasks` list
  (a Card struct or a plain map). Used by both the JSON and the drawer.
  """
  def sub_task_progress(%{sub_tasks: sub_tasks}) when is_list(sub_tasks) do
    %{done: Enum.count(sub_tasks, & &1.done), total: length(sub_tasks)}
  end

  @doc """
  The card's checklist completion as a whole percentage, or `nil` when there is no checklist —
  **the one definition of that formula** (RE264). `board_card/1`'s working bar, the drawer's
  SUB-TASKS bar and the story map card's 3px bar all call it, so they can never disagree.

  Takes either a map with a **loaded** `sub_tasks` list (a Card struct or a bare test/story
  map) or a `sub_task_progress/1` result. Anything else is `nil`.
  """
  def sub_task_pct(%{sub_tasks: sub_tasks} = card) when is_list(sub_tasks),
    do: card |> sub_task_progress() |> sub_task_pct()

  def sub_task_pct(%{total: 0}), do: nil
  def sub_task_pct(%{done: done, total: total}), do: round(done * 100 / total)
  def sub_task_pct(_other), do: nil

  @doc """
  RE356 — the collapsed task row's meta, derived from a task `body` and never stored:
  `%{lines: n, code_blocks: m}`, or `nil` for a nil/blank body (a row with nothing to open, so the
  drawer shows no meta and no chevron). `lines` counts the body's lines once its trailing newline
  is trimmed; `code_blocks` counts fence lines (a line whose trimmed start is three backticks) and
  halves them, so an open/close pair is one block and an unclosed fence rounds down. Formatting
  the numbers is the component's job.
  """
  def task_body_meta(body) when is_binary(body) do
    if String.trim(body) == "" do
      nil
    else
      lines = body |> String.trim_trailing() |> String.split(["\r\n", "\n"])
      fences = Enum.count(lines, &(&1 |> String.trim_leading() |> String.starts_with?(@code_fence)))
      %{lines: length(lines), code_blocks: div(fences, 2)}
    end
  end

  def task_body_meta(_body), do: nil

  @doc """
  Whether a card's `ai_result` counts as not given — `nil` or an empty map (RE316). The one
  blank rule for `ai_result`: the `writes` contract check (`blank_contract_fields/2`) and the
  drawer's AI Result section both call it, so "has an AI result" can never mean two things.
  """
  def ai_result_blank?(ai_result), do: ai_result in [nil, %{}]

  @doc """
  The subset of `fields` that are blank on `card`, in the order given — the run-time half of a
  flow node's declared `writes` contract (RE244). The rule is deliberately "non-blank NOW", not
  "changed during the node": a delta check would fail an honest re-entry (a brainstorm returning
  from `needs-input` and concluding the existing spec still stands).

  `fields` come from `Schemas.Card.contract_fields/0`. `:tasks` requires the `sub_tasks` association
  preloaded — an unloaded one raises rather than silently reporting "blank".
  """
  def blank_contract_fields(%Card{} = card, fields) when is_list(fields) do
    Enum.filter(fields, &blank_contract_field?(card, &1))
  end

  # `:tasks` (RE367) is the contract name for the `sub_tasks` association.
  defp blank_contract_field?(%Card{sub_tasks: %Ecto.Association.NotLoaded{}}, :tasks) do
    raise ArgumentError,
          "Hamaca.Cards.blank_contract_fields/2 requires :sub_tasks to be preloaded for the :tasks contract field"
  end

  defp blank_contract_field?(%Card{sub_tasks: sub_tasks}, :tasks), do: sub_tasks == []
  defp blank_contract_field?(%Card{ai_result: ai_result}, :ai_result), do: ai_result_blank?(ai_result)
  defp blank_contract_field?(%Card{mockups: mockups}, :mockups), do: mockups in [nil, []]
  defp blank_contract_field?(%Card{} = card, field), do: card |> Map.fetch!(field) |> blank_text?()

  defp blank_text?(nil), do: true
  defp blank_text?(text) when is_binary(text), do: String.trim(text) == ""

  # The fallback vocabulary is all strings today, but `contract_fields/0` is a growing closed
  # set and this runs inside `RunServer.apply_outcome/5`: a missing clause would crash the run
  # server on an outcome report instead of producing a legible node failure. A present
  # non-string value counts as written; a field needing its own blank rule (as `:ai_result` and
  # `:tasks` do) gets its own `blank_contract_field?/2` clause above.
  defp blank_text?(_present), do: false

  @doc """
  Sets the card's baton status (`:ready | :working | :needs_input |
  :in_review`) from `attrs`, attributed to `actor` (`:agent |
  {:user, user_id}`, defaults to `:agent`), returning `{:ok, card}`
  (owners preloaded) or `{:error, changeset}`. Status only ever changes
  through this explicit call — never as a side effect of moving a card.
  Logs a `:status_changed` activity entry (MMF 07) only when the status
  value actually changes (a same-status re-set logs nothing). Entering
  `:needs_input` stamps `blocked_since` and leaving it clears it (MMF 14,
  managed in `Schemas.Card.status_changeset/2`).
  """
  def set_status(%Card{} = card, attrs, actor \\ :agent) do
    from_status = card.status

    card
    |> Card.status_changeset(attrs)
    |> Repo.update()
    |> preload_owners_result()
    |> log_status_changed(from_status, actor)
    |> broadcast_upserted()
    |> maybe_notify(from_status, actor)
  end

  @doc """
  Like `set_status/3`, but first coerces an externally-supplied status to one valid for
  the card's **current** stage type (RLY-75): the requested status is kept if
  `Stage.valid_status?/2`, otherwise replaced via `Stage.arrival_status/2` — the same arrival
  rule `move_card/4` and `create_card/3` apply. A status value that isn't a real status enum is
  passed through unchanged so the delegated `set_status/3` returns its changeset error
  (400 at the API). Used by the untrusted `PATCH /api/cards/:ref` status path so a card can
  never persist a status its stage forbids. Same return contract as `set_status/3`.
  """
  def set_status_snapped(%Card{} = card, attrs, actor \\ :agent) do
    type = Repo.get!(Stage, card.stage_id).type
    set_status(card, snap_requested_status(attrs, type), actor)
  end

  # Keep the requested status if valid for `type`, else the type's default. A non-enum
  # value is returned untouched (as the original attrs) so set_status/3's changeset rejects it.
  defp snap_requested_status(attrs, type) do
    case normalize_status(attrs["status"] || attrs[:status]) do
      {:ok, status} ->
        %{"status" => Stage.arrival_status(status, type)}

      :error ->
        attrs
    end
  end

  defp normalize_status(status) when is_atom(status) and not is_nil(status) do
    if status in Ecto.Enum.values(Card, :status), do: {:ok, status}, else: :error
  end

  defp normalize_status(status) when is_binary(status) do
    case Enum.find(Ecto.Enum.values(Card, :status), &(Atom.to_string(&1) == status)) do
      nil -> :error
      atom -> {:ok, atom}
    end
  end

  defp normalize_status(_status), do: :error

  @doc """
  Replaces the card's whole owner list with `actors`
  (`:agent | {:user, user_id}`) atomically, attributed to `actor`
  (`:agent | {:user, user_id}`, defaults to `:agent`), returning
  `{:ok, card}` with owners preloaded, `{:error, :mixed_owners}` when the list names
  both the agent and a person (rule 2, RE491: the list states the complete set, so there is
  no signal which should win), `{:error, :owner_not_member}` when any
  `{:user, id}` is not a resolved member of the card's board (RE344), or
  `{:error, changeset}` (nothing changes on error). Logs an `:owners_changed` activity entry (MMF 07)
  with the new owner labels.
  """
  def set_owners(%Card{} = card, actors, actor \\ :agent) when is_list(actors) do
    if mixed_owners?(actors), do: {:error, :mixed_owners}, else: replace_owners(card, actors, actor)
  end

  defp replace_owners(card, actors, actor) do
    result =
      Repo.transaction(fn ->
        Repo.delete_all(from o in CardOwner, where: o.card_id == ^card.id)
        Enum.each(actors, &insert_owner_or_rollback(card, &1))
        log_owners_changed(card, actor, %{"action" => "set", "owners" => Enum.map(actors, &owner_label/1)})
        reload_with_owners(card)
      end)

    broadcast_upserted(result)
  end

  @doc """
  Assigns Hamaca AI as the card's sole owner (RLY-47 hand-off), attributed to
  `actor`. A thin wrapper over `set_owners/3`; clears any human owners
  (exclusivity, rule 2). Status is untouched. Returns `{:ok, card}` or
  `{:error, changeset}`.
  """
  def assign_ai(%Card{} = card, actor \\ :agent), do: set_owners(card, [:agent], actor)

  @doc """
  Flips ownership to the human `{:user, id}` (RLY-47 "Take over"), attributed to
  that user. A thin wrapper over `set_owners/3`; drops the AI (exclusivity, rule
  2). Status is untouched — provenance changes, the baton's substate does not.
  Returns `{:ok, card}`, `{:error, :owner_not_member}` for a non-member, or
  `{:error, changeset}`.
  """
  def take_over(%Card{} = card, {:user, _id} = actor), do: set_owners(card, [actor], actor)

  @doc """
  Pre-flight for an owner list (RE344): `:ok` when every actor may own `card`,
  `{:error, :mixed_owners}` when the list names both the agent and a person (RE491 — checked
  first, with no query), else `{:error, :owner_not_member}`. These are the same
  `mixed_owners?/1` and `owner_allowed?/2` rules `set_owners/3` enforces on write. The write stays the authority; this lets a caller that applies several
  writes (the API's PATCH) refuse the whole request before touching anything.
  """
  @spec check_owners(Card.t(), [:agent | {:user, integer()}]) :: :ok | {:error, :mixed_owners | :owner_not_member}
  def check_owners(%Card{board_id: board_id}, actors) when is_list(actors) do
    cond do
      mixed_owners?(actors) -> {:error, :mixed_owners}
      Enum.all?(actors, &owner_allowed?(board_id, &1)) -> :ok
      true -> {:error, :owner_not_member}
    end
  end

  @doc """
  The API's sentence for an `:owner_not_member` refusal. It is fixed, so it never names the
  refused user or reveals whether the id exists.
  """
  @spec owner_error_message() :: String.t()
  def owner_error_message, do: "owners must be members of this board"

  @doc """
  The API's sentence for a `:mixed_owners` refusal (RE491): an owner list names the agent or
  people, never both.
  """
  @spec mixed_owners_error_message() :: String.t()
  def mixed_owners_error_message, do: "owners can be the agent or people, not both"

  @doc """
  Adds one owner actor to the card, attributed to `actor`
  (`:agent | {:user, user_id}`, defaults to `:agent`), returning
  `{:ok, card}` with owners preloaded. Enforces the RLY-47 AI-exclusivity
  invariant: Hamaca AI and humans never co-own a card. Assigning `:agent`
  clears every human owner (rule 2); adding a `{:user, id}` owner to an
  AI-owned card removes the agent first (take-over). Adding an actor that is
  already an owner is an ok no-op that logs nothing; otherwise logs an
  `:owners_changed` activity entry. A `{:user, id}` that is not a resolved
  member of the card's board is refused with `{:error, :owner_not_member}` and
  nothing changes (RE344).
  """
  def add_owner(card, owner_actor, actor \\ :agent)

  def add_owner(%Card{} = card, :agent, actor) do
    already_owner? = Repo.exists?(owner_query(card, :agent))

    result =
      Repo.transaction(fn ->
        Repo.delete_all(from o in CardOwner, where: o.card_id == ^card.id and o.actor_type == ^:user)
        {:ok, _owner} = insert_owner(card, :agent)

        if not already_owner? do
          log_owners_changed(card, actor, %{"action" => "added", "owner" => owner_label(:agent)})
        end

        reload_with_owners(card)
      end)

    broadcast_upserted(result)
  end

  def add_owner(%Card{} = card, {:user, _user_id} = owner_actor, actor) do
    already_owner? = Repo.exists?(owner_query(card, owner_actor))

    result =
      Repo.transaction(fn ->
        Repo.delete_all(from o in CardOwner, where: o.card_id == ^card.id and o.actor_type == ^:agent)
        insert_owner_or_rollback(card, owner_actor)

        if not already_owner? do
          log_owners_changed(card, actor, %{"action" => "added", "owner" => owner_label(owner_actor)})
        end

        reload_with_owners(card)
      end)

    broadcast_upserted(result)
  end

  @doc """
  Removes one owner actor from the card, attributed to `actor`
  (`:agent | {:user, user_id}`, defaults to `:agent`), returning
  `{:ok, card}` with owners preloaded. Removing an actor that is not an
  owner is an ok no-op that logs nothing; otherwise logs an
  `:owners_changed` activity entry (MMF 07) with the owner label.
  """
  def remove_owner(%Card{} = card, owner_actor, actor \\ :agent) do
    {deleted, _} = Repo.delete_all(owner_query(card, owner_actor))

    if deleted > 0 do
      log_owners_changed(card, actor, %{"action" => "removed", "owner" => owner_label(owner_actor)})
    end

    broadcast_upserted({:ok, reload_with_owners(card)})
  end

  @doc """
  Derives who holds the baton from the (preloaded) owner list: `:ai` when
  the agent is among the owners, `:human` when only humans own it, `nil`
  when unowned. Never stored — always derived. Accepts any map with a
  loaded `owners` list so components can use it on plain maps too.
  """
  def active_owner_type(%{owners: owners}) when is_list(owners) do
    cond do
      Enum.any?(owners, &(&1.actor_type == :agent)) -> :ai
      owners != [] -> :human
      true -> nil
    end
  end

  @stale_after to_timeout(second: 90)

  @doc """
  The card's derived agent health (RLY-112; escalation RLY-148) — `:none | :stopped | :stale | :live`.

  Pure: takes a plain map (`:newest` — the card's newest `Schemas.Activity` or `nil`;
  `:heartbeat_at`; `:ai_active?`; `:ai_stage?` — whether a flow works in the card's stage (`Hamaca.Flows.ai_stage_ids/1`);
  `:now`), touches no DB, and builds no structs, so every branch unit-tests directly.
  Health is derived at render and **never stored**.

  Branch order (the artboard's §03 decision table):

    1. the stage is not AI-enabled → `:none` — "only show the log status in the ai
       enabled columns". Checked before everything, so even a failure goes dark when
       the card leaves an AI column.
    2. the newest entry is a `:failure` → `:stopped` (rose strip + rose card border, `!` disc, Retry)
    3. no active AI owner → `:none`
    4. quiet longer than `STALE_AFTER` → `:stale` (amber strip + amber-tinted card
       border/shadow — RLY-148, superseding the 2026-07-16 rejection's gray-stale),
       age measured from the *later* of the newest entry and the heartbeat
    5. otherwise → `:live` (violet, pulsing)

  No timestamp at all reads `:live`, not `:stale` — unreachable in practice, and choosing
  `:live` means we never cry wolf on zero evidence.

  `STALE_AFTER` is 90 seconds — 3× the runner's 30s heartbeat (RLY-148 Q4, replacing
  RLY-112's 10 minutes) — and is a module attribute, not config.
  """
  def health(%{newest: newest, heartbeat_at: heartbeat_at, ai_active?: ai_active?, ai_stage?: ai_stage?, now: now}) do
    cond do
      not ai_stage? -> :none
      newest && Activity.kind(newest) == :failure -> :stopped
      not ai_active? -> :none
      stale?(newest, heartbeat_at, now) -> :stale
      true -> :live
    end
  end

  defp stale?(newest, heartbeat_at, now) do
    case last_seen_at(newest, heartbeat_at) do
      nil -> false
      at -> DateTime.diff(now, at, :millisecond) > @stale_after
    end
  end

  defp last_seen_at(nil, heartbeat_at), do: heartbeat_at
  defp last_seen_at(%{inserted_at: at}, nil), do: at

  defp last_seen_at(%{inserted_at: at}, heartbeat_at) do
    if DateTime.after?(at, heartbeat_at), do: at, else: heartbeat_at
  end

  @doc """
  `board`'s card with `card_id`, owners and sub_tasks preloaded, or `nil` — the
  board-scoped by-id read `BoardLive` needs to refresh one card's strip when a
  `{:card_log_appended, ...}` batch lands (RLY-112).
  """
  def get_card(%Board{id: board_id}, card_id) when is_integer(card_id) do
    case Repo.get_by(Card, id: card_id, board_id: board_id) do
      nil -> nil
      card -> Repo.preload(card, card_preloads())
    end
  end

  @doc """
  Derived Done: a `:ready` card parked at the board's **terminal** stage (the last top-level
  stage in `stages`, `Hamaca.Boards.terminal_stage/1`). A `:ready` card in a *mid-board* Done
  sub-lane is NOT done — it is merely parked. Pure; takes the board's in-memory stage list.
  """
  def done?(%{status: :ready, stage_id: stage_id}, stages) do
    case Boards.terminal_stage(stages) do
      %Stage{id: ^stage_id} -> true
      _ -> false
    end
  end

  def done?(_card, _stages), do: false

  @doc """
  Derived "ready awaiting a human": a `:ready` card whose **puller** (the stage that works it
  next) exists and is not an AI-enabled work/planning stage. A card parked in an AI work stage
  is ambient (its own agent pulls it); parked before a human stage it is on a human; parked at
  the terminal stage the puller is `nil`, so it is Done, not awaiting-human.

  `ai_stage_ids` is the board's `Hamaca.Flows.ai_stage_ids/1` (RE409: a stage is AI-enabled iff
  a flow works in it) — load it once per board, not per card. Pure.
  """
  @spec ready_awaiting_human?(map(), [Stage.t()], MapSet.t(integer())) :: boolean()
  def ready_awaiting_human?(%{status: :ready} = card, stages, ai_stage_ids) do
    case worker_stage(card, stages) do
      %Stage{} = stage -> not (stage.type in Stage.work_types() and MapSet.member?(ai_stage_ids, stage.id))
      nil -> false
    end
  end

  def ready_awaiting_human?(_card, _stages, _ai_stage_ids), do: false

  @doc """
  Whether the card is parked on a human's answer — strictly `status == :needs_input`.

  The ONE definition of that fact (AGENTS.md: a magic value is defined exactly once):
  `HamacaWeb.StoryMapFilter`'s Needs-input toggle and
  `HamacaWeb.StoryMapComponents.card_face/4`'s `NEEDS YOU` badge both call it, so the filter
  and the badge cannot disagree about which cards it means. Deliberately narrower than
  `needs_you?/3`, which also counts `:in_review`, `:failed` and ready-awaiting-human. Pure.
  """
  def needs_input?(%{status: status}), do: status == :needs_input

  @doc """
  The two-bucket "needs-you" fact: `Schemas.Card.needs_you_statuses/0` always count, plus
  ready-awaiting-human. NOTE this is deliberately broader than the board's amber accent (which
  is `Schemas.Card.awaiting_human_statuses/0` only) — a ready-awaiting-human card counts in
  rollups but is NOT painted amber (RLY-48 §2.3). `:failed` counts because a dead run always
  ends up in front of a human (RLY-179) — but it is NOT in `@feed_statuses`, because the
  needs-you feed renders a *question*, and a failed card has none. Pure.
  """
  @spec needs_you?(map(), [Stage.t()], MapSet.t(integer())) :: boolean()
  def needs_you?(%{status: status} = card, stages, ai_stage_ids) do
    status in Card.needs_you_statuses() or ready_awaiting_human?(card, stages, ai_stage_ids)
  end

  # The stage that pulls a parked card next: its own stage when that is a work/planning stage
  # (its worker starts it in place), else the next main stage (nil at the terminal stage).
  defp worker_stage(%{stage_id: stage_id}, stages) do
    case Enum.find(stages, &(&1.id == stage_id)) do
      %Stage{type: type} = current when Stage.is_work_type(type) -> current
      %Stage{} = current -> next_main_stage(stages, current)
      nil -> nil
    end
  end

  # The next top-level stage after `current`'s governing main stage (its own id when main-lane,
  # else its sub-lane parent), by position. nil when `current`'s main stage is the terminal one.
  defp next_main_stage(stages, %Stage{} = current) do
    governing_id = current.parent_id || current.id

    stages
    |> Enum.filter(&is_nil(&1.parent_id))
    |> Enum.sort_by(& &1.position)
    |> Enum.drop_while(&(&1.id != governing_id))
    |> Enum.drop(1)
    |> List.first()
  end

  @doc """
  The board's four-way needs-you rollup:
  `%{needs_input: n, in_review: n, awaiting_human: n, agent_stalled: n}` (total
  needs-you = their sum). `:agent_stalled` (RLY-148) counts active cards whose derived
  agent health is `:stale` or `:stopped` and that no earlier bucket already counted —
  dead agents float up in triage alongside questions and reviews. Health is derived
  exactly as `HamacaWeb.BoardLive` renders it: newest entry vs heartbeat, active AI
  owner, AI-enabled stage. Loads the board's active cards + stages once and folds the
  derivations. Used by the board API payload (§6.1) and the boards-home tiles (§6.3).
  """
  def needs_you_rollup(%Board{} = board) do
    stages = Boards.list_stages(board)
    cards = list_cards(board)
    newest = Activity.newest_per_card(Enum.map(cards, & &1.id))
    ai_stage_ids = Flows.ai_stage_ids(board)
    now = DateTime.utc_now()

    acc = %{needs_input: 0, in_review: 0, awaiting_human: 0, agent_stalled: 0}

    Enum.reduce(cards, acc, fn card, acc ->
      cond do
        card.status == :needs_input -> Map.update!(acc, :needs_input, &(&1 + 1))
        card.status == :in_review -> Map.update!(acc, :in_review, &(&1 + 1))
        ready_awaiting_human?(card, stages, ai_stage_ids) -> Map.update!(acc, :awaiting_human, &(&1 + 1))
        agent_stalled?(card, newest, ai_stage_ids, now) -> Map.update!(acc, :agent_stalled, &(&1 + 1))
        true -> acc
      end
    end)
  end

  defp agent_stalled?(card, newest, ai_stage_ids, now),
    do: card_health(card, newest, ai_stage_ids, now) in [:stale, :stopped]

  # RLY-148: the same health/1 inputs BoardLive.health_by_card/2 assembles. `card` needs owners.
  defp card_health(card, newest, ai_stage_ids, now) do
    health(%{
      newest: Map.get(newest, card.id),
      heartbeat_at: card.agent_heartbeat_at,
      ai_active?: active_owner_type(card) == :ai,
      ai_stage?: MapSet.member?(ai_stage_ids, card.stage_id),
      now: now
    })
  end

  # RE496 — whether `card` (owners preloaded) is one of the things the badge counts: a
  # needs-you status, or an agent stall — `agent_stalled?/4` built for this one card.
  defp counts_toward_badge?(%Card{} = card) do
    card.status in Push.notification_statuses() or
      agent_stalled?(
        card,
        Activity.newest_per_card([card.id]),
        Flows.ai_stage_ids(Repo.get!(Board, card.board_id)),
        DateTime.utc_now()
      )
  end

  @doc """
  The board's non-archived (`archived_at IS NULL`) card count per **top-level** column (RE520),
  keyed by stage id: a card on a substage (a review / done lane) counts toward its parent column.
  Every top-level stage has a key, `0` when empty; substages never do. One grouped count, then
  an in-memory roll-up of children onto their parents.
  """
  @spec column_card_counts(Board.t()) :: %{pos_integer() => non_neg_integer()}
  def column_card_counts(%Board{id: board_id} = board) do
    per_stage =
      from(c in Card,
        where: c.board_id == ^board_id and is_nil(c.archived_at),
        group_by: c.stage_id,
        select: {c.stage_id, count(c.id)}
      )
      |> Repo.all()
      |> Map.new()

    stages = Boards.list_stages(board)
    zeros = for %Stage{parent_id: nil, id: id} <- stages, into: %{}, do: {id, 0}

    Enum.reduce(stages, zeros, fn %Stage{id: id} = stage, counts ->
      Map.update!(counts, stage.parent_id || id, &(&1 + Map.get(per_stage, id, 0)))
    end)
  end

  @doc """
  One summary row per board the user belongs to (RE376), in display order —
  `Boards.list_boards_for_display/1`: starred first, then A–Z (RE395) —
  `%{board, slug, name, key, updated_at, card_count, stage_count, ai_active?,
  needs_you_count, needs_you_two_type, starred?, muted?}`. `starred?` is the user's personal
  star; `muted?` is the user's per-board push mute (RE406).

  The ONE definition of these facts: the web boards home (`HamacaWeb.BoardsLive`) and the
  native board switcher (`GET /api/all/boards`) both render these rows, so their counts
  can never drift. `stage_count` counts top-level stages only; `card_count` counts
  non-archived cards; `ai_active?` is true when an agent-owned card is `:working`.
  `needs_you_count` is the web's three-type sum; `needs_you_two_type` is the count the
  mobile surfaces show (ADR 0005) — both include `agent_stalled` (RLY-148).
  """
  def list_board_summaries(%User{} = user) do
    for %{board: board, starred?: starred?, muted?: muted?} <- Boards.list_boards_for_display(user) do
      rollup = needs_you_rollup(board)
      cards = list_cards(board)
      stages = Boards.list_stages(board)

      %{
        board: board,
        slug: board.slug,
        name: board.name,
        key: board.key,
        updated_at: board.updated_at,
        card_count: length(cards),
        stage_count: Enum.count(stages, &is_nil(&1.parent_id)),
        ai_active?: Enum.any?(cards, &agent_working?/1),
        needs_you_count: rollup.needs_input + rollup.in_review + rollup.awaiting_human + rollup.agent_stalled,
        needs_you_two_type: needs_you_two_type(rollup),
        starred?: starred?,
        muted?: muted?
      }
    end
  end

  # The ONE place the mobile two-type count is written (ADR 0005): questions, reviews and
  # stalled agents. Ready-awaiting-human is left out on purpose.
  defp needs_you_two_type(rollup), do: rollup.needs_input + rollup.in_review + rollup.agent_stalled

  @doc """
  The app-icon badge (RE496): the sum of the switcher's amber pills — `needs_you_two_type`
  (needs_input + in_review + agent_stalled) over every board `user` is a resolved member of,
  is not archived, and **has not muted**. The ONE badge definition: every APNs push carries it
  (`Hamaca.Push` receives it as `badge_fun`), and it always equals the unmuted rows of
  `list_board_summaries/1` summed.

  `board_members` has no unique `(board_id, user_id)` index, so a user can hold several rows on
  one board; rows are de-duplicated by board id so the board counts once. `Boards.set_muted/3`
  writes every row, so the rows agree on `muted?`.
  """
  @spec needs_you_badge_count(User.t()) :: non_neg_integer()
  def needs_you_badge_count(%User{} = user) do
    user
    |> Boards.list_boards_for_display()
    |> Enum.reject(& &1.muted?)
    |> Enum.uniq_by(& &1.board.id)
    |> Enum.map(&(&1.board |> needs_you_rollup() |> needs_you_two_type()))
    |> Enum.sum()
  end

  @doc """
  Sends the silent, badge-only push (`Hamaca.Push.badge_changed/2`) to `target` — a user, a
  list of users, or every member of a board — stamped with `needs_you_badge_count/1`. The one
  wrapper every badge-drop trigger calls; nothing calls `Push.badge_changed/2` directly.
  Fire-and-forget, after commit, always `:ok`.
  """
  @spec badge_changed(User.t() | [User.t()] | Board.t()) :: :ok
  def badge_changed(target), do: Push.badge_changed(target, badge_fun: &needs_you_badge_count/1)

  @doc """
  True when an agent is working `card` (RE519): it is `:working` and the agent holds the baton
  (`active_owner_type/1` is `:ai`). The ONE definition — `list_board_summaries/1`'s `ai_active?`
  and `board_digest/3`'s `working` section both call it. Takes any map with `status` and a loaded
  `owners` list.
  """
  @spec agent_working?(map()) :: boolean()
  def agent_working?(%{status: status} = card), do: status == :working and active_owner_type(card) == :ai

  @doc """
  When a card awaiting a human started waiting (RE519): `blocked_since` (stamped for
  `:needs_input`), else `updated_at` (when an `:in_review` card entered review). The ONE
  definition of a waiting card's age; `needs_you_feed/1` orders by the same coalesce in SQL.
  """
  @spec waiting_since(map()) :: DateTime.t()
  def waiting_since(%{blocked_since: blocked_since, updated_at: updated_at}), do: blocked_since || updated_at

  @shipped_window_days 7

  @doc "How far back `board_digest/3`'s \"shipped this week\" reaches, in days (RE519)."
  @spec shipped_window_days() :: pos_integer()
  def shipped_window_days, do: @shipped_window_days

  @doc """
  The baton-first digest of one board for `user` (RE519) — what the MCP `board_status` tool
  renders:

    * `waiting` — `user`'s `needs_you_feed/1` rows on this board, oldest `waiting_since/1` first;
    * `working` — the board's cards `agent_working?/1`, each with its stage, in board order;
    * `shipped` — the terminal stage's cards done within `shipped_window_days/0` of `now`,
      newest first (`[]` when the board has no stages).
  """
  @spec board_digest(User.t(), Board.t(), DateTime.t()) :: %{
          waiting: [map()],
          working: [%{card: Card.t(), stage: Stage.t()}],
          shipped: [Card.t()]
        }
  def board_digest(%User{} = user, %Board{id: board_id} = board, %DateTime{} = now) do
    stages = Boards.list_stages(board)
    stage_index = stages |> Enum.with_index() |> Map.new(fn {stage, index} -> {stage.id, {index, stage}} end)

    waiting =
      user
      |> needs_you_feed()
      |> Enum.filter(&(&1.card.board_id == board_id))
      |> Enum.sort_by(&waiting_since(&1.card), DateTime)

    working =
      board
      |> list_cards()
      |> Enum.filter(&agent_working?/1)
      |> Enum.sort_by(&{elem(Map.fetch!(stage_index, &1.stage_id), 0), &1.position, &1.id})
      |> Enum.map(&%{card: &1, stage: elem(Map.fetch!(stage_index, &1.stage_id), 1)})

    shipped =
      case Boards.terminal_stage(stages) do
        nil -> []
        terminal -> list_done_cards(terminal, DateTime.add(now, -@shipped_window_days, :day))
      end

    %{waiting: waiting, working: working, shipped: shipped}
  end

  @feed_statuses Card.awaiting_human_statuses()

  @doc """
  The signed-in user's cross-board "needs-you" feed (RLY-80): every non-archived card with
  a status in `Schemas.Card.awaiting_human_statuses/0` on any board they are a member of, most-recently-blocked
  first (`blocked_since` is stamped only for `:needs_input`; `:in_review` falls back to
  `updated_at`, which is when it entered review — the coalesce `waiting_since/1` names). Cards
  come with `:board` and `:stage` preloaded.

  This is **deliberately narrower than `needs_you_rollup/1`**: it excludes the
  ready-awaiting-human flavor, so the mobile count diverges from the board's by design (ADR
  0005). The F4 feed and the inbox (RLY-85) read this one query, so they can never drift. The
  app-icon badge is `needs_you_badge_count/1` instead, which also counts stalled agents and
  leaves out muted boards; this feed still lists muted boards' cards.

  Returns `[%{card: card, question: latest_question_string | nil, questions: structured | nil}]`
  — `question`/`questions` come from the card's newest `:needs_input` activity meta (one extra
  indexed query for the whole feed, the pattern `needs_input_questions/1` uses) and are `nil` for
  `:in_review` rows and for plain string questions (`./hamaca needs-input <ref> "…"`).
  """
  def needs_you_feed(%User{} = user) do
    board_ids = user |> Boards.list_boards() |> Enum.map(& &1.id)

    cards =
      Card
      |> where([c], c.board_id in ^board_ids and is_nil(c.archived_at) and c.status in ^@feed_statuses)
      |> order_by([c], desc: coalesce(c.blocked_since, c.updated_at), desc: c.id)
      |> select([c], struct(c, @list_card_fields))
      |> Repo.all()
      |> Repo.preload([:board, :stage])

    metas = feed_question_metas(cards)

    Enum.map(cards, fn card ->
      meta = Map.get(metas, card.id, %{})
      %{card: card, question: meta["question"], questions: structured_questions(meta)}
    end)
  end

  # The newest :needs_input meta per blocked card, in one indexed query.
  defp feed_question_metas(cards) do
    case for(c <- cards, c.status == :needs_input, do: c.id) do
      [] ->
        %{}

      card_ids ->
        from(a in Schemas.Activity,
          where: a.card_id in ^card_ids and a.type == :needs_input,
          order_by: [asc: a.card_id, desc: a.inserted_at, desc: a.id],
          select: {a.card_id, a.meta}
        )
        |> Repo.all()
        |> Enum.reduce(%{}, fn {card_id, meta}, acc -> Map.put_new(acc, card_id, meta) end)
    end
  end

  defp structured_questions(%{"questions" => questions}) when is_list(questions), do: questions
  defp structured_questions(_meta), do: nil

  @doc """
  A `card_id => latest :needs_input question` map for the board's `:needs_input` cards, for the
  board's collapsed-card question previews (RLY-48 §3). One indexed query; empty when no card is
  blocked. A blocked card with no recorded question (e.g. a manual status flip) is absent.
  """
  def needs_input_questions(%Board{id: board_id}) do
    from(a in Schemas.Activity,
      join: c in Card,
      on: c.id == a.card_id,
      where: c.board_id == ^board_id and c.status == :needs_input and a.type == :needs_input,
      order_by: [asc: a.card_id, desc: a.inserted_at, desc: a.id],
      select: {a.card_id, a.meta}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {card_id, meta}, acc ->
      Map.put_new(acc, card_id, meta["question"])
    end)
  end

  @doc """
  Stamps `agent_heartbeat_at = now` on `board`'s cards named by `refs` (RLY-112),
  returning `{stamped_count, nil}`. Unparseable and unknown refs are ignored — the
  runner beats best-effort and must never be told off for a stale ref.

  One `update_all` per tick regardless of card count, and deliberately **no
  broadcast**: a broadcast per beat per card would bump the board version on every
  tick, the exact storm `{:card_log_appended, ...}` batching exists to avoid. Open
  boards learn about a heartbeat on their own 30s health tick.

  RE496 — when the beat revives a card that was `:stale` just before, the stall resolves and
  the board's members get one silent badge-only push (`badge_changed/1`) per call.
  """
  def touch_heartbeats(%Board{id: board_id} = board, refs) when is_list(refs) do
    ref_numbers =
      for ref <- refs, is_binary(ref), {:ok, ref_number} <- [parse_ref_number(board, ref)], do: ref_number

    case ref_numbers do
      [] ->
        {0, nil}

      ref_numbers ->
        now = DateTime.truncate(DateTime.utc_now(), :second)
        named = from(c in Card, where: c.board_id == ^board_id and c.ref_number in ^ref_numbers)
        revives_stall? = any_stale?(board, named, now)

        result = Repo.update_all(named, set: [agent_heartbeat_at: now])
        if revives_stall?, do: :ok = badge_changed(board)
        result
    end
  end

  # RE496 — does this beat resolve an agent stall? Decided on the rows as they were BEFORE the
  # stamp (after it, every card reads :live). Only a card whose heartbeat is missing or older
  # than the stale window can be :stale, and that prefilter is in the query, so a healthy beat
  # costs one select. `:stopped` is not resolved by a heartbeat, so only `:stale` counts.
  defp any_stale?(board, named, now) do
    cutoff = DateTime.add(now, -@stale_after, :millisecond)

    candidates =
      named
      |> where([c], is_nil(c.agent_heartbeat_at) or c.agent_heartbeat_at < ^cutoff)
      |> preload(:owners)
      |> Repo.all()

    case candidates do
      [] ->
        false

      candidates ->
        newest = candidates |> Enum.map(& &1.id) |> Activity.newest_per_card()
        ai_stage_ids = Flows.ai_stage_ids(board)
        Enum.any?(candidates, &(card_health(&1, newest, ai_stage_ids, now) == :stale))
    end
  end

  @doc """
  Minimal Retry for a dead agent (RLY-148, decision 2): appends a "retry requested"
  `:action` entry (history never cleared — the newest entry is no longer a `:failure`,
  so `health/1` leaves `:stopped`), ensures the card's status is `:working` (clearing
  `:needs_input` so `Hamaca.Runs.Scheduler` no longer skips it) so it is re-dispatched
  on the scheduler's next reconcile (event-driven, ~60s tick as backstop — RLY-139),
  and broadcasts `{:card_log_appended, card_id, [entry]}` exactly like the runner's
  own appends so every open board's strip updates in place. Deliberately **no eager
  dispatch** — no new machinery; the scheduler is the re-dispatcher. Attributed to
  `actor` (`:agent | {:user, user_id}`, defaults to `:agent`). Returns `{:ok, card}`
  with owners preloaded or `{:error, changeset}`.
  """
  def retry(%Card{} = card, actor \\ :agent) do
    # ensure_working/2 first so the "retry requested" entry lands with a strictly
    # later id than any :status_changed row set_status/3 logs: same-second inserts
    # tie-break on descending id, so logging the retry line last is what keeps it
    # (not the status change) the newest entry — and the one health/1 reads.
    with {:ok, card} <- ensure_working(card, actor),
         {:ok, entry} <- Activity.log(card, %{type: :action, actor: actor, text: "retry requested"}) do
      Events.broadcast(card.board_id, {:card_log_appended, card.id, [entry]})
      {:ok, card}
    end
  end

  # Same-status Retry must not log a spurious :status_changed row (set_status/3 already
  # guards the log, but skipping the write entirely also skips its broadcast churn).
  defp ensure_working(%Card{status: :working} = card, _actor), do: {:ok, preload_owners(card)}
  defp ensure_working(%Card{} = card, actor), do: set_status(card, %{status: :working}, actor)

  # Light card columns for the optimistic drawer's first paint (RLY-68):
  # every Card field except the multi-KB heavy text
  # (description/acceptance_criteria/spec/plan/ai_result). Derived from
  # @list_card_fields (RLY-67) minus :ai_result, so there is one source of
  # truth for the board's light projection and this even-lighter drawer
  # projection never drifts from it. RE380 adds back `:mockups` (a small
  # list of `%{url, caption}`), which the board columns never need but the
  # mockup viewer must validate `?mockup=<id>` against on a cold open.
  @light_card_fields (@list_card_fields -- [:ai_result]) ++ [:mockups]

  @doc """
  Like `get_card_by_ref/2`, but selects only the card's light columns
  (everything except the heavy
  `description`/`acceptance_criteria`/`spec`/`plan`/`ai_result` text),
  still preloading `owners: :user` and position-ordered
  `sub_tasks`. The heavy string fields come back `nil`; `mockups` is
  selected (RE380), so the mockup viewer can validate its `?mockup=` id
  from the first paint. Powers the
  optimistic card drawer's instant first paint (RLY-68); the drawer's
  async fill re-fetches the full card via `get_card_by_ref/2`.
  Board-scoped exactly like `get_card_by_ref/2`, so a ref can never
  resolve to another board's card.
  """
  def get_card_light_by_ref(%Board{} = board, ref) when is_binary(ref) do
    case parse_ref_number(board, ref) do
      {:ok, ref_number} ->
        Card
        |> where([c], c.board_id == ^board.id and c.ref_number == ^ref_number)
        |> select([c], struct(c, @light_card_fields))
        |> Repo.one()
        |> preload_owners()

      :error ->
        nil
    end
  end

  @doc """
  The `%{ref => card_id}` map for `refs` on `board`, in ONE query — a ref that does not parse
  against the board's key, or names no card on that board, is simply absent.

  The batched sibling of `get_card_by_ref/2` for hot paths that need card IDENTITY only (the
  heartbeat's release reconciliation, RE311): `get_card_by_ref/2` ends in `preload_owners/1`,
  which is several queries per ref for associations such a caller never reads. Board-scoped for
  the same reason `get_card_by_ref/2` is — a ref can never resolve to another board's card.
  """
  def card_ids_by_ref(%Board{} = board, refs) when is_list(refs) do
    parsed = for ref <- refs, is_binary(ref), {:ok, n} <- [parse_ref_number(board, ref)], do: {ref, n}

    ids =
      Card
      |> where([c], c.board_id == ^board.id and c.ref_number in ^Enum.map(parsed, &elem(&1, 1)))
      |> select([c], {c.ref_number, c.id})
      |> Repo.all()
      |> Map.new()

    for {ref, number} <- parsed, id = Map.get(ids, number), into: %{}, do: {ref, id}
  end

  @doc """
  Fetches the card a human-facing ref (e.g. `"RL12"`) points at on
  `board`, or `nil` when the ref does not parse against the board's key
  or no such card exists on that board. Scoping by `board_id` means a
  ref can never resolve to another board's card — this is the card
  drawer's authorization check.
  """
  def get_card_by_ref(%Board{} = board, ref) when is_binary(ref) do
    case parse_ref_number(board, ref) do
      {:ok, ref_number} ->
        Card
        |> Repo.get_by(board_id: board.id, ref_number: ref_number)
        |> preload_owners()

      :error ->
        nil
    end
  end

  @doc """
  Resolves a card `ref` against the boards `user` is a member of, returning the board it
  belongs to alongside the card.

  `Boards.list_boards/1` is already membership-scoped, so it is both the lookup and the
  authorization check. `get_card_by_ref/2` only queries when the board's key prefixes the
  ref, so this walks the caller's boards without a query per board.

  Board keys are **not** unique (every board defaults to "RLY"; `create_board/2` derives the
  key from the name without a collision check), so a bare ref can match two boards. The
  optional `board_slug` disambiguates — the needs-you feed hands every row its slug and the
  push payload carries `board_slug`, so real clients always have it. Acting on the wrong card
  would be silent corruption, so ambiguity is an error, not a guess.

  An unknown ref and a board the caller cannot see are both `{:error, :not_found}` — never
  leak the difference.

  Note the returned board comes from `list_boards/1`: **stages are not preloaded**, and
  archived boards are excluded. Callers needing stages should reload via
  `Boards.get_board!/2` with the returned slug.
  """
  @spec resolve_ref(User.t(), String.t(), String.t() | nil) ::
          {:ok, Board.t(), Card.t()} | {:error, :not_found} | {:error, :ambiguous_ref}
  def resolve_ref(%User{} = user, ref, board_slug \\ nil) when is_binary(ref) do
    user
    |> Boards.list_boards()
    |> candidate_boards(board_slug)
    |> Enum.flat_map(fn board ->
      case get_card_by_ref(board, ref) do
        %Card{} = card -> [{board, card}]
        nil -> []
      end
    end)
    |> case do
      [{board, card}] -> {:ok, board, card}
      [] -> {:error, :not_found}
      _ambiguous -> {:error, :ambiguous_ref}
    end
  end

  defp candidate_boards(boards, nil), do: boards
  defp candidate_boards(boards, slug), do: Enum.filter(boards, &(&1.slug == slug))

  @doc """
  The active run a move of `card` into `target_stage` would strand, or `nil`.

  A move strands a run when `card` has an active (`:running`/`:parked`) run whose flow's stage
  (`flow.stage_id`, RE429) is NOT `target_stage` — i.e. the card is being pulled out of the lane
  its run works in (to Done, back to a queue, into another flow's lane). A within-lane reorder
  (destination == the run's flow stage) and a card with no active run both return `nil`.

  Anchored on the run's flow stage, NOT `card.stage_id`, so the engine's own pull-into-lane
  move — which carries the card from its pull stage INTO the flow's stage while the run is
  already active — is transparent: its destination IS the work lane, so it never strands (the
  land-on-completion move runs after the run is terminal, so it has no active run either).
  Boundary: `Cards` reads `Schemas.Run`/`Schemas.Flow` directly because `Runs` depends on
  `Cards`, not the reverse; the closed active-status set comes from `Run.active_statuses/0`.
  """
  def stranded_run(%Card{id: card_id}, %Stage{id: target_stage_id}) do
    Repo.one(
      from r in Run,
        join: f in Flow,
        on: f.id == r.flow_id,
        where: r.card_id == ^card_id and r.status in ^Run.active_statuses(),
        where: f.stage_id != ^target_stage_id,
        select: r
    )
  end

  @doc """
  The batch form of `stranded_run/2` (RE502): a map of card id → the active run a move of that
  card into `target_stage` would strand. Cards with no stranding run are absent, so an empty
  map means the whole move is safe. One query for the whole list, under the same rule as
  `stranded_run/2` — see that doc.
  """
  @spec stranded_runs([Card.t()], Stage.t()) :: %{optional(integer()) => Run.t()}
  def stranded_runs([], %Stage{}), do: %{}

  def stranded_runs(cards, %Stage{id: target_stage_id}) when is_list(cards) do
    ids = Enum.map(cards, & &1.id)

    from(r in Run,
      join: f in Flow,
      on: f.id == r.flow_id,
      where: r.card_id in ^ids and r.status in ^Run.active_statuses(),
      where: f.stage_id != ^target_stage_id,
      select: {r.card_id, r}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Moves `card` into `target_stage` at the 0-based `index` among the
  stage's cards (excluding the moved card itself), attributed to `actor`
  (`:agent | {:user, user_id}`, defaults to `:agent`), returning
  `{:ok, card}` or `{:error, changeset}`.

  The whole target stage is re-indexed inside a transaction so
  `position` stays contiguous (1..n) and deterministic; `index` is
  clamped into range. The target stage must belong to the card's board —
  callers resolve both on the current board, and a cross-board call
  raises `FunctionClauseError`. A cross-stage move logs a `:moved`
  activity entry (MMF 07) attributed to `actor`.

  Refuses with `{:error, :would_strand_run}` before any write when the move would strand a live
  run out of its work lane (`stranded_run/2`) — see that doc for what counts as stranding.
  """
  def move_card(%Card{board_id: board_id} = card, %Stage{board_id: board_id} = target_stage, index, actor \\ :agent)
      when is_integer(index) do
    if stranded_run(card, target_stage) do
      # RLY-217: refuse before any write — a move that would strand a live run out of its work
      # lane is a consequential action. The board pre-checks stranded_run/2 and confirms first,
      # so a human never sees this raw error; programmatic callers get it (→ 409 at the API).
      {:error, :would_strand_run}
    else
      do_move_card(card, target_stage, index, actor)
    end
  end

  @doc """
  The index `move_card/4` reads as "the bottom of the stage" (it clamps it into range) — what
  approve/reject append with, and what `POST /api/cards/:ref/move` sends with no placement.
  """
  def append_index, do: @append_index

  @doc """
  Resolves "directly above/below `anchor`" in `target_stage` into the 0-based index
  `move_card/4` takes for moving `card` there, returning `{:ok, index}`.

  The index is the anchor's position in the stage's cards **excluding `card`** — the same
  ordered list `move_card/4` inserts into, archived cards included — so `:before` is the
  anchor's index and `:after` is one past it. Returns `{:error, :anchor_not_in_stage}` when the
  anchor is not in that list: it sits in another stage, or it IS `card`. Membership is read from
  the database, never from the anchor's possibly-stale in-memory `stage_id`.

  All three must belong to the same board; a cross-board call raises `FunctionClauseError`.
  A pure read: no writes, broadcasts or activity.
  """
  @spec anchor_index(Card.t(), Stage.t(), Card.t(), :before | :after) ::
          {:ok, non_neg_integer()} | {:error, :anchor_not_in_stage}
  def anchor_index(
        %Card{board_id: board_id} = card,
        %Stage{board_id: board_id} = target_stage,
        %Card{board_id: board_id, id: anchor_id},
        side
      )
      when side in [:before, :after] do
    target_stage.id
    |> stage_others(card.id)
    |> Enum.find_index(&(&1.id == anchor_id))
    |> case do
      nil -> {:error, :anchor_not_in_stage}
      index when side == :before -> {:ok, index}
      index -> {:ok, index + 1}
    end
  end

  defp do_move_card(%Card{} = card, %Stage{} = target_stage, index, actor) do
    previous_stage_id = card.stage_id
    from_status = card.status

    result =
      Repo.transaction(fn ->
        moved = preload_owners(place_at(card, target_stage, index))

        moved =
          if moved.stage_id == previous_stage_id do
            moved
          else
            emit_stage_changed(moved, previous_stage_id, target_stage, actor)

            moved
            |> stamp_done_at(previous_stage_id)
            |> snap_status(target_stage, actor)
            |> maybe_claim(target_stage, actor)
          end

        maybe_clear_rejection(moved)
      end)

    case result do
      {:ok, moved} ->
        Events.broadcast(moved.board_id, {:card_moved, moved, previous_stage_id})
        # snap_status/3 may have run set_status/3 (and its maybe_notify/3) from
        # INSIDE the transaction above; Hamaca.Push.dispatch/1 refuses to fire from
        # inside an open transaction (RLY-81 — see its moduledoc), so the push
        # never went out. Re-run the same edge check now that the move has
        # actually committed; a no-op unless the snap changed the status.
        maybe_notify({:ok, moved}, from_status, actor)
        {:ok, moved}

      {:error, _changeset} = error ->
        error
    end
  end

  # RE504 — a cross-stage move rewrites done_at on the moved card only (never the re-indexed
  # siblings), by the one rule. force_change for the same reason reposition/2 uses it: a
  # caller-held card may carry a stale done_at.
  defp stamp_done_at(%Card{} = moved, previous_stage_id) do
    terminal_id = Boards.terminal_stage_id(moved.board_id)

    done_at =
      Card.done_at_after_stage_change(
        moved.done_at,
        previous_stage_id == terminal_id,
        moved.stage_id == terminal_id,
        DateTime.utc_now()
      )

    case moved |> Ecto.Changeset.change() |> Ecto.Changeset.force_change(:done_at, done_at) |> Repo.update() do
      {:ok, card} -> card
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # ADR 0003 snap: keep the card's status if it's valid for the destination type, else set the
  # type's default. Only ever called on a cross-stage move.
  defp snap_status(%Card{} = card, %Stage{} = target, actor) do
    status = Stage.arrival_status(card.status, target.type)

    if status == card.status do
      card
    else
      {:ok, updated} = set_status(card, %{status: status}, actor)
      updated
    end
  end

  # RLY-47 — the design's five stage "types" are DERIVED from the schema; there is no
  # stage `type`-per-design column. A "Work/Planning" stage is a main-lane stage whose
  # behavior type is :work or :planning; review gates and Queue/Done never claim (rule 5).
  defp work_stage?(%Stage{parent_id: nil, type: type}) when Stage.is_work_type(type), do: true
  defp work_stage?(_), do: false

  # An AI-enabled work stage (RE409): a Work/Planning stage some flow works in. The type guard
  # runs first so a non-work move costs no query.
  defp ai_work_stage?(%Stage{} = stage), do: work_stage?(stage) and Flows.ai_stage?(stage)

  # The claim rule (RLY-47): an UNOWNED card claims an owner when it ENTERS a stage.
  # An already-owned card keeps its owners through every move — this single guard
  # delivers rules 5 (reviews never transfer) and 6 (no hand-back): ownership is never
  # stripped and never handed back.
  defp maybe_claim(%Card{owners: owners} = card, _target, _actor) when owners != [], do: card

  defp maybe_claim(%Card{} = card, %Stage{} = target, actor) do
    cond do
      # rule 3 (corrected — the MOVER decides): whoever moves an unowned card into a
      # work/planning stage takes it on. A human dragging a card into ANY work stage —
      # AI-enabled or not — becomes its owner, which locks the agent out (the runner
      # skips human-owned cards, rule 4).
      # RE529 — a user acting through Claude claims as that user: the OWNER is the plain
      # `{:user, id}` (insert_owner/2 takes nothing else); the log keeps the full actor so
      # the entry still records `via: :claude`.
      work_stage?(target) and user_actor(actor) != nil -> put_owners(card, [user_actor(actor)], actor)
      # rule 1: a non-human mover (the runner/API acting as :agent) dropping an unowned
      # card into an AI-enabled stage delegates it to Hamaca AI.
      ai_work_stage?(target) -> put_owners(card, [:agent], actor)
      # Queue, Done, Review, or an agent moving into a human-only stage: leave unowned.
      true -> card
    end
  end

  # The human behind `actor` as a plain `{:user, id}` — a via-Claude actor is that same user
  # (RE529). nil for a non-human actor.
  defp user_actor({:user, user_id}), do: {:user, user_id}
  defp user_actor({:user, user_id, _opts}), do: {:user, user_id}
  defp user_actor(_actor), do: nil

  # Replaces the owner list from INSIDE an already-open transaction (the claim runs inside
  # move_card/4's txn). Mirrors set_owners/3's delete-all + insert but does NOT open its own
  # transaction or broadcast — move_card's {:card_moved} already re-renders every session
  # from the freshly-owned card.
  defp put_owners(%Card{} = card, actors, actor) do
    Repo.delete_all(from o in CardOwner, where: o.card_id == ^card.id)
    Enum.each(actors, &insert_owner_or_rollback(card, &1))
    log_owners_changed(card, actor, %{"action" => "set", "owners" => Enum.map(actors, &owner_label/1)})
    reload_with_owners(card)
  end

  @doc """
  The ONE entry point for editing a stage's configuration (RE384) — Board Settings and the
  REST API both call it. Delegates to `Hamaca.Boards.update_stage/2` (same attrs, atom or
  string keys) and, when the write changed the stage's `type`, re-snaps its resident cards
  via `snap_cards_in/1`. Returns `Boards.update_stage/2`'s result unchanged — including its
  `{:error, {:holds_flow, _}}` refusal (RE429). Lives here, not
  in `Hamaca.Boards`, because `Boards → Cards` would be a boundary cycle.
  """
  def update_stage(%Stage{} = stage, attrs) do
    case Boards.update_stage(stage, attrs) do
      {:ok, %Stage{type: type} = updated} = result when type != stage.type ->
        :ok = snap_cards_in(updated)
        result

      result ->
        result
    end
  end

  @doc """
  Re-snaps every card currently in `stage` to a status valid for the stage's `type` (ADR 0003):
  a card whose status is already valid is left alone; otherwise it takes the type's default via
  `set_status/2` (broadcasting the change). Run by `update_stage/2` when a stage's type changes.
  """
  def snap_cards_in(%Stage{} = stage) do
    Card
    |> where([c], c.stage_id == ^stage.id and is_nil(c.archived_at))
    |> Repo.all()
    |> preload_owners()
    |> Enum.each(fn card ->
      status = Stage.arrival_status(card.status, stage.type)

      if status != card.status do
        {:ok, _} = set_status(card, %{status: status}, :agent)
      end
    end)
  end

  @doc """
  Approves the card past its review-position stage (ADR 0003). Allowed when the card's
  current stage is `:review`-type; otherwise returns `{:error, :not_in_review}`. Moves
  the card to the bottom of the next main stage by position (sub-lane children are never
  "next"; from a sub-lane, next = the first main stage after the parent), arriving with
  the destination type's default status via the `move_card/4` snap. Logs an `:approved`
  activity entry (from/to stage display names in meta) attributed to `actor`, and reuses
  `move_card`, so the usual `{:card_moved}`/`{:card_upserted}`/`{:timeline_appended}` events
  fire. Reused verbatim by the API (MMF 09) and the drawer (MMF 15).

  From a review substage the card advances to the parent's Done substage when one exists
  (arriving :ready and parked), else the next main stage.

  Approve always moves the card. When there is no next stage or substage (`approve_target/1`
  is nil) it is refused with `{:error, :no_next_stage}`: nothing is written, logged or
  broadcast, and the card stays `:in_review` where it is. `no_next_stage_message/1` words the
  refusal.
  """
  @spec approve(Card.t(), actor) ::
          {:ok, Card.t()} | {:error, :not_in_review | :no_next_stage | Ecto.Changeset.t()}
  def approve(%Card{} = card, actor \\ :agent) do
    stage = current_stage(card)

    if stage.type == :review do
      case next_approve_stage(stage) do
        nil -> {:error, :no_next_stage}
        %Stage{} = target -> route(card, stage, target, :approved, nil, actor)
      end
    else
      {:error, :not_in_review}
    end
  end

  @doc """
  The human sentence for an `approve/2` refused with `:no_next_stage` — the ONE rendering, read
  by both APIs' `FallbackController` (as the 422 body) and the card drawer (in place of the
  Approve button), so the surfaces cannot word the same refusal differently. Names the card's
  main stage (a substage's parent); it never re-decides whether the stage is terminal.
  """
  @spec no_next_stage_message(Card.t()) :: String.t()
  def no_next_stage_message(%Card{} = card) do
    name = card |> current_main_stage() |> Boards.stage_display_name()
    "Add a Done stage after #{name} to approve into it."
  end

  @doc """
  The stage/substage an Approve would advance this card into, or `nil` when the card is not in a
  review-type stage or sits at a gate with no next stage or substage (approve is refused with
  `:no_next_stage`). Mirrors `reject_target/1`; the drawer uses it to *show* the destination and
  `approve/2` to *move* there.
  """
  def approve_target(%Card{} = card) do
    stage = current_stage(card)
    if stage.type == :review, do: next_approve_stage(stage)
  end

  # The "next stage or substage" rule. A review SUBSTAGE hands to its parent's Done substage when
  # one exists, else the next main stage after the parent; a top-level review stage advances to the
  # next main stage. nil = no next stage or substage → approve is refused (:no_next_stage).
  defp next_approve_stage(%Stage{parent_id: nil} = stage), do: Boards.next_main_stage(stage)

  defp next_approve_stage(%Stage{parent_id: parent_id}) do
    parent = Repo.get!(Stage, parent_id)
    Boards.done_sublane(parent) || Boards.next_main_stage(parent)
  end

  @doc """
  Rejects the card from its review-type stage back to a **derived** destination — the reviewer
  never picks one. A review **sub-lane** returns to its own parent main stage; a **top-level**
  review stage uses its configured `reject_to_stage_id`, else the previous main stage. Moves the
  card to the destination (arrival status via `move_card/4`'s snap), posts `note` as a comment,
  logs a `:rejected` entry, and sets the single open `rejection` embed. Returns `{:ok, card}` or
  `{:error, :not_in_review | :missing_note | :invalid_target | changeset}`.

  RE428 — `opts[:image_ids]` (default `[]`): image attachments on this card, posted first as
  one image note from `actor` with `origin: :rejection`; the text note carries the same origin
  (RE529). The note and the reject are one
  transaction: any failure (including a bad image id or too many images — the note's
  changeset) leaves neither behind. `note` itself is unchanged.
  """
  def reject(%Card{} = card, note, actor \\ :agent, opts \\ []) when is_binary(note) do
    stage = current_stage(card)

    cond do
      stage.type != :review -> {:error, :not_in_review}
      String.trim(note) == "" -> {:error, :missing_note}
      true -> do_reject(card, stage, note, actor, Keyword.get(opts, :image_ids, []))
    end
  end

  defp do_reject(card, stage, note, actor, image_ids) do
    from_stage = current_main_stage(card)

    case reject_destination(stage, from_stage) do
      nil ->
        {:error, :invalid_target}

      %Stage{} = target ->
        fn -> note_images_and_reject(card, from_stage, target, note, actor, image_ids) end
        |> in_transaction()
        |> maybe_notify(card.status, actor)
    end
  end

  defp note_images_and_reject(card, from_stage, target, note, actor, image_ids) do
    with :ok <- post_image_note(card, actor, :rejection, image_ids) do
      move_and_reject(card, from_stage, target, note, actor)
    end
  end

  # `rejected_at` is stamped BEFORE the `:changes_requested` note is inserted, so the note's
  # (second-precision) `inserted_at` can never precede it: `Runs.guidance_for/2` opens its
  # window at `rejected_at`, and a second boundary falling between the two writes would
  # otherwise drop the rejection's own note from the re-entry run's guidance.
  defp move_and_reject(card, from_stage, target, note, actor) do
    rejected_at = DateTime.truncate(DateTime.utc_now(), :second)

    with {:ok, moved} <- move_card(card, target, @append_index, actor),
         {:ok, ready} <- ready_for_rework(moved, target, actor),
         :ok <- attach_note(ready, note, actor, %{kind: :changes_requested, origin: :rejection}) do
      log_gate(ready, :rejected, actor, from_stage, target, note)
      {:ok, put_rejection(ready, from_stage, target, note, actor, rejected_at)}
    end
  end

  # RLY-216: a reject hands the card back for rework, so leave it in a distinguishable
  # :ready state — the Listener re-enters a :ready card and refuses a :failed one. Only
  # force :ready where it is valid for the destination type (queue/work/planning/done,
  # never a review target) and not already :ready; otherwise keep move_card's snapped
  # arrival status. This never produces an invalid status on an odd reject_to target and
  # keeps the change scoped to the work/planning lanes flows actually re-enter — snap_status
  # itself (which governs every move) is untouched.
  defp ready_for_rework(%Card{status: :ready} = card, _target, _actor), do: {:ok, card}

  defp ready_for_rework(%Card{} = card, %Stage{type: type}, actor) do
    if Stage.valid_status?(:ready, type) do
      set_status(card, %{status: :ready}, actor)
    else
      {:ok, card}
    end
  end

  @doc """
  The stage a reject from this card would land on, or `nil` when the card is not in a review-type
  stage or no destination exists (a first-column top-level review with no `reject_to`). Used by the
  drawer to *show* the destination without moving the card.
  """
  def reject_target(%Card{} = card) do
    stage = current_stage(card)
    if stage.type == :review, do: reject_destination(stage, current_main_stage(card))
  end

  # Sub-lane review → its own parent main stage (== the card's current_main_stage).
  defp reject_destination(%Stage{parent_id: parent_id}, from_stage) when not is_nil(parent_id), do: from_stage

  # Top-level review → configured reject_to, else the previous main stage.
  defp reject_destination(%Stage{parent_id: nil, reject_to_stage_id: nil} = stage, _from),
    do: Boards.previous_main_stage(stage)

  # RE344 — scoped to the stage's own board: a reject_to written before update_stage/2
  # validated it falls back to the previous main stage instead of surfacing (or moving the card
  # to) another board's stage.
  defp reject_destination(%Stage{parent_id: nil, reject_to_stage_id: target_id} = stage, _from),
    do: Repo.get_by(Stage, id: target_id, board_id: stage.board_id) || Boards.previous_main_stage(stage)

  @doc """
  Blocks the card on a human (MMF 14): sets status `:needs_input` — which
  stamps `blocked_since` (see `Schemas.Card.status_changeset/2`) — posts
  the question(s) as a comment from `actor`, and logs a `:needs_input` activity
  entry with the question in `meta` (the durable record the drawer's
  question panel reads). The MMF 09 `POST /api/cards/:ref/needs-input`
  endpoint routes here. Reuses `set_status`/`Hamaca.Activity`, so the usual
  `{:card_upserted}` / `{:timeline_appended}` events fire (MMF 18).

  Accepts either a plain string `question` (unchanged, single-question form) or (RLY-71) a
  **list** of question maps (each `%{"prompt" => ..., "options" => [...], "allow_text" => bool}`).
  For the list form, each item is normalized (defaults `options => []`, `allow_text => true`;
  unknown keys dropped), stored under `meta["questions"]` for the drawer stepper, and mirrored as
  a flattened, human-readable rendering into `meta["question"]` and the `:question` comment body
  so the board preview, the panel fallback, and the timeline all keep working unchanged.
  """
  def request_input(card, question_or_questions, actor \\ :agent)

  def request_input(%Card{} = card, question, actor) when is_binary(question) do
    with {:ok, updated} <- set_status(card, %{status: :needs_input}, actor),
         {:ok, _comment} <-
           Activity.add_comment(updated, %{actor: actor, body: question, kind: :question}),
         {:ok, _entry} <-
           Activity.log(updated, %{type: :needs_input, actor: actor, meta: %{"question" => question}}) do
      {:ok, updated}
    end
  end

  def request_input(%Card{} = card, questions, actor) when is_list(questions) do
    normalized = Enum.map(questions, &normalize_question/1)
    flattened = flatten_questions(normalized)

    with {:ok, updated} <- set_status(card, %{status: :needs_input}, actor),
         {:ok, _comment} <-
           Activity.add_comment(updated, %{actor: actor, body: flattened, kind: :question}),
         {:ok, _entry} <-
           Activity.log(updated, %{
             type: :needs_input,
             actor: actor,
             meta: %{"question" => flattened, "questions" => normalized}
           }) do
      {:ok, updated}
    end
  end

  @doc """
  Marks the card as the terminal victim of a failed run (RLY-179): sets status
  `:failed`, posts `detail` as a plain `kind: :comment`, and logs a `:failure`
  activity carrying the failing node's output in `meta["detail"]` — the durable
  record the drawer and the API read without parsing a comment body. The same
  detail goes in `text`, because the board's log strip renders `entry.text` and
  otherwise falls back to the generic phrase "the agent stopped", losing the
  diagnosis on the card face.

  Deliberately NOT `request_input/3`: a dead run cannot be resumed by answering,
  so posting the failure as a `:question` invites an answer that does nothing and
  leaves card state and run state disagreeing. `blocked_since` is not stamped
  either — it means "waiting on a human answer" (MMF 14), which a failed card is
  not; `needs_you?/2` counts `:failed` on its own so triage still surfaces it.

  Reuses `set_status`/`Hamaca.Activity`, so the usual `{:card_upserted}` /
  `{:timeline_appended}` events fire.
  """
  def mark_failed(card, detail, actor \\ :agent)

  def mark_failed(%Card{} = card, detail, actor) when is_binary(detail) do
    with {:ok, updated} <- set_status(card, %{status: :failed}, actor),
         {:ok, _comment} <-
           Activity.add_comment(updated, %{actor: actor, body: detail, kind: :comment}),
         {:ok, _entry} <-
           Activity.log(updated, %{
             type: :failure,
             actor: actor,
             text: detail,
             meta: %{"detail" => detail}
           }) do
      {:ok, updated}
    end
  end

  @doc """
  The inverse of `mark_failed/3` (RLY-189) and of an escalation park (RE253): a human retried the
  card's stalled run, so the card must stop reading `:failed` — or, for a `needs_input` park that
  a node failure escalated, stop reading blocked. Otherwise the board disagrees with a live run,
  and the scheduler (which skips `:failed` cards by rule, `Hamaca.Runs.Scheduler`) would keep
  treating it as dead.

  Logs one `:action` entry rather than clearing history, so the timeline reads
  as one story: it failed here, a human retried, it carried on.
  """
  def clear_failure(card, actor \\ :agent)

  def clear_failure(%Card{} = card, actor) do
    with {:ok, updated} <- set_status(card, %{status: :working}, actor),
         {:ok, entry} <- Activity.log(updated, %{type: :action, actor: actor, text: "failure cleared by retry"}) do
      Events.broadcast(card.board_id, {:card_log_appended, card.id, [entry]})
      {:ok, updated}
    end
  end

  # Coerce an incoming question map to the canonical string-keyed shape, filling defaults and
  # dropping any keys the stepper doesn't understand.
  defp normalize_question(question) when is_map(question) do
    allow_text =
      case Map.get(question, "allow_text", true) do
        nil -> true
        value -> value
      end

    %{
      "prompt" => Map.get(question, "prompt"),
      "options" => Map.get(question, "options") || [],
      "allow_text" => allow_text
    }
  end

  # Numbered, human-readable rendering of the normalized questions — the comment body and the
  # plain-form `meta["question"]` value. Options are lettered a) b) c)…
  defp flatten_questions(normalized) do
    normalized
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {question, number} -> flatten_question(question, number) end)
  end

  defp flatten_question(%{"prompt" => prompt, "options" => []}, number), do: "#{number}. #{prompt}"

  defp flatten_question(%{"prompt" => prompt, "options" => options}, number) do
    lines = options |> Enum.with_index() |> Enum.map_join("\n", &flatten_option/1)
    "#{number}. #{prompt}\n" <> lines
  end

  defp flatten_option({option, index}), do: "   #{<<?a + index>>}) #{option}"

  @doc """
  Answers a blocked card's question (MMF 14): posts `answer` as a comment
  from `actor`, flips status to `:working` when the card's stage is meant
  for the AI (the agent resumes) or `:ready` otherwise — clearing
  `blocked_since` — and logs an `:input_answered` activity entry. The
  answer reaches the agent through the existing `GET /api/cards/:ref`
  timeline; no new endpoint. The comment posts first, so a blank answer
  fails before any status change. Reuses `set_status`/`Hamaca.Activity`,
  so the usual events fire (MMF 18).

  RE428 — `opts[:image_notes]` (default `[]`) is `[{question_number, image_ids}]`: for each
  non-empty list, in ascending question order, one image note from `actor` tagged
  `origin: {:answer, question_number}` posts before the answer. Notes and answer are one
  transaction — a blank answer or a bad image id (the note's changeset) leaves nothing behind.
  """
  def answer_input(%Card{} = card, answer, actor \\ :agent, opts \\ []) when is_binary(answer) do
    image_notes = opts |> Keyword.get(:image_notes, []) |> Enum.sort_by(&elem(&1, 0))

    fn ->
      with :ok <- post_answer_image_notes(card, actor, image_notes),
           {:ok, _comment} <- Activity.add_comment(card, %{actor: actor, body: answer}),
           {:ok, updated} <- set_status(card, %{status: resume_status(card)}, actor),
           {:ok, _entry} <- Activity.log(updated, %{type: :input_answered, actor: actor}) do
        {:ok, updated}
      end
    end
    |> in_transaction()
    |> maybe_notify(card.status, actor)
  end

  defp post_answer_image_notes(card, actor, image_notes) do
    Enum.reduce_while(image_notes, :ok, fn {question, image_ids}, :ok ->
      case post_image_note(card, actor, {:answer, question}, image_ids) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # RE428 — an image-only note carrying where it came from; nothing to post without images.
  defp post_image_note(_card, _actor, _origin, []), do: :ok

  defp post_image_note(card, actor, origin, image_ids) do
    case Activity.add_comment(card, %{actor: actor, body: "", image_ids: image_ids, origin: origin}) do
      {:ok, _note} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  # Runs `fun` (returning `{:ok, value} | {:error, reason}`) in one transaction, rolling back
  # everything it wrote on an error and returning that same error. Hamaca.Push.dispatch/1 refuses
  # to fire inside an open transaction (RLY-81), so any set_status inside `fun` sends no push:
  # callers re-run maybe_notify/3 with the pre-transaction status once this commits, exactly as
  # move_card/4 does.
  defp in_transaction(fun) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, value} -> value
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Where an answered card resumes: the stage type's default status decides
  # (same rule as approve/reject arrivals).
  defp resume_status(%Card{stage_id: stage_id}) do
    Stage.default_status(Repo.get!(Stage, stage_id).type)
  end

  @doc """
  Composes the single numbered `N. prompt → answer` block that an answered card records as its
  comment (RLY-71). `values` is a 0-based index→answer map matching `questions`' order; a missing
  index composes an empty answer.

  Shared by the drawer's stepper and the native answer endpoint (RLY-80) so both compose one
  identical answer — the composition lives here precisely so the two cannot drift.
  """
  def compose_answer(questions, values) when is_list(questions) and is_map(values) do
    questions
    |> Enum.with_index()
    |> Enum.map_join("\n", fn {%{"prompt" => prompt}, index} ->
      "#{index + 1}. #{prompt} → #{Map.get(values, index, "")}"
    end)
  end

  @doc """
  Composes the answer an `:needs_input` card records, from either input shape (RE529): the
  stepper's structured `{:picks, values}` (positional, matched to `latest_questions/1`) or a
  free-text `{:text, text}`, returned as-is (untrimmed) when not blank. Shared by `/api/all`'s
  answer endpoint and the MCP `answer` tool so the two cannot drift.

  `{:error, :not_needs_input}` when the card isn't waiting on an answer; `{:error,
  :invalid_request}` for empty picks, picks against a plain-string question, blank text or `nil`.
  """
  @spec compose_input_answer(Card.t(), {:picks, [String.t()]} | {:text, String.t()} | nil) ::
          {:ok, String.t()} | {:error, :not_needs_input | :invalid_request}
  def compose_input_answer(%Card{status: :needs_input} = card, {:picks, [_ | _] = values}) do
    case latest_questions(card) do
      nil ->
        {:error, :invalid_request}

      questions ->
        indexed = values |> Enum.with_index() |> Map.new(fn {value, index} -> {index, value} end)
        {:ok, compose_answer(questions, indexed)}
    end
  end

  def compose_input_answer(%Card{status: :needs_input}, {:text, text}) when is_binary(text) do
    if String.trim(text) == "", do: {:error, :invalid_request}, else: {:ok, text}
  end

  def compose_input_answer(%Card{status: :needs_input}, _input), do: {:error, :invalid_request}
  def compose_input_answer(%Card{}, _input), do: {:error, :not_needs_input}

  @doc """
  An opaque version token for the card (RE529): the first 12 lowercase hex characters of a
  SHA-256 over its stage, its status and the id of its newest decision activity
  (`Schemas.Activity.decision_types/0`). It changes on a move, a status change, a new question,
  an approve, a reject or an answer — but not on a comment or agent chatter.

  `stage_id` and `status` come from the struct given, the newest activity id from the database,
  so pass a freshly loaded card. One query; writes nothing.
  """
  @spec version(Card.t()) :: String.t()
  def version(%Card{id: card_id, stage_id: stage_id, status: status}) do
    decision_types = Schemas.Activity.decision_types()

    newest =
      Repo.one(
        from(a in Schemas.Activity,
          where: a.card_id == ^card_id and a.type in ^decision_types,
          select: max(a.id)
        )
      )

    :sha256
    |> :crypto.hash("#{stage_id}:#{status}:#{newest || 0}")
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end

  @doc """
  The structured questions from the card's newest `:needs_input` entry (RLY-71's
  `meta["questions"]`), or `nil` when the card was blocked with a plain-string question or was
  never blocked. The native answer endpoint (RLY-80) reads this to compose its `answers[]` picks
  against the prompts they answer.
  """
  def latest_questions(%Card{id: card_id}) do
    from(a in Schemas.Activity,
      where: a.card_id == ^card_id and a.type == :needs_input,
      order_by: [desc: a.inserted_at, desc: a.id],
      limit: 1,
      select: a.meta
    )
    |> Repo.one()
    |> structured_questions()
  end

  defp parse_ref_number(%Board{key: key}, ref) do
    with true <- String.starts_with?(ref, key),
         digits = ref |> String.replace_prefix(key, "") |> String.replace_prefix("-", ""),
         {ref_number, ""} <- Integer.parse(digits),
         true <- ref_number > 0 do
      {:ok, ref_number}
    else
      _ -> :error
    end
  end

  # A card is "in review position" iff its current stage is review-type (main or sub-lane).
  defp current_stage(%Card{stage_id: stage_id}), do: Repo.get!(Stage, stage_id)

  # The main-lane stage governing the card: its own stage when main-lane, else
  # its sub-lane's parent. Send-back targets are compared against this stage's
  # position.
  defp current_main_stage(%Card{stage_id: stage_id}) do
    stage = Repo.get!(Stage, stage_id)
    if is_nil(stage.parent_id), do: stage, else: Repo.get!(Stage, stage.parent_id)
  end

  # Sets the card's single open rejection embed, replacing any existing one
  # (on_replace: :delete), then broadcasts the upsert so open drawers show the
  # banner live (MMF 18).
  defp put_rejection(%Card{} = card, %Stage{} = from, %Stage{} = to, note, actor, rejected_at) do
    rejection = %CardRejection{
      note: note,
      from_stage_id: from.id,
      from_stage_name: Boards.stage_display_name(from),
      to_stage_id: to.id,
      to_stage_name: Boards.stage_display_name(to),
      rejected_by: actor_display_name(actor),
      rejected_at: rejected_at
    }

    {:ok, updated} =
      card
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(:rejection, rejection)
      |> Repo.update()

    updated = preload_owners(updated)
    Events.broadcast(updated.board_id, {:card_upserted, updated})
    updated
  end

  # Clears an open rejection (approve / mark-done acceptance), broadcasting the
  # upsert so the drawer banner disappears live. A clean card is a no-op.
  defp clear_rejection(%Card{rejection: nil} = card), do: card

  defp clear_rejection(%Card{} = card) do
    {:ok, cleared} =
      card
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(:rejection, nil)
      |> Repo.update()

    cleared = preload_owners(cleared)
    Events.broadcast(cleared.board_id, {:card_upserted, cleared})
    cleared
  end

  # Inside move_card's transaction: an open rejection clears when the card's new
  # main-lane stage is positioned at/after the stage it was rejected from — the
  # redo has climbed back to the checkpoint it fell from. A deleted from-stage
  # (nil) also clears. No broadcast here: move_card's {:card_moved} already
  # drives every session's re-render from the DB.
  defp maybe_clear_rejection(%Card{rejection: nil} = card), do: card

  defp maybe_clear_rejection(%Card{rejection: %CardRejection{from_stage_id: from_id}} = card) do
    dest = current_main_stage(card)
    from = Repo.get(Stage, from_id)

    if is_nil(from) or dest.position >= from.position do
      card
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(:rejection, nil)
      |> Repo.update!()
      |> preload_owners()
    else
      card
    end
  end

  # The rejecter's display name snapshotted into the rejection banner.
  defp actor_display_name(:agent), do: Hamaca.Brand.agent_name()

  defp actor_display_name({:user, user_id}) do
    user = Repo.get!(User, user_id)
    user.name || user.email
  end

  # RE529 — a user acting through Claude (`{:user, id, via: :claude}`) is still that user.
  defp actor_display_name({:user, user_id, _opts}), do: actor_display_name({:user, user_id})

  # Shared approve/reject transition: move to the bottom of `target` (the snap in
  # move_card/4 sets the arrival status), attach the note (rejects only), then log the
  # :approved/:rejected entry.
  defp route(%Card{} = card, from_stage, %Stage{} = target, type, note, actor) do
    with {:ok, moved} <- move_card(card, target, @append_index, actor),
         :ok <- attach_note(moved, note, actor) do
      log_gate(moved, type, actor, from_stage, target, note)
      {:ok, clear_rejection(moved)}
    end
  end

  # `extra` sets the note's kind (default a plain comment) and origin. RE529 — a reject's own note
  # is `:changes_requested` with `origin: :rejection`, like the image note RE428 posts before it,
  # so the drawer tags it FROM REJECTION (then VIA CLAUDE when Claude rejected).
  defp attach_note(card, note, actor, extra \\ %{})
  defp attach_note(_card, nil, _actor, _extra), do: :ok

  defp attach_note(%Card{} = card, note, actor, extra) do
    case Activity.add_comment(card, Map.merge(%{actor: actor, body: note, kind: :comment}, extra)) do
      {:ok, _comment} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp log_gate(%Card{} = card, type, actor, from_stage, to_stage, note) do
    meta = %{
      "from_stage" => Boards.stage_display_name(from_stage),
      "to_stage" => Boards.stage_display_name(to_stage),
      "from_stage_id" => from_stage.id,
      "to_stage_id" => to_stage.id
    }

    meta = if note, do: Map.put(meta, "note", note), else: meta

    {:ok, _entry} = Activity.log(card, %{type: type, actor: actor, meta: meta})
  end

  # Re-indexes the target stage: its other cards keep their relative
  # order, `card` is inserted at the clamped index, and positions are
  # rewritten 1..n.
  defp place_at(%Card{} = card, %Stage{} = target_stage, index) do
    others = stage_others(target_stage.id, card.id)

    index = index |> max(0) |> min(length(others))

    others
    |> List.insert_at(index, card)
    |> Enum.with_index(1)
    |> Enum.map(&reposition(&1, target_stage.id))
    |> Enum.find(&(&1.id == card.id))
  end

  # The single source of a stage's ordering in move_card/4's index space: every card in the
  # stage except `card_id`, archived ones INCLUDED (they still hold a position slot), ordered
  # `position asc, id asc`. place_at/3 and anchor_index/4 both read it so their indices agree.
  defp stage_others(stage_id, card_id) do
    Repo.all(
      from c in Card,
        where: c.stage_id == ^stage_id and c.id != ^card_id,
        order_by: [asc: c.position, asc: c.id]
    )
  end

  # `card` may be a caller-held reference that's gone stale relative to the
  # DB (e.g. a card fetched before earlier place_at/3 calls re-indexed its
  # stage — top-insert on every create means this happens often). force_change
  # guarantees the UPDATE always writes :stage_id/:position rather than
  # silently no-op'ing when the stale in-memory value coincidentally matches
  # the new target.
  defp reposition({%Card{} = card, position}, stage_id) do
    changeset =
      card
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.force_change(:stage_id, stage_id)
      |> Ecto.Changeset.force_change(:position, position)

    case Repo.update(changeset) do
      {:ok, card} -> card
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # The MMF 05 seam, now live: a cross-stage move appends a :moved
  # timeline entry with both stage names snapshotted into meta. Routed
  # through Boards.stage_display_name/1 so a move into/out of a sub-lane
  # snapshots the human label ("Code · Review"), not the composite
  # internal Stage.name ("Code:Review") enable_lane/2 builds. The ids ride
  # alongside (RE146) so a renamed stage keeps its history — the names are
  # for the timeline, the ids for Hamaca.ValueStream.
  defp emit_stage_changed(%Card{} = moved, previous_stage_id, %Stage{} = target_stage, actor) do
    from_stage = Repo.get!(Stage, previous_stage_id)

    {:ok, _entry} =
      Activity.log(moved, %{
        type: :moved,
        actor: actor,
        meta: %{
          "from_stage" => Boards.stage_display_name(from_stage),
          "to_stage" => Boards.stage_display_name(target_stage),
          "from_stage_id" => from_stage.id,
          "to_stage_id" => target_stage.id
        }
      })
  end

  # Locks the board row so concurrent creates serialize, then bumps
  # `card_seq` and returns the newly allocated ref number. A rollback of
  # the surrounding transaction also reverts the bump, keeping refs
  # gap-free.
  defp allocate_ref_number(board_id) do
    board = Repo.one!(from b in Board, where: b.id == ^board_id, lock: "FOR UPDATE")
    ref_number = board.card_seq + 1

    {1, _} =
      Repo.update_all(from(b in Board, where: b.id == ^board_id), set: [card_seq: ref_number])

    ref_number
  end

  defp preload_owners_result({:ok, card}), do: {:ok, preload_owners(card)}
  defp preload_owners_result({:error, changeset}), do: {:error, changeset}

  # MMF 18: announce a created/edited card to every open board session.
  # Called only after the mutation (and its transaction, where there is
  # one) has committed; Events.broadcast/2 is fire-and-forget.
  defp broadcast_upserted({:ok, %Card{} = card} = result) do
    Events.broadcast(card.board_id, {:card_upserted, card})
    result
  end

  defp broadcast_upserted({:error, _changeset} = result), do: result

  defp log_status_changed({:ok, %Card{} = card} = result, from_status, actor) do
    if card.status != from_status do
      {:ok, _entry} =
        Activity.log(card, %{
          type: :status_changed,
          actor: actor,
          meta: %{"from_status" => to_string(from_status), "to_status" => to_string(card.status)}
        })
    end

    result
  end

  defp log_status_changed({:error, _changeset} = result, _from_status, _actor), do: result

  # Push trigger (RLY-81): fires only on the *edge* out of one status into
  # another — the same `card.status != from_status` guard `log_status_changed/3`
  # uses, so a same-status re-set, a move, or an owner change never pushes.
  # Which statuses are push-worthy is `Push.card_status_changed/4`'s call, not
  # ours — `Cards` only owns the edge it uniquely sees, and the badge definition
  # (`needs_you_badge_count/1`, passed as `badge_fun`). Fire-and-forget:
  # `Push.card_status_changed/4` always returns :ok and dispatches off-process,
  # so this returns `result` untouched and a push failure can never fail
  # set_status.
  #
  # RE496 — the *leave* edge (needs-you → outside it) lowers every member's badge, so it
  # sends the silent badge-only push to the whole board, actor included. Entering needs-you
  # (or moving within it, :needs_input → :in_review) is covered by the alert push's own
  # badge. Transactional callers re-run this after commit; the copy their inner
  # set_status/3 runs is a no-op through Push's in-transaction guard, so a leave pushes once.
  defp maybe_notify({:ok, %Card{} = card} = result, from_status, actor) do
    if card.status != from_status do
      :ok = Push.card_status_changed(card, from_status, actor, badge_fun: &needs_you_badge_count/1)
    end

    if left_needs_you?(from_status, card.status) do
      :ok = badge_changed(Repo.get!(Board, card.board_id))
    end

    result
  end

  defp maybe_notify({:error, _changeset} = result, _from_status, _actor), do: result

  defp left_needs_you?(from_status, to_status) do
    from_status in Push.notification_statuses() and to_status not in Push.notification_statuses()
  end

  defp log_owners_changed(%Card{} = card, actor, meta) do
    {:ok, _entry} = Activity.log(card, %{type: :owners_changed, actor: actor, meta: meta})
  end

  # The label snapshotted into owners_changed meta — how the timeline
  # phrases the changed owner ("added AI as owner", "removed Ada …").
  defp owner_label(:agent), do: "AI"

  defp owner_label({:user, user_id}) do
    user = Repo.get!(User, user_id)
    user.name || user.email
  end

  defp preload_owners(nil), do: nil
  defp preload_owners(card_or_cards), do: Repo.preload(card_or_cards, card_preloads())

  # Cards travel with their owners (+user) and position-ordered sub_tasks, so the
  # board columns, the JSON, and any open drawer (including live-refreshed ones)
  # always have what they render — no downstream re-fetch or NotLoaded guard.
  defp card_preloads, do: [:created_by_user, owners: :user, sub_tasks: from(st in SubTask, order_by: st.position)]

  # Inside set_sub_tasks/2's or add_tasks/2's transaction: insert one task with its
  # programmatic card_id + position; a bad title rolls the whole write back.
  defp insert_sub_task!(%Card{} = card, attrs, position) do
    %SubTask{card_id: card.id, position: position}
    |> SubTask.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, sub_task} -> sub_task
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # The only fields a per-task write may set (RE355). `done` has its own path
  # (set_sub_task_done/3) and `position` is programmatic, so neither rides in on a task write.
  defp task_attrs(attrs), do: Map.take(attrs, [:title, :body, "title", "body"])

  # Serializes position math on one card — add_tasks/2's max + 1, move_task/3's shift and
  # delete_task/2's gap close — so two writers can't interleave. The lock is released when the transaction ends.
  defp lock_card!(%Card{id: id}) do
    Repo.one!(from c in Card, where: c.id == ^id, lock: "FOR UPDATE", select: c.id)
  end

  # lock_card!/1's sibling for writers that need the locked row itself (RE499: append/remove a
  # mockup read `mockups` under the lock, never from the caller's possibly-stale struct).
  defp lock_card_row!(%Card{id: id}) do
    Repo.one!(from c in Card, where: c.id == ^id, lock: "FOR UPDATE")
  end

  defp next_task_position(%Card{id: id}) do
    case Repo.one(from st in SubTask, where: st.card_id == ^id, select: max(st.position)) do
      nil -> 0
      max_position -> max_position + 1
    end
  end

  # After a per-task transaction commits: broadcast the reloaded card, pass the result through.
  defp notify_task_write({:ok, _written} = result, %Card{} = card) do
    :ok = notify_upserted(card)
    result
  end

  defp notify_task_write({:error, _reason} = result, _card), do: result

  defp insert_owner_or_rollback(%Card{} = card, actor) do
    case insert_owner(card, actor) do
      {:ok, _owner} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp insert_owner(%Card{} = card, :agent) do
    %CardOwner{card_id: card.id, actor_type: :agent}
    |> CardOwner.changeset()
    |> Repo.insert(on_conflict: :nothing)
  end

  # RE344 — the single place a user-owner row is written, so set_owners/3, add_owner/3,
  # take_over/2 and the claim's put_owners/3 all share the membership rule. The check runs
  # BEFORE the insert, so a non-existent id and a real non-member get the same refusal (no
  # foreign-key error to tell them apart).
  defp insert_owner(%Card{} = card, {:user, user_id} = owner) when is_integer(user_id) do
    if owner_allowed?(card.board_id, owner) do
      %CardOwner{card_id: card.id, actor_type: :user, user_id: user_id}
      |> CardOwner.changeset()
      |> Repo.insert(on_conflict: :nothing)
    else
      {:error, :owner_not_member}
    end
  end

  # The ONE owner rule (RE344): Hamaca AI is always allowed; a user must hold a resolved
  # membership on the card's board.
  defp owner_allowed?(_board_id, :agent), do: true

  defp owner_allowed?(board_id, {:user, user_id}) when is_integer(user_id), do: Members.member_user_id?(board_id, user_id)

  # The ONE mixed-owner rule (rule 2, RE491): a whole owner list names the agent or people,
  # never both — it states the complete set, so there is no signal which should win.
  @spec mixed_owners?([:agent | {:user, integer()}]) :: boolean()
  defp mixed_owners?(actors), do: :agent in actors and Enum.any?(actors, &match?({:user, _}, &1))

  defp owner_query(%Card{} = card, :agent) do
    from o in CardOwner, where: o.card_id == ^card.id and o.actor_type == ^:agent
  end

  defp owner_query(%Card{} = card, {:user, user_id}) do
    from o in CardOwner,
      where: o.card_id == ^card.id and o.actor_type == ^:user and o.user_id == ^user_id
  end

  defp reload_with_owners(%Card{} = card) do
    Card |> Repo.get!(card.id) |> Repo.preload(card_preloads())
  end

  # `inherited` is spawn_inheritance/2's target fields — put on the struct, never cast.
  defp insert_card(%Stage{} = stage, ref_number, attrs, inherited, actor) do
    # ADR 0003 — a card is born with the arrival status for its stage (RE375): a review lane
    # can't hold the schema default :ready. Set on the struct (status is never cast), so create
    # stays one insert with no :status_changed entry or push.
    status = Stage.arrival_status(%Card{}.status, stage.type)
    # RE504 — a card born in the terminal stage enters it now; done_at is never cast either.
    terminal? = stage.id == Boards.terminal_stage_id(stage.board_id)
    done_at = Card.done_at_after_stage_change(nil, false, terminal?, DateTime.utc_now())

    changeset =
      Card.changeset(
        struct!(
          %Card{
            board_id: stage.board_id,
            stage_id: stage.id,
            position: 0,
            ref_number: ref_number,
            status: status,
            done_at: done_at,
            created_by_user_id: requester_id(actor)
          },
          inherited
        ),
        attrs
      )

    case Repo.insert(changeset) do
      # RLY-1 item 5 — new cards land at the TOP of the stage. place_at/3 re-indexes
      # the whole stage to 1..n, shifting the existing cards down by one. Safe under
      # concurrency because create_card/3 already holds the board-row lock.
      {:ok, card} -> {:ok, place_at(card, stage, 0)}
      {:error, _changeset} = error -> error
    end
  end

  # RE500 — the requester is the creating user; an agent-created card has none.
  defp requester_id({:user, user_id}), do: user_id
  defp requester_id({:user, user_id, _opts}), do: user_id
  defp requester_id(:agent), do: nil

  # Title + optional public_description from a public submission (string- or atom-keyed).
  # A blank/whitespace public_description stores nil (matches the mockup's `formDesc.trim() || null`).
  defp public_idea_attrs(attrs) do
    %{
      "title" => attrs["title"] || attrs[:title],
      "public_description" => blank_to_nil(attrs["public_description"] || attrs[:public_description])
    }
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  # Stamp the public poster on the card programmatically (never cast — security rule for ids).
  defp stamp_poster(%Card{} = card, %User{} = user) do
    card
    |> Ecto.Changeset.change(posted_by_user_id: user.id)
    |> Repo.update()
  end
end
