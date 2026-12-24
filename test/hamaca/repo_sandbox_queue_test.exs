defmodule Hamaca.RepoSandboxQueueTest do
  @moduledoc """
  A test's processes share one sandbox connection, so a query can wait behind another one. On a
  loaded machine that wait runs well past DBConnection's default, and the query is dropped.
  """
  use Hamaca.DataCase, async: true

  # Longer than the default drop (queue_target * 2, checked every queue_interval).
  @hold_ms 2_500

  test "a query waits out a busy sandbox connection instead of being dropped" do
    test_pid = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          send(test_pid, :holding)
          Process.sleep(@hold_ms)
        end)
      end)

    assert_receive :holding, 10_000
    assert %{rows: [[1]]} = Repo.query!("SELECT 1")
    assert {:ok, :ok} = Task.await(holder, 10_000)
  end
end
