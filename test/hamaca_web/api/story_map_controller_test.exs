defmodule HamacaWeb.Api.StoryMapControllerTest do
  use HamacaWeb.ConnCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Events
  alias Hamaca.Presence
  alias Hamaca.Repo
  alias Hamaca.StoryMap
  alias Schemas.Card

  setup %{conn: conn} do
    user = insert(:user)
    {:ok, board} = Boards.create_board(user, %{name: "Map", key: "MP", slug: unique_slug("map")})
    {:ok, %{token: token, api_key: api_key}} = Hamaca.ApiKeys.create_key(board, user)

    authed =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")

    intake = Boards.intake_stage(board)
    {:ok, a1} = StoryMap.create_activity(board, %{name: "Plan the work", position: 1})
    {:ok, s1} = StoryMap.create_step(a1, %{name: "Capture ideas", position: 1})
    {:ok, s2} = StoryMap.create_step(a1, %{name: "Shape a story", position: 2})
    [r1 | _] = StoryMap.list_releases(board)

    card_a = mapped_card(intake, "Card A", s2, r1)
    card_b = mapped_card(intake, "Card B", s2, r1)
    {:ok, unmapped} = Cards.create_card(intake, %{title: "Unmapped"})

    :ok = Events.subscribe(board.id)

    {:ok,
     conn: authed,
     bare: conn,
     board: board,
     user: user,
     api_key: api_key,
     intake: intake,
     a1: a1,
     s1: s1,
     s2: s2,
     r1: r1,
     card_a: card_a,
     card_b: card_b,
     unmapped: unmapped}
  end

  defp mapped_card(stage, title, step, release) do
    {:ok, card} = Cards.create_card(stage, %{title: title})
    {:ok, card} = StoryMap.assign_card(card, %{story_step_id: step.id, release_id: release.id})
    card
  end

  defp ref(board, card), do: Card.ref(board, card)

  defp error(conn, status), do: conn |> json_response(status) |> Map.fetch!("error")

  defp data(conn, status), do: conn |> json_response(status) |> Map.fetch!("data")

  defp json(conn, method, path, body), do: dispatch(conn, @endpoint, method, path, Jason.encode!(body))

  defp activity_names(board), do: board |> StoryMap.list_activities() |> Enum.map(& &1.name)

  defp step_ids(board, activity),
    do: board |> StoryMap.list_steps() |> Enum.filter(&(&1.story_activity_id == activity.id)) |> Enum.map(& &1.id)

  defp release_names(board), do: board |> StoryMap.list_releases() |> Enum.map(& &1.name)

  defp cell_ids(board, step, release) do
    board
    |> StoryMap.list_mapped_cards()
    |> Enum.filter(&(&1.story_step_id == step.id and &1.release_id == release.id))
    |> Enum.map(& &1.id)
  end

  # Drops the broadcasts a test's own setup writes sent, so a refute sees only the request's.
  defp flush_story_map_changed do
    receive do
      {:story_map_changed, _board_id} -> flush_story_map_changed()
    after
      0 -> :ok
    end
  end

  defp board_card_count(board), do: board |> Cards.list_cards() |> length()

  defp foreign_board(user) do
    {:ok, other} = Boards.create_board(user, %{name: "Other", key: "OT", slug: unique_slug("other")})
    other
  end

  describe "GET /api/story-map" do
    # Scenario 1
    test "returns the structure, the mapped cards in cell order and the unmapped count",
         %{conn: conn, board: board, a1: a1, s1: s1, s2: s2, r1: r1, card_a: card_a, card_b: card_b, intake: intake} do
      map = conn |> get(~p"/api/story-map") |> data(200)

      assert [activity] = map["activities"]
      assert activity["id"] == a1.id
      assert activity["name"] == "Plan the work"

      assert activity["steps"] == [
               %{"id" => s1.id, "name" => "Capture ideas", "position" => 1, "activity_id" => a1.id},
               %{"id" => s2.id, "name" => "Shape a story", "position" => 2, "activity_id" => a1.id}
             ]

      assert Enum.map(map["releases"], & &1["name"]) == Schemas.Release.seed_names()
      assert hd(map["releases"])["id"] == r1.id

      assert Enum.map(map["cards"], & &1["ref"]) == [ref(board, card_a), ref(board, card_b)]

      for card <- map["cards"] do
        assert card["step_id"] == s2.id
        assert card["release_id"] == r1.id
        assert card["activity_id"] == a1.id
        assert card["mapped"] == true
        assert card["stage"] == intake.name
        assert is_binary(card["status"])
      end

      assert Enum.map(map["cards"], & &1["position"]) == [1, 2]
      assert map["unmapped_count"] == 1
    end
  end

  describe "authentication" do
    # Scenario 2
    test "no authorization header is 401 on reads and writes", %{bare: bare} do
      assert bare |> get(~p"/api/story-map") |> error(401) |> Map.fetch!("code") == "unauthorized"

      assert bare |> post(~p"/api/story-map/activities", %{name: "X"}) |> error(401) |> Map.fetch!("code") ==
               "unauthorized"
    end
  end

  describe "activities" do
    # Scenario 3
    test "POST creates an activity before an anchor and broadcasts", %{conn: conn, board: board, a1: a1} do
      board_id = board.id
      created = conn |> json(:post, ~p"/api/story-map/activities", %{name: "Onboard", before: a1.id}) |> data(201)

      assert created["name"] == "Onboard"
      assert created["position"] == 1
      assert created["steps"] == []
      assert_receive {:story_map_changed, ^board_id}
      assert activity_names(board) == ["Onboard", "Plan the work"]
    end

    # Scenario 4
    test "PATCH renames and broadcasts", %{conn: conn, board: board, a1: a1} do
      board_id = board.id
      updated = conn |> json(:patch, ~p"/api/story-map/activities/#{a1.id}", %{name: "Plan"}) |> data(200)

      assert updated["name"] == "Plan"
      assert length(updated["steps"]) == 2
      assert_receive {:story_map_changed, ^board_id}
      assert activity_names(board) == ["Plan"]
    end

    test "PATCH with nothing to change is 422 invalid_request", %{conn: conn, a1: a1} do
      err = conn |> json(:patch, ~p"/api/story-map/activities/#{a1.id}", %{}) |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "send at least one of: name, before, after"}
    end

    test "PATCH with both before and after is 422", %{conn: conn, a1: a1} do
      err = conn |> json(:patch, ~p"/api/story-map/activities/#{a1.id}", %{before: a1.id, after: a1.id}) |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "send before or after, not both"}
    end

    test "PATCH with a blank name and a valid anchor is 422 and does not move the activity",
         %{conn: conn, board: board, a1: a1} do
      {:ok, a2} = StoryMap.create_activity(board, %{name: "Ship", position: 2})

      flush_story_map_changed()
      err = conn |> json(:patch, ~p"/api/story-map/activities/#{a2.id}", %{name: "", before: a1.id}) |> error(422)

      assert err["code"] == "invalid"
      assert activity_names(board) == ["Plan the work", "Ship"]
      refute_received {:story_map_changed, _board_id}
    end

    test "PATCH with an anchor that is not an activity of this board is 422", %{conn: conn, a1: a1} do
      err = conn |> json(:patch, ~p"/api/story-map/activities/#{a1.id}", %{after: "abc"}) |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "before/after must name an activity on this board"}
    end

    # Scenario 5
    test "a foreign or non-integer path id is 404 and leaves the foreign activity unchanged",
         %{conn: conn, user: user} do
      other = foreign_board(user)
      {:ok, foreign} = StoryMap.create_activity(other, %{name: "Theirs", position: 1})

      assert conn
             |> json(:patch, ~p"/api/story-map/activities/#{foreign.id}", %{name: "Mine"})
             |> error(404)
             |> Map.fetch!("code") == "not_found"

      assert conn |> delete(~p"/api/story-map/activities/#{foreign.id}") |> error(404) |> Map.fetch!("code") ==
               "not_found"

      assert conn
             |> json(:patch, ~p"/api/story-map/activities/abc", %{name: "Mine"})
             |> error(404)
             |> Map.fetch!("code") == "not_found"

      assert activity_names(other) == ["Theirs"]
    end

    test "DELETE removes an empty activity", %{conn: conn, board: board} do
      {:ok, empty} = StoryMap.create_activity(board, %{name: "Empty", position: 9})

      assert conn |> delete(~p"/api/story-map/activities/#{empty.id}") |> data(200) |> Map.fetch!("name") == "Empty"
      assert activity_names(board) == ["Plan the work"]
    end
  end

  describe "steps" do
    # Scenario 6
    test "POST creates a step after an anchor in its activity", %{conn: conn, board: board, a1: a1, s1: s1, s2: s2} do
      created =
        conn
        |> json(:post, ~p"/api/story-map/steps", %{activity_id: a1.id, name: "Invite", after: s1.id})
        |> data(201)

      assert created["activity_id"] == a1.id
      assert created["name"] == "Invite"
      assert step_ids(board, a1) == [s1.id, created["id"], s2.id]
    end

    test "POST with a foreign activity_id is 422 and creates nothing", %{conn: conn, board: board, user: user, a1: a1} do
      other = foreign_board(user)
      {:ok, foreign} = StoryMap.create_activity(other, %{name: "Theirs", position: 1})

      conn |> json(:post, ~p"/api/story-map/steps", %{activity_id: foreign.id, name: "Invite"}) |> error(422)

      assert length(step_ids(board, a1)) == 2
      assert StoryMap.list_steps(other) == []
    end

    test "POST anchored on a step of another activity is 422", %{conn: conn, board: board, a1: a1} do
      {:ok, a2} = StoryMap.create_activity(board, %{name: "Ship", position: 2})
      {:ok, t1} = StoryMap.create_step(a2, %{name: "Deploy", position: 1})
      flush_story_map_changed()

      err =
        conn
        |> json(:post, ~p"/api/story-map/steps", %{activity_id: a1.id, name: "Invite", before: t1.id})
        |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "before/after must name a step in the target activity"}
      assert length(step_ids(board, a1)) == 2
    end

    # Scenario 7
    test "PATCH moves a step to another activity before an anchor, renames it, and drags its cards",
         %{conn: conn, board: board, s2: s2, card_a: card_a, card_b: card_b} do
      {:ok, a2} = StoryMap.create_activity(board, %{name: "Ship", position: 2})
      {:ok, t1} = StoryMap.create_step(a2, %{name: "Deploy", position: 1})

      updated =
        conn
        |> json(:patch, ~p"/api/story-map/steps/#{s2.id}", %{activity_id: a2.id, before: t1.id, name: "Shape"})
        |> data(200)

      assert updated["activity_id"] == a2.id
      assert updated["name"] == "Shape"
      assert step_ids(board, a2) == [s2.id, t1.id]
      assert Repo.reload!(card_a).story_activity_id == a2.id
      assert Repo.reload!(card_b).story_activity_id == a2.id

      a_id = card_a.id
      b_id = card_b.id
      assert_receive {:card_upserted, %Card{id: ^a_id}}
      assert_receive {:card_upserted, %Card{id: ^b_id}}
    end

    test "PATCH with a blank name and a move is 422 and leaves the step and its cards in place",
         %{conn: conn, board: board, a1: a1, s1: s1, s2: s2, card_a: card_a} do
      {:ok, a2} = StoryMap.create_activity(board, %{name: "Ship", position: 2})
      {:ok, t1} = StoryMap.create_step(a2, %{name: "Deploy", position: 1})
      flush_story_map_changed()

      err =
        conn
        |> json(:patch, ~p"/api/story-map/steps/#{s2.id}", %{name: "  ", activity_id: a2.id, before: t1.id})
        |> error(422)

      assert err["code"] == "invalid"
      assert step_ids(board, a1) == [s1.id, s2.id]
      assert step_ids(board, a2) == [t1.id]
      assert Repo.reload!(s2).name == "Shape a story"
      assert Repo.reload!(card_a).story_activity_id == a1.id
      refute_received {:story_map_changed, _board_id}
    end

    test "PATCH with nothing to change is 422 naming activity_id", %{conn: conn, s1: s1} do
      err = conn |> json(:patch, ~p"/api/story-map/steps/#{s1.id}", %{}) |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "send at least one of: name, activity_id, before, after"}
    end

    test "DELETE removes an empty step", %{conn: conn, board: board, a1: a1, s1: s1, s2: s2} do
      assert conn |> delete(~p"/api/story-map/steps/#{s1.id}") |> data(200) |> Map.fetch!("id") == s1.id
      assert step_ids(board, a1) == [s2.id]
    end
  end

  describe "releases" do
    # Scenario 8
    test "POST appends after the last, PATCH repositions, DELETE removes", %{conn: conn, board: board} do
      [r1, r2, r3] = StoryMap.list_releases(board)

      created = conn |> json(:post, ~p"/api/story-map/releases", %{name: "Someday", after: r3.id}) |> data(201)
      assert created["name"] == "Someday"
      assert release_names(board) == [r1.name, r2.name, r3.name, "Someday"]

      moved = conn |> json(:patch, ~p"/api/story-map/releases/#{r3.id}", %{before: r1.id}) |> data(200)
      assert moved["id"] == r3.id
      assert release_names(board) == [r3.name, r1.name, r2.name, "Someday"]

      assert conn |> delete(~p"/api/story-map/releases/#{created["id"]}") |> data(200) |> Map.fetch!("name") ==
               "Someday"

      assert release_names(board) == [r3.name, r1.name, r2.name]
    end

    test "PATCH renames a release", %{conn: conn, board: board} do
      [_r1, _r2, r3] = StoryMap.list_releases(board)

      assert conn
             |> json(:patch, ~p"/api/story-map/releases/#{r3.id}", %{name: "Eventually"})
             |> data(200)
             |> Map.fetch!("name") == "Eventually"
    end

    test "PATCH with a blank name and a valid anchor is 422 and does not move the release",
         %{conn: conn, board: board} do
      [r1, _r2, r3] = StoryMap.list_releases(board)
      names = release_names(board)
      flush_story_map_changed()

      err = conn |> json(:patch, ~p"/api/story-map/releases/#{r3.id}", %{name: "", before: r1.id}) |> error(422)

      assert err["code"] == "invalid"
      assert release_names(board) == names
      refute_received {:story_map_changed, _board_id}
    end

    test "POST with a blank name is 422 invalid", %{conn: conn, board: board} do
      err = conn |> json(:post, ~p"/api/story-map/releases", %{name: ""}) |> error(422)

      assert err["code"] == "invalid"
      assert length(StoryMap.list_releases(board)) == 3
    end
  end

  describe "deleting structure that still holds cards" do
    # Scenario 9
    test "DELETE of a release holding cards is 409 not_empty with the count", %{conn: conn, board: board, r1: r1} do
      err = conn |> delete(~p"/api/story-map/releases/#{r1.id}") |> error(409)

      assert err == %{
               "code" => "not_empty",
               "message" => ~s("#{r1.name}" still holds 2 cards — move them first),
               "name" => r1.name,
               "cards" => 2
             }

      assert r1.id in Enum.map(StoryMap.list_releases(board), & &1.id)
    end

    test "DELETE of an activity holding cards is 409 not_empty", %{conn: conn, board: board, a1: a1} do
      err = conn |> delete(~p"/api/story-map/activities/#{a1.id}") |> error(409)

      assert err == %{
               "code" => "not_empty",
               "message" => StoryMap.not_empty_message("Plan the work", 2),
               "name" => "Plan the work",
               "cards" => 2
             }

      assert activity_names(board) == ["Plan the work"]
    end

    test "DELETE of a step holding cards is 409 not_empty", %{conn: conn, board: board, a1: a1, s2: s2} do
      err = conn |> delete(~p"/api/story-map/steps/#{s2.id}") |> error(409)

      assert err["code"] == "not_empty"
      assert err["message"] == ~s("Shape a story" still holds 2 cards — move them first)
      assert err["name"] == "Shape a story"
      assert err["cards"] == 2
      assert s2.id in step_ids(board, a1)
    end
  end

  describe "PUT /api/cards/:ref/story-map" do
    # Scenario 10
    test "places an unmapped card after an anchor and broadcasts",
         %{conn: conn, board: board, s2: s2, r1: r1, card_a: card_a, card_b: card_b, unmapped: u} do
      placed =
        conn
        |> json(:put, ~p"/api/cards/#{ref(board, u)}/story-map", %{
          step_id: s2.id,
          release_id: r1.id,
          after: ref(board, card_a)
        })
        |> data(200)

      assert placed["mapped"] == true
      assert placed["ref"] == ref(board, u)
      assert cell_ids(board, s2, r1) == [card_a.id, u.id, card_b.id]

      u_id = u.id
      assert_receive {:card_upserted, %Card{id: ^u_id}}
    end

    # Scenario 11
    test "an absent release_id keeps the card's release; an explicit null clears it",
         %{conn: conn, board: board, s1: s1, r1: r1, card_b: card_b} do
      path = ~p"/api/cards/#{ref(board, card_b)}/story-map"

      kept = conn |> json(:put, path, %{step_id: s1.id}) |> data(200)
      assert kept["step_id"] == s1.id
      assert kept["release_id"] == r1.id
      assert Repo.reload!(card_b).release_id == r1.id

      cleared = conn |> json(:put, path, %{step_id: s1.id, release_id: nil}) |> data(200)
      assert cleared["release_id"] == nil
      assert Repo.reload!(card_b).release_id == nil
      assert Repo.reload!(card_b).story_step_id == s1.id
    end

    # Scenario 12
    test "bad requests are refused and leave the card unchanged",
         %{conn: conn, board: board, user: user, a1: a1, s1: s1, s2: s2, r1: r1, card_b: card_b, intake: intake} do
      other_cell = mapped_card(intake, "Elsewhere", s1, r1)
      path = ~p"/api/cards/#{ref(board, card_b)}/story-map"
      before = Repo.reload!(card_b)

      assert conn
             |> json(:put, path, %{step_id: s2.id, release_id: r1.id, before: ref(board, other_cell)})
             |> error(422) == %{
               "code" => "invalid_request",
               "message" => "before/after must name a card in the target cell"
             }

      assert conn
             |> json(:put, path, %{step_id: s2.id, before: ref(board, other_cell), after: ref(board, other_cell)})
             |> error(422) == %{"code" => "invalid_request", "message" => "send before or after, not both"}

      assert conn |> json(:put, path, %{release_id: r1.id}) |> error(422) ==
               %{"code" => "invalid_request", "message" => "step_id is required"}

      other = foreign_board(user)
      {:ok, foreign_activity} = StoryMap.create_activity(other, %{name: "Theirs", position: 1})
      {:ok, foreign_step} = StoryMap.create_step(foreign_activity, %{name: "Theirs", position: 1})

      conn |> json(:put, path, %{step_id: foreign_step.id}) |> error(422)

      after_all = Repo.reload!(card_b)
      assert after_all.story_step_id == before.story_step_id
      assert after_all.story_activity_id == a1.id
      assert after_all.release_id == before.release_id
      assert after_all.story_map_position == before.story_map_position

      assert conn
             |> json(:put, ~p"/api/cards/ZZ999/story-map", %{step_id: s2.id})
             |> error(404)
             |> Map.fetch!("code") == "not_found"
    end
  end

  describe "DELETE /api/cards/:ref/story-map" do
    # Scenario 13
    test "unplaces a mapped card into the tray", %{conn: conn, board: board, card_a: card_a} do
      unplaced = conn |> delete(~p"/api/cards/#{ref(board, card_a)}/story-map") |> data(200)

      assert unplaced["mapped"] == false
      assert unplaced["step_id"] == nil
      assert unplaced["activity_id"] == nil

      reloaded = Repo.reload!(card_a)
      assert reloaded.story_activity_id == nil
      assert reloaded.story_map_position == nil
      assert StoryMap.count_unmapped(board) == 2
    end
  end

  describe "POST /api/story-map/cards" do
    # Scenario 14
    test "creates a card in the intake stage straight into a cell, attributed to the agent",
         %{conn: conn, board: board, s2: s2, r1: r1, card_a: card_a, card_b: card_b, intake: intake} do
      created =
        conn
        |> json(:post, ~p"/api/story-map/cards", %{
          title: "Story templates — save from a card",
          step_id: s2.id,
          release_id: r1.id,
          after: ref(board, card_a)
        })
        |> data(201)

      assert created["ref"] =~ ~r/^MP\d+$/
      assert created["title"] == "Story templates — save from a card"
      assert created["mapped"] == true
      assert created["stage"] == "Backlog"
      assert intake.name == "Backlog"

      new = Cards.get_card_by_ref(board, created["ref"])
      assert new.stage_id == intake.id
      assert cell_ids(board, s2, r1) == [card_a.id, new.id, card_b.id]

      timeline = conn |> get(~p"/api/cards/#{created["ref"]}") |> data(200) |> Map.fetch!("timeline")

      assert Enum.any?(timeline, fn e ->
               e["kind"] == "activity" and e["type"] == "created" and e["author"]["name"] == Hamaca.Brand.agent_name()
             end)
    end

    # Scenario 15
    test "a blank title is 422 invalid and creates nothing", %{conn: conn, board: board, s2: s2} do
      count = board_card_count(board)

      err = conn |> json(:post, ~p"/api/story-map/cards", %{title: "", step_id: s2.id}) |> error(422)

      assert err["code"] == "invalid"
      assert board_card_count(board) == count
    end

    test "a foreign or unknown step_id, or a foreign release_id, is 422 and creates nothing",
         %{conn: conn, board: board, user: user, s2: s2} do
      other = foreign_board(user)
      {:ok, foreign_activity} = StoryMap.create_activity(other, %{name: "Theirs", position: 1})
      {:ok, foreign_step} = StoryMap.create_step(foreign_activity, %{name: "Theirs", position: 1})
      [foreign_release | _] = StoryMap.list_releases(other)
      count = board_card_count(board)

      assert conn |> json(:post, ~p"/api/story-map/cards", %{title: "New", step_id: foreign_step.id}) |> error(422) ==
               %{"code" => "invalid_request", "message" => "step_id must name a step on this board"}

      assert conn |> json(:post, ~p"/api/story-map/cards", %{title: "New", step_id: 999_999_999}) |> error(422) ==
               %{"code" => "invalid_request", "message" => "step_id must name a step on this board"}

      assert conn
             |> json(:post, ~p"/api/story-map/cards", %{title: "New", step_id: s2.id, release_id: foreign_release.id})
             |> error(422) ==
               %{"code" => "invalid_request", "message" => "release_id must name a release on this board"}

      assert board_card_count(board) == count
    end

    test "an anchor in another cell is 422 and creates nothing",
         %{conn: conn, board: board, s1: s1, s2: s2, r1: r1, intake: intake} do
      other_cell = mapped_card(intake, "Elsewhere", s1, r1)
      count = board_card_count(board)

      err =
        conn
        |> json(:post, ~p"/api/story-map/cards", %{
          title: "New",
          step_id: s2.id,
          release_id: r1.id,
          before: ref(board, other_cell)
        })
        |> error(422)

      assert err == %{"code" => "invalid_request", "message" => "before/after must name a card in the target cell"}
      assert board_card_count(board) == count
    end
  end

  describe "the agent face (RE526)" do
    defp ai_keys(board), do: for(%{actor: :ai, key: key} <- Presence.list_people(board.id), do: key)

    test "a read puts the calling key's face on the map", %{conn: conn, board: board, api_key: key} do
      conn |> get(~p"/api/story-map") |> data(200)

      assert %{actor: :ai, key: "ai:#{key.id}"} in Enum.map(Presence.list_people(board.id), &Map.take(&1, [:actor, :key]))
    end

    test "a card placement with a second key adds that key's face",
         %{bare: bare, board: board, user: user, api_key: key, s2: s2, r1: r1, unmapped: u} do
      {:ok, %{token: token, api_key: second}} = Hamaca.ApiKeys.create_key(board, user, "Second key")

      bare
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> json(:put, ~p"/api/cards/#{ref(board, u)}/story-map", %{step_id: s2.id, release_id: r1.id})
      |> data(200)

      assert "ai:#{second.id}" in ai_keys(board)
      refute "ai:#{key.id}" in ai_keys(board)
    end

    test "an unauthenticated call tracks no face", %{bare: bare, board: board} do
      bare |> get(~p"/api/story-map") |> error(401)

      assert ai_keys(board) == []
    end
  end
end
