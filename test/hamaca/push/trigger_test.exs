defmodule Hamaca.Push.TriggerTest do
  use Hamaca.DataCase, async: true

  import ExUnit.CaptureLog

  alias Hamaca.Cards
  alias Hamaca.Push

  # A board with one stage, one card, and `n` resolved human members.
  defp board_with_members(n) do
    board = insert(:board)
    stage = insert(:stage, board: board)
    card = insert(:card, stage: stage, status: :working)
    users = for _ <- 1..n, do: insert(:user)
    for u <- users, do: insert(:membership, board: board, user: u)
    %{board: board, card: card, users: users}
  end

  defp with_device(user, token, platform \\ :ios) do
    {:ok, _} = Push.register_device(user, token, platform)
    user
  end

  describe "notification sound" do
    # iOS silently falls back to the default sound when the named file is not
    # in the app bundle, so pin the payload's sound to a file the Runner target
    # actually copies into it.
    test "names a sound file bundled into the iOS Runner target" do
      sound = Push.sound()
      pbxproj = File.read!("flutter/ios/Runner.xcodeproj/project.pbxproj")

      assert File.exists?(Path.join("flutter/ios/Runner", sound))
      assert pbxproj =~ "/* #{sound} in Resources */"
    end
  end

  describe "fires on the edge into a push-worthy status" do
    test "entering :needs_input delivers to each member's device" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      assert_received {:push_delivered, "tok-alice", payload}
      assert payload["kind"] == "needs_input"
      assert payload["aps"]["alert"]["title"] == "Question from the AI"
      assert payload["aps"]["alert"]["body"] == "#{board.key}#{card.ref_number}: #{card.title}"
      assert payload["card_ref"] == "#{board.key}#{card.ref_number}"
      assert payload["board_slug"] == board.slug
      assert payload["aps"]["sound"] == "keys_jingle.caf"
      assert payload["aps"]["badge"] == 1
    end

    test "entering :in_review uses the review copy" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "tok-alice", payload}
      assert payload["kind"] == "in_review"
      assert payload["aps"]["alert"]["title"] == "Ready for your review"
    end

    test "the badge is the recipient's own cross-board needs-you count" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      other_board = insert(:board)
      insert(:membership, board: other_board, user: alice)
      insert(:card, stage: insert(:stage, board: other_board), status: :in_review)
      insert(:card, stage: insert(:stage, board: board), status: :needs_input)

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      # the two pre-seeded cards + the one just triggered
      assert_received {:push_delivered, "tok-alice", %{"aps" => %{"badge" => 3}}}
    end
  end

  describe "per-platform payloads (RE528)" do
    test "an Android device gets an FCM v1 message and an iOS device the APNs payload" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "fcm-alice", :android)
      with_device(alice, "tok-alice")
      ref = Cards.ref(board, card)

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      assert_received {:push_delivered, "fcm-alice", payload}
      assert payload["message"]["token"] == "fcm-alice"

      assert payload["message"]["android"]["notification"] == Push.android_notification()

      assert payload["message"]["android"]["priority"] == "HIGH"
      assert payload["message"]["notification"]["title"] == "Question from the AI"
      assert payload["message"]["notification"]["body"] == "#{ref}: #{card.title}"

      assert payload["message"]["data"] == %{
               "card_ref" => ref,
               "board_slug" => board.slug,
               "kind" => "needs_input"
             }

      refute Map.has_key?(payload, "aps")

      assert_received {:push_delivered, "tok-alice", ios_payload}
      assert ios_payload["aps"]["alert"]["title"] == "Question from the AI"
      refute Map.has_key?(ios_payload, "message")
    end

    test "every FCM data value is a string" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "fcm-alice", :android)

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "fcm-alice", payload}
      data = payload["message"]["data"]
      assert Enum.all?(Map.values(data), &is_binary/1)
      assert data["kind"] == "in_review"
    end
  end

  describe "does not fire" do
    test "on a same-status re-set (level, not edge)" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      {:ok, card} = Cards.set_status(card, %{status: :needs_input}, :agent)
      assert_received {:push_delivered, "tok-alice", _}

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)
      refute_received {:push_delivered, _, _}
    end

    test "on a transition into a non-push status" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      {:ok, card} = Cards.set_status(card, %{status: :ready}, :agent)
      refute_received {:push_delivered, _, _}

      {:ok, _} = Cards.set_status(card, %{status: :working}, :agent)
      refute_received {:push_delivered, _, _}
    end

    test "when the update fails" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      assert {:error, %Ecto.Changeset{}} = Cards.set_status(card, %{status: :bogus}, :agent)
      refute_received {:push_delivered, _, _}
    end
  end

  describe "recipients" do
    test "every human member gets one push per device" do
      %{card: card, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-alice-phone")
      with_device(alice, "tok-alice-ipad")
      with_device(bob, "tok-bob")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "tok-alice-phone", _}
      assert_received {:push_delivered, "tok-alice-ipad", _}
      assert_received {:push_delivered, "tok-bob", _}
    end

    test "the acting user is skipped, others still notified" do
      %{card: card, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-alice")
      with_device(bob, "tok-bob")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, {:user, alice.id})

      assert_received {:push_delivered, "tok-bob", _}
      refute_received {:push_delivered, "tok-alice", _}
    end

    # RE529 — a user acting through Claude is still that user.
    test "the acting user is skipped when acting via Claude" do
      %{card: card, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-alice")
      with_device(bob, "tok-bob")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, {:user, alice.id, via: :claude})

      assert_received {:push_delivered, "tok-bob", _}
      refute_received {:push_delivered, "tok-alice", _}
    end

    test "the :agent actor excludes nobody" do
      %{card: card, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-alice")
      with_device(bob, "tok-bob")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "tok-alice", _}
      assert_received {:push_delivered, "tok-bob", _}
    end

    test "unresolved invite rows are skipped" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")
      insert(:membership, board: board, user: nil, email: "invited@example.com")

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "tok-alice", _}
      refute_received {:push_delivered, _, _}
    end

    test "a member with no registered device is simply skipped" do
      %{card: card, users: [_alice]} = board_with_members(1)

      assert {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)
      refute_received {:push_delivered, _, _}
    end
  end

  describe "fire-and-forget" do
    # A broken adapter, without defining a second module in this file (AGENTS.md forbids that):
    # a module that does not exist raises UndefinedFunctionError at the `adapter.deliver/2` call —
    # exactly the blast radius we need contained. The adapter is injected per call (ADR 0009
    # rule 1) instead of being written into application env, so this test is async-safe; the
    # containment being proven lives in Hamaca.Push, which is where the call is made.
    test "an exploding adapter never fails the caller" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      config = %{Push.config() | adapter: Hamaca.Push.Delivery.DoesNotExist}

      log =
        capture_log(fn ->
          assert :ok =
                   Push.card_status_changed(%{card | status: :needs_input}, :working, :agent,
                     config: config,
                     badge_fun: fn _ -> 0 end
                   )
        end)

      assert log =~ "[push] dispatch failed"
    end

    # The async branch (`config :hamaca, Hamaca.Push, async: true`, what production runs) dispatches
    # through a Task.Supervisor. If that named process is unavailable, `Task.Supervisor.start_child/2`
    # *exits* (:noproc) rather than returning an error tuple — this proves `dispatch/2` contains that
    # exit too, not just exceptions raised inside the dispatched fun. The unreachable supervisor is
    # injected by name rather than by terminating the app-wide one (ADR 0009 rule 1).
    test "the async branch never fails the caller when its task supervisor is unavailable" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      config = %{Push.config() | async: true, task_supervisor: :push_task_supervisor_that_does_not_exist}

      log =
        capture_log(fn ->
          assert :ok =
                   Push.card_status_changed(%{card | status: :needs_input}, :working, :agent,
                     config: config,
                     badge_fun: fn _ -> 0 end
                   )
        end)

      assert log =~ "[push] dispatch exit"
    end
  end

  describe "the real async path (Task.Supervisor actually runs the task)" do
    # Hamaca.Push.Delivery.Test resolves its target through `$callers`, which Task seeds with its
    # spawner — so a dispatched Task (a different process than the test) still reaches the test's
    # mailbox with no application-env key involved. Without this, async: true could only be
    # exercised by breaking the supervisor (above), never by letting a task actually deliver.
    test "a dispatched Task delivers the push back to the test process" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      config = %{Push.config() | async: true}

      assert :ok =
               Push.card_status_changed(%{card | status: :in_review}, :working, :agent,
                 config: config,
                 badge_fun: fn _ -> 0 end
               )

      assert_receive {:push_delivered, "tok-alice", payload}, 1000
      assert payload["kind"] == "in_review"
    end
  end

  describe "transactional callers (RLY-81 review fix)" do
    # Cards.set_status/3's push must never fire from inside an open transaction:
    # an uncommitted write is invisible to a Task running on another DB
    # connection (the async: true production path), and a push is irrevocable —
    # unlike a rolled-back write, it cannot be taken back once delivered.
    test "card_status_changed/3 does not dispatch while inside an open transaction" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      Repo.transaction(fn ->
        assert :ok = Push.card_status_changed(%{card | status: :in_review}, :working, :agent, badge_fun: fn _ -> 0 end)
      end)

      refute_received {:push_delivered, _, _}
    end

    # The canonical transactional caller: Cards.move_card/4 snaps a card's status
    # to the destination stage's default (ADR 0003) from inside its own
    # transaction. The push must still reach the recipient — just deferred until
    # after that transaction commits.
    test "moving a card into a review stage still delivers the push, once, after commit" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")
      review_stage = insert(:stage, board: board, type: :review, category: :complete)

      assert {:ok, moved} = Cards.move_card(card, review_stage, 0, :agent)
      assert moved.status == :in_review

      assert_received {:push_delivered, "tok-alice", payload}
      assert payload["kind"] == "in_review"
      refute_received {:push_delivered, _, _}
    end

    # RE428: answer_input/4 runs its notes, answer and status flip in one transaction;
    # the resume-into-:in_review push must still go out once it commits.
    test "answering a :needs_input card in a review stage delivers the review push after commit" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")
      review_stage = insert(:stage, board: board, type: :review)
      card = insert(:card, stage: review_stage, status: :needs_input)

      assert {:ok, answered} = Cards.answer_input(card, "go ahead", :agent)
      assert answered.status == :in_review

      assert_received {:push_delivered, "tok-alice", payload}
      assert payload["kind"] == "in_review"
      refute_received {:push_delivered, _, _}
    end

    # RE428: reject/4 wraps its move in a transaction; a reject landing in a review-type
    # target must still deliver the push move_card would have sent.
    test "rejecting into a review-type target delivers the review push after commit" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")
      target = insert(:stage, board: board, type: :review, position: 0)
      review = insert(:stage, board: board, type: :review, position: 1, reject_to_stage_id: target.id)
      card = insert(:card, stage: review, status: :needs_input)

      assert {:ok, rejected} = Cards.reject(card, "redo it", :agent)
      assert rejected.status == :in_review

      assert_received {:push_delivered, "tok-alice", payload}
      assert payload["kind"] == "in_review"
      refute_received {:push_delivered, _, _}
    end
  end

  # RE496: the silent, badge-only push on every event that can lower or change the count. Each
  # event fires once, after commit, to every resolved human member — the actor included.
  describe "badge-only push (RE496)" do
    # Compared with ==, never matched: a map pattern would accept extra keys (an alert, a sound).
    @badge_zero %{"aps" => %{"badge" => 0}}

    defp badge_only?(%{"aps" => aps} = payload), do: map_size(payload) == 1 and Map.keys(aps) == ["badge"]

    defp stalled_card(board) do
      stage = insert_ai_stage(board: board)
      card = insert(:card, stage: stage, status: :working)
      insert(:card_owner, card: card)
      insert(:activity, card: card, type: :failure, text: "agent stopped")
      card
    end

    test "answering a :needs_input card sends each member, actor included, one badge-only push" do
      %{board: board, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-a")
      with_device(bob, "tok-b")
      card = insert(:card, stage: insert(:stage, board: board), status: :needs_input)

      assert {:ok, answered} = Cards.answer_input(card, "yes", {:user, alice.id})
      refute answered.status in Push.notification_statuses()

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      assert_received {:push_delivered, "tok-b", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}
    end

    test "set_status out of :in_review sends the actor one badge-only push" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")
      card = insert(:card, stage: insert(:stage, board: board, type: :work), status: :in_review)

      assert {:ok, _} = Cards.set_status(card, %{status: :working}, {:user, alice.id})

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}
    end

    test "rejecting into a work stage sends the actor one badge-only push after commit" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")
      target = insert(:stage, board: board, type: :work, position: 0)
      review = insert(:stage, board: board, type: :review, position: 1, reject_to_stage_id: target.id)
      card = insert(:card, stage: review, status: :in_review)

      assert {:ok, rejected} = Cards.reject(card, "fix it", {:user, alice.id})
      refute rejected.status in Push.notification_statuses()

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}
    end

    test ":needs_input → :in_review is not a leave: the alert goes out, no badge-only push" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")
      card = insert(:card, stage: insert(:stage, board: board, type: :work), status: :needs_input)

      assert {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:push_delivered, "tok-a", payload}
      assert payload["aps"]["alert"]
      refute badge_only?(payload)
      refute_received {:push_delivered, _, _}
    end

    # The plan's scenario says `:done`, which is not a card status; any edge between two
    # non-needs-you statuses is the same "not a leave" case.
    test "an edge that never was needs-you (:working → :ready) pushes nothing" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")

      assert {:ok, _} = Cards.set_status(card, %{status: :ready}, :agent)

      refute_received {:push_delivered, _, _}
    end

    test "a cross-stage move that snaps :in_review away sends each member one badge-only push" do
      %{board: board, users: [alice, bob]} = board_with_members(2)
      with_device(alice, "tok-a")
      with_device(bob, "tok-b")
      review = insert(:stage, board: board, type: :review)
      work = insert(:stage, board: board, type: :work)
      card = insert(:card, stage: review, status: :in_review)

      assert {:ok, moved} = Cards.move_card(card, work, 0, {:user, alice.id})
      refute moved.status in Push.notification_statuses()

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      assert_received {:push_delivered, "tok-b", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}
    end

    test "archiving a :needs_input card sends one badge-only push; re-archiving sends nothing" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")
      card = insert(:card, stage: insert(:stage, board: board), status: :needs_input)

      assert {:ok, archived} = Cards.archive_card(card, {:user, alice.id})

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}

      assert {:ok, _} = Cards.archive_card(archived, {:user, alice.id})
      refute_received {:push_delivered, _, _}
    end

    test "archiving a non-counting :working card sends nothing" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")

      assert {:ok, _} = Cards.archive_card(card, {:user, alice.id})

      refute_received {:push_delivered, _, _}
    end

    test "archiving a stalled agent card sends one badge-only push" do
      %{board: board, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-a")
      card = stalled_card(board)
      assert Cards.needs_you_badge_count(alice) == 1

      assert {:ok, _} = Cards.archive_card(card, {:user, alice.id})

      assert_received {:push_delivered, "tok-a", payload}
      assert payload == @badge_zero
      refute_received {:push_delivered, _, _}
    end
  end

  describe "card_status_changed/3 directly" do
    test "returns :ok and does nothing for a non-push status" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")

      assert :ok = Push.card_status_changed(%{card | status: :working}, :ready, :agent, badge_fun: fn _ -> 0 end)
      refute_received {:push_delivered, _, _}
    end
  end

  describe "browser notifications (RE399)" do
    defp subscribe_all(users), do: Enum.each(users, &(:ok = Push.subscribe_user(&1)))

    test "every member gets the message on their own topic, token or not (needs_input)" do
      %{board: board, card: card, users: [alice, bob] = users} = board_with_members(2)
      subscribe_all(users)

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      ref = "#{board.key}#{card.ref_number}"

      for _ <- [alice, bob] do
        assert_received {:browser_notification, msg}
        assert msg.kind == "needs_input"
        assert msg.title == "Question from the AI"
        assert msg.body == "#{ref}: #{card.title}"
        assert msg.card_ref == ref
        assert msg.board_slug == board.slug
        assert msg.board_name == board.name
        assert msg.card_title == card.title
      end

      refute_received {:browser_notification, _}
      refute_received {:push_delivered, _, _}
    end

    test "entering :in_review uses the review copy" do
      %{card: card, users: users} = board_with_members(2)
      subscribe_all(users)

      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)

      assert_received {:browser_notification, msg}
      assert msg.kind == "in_review"
      assert msg.title == "Ready for your review"
    end

    test "a member with a device token gets both channels with identical copy" do
      %{card: card, users: [alice]} = board_with_members(1)
      with_device(alice, "tok-alice")
      subscribe_all([alice])

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      assert_received {:push_delivered, "tok-alice", payload}
      assert_received {:browser_notification, msg}
      assert payload["aps"]["alert"]["title"] == msg.title
      assert payload["aps"]["alert"]["body"] == msg.body
    end

    test "one event shares one id across recipients; the next event gets a new id" do
      %{card: card, users: users} = board_with_members(2)
      subscribe_all(users)

      {:ok, card} = Cards.set_status(card, %{status: :needs_input}, :agent)
      assert_received {:browser_notification, %{id: id1}}
      assert_received {:browser_notification, %{id: id2}}
      assert is_binary(id1)
      assert id1 == id2

      {:ok, card} = Cards.set_status(card, %{status: :working}, :agent)
      {:ok, _} = Cards.set_status(card, %{status: :in_review}, :agent)
      assert_received {:browser_notification, %{id: id3}}
      assert id3 != id1
    end

    test "the acting user is skipped" do
      %{card: card, users: [alice, _bob]} = board_with_members(2)
      subscribe_all([alice])

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, {:user, alice.id})

      refute_received {:browser_notification, _}
    end

    test "a member other than the actor is still notified" do
      %{card: card, users: [alice, bob]} = board_with_members(2)
      subscribe_all([bob])

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, {:user, alice.id})

      assert_received {:browser_notification, %{kind: "needs_input"}}
    end

    test "no message for a non-push status or a same-status re-set" do
      %{card: card, users: users} = board_with_members(1)
      subscribe_all(users)

      {:ok, card} = Cards.set_status(card, %{status: :ready}, :agent)
      refute_received {:browser_notification, _}

      {:ok, card} = Cards.set_status(card, %{status: :needs_input}, :agent)
      assert_received {:browser_notification, _}

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)
      refute_received {:browser_notification, _}
    end

    test "nothing is broadcast from a transaction that rolls back" do
      %{card: card, users: users} = board_with_members(1)
      subscribe_all(users)

      assert {:error, :nope} =
               Repo.transaction(fn ->
                 assert :ok =
                          Push.card_status_changed(%{card | status: :needs_input}, :working, :agent,
                            badge_fun: fn _ -> 0 end
                          )

                 Repo.rollback(:nope)
               end)

      refute_received {:browser_notification, _}
    end

    test "unresolved invite rows are skipped without crashing" do
      %{board: board, card: card, users: [alice]} = board_with_members(1)
      insert(:membership, board: board, user: nil, email: "invited@example.com")
      subscribe_all([alice])

      {:ok, _} = Cards.set_status(card, %{status: :needs_input}, :agent)

      assert_received {:browser_notification, %{kind: "needs_input"}}
      refute_received {:browser_notification, _}
    end

    test "user_topic/1 spells the per-user topic" do
      assert Push.user_topic(42) == "user:42:notify"
    end

    test "subscribe_user/1 accepts a user struct" do
      assert :ok = Push.subscribe_user(%Schemas.User{id: 42})
      Phoenix.PubSub.broadcast(Hamaca.PubSub, Push.user_topic(42), :ping)
      assert_received :ping
    end

    test "subscribe_user/1 accepts an integer id" do
      assert :ok = Push.subscribe_user(43)
      Phoenix.PubSub.broadcast(Hamaca.PubSub, Push.user_topic(43), :ping)
      assert_received :ping
    end
  end
end
