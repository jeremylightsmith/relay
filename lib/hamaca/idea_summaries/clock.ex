defmodule Hamaca.IdeaSummaries.Clock do
  @moduledoc """
  The idea-summary clock (RE533): an hourly ticker that runs `Hamaca.IdeaSummaries.notify_due/1`
  for the UTC date once the hour has reached `Hamaca.IdeaSummaries.send_hour/0`. The later ticks
  of the day find every summary already recorded and send nothing, so a missed hour (a deploy, a
  restart) only delays the day's email.

  - Every tick takes a Postgres advisory lock (`lock_key/0`) inside `Repo.checkout/1`, so a
    multi-node deploy never double-runs and lock and unlock land on one connection.
  - The tick rescues, and `notify_due/1` isolates each board, so a DB blip cannot crash-loop the
    GenServer and one broken board never blocks the rest.

  Supervised with `enabled: Application.get_env(:hamaca, :idea_summary_clock, true)` — false in
  test, when no tick is ever scheduled; a test sends `:tick` itself.
  """

  use GenServer

  alias Hamaca.IdeaSummaries
  alias Hamaca.Repo

  require Logger

  @interval_ms to_timeout(hour: 1)
  # A crash-and-restart loop must not become a hot loop: the first tick waits too.
  @first_tick_ms 5_000
  # Arbitrary but fixed, and distinct from every other advisory lock (`Hamaca.Billing.Clock`'s).
  @lock_key 4_602_027

  @doc "The Postgres advisory lock key a tick holds."
  @spec lock_key() :: integer()
  def lock_key, do: @lock_key

  @doc """
  Starts the clock. Options: `:enabled` (default true), `:interval_ms` (default one hour),
  `:name` (default this module) and `:now` (a `(-> DateTime.t())`, default `&DateTime.utc_now/0`).
  """
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    enabled = Keyword.get(opts, :enabled, true)

    {:ok,
     %{
       enabled: enabled,
       interval: Keyword.get(opts, :interval_ms, @interval_ms),
       now: Keyword.get(opts, :now, &DateTime.utc_now/0),
       timer: if(enabled, do: schedule(@first_tick_ms))
     }}
  end

  @impl true
  def handle_info(:tick, state) do
    tick_rescued(state.now.())
    {:noreply, %{state | timer: if(state.enabled, do: schedule(state.interval))}}
  end

  defp schedule(ms), do: Process.send_after(self(), :tick, ms)

  defp tick_rescued(now) do
    if now.hour >= IdeaSummaries.send_hour(), do: tick(DateTime.to_date(now))
  rescue
    error -> Logger.error("IdeaSummaries.Clock: tick failed. " <> Exception.format(:error, error, __STACKTRACE__))
  end

  # Claims the advisory lock, then sends the day's summaries. `:skipped` when another node holds it.
  defp tick(date) do
    Repo.checkout(fn ->
      if lock?() do
        try do
          {:ok, IdeaSummaries.notify_due(date)}
        after
          unlock()
        end
      else
        :skipped
      end
    end)
  end

  defp lock? do
    %{rows: [[locked?]]} = Repo.query!("SELECT pg_try_advisory_lock($1)", [@lock_key])
    locked?
  end

  defp unlock, do: Repo.query!("SELECT pg_advisory_unlock($1)", [@lock_key])
end
