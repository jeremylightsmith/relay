defmodule HamacaWeb.Mcp.Format do
  @moduledoc """
  The reply pieces the MCP tools share (RE519), each defined once: absolute board and card
  links, the `Name (KEY)` label, what a waiting card needs from you, the sentence for a board
  name that matched several boards or none, (RE520) the card lookup `get_card` and `add_comment`
  share, and the paused-board check and its sentence.
  """

  use HamacaWeb, :verified_routes

  alias Hamaca.Billing
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.TimeAgo
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.User

  @doc "The board's absolute web URL."
  @spec board_url(Board.t()) :: String.t()
  def board_url(%Board{slug: slug}), do: url(~p"/board/#{slug}")

  @doc "The card's absolute web URL — the board with its drawer open on `ref`."
  @spec card_url(Board.t(), String.t()) :: String.t()
  def card_url(%Board{slug: slug}, ref), do: url(~p"/board/#{slug}?card=#{ref}")

  @doc ~s{A card as `"[REF](card_url) Title"`.}
  @spec card_link(Board.t(), map()) :: String.t()
  def card_link(%Board{} = board, card) do
    ref = Cards.ref(board, card)
    "[#{ref}](#{card_url(board, ref)}) #{card.title}"
  end

  @doc ~s{A waiting card's line body: `"[REF](card_url) Title — <needed> · <ago>"`.}
  @spec waiting_row(Board.t(), map(), DateTime.t()) :: String.t()
  def waiting_row(%Board{} = board, %{card: card} = row, %DateTime{} = now) do
    "#{card_link(board, card)} — #{needed(row)} · #{TimeAgo.ago(now, Cards.waiting_since(card))}"
  end

  @doc ~s{`"Name (KEY)"`.}
  @spec board_label(Board.t()) :: String.t()
  def board_label(%Board{name: name, key: key}), do: "#{name} (#{key})"

  @doc """
  What a `Hamaca.Cards.needs_you_feed/1` row needs: `"review"` for `:in_review`, else its
  question count (`"1 question"` unless the questions are structured).
  """
  @spec needed(map()) :: String.t()
  def needed(%{card: %{status: :in_review}}), do: "review"
  def needed(%{questions: [_, _ | _] = questions}), do: "#{length(questions)} questions"
  def needed(_row), do: "1 question"

  @doc """
  The sentence for a board name that `Hamaca.Boards.resolve_board/2` could not settle. Not found
  lists only the caller's boards, so a foreign board reads exactly like a missing one.
  """
  @spec board_choice_error(String.t(), {:ambiguous | :not_found, [Board.t()]}) :: String.t()
  def board_choice_error(query, {:ambiguous, boards}) do
    "#{count_word(length(boards))} boards match '#{query}': #{labels(boards)}. Which one?"
  end

  def board_choice_error(query, {:not_found, []}) do
    "No board matches '#{query}'. You aren't a member of any Hamaca boards yet."
  end

  def board_choice_error(query, {:not_found, boards}) do
    "No board matches '#{query}'. Your boards: #{labels(boards)}."
  end

  @doc "`:ok` when Claude may write to the board; the `paused_error/1` sentence when its plan is paused."
  @spec writable(Board.t()) :: :ok | {:error, String.t()}
  def writable(%Board{} = board), do: if(Billing.board_paused?(board), do: {:error, paused_error(board)}, else: :ok)

  @doc ~s{The sentence for a board whose owner's plan is paused (`Hamaca.Billing.board_paused?/1`).}
  @spec paused_error(Board.t()) :: String.t()
  def paused_error(%Board{} = board) do
    "#{board.name} is read-only: its owner's plan is paused or on Free, so Claude can't add to it. " <>
      "Open it in Hamaca: #{board_url(board)}"
  end

  @doc """
  The card `ref` among the user's boards (`Hamaca.Cards.resolve_ref/3`), narrowed to the board
  `board_query` names when given (`Hamaca.Boards.resolve_board/2`). A card on a board the user
  isn't a member of reads exactly like a missing one; a ref on several boards asks which one.
  """
  @spec resolve_card(User.t(), String.t(), String.t() | nil) :: {:ok, Board.t(), Card.t()} | {:error, String.t()}
  def resolve_card(%User{} = user, ref, board_query) when is_binary(ref) do
    case board_query do
      query when is_binary(query) ->
        case Boards.resolve_board(user, query) do
          {:ok, board} -> lookup(user, ref, board)
          {:error, choice} -> {:error, board_choice_error(query, choice)}
        end

      _no_board ->
        lookup(user, ref, nil)
    end
  end

  defp lookup(user, ref, board) do
    case Cards.resolve_ref(user, ref, board && board.slug) do
      {:ok, board, card} -> {:ok, board, card}
      {:error, :not_found} when is_nil(board) -> {:error, "No card #{ref} on your boards."}
      {:error, :not_found} -> {:error, "No card #{ref} on #{board_label(board)}."}
      {:error, :ambiguous_ref} -> {:error, ambiguous_ref(user, ref)}
    end
  end

  defp ambiguous_ref(user, ref) do
    boards =
      user
      |> Boards.list_boards()
      |> Enum.uniq_by(& &1.id)
      |> Enum.filter(&match?({:ok, _board, _card}, Cards.resolve_ref(user, ref, &1.slug)))

    "#{ref} is on more than one of your boards: #{labels(boards)}. Which one? " <>
      "Ask again with `board` set to one of: #{boards |> Enum.map(& &1.slug) |> Enum.sort() |> Enum.join(", ")}."
  end

  @doc ~s(Labels joined as English: `"A, B and C"`, sorted by name.)
  @spec labels([Board.t()]) :: String.t()
  def labels(boards) do
    boards
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
    |> Enum.map(&board_label/1)
    |> join_and()
  end

  defp join_and([one]), do: one
  defp join_and(items), do: Enum.join(Enum.drop(items, -1), ", ") <> " and " <> List.last(items)

  @count_words ~w(Zero One Two Three Four Five Six Seven Eight Nine)

  defp count_word(n) when n < 10, do: Enum.at(@count_words, n)
  defp count_word(n), do: Integer.to_string(n)
end
