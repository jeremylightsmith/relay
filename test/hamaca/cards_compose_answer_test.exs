defmodule Hamaca.CardsComposeAnswerTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Cards

  test "composes the numbered Q->A block the web stepper produces" do
    questions = [
      %{"prompt" => "Which region?", "options" => ["us", "eu"], "allow_text" => false},
      %{"prompt" => "Ship it?", "options" => [], "allow_text" => true}
    ]

    assert Cards.compose_answer(questions, %{0 => "eu", 1 => "yes"}) ==
             "1. Which region? → eu\n2. Ship it? → yes"
  end

  test "a skipped question composes an empty answer" do
    questions = [%{"prompt" => "Which region?", "options" => [], "allow_text" => true}]

    assert Cards.compose_answer(questions, %{}) == "1. Which region? → "
  end

  test "latest_questions returns the card's newest structured questions, else nil" do
    code = insert(:stage, type: :work)
    card = insert(:card, stage: code, status: :working)

    refute Cards.latest_questions(card)

    {:ok, _} = Cards.request_input(card, "plain string question", :agent)
    refute Cards.latest_questions(card)

    {:ok, _} =
      Cards.request_input(card, [%{"prompt" => "Newest?", "options" => [], "allow_text" => true}], :agent)

    assert Cards.latest_questions(card) ==
             [%{"prompt" => "Newest?", "options" => [], "allow_text" => true}]
  end

  describe "compose_input_answer/2" do
    setup do
      %{code: insert(:stage, type: :work)}
    end

    # Scenario 7
    test "structured picks compose the numbered Q->A block", %{code: code} do
      card = insert(:card, stage: code, status: :working)

      {:ok, blocked} =
        Cards.request_input(
          card,
          [
            %{"prompt" => "Which region?", "options" => ["us", "eu"], "allow_text" => false},
            %{"prompt" => "Ship it?", "options" => [], "allow_text" => true}
          ],
          :agent
        )

      assert Cards.compose_input_answer(blocked, {:picks, ["eu", "yes"]}) ==
               {:ok, "1. Which region? → eu\n2. Ship it? → yes"}
    end

    # Scenario 8
    test "a plain-string question takes free text as-is, else :invalid_request", %{code: code} do
      card = insert(:card, stage: code, status: :working)
      {:ok, blocked} = Cards.request_input(card, "Which region?", :agent)

      assert Cards.compose_input_answer(blocked, {:text, "eu, please"}) == {:ok, "eu, please"}
      assert Cards.compose_input_answer(blocked, {:text, "   "}) == {:error, :invalid_request}
      assert Cards.compose_input_answer(blocked, nil) == {:error, :invalid_request}
      assert Cards.compose_input_answer(blocked, {:picks, ["eu"]}) == {:error, :invalid_request}
    end

    # Scenario 9
    test "a card that isn't waiting on an answer is :not_needs_input", %{code: code} do
      card = insert(:card, stage: code, status: :working)

      assert Cards.compose_input_answer(card, {:text, "hi"}) == {:error, :not_needs_input}
    end
  end
end
