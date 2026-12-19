defmodule HamacaWeb.Api.CardJSON do
  @moduledoc "JSON representation of cards (shared across API controllers)."

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Flows
  alias HamacaWeb.Api.TaskJSON

  @doc """
  The shared card shape. `board` supplies the ref + key; `stages` (the board's in-memory stage
  list) drives the derived `done`/`needs_you` facts, and `archived_at` the `archived` flag.
  `ai_stage_ids` is the board's `Hamaca.Flows.ai_stage_ids/1`, loaded once per render by the
  caller — never per card. Heavy acceptance_criteria/plan/spec live on show/1.

  `stage_name` (RE532) is the display name of the card's stage, found in `stages` (no query) and
  resolved like `stage/3`'s `display_name` — `"Plan"`, or `"Plan · Review"` for a sub-lane —
  and `nil` when the stage isn't in `stages`. The app's decision snackbar names it.
  """
  def data(board, card, stages, ai_stage_ids) do
    %{
      id: card.id,
      ref: Cards.ref(board, card),
      title: card.title,
      tag: card.tag,
      status: card.status,
      # RE198 — a genuine card fact the API never exposed. `archived_at` is already in the
      # `@list_card_fields` projection, so this costs nothing; `./hamaca search` marks
      # archived rows from it.
      archived: not is_nil(card.archived_at),
      done: Cards.done?(card, stages),
      needs_you: Cards.needs_you?(card, stages, ai_stage_ids),
      branch: card.branch,
      pr_url: card.pr_url,
      stage_id: card.stage_id,
      stage_name: stage_name(card.stage_id, stages),
      sub_task_progress: Cards.sub_task_progress(card),
      owners: Enum.map(card.owners, &owner/1),
      active_owner: Cards.active_owner_type(card),
      rejection: rejection(card.rejection)
    }
  end

  @doc """
  The shared stage shape (`GET /api/board`'s `stages`, every `/api/stages` route). type/ai_enabled
  drive behavior; parent_id/wip_limit let the CLI charge sub-lanes to their parent. `stages` is
  the board's in-memory stage list: a substage's `display_name` resolves its parent from it, with
  no per-stage query; a parent missing from the list falls back to `Boards.stage_display_name/1`.
  `ai_enabled` is read-only and derived (RE409): membership in `ai_stage_ids`, the board's
  `Hamaca.Flows.ai_stage_ids/1` loaded once per render by the caller.
  """
  @spec stage(Schemas.Stage.t(), [Schemas.Stage.t()], MapSet.t(integer())) :: map()
  def stage(stage, stages, ai_stage_ids) do
    %{
      id: stage.id,
      name: stage.name,
      display_name: display_name(stage, stages),
      category: stage.category,
      type: stage.type,
      ai_enabled: MapSet.member?(ai_stage_ids, stage.id),
      position: stage.position,
      wip_limit: stage.wip_limit,
      parent_id: stage.parent_id,
      description: stage.description,
      collapsed_by_default: stage.collapsed_by_default,
      reject_to_stage_id: stage.reject_to_stage_id
    }
  end

  defp stage_name(stage_id, stages) do
    case Enum.find(stages, &(&1.id == stage_id)) do
      nil -> nil
      stage -> display_name(stage, stages)
    end
  end

  defp display_name(%Schemas.Stage{parent_id: nil} = stage, _stages), do: stage.name

  defp display_name(%Schemas.Stage{parent_id: parent_id} = stage, stages) do
    case Enum.find(stages, &(&1.id == parent_id)) do
      nil -> Boards.stage_display_name(stage)
      parent -> Boards.stage_display_name(stage, parent)
    end
  end

  def index(%{board: board, stages: stages, cards: cards}) do
    ai_stage_ids = Flows.ai_stage_ids(board)
    %{data: Enum.map(cards, &data(board, &1, stages, ai_stage_ids))}
  end

  @doc """
  The light single-card shape (RLY-98): data/4 alone, none of show/1's heavy fields. With a
  `column` assign (`GET /api/all/cards/:ref`, RE532) it also carries `column`, the card's stage
  column from `Hamaca.Cards.nav_column/2`; without one the key is omitted, not `nil`.
  """
  def summary(%{board: board, card: card, stages: stages} = assigns) do
    data = data(board, card, stages, Flows.ai_stage_ids(board))

    case assigns do
      %{column: column} -> %{data: Map.put(data, :column, column)}
      _no_column -> %{data: data}
    end
  end

  def show(%{board: board, card: card, stages: stages, timeline: timeline}) do
    %{
      data:
        board
        |> data(card, stages, Flows.ai_stage_ids(board))
        |> Map.put(:description, card.description)
        |> Map.put(:acceptance_criteria, card.acceptance_criteria)
        |> Map.put(:plan, card.plan)
        |> Map.put(:spec, card.spec)
        |> Map.put(:ai_result, card.ai_result)
        # RE370 — the card's HTML mockups; [] rather than null so a reader can always iterate.
        |> Map.put(:mockups, card.mockups || [])
        # RE458 — the override (null = inherit), what it resolves to, and the spawner it was
        # copied from. Single-card only: target_inherited_from is a lookup, N+1 on the index.
        |> Map.put(:target_branch, card.target_branch)
        |> Map.put(:effective_target, Cards.effective_target(board, card))
        |> Map.put(:target_inherited_from, Cards.target_inherited_from_ref(board, card))
        |> Map.put(:sub_tasks, Enum.map(card.sub_tasks, &TaskJSON.task/1))
        # RE93 — both directions, single-card only. data/3 (the index/summary shape) is
        # deliberately NOT extended: it would be an N+1 per card and no consumer needs it there.
        |> Map.put(:depends_on, Enum.map(Cards.list_dependencies(board, card), &dependency/1))
        |> Map.put(:blocks, Enum.map(Cards.list_dependents(board, card), &dependent/1))
        |> Map.put(:timeline, Enum.map(timeline, &entry/1))
    }
  end

  def comment(%{comment: comment}) do
    %{data: entry(comment)}
  end

  def attachment(%{attachment: attachment}) do
    path = HamacaWeb.attachment_path(attachment.id)

    %{
      data: %{
        id: attachment.id,
        url: path,
        markdown: HamacaWeb.image_markdown(attachment.filename, path)
      }
    }
  end

  # RE427 — a note's images, in position order; [] when none. `./hamaca card` prints them as
  # `[image]` lines and `./hamaca images --pull` downloads `download_path` (pinned under
  # runner_contract.json's `note_images`). RE428 — `origin` is always present (nil for a plain
  # note) so the runner can rely on the key; `./hamaca card` prints it after the author.
  defp entry(%Schemas.Comment{} = c) do
    %{
      kind: "comment",
      body: c.body,
      author: author(c),
      inserted_at: c.inserted_at,
      images: Enum.map(c.images, &note_image/1),
      origin: origin(c),
      via: via(c.via)
    }
  end

  # `text` is the rendered line for :action rows (`Hamaca.Activity`'s :text doc,
  # activity.ex:49) — `LogSink.row/2` writes the runner's real log line there while
  # hardcoding `meta: %{}` (log_sink.ex:156). Dropping it here is what made timelines
  # print `action {}`; `meta: %{}` is correct by design and is NOT the bug (RLY-177).
  # Fixing it in the serializer also fixes rows already stored.
  defp entry(%Schemas.Activity{} = a) do
    %{
      kind: "activity",
      type: a.type,
      text: a.text,
      meta: a.meta,
      author: author(a),
      inserted_at: a.inserted_at,
      via: via(a.via)
    }
  end

  # RE520 — "claude" for an entry a user wrote through the MCP server, nil for a direct one.
  # Always present on both entry kinds; `./hamaca` ignores it.
  defp via(nil), do: nil
  defp via(via), do: Atom.to_string(via)

  defp origin(%Schemas.Comment{origin: nil}), do: nil
  defp origin(%Schemas.Comment{origin: :answer, origin_question: question}), do: %{kind: "answer", question: question}
  defp origin(%Schemas.Comment{origin: kind}), do: %{kind: Atom.to_string(kind)}

  defp note_image(%Schemas.Attachment{} = image) do
    %{
      filename: image.filename,
      url: HamacaWeb.attachment_path(image.id),
      download_path: Schemas.Attachment.api_path(image.id)
    }
  end

  defp author(%{actor_type: :agent}), do: %{type: "agent", name: Hamaca.Brand.agent_name()}
  defp author(%{actor_type: :user, user: user}), do: %{type: "user", id: user.id, name: user.name || user.email}

  defp rejection(nil), do: nil

  defp rejection(%Schemas.CardRejection{} = r) do
    %{
      note: r.note,
      from_stage: r.from_stage_name,
      to_stage: r.to_stage_name,
      rejected_by: r.rejected_by,
      rejected_at: r.rejected_at
    }
  end

  # Both directions are mapped key-by-key rather than passed through, so the wire shape stays a
  # decision made here: `satisfied?` is the context's internal boolean-suffix convention and the
  # wire key is `satisfied`, and anything later added to the context's maps stays internal.
  defp dependency(%{ref: ref, title: title, satisfied?: satisfied}), do: %{ref: ref, title: title, satisfied: satisfied}

  defp dependent(%{ref: ref, title: title}), do: %{ref: ref, title: title}

  defp owner(%Schemas.CardOwner{actor_type: :agent}), do: %{type: "agent", name: Hamaca.Brand.agent_name()}

  defp owner(%Schemas.CardOwner{actor_type: :user, user: user}) do
    %{type: "user", id: user.id, name: user.name || user.email}
  end
end
