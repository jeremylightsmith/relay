defmodule HamacaWeb.Mcp.Tools.AddComment do
  @moduledoc """
  `add_comment` (RE520): comments on a card as the user, marked "via Claude". The card is found
  by `HamacaWeb.Mcp.Format.resolve_card/3` (membership-scoped, like `get_card`); a paused board
  refuses; the note goes through `Hamaca.Activity.add_comment_with_entry/2`, so the card's Activity
  tab gets the `:commented` entry too.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Activity
  alias Hamaca.Cards
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format

  @impl true
  def name, do: "add_comment"

  @impl true
  def description do
    "Comment on a Hamaca card by its ref (e.g. RE512). The comment posts as the user, marked " <>
      "\"via Claude\" — confirm the text with the user first. Pass `board` (name, key or slug) only " <>
      "when the ref is on more than one board. Reply with the card's ref and link."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        ref: %{type: "string", description: "The card's ref, e.g. \"RE512\"."},
        body: %{type: "string", description: "The comment text (markdown)."},
        board: %{type: "string", description: "The board's name, key or slug, when the ref is on several boards."}
      },
      required: ["ref", "body"]
    }
  end

  @impl true
  def call(user, actor, %{"ref" => ref, "body" => body} = args) when is_binary(ref) and is_binary(body) do
    with {:ok, board, card} <- Format.resolve_card(user, ref, args["board"]),
         :ok <- Format.writable(board),
         :ok <- present(body),
         {:ok, _comment} <- post(card, body, actor) do
      ref = Cards.ref(board, card)
      {:ok, ~s(Commented on **#{ref}** as you: "#{String.trim(body)}"\nLink: #{Format.card_url(board, ref)})}
    end
  end

  def call(_user, _actor, _args),
    do: {:error, "ref and body are required: pass the card's ref (e.g. RE512) and the comment text."}

  defp present(body), do: if(String.trim(body) == "", do: {:error, "body can't be blank."}, else: :ok)

  defp post(card, body, actor) do
    case Activity.add_comment_with_entry(card, %{actor: actor, body: body}) do
      {:ok, comment} -> {:ok, comment}
      {:error, changeset} -> {:error, "Couldn't post the comment: " <> error_sentence(changeset)}
    end
  end

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
