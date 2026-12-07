defmodule HamacaWeb.Mcp.Tool do
  @moduledoc """
  One MCP tool (RE519). `HamacaWeb.Mcp.Tools` lists the implementations; `HamacaWeb.Mcp.Server`
  advertises them on `tools/list` and dispatches `tools/call` to `call/3`.

  `call/3` acts as `user` (membership is the only access rule) and returns markdown for the model
  to relay. `actor` is who a write is recorded as — `/mcp`'s `{:user, id, via: :claude}` (RE520);
  the read tools ignore it. `{:error, sentence}` is a reply the model should read back to the human — it becomes
  `isError: true` with the sentence as the text, not a protocol error.
  """

  alias Schemas.User

  @doc "The tool's name on the wire, e.g. `\"board_status\"`."
  @callback name() :: String.t()

  @doc "Written for the model: when to use the tool, and how to reply."
  @callback description() :: String.t()

  @doc "The JSON Schema (`type: \"object\"`) of the tool's arguments."
  @callback input_schema() :: map()

  @doc "Runs the tool as `user`, recording any write as `actor`."
  @callback call(User.t(), Hamaca.Activity.actor(), map()) :: {:ok, String.t()} | {:error, String.t()}
end
