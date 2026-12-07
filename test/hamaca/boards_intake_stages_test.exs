defmodule Hamaca.BoardsIntakeStagesTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Schemas.Stage

  # RE520 — the one definition of "where a card may be added": the board's top-level stages.
  setup do
    user = insert(:user)
    board = insert(:board)
    insert(:membership, board: board, user: user)
    insert(:stage, board: board, name: "Backlog", type: :queue, position: 0)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 1)
    insert(:stage, board: board, name: "Done", category: :complete, type: :done, position: 2)
    {:ok, review} = Boards.enable_lane(code, :review)
    %{board: board, review: review}
  end

  describe "intake_stages/1" do
    test "is the top-level stages in board order, never a substage", %{board: board, review: review} do
      stages = Boards.intake_stages(board)

      assert Enum.map(stages, & &1.name) == ["Backlog", "Code", "Done"]
      refute Enum.any?(stages, &(&1.id == review.id))
    end
  end

  describe "get_intake_stage/2" do
    test "matches a top-level stage name case-insensitively after trimming", %{board: board} do
      assert {:ok, %Stage{name: "Backlog"}} = Boards.get_intake_stage(board, "backlog")
      assert {:ok, %Stage{name: "Backlog"}} = Boards.get_intake_stage(board, " Backlog ")
      assert {:ok, %Stage{name: "Backlog"}} = Boards.get_intake_stage(board, "Backlog")
    end

    test "refuses an unknown name, a substage name and a non-binary", %{board: board, review: review} do
      assert Boards.get_intake_stage(board, "Nowhere") == {:error, :invalid_stage}
      assert Boards.get_intake_stage(board, review.name) == {:error, :invalid_stage}
      assert Boards.get_intake_stage(board, nil) == {:error, :invalid_stage}
    end
  end
end
