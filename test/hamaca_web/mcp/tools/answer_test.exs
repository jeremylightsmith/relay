defmodule HamacaWeb.Mcp.Tools.AnswerTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Repo
  alias HamacaWeb.Mcp.Format
  alias HamacaWeb.Mcp.Tools.Answer

  @three_questions [
    %{"prompt" => "Which boards?"},
    %{"prompt" => "Where to revoke?"},
    %{"prompt" => "Which feed?"}
  ]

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

  defp seen(card), do: Cards.version(reload(card))

  defp answered_rows(card) do
    Repo.all(from(a in Schemas.Activity, where: a.card_id == ^card.id and a.type == :input_answered))
  end

  defp comments(card) do
    Repo.all(from(c in Schemas.Comment, where: c.card_id == ^card.id, order_by: [asc: c.id]))
  end

  defp blocked(stage, questions) do
    card = insert(:card, stage: stage, status: :working)
    {:ok, card} = Cards.request_input(card, questions, :agent)
    card
  end

  # Scenario 1
  test "sends every answer in one call: one comment, one :input_answered row, baton back to the agent", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, @three_questions)
    ref = Cards.ref(board, card)
    before = comments(card)

    args = %{"ref" => ref, "answers" => ["All boards", "Avatar menu", "Existing feed"], "seen" => seen(card)}

    assert {:ok,
            "Sent all 3 answers to **#{ref}**. The baton is back with the agent in Code.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, args)

    assert reload(card).status == :working
    assert [answer] = comments(card) -- before

    assert answer.body ==
             "1. Which boards? → All boards\n2. Where to revoke? → Avatar menu\n3. Which feed? → Existing feed"

    assert answer.via == :claude
    assert answer.user_id == user.id
    assert [row] = answered_rows(card)
    assert row.via == :claude
  end

  # Scenario 2
  test "a structured card refuses the wrong number of answers and writes nothing", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, @three_questions)
    ref = Cards.ref(board, card)

    assert {:error,
            "#{ref} has 3 questions, so I need 3 answers — you sent 2. Nothing was sent.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["All boards", "Avatar menu"], "seen" => seen(card)})

    assert reload(card).status == :needs_input
    assert answered_rows(card) == []
  end

  # Scenario 3
  test "a plain question takes exactly one answer, posted verbatim", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, "Which region?")
    ref = Cards.ref(board, card)
    before = comments(card)

    assert {:ok,
            "Sent your answer to **#{ref}**. The baton is back with the agent in Code.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu"], "seen" => seen(card)})

    assert [answer] = comments(card) -- before
    assert answer.body == "eu"
  end

  # Scenario 3
  test "a plain question refuses two answers", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, "Which region?")
    ref = Cards.ref(board, card)

    assert {:error,
            "#{ref} has one question, so I need exactly one answer — you sent 2. Nothing was sent.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu", "us"], "seen" => seen(card)})

    assert reload(card).status == :needs_input
    assert answered_rows(card) == []
  end

  # Scenario 4
  test "a card in a planning stage goes back to the agent in that stage", ctx do
    %{user: user, actor: actor, board: board} = ctx
    # Position 3 is the Review sub-lane `Boards.enable_lane/2` added, so Spec takes the next one.
    spec = insert(:stage, board: board, name: "Spec", type: :planning, position: 4)
    card = blocked(spec, "Ship it?")
    ref = Cards.ref(board, card)

    assert {:ok,
            "Sent your answer to **#{ref}**. The baton is back with the agent in Spec.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["yes"], "seen" => seen(card)})

    assert reload(card).status == :working
  end

  # Scenario 5
  test "a question that arrived after Claude read the card is refused with the new version", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, "Which region?")
    ref = Cards.ref(board, card)
    v1 = seen(card)
    {:ok, _card} = Cards.request_input(reload(card), "And which zone?", :agent)
    before = comments(card)

    assert {:error, text} = Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu"], "seen" => v1})

    assert String.starts_with?(text, "#{ref} changed since I read it, so I didn't answer it.")
    assert text =~ "Version: #{seen(card)}"
    assert comments(card) == before
    assert answered_rows(card) == []
    assert reload(card).status == :needs_input
  end

  # Scenario 6
  test "a card with no open questions isn't waiting on you", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:error, "#{ref} isn't waiting on you. It has no open questions.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu"], "seen" => seen(card)})
  end

  # Scenario 7
  test "ref and answers are required", %{user: user, actor: actor} do
    required = "ref and answers are required: pass the card's ref and one answer per open question, in order."

    assert {:error, required} == Answer.call(user, actor, %{"ref" => "RE1", "answers" => [], "seen" => "x"})
    assert {:error, required} == Answer.call(user, actor, %{"ref" => "RE1", "seen" => "x"})
    assert {:error, required} == Answer.call(user, actor, %{"answers" => ["eu"], "seen" => "x"})
  end

  # Scenario 7
  test "seen is required", %{user: user, actor: actor} do
    assert {:error, Format.seen_required("RE1")} == Answer.call(user, actor, %{"ref" => "RE1", "answers" => ["eu"]})
  end

  # Scenario 7
  test "a blank answer is refused by its 1-based number", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, [%{"prompt" => "Which region?"}, %{"prompt" => "Ship it?"}])
    ref = Cards.ref(board, card)

    assert {:error, "Answer 2 is blank: what should it say? Nothing was sent.\nLink: #{card_url(board, card)}"} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu", "  "], "seen" => seen(card)})

    assert answered_rows(card) == []
  end

  test "a card on a board the user isn't a member of is not found", %{user: user, actor: actor} do
    foreign = insert(:board, name: "Foreign", key: "FGN", slug: unique_slug("foreign"))
    card = blocked(insert(:stage, board: foreign, type: :work), "Which region?")
    ref = Cards.ref(foreign, card)

    assert {:error, "No card #{ref} on your boards."} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu"], "seen" => seen(card)})
  end

  test "a paused board refuses and nothing is sent", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = blocked(code, "Which region?")
    ref = Cards.ref(board, card)

    Process.put(:billing_enabled, true)
    insert(:billing_account, user: board.owner, held_on: Date.utc_today(), hold_reason: "test")

    assert {:error, Format.paused_error(board)} ==
             Answer.call(user, actor, %{"ref" => ref, "answers" => ["eu"], "seen" => seen(card)})

    assert answered_rows(card) == []
  end
end
