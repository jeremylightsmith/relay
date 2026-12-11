defmodule Hamaca.Presence.AgentSupervisor do
  @moduledoc """
  DynamicSupervisor for the story map's agent faces (RE526): one
  `Hamaca.Presence.AgentSession` per `{board_id, api_key_id}`, each registered in
  `Hamaca.Presence.AgentRegistry`. Sessions are `restart: :temporary` — an idle session exits
  `:normal` and stays gone until the next `Hamaca.Presence.touch_agent/3`.

  Touches no database, so it starts in every environment, including test.
  """

  use DynamicSupervisor

  alias Hamaca.Presence.AgentSession

  def start_link(opts) do
    DynamicSupervisor.start_link(__MODULE__, :ok, Keyword.put_new(opts, :name, __MODULE__))
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  @doc "Starts one agent session (`AgentSession.start_link/1`'s map)."
  @spec start_session(map()) :: DynamicSupervisor.on_start_child()
  def start_session(args), do: DynamicSupervisor.start_child(__MODULE__, {AgentSession, args})
end
