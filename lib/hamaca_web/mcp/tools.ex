defmodule HamacaWeb.Mcp.Tools do
  @moduledoc """
  The registry of MCP tools (RE519) — the one list `tools/list` advertises and `tools/call`
  dispatches against (ADR 0015). Four tools read (RE519). RE520 adds the `list_stages` helper (a
  read that lists the stages `add_card` may target) and two writes — `add_card` adds a card to a
  stage the user chose, `add_comment` comments — each recorded as the user, marked "via Claude". Nothing reachable from here approves, rejects, answers or moves.
  """

  alias HamacaWeb.Mcp.Tools.AddCard
  alias HamacaWeb.Mcp.Tools.AddComment
  alias HamacaWeb.Mcp.Tools.BoardStatus
  alias HamacaWeb.Mcp.Tools.GetCard
  alias HamacaWeb.Mcp.Tools.ListBoards
  alias HamacaWeb.Mcp.Tools.ListStages
  alias HamacaWeb.Mcp.Tools.NeedsMe

  @tools [ListBoards, BoardStatus, NeedsMe, GetCard, ListStages, AddCard, AddComment]

  @doc "Every tool module, in `tools/list` order."
  @spec all() :: [module()]
  def all, do: @tools

  @doc "The tool module named `name`, or `:error`."
  @spec fetch(String.t()) :: {:ok, module()} | :error
  def fetch(name) do
    case Enum.find(@tools, &(&1.name() == name)) do
      nil -> :error
      tool -> {:ok, tool}
    end
  end

  @doc "The `tools/list` entries."
  @spec list() :: [%{name: String.t(), description: String.t(), inputSchema: map()}]
  def list do
    for tool <- @tools, do: %{name: tool.name(), description: tool.description(), inputSchema: tool.input_schema()}
  end
end
