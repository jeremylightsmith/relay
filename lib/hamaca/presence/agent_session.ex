defmodule Hamaca.Presence.AgentSession do
  @moduledoc """
  One local Claude session working a board's story map through `/api/story-map` (RE526): a
  roster entry keyed `"ai:<api_key_id>"` on `"story_map_presence:<board_id>"`, alive while the
  terminal keeps calling and gone `idle_ms` after the last call.

  There is no untrack: Phoenix.Presence untracks the tracked pid on exit, so stopping `:normal`
  is the whole leave. The session never touches the database — `label` is computed by the
  caller (`Hamaca.Presence.agent_label/1`).
  """

  use GenServer, restart: :temporary

  alias Hamaca.Presence

  def start_link(%{board_id: board_id, api_key_id: api_key_id} = args) do
    GenServer.start_link(__MODULE__, args, name: via(board_id, api_key_id))
  end

  @doc "The Registry name for `{board_id, api_key_id}`'s session."
  def via(board_id, api_key_id), do: {:via, Registry, {Presence.AgentRegistry, {board_id, api_key_id}}}

  @impl true
  def init(%{board_id: board_id, api_key_id: api_key_id, label: label, idle_ms: idle_ms}) do
    {:ok, _ref} =
      Presence.track(self(), Presence.presence_topic(board_id), Presence.agent_key(api_key_id), %{
        actor: :ai,
        label: label,
        joined_at: System.system_time(:millisecond)
      })

    {:ok, arm(%{idle_ms: idle_ms, timer: nil, token: nil})}
  end

  @impl true
  def handle_cast(:touch, state), do: {:noreply, arm(state)}

  @impl true
  def handle_info({:idle, token}, %{token: token} = state), do: {:stop, :normal, state}

  # A stale timeout: it was already in the mailbox when a touch re-armed the timer.
  def handle_info({:idle, _stale}, state), do: {:noreply, state}

  defp arm(%{idle_ms: idle_ms, timer: old} = state) do
    if old, do: Process.cancel_timer(old)
    token = make_ref()
    %{state | timer: Process.send_after(self(), {:idle, token}, idle_ms), token: token}
  end
end
