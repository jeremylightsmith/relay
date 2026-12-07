defmodule HamacaWeb.Mcp.Tools.AddCard do
  @moduledoc """
  `add_card` (RE520): adds a card to a stage the user named, recorded as the user via Claude.
  Mirrors `/api/all`'s create: resolve the board, refuse a paused board, resolve the intake stage
  (`Hamaca.Boards.get_intake_stage/2` — never a substage, never a default), refuse a blank title,
  then `Hamaca.Cards.create_card/3` with only `title` and `description`.
  """

  @behaviour HamacaWeb.Mcp.Tool

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.Mcp.Format

  @impl true
  def name, do: "add_card"

  @impl true
  def description do
    "Add a card to a Hamaca board, recorded as the user and marked \"via Claude\". `stage` is " <>
      "required and must come from the user — call list_stages, ask the user which stage, and " <>
      "never guess it. Show the user the title and description you drafted and confirm before " <>
      "adding. Reply with the card's ref and link."
  end

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        board: %{type: "string", description: "The board's name, key or slug, e.g. \"relay\"."},
        stage: %{type: "string", description: "The stage the user chose, from list_stages, e.g. \"Backlog\"."},
        title: %{type: "string", description: "The card's title."},
        description: %{type: "string", description: "The card's description (markdown)."}
      },
      required: ["board", "stage", "title", "description"]
    }
  end

  @impl true
  def call(user, actor, %{"board" => query, "stage" => stage_name, "title" => title, "description" => description})
      when is_binary(query) and is_binary(stage_name) and is_binary(title) and is_binary(description) do
    with {:ok, board} <- resolve_board(user, query),
         :ok <- Format.writable(board),
         {:ok, stage} <- intake_stage(board, stage_name),
         :ok <- present(title),
         {:ok, card} <- create(stage, %{"title" => title, "description" => description}, actor) do
      ref = Cards.ref(board, card)
      {:ok, "Added **#{ref}** · #{card.title} to **#{board.name} → #{stage.name}**\nLink: #{Format.card_url(board, ref)}"}
    end
  end

  def call(_user, _actor, _args) do
    {:error,
     "board, stage, title and description are all required. Call list_stages and ask the user which stage before adding a card."}
  end

  defp resolve_board(user, query) do
    case Boards.resolve_board(user, query) do
      {:ok, board} -> {:ok, board}
      {:error, choice} -> {:error, Format.board_choice_error(query, choice)}
    end
  end

  defp intake_stage(board, name) do
    case Boards.get_intake_stage(board, name) do
      {:ok, stage} ->
        {:ok, stage}

      {:error, :invalid_stage} ->
        names = board |> Boards.intake_stages() |> Enum.map_join(", ", & &1.name)
        {:error, "No stage '#{name}' on #{Format.board_label(board)}. Stages you can add to: #{names}."}
    end
  end

  defp present(title), do: if(String.trim(title) == "", do: {:error, "title can't be blank."}, else: :ok)

  defp create(stage, attrs, actor) do
    case Cards.create_card(stage, attrs, actor) do
      {:ok, card} -> {:ok, card}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, "Couldn't add the card: " <> error_sentence(changeset)}
    end
  end

  defp error_sentence(changeset), do: changeset |> ChangesetErrors.messages() |> Enum.join("; ")
end
