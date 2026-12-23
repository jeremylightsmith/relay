defmodule Hamaca.Boards do
  @moduledoc """
  The Boards context: boards and their stages (the workflow pipeline).
  Cards arrive in MMF 03 (`Hamaca.Cards`).
  """

  use Boundary,
    deps: [
      Hamaca.Activity,
      Hamaca.Agents,
      Hamaca.Events,
      Hamaca.Flows,
      Hamaca.Moderation,
      Hamaca.Repo,
      Hamaca.Setup,
      Schemas
    ]

  import Ecto.Query

  alias Ecto.Changeset
  alias Hamaca.Activity
  alias Hamaca.Boards.Templates
  alias Hamaca.Events
  alias Hamaca.Flows
  alias Hamaca.Moderation
  alias Hamaca.Repo
  alias Hamaca.Setup
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.Membership
  alias Schemas.Release
  alias Schemas.Stage
  alias Schemas.User

  # {name, category, type} — AI-enabled is derived from the default flows seeded below (RE409).
  @seed_stages [
    {"Backlog", :unstarted, :queue},
    {"Next up", :unstarted, :queue},
    {"Spec", :planning, :planning},
    {"Plan", :planning, :planning},
    {"Code", :in_progress, :work},
    {"Review", :in_progress, :review},
    {"Deploy", :in_progress, :work},
    {"Done", :complete, :done}
  ]

  # Board-progression order is the schema's declaration order — defined once on the schema.
  @category_order Stage.categories()

  # The sub-lane closed set — defined once on the schema, usable in guards (RE385).
  @sublane_types Stage.sublane_types()

  @doc """
  An unvalidated changeset for a board's user-editable attributes.
  Drives the settings "Board name" form.
  """
  def change_board(%Board{} = board, attrs \\ %{}) do
    Board.changeset(board, attrs)
  end

  @doc """
  Updates a board's user-editable `name`, `slug`, card `key` and default `target_branch`
  (RE458) — never `owner_id`, whatever the caller passes. Validates slug format/uniqueness and the 2-letter key rule
  (in `Schemas.Board.changeset/2`). On success broadcasts `{:board_updated, board}` (MMF 18)
  so every open board retitles/redirects and re-renders its refs live. Returns
  `{:ok, board} | {:error, changeset}`.
  """
  def update_board(%Board{} = board, attrs) do
    board
    |> Board.changeset(Map.take(attrs, [:name, "name", :slug, "slug", :key, "key", :target_branch, "target_branch"]))
    |> Repo.update()
    |> broadcast_board_updated(board.id)
  end

  @doc """
  Updates a board's RLY-69 public settings (enable toggle + intake stage). Validates
  that `public_intake_stage_id`, when set, is a stage on this board. Broadcasts
  `{:board_updated, board}`. Owner-gated by its only caller (the settings LiveView).
  """
  def update_public_settings(%Board{} = board, attrs) do
    board
    |> Board.public_settings_changeset(attrs)
    |> validate_intake_stage(board)
    |> Repo.update()
    |> broadcast_board_updated(board.id)
  end

  @doc """
  The board behind a public URL: returns `{:ok, board}` **only when
  `public_enabled` is true**, `:error` otherwise (disabled or unknown slug). Stages
  are preloaded in hierarchical order (`order_stages/1`). Non-scoped — public visitors have no membership.
  """
  def get_public_board(slug) when is_binary(slug) do
    case Repo.one(
           from b in Board,
             where: b.slug == ^slug and b.public_enabled == true,
             preload: [stages: ^from(s in Stage, order_by: s.position)]
         ) do
      nil -> :error
      %Board{} = board -> {:ok, order_board_stages(board)}
    end
  end

  @doc """
  Marks `board` as the public example of template `slug` (RE444) — the only writer of
  `boards.example_template`. Returns `{:error, :unknown_template}` for a slug not in
  `Hamaca.Boards.Templates.slugs/0`, and `{:error, changeset}` when another board already holds
  the slug (unique index).
  """
  @spec mark_example(Board.t(), String.t()) :: {:ok, Board.t()} | {:error, :unknown_template | Changeset.t()}
  def mark_example(%Board{} = board, slug) when is_binary(slug) do
    if slug in Templates.slugs() do
      board
      |> Board.example_changeset(%{example_template: slug})
      |> Repo.update()
    else
      {:error, :unknown_template}
    end
  end

  @doc """
  The public example board for template `slug` (RE444): `{:ok, board}` with stages preloaded in
  hierarchical order, like `get_public_board/1`, or `:error` when no board is marked with it.
  Non-scoped — anyone may view an example board.
  """
  @spec get_example_board(String.t()) :: {:ok, Board.t()} | :error
  def get_example_board(slug) when is_binary(slug) do
    case Repo.one(
           from b in Board,
             where: b.example_template == ^slug,
             preload: [stages: ^from(s in Stage, order_by: s.position)]
         ) do
      nil -> :error
      %Board{} = board -> {:ok, order_board_stages(board)}
    end
  end

  @doc "The marked example boards (RE444) as `%{template_slug => board_name}`. Non-scoped."
  @spec example_boards() :: %{String.t() => String.t()}
  def example_boards do
    from(b in Board, where: not is_nil(b.example_template), select: {b.example_template, b.name})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The board's public-board cards: non-archived cards whose stage category is in
  `Stage.public_categories/0` (i.e. not Done/Complete), stage preloaded, ordered
  newest-first as a stable base. `HamacaWeb.PublicBoardLive` groups these by category
  and re-sorts each column by live vote count (so the sort lives with the counts, not
  here — keeps this query independent of `Hamaca.Votes`). Content moderation removed for
  everyone is left out (`Hamaca.Moderation.exclude_hidden_cards/1`, RE510): hidden cards and
  cards posted by a suspended user — and so are cards by a person the board owner blocked
  (`Hamaca.Moderation.exclude_blocked_posters/2`, RE523). `posted_by_user` is preloaded.
  """
  def list_public_cards(%Board{id: board_id}) do
    categories = Stage.public_categories()

    from(c in Card,
      join: s in assoc(c, :stage),
      where: c.board_id == ^board_id and is_nil(c.archived_at) and s.category in ^categories,
      order_by: [desc: c.inserted_at, desc: c.id],
      preload: [:posted_by_user, stage: s]
    )
    |> Moderation.exclude_hidden_cards()
    |> Moderation.exclude_blocked_posters(board_id)
    |> Repo.all()
  end

  @doc """
  Returns the user's board with `stages` preloaded in hierarchical order (`order_stages/1`),
  creating the board (unique slug derived from the user) and seeding the
  default 8-stage pipeline, the three story-map releases
  (`Schemas.Release.seed_names/0`), the `Spec:Review`/`Spec:Done`/`Plan:Done`
  sub-lanes, and the three disabled default flows on first call. Idempotent
  per user. Prefers the user's first active (non-archived) board.

  No request path calls this for a boardless user any more (RE470): `/board` sends them to
  the `/boards` first-run picker instead of seeding a board. It remains a seeding helper
  used by tests.
  """
  def get_or_create_default_board(%User{} = user) do
    board =
      case list_boards(user) do
        [board | _] -> board
        [] -> create_default_board!(user)
      end

    board
    |> Repo.preload(stages: from(s in Stage, order_by: s.position))
    |> order_board_stages()
  end

  @doc "The user's non-archived boards (member of), oldest first (stable inserted_at/id order)."
  def list_boards(%User{id: user_id}) do
    Repo.all(
      from b in Board,
        join: m in Membership,
        on: m.board_id == b.id,
        where: m.user_id == ^user_id and is_nil(b.archived_at),
        order_by: [asc: b.inserted_at, asc: b.id]
    )
  end

  @doc """
  Resolves a human's name for one of `user`'s boards (RE519) — the ONE board-name resolver, used
  by the MCP tools. Only `list_boards/1`'s boards are considered (member of, not archived), so a
  foreign board is indistinguishable from a missing one.

  Tiers, stopping at the first with any match: (1) key, case-insensitive — keys are not unique,
  so this tier can be ambiguous; (2) slug; (3) name, case-insensitive; (4) a case-insensitive
  substring of the name or slug. One match is `{:ok, board}`, several `{:error, {:ambiguous,
  matches}}`. No match, or a blank query, is `{:error, {:not_found, all_user_boards}}`.
  """
  @spec resolve_board(User.t(), String.t()) ::
          {:ok, Board.t()} | {:error, {:ambiguous, [Board.t()]}} | {:error, {:not_found, [Board.t()]}}
  def resolve_board(%User{} = user, query) when is_binary(query) do
    # board_members has no unique (board_id, user_id) index, so one board can come back twice.
    boards = user |> list_boards() |> Enum.uniq_by(& &1.id)
    needle = query |> String.trim() |> String.downcase()

    tiers = [
      &(String.downcase(&1.key) == needle),
      &(&1.slug == String.trim(query)),
      &(String.downcase(&1.name) == needle),
      &(String.contains?(String.downcase(&1.name), needle) or String.contains?(String.downcase(&1.slug), needle))
    ]

    matches =
      if needle == "",
        do: [],
        else: Enum.find_value(tiers, [], &non_empty(Enum.filter(boards, &1)))

    case matches do
      [board] -> {:ok, board}
      [] -> {:error, {:not_found, boards}}
      several -> {:error, {:ambiguous, several}}
    end
  end

  defp non_empty([]), do: nil
  defp non_empty(list), do: list

  @doc """
  The user's non-archived boards (same membership/archived filter as `list_boards/1`) in
  **display order** (RE395): starred boards first, then case-insensitive by name, board id as
  the tiebreak. Each row is `%{board: board, starred?: boolean, muted?: boolean}` — `muted?`
  (RE406) never affects the order. The web boards home and
  `GET /api/all/boards` read it (via `Hamaca.Cards.list_board_summaries/1`); `list_boards/1`
  keeps creation order because the default board depends on it.
  """
  @spec list_boards_for_display(User.t()) :: [%{board: Board.t(), starred?: boolean(), muted?: boolean()}]
  def list_boards_for_display(%User{id: user_id}) do
    from(b in Board,
      as: :board,
      join: m in Membership,
      on: m.board_id == b.id,
      where: m.user_id == ^user_id and is_nil(b.archived_at),
      order_by: [desc: m.starred],
      select: %{board: b, starred?: m.starred, muted?: m.muted}
    )
    |> order_by_name()
    |> Repo.all()
  end

  @doc """
  Sets (does not toggle) the user's personal star on the board with `slug` and returns the
  value set (RE395). Only the caller's own membership row changes. Archived boards are allowed.
  `{:error, :not_found}` when the user has no resolved membership on a board with that slug.
  """
  @spec set_starred(User.t(), String.t(), boolean()) :: {:ok, boolean()} | {:error, :not_found}
  def set_starred(%User{id: user_id}, slug, starred) when is_binary(slug) and is_boolean(starred) do
    query =
      from m in Membership,
        join: b in Board,
        on: b.id == m.board_id,
        where: m.user_id == ^user_id and b.slug == ^slug

    case Repo.update_all(query, set: [starred: starred]) do
      {0, _} -> {:error, :not_found}
      {_, _} -> {:ok, starred}
    end
  end

  @doc """
  Sets (does not toggle) the user's per-board mute on the board with `slug` and returns the
  value set (RE406). A muted member gets no APNs pushes for that board. Only the caller's own
  membership row changes, and the display order is unaffected. `{:error, :not_found}` when the
  user has no resolved membership on a board with that slug.
  """
  @spec set_muted(User.t(), String.t(), boolean()) :: {:ok, boolean()} | {:error, :not_found}
  def set_muted(%User{id: user_id}, slug, muted) when is_binary(slug) and is_boolean(muted) do
    query =
      from m in Membership,
        join: b in Board,
        on: b.id == m.board_id,
        where: m.user_id == ^user_id and b.slug == ^slug

    case Repo.update_all(query, set: [muted: muted]) do
      {0, _} -> {:error, :not_found}
      {_, _} -> {:ok, muted}
    end
  end

  @doc """
  Sets (does not toggle) the user's own switch for the daily email summary of new public-board
  ideas on the board with `slug` and returns the value set (RE533). Only the caller's own
  membership row changes. `{:error, :not_found}` when the user has no resolved membership on a
  board with that slug.
  """
  @spec set_idea_summary_email(User.t(), String.t(), boolean()) :: {:ok, boolean()} | {:error, :not_found}
  def set_idea_summary_email(%User{id: user_id}, slug, enabled) when is_binary(slug) and is_boolean(enabled) do
    query =
      from m in Membership,
        join: b in Board,
        on: b.id == m.board_id,
        where: m.user_id == ^user_id and b.slug == ^slug

    case Repo.update_all(query, set: [idea_summary_email: enabled]) do
      {0, _} -> {:error, :not_found}
      {_, _} -> {:ok, enabled}
    end
  end

  # The ONE name order (RE395): case-insensitive name, id as the stable tiebreak. Appends to a
  # query whose board binding is named `:board`, after any order it already has (stars first).
  defp order_by_name(query) do
    order_by(query, [board: b], asc: fragment("lower(?)", b.name), asc: b.id)
  end

  @doc """
  Membership-scoped board lookup by slug, with stages preloaded in hierarchical
  order (`order_stages/1`). Returns an archived board too (still loadable, read-only). nil when
  the user is not a member of a board with that slug.
  """
  def get_board(%User{id: user_id}, slug) when is_binary(slug) do
    from(b in Board,
      join: m in Membership,
      on: m.board_id == b.id,
      where: m.user_id == ^user_id and b.slug == ^slug,
      preload: [stages: ^from(s in Stage, order_by: s.position)]
    )
    |> Repo.one()
    |> order_board_stages()
  end

  @doc "Like get_board/2 but raises Ecto.NoResultsError (→ 404) when not found."
  def get_board!(%User{id: user_id}, slug) when is_binary(slug) do
    from(b in Board,
      join: m in Membership,
      on: m.board_id == b.id,
      where: m.user_id == ^user_id and b.slug == ^slug,
      preload: [stages: ^from(s in Stage, order_by: s.position)]
    )
    |> Repo.one!()
    |> order_board_stages()
  end

  @doc """
  Creates a board for `user`: validates `name`, derives a unique `slug` from the name, takes
  the `key` from `:key` when given (else derives it from the name via
  `Schemas.Board.key_from_name/1`, falling back to "RL"), sets `owner_id` programmatically, and
  seeds it — all in one transaction. A name or key `Schemas.Board.changeset/2` rejects is
  `{:error, changeset}`, inserting nothing.
  External callers pass a name (`%{name: ...}` / `%{"name" => ...}`) and, optionally, a
  `key` and a `template` slug (`:template` / `"template"`, one of `Hamaca.Boards.Templates.slugs/0`).

  - **No template** (absent or nil): the default 8-stage pipeline, the three story-map
    releases (`Schemas.Release.seed_names/0`), the `Spec:Review`/`Spec:Done`/`Plan:Done`
    sub-lanes, and the three disabled default flows.
  - **A template** (RE442): the template's stages, sub-lanes and WIP limits, the releases, the
    seeded agents plus the template's own, its flows (disabled; an invalid one raises and rolls
    the board back), and Review rejecting to Plan. No cards.
  - **An unknown slug**: `{:error, :unknown_template}`, inserting nothing.
  - **`copy_from`** (`:copy_from` / `"copy_from"`, a board slug; RE447) wins over `template`:
    a plain copy of that board — its main stages, sub-lanes, WIP limits and reject-to wiring
    (remapped to the new stages), the releases, its harnesses, agents and default agent
    (`Hamaca.Agents.copy_from!/2`), and its flows, disabled at v1. No cards, no public intake,
    and no link back: later edits to the source never reach the copy. The source must be one
    `get_board/2` resolves for `user` (a member board, archived or not); anything else is
    `{:error, :not_found}`, inserting nothing. The setup checklist starts with step 1 reading
    `copied from <source name>`.

  Returns the board with stages preloaded in hierarchical order (`order_stages/1`).
  """
  def create_board(%User{} = user, attrs) do
    case fetch_copy_source(user, attrs) do
      {:ok, %Board{} = source} -> insert_board(user, attrs, {:copy, source})
      :error -> {:error, :not_found}
      {:ok, nil} -> create_from_template(user, attrs)
    end
  end

  defp create_from_template(user, attrs) do
    case fetch_template(attrs) do
      {:ok, template} -> insert_board(user, attrs, template)
      :error -> {:error, :unknown_template}
    end
  end

  @doc """
  What `create_board/2` would answer for `attrs`, without inserting anything (RE472): the same
  attrs (`:name`, `:key`, `:template`, `:copy_from`, atom or string keys), resolved in the same
  order — copy source, then template, then `Schemas.Board.changeset/2`. `{:error, :not_found}`
  for a `copy_from` `user` can't resolve, `{:error, :unknown_template}` for an unknown template
  slug, `{:error, changeset}` (action `:insert`, so its errors render) for a name or key the
  changeset rejects, else `:ok`.
  """
  @spec validate_new_board(User.t(), map()) :: :ok | {:error, Changeset.t() | :unknown_template | :not_found}
  def validate_new_board(%User{} = user, attrs) do
    with {:ok, _source} <- user |> fetch_copy_source(attrs) |> or_error(:not_found),
         {:ok, _template} <- attrs |> fetch_template() |> or_error(:unknown_template),
         %Changeset{valid?: true} <- new_board_changeset(user, attrs) do
      :ok
    else
      %Changeset{} = changeset -> {:error, Map.put(changeset, :action, :insert)}
      {:error, _reason} = error -> error
    end
  end

  defp or_error(:error, reason), do: {:error, reason}
  defp or_error(ok, _reason), do: ok

  @doc """
  The newest board `user` owns (archived or not) whose name and card key are the ones
  `create_board/2` would have stored for `attrs` (`:name`/`:key` as typed — trimmed and
  normalized by `Schemas.Board.changeset/2`, the one place that rule lives), inserted at or after
  `since` — nil when there is none (RE472: a replayed Checkout return finds the board it already
  created instead of creating it twice).
  """
  @spec get_created_board(User.t(), %{name: String.t(), key: String.t()}, DateTime.t()) :: Board.t() | nil
  def get_created_board(%User{id: user_id} = user, attrs, %DateTime{} = since) do
    %{name: name, key: key} = new_board_identity(user, attrs)

    Repo.one(
      from(b in Board,
        where: b.owner_id == ^user_id and b.name == ^name and b.key == ^key and b.inserted_at >= ^since,
        order_by: [desc: b.inserted_at, desc: b.id],
        limit: 1
      )
    )
  end

  # `{:ok, nil}` when no `copy_from` is given; `:error` when it names no board `user` is a member of.
  defp fetch_copy_source(user, attrs) do
    case Map.get(attrs, :copy_from) || Map.get(attrs, "copy_from") do
      nil -> {:ok, nil}
      slug when is_binary(slug) -> if source = get_board(user, slug), do: {:ok, source}, else: :error
      _other -> :error
    end
  end

  @doc """
  The boards `user` can copy a new board from (RE447) — `list_boards/1`'s boards, in its order —
  each with its main-stage and flow counts and the `.claude/` files its flows name
  (`Hamaca.Flows.referenced_files/1`), which the template picker warns about.
  """
  @spec copy_sources(User.t()) :: [
          %{
            slug: String.t(),
            name: String.t(),
            key: String.t(),
            stages: non_neg_integer(),
            flows: non_neg_integer(),
            files: [Flows.referenced_file()]
          }
        ]
  def copy_sources(%User{} = user) do
    boards = list_boards(user)
    board_ids = Enum.map(boards, & &1.id)

    main_counts =
      Map.new(
        Repo.all(
          from s in Stage,
            where: s.board_id in ^board_ids and is_nil(s.parent_id),
            group_by: s.board_id,
            select: {s.board_id, count(s.id)}
        )
      )

    for board <- boards do
      flows = Flows.list_flows(board)

      %{
        slug: board.slug,
        name: board.name,
        key: board.key,
        stages: Map.get(main_counts, board.id, 0),
        flows: length(flows),
        files: Flows.referenced_files(flows)
      }
    end
  end

  @doc """
  `board`'s stages and flows in the shape of a template file's `"stages"` and `"flows"`
  (`docs/designs/templates/*.json`), JSON-ready — so a template can be pulled back from the
  example board built from it (`Hamaca.Release.example_template_parts/1`, `prod
  pull-demo-flows`). Main stages in board order with their sub-lane types; each flow's
  `Hamaca.Flows.Document` without `version` and `enabled`, which a template's flows never set, in
  board order of the stage it works in. Agents are not carried, and neither is a node's `llm`:
  every pulled node runs on the new board's default agent.
  """
  @spec template_parts(Board.t()) :: %{String.t() => [map()]}
  def template_parts(%Board{} = board) do
    %{
      "stages" =>
        for %Stage{parent_id: nil} = main <- list_stages(board) do
          %{
            "name" => main.name,
            "category" => Atom.to_string(main.category),
            "type" => Atom.to_string(main.type),
            "wip_limit" => main.wip_limit,
            "sublanes" => for(lane <- sublanes(main), do: Atom.to_string(lane.type))
          }
        end,
      "flows" =>
        for flow <- Enum.sort_by(Flows.list_flows(board), &{&1.stage.position, &1.key}) do
          doc = flow |> Flows.Document.encode() |> Map.drop(["version", "enabled"])
          Map.update!(doc, "nodes", fn nodes -> Enum.map(nodes, &Map.delete(&1, "llm")) end)
        end
    }
  end

  @doc "Every starter board template, in picker order (`Hamaca.Boards.Templates.all/0`)."
  @spec templates() :: [Templates.template()]
  def templates, do: Templates.all()

  @doc "The starter board templates \"New board\" offers, in picker order (`Hamaca.Boards.Templates.offered/0`)."
  @spec offered_templates() :: [Templates.template()]
  def offered_templates, do: Templates.offered()

  defp fetch_template(attrs) do
    case Map.get(attrs, :template) || Map.get(attrs, "template") do
      nil -> {:ok, nil}
      slug -> if template = Templates.get(slug), do: {:ok, template}, else: :error
    end
  end

  # The one new-board changeset — what `insert_board/3` inserts and `validate_new_board/2` checks.
  defp new_board_changeset(user, attrs) do
    name = fetch_name(attrs)

    Board.changeset(%Board{owner_id: user.id}, %{
      name: name,
      slug: Map.get(attrs, :slug) || unique_slug(slugify(name)),
      key: Map.get(attrs, :key) || derive_key(name)
    })
  end

  # The name and key `new_board_changeset/2` would store for `attrs` — the same changeset, given a
  # placeholder slug so no uniqueness lookup runs.
  defp new_board_identity(user, attrs) do
    changeset = new_board_changeset(user, Map.put(attrs, :slug, "pending"))
    %{name: Changeset.get_field(changeset, :name), key: Changeset.get_field(changeset, :key)}
  end

  defp insert_board(user, attrs, template) do
    changeset = new_board_changeset(user, attrs)

    Repo.transaction(fn ->
      case Repo.insert(changeset) do
        {:ok, board} ->
          seed_board!(board, template)
          insert_owner_membership!(board, user)
          start_setup!(board, template)

          board
          |> Repo.preload(stages: from(s in Stage, order_by: s.position))
          |> order_board_stages()

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  # RE443: only a template or copied board gets a setup checklist; the default path has none.
  defp start_setup!(_board, nil), do: :ok

  defp start_setup!(board, {:copy, source}),
    do: :ok = Setup.start(board, %{name: source.name, evidence: "copied from #{source.name}"})

  defp start_setup!(board, template), do: :ok = Setup.start(board, template)

  defp seed_board!(board, nil) do
    seed_stages!(board)
    seed_releases!(board)
    # RE433: the agents exist before the default flows, whose nodes name them in `llm`.
    :ok = Hamaca.Agents.ensure_seeded!(board)
    seed_lanes_and_flows!(board)
  end

  # RE447: the same order as a template. The source's agents are copied BEFORE
  # `ensure_seeded!/1`, which then adds only the seed harnesses the source lacked (seeding first
  # would collide on agent names); and they exist before the flows whose nodes name them in `llm`.
  defp seed_board!(board, {:copy, source}) do
    stage_ids = copy_stages!(board, source.stages)
    seed_releases!(board)
    :ok = Hamaca.Agents.copy_from!(board, source)
    :ok = Hamaca.Agents.ensure_seeded!(board)
    :ok = Flows.copy_board_flows!(board, Flows.list_flows(source), stage_ids)
  end

  # RE442: order matters — sub-lanes before releases (positions), agents before flows (their
  # nodes name the template's agents in `llm`, which `validate_llms/1` checks).
  defp seed_board!(board, template) do
    stages = seed_template_stages!(board, template.stages)
    seed_releases!(board)
    :ok = Hamaca.Agents.ensure_seeded!(board)
    seed_template_agents!(board, template.agents)
    :ok = Flows.seed_template_flows!(board, template.flows)
    seed_review_reject_to!(board, Map.fetch!(stages, "Plan"))
  end

  # Main stages at positions 1..N, then each stage's sub-lanes in stage order and sub-lane order.
  # Returns the main stages by name.
  defp seed_template_stages!(board, stages) do
    inserted =
      stages
      |> Enum.with_index(1)
      |> Enum.map(fn {stage, position} ->
        main =
          %Stage{board_id: board.id}
          |> Stage.changeset(%{
            name: stage.name,
            position: position,
            category: stage.category,
            type: stage.type,
            wip_limit: stage.wip_limit
          })
          |> Repo.insert!()

        {main, stage.sublanes}
      end)

    for {main, sublanes} <- inserted, lane <- sublanes, do: {:ok, _} = enable_lane(main, lane)

    Map.new(inserted, fn {main, _sublanes} -> {main.name, main} end)
  end

  # A board copy's stages (RE447): mains, then sub-lanes under their copied parents — inserted
  # directly, so they keep their own name, position and WIP limit (`enable_lane/2` would rename
  # them) — then reject-to remapped in a second pass, since it can point forward. Positions are
  # copied verbatim, so they stay unique. Returns `%{source_stage_id => copy_stage_id}`.
  defp copy_stages!(board, stages) do
    {mains, sublanes} = Enum.split_with(stages, &is_nil(&1.parent_id))
    ids = copy_stage_rows!(board, mains, %{})
    ids = copy_stage_rows!(board, sublanes, ids)

    for %Stage{reject_to_stage_id: reject_to} = stage <- stages, not is_nil(reject_to) do
      copy_id = Map.fetch!(ids, stage.id)
      Repo.update_all(from(s in Stage, where: s.id == ^copy_id), set: [reject_to_stage_id: Map.fetch!(ids, reject_to)])
    end

    ids
  end

  defp copy_stage_rows!(board, stages, ids) do
    Enum.reduce(stages, ids, fn stage, ids ->
      copy =
        %Stage{board_id: board.id, parent_id: stage.parent_id && Map.fetch!(ids, stage.parent_id)}
        |> Stage.changeset(
          Map.take(stage, [:name, :description, :position, :category, :type, :wip_limit, :collapsed_by_default])
        )
        |> Repo.insert!()

      Map.put(ids, stage.id, copy.id)
    end)
  end

  # A template agent runs on the board's harness with that key, on the first model of the
  # harness's seeded list — read from the inserted harness, never typed.
  defp seed_template_agents!(board, agents) do
    harnesses = Map.new(Hamaca.Agents.list_harnesses(board), &{&1.key, &1})

    for %{name: name, harness: key} <- agents do
      %{id: harness_id, models: [model | _]} = Map.fetch!(harnesses, key)
      {:ok, _} = Hamaca.Agents.create_agent(board, %{"name" => name, "harness_id" => harness_id, "model" => model})
    end
  end

  @doc "Archives a board (read-only). Broadcasts {:board_updated, board}."
  def archive_board(%Board{} = board) do
    board
    |> Changeset.change(archived_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update()
    |> broadcast_board_updated(board.id)
  end

  @doc "Clears a board's archived state. Broadcasts {:board_updated, board}."
  def unarchive_board(%Board{} = board) do
    board
    |> Changeset.change(archived_at: nil)
    |> Repo.update()
    |> broadcast_board_updated(board.id)
  end

  @doc """
  The stages a card may be **added** to: the board's top-level (`parent_id == nil`) stages, in
  `list_stages/1` order (RE520). The one definition of "where a card may be added" — substages
  (a stage's review / done lanes) are gates, not intake points (RLY-126 decision 2). Both
  `/api/all`'s create and the MCP `add_card` tool read it, via `get_intake_stage/2`.

  Not to be confused with `intake_stage/1` (singular): that is the *first* of these columns,
  where a card created from outside any column lands.
  """
  @spec intake_stages(Board.t()) :: [Stage.t()]
  def intake_stages(%Board{} = board) do
    board |> list_stages() |> Enum.filter(&is_nil(&1.parent_id))
  end

  @doc """
  The stage among `intake_stages/1` whose name equals `name` case-insensitively, ignoring
  surrounding whitespace (RE520). `{:error, :invalid_stage}` for an unknown name, a substage's
  name, or a non-binary.
  """
  @spec get_intake_stage(Board.t(), String.t() | term()) :: {:ok, Stage.t()} | {:error, :invalid_stage}
  def get_intake_stage(%Board{} = board, name) when is_binary(name) do
    wanted = name |> String.trim() |> String.downcase()

    case Enum.find(intake_stages(board), &(String.downcase(&1.name) == wanted)) do
      nil -> {:error, :invalid_stage}
      stage -> {:ok, stage}
    end
  end

  def get_intake_stage(%Board{}, _name), do: {:error, :invalid_stage}

  @doc "Returns the board's stages in hierarchical order (`order_stages/1`)."
  def list_stages(%Board{id: board_id}) do
    from(s in Stage, where: s.board_id == ^board_id, order_by: s.position)
    |> Repo.all()
    |> order_stages()
  end

  # The stage columns the scheduler snapshot reads — `top_level_done_stage_ids/1` matches
  # `parent_id` + `category`, `order_stages/1` reads `position` + `type`, and
  # `Hamaca.Flows.Shape.problems/2` words a broken shape with `name` (RE430).
  @scheduler_stage_fields [:id, :board_id, :name, :position, :parent_id, :wip_limit, :category, :type]

  @doc """
  The board's stages as narrow `%Stage{}` structs (only #{inspect(@scheduler_stage_fields)}
  loaded), in `list_stages/1` order — the lean read `Hamaca.Runs.Scheduler.Server.build_snapshot/2`
  assembles its `stages` from (RE402). Structs, not maps, so `top_level_done_stage_ids/1` still
  applies.
  """
  @spec list_scheduler_stages(integer()) :: [Stage.t()]
  def list_scheduler_stages(board_id) do
    from(s in Stage, where: s.board_id == ^board_id, select: struct(s, @scheduler_stage_fields))
    |> Repo.all()
    |> order_stages()
  end

  @doc "Orders an in-memory stage list hierarchically — see `Schemas.Stage.order_stages/1`."
  @spec order_stages([Stage.t()]) :: [Stage.t()]
  defdelegate order_stages(stages), to: Stage

  defp order_board_stages(nil), do: nil
  defp order_board_stages(%Board{} = board), do: %{board | stages: order_stages(board.stages)}

  @doc "Every non-archived board's id (non-scoped) — the scheduler bootstrap enumerates these."
  def list_board_ids do
    Repo.all(from b in Board, where: is_nil(b.archived_at), select: b.id)
  end

  @doc """
  Every board — archived included, regardless of membership — for the superadmin
  `/admin/boards` table (RE353), A–Z by name (case-insensitive, id tiebreak — RE395). Unscoped on
  purpose: the gate is the `/admin` route (`HamacaWeb.Auth.require_superadmin`), not this
  context. One query: `member_count` counts resolved memberships (`user_id` set — pending
  email invites excluded) and `card_count` counts non-archived cards, both via aggregate
  subqueries.
  """
  def list_all_boards_for_admin do
    member_counts =
      from m in Membership,
        where: not is_nil(m.user_id),
        group_by: m.board_id,
        select: %{board_id: m.board_id, n: count(m.id)}

    card_counts =
      from c in Card,
        where: is_nil(c.archived_at),
        group_by: c.board_id,
        select: %{board_id: c.board_id, n: count(c.id)}

    from(b in Board,
      as: :board,
      left_join: o in assoc(b, :owner),
      left_join: mc in subquery(member_counts),
      on: mc.board_id == b.id,
      left_join: cc in subquery(card_counts),
      on: cc.board_id == b.id,
      select: %{
        id: b.id,
        name: b.name,
        slug: b.slug,
        key: b.key,
        archived_at: b.archived_at,
        inserted_at: b.inserted_at,
        owner_email: o.email,
        member_count: coalesce(mc.n, 0),
        card_count: coalesce(cc.n, 0)
      }
    )
    |> order_by_name()
    |> Repo.all()
  end

  @doc """
  The ids of every board `user` is a (resolved) member of, archived boards included, as a
  MapSet. Unlike `list_boards/1` it keeps archived boards, since those are still loadable. The admin
  boards table uses it to link a name only where the superadmin already has access (RE353).
  """
  def member_board_ids(%User{id: user_id}) do
    from(m in Membership, where: m.user_id == ^user_id, select: m.board_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Returns the stage with `id` on `board`, or nil (board-scoped lookup)."
  def get_stage(%Board{id: board_id}, id) do
    Repo.get_by(Stage, id: id, board_id: board_id)
  end

  @doc """
  The board's terminal stage: the last top-level (`parent_id == nil`) stage by `position`
  from an in-memory `stages` list (almost always `type: :done`). `nil` for an empty list.
  A `:ready` card sitting here derives as Done (`Hamaca.Cards.done?/2`).
  """
  def terminal_stage(stages) when is_list(stages) do
    stages
    |> Enum.filter(&is_nil(&1.parent_id))
    |> Enum.sort_by(& &1.position)
    |> List.last()
  end

  @doc """
  The id of the board's terminal stage, read from the DB (RE504) — `terminal_stage/1` over the
  board's top-level stages, so "last by position" stays defined once. `nil` for a board with
  no stages. `Hamaca.Cards` stamps `cards.done_at` against it on every move and create.
  """
  @spec terminal_stage_id(integer()) :: integer() | nil
  def terminal_stage_id(board_id) when is_integer(board_id) do
    board_id |> main_stages() |> terminal_stage() |> stage_id()
  end

  defp stage_id(%Stage{id: id}), do: id
  defp stage_id(nil), do: nil

  @doc """
  The board's **intake column** — the first top-level (`parent_id == nil`) stage by `position`,
  whatever it is named. Where a card created from *outside* a column lands (RE262's story-map
  `＋`). The mirror of `terminal_stage/1`, and the one definition of that policy: "first by
  position" is the intake column by construction and cannot break on a board that renamed or
  deleted `Backlog`. `nil` for a board with no stages.
  """
  def intake_stage(%Board{id: board_id}) do
    Repo.one(
      from s in Stage,
        where: s.board_id == ^board_id and is_nil(s.parent_id),
        order_by: [asc: s.position, asc: s.id],
        limit: 1
    )
  end

  @doc """
  The ids of the board's **top-level** Done stages (`parent_id == nil`,
  `category == :complete`) from an in-memory `stages` list. Two callers: the API
  index drops the Done column by default with it (RLY-67), and the story map's
  `Hide complete` filter hides those stages' cards (RE276). A `:done` **sub-lane**
  (a child stage) is intentionally excluded from both — only a board's top-level
  complete columns count, not a done lane nested under an in-progress parent.

  Note this is **not** `Hamaca.Cards.done?/2` and must not be merged with it:
  `done?/2` is the terminal stage's `:ready` cards (it drives the card face's
  strikethrough); this is *every* top-level `:complete` stage whatever the card's
  status. Both are correct for their own job — do not add a third copy.
  """
  def top_level_done_stage_ids(stages) when is_list(stages) do
    for %Stage{parent_id: nil, category: :complete, id: id} <- stages, do: id
  end

  @doc """
  Enables a `:review` or `:done` sub-lane on `parent` (a main stage),
  creating the child stage with `type:` review/done.
  Idempotent.
  """
  def enable_lane(%Stage{parent_id: nil} = parent, lane) when lane in @sublane_types do
    case get_sublane(parent, lane) do
      %Stage{} = existing ->
        {:ok, existing}

      nil ->
        %Stage{board_id: parent.board_id, parent_id: parent.id}
        |> Stage.changeset(%{
          name: sublane_name(parent.name, lane),
          position: next_position(parent.board_id),
          category: parent.category,
          type: lane
        })
        |> Repo.insert()
        |> broadcast_stages_changed(parent.board_id)
    end
  end

  def enable_lane(%Stage{}, lane) when lane in @sublane_types, do: {:error, :not_a_main_stage}

  @doc """
  Disables `parent`'s `lane` sub-lane. Returns `{:ok, :disabled}` when the
  child is removed, `{:ok, :not_enabled}` when there is nothing to remove.
  Refuses — writing and broadcasting nothing — in this order: the lane holds
  a live (non-archived) card (`:not_empty`); it is the board's public intake stage
  (`:public_intake`). Flows are not consulted: a flow sits on a main stage, and its drop-off is
  worked out from board order (RE429). Render a refusal with `stage_refusal_message/1`.

  Archived cards never block: in the same transaction as the delete they are re-homed to
  `parent`, still archived, with a `:moved` entry attributed to `actor` (`:agent | {:user, id}`,
  default `:agent`) — see `delete_stage/2` (RE453).
  """
  @spec disable_lane(Stage.t(), :review | :done, :agent | {:user, integer()}) ::
          {:ok, :disabled | :not_enabled} | {:error, :not_empty | :public_intake}
  def disable_lane(%Stage{} = parent, lane, actor \\ :agent) when lane in @sublane_types do
    case get_sublane(parent, lane) do
      nil ->
        {:ok, :not_enabled}

      %Stage{} = child ->
        remove_lane(parent, child, actor)
    end
  end

  defp remove_lane(%Stage{} = parent, %Stage{} = child, actor) do
    with :ok <- refuse_live_card(child),
         :ok <- refuse_public_intake(parent.board_id, [child.id]) do
      fn ->
        rehome_archived_cards([child], parent, parent, actor)
        delete_or_rollback(child)
        :disabled
      end
      |> Repo.transaction()
      |> broadcast_stages_changed(parent.board_id)
    end
  end

  @doc "The stage's `:review`/`:done` children, ordered Review then Done."
  def sublanes(%Stage{} = parent) do
    from(s in Stage, where: s.parent_id == ^parent.id)
    |> Repo.all()
    |> Enum.sort_by(&Stage.sublane_rank(&1.type))
  end

  @doc """
  Updates a stage's editable configuration (name, description, type, WIP limit, reject_to).
  A changed `reject_to_stage_id` must be a main stage on the same board. AI-enabled is not a
  stage setting — it is derived from flows (`Hamaca.Flows.ai_stage_ids/1`, RE409).

  A stage holding a flow can't change to a type outside `Schemas.Stage.work_types/0`: that is
  `{:error, {:holds_flow, %{stage: name, flow: key}}}` with nothing written or broadcast (RE429 —
  a flow only works in a work stage; delete the flow first).

  Renaming a **main** stage cascades the new name to its Review/Done sub-lanes
  (`"<new name>:Review"` / `"<new name>:Done"`, RE385) in the same transaction — a substage's
  name is its API identifier, so it must never drift from its parent. Nothing else cascades,
  and renaming a sub-lane directly touches no other stage. Any failure rolls the whole write
  back and returns `{:error, changeset}`. Broadcasts `{:stages_changed, board_id}` once on success.
  """
  def update_stage(%Stage{} = stage, attrs) do
    changeset =
      stage
      |> Stage.changeset(attrs)
      |> validate_reject_to_stage(stage)

    with :ok <- refuse_retype_holding_flow(stage, Changeset.get_change(changeset, :type)) do
      write_stage(stage, changeset)
    end
  end

  defp refuse_retype_holding_flow(_stage, nil), do: :ok

  defp refuse_retype_holding_flow(%Stage{} = stage, type) do
    flow = if type in Stage.work_types(), do: nil, else: Flows.stage_flow(stage)

    if flow, do: {:error, {:holds_flow, %{stage: stage.name, flow: flow.key}}}, else: :ok
  end

  defp write_stage(stage, changeset) do
    new_name = Changeset.get_change(changeset, :name)

    if is_nil(stage.parent_id) and is_binary(new_name) do
      changeset
      |> rename_with_sublanes(new_name)
      |> broadcast_stages_changed(stage.board_id)
    else
      changeset
      |> Repo.update()
      |> broadcast_stages_changed(stage.board_id)
    end
  end

  defp rename_with_sublanes(changeset, new_name) do
    Repo.transaction(fn ->
      case Repo.update(changeset) do
        {:ok, updated} ->
          updated |> sublanes() |> Enum.each(&rename_sublane!(&1, new_name))
          updated

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  defp rename_sublane!(%Stage{} = sublane, parent_name) do
    sublane
    |> Stage.changeset(%{name: sublane_name(parent_name, sublane.type)})
    |> Repo.update!()
  end

  @doc """
  The next main stage after `stage` in board order (position), or nil
  when `stage` is the board's last main stage. Sub-lane children are
  never "next" — MMF 13's approve routing advances through this.
  """
  def next_main_stage(%Stage{parent_id: nil} = stage) do
    stage.board_id
    |> main_stages()
    |> Enum.drop_while(&(&1.id != stage.id))
    |> Enum.at(1)
  end

  @doc """
  The nearest main stage strictly before `stage` in board order, or nil when `stage` is the
  board's first main stage. The default reject target for a card in a review-type stage.
  """
  def previous_main_stage(%Stage{parent_id: nil} = stage) do
    stage.board_id
    |> main_stages()
    |> Enum.take_while(&(&1.id != stage.id))
    |> List.last()
  end

  @doc "The parent main stage's `:done` substage, or nil when it has none."
  def done_sublane(%Stage{parent_id: nil} = parent), do: get_sublane(parent, :done)

  @doc """
  Moves `stage` one step up or down among the board's main stages (`:up` =
  toward position 1), inside a transaction. With a same-category neighbour
  in the move direction the two stages swap positions (categories are
  untouched). When the stage is already first/last in its category it
  crosses one-directionally into the adjacent category in `@category_order`
  — adopting that category even when it is empty, landing at its edge (top
  when moving down, bottom when moving up) — and no other stage's category
  or relative order changes. Already in the first category moving up (or
  the last moving down) it is a no-op: `{:ok, stage}`, no broadcast.
  """
  def reorder_stage(%Stage{parent_id: nil} = stage, direction) when direction in [:up, :down] do
    mains = main_stages(stage.board_id)
    index = Enum.find_index(mains, &(&1.id == stage.id))
    stage = Enum.at(mains, index)
    neighbor_index = if direction == :up, do: index - 1, else: index + 1
    neighbor = fetch_neighbor(mains, neighbor_index)

    if neighbor && neighbor.category == stage.category do
      mains
      |> List.replace_at(index, neighbor)
      |> List.replace_at(neighbor_index, stage)
      |> persist_order(stage, stage.category)
    else
      cross_category(mains, stage, direction)
    end
  end

  # The default name of a stage the user adds without naming it — Settings "+ Add" and the
  # "Add a stage after …" shape fix (RE432).
  @new_stage_name "New stage"

  @doc """
  Creates a main stage.

  With a category atom (Settings "+ Add"): appends a stage named "New stage" with the
  category's default type at the end of `category` — an empty category appends right after
  every earlier category's stages.

  With an attrs map (atom keys — `:name`, `:category`, `:type`, `:description`,
  `:wip_limit`, `:collapsed_by_default`, plus optionally ONE of `:before` /
  `:after` naming an anchor `%Stage{}`; unknown keys are ignored): an anchored stage lands
  directly before/after the anchor and adopts its category (a different `:category` is a
  changeset error); without an anchor `:category` is required and the stage is appended as
  above. `:type` defaults to the category's default type. An anchor that is not a main stage
  on this board is `{:error, :invalid_anchor}`.

  Errors insert nothing and broadcast nothing; success broadcasts `{:stages_changed, board_id}`.
  """
  def create_stage(%Board{} = board, category) when category in @category_order do
    create_stage(board, %{name: @new_stage_name, category: category})
  end

  def create_stage(%Board{id: board_id}, attrs) when is_map(attrs) do
    with {:ok, anchor} <- create_anchor(board_id, attrs) do
      changeset = new_stage_changeset(board_id, attrs, anchor)

      if changeset.valid? do
        board_id
        |> insert_stage_at(changeset, anchor)
        |> broadcast_stages_changed(board_id)
      else
        {:error, changeset}
      end
    end
  end

  @doc """
  Applies one structured `Hamaca.Flows.Shape` fix to `board` (RE432) through the existing stage
  paths, so success broadcasts `{:stages_changed, board_id}` like any other stage edit:

    * `:enable_lane` — turns on `lane` of the main stage `stage_id` on this board (`enable_lane/2`);
    * `:insert_queue_stage` — creates a `:queue` stage named `name` directly before `before_stage_id`;
    * `:add_stage_after` — creates a "New stage" directly after `stage_id`.

  A stage id that is not a main stage on this board is `{:error, :invalid_anchor}`; nothing is
  written. Render a refusal with `stage_refusal_message/1`.
  """
  @spec apply_shape_fix(Board.t(), Hamaca.Flows.Shape.fix()) ::
          {:ok, Stage.t()} | {:error, :invalid_anchor | :not_a_main_stage | Changeset.t()}
  def apply_shape_fix(%Board{id: board_id}, %{action: :enable_lane, stage_id: stage_id, lane: lane}) do
    case Repo.one(from s in Stage, where: s.id == ^stage_id and s.board_id == ^board_id and is_nil(s.parent_id)) do
      nil -> {:error, :invalid_anchor}
      stage -> enable_lane(stage, lane)
    end
  end

  def apply_shape_fix(%Board{} = board, %{action: :insert_queue_stage, before_stage_id: stage_id, name: name}) do
    create_stage(board, %{name: name, type: :queue, before: %Stage{id: stage_id}})
  end

  def apply_shape_fix(%Board{} = board, %{action: :add_stage_after, stage_id: stage_id}) do
    create_stage(board, %{name: @new_stage_name, after: %Stage{id: stage_id}})
  end

  @new_stage_fields [:name, :category, :type, :description, :wip_limit, :collapsed_by_default]

  defp create_anchor(board_id, attrs) do
    case {Map.get(attrs, :before), Map.get(attrs, :after)} do
      {nil, nil} -> {:ok, nil}
      {%Stage{} = anchor, nil} -> fetch_anchor(board_id, anchor, :before)
      {nil, %Stage{} = anchor} -> fetch_anchor(board_id, anchor, :after)
      _other -> {:error, :invalid_anchor}
    end
  end

  # Reloads the anchor so its position is current; it must be a main stage on `board_id`.
  defp fetch_anchor(board_id, %Stage{id: id}, side) do
    case Repo.one(from s in Stage, where: s.id == ^id and s.board_id == ^board_id and is_nil(s.parent_id)) do
      nil -> {:error, :invalid_anchor}
      anchor -> {:ok, {side, anchor}}
    end
  end

  # `position: 0` is a placeholder satisfying validate_required; the real position is
  # computed inside the insert transaction. The category is compared AFTER casting, so a
  # string "planning" matches an anchor's `:planning`.
  defp new_stage_changeset(board_id, attrs, anchor) do
    stage = %Stage{board_id: board_id, position: 0}
    fields = Map.take(attrs, @new_stage_fields)
    given = stage |> Changeset.cast(fields, [:category]) |> Changeset.get_field(:category)
    category = given || anchor_category(anchor)

    fields =
      fields
      |> Map.put_new(:category, category)
      |> put_default_type(category)

    stage
    |> Stage.changeset(fields)
    |> validate_anchor_category(given, anchor)
  end

  defp anchor_category(nil), do: nil
  defp anchor_category({_side, %Stage{category: category}}), do: category

  defp put_default_type(fields, category) when category in @category_order do
    if is_nil(fields[:type]), do: Map.put(fields, :type, Stage.default_type(category)), else: fields
  end

  defp put_default_type(fields, _category), do: fields

  defp validate_anchor_category(changeset, given, {_side, %Stage{category: category}})
       when not is_nil(given) and given != category,
       do: Changeset.add_error(changeset, :category, "must match the anchor stage's category")

  defp validate_anchor_category(changeset, _given, _anchor), do: changeset

  defp insert_stage_at(board_id, changeset, anchor) do
    Repo.transaction(fn ->
      position = new_stage_position(board_id, Changeset.get_field(changeset, :category), anchor)
      shift_positions_from(board_id, position)

      case changeset |> Changeset.put_change(:position, position) |> Repo.insert() do
        {:ok, stage} -> stage
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp new_stage_position(board_id, category, nil), do: append_position(board_id, category)
  defp new_stage_position(_board_id, _category, {:before, anchor}), do: anchor.position
  defp new_stage_position(_board_id, _category, {:after, anchor}), do: anchor.position + 1

  @doc """
  Moves main stage `stage` directly before/after `anchor` (another main stage on the same
  board), adopting the anchor's category — only the moved stage's category changes, never its
  `type` (as `reorder_stage/2` crossing a category). Positions are renumbered 1..n.
  Already in place (same order, same category) → `{:ok, stage}`, no write, no broadcast.
  A bad anchor is `{:error, :invalid_anchor}`; a substage is `{:error, :not_a_main_stage}`.
  """
  def place_stage(%Stage{parent_id: parent_id}, _placement) when not is_nil(parent_id), do: {:error, :not_a_main_stage}

  def place_stage(%Stage{} = stage, [{side, %Stage{id: anchor_id}}]) when side in [:before, :after] do
    mains = main_stages(stage.board_id)
    current = Enum.find(mains, &(&1.id == stage.id))
    anchor = anchor_id != stage.id && Enum.find(mains, &(&1.id == anchor_id))

    if current && anchor do
      rest = Enum.reject(mains, &(&1.id == current.id))
      index = Enum.find_index(rest, &(&1.id == anchor.id)) + if(side == :after, do: 1, else: 0)
      ordered = List.insert_at(rest, index, current)

      if Enum.map(ordered, & &1.id) == Enum.map(mains, & &1.id) and anchor.category == current.category do
        {:ok, stage}
      else
        persist_order(ordered, current, anchor.category)
      end
    else
      {:error, :invalid_anchor}
    end
  end

  def place_stage(%Stage{}, _placement), do: {:error, :invalid_anchor}

  @doc """
  Deletes a main stage; its Review/Done children cascade via the `parent_id` FK, and so does the
  flow on it, enabled or not (`flows.stage_id on_delete: :delete_all`, RE429) — its runs keep
  their `flow_key` while `flow_id` is nilified. Another stage's reject-to pointing here is
  nilified by its FK. Refuses — writing and broadcasting nothing — in this order:

    1. the board's only main stage → `:last_stage`;
    2. the stage or a substage holds live (non-archived) cards → `{:not_empty, %{live: n}}`;
    3. the stage or a substage is the board's public intake stage → `:public_intake`.

  Archived cards never block (RE453). Once every refusal has passed, the archived cards in the
  stage and its substages are **re-homed** in the same transaction as the delete — to the
  nearest surviving main stage before it in board order (the one after it when it is first).
  Each stays archived, takes `Schemas.Stage.arrival_status/2` for the target's type, is appended
  after the target's highest card position, and gets one `:moved` entry attributed to `actor`
  (`:agent | {:user, id}`, default `:agent`) — announced by nothing but the one
  `{:stages_changed, board_id}` after the commit.

  A substage is `{:error, :not_a_main_stage}` (only `disable_lane/3` removes one). Render a
  refusal with `stage_refusal_message/1`.
  """
  @spec delete_stage(Stage.t(), :agent | {:user, integer()}) ::
          {:ok, Stage.t()}
          | {:error, :last_stage | {:not_empty, %{live: pos_integer()}} | :public_intake | :not_a_main_stage}
  def delete_stage(stage, actor \\ :agent)

  def delete_stage(%Stage{parent_id: nil} = stage, actor) do
    lanes = sublanes(stage)
    ids = [stage.id | Enum.map(lanes, & &1.id)]

    with :ok <- refuse_last_stage(stage),
         :ok <- refuse_live_cards(ids),
         :ok <- refuse_public_intake(stage.board_id, ids) do
      target = rehome_target(stage)

      fn ->
        rehome_archived_cards([stage | lanes], stage, target, actor)
        delete_or_rollback(stage)
      end
      |> Repo.transaction()
      |> broadcast_stages_changed(stage.board_id)
    end
  end

  def delete_stage(%Stage{}, _actor), do: {:error, :not_a_main_stage}

  @doc """
  The ONE human sentence for every stage refusal `create_stage/2`, `place_stage/2`,
  `update_stage/2`, `delete_stage/2`, `enable_lane/2` and `disable_lane/3` return — rendered by both Board
  Settings and the REST API (the `Hamaca.Cards.dependency_error_message/1` precedent).
  """
  def stage_refusal_message(:last_stage), do: "A board needs at least one stage."

  def stage_refusal_message({:not_empty, %{live: live}}),
    do: "That stage still holds #{live} card(s) — move them out first."

  def stage_refusal_message(:not_empty), do: "That lane still has cards — move them out first."

  def stage_refusal_message({:holds_flow, %{stage: stage, flow: key}}),
    do: "Stage #{stage} holds flow `#{key}` — delete the flow first."

  def stage_refusal_message(:public_intake),
    do: "This is the public intake stage — pick another in Public settings first."

  def stage_refusal_message(:invalid_anchor), do: "before/after must name another main stage on this board."

  def stage_refusal_message(:not_a_main_stage),
    do: "That is a substage — address its main stage instead (substages follow their parent)."

  defp refuse_last_stage(%Stage{board_id: board_id}) do
    if length(main_stages(board_id)) == 1, do: {:error, :last_stage}, else: :ok
  end

  defp refuse_live_cards(stage_ids) do
    live = Repo.aggregate(from(c in Card, where: c.stage_id in ^stage_ids and is_nil(c.archived_at)), :count)

    if live > 0, do: {:error, {:not_empty, %{live: live}}}, else: :ok
  end

  defp refuse_live_card(%Stage{id: id}) do
    if Repo.exists?(from c in Card, where: c.stage_id == ^id and is_nil(c.archived_at)),
      do: {:error, :not_empty},
      else: :ok
  end

  # RE453 — where a deleted main stage's archived cards go: the nearest surviving main stage
  # before it in board order, else the one after it (`:last_stage` guarantees one exists).
  defp rehome_target(%Stage{} = stage) do
    {before, [_deleted | after_it]} = stage.board_id |> main_stages() |> Enum.split_while(&(&1.id != stage.id))
    List.last(before) || hd(after_it)
  end

  # RE453 — moves the archived cards in `from_stages` (all under the main stage `top`) to
  # `target`, inside the caller's transaction and before the stage DELETE (the `cards.stage_id`
  # FK cascades). Positions append after the target's highest, archived included, in their old
  # order; the status takes the one arrival rule; each card gets one `:moved` entry, unbroadcast
  # — the caller's single `{:stages_changed, _}` is the only announcement. Display names are
  # resolved here, while the stage rows still exist.
  defp rehome_archived_cards(from_stages, %Stage{} = top, %Stage{} = target, actor) do
    from_names = Map.new(from_stages, &{&1.id, stage_display_name(&1, top)})
    to_name = stage_display_name(target)
    from_ids = Map.keys(from_names)

    base = Repo.one(from c in Card, where: c.stage_id == ^target.id, select: max(c.position)) || 0

    # RE504 — this runs BEFORE the stage DELETE, so "now terminal" is the terminal stage among
    # the main stages that survive it: deleting the terminal stage makes its rehome target the
    # new terminal.
    mains = main_stages(target.board_id)
    terminal_before_id = mains |> terminal_stage() |> stage_id()
    now_terminal? = target.id == mains |> Enum.reject(&(&1.id in from_ids)) |> terminal_stage() |> stage_id()
    now = DateTime.utc_now()

    from(c in Card, where: c.stage_id in ^from_ids and not is_nil(c.archived_at), order_by: [c.position, c.id])
    |> Repo.all()
    |> Enum.with_index(base + 1)
    |> Enum.each(fn {card, position} ->
      card
      |> Changeset.change(
        stage_id: target.id,
        position: position,
        status: Stage.arrival_status(card.status, target.type),
        done_at:
          Card.done_at_after_stage_change(
            card.done_at,
            card.stage_id == terminal_before_id,
            now_terminal?,
            now
          )
      )
      |> Repo.update()
      |> ok_or_rollback()
      |> Activity.log(
        %{
          type: :moved,
          actor: actor,
          meta: %{
            "from_stage" => Map.fetch!(from_names, card.stage_id),
            "to_stage" => to_name,
            "from_stage_id" => card.stage_id,
            "to_stage_id" => target.id
          }
        },
        broadcast: false
      )
      |> ok_or_rollback()
    end)
  end

  defp delete_or_rollback(%Stage{} = stage), do: stage |> Repo.delete() |> ok_or_rollback()

  defp ok_or_rollback({:ok, value}), do: value
  defp ok_or_rollback({:error, reason}), do: Repo.rollback(reason)

  defp refuse_public_intake(board_id, stage_ids) do
    if Repo.exists?(from b in Board, where: b.id == ^board_id and b.public_intake_stage_id in ^stage_ids),
      do: {:error, :public_intake},
      else: :ok
  end

  @doc """
  The **top-level** stage `stage` belongs to: itself for a main-lane
  stage, its parent for a sub-lane child (loading the parent).

  This is what the native inbox groups by (RLY-156) — a card sitting in
  `Code · Review` files under `Code`, taking `Code`'s name and type, not
  the sub-lane's `:review`.
  """
  def top_level_stage(%Stage{parent_id: nil} = stage), do: stage
  def top_level_stage(%Stage{parent_id: parent_id}), do: Repo.get!(Stage, parent_id)

  @doc """
  The human-facing label for `stage`: its own `name` for a main-lane
  stage, or `"<parent name> · Review|Done"` for a sub-lane child (loading
  the parent). Guards the same composite-name leak (`enable_lane/2`
  builds the child's internal `name` as `"Code:Review"`) that the
  drawer's move menu already sanitizes — route any other display of a
  stage name (e.g. the `:moved` activity phrase) through this instead of
  the raw `Stage.name`.

  Pass an already-resolved [`top_level_stage/1`](`top_level_stage/1`) as the second
  argument when you need both — `HamacaWeb.Api.FeedJSON` renders the display name and
  the grouping stage from one lookup rather than two.
  """
  def stage_display_name(%Stage{} = stage), do: stage_display_name(stage, top_level_stage(stage))

  def stage_display_name(%Stage{parent_id: nil} = stage, %Stage{}), do: stage.name

  def stage_display_name(%Stage{type: type}, %Stage{} = top), do: "#{top.name} · #{Stage.lane_word(type)}"

  defp get_sublane(%Stage{} = parent, lane) do
    Repo.get_by(Stage, parent_id: parent.id, type: lane)
  end

  @position_park_offset 1_000_000

  defp main_stages(board_id) do
    Repo.all(from s in Stage, where: s.board_id == ^board_id and is_nil(s.parent_id), order_by: s.position)
  end

  defp fetch_neighbor(_list, index) when index < 0, do: nil
  defp fetch_neighbor(list, index), do: Enum.at(list, index)

  # The stage is first/last in its category: it alone adopts the adjacent
  # category in @category_order (even an empty one — never skipping past
  # it). Because a category's stages are contiguous in position order,
  # landing at the adjacent category's near edge (top going down, bottom
  # going up) keeps the flat board order unchanged — only the moved
  # stage's category changes. No adjacent category -> silent no-op.
  defp cross_category(mains, stage, direction) do
    category_index = Enum.find_index(@category_order, &(&1 == stage.category))
    adjacent_index = if direction == :up, do: category_index - 1, else: category_index + 1

    case fetch_neighbor(@category_order, adjacent_index) do
      nil -> {:ok, stage}
      category -> persist_order(mains, stage, category)
    end
  end

  # Persists `ordered_mains` as the board's main-stage order, renumbering
  # positions 1..n and setting `category` on `moved` alone. The whole block
  # is parked out of range first so no renumbering step collides with the
  # stages_board_id_position_index unique index (sub-lane children always
  # sit above every main-stage position, so 1..n stays free and children
  # are untouched). Returns the broadcast-wrapped moved stage.
  defp persist_order(ordered_mains, %Stage{} = moved, category) do
    {:ok, updated} =
      Repo.transaction(fn ->
        ids = Enum.map(ordered_mains, & &1.id)
        parked = from s in Stage, where: s.id in ^ids
        Repo.update_all(parked, inc: [position: @position_park_offset])

        ordered_mains
        |> Enum.with_index(1)
        |> Enum.map(fn {stage, position} -> renumber!(stage, position, moved.id, category) end)
        |> Enum.find(&(&1.id == moved.id))
      end)

    broadcast_stages_changed({:ok, updated}, updated.board_id)
  end

  # `position` is force-changed: a stage's final position often equals its
  # stale in-memory one (cross-category moves keep the flat order), yet the
  # parked row still needs writing back to its real position.
  defp renumber!(stage, position, moved_id, category) do
    attrs = if stage.id == moved_id, do: %{category: category}, else: %{}

    stage
    |> Stage.changeset(attrs)
    |> Changeset.force_change(:position, position)
    |> Repo.update!()
  end

  # Position right after the category's last main stage; an empty category
  # appends after every earlier category's stages (or at 1 on an empty board).
  defp append_position(board_id, category) do
    allowed = Enum.take_while(@category_order, &(&1 != category)) ++ [category]

    last =
      board_id
      |> main_stages()
      |> Enum.filter(&(&1.category in allowed))
      |> List.last()

    if last, do: last.position + 1, else: 1
  end

  # Frees `position` by shifting every stage at or after it up by one — in
  # two passes (way out of range, then back down to original + 1) because
  # a single `position + 1` update can transiently collide on the unique
  # index depending on row order.
  defp shift_positions_from(board_id, position) do
    tail = from s in Stage, where: s.board_id == ^board_id and s.position >= ^position
    Repo.update_all(tail, inc: [position: @position_park_offset])

    parked = from s in Stage, where: s.board_id == ^board_id and s.position >= ^@position_park_offset
    Repo.update_all(parked, inc: [position: -(@position_park_offset - 1)])
  end

  # MMF 18: stage config changed — coarse event, receivers refetch stages.
  defp broadcast_stages_changed({:ok, _value} = result, board_id) do
    Events.broadcast(board_id, {:stages_changed, board_id})
    result
  end

  defp broadcast_stages_changed({:error, _reason} = result, _board_id), do: result

  # MMF 18: a board's name changed — carries the fresh board so subscribers
  # can retitle without a reload.
  defp broadcast_board_updated({:ok, board} = result, board_id) do
    Events.broadcast(board_id, {:board_updated, board})
    result
  end

  defp broadcast_board_updated({:error, _changeset} = result, _board_id), do: result

  defp validate_intake_stage(changeset, %Board{id: board_id}) do
    case Changeset.get_change(changeset, :public_intake_stage_id) do
      nil ->
        changeset

      stage_id ->
        if Repo.exists?(from s in Stage, where: s.id == ^stage_id and s.board_id == ^board_id) do
          changeset
        else
          Changeset.add_error(changeset, :public_intake_stage_id, "must be a stage on this board")
        end
    end
  end

  # RE344 — mirrors validate_intake_stage/2: a review's reject target must be a MAIN stage on
  # the stage's own board. Clearing it (nil) is not a change to validate.
  defp validate_reject_to_stage(changeset, %Stage{board_id: board_id}) do
    case Changeset.get_change(changeset, :reject_to_stage_id) do
      nil ->
        changeset

      target_id ->
        if Repo.exists?(from s in Stage, where: s.id == ^target_id and s.board_id == ^board_id and is_nil(s.parent_id)) do
          changeset
        else
          Changeset.add_error(changeset, :reject_to_stage_id, "must be a main stage on this board")
        end
    end
  end

  # The one place a sub-lane's composite name is built (RE385) — enable_lane/2 and the
  # update_stage/2 rename cascade both go through it.
  defp sublane_name(parent_name, lane), do: "#{parent_name}:#{Stage.lane_word(lane)}"

  defp next_position(board_id) do
    (Repo.one(from s in Stage, where: s.board_id == ^board_id, select: max(s.position)) || 0) + 1
  end

  defp create_default_board!(user) do
    {:ok, board} =
      create_board(user, %{
        name: "My board",
        slug: unique_slug(slugify(user_source(user)))
      })

    board
  end

  # RLY-32: the board creator is its first member. Owner-scoping is gone —
  # this membership is what grants the creator access via list_boards/get_board.
  defp insert_owner_membership!(board, user) do
    %Membership{board_id: board.id, user_id: user.id}
    |> Membership.changeset(%{email: user.email})
    |> Repo.insert!()
  end

  defp seed_stages!(board) do
    @seed_stages
    |> Enum.with_index(1)
    |> Enum.each(fn {{name, category, type}, position} ->
      %Stage{board_id: board.id}
      |> Stage.changeset(%{name: name, position: position, category: category, type: type})
      |> Repo.insert!()
    end)
  end

  # RE265: every board opens the story map with the three swimlanes. Names and order come from
  # `Schemas.Release.seed_names/0` — the one definition. This lives here rather than in
  # `Hamaca.StoryMap` because `Hamaca.StoryMap` depends on `Hamaca.Cards`, which depends on
  # `Hamaca.Boards`; a `Boards -> StoryMap` edge would close a boundary cycle. Existing boards
  # are reached by the `backfill_story_map_releases` migration instead.
  defp seed_releases!(board) do
    Release.seed_names()
    |> Enum.with_index(1)
    |> Enum.each(fn {name, position} ->
      %Release{board_id: board.id}
      |> Release.changeset(%{name: name, position: position})
      |> Repo.insert!()
    end)
  end

  # RLY-131: every new board enables the Spec:Review, Spec:Done and Plan:Done sub-lanes (in
  # this order — they take positions 9–11) before seeding the disabled default flows onto
  # Spec, Plan and Code; their pickup and drop-off are worked out from this order (RE429).
  defp seed_lanes_and_flows!(board) do
    spec = Repo.get_by!(Stage, board_id: board.id, name: "Spec")
    plan = Repo.get_by!(Stage, board_id: board.id, name: "Plan")
    {:ok, _} = enable_lane(spec, :review)
    {:ok, _} = enable_lane(spec, :done)
    {:ok, _} = enable_lane(plan, :done)
    seed_review_reject_to!(board, plan)
    Flows.seed_default_flows!(board)
  end

  # RLY-216: a code reject routes to Review's reject_to; point it at Plan so a fresh
  # board re-plans on reject out of the box. Default Review has no reject_to, which would
  # route the reject to the previous main stage (Code) and re-run code instead of re-planning.
  # New boards only; existing boards keep whatever they configured (no data migration — YAGNI).
  defp seed_review_reject_to!(board, plan) do
    review = Repo.get_by!(Stage, board_id: board.id, name: "Review")
    {:ok, _} = update_stage(review, %{reject_to_stage_id: plan.id})
  end

  defp fetch_name(attrs), do: attrs[:name] || attrs["name"] || ""

  # Card-ref key: `Board.key_from_name/1` (the first two A–Z letters of the name, uppercased);
  # falls back to "RL" when the name yields fewer than two letters. Refs resolve per-board, so a
  # shared key is harmless.
  defp derive_key(name) do
    case Board.key_from_name(name) do
      <<_::binary-size(2)>> = key -> key
      _ -> "RL"
    end
  end

  defp user_source(user), do: user.name || user.email |> String.split("@") |> hd()

  defp slugify(source) do
    case source |> to_string() |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-") do
      "" -> "board"
      base -> base
    end
  end

  defp unique_slug(base) do
    if slug_taken?(base), do: suffixed_slug(base, 2), else: base
  end

  defp suffixed_slug(base, n) do
    candidate = "#{base}-#{n}"
    if slug_taken?(candidate), do: suffixed_slug(base, n + 1), else: candidate
  end

  defp slug_taken?(slug), do: Repo.exists?(from(b in Board, where: b.slug == ^slug))
end
