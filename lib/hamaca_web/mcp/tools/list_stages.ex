defmodule HamacaWeb.Mcp.Tools.ListStages do
  @moduledoc """
  `list_stages` (RE520): the stages of one board a card can be added to —
  `Hamaca.Boards.intake_stages/1`, in board order — each with its card count
  (`Hamaca.Cards.column_card_counts/1`, a column's lanes included), so Claude can ask the user
  which stage before `add_card`.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.Mcp.Format

  @impl true
  def name, do: "list_stages"

  @impl true
  def description do
    "List the stages on one Hamaca board that a card can be added to, with how many cards each " <>
      "holds. Call it before add_card and use it to ask the user which stage the card goes in — " <>
      "never pick the stage yourself. `board` is the board's name, key or slug. If the board name " <>
      "matches several boards, ask the user which one first."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{board: %{type: "string", description: "The board's name, key or slug, e.g. \"relay\"."}},
      required: ["board"]
    }
  end

  @impl true
  def call(user, _actor, %{"board" => query}) when is_binary(query) do
    case Boards.resolve_board(user, query) do
      {:ok, board} -> {:ok, render(board)}
      {:error, choice} -> {:error, Format.board_choice_error(query, choice)}
    end
  end

  def call(_user, _actor, _args), do: {:error, "board is required: pass the board's name, key or slug."}

  defp render(board) do
    counts = Cards.column_card_counts(board)
    lines = for stage <- Boards.intake_stages(board), do: "- #{stage.name} · #{cards(Map.fetch!(counts, stage.id))}"
    header = "Stages on **#{board.name}** (#{board.key}) you can add a card to — ask the user which one:"

    Enum.join([header | lines], "\n") <> "\n\nBoard: #{Format.board_url(board)}"
  end

  defp cards(1), do: "1 card"
  defp cards(n), do: "#{n} cards"
end
