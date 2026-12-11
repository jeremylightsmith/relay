defmodule HamacaWeb.Mcp.Tools.Approve do
  @moduledoc """
  `approve` (RE529): approves a card waiting on the user's review, moving it to the next stage or
  substage — `Hamaca.Cards.approve/2`, the call `/api/all` makes — recorded as the user via
  Claude. Refuses, writing nothing, when `seen` isn't the card's current version
  (`HamacaWeb.Mcp.Format.check_seen/4`), when the card isn't waiting on a review, and when there
  is no next stage to approve into.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format

  @impl true
  def name, do: "approve"

  @impl true
  def description do
    "Approve a Hamaca card that is waiting on the user's review: it moves to the next stage or substage, " <>
      "recorded as the user via Claude. Run it when the user clearly asks — no confirmation needed. " <>
      "Always pass `seen`, the Version from your latest get_card or needs_me. If the reply says the card " <>
      "changed, show the user what changed and ask again. Reply with the card's ref and link."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        ref: %{type: "string", description: "The card's ref, e.g. \"RE512\"."},
        seen: %{type: "string", description: "The card's Version from your latest get_card or needs_me."},
        board: %{type: "string", description: "The board's name, key or slug, when the ref is on several boards."}
      },
      required: ["ref", "seen"]
    }
  end

  @impl true
  def call(user, actor, %{"ref" => ref, "seen" => seen} = args) when is_binary(ref) and is_binary(seen) do
    with {:ok, board, card} <- Format.resolve_card(user, ref, args["board"]),
         :ok <- Format.writable(board),
         :ok <- Format.check_seen(board, card, seen, "approve"),
         :ok <- Format.awaiting_review(board, card) do
      approve(board, card, actor)
    end
  end

  def call(_user, _actor, %{"ref" => ref}) when is_binary(ref), do: {:error, Format.seen_required(ref)}

  def call(_user, _actor, _args), do: {:error, "ref is required: pass the card's ref, e.g. RE512."}

  # The names are read before acting: the card `Cards.approve/2` returns has already moved.
  defp approve(board, card, actor) do
    from = Boards.stage_display_name(Boards.get_stage(board, card.stage_id))
    to = card |> Cards.approve_target() |> stage_name()
    ref = Cards.ref(board, card)

    case Cards.approve(card, actor) do
      {:ok, _card} -> {:ok, Format.with_link("Approved **#{ref}** · #{card.title}: #{from} → #{to}.", board, card)}
      {:error, :no_next_stage} -> {:error, Format.with_link(Cards.no_next_stage_message(card), board, card)}
      {:error, :not_in_review} -> {:error, Format.not_waiting(board, card, :review)}
      {:error, changeset} -> {:error, "Couldn't approve #{ref}: " <> error_sentence(changeset)}
    end
  end

  defp stage_name(nil), do: nil
  defp stage_name(stage), do: Boards.stage_display_name(stage)

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
