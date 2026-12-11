defmodule HamacaWeb.Mcp.Tools.Reject do
  @moduledoc """
  `reject` (RE529): sends a card in review back for rework with a note the agent reads —
  `Hamaca.Cards.reject/3`, the call `/api/all` makes — recorded as the user via Claude. The
  destination is derived (`Hamaca.Cards.reject_target/1`), never chosen. Refuses, writing
  nothing, when `seen` isn't the card's current version (`HamacaWeb.Mcp.Format.check_seen/4`),
  when the card isn't waiting on a review, when the note is blank, and when there is nowhere to
  send it back to.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format

  @impl true
  def name, do: "reject"

  @impl true
  def description do
    "Send a Hamaca card in review back for rework, with a note the agent will read. Before calling, show " <>
      "the user the card and where it goes (e.g. \"HM88 Deploy:Review → back to Deploy\") and wait for a yes. " <>
      "`note` is required: if the user gave no reason, ask for one and do not call this tool. Always pass " <>
      "`seen`, the Version from your latest get_card or needs_me."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        ref: %{type: "string", description: "The card's ref, e.g. \"RE512\"."},
        note: %{type: "string", description: "What the agent should fix (markdown)."},
        seen: %{type: "string", description: "The card's Version from your latest get_card or needs_me."},
        board: %{type: "string", description: "The board's name, key or slug, when the ref is on several boards."}
      },
      required: ["ref", "note", "seen"]
    }
  end

  @impl true
  def call(user, actor, %{"ref" => ref, "note" => note, "seen" => seen} = args)
      when is_binary(ref) and is_binary(note) and is_binary(seen) do
    with {:ok, board, card} <- Format.resolve_card(user, ref, args["board"]),
         :ok <- Format.writable(board),
         :ok <- Format.check_seen(board, card, seen, "reject"),
         :ok <- Format.awaiting_review(board, card),
         :ok <- present(note, board, card),
         {:ok, destination} <- destination(board, card) do
      reject(board, card, note, destination, actor)
    end
  end

  def call(_user, _actor, %{"ref" => ref, "note" => note}) when is_binary(ref) and is_binary(note),
    do: {:error, Format.seen_required(ref)}

  def call(_user, _actor, _args),
    do: {:error, "ref and note are required: pass the card's ref and what the agent should fix."}

  defp present(note, board, card) do
    if String.trim(note) == "",
      do: {:error, Format.with_link("A rejection needs a note: what should the agent fix?", board, card)},
      else: :ok
  end

  # Read before acting: the card `Cards.reject/3` returns has already moved.
  defp destination(board, card) do
    case Cards.reject_target(card) do
      nil ->
        stage = Boards.stage_display_name(Boards.get_stage(board, card.stage_id))
        ref = Cards.ref(board, card)

        {:error,
         Format.with_link("#{ref} has nowhere to go back to from #{stage}. Reject it in Hamaca instead.", board, card)}

      target ->
        {:ok, Boards.stage_display_name(target)}
    end
  end

  defp reject(board, card, note, destination, actor) do
    ref = Cards.ref(board, card)

    case Cards.reject(card, note, actor) do
      {:ok, _card} ->
        {:ok,
         Format.with_link(~s(Sent **#{ref}** back to #{destination} with your note: "#{String.trim(note)}"), board, card)}

      {:error, :not_in_review} ->
        {:error, Format.not_waiting(board, card, :review)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, "Couldn't reject #{ref}: " <> error_sentence(changeset)}
    end
  end

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
