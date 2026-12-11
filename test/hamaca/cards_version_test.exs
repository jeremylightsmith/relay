defmodule Hamaca.CardsVersionTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Activity
  alias Hamaca.Cards
  alias Hamaca.Repo
  alias Schemas.Card

  setup do
    user = insert(:user)
    code = insert(:stage, type: :work, position: 1)
    other = insert(:stage, board: code.board, type: :work, position: 2)
    insert(:membership, board: code.board, user: user)
    card = insert(:card, stage: code, status: :working)
    %{user: user, card: card, other: other}
  end

  defp reload(card), do: Repo.get!(Card, card.id)

  # Scenario 1
  test "is a stable 12-character lowercase hex token", %{card: card} do
    reloaded = reload(card)
    v1 = Cards.version(reloaded)

    assert v1 =~ ~r/\A[0-9a-f]{12}\z/
    assert Cards.version(reloaded) == v1
  end

  # Scenario 2
  test "a comment does not change the version", %{card: card, user: user} do
    v1 = Cards.version(reload(card))

    {:ok, _comment} = Activity.add_comment_with_entry(card, %{actor: {:user, user.id}, body: "looks good"})

    assert Cards.version(reload(card)) == v1
  end

  # Scenario 3
  test "a move to another stage changes the version", %{card: card, user: user, other: other} do
    v1 = Cards.version(reload(card))

    {:ok, _moved} = Cards.move_card(card, other, Cards.append_index(), {:user, user.id})

    assert Cards.version(reload(card)) != v1
  end

  # Scenario 4
  test "a new question on an already-blocked card changes the version", %{card: card} do
    {:ok, blocked} = Cards.request_input(card, "Which region?", :agent)
    v1 = Cards.version(reload(card))

    {:ok, again} = Cards.request_input(blocked, "And the timezone?", :agent)

    assert again.status == :needs_input
    assert reload(card).stage_id == card.stage_id
    assert Cards.version(reload(card)) != v1
  end

  # Scenario 5
  test "a status change changes the version", %{card: card} do
    v1 = Cards.version(reload(card))

    {:ok, _ready} = Cards.set_status(card, %{status: :ready}, :agent)

    assert Cards.version(reload(card)) != v1
  end

  # Scenario 6
  test "decision_types/0 is the closed set of version-changing activity types" do
    assert Schemas.Activity.decision_types() ==
             [:moved, :status_changed, :needs_input, :approved, :rejected, :input_answered]

    refute :commented in Schemas.Activity.decision_types()
  end
end
