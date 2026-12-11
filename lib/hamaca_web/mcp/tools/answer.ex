defmodule HamacaWeb.Mcp.Tools.Answer do
  @moduledoc """
  `answer` (RE529): answers every open question on a card waiting on the user in ONE call, and
  hands the baton back — `Hamaca.Cards.compose_input_answer/2` then `Hamaca.Cards.answer_input/3`,
  the path `/api/all` takes — recorded as the user via Claude. However many questions there are,
  that is one answer comment and one `:input_answered` row.

  Refuses, writing nothing, when `seen` isn't the card's current version
  (`HamacaWeb.Mcp.Format.check_seen/4`), when the card has no open questions, when the answer
  count doesn't match the questions (`Hamaca.Cards.latest_questions/1`: one per structured
  question, exactly one for a plain question), and when an answer is blank.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format
  alias Schemas.Card

  @impl true
  def name, do: "answer"

  @impl true
  def description do
    "Answer a Hamaca card's open questions and hand the baton back. First go through the questions one at " <>
      "a time in chat (get_card shows them), then send every answer in ONE call, in question order, and list " <>
      "the answers back to the user as you send them. No confirmation needed once the user has given each " <>
      "answer. Always pass `seen`, the Version from your latest get_card or needs_me. If the reply says the " <>
      "card changed (for example a new question arrived), show the user and ask again."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        ref: %{type: "string", description: "The card's ref, e.g. \"RE512\"."},
        answers: %{
          type: "array",
          items: %{type: "string"},
          description: "One answer per open question, in question order."
        },
        seen: %{type: "string", description: "The card's Version from your latest get_card or needs_me."},
        board: %{type: "string", description: "The board's name, key or slug, when the ref is on several boards."}
      },
      required: ["ref", "answers", "seen"]
    }
  end

  @impl true
  def call(user, actor, %{"ref" => ref, "answers" => [_ | _] = answers} = args) when is_binary(ref) do
    cond do
      not Enum.all?(answers, &is_binary/1) -> {:error, required()}
      not is_binary(args["seen"]) -> {:error, Format.seen_required(ref)}
      true -> answer(user, actor, ref, answers, args)
    end
  end

  def call(_user, _actor, _args), do: {:error, required()}

  defp required, do: "ref and answers are required: pass the card's ref and one answer per open question, in order."

  defp answer(user, actor, ref, answers, args) do
    with {:ok, board, card} <- Format.resolve_card(user, ref, args["board"]),
         :ok <- Format.writable(board),
         :ok <- Format.check_seen(board, card, args["seen"], "answer"),
         :ok <- awaiting_answer(board, card),
         {:ok, input} <- input(board, card, answers),
         :ok <- not_blank(board, card, answers) do
      send_answer(board, card, input, length(answers), actor)
    end
  end

  defp awaiting_answer(board, card),
    do: if(Card.awaiting_answer?(card), do: :ok, else: {:error, Format.not_waiting(board, card, :answer)})

  # The count rule: one answer per structured question, exactly one for a plain question.
  defp input(board, card, answers) do
    ref = Cards.ref(board, card)
    sent = length(answers)

    case {Cards.latest_questions(card), answers} do
      {nil, [one]} ->
        {:ok, {:text, one}}

      {nil, _answers} ->
        {:error,
         Format.with_link(
           "#{ref} has one question, so I need exactly one answer — you sent #{sent}. Nothing was sent.",
           board,
           card
         )}

      {questions, answers} when length(questions) == sent ->
        {:ok, {:picks, answers}}

      {questions, _answers} ->
        n = length(questions)

        {:error,
         Format.with_link(
           "#{ref} has #{n} questions, so I need #{n} answers — you sent #{sent}. Nothing was sent.",
           board,
           card
         )}
    end
  end

  defp not_blank(board, card, answers) do
    case Enum.find_index(answers, &(String.trim(&1) == "")) do
      nil ->
        :ok

      index ->
        {:error, Format.with_link("Answer #{index + 1} is blank: what should it say? Nothing was sent.", board, card)}
    end
  end

  # Composed once and sent once: the baton goes back once, with one `:input_answered` row.
  defp send_answer(board, card, input, count, actor) do
    ref = Cards.ref(board, card)

    with {:ok, composed} <- Cards.compose_input_answer(card, input),
         {:ok, answered} <- Cards.answer_input(card, composed, actor) do
      stage = Boards.stage_display_name(Boards.get_stage(board, answered.stage_id))
      holder = if answered.status == :working, do: "the agent", else: "you"
      {:ok, Format.with_link(reply(ref, count, holder, stage), board, card)}
    else
      {:error, :not_needs_input} -> {:error, Format.not_waiting(board, card, :answer)}
      {:error, :invalid_request} -> {:error, required()}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, "Couldn't answer #{ref}: " <> error_sentence(changeset)}
    end
  end

  defp reply(ref, 1, holder, stage), do: "Sent your answer to **#{ref}**. The baton is back with #{holder} in #{stage}."

  defp reply(ref, n, holder, stage),
    do: "Sent all #{n} answers to **#{ref}**. The baton is back with #{holder} in #{stage}."

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
