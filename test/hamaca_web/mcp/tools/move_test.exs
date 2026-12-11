defmodule HamacaWeb.Mcp.Tools.MoveTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Repo
  alias HamacaWeb.Mcp.Format
  alias HamacaWeb.Mcp.Tools.Move

  # Relay (RE): Backlog (queue), Code (work, with a Review sub-lane) and Done.
  setup do
    user = insert(:user)
    board = insert(:board, name: "Relay", key: "RE", slug: unique_slug("relay"))
    insert(:membership, board: board, user: user)
    backlog = insert(:stage, board: board, name: "Backlog", type: :queue, position: 0)
    code = insert(:stage, board: board, name: "Code", type: :work, position: 1)
    done = insert(:stage, board: board, name: "Done", category: :complete, type: :done, position: 2)
    {:ok, review} = Boards.enable_lane(code, :review)

    %{
      user: user,
      actor: {:user, user.id, via: :claude},
      board: board,
      backlog: backlog,
      code: code,
      review: review,
      done: done
    }
  end

  defp card_url(board, card), do: Format.card_url(board, Cards.ref(board, card))

  defp reload(card), do: Repo.get!(Schemas.Card, card.id)

  defp seen(card), do: Cards.version(reload(card))

  defp moved_rows(card) do
    Repo.all(from(a in Schemas.Activity, where: a.card_id == ^card.id and a.type == :moved, order_by: [desc: a.id]))
  end

  defp minutes_ago(n), do: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -n * 60, :second)

  # Scenario 8
  test "moves an idle card to the bottom of a top-level stage, as the user via Claude", ctx do
    %{user: user, actor: actor, board: board, backlog: backlog, code: code} = ctx
    insert(:card, stage: backlog, position: 1)
    insert(:card, stage: backlog, position: 2)
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:ok, "Moved **#{ref}** to **Backlog**.\nLink: #{card_url(board, card)}"} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "backlog", "seen" => seen(card)})

    moved = reload(card)
    assert moved.stage_id == backlog.id

    last =
      Repo.one(
        from(c in Schemas.Card, where: c.stage_id == ^backlog.id, order_by: [desc: c.position], limit: 1, select: c.id)
      )

    assert last == card.id
    assert [newest | _] = moved_rows(card)
    assert newest.via == :claude
    assert newest.user_id == user.id
  end

  # Scenario 9
  test "an unknown stage lists the board's top-level stages and nothing moves", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:error,
            "Relay has no stage called \"code review\". Its stages are Backlog, Code and Done.\nLink: #{card_url(board, card)}"} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "code review", "seen" => seen(card)})

    assert reload(card).stage_id == code.id
    assert moved_rows(card) == []
  end

  # Scenario 9: a substage's own name is never a target either.
  test "a substage is never a target", ctx do
    %{user: user, actor: actor, board: board, code: code, review: review} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:error, text} = Move.call(user, actor, %{"ref" => ref, "stage" => review.name, "seen" => seen(card)})
    assert text =~ "Its stages are Backlog, Code and Done."
    assert reload(card).stage_id == code.id
  end

  # Scenario 10
  test "a card with a running run is refused, naming the run", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    run = insert(:run, card: card, current_node: "final_review", started_at: minutes_ago(12))
    ref = Cards.ref(board, card)

    assert {:error,
            "I can't move #{ref} while an agent is working it: run #{run.id}, final review, started 12m ago. " <>
              "Stop the run in Hamaca first, then ask me again.\nLink: #{card_url(board, card)}"} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => seen(card)})

    assert reload(card).stage_id == code.id
    assert moved_rows(card) == []
  end

  # Scenario 10
  test "a card with a parked run is refused the same way", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    run = insert(:run, card: card, status: :parked, current_node: nil, started_at: minutes_ago(12))
    ref = Cards.ref(board, card)

    assert {:error,
            "I can't move #{ref} while an agent is working it: run #{run.id}, starting, started 12m ago. " <>
              "Stop the run in Hamaca first, then ask me again.\nLink: #{card_url(board, card)}"} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => seen(card)})

    assert reload(card).stage_id == code.id
  end

  # Scenario 11
  test "a card already in the stage is refused", ctx do
    %{user: user, actor: actor, board: board, backlog: backlog} = ctx
    card = insert(:card, stage: backlog, status: :ready)
    ref = Cards.ref(board, card)

    assert {:error, "#{ref} is already in Backlog.\nLink: #{card_url(board, card)}"} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => seen(card)})

    assert moved_rows(card) == []
  end

  # Scenario 12
  test "a stale seen is refused and nothing moves", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    assert {:error, text} = Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => "stale0000000"})
    assert String.starts_with?(text, "#{ref} changed since I read it, so I didn't move it.")
    assert reload(card).stage_id == code.id
  end

  # Scenario 12
  test "ref and stage are required", %{user: user, actor: actor} do
    required = "ref and stage are required: pass the card's ref and the stage to move it to."

    assert {:error, required} == Move.call(user, actor, %{"ref" => "RE1", "seen" => "x"})
    assert {:error, required} == Move.call(user, actor, %{"stage" => "Backlog", "seen" => "x"})
  end

  # Scenario 12
  test "seen is required", %{user: user, actor: actor} do
    assert {:error, Format.seen_required("RE1")} == Move.call(user, actor, %{"ref" => "RE1", "stage" => "Backlog"})
  end

  # Scenario 12
  test "a card on a board the user isn't a member of is not found", %{user: user, actor: actor} do
    foreign = insert(:board, name: "Foreign", key: "FGN", slug: unique_slug("foreign"))
    card = insert(:card, stage: insert(:stage, board: foreign, name: "Code", type: :work), status: :working)
    insert(:stage, board: foreign, name: "Backlog", type: :queue)
    ref = Cards.ref(foreign, card)

    assert {:error, "No card #{ref} on your boards."} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => seen(card)})
  end

  test "a paused board refuses and nothing moves", ctx do
    %{user: user, actor: actor, board: board, code: code} = ctx
    card = insert(:card, stage: code, status: :working)
    ref = Cards.ref(board, card)

    Process.put(:billing_enabled, true)
    insert(:billing_account, user: board.owner, held_on: Date.utc_today(), hold_reason: "test")

    assert {:error, Format.paused_error(board)} ==
             Move.call(user, actor, %{"ref" => ref, "stage" => "Backlog", "seen" => seen(card)})

    assert reload(card).stage_id == code.id
  end

  # RE529 final review — the via-Claude actor must claim like the plain user actor (rule 3,
  # "the MOVER decides"): an unowned card moved into a work stage is owned by the user, not
  # handed to the agent, whether or not a flow works that stage.
  for ai? <- [true, false] do
    test "an unowned card moved into a work stage via Claude is claimed by the user (AI-enabled: #{ai?})", ctx do
      %{user: user, actor: actor, board: board, backlog: backlog} = ctx

      target =
        if unquote(ai?),
          do: insert_ai_stage(board: board, name: "Build", type: :work, position: 10),
          else: insert(:stage, board: board, name: "Build", type: :work, position: 10)

      card = insert(:card, stage: backlog)
      ref = Cards.ref(board, card)

      assert {:ok, _} = Move.call(user, actor, %{"ref" => ref, "stage" => "Build", "seen" => seen(card)})

      moved = card |> reload() |> Repo.preload(:owners, force: true)
      assert moved.stage_id == target.id
      assert [%{actor_type: :user, user_id: uid}] = moved.owners
      assert uid == user.id
    end
  end
end
