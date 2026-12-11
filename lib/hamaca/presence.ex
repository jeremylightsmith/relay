defmodule Hamaca.Presence do
  @moduledoc """
  Who is looking at a board's story map right now, and where their pointer is (RE257) — the
  app's first `Phoenix.Presence` context.

  Two board-scoped topics, both owned here:

    * `"story_map_presence:<board_id>"` — the roster, via Phoenix.Presence's own diff protocol
      (`%Phoenix.Socket.Broadcast{event: "presence_diff"}`).
    * `"story_map_cursor:<board_id>"` — the ephemeral cursor stream,
      `{:story_map_cursor, user_id, name, email, x, y}` and
      `{:story_map_cursor_gone, user_id}`.

  **Why neither goes through `Hamaca.Events`.** `Events.broadcast/2` calls
  `Hamaca.BoardWatch.bump/1` on *every* call, so routing cursor moves through it would advance
  the board version ~20 times a second per user and make the CLI refetch the whole board on
  every mouse twitch — the same write storm the batched `:card_log_appended` event exists to
  avoid. Presence and cursors are not domain mutations and must never bump the board version.
  `Hamaca.PresenceTest` pins that.

  **Only people viewing the story map are tracked** (interview decision 3): `HamacaWeb.BoardLive`
  calls `track_viewer/3` from mount only for `live_action == :story_map`, and the kanban board
  neither tracks nor subscribes. Untracking needs no code — Presence untracks on the tracked
  pid's exit, and the Board ↔ Story map switch is a `<.link navigate>`, which shuts the
  LiveView down.

  **Agent faces (RE526).** A local Claude working the map through `/api/story-map` (the
  `./hamaca map` CLI) joins the roster as a violet face: `touch_agent/3` starts or refreshes one
  `Hamaca.Presence.AgentSession` per `{board_id, api_key_id}` (under
  `Hamaca.Presence.AgentSupervisor`, registered in `Hamaca.Presence.AgentRegistry`), tracked
  under the key `"ai:<api_key_id>"`. It leaves `agent_idle_ms/0` after the last call; nothing is
  persisted. There is still **no agent cursor**, and runner/flow agents never call
  `/api/story-map`, so they never appear — their activity stays visible through the card owner
  avatars and the run panel.

  **Naming.** `use Phoenix.Presence` already injects `track/3` and `list/1`, so this module's
  public roster API is `track_viewer/3` and `list_people/1` rather than the shorter names —
  a second clause at the same arity would be a compile warning, and this suite treats warnings
  as errors.
  """

  # `use Phoenix.Presence` must come BEFORE `use Boundary`: both macros stash their opts in the
  # same `@opts` module attribute, and `Boundary.Definition`'s `@before_compile` reads whatever
  # `@opts` holds at the END of the module body. Boundary second means its own opts (`deps:
  # [Schemas]`) are what survive; Phoenix.Presence second would leave Boundary reading
  # `otp_app`/`pubsub_server` as bogus boundary options (a real "unknown option" warning, fatal
  # under this suite's `--warnings-as-errors`). Phoenix.Presence's own use of `@opts` is safe
  # either way: it is read inside `child_spec/1`, which is compiled (and its `@opts` value
  # captured) at the point `use Phoenix.Presence` expands, not at the end of the module.
  use Phoenix.Presence, otp_app: :hamaca, pubsub_server: Hamaca.PubSub
  use Boundary, deps: [Schemas, Hamaca.Repo], exports: [AgentSupervisor]

  alias Hamaca.Presence.AgentSupervisor
  alias Schemas.ApiKey
  alias Schemas.User

  @agent_prefix "ai:"

  @pubsub Hamaca.PubSub

  @doc """
  Tracks `pid` as a viewer of `board_id`'s story map.

  Keyed by the **user id**, so one person with three tabs is one roster entry and one avatar;
  `joined_at` breaks the roster's sort ties and is taken from the person's earliest live tab.
  """
  def track_viewer(pid, board_id, %User{} = user) do
    track(pid, presence_topic(board_id), to_string(user.id), %{
      name: user.name,
      email: user.email,
      avatar_url: user.avatar_url,
      joined_at: System.system_time(:millisecond)
    })
  end

  @doc "Subscribes the calling process to `board_id`'s roster AND cursor topics."
  def subscribe(board_id) do
    :ok = Phoenix.PubSub.subscribe(@pubsub, presence_topic(board_id))
    :ok = Phoenix.PubSub.subscribe(@pubsub, cursor_topic(board_id))
  end

  @doc """
  The roster for `board_id`: one entry per **person** regardless of tab count, plus one per
  agent session, sorted by `joined_at` then a tiebreak (the integer `user_id` for a human, the
  string key for an agent) so every viewer renders the stack in the same order.

  A human entry is `%{actor: :human, user_id:, name:, email:, avatar_url:}`; an agent entry is
  `%{actor: :ai, key: "ai:<api_key_id>", label:}`.
  """
  def list_people(board_id) do
    board_id
    |> presence_topic()
    |> list()
    |> Enum.map(fn {key, %{metas: metas}} -> {tiebreak(key), Enum.min_by(metas, & &1.joined_at)} end)
    |> Enum.sort_by(fn {tiebreak, meta} -> {meta.joined_at, tiebreak} end)
    |> Enum.map(&person/1)
  end

  defp tiebreak(@agent_prefix <> _id = key), do: key
  defp tiebreak(user_id), do: String.to_integer(user_id)

  defp person({key, %{actor: :ai} = meta}) when is_binary(key), do: %{actor: :ai, key: key, label: meta.label}

  defp person({user_id, meta}) do
    %{actor: :human, user_id: user_id, name: meta.name, email: meta.email, avatar_url: meta.avatar_url}
  end

  @doc "How long an agent face stays on the roster after its last `/api/story-map` call."
  @spec agent_idle_ms() :: pos_integer()
  def agent_idle_ms, do: 60_000

  @doc """
  Puts (or keeps) `api_key`'s agent face on `board_id`'s roster for another idle window.

  A live session is found in the Registry and re-armed with a cast; otherwise one is started
  **synchronously**, so the roster entry exists when this returns. `opts[:idle_ms]` (default
  `agent_idle_ms/0`) applies when a session starts. Never raises: presence can never fail the
  request that triggered it.
  """
  @spec touch_agent(integer(), ApiKey.t(), keyword()) :: :ok
  def touch_agent(board_id, %ApiKey{} = api_key, opts \\ []) do
    case whereis_agent(board_id, api_key.id) do
      nil -> start_agent(board_id, api_key, Keyword.get(opts, :idle_ms, agent_idle_ms()))
      pid -> GenServer.cast(pid, :touch)
    end

    :ok
  rescue
    _error -> :ok
  catch
    :exit, _reason -> :ok
  end

  defp start_agent(board_id, api_key, idle_ms) do
    args = %{board_id: board_id, api_key_id: api_key.id, label: agent_label(api_key), idle_ms: idle_ms}

    case AgentSupervisor.start_session(args) do
      {:error, {:already_started, pid}} -> GenServer.cast(pid, :touch)
      _started_or_failed -> :ok
    end
  end

  @doc """
  The agent face's label, `"<name>'s terminal"`: the key creator's name, else their email, else
  (no creator) the key's own name. Computed in the caller so the session never queries.
  """
  @spec agent_label(ApiKey.t()) :: String.t()
  def agent_label(%ApiKey{} = api_key) do
    owner =
      case Hamaca.Repo.preload(api_key, :created_by) do
        %ApiKey{created_by: %User{} = user} -> user.name || user.email
        %ApiKey{name: name} -> name
      end

    "#{owner}'s terminal"
  end

  @doc "The roster key an agent session is tracked under: `\"ai:<api_key_id>\"`."
  @spec agent_key(integer()) :: String.t()
  def agent_key(api_key_id), do: @agent_prefix <> Integer.to_string(api_key_id)

  @doc "The agent session pid for `{board_id, api_key_id}`, or nil."
  @spec whereis_agent(integer(), integer()) :: pid() | nil
  def whereis_agent(board_id, api_key_id) do
    case Registry.lookup(__MODULE__.AgentRegistry, {board_id, api_key_id}) do
      [{pid, _value}] -> pid
      [] -> nil
    end
  end

  @doc """
  Relays one cursor position. `x`/`y` are raw pixels in the map's scrollable **content** space
  (see `assets/js/hooks/story_map_cursors.js`).

  `email` travels in the message because the receiver derives the person's identity colour from
  it (`HamacaWeb.CoreComponents.identity_color/1`) — reading it off the roster instead would race
  the presence diff, which Phoenix computes in an async task.
  """
  def broadcast_cursor(board_id, %User{} = user, x, y) when is_integer(x) and is_integer(y) do
    fire(board_id, {:story_map_cursor, user.id, user.name, user.email, x, y})
  end

  @doc "Tells every viewer to drop `user_id`'s cursor."
  def broadcast_cursor_gone(board_id, user_id) when is_integer(user_id) do
    fire(board_id, {:story_map_cursor_gone, user_id})
  end

  @doc "The roster topic for `board_id`."
  def presence_topic(board_id), do: "story_map_presence:#{board_id}"

  @doc "The cursor topic for `board_id`."
  def cursor_topic(board_id), do: "story_map_cursor:#{board_id}"

  # Fire-and-forget, mirroring Hamaca.Events.broadcast/2: a PubSub failure can never fail the
  # interaction that triggered it, and a dropped cursor frame is invisible at 20 Hz.
  defp fire(board_id, message) do
    _ = Phoenix.PubSub.broadcast(@pubsub, cursor_topic(board_id), message)
    :ok
  end
end
