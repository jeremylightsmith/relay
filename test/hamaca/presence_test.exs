defmodule Hamaca.PresenceTest do
  @moduledoc """
  RE257 — the presence context. Two topics, both deliberately outside `Hamaca.Events`: the
  write-storm guard (`BoardWatch.version/1` must not move) is the load-bearing assertion here,
  because routing a 20 Hz cursor through `Events.broadcast/2` would make the CLI refetch the
  whole board on every mouse twitch.
  """
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.BoardWatch
  alias Hamaca.Presence
  alias Hamaca.StoryMap
  alias Phoenix.Socket.Broadcast

  setup do
    user = insert(:user)
    board = Boards.get_or_create_default_board(user)
    %{user: user, board: board}
  end

  # A stand-in for a browser tab: a real, separately-killable process to track.
  defp tab(id), do: start_supervised!({Agent, fn -> :ok end}, id: id)

  describe "the roster" do
    test "one person with two tabs is ONE roster entry", %{user: user, board: board} do
      {:ok, _ref} = Presence.track_viewer(tab(:tab_a), board.id, user)
      {:ok, _ref} = Presence.track_viewer(tab(:tab_b), board.id, user)

      assert [person] = Presence.list_people(board.id)

      assert person == %{
               actor: :human,
               user_id: user.id,
               name: user.name,
               email: user.email,
               avatar_url: user.avatar_url
             }
    end

    test "two people are two entries, sorted deterministically", %{user: user, board: board} do
      other = insert(:user)
      {:ok, _ref} = Presence.track_viewer(tab(:tab_a), board.id, user)
      {:ok, _ref} = Presence.track_viewer(tab(:tab_b), board.id, other)

      assert [%{user_id: first}, %{user_id: second}] = Presence.list_people(board.id)
      assert first == user.id
      assert second == other.id
    end

    test "a diff reaches subscribers, and a dead tab leaves the roster", %{user: user, board: board} do
      :ok = Presence.subscribe(board.id)
      pid = tab(:tab_a)
      {:ok, _ref} = Presence.track_viewer(pid, board.id, user)

      assert_receive %Broadcast{event: "presence_diff", payload: %{joins: joins}}, 1000
      assert map_size(joins) == 1

      :ok = Agent.stop(pid)

      assert_receive %Broadcast{event: "presence_diff", payload: %{leaves: leaves}}, 1000
      assert map_size(leaves) == 1
      assert Presence.list_people(board.id) == []
    end
  end

  describe "the agent face (RE526)" do
    setup %{board: board} do
      dana = insert(:user, name: "Dana Kim")
      {:ok, %{api_key: key}} = Hamaca.ApiKeys.create_key(board, dana)
      %{dana: dana, key: key}
    end

    test "agent_idle_ms/0 is the one 60s idle window" do
      assert Presence.agent_idle_ms() == 60_000
    end

    test "a touch puts one AI entry on the roster", %{board: board, key: key} do
      assert Presence.touch_agent(board.id, key) == :ok

      assert Presence.list_people(board.id) == [
               %{actor: :ai, key: "ai:#{key.id}", label: "Dana Kim's terminal"}
             ]
    end

    test "repeat touches refresh the same session rather than adding entries",
         %{board: board, key: key} do
      :ok = Presence.touch_agent(board.id, key)
      pid = Presence.whereis_agent(board.id, key.id)
      assert is_pid(pid)

      :ok = Presence.touch_agent(board.id, key)
      :ok = Presence.touch_agent(board.id, key)

      assert [%{actor: :ai}] = Enum.filter(Presence.list_people(board.id), &(&1.actor == :ai))
      assert Presence.whereis_agent(board.id, key.id) == pid
    end

    test "the session leaves the roster after the idle window", %{board: board, key: key} do
      :ok = Presence.subscribe(board.id)
      :ok = Presence.touch_agent(board.id, key, idle_ms: 50)
      pid = Presence.whereis_agent(board.id, key.id)
      ref = Process.monitor(pid)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1000

      ai_key = "ai:#{key.id}"
      assert_receive %Broadcast{event: "presence_diff", payload: %{leaves: %{^ai_key => _}}}, 1000
      assert Presence.list_people(board.id) == []
    end

    test "a touch before the timer fires re-arms the idle window", %{board: board, key: key} do
      :ok = Presence.touch_agent(board.id, key, idle_ms: 200)
      pid = Presence.whereis_agent(board.id, key.id)
      ref = Process.monitor(pid)

      :ok = Presence.touch_agent(board.id, key)
      _ = :sys.get_state(pid)

      refute_receive {:DOWN, ^ref, :process, ^pid, _}, 100
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1000
    end

    test "agent_label/1 falls back to the creator's email, then the key's name", %{board: board} do
      ops = insert(:user, name: nil, email: "ops@acme.co")
      {:ok, %{api_key: ops_key}} = Hamaca.ApiKeys.create_key(board, ops)
      assert Presence.agent_label(ops_key) == "ops@acme.co's terminal"

      ci_key = insert(:api_key, board: board, created_by: nil, name: "CI key")
      assert Presence.agent_label(ci_key) == "CI key's terminal"
    end

    test "a human viewer and an agent are both listed, in joined_at order",
         %{user: user, board: board, key: key} do
      {:ok, _ref} = Presence.track_viewer(tab(:tab_a), board.id, user)
      :ok = Presence.touch_agent(board.id, key)

      assert Presence.list_people(board.id) == [
               %{
                 actor: :human,
                 user_id: user.id,
                 name: user.name,
                 email: user.email,
                 avatar_url: user.avatar_url
               },
               %{actor: :ai, key: "ai:#{key.id}", label: "Dana Kim's terminal"}
             ]
    end

    test "a touch leaves the board version alone", %{board: board, key: key} do
      before = BoardWatch.version(board.id)

      :ok = Presence.touch_agent(board.id, key)

      assert BoardWatch.version(board.id) == before
    end
  end

  describe "the cursor stream" do
    test "broadcast_cursor/4 reaches a subscriber with the hue seed", %{user: user, board: board} do
      :ok = Presence.subscribe(board.id)

      assert Presence.broadcast_cursor(board.id, user, 120, 340) == :ok

      user_id = user.id
      email = user.email
      assert_receive {:story_map_cursor, ^user_id, _name, ^email, 120, 340}
    end

    test "broadcast_cursor_gone/2 reaches a subscriber", %{user: user, board: board} do
      :ok = Presence.subscribe(board.id)

      assert Presence.broadcast_cursor_gone(board.id, user.id) == :ok

      user_id = user.id
      assert_receive {:story_map_cursor_gone, ^user_id}
    end
  end

  describe "the write-storm guard" do
    test "tracking, a cursor and a view write all leave the board version alone",
         %{user: user, board: board} do
      before = BoardWatch.version(board.id)

      {:ok, _ref} = Presence.track_viewer(tab(:tab_a), board.id, user)
      :ok = Presence.broadcast_cursor(board.id, user, 1, 2)
      {:ok, _view} = StoryMap.put_view(board, "tray_open", false)

      assert BoardWatch.version(board.id) == before
    end
  end
end
