defmodule HamacaWeb.ReportFlowTest do
  use Hamaca.DataCase, async: true

  alias HamacaWeb.ReportFlow
  alias Phoenix.LiveView.Socket

  describe "collapsed?/2" do
    test "is true for a reported id the visitor hasn't chosen to show, false otherwise" do
      assigns = %{reported_ids: MapSet.new([1, 2]), shown_reported_ids: MapSet.new([2])}

      assert ReportFlow.collapsed?(assigns, 1) == true
      assert ReportFlow.collapsed?(assigns, 2) == false
      assert ReportFlow.collapsed?(assigns, 3) == false
    end
  end

  defp socket(assigns), do: %Socket{assigns: Map.merge(assigns, %{__changed__: %{}, flash: %{}})}

  describe "also_block_target_id/2 (RE523)" do
    test "answers the open card's id when Also block was ticked" do
      socket = socket(%{report_target: %{kind: :card, id: 7, quote: "x", block_name: "Dana V."}})

      assert ReportFlow.also_block_target_id(socket, %{"also_block" => "true"}) == 7
    end

    test "answers nil when Also block wasn't ticked" do
      socket = socket(%{report_target: %{kind: :card, id: 7, quote: "x", block_name: "Dana V."}})

      assert ReportFlow.also_block_target_id(socket, %{}) == nil
      assert ReportFlow.also_block_target_id(socket, %{"also_block" => "false"}) == nil
    end

    test "answers nil for a target without block_name, a comment, or no open target" do
      params = %{"also_block" => "true"}

      assert ReportFlow.also_block_target_id(socket(%{report_target: %{kind: :card, id: 7, quote: "x"}}), params) ==
               nil

      assert ReportFlow.also_block_target_id(
               socket(%{report_target: %{kind: :comment, id: 7, quote: "x", block_name: "Dana V."}}),
               params
             ) == nil

      assert ReportFlow.also_block_target_id(socket(%{report_target: nil}), params) == nil
    end
  end

  describe "submit/3 (RE523: reported_ids only for the flow's own kind)" do
    setup do
      board = insert(:board, public_enabled: true)
      stage = insert(:stage, board: board, category: :unstarted)
      poster = insert(:user)
      card = insert(:card, stage: stage, posted_by_user_id: poster.id)
      %{card: card, reporter: insert(:user)}
    end

    test "a card report from a :card flow collapses the card", %{card: card, reporter: reporter} do
      socket =
        socket(%{report_kind: :card, reported_ids: MapSet.new(), report_target: %{kind: :card, id: card.id, quote: "x"}})

      {:ok, socket} = ReportFlow.submit(socket, reporter, %{"reason" => "spam"})

      assert socket.assigns.report_step == :sent
      assert MapSet.member?(socket.assigns.reported_ids, card.id)
    end

    test "a card report from a :comment flow leaves reported_ids alone", %{card: card, reporter: reporter} do
      socket =
        socket(%{
          report_kind: :comment,
          reported_ids: MapSet.new(),
          report_target: %{kind: :card, id: card.id, quote: "x"}
        })

      {:ok, socket} = ReportFlow.submit(socket, reporter, %{"reason" => "spam"})

      assert socket.assigns.report_step == :sent
      assert socket.assigns.reported_ids == MapSet.new()
    end
  end
end
