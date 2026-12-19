defmodule HamacaWeb.Api.CardJSONTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.Api.CardJSON
  alias Schemas.Stage

  describe "data/4 stage_name (RE532)" do
    setup do
      board = insert(:board, key: "SN")
      plan = insert(:stage, board: board, name: "Plan", type: :work, position: 1)
      {:ok, lane} = Boards.enable_lane(plan, :review)
      card = insert(:card, stage: plan, ref_number: 1)
      card = Cards.get_card_by_ref(board, Cards.ref(board, card))

      %{board: board, plan: plan, lane: lane, card: card, stages: Boards.list_stages(board)}
    end

    test "a card in a sub-lane gets \"<Parent> · <Lane>\"", %{board: board, lane: lane, card: card, stages: stages} do
      data = CardJSON.data(board, %{card | stage_id: lane.id}, stages, MapSet.new())

      assert data.stage_name == "Plan · #{Stage.lane_word(lane.type)}"
      assert data.stage_name == "Plan · Review"
    end

    test "a card in a top-level stage gets its name", %{board: board, plan: plan, card: card, stages: stages} do
      assert CardJSON.data(board, %{card | stage_id: plan.id}, stages, MapSet.new()).stage_name == "Plan"
    end

    test "a stage_id not in stages gives nil", %{board: board, card: card, stages: stages} do
      assert CardJSON.data(board, %{card | stage_id: -1}, stages, MapSet.new()).stage_name == nil
    end
  end
end
