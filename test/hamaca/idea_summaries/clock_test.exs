defmodule Hamaca.IdeaSummaries.ClockTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.IdeaSummaries.Clock
  alias Hamaca.Repo
  alias Schemas.IdeaSummary

  # The clock is a `start_supervised!` GenServer (`$ancestors`, not `$callers`), so Swoosh test
  # deliveries never reach this process: these tests assert on `idea_summaries` rows instead.
  setup do
    Process.put(:app_url, "https://hamaca.test")

    board = insert(:board, name: "Relay Engineering", key: "RE", public_enabled: true)
    intake = insert(:stage, board: board, name: "Suggested")
    board = board |> Ecto.Changeset.change(public_intake_stage_id: intake.id) |> Repo.update!()

    a = insert(:user, email: "a@example.com")
    c = insert(:user, email: "dana@ortiz.studio", name: "Dana Ortiz")
    insert(:membership, board: board, user: a, email: a.email)
    insert(:card, stage: intake, posted_by_user_id: c.id, inserted_at: ~U[2026-12-22 09:00:00Z])

    %{a: a}
  end

  defp clock(now, opts \\ []) do
    opts = Keyword.merge([enabled: false, name: :"idea_summary_clock_#{System.unique_integer([:positive])}"], opts)
    allow!(start_supervised!({Clock, Keyword.put(opts, :now, fn -> now end)}))
  end

  defp tick(pid) do
    send(pid, :tick)
    _ = :sys.get_state(pid)
  end

  defp count, do: Repo.aggregate(IdeaSummary, :count)

  test "a tick before the send hour sends nothing" do
    pid = clock(~U[2026-12-22 13:59:00Z])

    tick(pid)

    assert count() == 0
  end

  test "a tick from the send hour on records today's summary", %{a: a} do
    pid = clock(~U[2026-12-22 14:05:00Z])

    tick(pid)

    assert [%IdeaSummary{user_id: user_id, summary_date: ~D[2026-12-22]}] = Repo.all(IdeaSummary)
    assert user_id == a.id
  end

  test "a tick while another node holds the lock does nothing" do
    other_node = start_supervised!({Postgrex, Keyword.drop(Repo.config(), [:pool, :pool_size])})
    Postgrex.query!(other_node, "SELECT pg_advisory_lock($1)", [Clock.lock_key()])
    pid = clock(~U[2026-12-22 14:05:00Z])

    tick(pid)

    assert count() == 0
  end

  test "lock_key/0 is an integer distinct from the billing clock's" do
    assert is_integer(Clock.lock_key())
    assert Clock.lock_key() != Hamaca.Billing.Clock.lock_key()
  end

  test "disabled, it schedules no tick" do
    pid = clock(~U[2026-12-22 14:05:00Z])
    assert %{timer: nil} = :sys.get_state(pid)
  end

  test "enabled, it schedules its first tick" do
    pid = clock(~U[2026-12-22 14:05:00Z], enabled: true)
    assert %{timer: timer} = :sys.get_state(pid)
    assert is_reference(timer)
  end
end
