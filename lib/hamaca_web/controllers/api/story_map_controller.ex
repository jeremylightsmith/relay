defmodule HamacaWeb.Api.StoryMapController do
  @moduledoc """
  A board's story map over REST (RE526) — the agent API behind `./hamaca map`. Any board key may
  read the whole map (`GET /api/story-map`), add, rename, reorder and delete its activities, steps
  and releases, place a card in a cell or take it off the map (`PUT|DELETE
  /api/cards/:ref/story-map`), and create a card straight into a cell (`POST
  /api/story-map/cards`).

  Every write goes through the same `Hamaca.StoryMap` function a human's drag or click uses, so
  open maps update live from its existing `{:story_map_changed, board_id}` /
  `{:card_upserted, card}` broadcasts; the in-cell create is attributed to the `:agent` actor.

  `before` / `after` name a **structure id** for activities, steps and releases, and a **card
  ref** for the card routes. Path ids are board-scoped (unknown, foreign or non-integer → 404);
  a bad body id or anchor is 422 and writes nothing; a delete refused while cards still point at
  the structure is 409 `not_empty` with `StoryMap.not_empty_message/2`'s sentence.

  **Presence.** Every action — reads included — first calls `Hamaca.Presence.touch_agent/2`, so
  a terminal working the map shows as a violet `Claude · <name>'s terminal` face in the map's
  presence stack until `Hamaca.Presence.agent_idle_ms/0` after its last call. The touch never
  fails the request and writes nothing.
  """
  use HamacaWeb, :controller

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Presence
  alias Hamaca.StoryMap
  alias HamacaWeb.Api.Params

  action_fallback HamacaWeb.Api.FallbackController

  plug :touch_agent_presence

  @anchor_refusals %{
    activity: "before/after must name an activity on this board",
    step: "before/after must name a step in the target activity",
    release: "before/after must name a release on this board",
    card: "before/after must name a card in the target cell"
  }

  # The keys a PATCH may carry, per structure — at least one must be present.
  @patch_keys %{
    activity: ~w(name before after),
    step: ~w(name activity_id before after),
    release: ~w(name before after)
  }

  def show(conn, _params) do
    board = conn.assigns.current_board

    render(conn, :show,
      activities: StoryMap.list_activities(board),
      steps: StoryMap.list_steps(board),
      releases: StoryMap.list_releases(board),
      cards: StoryMap.list_mapped_cards(board),
      unmapped_count: StoryMap.count_unmapped(board),
      board: board,
      stage_names: stage_names(board)
    )
  end

  ## Activities

  def create_activity(conn, params) do
    board = conn.assigns.current_board

    with {:ok, anchor} <- structure_anchor(params, :activity),
         {:ok, activity} <- board |> StoryMap.create_activity_at(name_attrs(params), anchor) |> refused(:activity) do
      conn
      |> put_status(:created)
      |> render(:activity, activity: activity, steps: [])
    end
  end

  def update_activity(conn, %{"id" => id} = params) do
    board = conn.assigns.current_board

    with {:ok, activity} <- fetch(board, &StoryMap.get_activity/2, id),
         {:ok, name, anchor} <- patch(params, :activity),
         :ok <- check_name(activity, name),
         {:ok, activity} <- activity |> StoryMap.reposition_activity(anchor) |> refused(:activity),
         {:ok, activity} <- rename(activity, name, &StoryMap.update_activity/2) do
      render(conn, :activity, activity: activity, steps: activity_steps(board, activity))
    end
  end

  def delete_activity(conn, %{"id" => id}) do
    board = conn.assigns.current_board

    with {:ok, activity} <- fetch(board, &StoryMap.get_activity/2, id),
         {:ok, deleted} <- activity |> StoryMap.delete_activity() |> refused_delete(activity) do
      # The database cascade took its steps with it.
      render(conn, :activity, activity: deleted, steps: [])
    end
  end

  ## Steps

  def create_step(conn, params) do
    board = conn.assigns.current_board

    with {:ok, activity} <- body_activity(board, params["activity_id"]),
         {:ok, anchor} <- structure_anchor(params, :step),
         {:ok, step} <- activity |> StoryMap.create_step_at(name_attrs(params), anchor) |> refused(:step) do
      conn
      |> put_status(:created)
      |> render(:step, step: step)
    end
  end

  # A move (`activity_id` and/or an anchor) goes through `reposition_step/3` — its mapped cards
  # follow by derivation — and a rename through `update_step/2`; one request may do both. The
  # name is checked before the move, and a bad anchor or activity_id refuses inside the move
  # before it writes, so a refused PATCH writes nothing.
  def update_step(conn, %{"id" => id} = params) do
    board = conn.assigns.current_board

    with {:ok, step} <- fetch(board, &StoryMap.get_step/2, id),
         {:ok, name, anchor} <- patch(params, :step),
         :ok <- check_name(step, name),
         {:ok, step} <- move_step(step, params["activity_id"], anchor),
         {:ok, step} <- rename(step, name, &StoryMap.update_step/2) do
      render(conn, :step, step: step)
    end
  end

  def delete_step(conn, %{"id" => id}) do
    board = conn.assigns.current_board

    with {:ok, step} <- fetch(board, &StoryMap.get_step/2, id),
         {:ok, deleted} <- step |> StoryMap.delete_step() |> refused_delete(step) do
      render(conn, :step, step: deleted)
    end
  end

  ## Releases

  def create_release(conn, params) do
    board = conn.assigns.current_board

    with {:ok, anchor} <- structure_anchor(params, :release),
         {:ok, release} <- board |> StoryMap.create_release_at(name_attrs(params), anchor) |> refused(:release) do
      conn
      |> put_status(:created)
      |> render(:release, release: release)
    end
  end

  def update_release(conn, %{"id" => id} = params) do
    board = conn.assigns.current_board

    with {:ok, release} <- fetch(board, &StoryMap.get_release/2, id),
         {:ok, name, anchor} <- patch(params, :release),
         :ok <- check_name(release, name),
         {:ok, release} <- release |> StoryMap.reposition_release(anchor) |> refused(:release),
         {:ok, release} <- rename(release, name, &StoryMap.update_release/2) do
      render(conn, :release, release: release)
    end
  end

  def delete_release(conn, %{"id" => id}) do
    board = conn.assigns.current_board

    with {:ok, release} <- fetch(board, &StoryMap.get_release/2, id),
         {:ok, deleted} <- release |> StoryMap.delete_release() |> refused_delete(release) do
      render(conn, :release, release: deleted)
    end
  end

  ## Cards

  def create_card(conn, params) do
    board = conn.assigns.current_board

    with {:ok, placement} <- placement(board, params, nil),
         {:ok, card} <-
           board
           |> StoryMap.create_card_in_cell(Map.take(params, ["title", "description"]), placement, :agent)
           |> refused(:card) do
      conn
      |> put_status(:created)
      |> render_card(card)
    end
  end

  # An absent `release_id` keeps the card's current release; an explicit `null` is "(No release)".
  def place_card(conn, %{"ref" => ref} = params) do
    board = conn.assigns.current_board

    with {:ok, card} <- fetch_card(board, ref),
         {:ok, placement} <- placement(board, params, card.release_id),
         {:ok, card} <- card |> StoryMap.place_card(placement) |> refused(:card) do
      render_card(conn, card)
    end
  end

  def unplace_card(conn, %{"ref" => ref}) do
    board = conn.assigns.current_board

    with {:ok, card} <- fetch_card(board, ref),
         {:ok, card} <- card |> StoryMap.unassign_card() |> refused(:card) do
      render_card(conn, card)
    end
  end

  # RE526 — fire-and-forget: touch_agent/2 always returns :ok, whatever happens to the session.
  defp touch_agent_presence(conn, _opts) do
    :ok = Presence.touch_agent(conn.assigns.current_board.id, conn.assigns.current_api_key)
    conn
  end

  defp render_card(conn, card) do
    board = conn.assigns.current_board
    render(conn, :card, card: card, board: board, stage_names: stage_names(board))
  end

  # One `stage_id => display_name` map per request, rather than a preload per card.
  defp stage_names(board) do
    stages = Boards.list_stages(board)
    by_id = Map.new(stages, &{&1.id, &1})

    Map.new(stages, &{&1.id, Boards.stage_display_name(&1, Map.get(by_id, &1.parent_id, &1))})
  end

  defp activity_steps(board, activity),
    do: board |> StoryMap.list_steps() |> Enum.filter(&(&1.story_activity_id == activity.id))

  ## Reading the request

  # An unknown, foreign or non-integer path id can't name one of this board's records: 404.
  defp fetch(board, get, id) do
    with {:ok, int} <- parse_id(id),
         %{} = record <- get.(board, int) do
      {:ok, record}
    else
      _missing -> {:error, :not_found}
    end
  end

  defp fetch_card(board, ref) do
    case Cards.get_card_by_ref(board, ref) do
      nil -> {:error, :not_found}
      card -> {:ok, card}
    end
  end

  defp body_activity(board, id) do
    with {:ok, int} <- parse_id(id),
         %{} = activity <- StoryMap.get_activity(board, int) do
      {:ok, activity}
    else
      _missing -> {:error, {:invalid_request, "activity_id must name an activity on this board"}}
    end
  end

  # JSON ids may arrive as integers or strings; anything else (a map, a float, null) is no id.
  defp parse_id(id) when is_integer(id) or is_binary(id), do: Params.parse_int_id(id)
  defp parse_id(_id), do: :error

  defp name_attrs(params), do: Map.take(params, ["name"])

  defp patch(params, kind) do
    keys = Map.fetch!(@patch_keys, kind)

    with {:ok, anchor} <- structure_anchor(params, kind) do
      if Enum.any?(keys, &(not is_nil(params[&1]))),
        do: {:ok, params["name"], anchor},
        else: {:error, {:invalid_request, "send at least one of: #{Enum.join(keys, ", ")}"}}
    end
  end

  defp structure_anchor(params, kind) do
    with {:ok, anchor} <- one_anchor(params), do: resolve_structure_anchor(anchor, kind)
  end

  defp resolve_structure_anchor(nil, _kind), do: {:ok, nil}

  defp resolve_structure_anchor({side, id}, kind) do
    case parse_id(id) do
      {:ok, int} -> {:ok, {side, int}}
      :error -> anchor_refusal(kind)
    end
  end

  # A card anchor is a ref on this board; whether it sits in the target cell is the domain's call.
  defp card_anchor(board, params) do
    with {:ok, anchor} <- one_anchor(params), do: resolve_card_anchor(board, anchor)
  end

  defp resolve_card_anchor(_board, nil), do: {:ok, nil}

  defp resolve_card_anchor(board, {side, ref}) when is_binary(ref) do
    case Cards.get_card_by_ref(board, ref) do
      nil -> anchor_refusal(:card)
      card -> {:ok, {side, card}}
    end
  end

  defp resolve_card_anchor(_board, _not_a_ref), do: anchor_refusal(:card)

  defp one_anchor(params) do
    case for({key, side} <- [{"before", :before}, {"after", :after}], id = params[key], not is_nil(id), do: {side, id}) do
      [] -> {:ok, nil}
      [anchor] -> {:ok, anchor}
      _both -> {:error, {:invalid_request, "send before or after, not both"}}
    end
  end

  defp placement(board, params, default_release_id) do
    with {:ok, step_id} <- placement_step(board, params),
         {:ok, release_id} <- placement_release(board, params, default_release_id),
         {:ok, anchor} <- card_anchor(board, params) do
      {:ok, %{story_step_id: step_id, release_id: release_id, anchor: anchor}}
    end
  end

  defp placement_step(board, params) do
    case params["step_id"] do
      nil -> {:error, {:invalid_request, "step_id is required"}}
      id -> scoped_body_id(board, id, "step_id", &StoryMap.get_step/2, "a step")
    end
  end

  defp placement_release(board, params, default) do
    case Map.fetch(params, "release_id") do
      :error -> {:ok, default}
      {:ok, nil} -> {:ok, nil}
      {:ok, id} -> scoped_body_id(board, id, "release_id", &StoryMap.get_release/2, "a release")
    end
  end

  # Checked here rather than left to the domain: `create_card_in_cell/4` is deliberately soft
  # about a placement that no longer resolves (it creates the card into the tray), so an id that
  # never named this board's structure must be refused before anything is written.
  defp scoped_body_id(board, id, field, get, what) do
    with {:ok, int} <- body_id(id, field) do
      case get.(board, int) do
        nil -> {:error, {:invalid_request, "#{field} must name #{what} on this board"}}
        _record -> {:ok, int}
      end
    end
  end

  defp body_id(id, field) do
    case parse_id(id) do
      {:ok, int} -> {:ok, int}
      :error -> {:error, {:invalid_request, "#{field} must be an integer id"}}
    end
  end

  ## Writes

  defp move_step(step, nil, nil), do: {:ok, step}

  defp move_step(step, activity_id, anchor) do
    with {:ok, target} <- target_activity(step, activity_id) do
      step |> StoryMap.reposition_step(target, anchor) |> refused(:step)
    end
  end

  defp target_activity(step, nil), do: {:ok, step.story_activity_id}
  defp target_activity(_step, activity_id), do: body_id(activity_id, "activity_id")

  # A refused name must refuse before any move commits; the rename itself runs last.
  defp check_name(_record, nil), do: :ok
  defp check_name(record, name), do: record |> StoryMap.validate_rename(name) |> refused(nil)

  defp rename(record, nil, _update), do: {:ok, record}
  defp rename(record, name, update), do: record |> update.(%{"name" => name}) |> refused(nil)

  defp refused({:error, :invalid_anchor}, kind), do: anchor_refusal(kind)
  defp refused({:error, :no_intake_stage}, _kind), do: {:error, {:invalid_request, "this board has no intake stage"}}
  # A bad name or a foreign body id is 422 here; the shared bare-changeset fallback clause is 400.
  defp refused({:error, %Ecto.Changeset{} = changeset}, _kind), do: {:error, {:invalid, changeset}}
  defp refused(result, _kind), do: result

  # The count is read after the refusal, with the same rule the guard used.
  defp refused_delete({:error, :not_empty}, record),
    do: {:error, {:story_map_not_empty, %{name: record.name, cards: StoryMap.count_cards(record)}}}

  defp refused_delete(result, _record), do: refused(result, nil)

  defp anchor_refusal(kind), do: {:error, {:invalid_request, Map.fetch!(@anchor_refusals, kind)}}
end
