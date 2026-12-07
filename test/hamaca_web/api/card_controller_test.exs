defmodule HamacaWeb.Api.CardControllerTest do
  use HamacaWeb.ConnCase, async: true

  alias Hamaca.Activity
  alias Hamaca.Cards

  setup %{conn: conn} do
    board = insert(:board)
    {:ok, %{token: token}} = Hamaca.ApiKeys.create_key(board, board.owner)
    stage = insert(:stage, board: board, name: "Spec", position: 1)
    conn = put_req_header(conn, "authorization", "Bearer " <> token)
    {:ok, conn: conn, board: board, stage: stage}
  end

  defp ref(board, card), do: Cards.ref(board, card)

  test "GET /api/cards lists the board's cards", %{conn: conn, stage: stage} do
    insert(:card, stage: stage, title: "A")
    insert(:card, stage: stage, title: "B")

    titles = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["title"])
    assert "A" in titles and "B" in titles
  end

  test "GET /api/cards list omits plan and spec", %{conn: conn, stage: stage} do
    insert(:card, stage: stage, plan: "p", spec: "s")

    [card_json] = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data")

    refute Map.has_key?(card_json, "plan")
    refute Map.has_key?(card_json, "spec")
  end

  test "GET /api/cards/:ref detail still returns plan and spec", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, plan: "the plan", spec: "the spec")

    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")

    assert body["plan"] == "the plan"
    assert body["spec"] == "the spec"
  end

  test "GET /api/cards/:ref returns the card with its timeline", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, title: "Read me", description: "details")
    {:ok, _} = Activity.add_comment(card, %{actor: :agent, body: "hello from AI"})

    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert body["title"] == "Read me"
    assert body["description"] == "details"
    assert Enum.any?(body["timeline"], &(&1["kind"] == "comment" and &1["author"]["name"] == Hamaca.Brand.agent_name()))
  end

  test "GET /api/cards/:ref names the agent owner and agent author by the brand (RE477)", %{
    conn: conn,
    board: board,
    stage: stage
  } do
    card = insert(:card, stage: stage)
    {:ok, card} = Cards.assign_ai(card)
    {:ok, _} = Activity.add_comment(card, %{actor: :agent, body: "on it"})

    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")

    assert %{"type" => "agent", "name" => Hamaca.Brand.agent_name()} in body["owners"]
    comment = Enum.find(body["timeline"], &(&1["kind"] == "comment" and &1["body"] == "on it"))
    assert comment["author"]["name"] == Hamaca.Brand.agent_name()
  end

  test "GET /api/cards/:ref carries via on comment and activity entries (RE520)", %{
    conn: conn,
    board: board,
    stage: stage
  } do
    card = insert(:card, stage: stage)
    user = insert(:user)
    insert(:comment, card: card, user: user, body: "via claude", via: :claude)
    insert(:comment, card: card, user: user, body: "direct", via: nil)
    insert(:activity, card: card, user: user, actor_type: :user, type: :moved, via: :claude)

    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    by_body = Map.new(Enum.filter(body["timeline"], &(&1["kind"] == "comment")), &{&1["body"], &1})

    assert by_body["via claude"]["via"] == "claude"
    assert Map.has_key?(by_body["direct"], "via")
    assert by_body["direct"]["via"] == nil
    assert [%{"via" => "claude"}] = Enum.filter(body["timeline"], &(&1["kind"] == "activity" and &1["type"] == "moved"))
  end

  describe "note images on the timeline (RE427)" do
    test "GET /api/cards/:ref lists a note's images in order", %{conn: conn, board: board, stage: stage} do
      card = insert(:card, stage: stage)
      user = insert(:user)
      a = insert(:attachment, card: card, filename: "a.png")
      b = insert(:attachment, card: card, filename: "b.png")

      {:ok, _} =
        Activity.add_comment(card, %{actor: {:user, user.id}, body: "see screenshots", image_ids: [a.id, b.id]})

      body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
      entry = Enum.find(body["timeline"], &(&1["kind"] == "comment" and &1["body"] == "see screenshots"))

      assert entry["images"] == [
               %{"filename" => "a.png", "url" => "/attachments/#{a.id}", "download_path" => "/api/attachments/#{a.id}"},
               %{"filename" => "b.png", "url" => "/attachments/#{b.id}", "download_path" => "/api/attachments/#{b.id}"}
             ]
    end

    test "GET /api/cards/:ref gives a text-only note images: []", %{conn: conn, board: board, stage: stage} do
      card = insert(:card, stage: stage)
      {:ok, _} = Activity.add_comment(card, %{actor: :agent, body: "just text"})

      body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
      entry = Enum.find(body["timeline"], &(&1["kind"] == "comment" and &1["body"] == "just text"))

      assert entry["images"] == []
    end

    test "GET /api/cards/:ref gives each comment its origin (RE428)", %{conn: conn, board: board, stage: stage} do
      card = insert(:card, stage: stage)
      user = insert(:user)
      a = insert(:attachment, card: card, filename: "a.png")
      b = insert(:attachment, card: card, filename: "b.png")

      {:ok, _} = Activity.add_comment(card, %{actor: {:user, user.id}, body: "plain note"})

      {:ok, _} =
        Activity.add_comment(card, %{actor: {:user, user.id}, body: "", image_ids: [a.id], origin: {:answer, 2}})

      {:ok, _} = Activity.add_comment(card, %{actor: {:user, user.id}, body: "", image_ids: [b.id], origin: :rejection})

      body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
      comments = Enum.filter(body["timeline"], &(&1["kind"] == "comment"))

      assert Enum.all?(comments, &Map.has_key?(&1, "origin"))

      assert Enum.map(comments, & &1["origin"]) == [
               nil,
               %{"kind" => "answer", "question" => 2},
               %{"kind" => "rejection"}
             ]
    end

    test "POST /api/cards/:ref/comments responds with images: []", %{conn: conn, board: board, stage: stage} do
      card = insert(:card, stage: stage)

      data =
        conn
        |> post(~p"/api/cards/#{ref(board, card)}/comments", %{body: "hi"})
        |> json_response(201)
        |> Map.fetch!("data")

      assert data["body"] == "hi"
      assert data["images"] == []
    end
  end

  test "unknown ref and another board's ref both 404", %{conn: conn, board: board} do
    other_card = insert(:card, stage: insert(:stage, board: insert(:board)))

    assert conn |> get(~p"/api/cards/RLY-9999") |> json_response(404)
    assert conn |> get(~p"/api/cards/#{ref(board, other_card)}") |> json_response(404)
  end

  test "PATCH updates title and status", %{conn: conn, board: board} do
    review = insert(:stage, board: board, type: :review, position: 2)
    card = insert(:card, stage: review, status: :in_review, title: "Old")

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{title: "New", status: "in_review"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["title"] == "New"
    assert body["status"] == "in_review"
  end

  test "PATCH status ready on a review-stage card is coerced to in_review", %{conn: conn, board: board} do
    review = insert(:stage, board: board, type: :review, position: 3)
    card = insert(:card, stage: review, status: :in_review)

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{status: "ready"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "in_review"
  end

  test "PATCH owners claims for AI then hands back to a user", %{conn: conn, board: board, stage: stage} do
    user = insert(:user)
    insert(:membership, board: board, user: user, email: user.email)
    card = insert(:card, stage: stage)

    ai =
      conn |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["agent"]}) |> json_response(200) |> Map.fetch!("data")

    assert ai["active_owner"] == "ai"

    human =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["user:#{user.id}"]})
      |> json_response(200)
      |> Map.fetch!("data")

    assert human["active_owner"] == "human"
    assert [%{"type" => "user", "id" => id}] = human["owners"]
    assert id == user.id
  end

  test "PATCH invalid status returns 400", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage)
    assert conn |> patch(~p"/api/cards/#{ref(board, card)}", %{status: "bogus"}) |> json_response(400)
  end

  test "PATCH malformed owners returns 400 instead of crashing", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage)

    assert conn |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["nonsense"]}) |> json_response(400)
    assert conn |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["user:abc"]}) |> json_response(400)
    assert conn |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["user:"]}) |> json_response(400)
  end

  test "PATCH sets branch and plan and GET /api/cards/:ref returns them",
       %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, title: "Runner card")

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{
        branch: "rly-21-card-branch-plan",
        plan: "## Task 1\n\nDo the thing"
      })
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["branch"] == "rly-21-card-branch-plan"
    assert body["plan"] == "## Task 1\n\nDo the thing"

    fetched = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert fetched["branch"] == "rly-21-card-branch-plan"
    assert fetched["plan"] == "## Task 1\n\nDo the thing"
  end

  test "GET /api/board card JSON includes branch but omits plan", %{conn: conn, stage: stage} do
    card = insert(:card, stage: stage, title: "Runner card")
    {:ok, _card} = Cards.update_card(card, %{branch: "rly-21-b", plan: "the plan"})

    body = conn |> get(~p"/api/board") |> json_response(200)

    assert [card_json] = body["cards"]
    assert card_json["branch"] == "rly-21-b"
    refute Map.has_key?(card_json, "plan")
  end

  test "PATCH sets pr_url and GET /api/cards/:ref returns it",
       %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, title: "Runner card")

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{
        pr_url: "https://github.com/acme/relay/pull/42"
      })
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["pr_url"] == "https://github.com/acme/relay/pull/42"

    fetched = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert fetched["pr_url"] == "https://github.com/acme/relay/pull/42"
  end

  test "GET /api/board card JSON includes pr_url", %{conn: conn, stage: stage} do
    card = insert(:card, stage: stage, title: "Runner card")
    {:ok, _card} = Cards.update_card(card, %{pr_url: "https://github.com/acme/relay/pull/42"})

    body = conn |> get(~p"/api/board") |> json_response(200)

    assert [card_json] = body["cards"]
    assert card_json["pr_url"] == "https://github.com/acme/relay/pull/42"
  end

  test "PATCH sets spec and GET /api/cards/:ref returns it",
       %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, title: "Spec card")

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{spec: "## Design\n\nThe spec body"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["spec"] == "## Design\n\nThe spec body"

    fetched = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert fetched["spec"] == "## Design\n\nThe spec body"
  end

  test "GET /api/cards index omits spec", %{conn: conn, stage: stage} do
    card = insert(:card, stage: stage, title: "Spec card")
    {:ok, _card} = Cards.update_card(card, %{spec: "the spec"})

    [card_json] = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data")
    refute Map.has_key?(card_json, "spec")
  end

  test "PATCH sets acceptance_criteria and GET /api/cards/:ref returns it",
       %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, title: "Criteria card")
    criteria = "### 1. It round-trips\n1. Set it\n2. Expect: it comes back"

    body =
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{acceptance_criteria: criteria})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["acceptance_criteria"] == criteria

    fetched = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert fetched["acceptance_criteria"] == criteria
  end

  test "GET /api/cards index omits acceptance_criteria (it is heavy text)", %{conn: conn, stage: stage} do
    insert(:card, stage: stage, acceptance_criteria: "### 1. Heavy\n1. Expect: not in the list shape")

    [card_json] = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data")

    refute Map.has_key?(card_json, "acceptance_criteria")
  end

  describe "POST /api/cards" do
    test "creates a ready, unowned card in the board's first stage with title only",
         %{conn: conn, stage: stage} do
      body =
        conn
        |> post(~p"/api/cards", %{title: "New card"})
        |> json_response(201)
        |> Map.fetch!("data")

      assert body["title"] == "New card"
      assert body["status"] == "ready"
      assert body["stage_id"] == stage.id
      assert body["owners"] == []
      assert body["active_owner"] == nil
      assert is_binary(body["ref"])
      # standard show shape includes description + timeline
      assert Map.has_key?(body, "description")
      assert is_list(body["timeline"])
    end

    test "creates a card into an explicit stage id", %{conn: conn, board: board} do
      other = insert(:stage, board: board, name: "Code", type: :work, position: 2)

      body =
        conn
        |> post(~p"/api/cards", %{title: "Into code", stage: other.id})
        |> json_response(201)
        |> Map.fetch!("data")

      assert body["stage_id"] == other.id
    end

    test "accepts an integer-string stage id", %{conn: conn, board: board} do
      other = insert(:stage, board: board, name: "Code", type: :work, position: 2)

      body =
        conn
        |> post(~p"/api/cards", %{title: "Into code", stage: to_string(other.id)})
        |> json_response(201)
        |> Map.fetch!("data")

      assert body["stage_id"] == other.id
    end

    test "a card created into a review-lane stage is returned :in_review", %{conn: conn, board: board} do
      review = insert(:stage, board: board, name: "Spec Review", type: :review, position: 3)

      body =
        conn
        |> post(~p"/api/cards", %{title: "Into review", stage: review.id})
        |> json_response(201)
        |> Map.fetch!("data")

      assert body["stage_id"] == review.id
      assert body["status"] == "in_review"
    end

    test "created card appears in GET /api/cards", %{conn: conn} do
      conn |> post(~p"/api/cards", %{title: "Findable"}) |> json_response(201)

      titles =
        conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["title"])

      assert "Findable" in titles
    end

    test "records a :created timeline entry attributed to the agent", %{conn: conn} do
      body = conn |> post(~p"/api/cards", %{title: "Logged"}) |> json_response(201) |> Map.fetch!("data")

      assert Enum.any?(body["timeline"], fn e ->
               e["kind"] == "activity" and e["type"] == "created" and e["author"]["name"] == Hamaca.Brand.agent_name()
             end)
    end

    test "missing title returns 400", %{conn: conn} do
      assert conn |> post(~p"/api/cards", %{}) |> json_response(400)
    end

    test "blank title returns 400", %{conn: conn} do
      assert conn |> post(~p"/api/cards", %{title: "   "}) |> json_response(400)
    end

    test "unknown stage id returns 404", %{conn: conn} do
      assert conn |> post(~p"/api/cards", %{title: "x", stage: 999_999}) |> json_response(404)
    end

    test "uncastable stage id returns 404", %{conn: conn} do
      assert conn |> post(~p"/api/cards", %{title: "x", stage: "not-a-number"}) |> json_response(404)
    end

    test "unauthenticated POST /api/cards returns 401" do
      build_conn() |> post(~p"/api/cards", %{title: "x"}) |> json_response(401)
    end
  end

  test "card payload carries the new status vocab plus done and needs_you",
       %{conn: conn, board: board, stage: stage} do
    card = insert(:card, board: board, stage: stage, status: :ready)

    resp = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200)
    assert resp["data"]["status"] == "ready"
    assert resp["data"]["done"] == true
    assert resp["data"]["needs_you"] == false
  end

  test "board payload carries the needs_you rollup", %{conn: conn, board: board} do
    review = insert(:stage, board: board, name: "Review", type: :review, position: 2)
    insert(:card, board: board, stage: review, status: :in_review)

    resp = conn |> get(~p"/api/board") |> json_response(200)

    assert resp["needs_you"] == %{
             "needs_input" => 0,
             "in_review" => 1,
             "awaiting_human" => 0,
             "agent_stalled" => 0
           }
  end

  describe "GET /api/cards Done-column exclusion (RLY-67)" do
    test "excludes top-level Done cards by default, present with ?include_done=1",
         %{conn: conn, board: board} do
      done = insert(:stage, board: board, name: "Done", type: :done, category: :complete, position: 9)
      insert(:card, stage: done, title: "Shipped")

      default_titles = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["title"])
      refute "Shipped" in default_titles

      included_titles =
        conn |> get(~p"/api/cards?include_done=1") |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["title"])

      assert "Shipped" in included_titles
    end
  end

  test "GET /api/cards list omits ai_result", %{conn: conn, stage: stage} do
    insert(:card, stage: stage, ai_result: %{"summary" => "x"})
    [card_json] = conn |> get(~p"/api/cards") |> json_response(200) |> Map.fetch!("data")
    refute Map.has_key?(card_json, "ai_result")
  end

  test "GET /api/cards/:ref detail includes ai_result", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage, ai_result: %{"summary" => "done"})
    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")
    assert body["ai_result"] == %{"summary" => "done"}
  end

  test "timeline activity entries carry their rendered text", %{conn: conn, board: board, stage: stage} do
    card = insert(:card, stage: stage)
    {:ok, _entry} = Activity.log(card, %{type: :action, actor: :agent, text: "implement: starting"})

    body = conn |> get(~p"/api/cards/#{ref(board, card)}") |> json_response(200) |> Map.fetch!("data")

    assert Enum.any?(body["timeline"], &(&1["text"] == "implement: starting"))
  end

  describe "GET /api/cards search (RE198)" do
    test "no q leaves the listing exactly as it was", %{conn: conn, board: board, stage: stage} do
      done = insert(:stage, board: board, name: "Done", category: :complete, position: 9)
      insert(:card, stage: stage, title: "In spec")
      insert(:card, stage: done, title: "Finished")

      titles = fn conn ->
        conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["title"])
      end

      assert titles.(get(conn, ~p"/api/cards")) == ["In spec"]
      assert "Finished" in titles.(get(conn, ~p"/api/cards?include_done=1"))
    end

    test "q filters to title matches", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, title: "Story map filter focus")
      insert(:card, stage: stage, title: "Unrelated work")

      data = conn |> get(~p"/api/cards?q=story+map") |> json_response(200) |> Map.fetch!("data")

      assert Enum.map(data, & &1["title"]) == ["Story map filter focus"]
    end

    test "q ranks the exact ref first", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, ref_number: 198, title: "198 flavors", position: 9)
      insert(:card, stage: stage, ref_number: 7, title: "198 bottles", position: 1)

      data = conn |> get(~p"/api/cards?q=198") |> json_response(200) |> Map.fetch!("data")

      assert [%{"ref" => first} | _] = data
      assert String.ends_with?(first, "198")
      assert length(data) == 2
    end

    test "q ignores include_done — Done is always in scope", %{conn: conn, board: board} do
      done = insert(:stage, board: board, name: "Done", category: :complete, position: 9)
      insert(:card, stage: done, title: "Finished widget")

      data = conn |> get(~p"/api/cards?q=widget") |> json_response(200) |> Map.fetch!("data")

      assert Enum.map(data, & &1["title"]) == ["Finished widget"]
    end

    test "a present but blank q returns nothing, not the whole board", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, title: "Anything")

      assert conn |> get(~p"/api/cards?q=") |> json_response(200) |> Map.fetch!("data") == []
    end

    test "limit caps the results", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, title: "widget one", position: 1)
      insert(:card, stage: stage, title: "widget two", position: 2)

      data = conn |> get(~p"/api/cards?q=widget&limit=1") |> json_response(200) |> Map.fetch!("data")

      assert length(data) == 1
    end

    test "archived=1 widens the corpus", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, title: "Live widget")

      insert(:card,
        stage: stage,
        title: "Archived widget",
        archived_at: DateTime.truncate(DateTime.utc_now(), :second)
      )

      live_only = conn |> get(~p"/api/cards?q=widget") |> json_response(200) |> Map.fetch!("data")

      widened =
        conn |> get(~p"/api/cards?q=widget&archived=1") |> json_response(200) |> Map.fetch!("data")

      assert Enum.map(live_only, & &1["title"]) == ["Live widget"]
      assert length(widened) == 2
    end

    test "every card carries the archived flag", %{conn: conn, stage: stage} do
      insert(:card, stage: stage, title: "Live widget")

      insert(:card,
        stage: stage,
        title: "Archived widget",
        archived_at: DateTime.truncate(DateTime.utc_now(), :second)
      )

      data = conn |> get(~p"/api/cards?q=widget&archived=1") |> json_response(200) |> Map.fetch!("data")

      assert Map.new(data, &{&1["title"], &1["archived"]}) ==
               %{"Live widget" => false, "Archived widget" => true}
    end
  end

  describe "PATCH owners — board membership (RE344)" do
    setup %{board: board, stage: stage} do
      outsider = insert(:user, name: "Zed Secretname", email: "zed.secret@example.com")
      member = insert(:user)
      insert(:membership, board: board, user: member, email: member.email)
      %{card: insert(:card, stage: stage, title: "Original"), outsider: outsider, member: member}
    end

    test "a non-member owner is 422 owner_not_member, names nobody, and changes nothing",
         %{conn: conn, board: board, card: card, outsider: outsider} do
      body = conn |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["user:#{outsider.id}"]}) |> response(422)

      assert %{"error" => %{"code" => "owner_not_member", "message" => "owners must be members of this board"}} =
               Jason.decode!(body)

      refute body =~ "Zed Secretname"
      refute body =~ "zed.secret@example.com"
      assert Hamaca.Repo.get_by(Schemas.CardOwner, card_id: card.id) == nil
    end

    test "an unknown user id gets the byte-identical refusal",
         %{conn: conn, board: board, card: card, outsider: outsider} do
      path = ~p"/api/cards/#{ref(board, card)}"
      known = conn |> patch(path, %{owners: ["user:#{outsider.id}"]}) |> response(422)
      unknown = conn |> patch(path, %{owners: ["user:999999999"]}) |> response(422)

      assert known == unknown
    end

    test "a refused owner list leaves the rest of the PATCH unapplied",
         %{conn: conn, board: board, card: card, outsider: outsider} do
      conn
      |> patch(~p"/api/cards/#{ref(board, card)}", %{title: "should not stick", owners: ["user:#{outsider.id}"]})
      |> json_response(422)

      assert Hamaca.Repo.get!(Schemas.Card, card.id).title == "Original"
    end

    test "a board member is still assignable", %{conn: conn, board: board, card: card, member: member} do
      data =
        conn
        |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["user:#{member.id}"]})
        |> json_response(200)
        |> Map.fetch!("data")

      assert [%{"type" => "user", "id" => id}] = data["owners"]
      assert id == member.id
    end
  end

  describe "PATCH owners — mixed agent + human (RE491)" do
    setup %{board: board, stage: stage} do
      member = insert(:user)
      insert(:membership, board: board, user: member, email: member.email)
      %{card: insert(:card, stage: stage, title: "Original"), member: member}
    end

    test "agent + a member is 422 mixed_owners and assigns nobody",
         %{conn: conn, board: board, card: card, member: member} do
      body =
        conn
        |> patch(~p"/api/cards/#{ref(board, card)}", %{owners: ["agent", "user:#{member.id}"]})
        |> response(422)

      assert Jason.decode!(body) == %{
               "error" => %{"code" => "mixed_owners", "message" => "owners can be the agent or people, not both"}
             }

      assert Hamaca.Repo.get_by(Schemas.CardOwner, card_id: card.id) == nil
    end

    test "a mixed owner list leaves the rest of the PATCH unapplied",
         %{conn: conn, board: board, card: card, member: member} do
      assert %{"error" => %{"code" => "mixed_owners"}} =
               conn
               |> patch(~p"/api/cards/#{ref(board, card)}", %{title: "changed", owners: ["user:#{member.id}", "agent"]})
               |> json_response(422)

      assert Hamaca.Repo.get!(Schemas.Card, card.id).title == "Original"
      assert Hamaca.Repo.get_by(Schemas.CardOwner, card_id: card.id) == nil
      refute Hamaca.Repo.get_by(Schemas.Activity, card_id: card.id, type: :owners_changed)
    end
  end

  test "a card moves by the renamed substage's id from GET /api/board (RE385)", %{
    conn: conn,
    board: board,
    stage: stage
  } do
    {:ok, _review} = Hamaca.Boards.enable_lane(stage, :review)
    card = insert(:card, stage: stage)
    {:ok, _} = Hamaca.Boards.update_stage(stage, %{name: "Specify"})

    stages = conn |> get(~p"/api/board") |> json_response(200) |> Map.fetch!("stages")
    refute Enum.any?(stages, &(&1["name"] == "Spec:Review"))
    assert %{"id" => review_id} = Enum.find(stages, &(&1["name"] == "Specify:Review"))

    moved =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/move", %{"stage" => review_id})
      |> json_response(200)
      |> Map.fetch!("data")

    assert moved["stage_id"] == review_id
  end
end
