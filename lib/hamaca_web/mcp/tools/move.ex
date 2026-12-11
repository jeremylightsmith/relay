defmodule HamacaWeb.Mcp.Tools.Move do
  @moduledoc """
  `move` (RE529): moves a card to the bottom of another top-level stage of its board —
  `Hamaca.Cards.move_card/4` at `Hamaca.Cards.append_index/0` — recorded as the user via Claude.
  The stage is matched by name the way `add_card` matches it (`Hamaca.Boards.get_intake_stage/2`:
  top-level only, case-insensitive), so a substage is never a target.

  Refuses, writing nothing, when `seen` isn't the card's current version
  (`HamacaWeb.Mcp.Format.check_seen/4`), when no top-level stage has that name (listing the ones
  that do), when the card is already there, and while the card has an active run
  (`Hamaca.Runs.active_run/1`) — a wider rule than `move_card/4`'s own stranding check, which
  stays as the backstop.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Runs
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format
  alias HamacaWeb.TimeAgo

  @impl true
  def name, do: "move"

  @impl true
  def description do
    "Move a Hamaca card to another top-level stage of its board (bottom of the stage), recorded as the user " <>
      "via Claude. Before calling, show the user \"<REF> From → To\" and wait for a yes. If the stage name " <>
      "doesn't match, the reply lists the board's stages — ask which one. Refused while an agent is working " <>
      "the card. Always pass `seen`, the Version from your latest get_card or needs_me."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        ref: %{type: "string", description: "The card's ref, e.g. \"RE512\"."},
        stage: %{type: "string", description: "The top-level stage to move the card to, by name."},
        seen: %{type: "string", description: "The card's Version from your latest get_card or needs_me."},
        board: %{type: "string", description: "The board's name, key or slug, when the ref is on several boards."}
      },
      required: ["ref", "stage", "seen"]
    }
  end

  @impl true
  def call(user, actor, %{"ref" => ref, "stage" => stage, "seen" => seen} = args)
      when is_binary(ref) and is_binary(stage) and is_binary(seen) do
    with {:ok, board, card} <- Format.resolve_card(user, ref, args["board"]),
         :ok <- Format.writable(board),
         :ok <- Format.check_seen(board, card, seen, "move"),
         {:ok, target} <- target(board, card, stage),
         :ok <- not_there(board, card, target),
         :ok <- no_active_run(board, card) do
      move(board, card, target, actor)
    end
  end

  def call(_user, _actor, %{"ref" => ref, "stage" => stage}) when is_binary(ref) and is_binary(stage),
    do: {:error, Format.seen_required(ref)}

  def call(_user, _actor, _args),
    do: {:error, "ref and stage are required: pass the card's ref and the stage to move it to."}

  defp target(board, card, stage) do
    case Boards.get_intake_stage(board, stage) do
      {:ok, target} ->
        {:ok, target}

      {:error, :invalid_stage} ->
        names = board |> Boards.intake_stages() |> Enum.map(& &1.name)

        {:error,
         Format.with_link(
           "#{board.name} has no stage called \"#{stage}\". Its stages are #{Format.join_and(names)}.",
           board,
           card
         )}
    end
  end

  defp not_there(board, card, target) do
    if card.stage_id == target.id,
      do: {:error, Format.with_link("#{Cards.ref(board, card)} is already in #{target.name}.", board, card)},
      else: :ok
  end

  defp no_active_run(board, card) do
    case Runs.active_run(card) do
      nil -> :ok
      run -> {:error, run_refusal(board, card, run)}
    end
  end

  defp run_refusal(board, card, run) do
    node = if run.current_node, do: String.replace(run.current_node, "_", " "), else: "starting"
    ago = TimeAgo.ago(DateTime.utc_now(), run.started_at || run.inserted_at)

    Format.with_link(
      "I can't move #{Cards.ref(board, card)} while an agent is working it: run #{run.id}, #{node}, started #{ago}. " <>
        "Stop the run in Hamaca first, then ask me again.",
      board,
      card
    )
  end

  defp move(board, card, target, actor) do
    ref = Cards.ref(board, card)

    case Cards.move_card(card, target, Cards.append_index(), actor) do
      {:ok, _card} ->
        {:ok, Format.with_link("Moved **#{ref}** to **#{target.name}**.", board, card)}

      {:error, :would_strand_run} ->
        case Runs.active_run(card) do
          nil ->
            {:error,
             Format.with_link(
               "I can't move #{ref} there while its run is live. Stop the run in Hamaca first.",
               board,
               card
             )}

          run ->
            {:error, run_refusal(board, card, run)}
        end

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, "Couldn't move #{ref}: " <> error_sentence(changeset)}
    end
  end

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
