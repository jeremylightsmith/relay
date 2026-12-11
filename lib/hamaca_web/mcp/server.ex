defmodule HamacaWeb.Mcp.Server do
  @moduledoc """
  The MCP server's JSON-RPC 2.0 dispatch (RE519, ADR 0015), in streamable HTTP's **stateless
  JSON mode**: one request in, one JSON reply out — no SSE stream and no `Mcp-Session-Id`.

  `handle/3` takes the decoded message, the authenticated user and the actor writes are recorded
  as (`/mcp`'s `{:user, id, via: :claude}`, RE520), and returns `{:reply, map}`, or `:accepted`
  for a notification (a message with no `"id"`). Methods: `initialize` (which also hands the
  model `instructions/0`), `ping`, `tools/list` and `tools/call` (dispatched through
  `HamacaWeb.Mcp.Tools`).
  """

  alias Hamaca.Activity
  alias HamacaWeb.Mcp.Tools
  alias Schemas.User

  @protocol_versions ["2025-11-25", "2025-06-18", "2025-03-26"]

  @invalid_request -32_600
  @method_not_found -32_601
  @invalid_params -32_602

  @doc "The MCP protocol versions this server speaks, newest first."
  @spec protocol_versions() :: [String.t()]
  def protocol_versions, do: @protocol_versions

  @doc "The JSON-RPC error code for a message that is not a JSON-RPC request object."
  @spec invalid_request_code() :: integer()
  def invalid_request_code, do: @invalid_request

  @doc """
  How the model should behave on this server (RE520), returned by `initialize`: ask for the stage
  before adding a card, ask which board when a name is ambiguous, and always name the board and
  link the cards. RE529: approve and answer run when the user asks clearly; `reject` and `move`
  wait for a yes on the shown transition; `reject` needs a note; answers go one question at a time
  in chat, then in one call; and every action passes `seen`, re-asking when the card changed.
  """
  @spec instructions() :: String.t()
  def instructions do
    """
    You are connected to the user's Hamaca boards.

    - Before calling `add_card`, call `list_stages` and ask the user which stage the card goes in — never guess it. Then show them the title and description you drafted and confirm before creating the card.
    - If a board name matches more than one board, ask the user which board (by name and key) before asking for the stage.
    - Approve and answer run when the user asks clearly. Before `reject` or `move`, show the card and the transition (e.g. "HM88 Deploy:Review → back to Deploy") and wait for a yes.
    - `reject` needs a note. If the user gave no reason, ask for one and don't call the tool.
    - For `answer`, go through the open questions one at a time in chat, then send every answer in one call, in question order. List the answers back as you send them.
    - Always pass `seen`, the `Version` from the latest `get_card` / `needs_me`. If a tool says the card changed, show the user what changed and ask again.
    - Name the board you read from, and include card links in every reply.
    """
  end

  @spec handle(map() | :batch, User.t(), Activity.actor()) :: {:reply, map()} | :accepted
  def handle(%{"jsonrpc" => "2.0", "method" => method} = message, %User{} = user, actor) when is_binary(method) do
    case Map.fetch(message, "id") do
      {:ok, id} -> {:reply, respond(id, dispatch(method, Map.get(message, "params"), user, actor))}
      :error -> :accepted
    end
  end

  def handle(_message, _user, _actor), do: {:reply, respond(nil, {:error, @invalid_request, "Invalid Request"})}

  defp dispatch("initialize", params, _user, _actor) do
    requested = params_map(params)["protocolVersion"]
    version = if requested in @protocol_versions, do: requested, else: hd(@protocol_versions)

    {:ok,
     %{
       protocolVersion: version,
       capabilities: %{tools: %{}},
       serverInfo: %{name: "Hamaca", version: app_version()},
       instructions: instructions()
     }}
  end

  defp dispatch("ping", _params, _user, _actor), do: {:ok, %{}}

  defp dispatch("tools/list", _params, _user, _actor), do: {:ok, %{tools: Tools.list()}}

  defp dispatch("tools/call", params, user, actor) do
    params = params_map(params)

    with name when is_binary(name) <- params["name"],
         {:ok, tool} <- Tools.fetch(name) do
      case tool.call(user, actor, params_map(params["arguments"])) do
        {:ok, text} -> {:ok, tool_result(text, false)}
        {:error, sentence} -> {:ok, tool_result(sentence, true)}
      end
    else
      _unknown -> {:error, @invalid_params, "Unknown tool: #{inspect(params["name"])}"}
    end
  end

  defp dispatch(method, _params, _user, _actor), do: {:error, @method_not_found, "Method not found: #{method}"}

  defp tool_result(text, error?), do: %{content: [%{type: "text", text: text}], isError: error?}

  defp params_map(params) when is_map(params), do: params
  defp params_map(_params), do: %{}

  defp respond(id, {:ok, result}), do: %{jsonrpc: "2.0", id: id, result: result}
  defp respond(id, {:error, code, message}), do: %{jsonrpc: "2.0", id: id, error: %{code: code, message: message}}

  defp app_version, do: :hamaca |> Application.spec(:vsn) |> to_string()
end
