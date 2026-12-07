defmodule HamacaWeb.Api.CardActionsTest do
  use HamacaWeb.ConnCase, async: true

  alias Hamaca.Activity
  alias Hamaca.Cards

  setup %{conn: conn} do
    board = insert(:board)
    {:ok, %{token: token}} = Hamaca.ApiKeys.create_key(board, board.owner)
    spec = insert(:stage, board: board, name: "Spec", position: 1)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 2)
    conn = put_req_header(conn, "authorization", "Bearer " <> token)
    {:ok, conn: conn, board: board, spec: spec, code: code}
  end

  defp ref(board, card), do: Cards.ref(board, card)

  test "move sets the card's stage and logs a moved entry as the agent", %{
    conn: conn,
    board: board,
    spec: spec,
    code: code
  } do
    card = insert(:card, stage: spec)

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/move", %{stage: code.id})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["stage_id"] == code.id
    assert Cards.get_card_by_ref(board, ref(board, card)).stage_id == code.id

    moved = Activity.list_timeline(%Schemas.Card{id: card.id})
    assert Enum.any?(moved, &(Map.get(&1, :type) == :moved and &1.actor_type == :agent))
  end

  test "move to a stage on another board 404s", %{conn: conn, board: board, spec: spec} do
    foreign_stage = insert(:stage, board: insert(:board))
    card = insert(:card, stage: spec)
    assert conn |> post(~p"/api/cards/#{ref(board, card)}/move", %{stage: foreign_stage.id}) |> json_response(404)
  end

  test "move that would strand a live run answers 409 would_strand_run and does not move", %{
    conn: conn,
    board: board,
    code: code
  } do
    done = insert(:stage, board: board, name: "Done", type: :done, position: 3)
    flow = insert(:flow, board: board, key: "code", stage_id: code.id)
    card = insert(:card, stage: code)
    insert(:run, card: card, flow_id: flow.id, flow_key: flow.key, status: :parked)

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/move", %{stage: done.id})
      |> json_response(409)

    assert body["error"]["code"] == "would_strand_run"
    assert Cards.get_card_by_ref(board, ref(board, card)).stage_id == code.id
  end

  test "comments posts an agent comment shown as Hamaca AI", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    body = conn |> post(~p"/api/cards/#{ref(board, card)}/comments", %{body: "on it"}) |> json_response(201)
    assert body["data"]["body"] == "on it"
    assert body["data"]["author"]["name"] == Hamaca.Brand.agent_name()
  end

  test "needs-input sets status and records the question", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{question: "Which region?"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "needs_input"
    assert Enum.any?(body["timeline"], &(&1["kind"] == "comment" and &1["body"] == "Which region?"))
  end

  test "needs-input records the durable :needs_input activity and stamps blocked_since", %{
    conn: conn,
    board: board,
    spec: spec
  } do
    card = insert(:card, stage: spec)

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{question: "Blue or green?"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert Enum.any?(
             body["timeline"],
             &(&1["kind"] == "activity" and &1["type"] == "needs_input" and
                 &1["meta"]["question"] == "Blue or green?")
           )

    reloaded = Cards.get_card_by_ref(board, ref(board, card))
    assert reloaded.status == :needs_input
    assert %DateTime{} = reloaded.blocked_since
  end

  test "needs-input with a structured questions array blocks the card and stores the payload",
       %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    questions = [
      %{"prompt" => "Which timezone?", "options" => ["Billing", "Viewer"], "allow_text" => true},
      %{"prompt" => "Any size limit?"}
    ]

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{questions: questions})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "needs_input"

    entry =
      Enum.find(body["timeline"], &(&1["kind"] == "activity" and &1["type"] == "needs_input"))

    assert entry["meta"]["questions"] == [
             %{"prompt" => "Which timezone?", "options" => ["Billing", "Viewer"], "allow_text" => true},
             %{"prompt" => "Any size limit?", "options" => [], "allow_text" => true}
           ]

    assert Cards.get_card_by_ref(board, ref(board, card)).status == :needs_input
  end

  test "needs-input with an explicit null options value blocks the card instead of crashing",
       %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    questions = [%{"prompt" => "Nullable?", "options" => nil}]

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{questions: questions})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "needs_input"

    entry =
      Enum.find(body["timeline"], &(&1["kind"] == "activity" and &1["type"] == "needs_input"))

    assert entry["meta"]["questions"] == [%{"prompt" => "Nullable?", "options" => [], "allow_text" => true}]
  end

  test "needs-input with an explicit null allow_text value blocks the card and defaults to true",
       %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    questions = [%{"prompt" => "Nullable?", "allow_text" => nil}]

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{questions: questions})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "needs_input"

    entry =
      Enum.find(body["timeline"], &(&1["kind"] == "activity" and &1["type"] == "needs_input"))

    assert entry["meta"]["questions"] == [%{"prompt" => "Nullable?", "options" => [], "allow_text" => true}]
  end

  test "needs-input still accepts a plain string question", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    body =
      conn
      |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{question: "Which region?"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "needs_input"
  end

  test "needs-input with a malformed questions payload is invalid and does not block the card",
       %{conn: conn, board: board, spec: spec} do
    for bad <- [
          %{questions: "nope"},
          %{questions: []},
          %{questions: [%{"options" => ["a"]}]},
          %{questions: [%{"prompt" => "  "}]},
          %{questions: [%{"prompt" => "no way to answer", "options" => [], "allow_text" => false}]}
        ] do
      card = insert(:card, stage: spec)

      assert conn
             |> post(~p"/api/cards/#{ref(board, card)}/needs-input", bad)
             |> json_response(400)

      assert Cards.get_card_by_ref(board, ref(board, card)).status != :needs_input
    end
  end

  test "the human's answer reaches the agent via the card timeline", %{
    conn: conn,
    board: board,
    code: code
  } do
    card = insert(:card, stage: code)
    {:ok, blocked} = Cards.request_input(card, "Which region?")
    {:ok, _answered} = Cards.answer_input(blocked, "us-east-1", {:user, board.owner_id})

    body =
      conn
      |> get(~p"/api/cards/#{ref(board, card)}")
      |> json_response(200)
      |> Map.fetch!("data")

    assert body["status"] == "working"
    assert Enum.any?(body["timeline"], &(&1["kind"] == "comment" and &1["body"] == "us-east-1"))
    assert Enum.any?(body["timeline"], &(&1["kind"] == "activity" and &1["type"] == "input_answered"))
  end

  test "needs-input with a non-string question is invalid", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)

    assert conn
           |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{question: 42})
           |> json_response(400)
  end

  test "actions on an unknown ref 404", %{conn: conn} do
    assert conn |> post(~p"/api/cards/RLY-9999/comments", %{body: "x"}) |> json_response(404)
  end

  test "move with a non-numeric stage 404s instead of crashing", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)
    assert conn |> post(~p"/api/cards/#{ref(board, card)}/move", %{stage: "abc"}) |> json_response(404)
  end

  test "move with a non-numeric position returns 400 instead of crashing", %{
    conn: conn,
    board: board,
    spec: spec,
    code: code
  } do
    card = insert(:card, stage: spec)

    assert conn
           |> post(~p"/api/cards/#{ref(board, card)}/move", %{stage: code.id, position: "xyz"})
           |> json_response(400)
  end

  describe "POST /api/cards/:ref/move placement (RE530)" do
    # The live cards of `stage`, top to bottom.
    defp order(board, stage) do
      board |> Cards.list_cards() |> Enum.filter(&(&1.stage_id == stage.id)) |> Enum.map(& &1.id)
    end

    defp move(conn, board, card, body), do: post(conn, ~p"/api/cards/#{ref(board, card)}/move", body)

    defp moved?(card), do: Enum.any?(Activity.list_timeline(%Schemas.Card{id: card.id}), &(Map.get(&1, :type) == :moved))

    test "before a card with no stage reorders within the card's current stage", ctx do
      %{conn: conn, board: board, spec: spec} = ctx
      x = insert(:card, stage: spec, position: 1)
      y = insert(:card, stage: spec, position: 2)
      z = insert(:card, stage: spec, position: 3)

      body = conn |> move(board, z, %{"before" => ref(board, x)}) |> json_response(200)

      assert body["data"]["stage_id"] == spec.id
      assert order(board, spec) == [z.id, x.id, y.id]
    end

    test "after a card reorders in place and logs no :moved entry", ctx do
      %{conn: conn, board: board, spec: spec} = ctx
      z = insert(:card, stage: spec, position: 1)
      x = insert(:card, stage: spec, position: 2)
      y = insert(:card, stage: spec, position: 3)

      assert conn |> move(board, x, %{"after" => ref(board, y)}) |> json_response(200)

      assert order(board, spec) == [z.id, y.id, x.id]
      refute moved?(x)
      refute moved?(z)
    end

    test "a stage plus after places the card below the anchor in that stage", ctx do
      %{conn: conn, board: board, spec: spec, code: code} = ctx
      p = insert(:card, stage: code, position: 1)
      r = insert(:card, stage: code, position: 2)
      m = insert(:card, stage: spec, position: 1)

      body = conn |> move(board, m, %{"stage" => code.id, "after" => ref(board, p)}) |> json_response(200)

      assert body["data"]["stage_id"] == code.id
      assert order(board, code) == [p.id, m.id, r.id]
      assert moved?(m)
    end

    test "a stage plus before places the card above the anchor in that stage", ctx do
      %{conn: conn, board: board, spec: spec, code: code} = ctx
      p = insert(:card, stage: code, position: 1)
      r = insert(:card, stage: code, position: 2)
      m = insert(:card, stage: spec, position: 1)

      assert conn |> move(board, m, %{"stage" => code.id, "before" => ref(board, p)}) |> json_response(200)

      assert order(board, code) == [m.id, p.id, r.id]
    end

    test "position with no stage keeps the card in its stage at that slot", ctx do
      %{conn: conn, board: board, spec: spec} = ctx
      x = insert(:card, stage: spec, position: 1)
      m = insert(:card, stage: spec, position: 2)

      body = conn |> move(board, m, %{"position" => 1}) |> json_response(200)

      assert body["data"]["stage_id"] == spec.id
      assert order(board, spec) == [m.id, x.id]
    end

    test "an empty body keeps the card in its stage at the bottom", ctx do
      %{conn: conn, board: board, spec: spec} = ctx
      m = insert(:card, stage: spec, position: 1)
      x = insert(:card, stage: spec, position: 2)

      body = conn |> move(board, m, %{}) |> json_response(200)

      assert body["data"]["stage_id"] == spec.id
      assert order(board, spec) == [x.id, m.id]
    end

    test "more than one placement is a 422 invalid_request and moves nothing", ctx do
      %{conn: conn, board: board, spec: spec} = ctx
      x = insert(:card, stage: spec, position: 1)
      y = insert(:card, stage: spec, position: 2)

      for body <- [
            %{"position" => 1, "before" => ref(board, y)},
            %{"before" => ref(board, y), "after" => ref(board, y)}
          ] do
        error = conn |> move(board, x, body) |> json_response(422) |> Map.fetch!("error")
        assert error["code"] == "invalid_request"
        assert error["message"] == "send at most one of position, before or after"
      end

      reloaded = Cards.get_card_by_ref(board, ref(board, x))
      assert {reloaded.stage_id, reloaded.position} == {spec.id, x.position}
      assert order(board, spec) == [x.id, y.id]
    end

    test "an anchor in another stage is a 422 anchor_not_in_stage naming both stages", ctx do
      %{conn: conn, board: board, spec: spec, code: code} = ctx
      x = insert(:card, stage: spec, position: 1)
      q = insert(:card, stage: code, position: 1)

      error = conn |> move(board, x, %{"before" => ref(board, q)}) |> json_response(422) |> Map.fetch!("error")

      assert error["code"] == "anchor_not_in_stage"
      assert error["message"] == "#{ref(board, q)} is in Code, not Spec (anchor_not_in_stage)"
      assert Cards.get_card_by_ref(board, ref(board, x)).stage_id == spec.id
      assert order(board, code) == [q.id]
    end

    test "an anchor ref with no card on this board is a 404", %{conn: conn, board: board, spec: spec} do
      x = insert(:card, stage: spec, position: 1)

      assert conn
             |> move(board, x, %{"after" => Cards.format_ref(board.key, 99_999)})
             |> json_response(404)
    end

    test "an anchor ref belonging to another board's card is a 404", %{conn: conn, board: board, spec: spec} do
      x = insert(:card, stage: spec, position: 1)
      other_board = insert(:board)
      foreign = insert(:card, stage: insert(:stage, board: other_board))

      assert conn |> move(board, x, %{"before" => ref(other_board, foreign)}) |> json_response(404)
    end

    test "anchoring a card to itself is a 422 invalid_request", %{conn: conn, board: board, spec: spec} do
      x = insert(:card, stage: spec, position: 1)

      error = conn |> move(board, x, %{"before" => ref(board, x)}) |> json_response(422) |> Map.fetch!("error")

      assert error["code"] == "invalid_request"
      assert error["message"] == "a card can't be placed before or after itself"
    end

    test "a non-string anchor is a 422 invalid_request, not a crash", %{conn: conn, board: board, spec: spec} do
      x = insert(:card, stage: spec, position: 1)

      error = conn |> move(board, x, %{"before" => 42}) |> json_response(422) |> Map.fetch!("error")

      assert error["code"] == "invalid_request"
      assert error["message"] == "before and after take a card ref"
    end

    test "an archived card holding a slot doesn't skew a before placement", ctx do
      %{conn: conn, board: board, spec: spec, code: code} = ctx
      a = insert(:card, stage: spec, position: 1)
      _b = insert(:card, stage: spec, position: 2, archived_at: ~U[2026-12-01 00:00:00Z])
      y = insert(:card, stage: spec, position: 3)
      m = insert(:card, stage: code, position: 1)

      assert conn |> move(board, m, %{"stage" => spec.id, "before" => ref(board, y)}) |> json_response(200)

      assert order(board, spec) == [a.id, m.id, y.id]
    end

    test "a same-stage reorder of a card with a parked run never trips would_strand_run", ctx do
      %{conn: conn, board: board, code: code} = ctx
      flow = insert(:flow, board: board, key: "code", stage_id: code.id)
      other = insert(:card, stage: code, position: 1)
      card = insert(:card, stage: code, position: 2)
      insert(:run, card: card, flow_id: flow.id, flow_key: flow.key, status: :parked)

      body = conn |> move(board, card, %{"before" => ref(board, other)}) |> json_response(200)

      assert body["data"]["stage_id"] == code.id
      assert order(board, code) == [card.id, other.id]
    end
  end

  test "comments without a body returns 400 instead of crashing", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)
    assert conn |> post(~p"/api/cards/#{ref(board, card)}/comments", %{}) |> json_response(400)
  end

  test "needs-input without a question returns 400 instead of crashing", %{conn: conn, board: board, spec: spec} do
    card = insert(:card, stage: spec)
    assert conn |> post(~p"/api/cards/#{ref(board, card)}/needs-input", %{}) |> json_response(400)
  end
end
