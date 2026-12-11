defmodule HamacaWeb.Mcp.Tools.RejectTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Repo
  alias HamacaWeb.Mcp.Format
  alias HamacaWeb.Mcp.Tools.Reject
  alias Schemas.Comment

  # Relay (RE): Backlog (queue), Code (work, with a Review sub-lane) and Done.
  setup do
    user = insert(:user)
    board = insert(:board, name: "Relay", key: "RE", slug: unique_slug("relay"))
    insert(:membership, board: board, user: user)
    insert(:stage, board: board, name: "Backlog", type: :queue, position: 0)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 1)
    insert(:stage, board: board, name: "Done", category: :complete, type: :done, position: 2)
    {:ok, review} = Boards.enable_lane(code, :review)

    %{user: user, actor: {:user, user.id, via: :claude}, board: board, code: code, review: review}
  end

  defp card_url(board, card), do: Format.card_url(board, Cards.ref(board, card))

  defp reload(card), do: Repo.get!(Schemas.Card, card.id)

  defp seen(card), do: Cards.version(reload(card))

  defp rows(card, type) do
    Repo.all(from(a in Schemas.Activity, where: a.card_id == ^card.id and a.type == ^type, order_by: [desc: a.id]))
  end

  defp comments(card), do: Repo.all(from(c in Comment, where: c.card_id == ^card.id))

  defp activity_count(card), do: Repo.aggregate(from(a in Schemas.Activity, where: a.card_id == ^card.id), :count)

  # Scenario 9
  test "sends an in-review card back with the trimmed note, as the user via Claude", ctx do
    %{user: user, actor: actor, board: board, code: code, review: review} = ctx
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:ok, "Sent **#{ref}** back to Code with your note: \"The build crashes\"\nLink: #{card_url(board, card)}"} ==
             Reject.call(user, actor, %{"ref" => ref, "note" => "  The build crashes \n", "seen" => seen(card)})

    assert reload(card).stage_id == code.id

    assert [note] = Enum.filter(comments(card), &(&1.kind == :changes_requested))
    assert note.via == :claude
    assert note.user_id == user.id

    assert [newest | _] = rows(card, :rejected)
    assert newest.via == :claude
  end

  # Scenario 10
  test "a blank note is refused and nothing is written", ctx do
    %{user: user, actor: actor, board: board, review: review} = ctx
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)
    before = activity_count(card)

    assert {:error, "A rejection needs a note: what should the agent fix?\nLink: #{card_url(board, card)}"} ==
             Reject.call(user, actor, %{"ref" => ref, "note" => "   ", "seen" => seen(card)})

    assert comments(card) == []
    assert activity_count(card) == before
    assert reload(card).stage_id == review.id
  end

  # Scenario 11
  test "ref and note are required", %{user: user, actor: actor, board: board, review: review} do
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:error, "ref and note are required: pass the card's ref and what the agent should fix."} ==
             Reject.call(user, actor, %{"ref" => ref, "seen" => seen(card)})
  end

  # Scenario 11
  test "seen is required", %{user: user, actor: actor, board: board, review: review} do
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:error, Format.seen_required(ref)} == Reject.call(user, actor, %{"ref" => ref, "note" => "Fix it"})
    assert Format.seen_required(ref) == "seen is required: call get_card for #{ref} first and pass its Version as seen."
  end

  # Scenario 12
  test "a stale seen is refused and the card doesn't move", ctx do
    %{user: user, actor: actor, board: board, review: review} = ctx
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:error, text} = Reject.call(user, actor, %{"ref" => ref, "note" => "Fix it", "seen" => "stale0000000"})
    assert String.starts_with?(text, "#{ref} changed since I read it, so I didn't reject it.")
    assert reload(card).stage_id == review.id
    assert rows(card, :rejected) == []
  end

  # Scenario 13
  test "a card waiting on an answer isn't waiting on a review", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :needs_input)
    ref = Cards.ref(board, card)

    assert {:error,
            "#{ref} isn't waiting on you. It's waiting on an answer, not a review.\nLink: #{card_url(board, card)}"} ==
             Reject.call(user, actor, %{"ref" => ref, "note" => "Fix it", "seen" => seen(card)})

    assert reload(card).stage_id == code.id
  end
end
