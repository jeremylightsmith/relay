defmodule HamacaWeb.Mcp.Tools.ApproveTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Repo
  alias HamacaWeb.Mcp.Format
  alias HamacaWeb.Mcp.Tools.Approve

  # Relay (RE): Backlog (queue), Code (work, with a Review sub-lane) and Done.
  setup do
    user = insert(:user)
    board = insert(:board, name: "Relay", key: "RE", slug: unique_slug("relay"))
    insert(:membership, board: board, user: user)
    backlog = insert(:stage, board: board, name: "Backlog", type: :queue, position: 0)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 1)
    done = insert(:stage, board: board, name: "Done", category: :complete, type: :done, position: 2)
    {:ok, review} = Boards.enable_lane(code, :review)

    %{
      user: user,
      actor: {:user, user.id, via: :claude},
      board: board,
      backlog: backlog,
      code: code,
      review: review,
      done: done
    }
  end

  defp card_url(board, card), do: Format.card_url(board, Cards.ref(board, card))

  defp reload(card), do: Repo.get!(Schemas.Card, card.id)

  defp approved_rows(card) do
    Repo.all(from(a in Schemas.Activity, where: a.card_id == ^card.id and a.type == :approved, order_by: [desc: a.id]))
  end

  defp seen(card), do: Cards.version(reload(card))

  # Scenario 1
  test "approves an in-review card into the next stage, as the user via Claude", ctx do
    %{user: user, actor: actor, board: board, review: review, done: done} = ctx
    card = insert(:card, stage: review, status: :in_review, title: "Board switcher")
    ref = Cards.ref(board, card)

    assert {:ok, "Approved **#{ref}** · Board switcher: Code · Review → Done.\nLink: #{card_url(board, card)}"} ==
             Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})

    assert reload(card).stage_id == done.id
    assert [newest | _] = approved_rows(card)
    assert newest.user_id == user.id
    assert newest.actor_type == :user
    assert newest.via == :claude
  end

  # Scenario 2
  test "a stale seen is refused with the card as it is now", ctx do
    %{user: user, actor: actor, board: board, review: review} = ctx
    card = insert(:card, stage: review, status: :in_review, title: "Board switcher")
    ref = Cards.ref(board, card)

    assert {:error, text} = Approve.call(user, actor, %{"ref" => ref, "seen" => "stale0000000"})

    assert String.starts_with?(text, "#{ref} changed since I read it, so I didn't approve it.\n\n")
    assert text =~ "Version: #{seen(card)}"
    assert text =~ "Link: "
    assert reload(card).stage_id == review.id
    assert approved_rows(card) == []
  end

  # Scenario 3
  test "a card an agent is working isn't waiting on you", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:error, "#{ref} isn't waiting on you. An agent is working it (Code).\nLink: #{card_url(board, card)}"} ==
             Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})

    assert reload(card).stage_id == code.id
  end

  # Scenario 4
  test "a card outside a review stage isn't waiting on you", ctx do
    %{user: user, actor: actor, board: board, backlog: backlog} = ctx
    card = insert(:card, stage: backlog, status: :ready)
    ref = Cards.ref(board, card)

    assert {:error, "#{ref} isn't waiting on you. It's in Backlog, not a review.\nLink: #{card_url(board, card)}"} ==
             Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})
  end

  # Scenario 5
  test "a review stage with no next stage is refused with the no-next-stage sentence", %{user: user, actor: actor} do
    board = insert(:board, name: "Gate", key: "GT", slug: unique_slug("gate"))
    insert(:membership, board: board, user: user)
    insert(:stage, board: board, name: "Code", type: :work, position: 0)
    gate = insert(:stage, board: board, name: "Review", type: :review, position: 1)
    card = insert(:card, stage: gate, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:error, Cards.no_next_stage_message(card) <> "\nLink: " <> card_url(board, card)} ==
             Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})

    assert reload(card).stage_id == gate.id
    assert reload(card).status == :in_review
    assert approved_rows(card) == []
  end

  # Scenario 6
  test "seen is required", %{user: user, actor: actor, board: board, review: review} do
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    assert {:error, "seen is required: call get_card for #{ref} first and pass its Version as seen."} ==
             Approve.call(user, actor, %{"ref" => ref})
  end

  # Scenario 6
  test "ref is required", %{user: user, actor: actor} do
    assert {:error, "ref is required: pass the card's ref, e.g. RE512."} == Approve.call(user, actor, %{})
  end

  # Scenario 7
  test "a card on a board the user isn't a member of is not found", %{user: user, actor: actor} do
    foreign = insert(:board, name: "Foreign", key: "FGN", slug: unique_slug("foreign"))
    stage = insert(:stage, board: foreign, name: "Review", type: :review)
    card = insert(:card, stage: stage, status: :in_review)
    ref = Cards.ref(foreign, card)

    assert {:error, "No card #{ref} on your boards."} == Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})
  end

  # Scenario 7
  test "a ref on two of the user's boards asks which one", %{user: user, actor: actor} do
    for name <- ["Relay One", "Relay Two"] do
      board = insert(:board, name: name, key: "RLY", slug: unique_slug("relay"))
      insert(:membership, board: board, user: user)
      insert(:card, stage: insert(:stage, board: board, type: :review), status: :in_review, ref_number: 1)
    end

    assert {:error, text} = Approve.call(user, actor, %{"ref" => "RLY1", "seen" => "whatever0000"})
    assert String.starts_with?(text, "RLY1 is on more than one of your boards")
  end

  # Scenario 8
  test "a paused board refuses and the card doesn't move", ctx do
    %{user: user, actor: actor, board: board, review: review} = ctx
    card = insert(:card, stage: review, status: :in_review)
    ref = Cards.ref(board, card)

    Process.put(:billing_enabled, true)
    insert(:billing_account, user: board.owner, held_on: Date.utc_today(), hold_reason: "test")

    assert {:error, Format.paused_error(board)} == Approve.call(user, actor, %{"ref" => ref, "seen" => seen(card)})
    assert reload(card).stage_id == review.id
    assert approved_rows(card) == []
  end
end
