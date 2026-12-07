defmodule Hamaca.CardsColumnCardCountsTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards

  # RE520 — non-archived cards per top-level column, substages rolled up onto their parent.
  test "counts each top-level column's live cards, including its substages" do
    user = insert(:user)
    board = insert(:board)
    insert(:membership, board: board, user: user)
    backlog = insert(:stage, board: board, name: "Backlog", type: :queue, position: 0)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 1)
    done = insert(:stage, board: board, name: "Done", category: :complete, type: :done, position: 2)
    {:ok, review} = Boards.enable_lane(code, :review)

    insert(:card, board: board, stage: backlog)
    insert(:card, board: board, stage: backlog)
    insert(:card, board: board, stage: code)
    insert(:card, board: board, stage: review)
    insert(:card, board: board, stage: backlog, archived_at: ~U[2026-12-01 00:00:00Z])

    assert Cards.column_card_counts(board) == %{backlog.id => 2, code.id => 2, done.id => 0}
  end
end
