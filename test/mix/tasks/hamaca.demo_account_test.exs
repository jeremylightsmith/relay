defmodule Mix.Tasks.Hamaca.DemoAccountTest do
  # Not async: the task seeds an example copy (see `Hamaca.ExamplesTest`).
  use Hamaca.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureIO

  alias Hamaca.Repo
  alias Mix.Tasks.Hamaca.DemoAccount, as: Task
  alias Schemas.Board

  defp streaks_boards do
    Repo.all(from(b in Board, where: b.name == "Streaks (bare-minimum)" and is_nil(b.example_template)))
  end

  # Scenario 13
  test "prints the demo user and its board, and a second run leaves one board" do
    out = capture_io(fn -> Task.run(["--email", "review@example.com"]) end)
    [board] = streaks_boards()

    assert String.split(out, "\n", trim: true) == [
             "user review@example.com",
             "board Streaks (bare-minimum) (#{board.slug})"
           ]

    again = capture_io(fn -> Task.run(["--email", "review@example.com"]) end)
    [board] = streaks_boards()

    assert String.split(again, "\n", trim: true) == [
             "user review@example.com",
             "board Streaks (bare-minimum) (#{board.slug})"
           ]
  end

  # Scenario 14
  test "raises without --email when no demo login is configured" do
    assert_raise Mix.Error, "--email <email> is required (or set DEMO_LOGIN_EMAIL and DEMO_LOGIN_PASSWORD)", fn ->
      Task.run([])
    end
  end

  # Scenario 15
  test "Hamaca.Release.demo_account/0 raises ArgumentError when no demo login is configured" do
    assert_raise ArgumentError, "DEMO_LOGIN_EMAIL and DEMO_LOGIN_PASSWORD are not set", fn ->
      Hamaca.Release.demo_account()
    end
  end
end
