defmodule HamacaWeb.ConnectionsLive do
  @moduledoc """
  The user's Claude connections, `/account/connections` (RE521), reached from the avatar menu's
  **Connections** item (directly under Billing, never gated by it).

  Three cards:

    * **Claude** — the absolute MCP server URL (`HamacaWeb.OAuthMetadata.resource_url/0`, the
      only source of it) with a labelled Copy, and the two setup steps: claude.ai / Desktop /
      mobile add it as a custom connector; Claude Code runs `claude_code_command/1`, which has
      its own Copy.
    * **What Claude can do** — `Hamaca.Connections.capabilities/2` for the user's board count,
      worded for the `:connections` surface (RE529, card mockup 02),
      rendered by the shared `HamacaWeb.ConnectionComponents.claude_capabilities/1`.
    * **Connected** — the user's live grants (`Hamaca.Connections.list_grants/1`): client name,
      connected date and when it was last used, emphasised while within `@recent_seconds`; or a
      dashed empty state.

  Each row's **Revoke** (behind a `data-confirm`) sends `"revoke"` (`%{"id" => id}`) →
  `Hamaca.Connections.revoke_grant/2`, which signs that client out at once (its tokens are
  deleted) and keeps its past cards and comments; the row goes and a flash names the client.
  An id that doesn't parse, isn't in `@grants`, or is `{:error, :not_found}` flashes "That
  connection is already gone." and reloads the list — never a crash.

  `last_used_at` has no PubSub topic: a reload is enough.
  """

  use HamacaWeb, :live_view

  import HamacaWeb.ConnectionComponents, only: [claude_capabilities: 1, client_label: 1]

  alias Hamaca.Boards
  alias Hamaca.Connections
  alias HamacaWeb.OAuthMetadata
  alias HamacaWeb.TimeAgo

  # A "last used" time this recent is emphasised on the row.
  @recent_seconds 3600

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <:title>
        <span id="connections-title">Connections</span>
      </:title>
      <div id="connections-page" class="mx-auto max-w-xl px-4 py-8">
        <h1 class="m-0 text-[27px] font-semibold tracking-tight text-base-content">Connections</h1>
        <p class="mt-1 text-sm text-base-content/65">
          Talk to your boards from Claude: ask what's going on, add cards and comments, and clear what's waiting on you.
        </p>

        <section id="connections-claude" class="card mt-4 border border-base-300 bg-base-100 p-5">
          <div class="flex items-center gap-2">
            <span
              id="connections-claude-mark"
              class="flex size-8 items-center justify-center rounded-lg bg-secondary/15 text-secondary"
            >
              <.icon name="hero-sparkles" class="size-5 shrink-0" />
            </span>
            <div>
              <div class="font-semibold">Claude</div>
              <div class="text-xs text-base-content/65">
                Works in claude.ai, Claude Desktop, the Claude mobile app and Claude Code
              </div>
            </div>
          </div>

          <div class="mt-4 text-xs font-semibold text-base-content/65">MCP SERVER URL</div>
          <div class="join mt-1 w-full">
            <input
              id="connections-mcp-url"
              readonly
              value={@mcp_url}
              aria-label="MCP server URL"
              class="input input-sm join-item w-full font-mono text-[12.5px]"
            />
            <.copy_button
              id="connections-mcp-url-copy"
              text={@mcp_url}
              label="Copy MCP server URL"
              labelled
              class="join-item"
            />
          </div>

          <div class="mt-4 text-xs font-semibold text-base-content/65">ADD IT TO CLAUDE</div>
          <div
            id="connections-steps"
            class="mt-1 divide-y divide-base-300 rounded-box border border-base-300 text-sm"
          >
            <div class="flex items-start gap-3 p-3">
              <span class="badge badge-ghost badge-sm mt-0.5 font-mono">1</span>
              <div>
                <span class="font-medium">claude.ai, Desktop &amp; mobile:</span>
                Settings → Connectors → <span class="font-medium">Add custom connector</span>, then
                paste the URL. Claude opens Hamaca so you can approve the connection.
              </div>
            </div>
            <div class="flex items-start gap-3 p-3">
              <span class="badge badge-ghost badge-sm mt-0.5 font-mono">2</span>
              <div class="min-w-0 flex-1">
                <span class="font-medium">Claude Code:</span>
                run this once, then <span class="font-mono text-[12px]">/mcp</span>
                to sign in.
                <div class="mt-1.5 flex items-center gap-2 rounded-box bg-base-200 px-2.5 py-1.5">
                  <code
                    id="connections-claude-code-command"
                    class="min-w-0 flex-1 truncate font-mono text-[11.5px]"
                  >
                    {@claude_code_command}
                  </code>
                  <.copy_button
                    id="connections-claude-code-copy"
                    text={@claude_code_command}
                    label="Copy Claude Code command"
                  />
                </div>
              </div>
            </div>
          </div>
        </section>

        <section id="connections-what" class="card mt-4 border border-base-300 bg-base-100 p-5">
          <div class="font-semibold">What Claude can do</div>
          <div class="mt-1 text-xs text-base-content/65">
            Same for every connection. Everything is recorded on the card as <span class="font-medium">you</span>, marked <span class="badge badge-ghost badge-xs">via Claude</span>.
          </div>
          <.claude_capabilities id="connections" capabilities={@capabilities} variant={:list} />
        </section>

        <section id="connections-connected" class="card mt-4 border border-base-300 bg-base-100 p-5">
          <div class="flex items-center">
            <div class="flex-1 font-semibold">Connected</div>
            <span :if={@grants != []} id="connections-count" class="text-xs text-base-content/55">
              {connection_count(@grants)}
            </span>
          </div>

          <%= if @grants == [] do %>
            <div
              id="connections-empty"
              class="mt-3 rounded-box border border-dashed border-base-300 p-4 text-center text-sm text-base-content/65"
            >
              No Claude clients yet. Add the URL above to Claude and it will show up here.
            </div>
          <% else %>
            <div
              id="connections-list"
              class="mt-3 divide-y divide-base-300 rounded-box border border-base-300 text-sm"
            >
              <div
                :for={grant <- @grants}
                id={"connection-#{grant.id}"}
                class="flex items-center gap-3 p-3"
              >
                <.icon
                  name={client_icon(grant.oauth_client.client_name)}
                  class="size-5 shrink-0 text-base-content/55"
                />
                <div class="min-w-0 flex-1">
                  <div class="font-medium">{client_label(grant.oauth_client.client_name)}</div>
                  <div id={"connection-#{grant.id}-meta"} class="text-xs text-base-content/65">
                    Connected {Calendar.strftime(grant.connected_at, "%b %-d")} · last used
                    <.last_used now={@now} at={grant.last_used_at} />
                  </div>
                </div>
                <button
                  id={"connection-#{grant.id}-revoke"}
                  type="button"
                  class="btn btn-ghost btn-xs text-error"
                  phx-click="revoke"
                  phx-value-id={grant.id}
                  data-confirm={"Revoke #{client_label(grant.oauth_client.client_name)}? It will be signed out of Hamaca immediately."}
                >
                  Revoke
                </button>
              </div>
            </div>
            <div id="connections-revoke-note" class="mt-1.5 text-xs text-base-content/55">
              Revoking signs that client out immediately. Its past cards, comments, approvals and answers stay.
            </div>
          <% end %>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :now, DateTime, required: true
  attr :at, DateTime, default: nil

  defp last_used(%{at: nil} = assigns), do: ~H"never"

  defp last_used(assigns) do
    ~H"""
    <span class={recent?(@now, @at) && "font-medium text-base-content"}>
      {TimeAgo.ago(@now, @at)}
    </span>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    mcp_url = OAuthMetadata.resource_url()

    {:ok,
     socket
     |> assign(:page_title, "Connections")
     |> assign(:mcp_url, mcp_url)
     |> assign(:claude_code_command, claude_code_command(mcp_url))
     |> assign(:capabilities, user |> Boards.list_boards() |> length() |> Connections.capabilities(:connections))
     |> assign_grants()}
  end

  @impl true
  def handle_event("revoke", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with {grant_id, ""} <- Integer.parse(id),
         %{} = grant <- Enum.find(socket.assigns.grants, &(&1.id == grant_id)),
         :ok <- Connections.revoke_grant(user, grant_id) do
      {:noreply,
       socket
       |> put_flash(:info, "Signed #{client_label(grant.oauth_client.client_name)} out of Hamaca.")
       |> assign_grants()}
    else
      _gone -> {:noreply, socket |> put_flash(:error, "That connection is already gone.") |> assign_grants()}
    end
  end

  @doc "The one-line Claude Code command that adds Hamaca's MCP server at `url`."
  @spec claude_code_command(String.t()) :: String.t()
  def claude_code_command(url), do: "claude mcp add --transport http hamaca " <> url

  # Reloads the user's live grants and the clock their "last used" times are measured against.
  defp assign_grants(socket) do
    socket
    |> assign(:grants, Connections.list_grants(socket.assigns.current_scope.user))
    |> assign(:now, DateTime.utc_now())
  end

  defp recent?(now, at), do: DateTime.diff(now, at, :second) < @recent_seconds

  defp connection_count([_one]), do: "1 connection"
  defp connection_count(grants), do: "#{length(grants)} connections"

  defp client_icon(name) do
    if client_label(name) =~ ~r/claude code/i, do: "hero-command-line", else: "hero-globe-alt"
  end
end
