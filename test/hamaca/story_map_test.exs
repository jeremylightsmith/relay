defmodule Hamaca.StoryMapTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Events
  alias Hamaca.StoryMap
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.Release
  alias Schemas.StoryActivity
  alias Schemas.StoryStep

  setup do
    board = insert(:board)
    stage = insert(:stage, board: board)
    %{board: board, stage: stage}
  end

  describe "reads are board-scoped and position-ordered" do
    test "list_activities/1 returns only this board's activities in position order", %{board: board} do
      other = insert(:board)
      second = insert(:story_activity, board: board, name: "Second", position: 2)
      first = insert(:story_activity, board: board, name: "First", position: 1)
      insert(:story_activity, board: other, name: "Elsewhere", position: 1)

      assert Enum.map(StoryMap.list_activities(board), & &1.id) == [first.id, second.id]
    end

    test "list_activities/1 accepts a board id as well as a board", %{board: board} do
      activity = insert(:story_activity, board: board)

      assert Enum.map(StoryMap.list_activities(board.id), & &1.id) == [activity.id]
    end

    test "list_steps/1 returns the board's steps ordered by (activity, position)", %{board: board} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      t2 = insert(:story_step, story_activity: a1, position: 2)
      t1 = insert(:story_step, story_activity: a1, position: 1)
      t3 = insert(:story_step, story_activity: a2, position: 1)
      insert(:story_step, story_activity: insert(:story_activity, board: insert(:board)))

      assert Enum.map(StoryMap.list_steps(board), & &1.id) == [t1.id, t2.id, t3.id]
    end

    test "list_releases/1 returns only this board's releases in position order", %{board: board} do
      later = insert(:release, board: board, name: "Later", position: 3)
      mvp = insert(:release, board: board, name: "MVP", position: 1)
      insert(:release, board: insert(:board), name: "Elsewhere", position: 1)

      assert Enum.map(StoryMap.list_releases(board), & &1.name) == [mvp.name, later.name]
    end
  end

  describe "get_activity/2, get_step/2, get_release/2 — board-scoped single reads (RE526)" do
    test "return the record on its own board", %{board: board} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board)

      assert StoryMap.get_activity(board, activity.id).id == activity.id
      assert StoryMap.get_step(board, step.id).id == step.id
      assert StoryMap.get_release(board, release.id).id == release.id
    end

    test "return nil for another board's record or an unknown id", %{board: board} do
      other = insert(:board)
      activity = insert(:story_activity, board: other)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: other)

      assert StoryMap.get_activity(board, activity.id) == nil
      assert StoryMap.get_step(board, step.id) == nil
      assert StoryMap.get_release(board, release.id) == nil
      assert StoryMap.get_activity(board, -1) == nil
    end
  end

  describe "next_position/1 — the one definition of goes at the end" do
    test "an empty list starts at 1" do
      assert StoryMap.next_position([]) == 1
    end

    test "a list appends one past its highest position, sparse or out of order" do
      assert StoryMap.next_position([%{position: 1}, %{position: 2}]) == 3
      assert StoryMap.next_position([%{position: 7}, %{position: 2}]) == 8
      assert StoryMap.next_position([%{position: 3}, %{position: 40}, %{position: 12}]) == 41
    end

    test "it composes with the board-scoped reads it is called with", %{board: board} do
      insert(:story_activity, board: board, position: 4)
      insert(:story_activity, board: insert(:board), position: 99)

      assert StoryMap.next_position(StoryMap.list_activities(board)) == 5
    end
  end

  describe "structure writes" do
    test "create_activity/2 sets board_id from the board and never from input", %{board: board} do
      other = insert(:board)

      {:ok, activity} = StoryMap.create_activity(board, %{name: "Onboard", position: 1, board_id: other.id})

      assert activity.board_id == board.id
      assert activity.name == "Onboard"
    end

    test "create_activity/2 returns an error changeset for a blank name", %{board: board} do
      assert {:error, changeset} = StoryMap.create_activity(board, %{name: "", position: 1})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "an over-long name is an error changeset, not a Postgres crash", %{board: board} do
      # All three `name` columns are varchar(255); without a length validation `Repo.insert/1`
      # raises Postgrex 22001 instead of returning `{:error, changeset}`, and RE263 is the
      # first path that lets an end user supply these names.
      long = String.duplicate("a", 81)

      assert {:error, activity_cs} = StoryMap.create_activity(board, %{name: long, position: 1})
      assert "should be at most 80 character(s)" in errors_on(activity_cs).name

      activity = insert(:story_activity, board: board)
      assert {:error, step_cs} = StoryMap.create_step(activity, %{name: long, position: 1})
      assert "should be at most 80 character(s)" in errors_on(step_cs).name

      assert {:error, release_cs} = StoryMap.create_release(board, %{name: long, position: 1})
      assert "should be at most 80 character(s)" in errors_on(release_cs).name
    end

    test "a padded name is trimmed by the schema, not by the caller", %{board: board} do
      # `Schemas.Board` pairs its name length cap with `update_change(:name, &String.trim/1)`;
      # these three did not, so " Foo " stored its padding and every future write path
      # (RE261's rename) would have to re-trim in the web layer to stay correct.
      assert {:ok, activity} = StoryMap.create_activity(board, %{name: "  Onboard  ", position: 1})
      assert activity.name == "Onboard"

      assert {:ok, step} = StoryMap.create_step(activity, %{name: "  Sign in  ", position: 1})
      assert step.name == "Sign in"

      assert {:ok, release} = StoryMap.create_release(board, %{name: "  MVP 2  ", position: 9})
      assert release.name == "MVP 2"
    end

    test "update_activity/2 renames", %{board: board} do
      activity = insert(:story_activity, board: board, name: "Old")

      {:ok, updated} = StoryMap.update_activity(activity, %{name: "New"})

      assert updated.name == "New"
    end

    test "delete_activity/1 removes it", %{board: board} do
      activity = insert(:story_activity, board: board)

      assert {:ok, _} = StoryMap.delete_activity(activity)
      assert Repo.get(StoryActivity, activity.id) == nil
    end

    test "reorder_activities/2 rewrites positions to 1..n and ignores foreign ids", %{board: board} do
      a = insert(:story_activity, board: board, position: 1)
      b = insert(:story_activity, board: board, position: 2)
      foreign = insert(:story_activity, board: insert(:board), position: 9)

      assert :ok = StoryMap.reorder_activities(board, [b.id, a.id, foreign.id])

      assert Enum.map(StoryMap.list_activities(board), & &1.id) == [b.id, a.id]
      assert Repo.get!(StoryActivity, foreign.id).position == 9
    end

    test "create_step/2 takes board_id from the parent activity", %{board: board} do
      activity = insert(:story_activity, board: board)

      {:ok, step} = StoryMap.create_step(activity, %{name: "Sign in", position: 1})

      assert step.board_id == board.id
      assert step.story_activity_id == activity.id
    end

    test "create_step/2 accepts an activity id", %{board: board} do
      activity = insert(:story_activity, board: board)

      {:ok, step} = StoryMap.create_step(activity.id, %{name: "Sign in", position: 1})

      assert step.board_id == board.id
      assert step.story_activity_id == activity.id
    end

    test "update_step/2 moves a step to another activity on the same board", %{board: board} do
      a1 = insert(:story_activity, board: board)
      a2 = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: a1)

      {:ok, moved} = StoryMap.update_step(step, %{story_activity_id: a2.id})

      assert moved.story_activity_id == a2.id
    end

    test "update_step/2 drags mapped cards' story_activity_id along with the step", %{board: board, stage: stage} do
      a1 = insert(:story_activity, board: board)
      a2 = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: a1)
      card = insert(:card, board: board, stage: stage)
      {:ok, card} = StoryMap.assign_card(card, %{story_step_id: step.id})
      assert card.story_activity_id == a1.id

      Events.subscribe(board.id)
      {:ok, _moved} = StoryMap.update_step(step, %{story_activity_id: a2.id})

      assert Repo.get!(Card, card.id).story_activity_id == a2.id
      assert_receive {:card_upserted, %Card{id: id, story_activity_id: activity_id}}
      assert id == card.id
      assert activity_id == a2.id
    end

    test "update_step/2 leaves cards mapped to other steps alone", %{board: board, stage: stage} do
      a1 = insert(:story_activity, board: board)
      a2 = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: a1)
      other_step = insert(:story_step, story_activity: a1)
      other_card = insert(:card, board: board, stage: stage)
      {:ok, other_card} = StoryMap.assign_card(other_card, %{story_step_id: other_step.id})

      {:ok, _moved} = StoryMap.update_step(step, %{story_activity_id: a2.id})

      assert Repo.get!(Card, other_card.id).story_activity_id == a1.id
    end

    test "update_step/2 rejects a move to another board's activity", %{board: board} do
      step = insert(:story_step, story_activity: insert(:story_activity, board: board))
      foreign = insert(:story_activity, board: insert(:board))

      assert {:error, changeset} = StoryMap.update_step(step, %{story_activity_id: foreign.id})
      assert "must belong to the same board" in errors_on(changeset).story_activity_id
      assert Repo.get!(StoryStep, step.id).story_activity_id == step.story_activity_id
    end

    test "delete_step/1 removes it", %{board: board} do
      step = insert(:story_step, story_activity: insert(:story_activity, board: board))

      assert {:ok, _} = StoryMap.delete_step(step)
      assert Repo.get(StoryStep, step.id) == nil
    end

    test "create/update/delete/reorder releases", %{board: board} do
      {:ok, release} = StoryMap.create_release(board, %{name: "Beta", position: 4})
      assert release.board_id == board.id

      {:ok, renamed} = StoryMap.update_release(release, %{name: "Beta 2"})
      assert renamed.name == "Beta 2"

      other = insert(:release, board: board, position: 5)
      assert :ok = StoryMap.reorder_releases(board, [other.id, renamed.id])
      assert Repo.get!(Release, other.id).position == 1
      assert Repo.get!(Release, renamed.id).position == 2

      assert {:ok, _} = StoryMap.delete_release(renamed)
      assert Repo.get(Release, renamed.id) == nil
    end
  end

  describe "insert_at/4 — the one ordering rule" do
    test ":before inserts the dragged id immediately before the target" do
      assert StoryMap.insert_at([1, 2, 3], 3, 1, :before) == [3, 1, 2]
      assert StoryMap.insert_at([1, 2, 3], 1, 3, :before) == [2, 1, 3]
    end

    test ":after inserts the dragged id immediately after the target" do
      assert StoryMap.insert_at([1, 2, 3], 1, 3, :after) == [2, 3, 1]
      assert StoryMap.insert_at([1, 2, 3], 3, 1, :after) == [1, 3, 2]
      assert StoryMap.insert_at([1, 2, 3], 1, 2, :after) == [2, 1, 3]
    end

    test ":before the next id resolves to the current position" do
      assert StoryMap.insert_at([1, 2, 3], 1, 2, :before) == [1, 2, 3]
    end

    test "dropping something on itself is the identity on either side" do
      assert StoryMap.insert_at([1, 2, 3], 2, 2, :before) == [1, 2, 3]
      assert StoryMap.insert_at([1, 2, 3], 2, 2, :after) == [1, 2, 3]
    end

    test "a target that is not in the list appends, on either side" do
      assert StoryMap.insert_at([1, 2, 3], 1, 99, :before) == [2, 3, 1]
      assert StoryMap.insert_at([1, 2, 3], 1, 99, :after) == [2, 3, 1]
      assert StoryMap.insert_at([], 1, 99, :after) == [1]
    end

    test "an id that is not in the list is inserted rather than lost" do
      assert StoryMap.insert_at([1, 2], 9, 2, :before) == [1, 9, 2]
      assert StoryMap.insert_at([1, 2], 9, 1, :after) == [1, 9, 2]
    end
  end

  describe "drop_sides/0 and parse_drop_side/1" do
    test "the closed set of sides is exactly before and after" do
      assert StoryMap.drop_sides() == [:before, :after]
    end

    test "parses the wire strings and defaults everything else to :before" do
      assert StoryMap.parse_drop_side("before") == :before
      assert StoryMap.parse_drop_side("after") == :after
      assert StoryMap.parse_drop_side(nil) == :before
      assert StoryMap.parse_drop_side("") == :before
      assert StoryMap.parse_drop_side("middle") == :before
      assert StoryMap.parse_drop_side(1) == :before
    end

    test "every side round-trips through its wire string" do
      sides = StoryMap.drop_sides()
      assert Enum.map(sides, &StoryMap.parse_drop_side(to_string(&1))) == sides
    end
  end

  describe "deleting a structure that still holds cards" do
    setup %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board)
      card = insert(:card, board: board, stage: stage)
      {:ok, card} = StoryMap.assign_card(card, %{story_step_id: step.id, release_id: release.id})

      %{activity: activity, step: step, release: release, card: card}
    end

    test "delete_activity/1 refuses while a card points at it, and succeeds once it does not",
         ctx do
      assert {:error, :not_empty} = StoryMap.delete_activity(ctx.activity)
      assert Repo.get(StoryActivity, ctx.activity.id)

      {:ok, _unmapped} = StoryMap.unassign_card(ctx.card)

      assert {:ok, _deleted} = StoryMap.delete_activity(ctx.activity)
      assert Repo.get(StoryActivity, ctx.activity.id) == nil
    end

    test "delete_step/1 refuses while a card points at it, and succeeds once it does not", ctx do
      assert {:error, :not_empty} = StoryMap.delete_step(ctx.step)
      assert Repo.get(StoryStep, ctx.step.id)

      {:ok, _unmapped} = StoryMap.unassign_card(ctx.card)

      assert {:ok, _deleted} = StoryMap.delete_step(ctx.step)
      assert Repo.get(StoryStep, ctx.step.id) == nil
    end

    test "delete_release/1 refuses while a card points at it, and succeeds once it does not",
         ctx do
      assert {:error, :not_empty} = StoryMap.delete_release(ctx.release)
      assert Repo.get(Release, ctx.release.id)

      {:ok, _cleared} = StoryMap.assign_card(ctx.card, %{story_step_id: ctx.step.id})

      assert {:ok, _deleted} = StoryMap.delete_release(ctx.release)
      assert Repo.get(Release, ctx.release.id) == nil
    end

    # `Cards.list_cards/1` never shows archived cards, so the grid counts 0 and renders an
    # ENABLED ✕. Without the `is_nil(archived_at)` filter the server would then refuse it — a
    # dead button.
    test "a structure holding only ARCHIVED cards deletes fine", %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board)
      card = insert(:card, board: board, stage: stage)
      {:ok, card} = StoryMap.assign_card(card, %{story_step_id: step.id, release_id: release.id})
      {:ok, _archived} = Cards.archive_card(card)

      assert {:ok, _} = StoryMap.delete_step(step)
      assert {:ok, _} = StoryMap.delete_activity(activity)
      assert {:ok, _} = StoryMap.delete_release(release)
    end

    test "a refused delete broadcasts nothing", %{board: board} = ctx do
      Events.subscribe(board.id)

      assert {:error, :not_empty} = StoryMap.delete_activity(ctx.activity)

      refute_receive {:story_map_changed, _board_id}
    end

    test "a structure on another board's card does not block this board's delete",
         %{board: board} do
      # The count is board-scoped as well as id-scoped: two boards can hold the same id space
      # only by coincidence, but the `where` proves the scoping is not accidental.
      activity = insert(:story_activity, board: board)
      other_board = insert(:board)
      other_stage = insert(:stage, board: other_board)
      other_activity = insert(:story_activity, board: other_board)
      other_card = insert(:card, board: other_board, stage: other_stage)
      {:ok, _} = StoryMap.assign_card(other_card, %{story_activity_id: other_activity.id})

      assert {:ok, _deleted} = StoryMap.delete_activity(activity)
    end
  end

  describe "move_step/3 — the single step-repositioning entry point" do
    test "moves a step to another activity, renumbers, and drags its mapped cards along",
         %{board: board, stage: stage} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      moving = insert(:story_step, story_activity: a1, position: 1)
      first = insert(:story_step, story_activity: a2, position: 1)
      second = insert(:story_step, story_activity: a2, position: 2)
      card = insert(:card, board: board, stage: stage)
      {:ok, card} = StoryMap.assign_card(card, %{story_step_id: moving.id})
      assert card.story_activity_id == a1.id

      Events.subscribe(board.id)

      assert {:ok, moved} = StoryMap.move_step(moving, a2.id, [first.id, moving.id, second.id])

      assert moved.story_activity_id == a2.id
      assert moved.position == 2
      assert Repo.get!(StoryStep, first.id).position == 1
      assert Repo.get!(StoryStep, second.id).position == 3
      assert Repo.get!(Card, card.id).story_activity_id == a2.id

      assert_receive {:card_upserted, %Card{id: card_id, story_activity_id: activity_id}}
      assert card_id == card.id
      assert activity_id == a2.id
      assert_receive {:story_map_changed, board_id}
      assert board_id == board.id
    end

    test "within one activity it is a pure renumber and moves no card", %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      a = insert(:story_step, story_activity: activity, position: 1)
      b = insert(:story_step, story_activity: activity, position: 2)
      card = insert(:card, board: board, stage: stage)
      {:ok, card} = StoryMap.assign_card(card, %{story_step_id: b.id})

      Events.subscribe(board.id)

      assert {:ok, moved} = StoryMap.move_step(b, activity.id, [b.id, a.id])

      assert moved.story_activity_id == activity.id
      assert moved.position == 1
      assert Repo.get!(StoryStep, a.id).position == 2
      assert Repo.get!(Card, card.id).story_activity_id == activity.id
      refute_receive {:card_upserted, _card}
    end

    test "it rejects a move to another board's activity and writes nothing", %{board: board} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity, position: 1)
      foreign = insert(:story_activity, board: insert(:board))

      assert {:error, changeset} = StoryMap.move_step(step, foreign.id, [step.id])
      assert "must belong to the same board" in errors_on(changeset).story_activity_id

      reloaded = Repo.get!(StoryStep, step.id)
      assert reloaded.story_activity_id == activity.id
      assert reloaded.position == 1
    end

    test "ids from another board are ignored by the renumber", %{board: board} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity, position: 1)
      foreign = insert(:story_step, story_activity: insert(:story_activity, board: insert(:board)), position: 9)

      assert {:ok, _moved} = StoryMap.move_step(step, activity.id, [foreign.id, step.id])

      assert Repo.get!(StoryStep, foreign.id).position == 9
      assert Repo.get!(StoryStep, step.id).position == 2
    end
  end

  describe "assign_card/2" do
    setup %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board)
      card = insert(:card, stage: stage)

      %{activity: activity, step: step, release: release, card: card}
    end

    test "sets all three columns", %{card: card, activity: activity, step: step, release: release} do
      {:ok, assigned} =
        StoryMap.assign_card(card, %{
          story_activity_id: activity.id,
          story_step_id: step.id,
          release_id: release.id
        })

      assert assigned.story_activity_id == activity.id
      assert assigned.story_step_id == step.id
      assert assigned.release_id == release.id
    end

    test "derives the activity from the step, ignoring a conflicting one", %{
      card: card,
      step: step,
      activity: activity,
      board: board
    } do
      conflicting = insert(:story_activity, board: board)

      {:ok, assigned} =
        StoryMap.assign_card(card, %{story_step_id: step.id, story_activity_id: conflicting.id})

      assert assigned.story_activity_id == activity.id
      assert assigned.story_step_id == step.id
    end

    test "a step alone is enough — the activity comes from it", %{card: card, step: step, activity: activity} do
      {:ok, assigned} = StoryMap.assign_card(card, %{story_step_id: step.id})

      assert assigned.story_activity_id == activity.id
    end

    test "an activity with no step is the 'No step yet' state", %{card: card, activity: activity} do
      {:ok, assigned} = StoryMap.assign_card(card, %{story_activity_id: activity.id})

      assert assigned.story_activity_id == activity.id
      assert assigned.story_step_id == nil
    end

    test "a mapped card may have no release", %{card: card, step: step} do
      {:ok, assigned} = StoryMap.assign_card(card, %{story_step_id: step.id})

      assert assigned.release_id == nil
    end

    test "omitted columns are cleared — assign_card/2 sets the whole placement", %{
      card: card,
      step: step,
      release: release,
      activity: activity
    } do
      {:ok, mapped} =
        StoryMap.assign_card(card, %{story_step_id: step.id, release_id: release.id})

      assert mapped.release_id == release.id

      {:ok, remapped} = StoryMap.assign_card(mapped, %{story_activity_id: activity.id})

      assert remapped.story_activity_id == activity.id
      assert remapped.story_step_id == nil
      assert remapped.release_id == nil
    end

    test "rejects an activity from another board", %{card: card} do
      foreign = insert(:story_activity, board: insert(:board))

      assert {:error, changeset} = StoryMap.assign_card(card, %{story_activity_id: foreign.id})
      assert "does not belong to this card's board" in errors_on(changeset).story_activity_id
    end

    test "rejects a step from another board", %{card: card} do
      foreign = insert(:story_step, story_activity: insert(:story_activity, board: insert(:board)))

      assert {:error, changeset} = StoryMap.assign_card(card, %{story_step_id: foreign.id})
      assert "does not belong to this card's board" in errors_on(changeset).story_step_id
    end

    test "rejects a release from another board", %{card: card} do
      foreign = insert(:release, board: insert(:board))

      assert {:error, changeset} = StoryMap.assign_card(card, %{release_id: foreign.id})
      assert "does not belong to this card's board" in errors_on(changeset).release_id
    end
  end

  describe "unassign_card/1" do
    test "clears all three columns", %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board)

      card =
        insert(:card,
          stage: stage,
          story_activity_id: activity.id,
          story_step_id: step.id,
          release_id: release.id
        )

      {:ok, cleared} = StoryMap.unassign_card(card)

      assert cleared.story_activity_id == nil
      assert cleared.story_step_id == nil
      assert cleared.release_id == nil
    end
  end

  describe "story-map position" do
    setup %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      other_step = insert(:story_step, story_activity: activity, position: 2)
      release = insert(:release, board: board)

      %{activity: activity, step: step, other_step: other_step, release: release, stage: stage}
    end

    test "without :position a card is appended last, and the whole cell is renumbered 1..n", ctx do
      place(ctx.stage, "First", ctx.step, ctx.release)
      place(ctx.stage, "Second", ctx.step, ctx.release)
      third = place(ctx.stage, "Third", ctx.step, ctx.release)

      assert cell_order(ctx.step, ctx.release) == ["First", "Second", "Third"]
      assert third.story_map_position == 3

      positions =
        Card
        |> where([c], c.story_step_id == ^ctx.step.id)
        |> Repo.all()
        |> Enum.map(& &1.story_map_position)
        |> Enum.sort()

      assert positions == [1, 2, 3]
    end

    test "with :position the card lands at that 0-based index", ctx do
      place(ctx.stage, "First", ctx.step, ctx.release)
      place(ctx.stage, "Second", ctx.step, ctx.release)
      moved = place(ctx.stage, "Jumped", ctx.step, ctx.release, %{position: 1})

      assert cell_order(ctx.step, ctx.release) == ["First", "Jumped", "Second"]
      assert moved.story_map_position == 2
    end

    test "the first-ever drag into an all-nil cell still lands where it was dropped", ctx do
      # Every card here is nil-positioned — exactly the day-one state, so the cards are inserted
      # already mapped rather than through assign_card/2 (which would position them). Writing
      # only the moved card's position would slam it to the top however far down the user
      # dropped it; renumbering the whole cell is what makes this land at the bottom.
      mapped = [
        story_activity_id: ctx.activity.id,
        story_step_id: ctx.step.id,
        release_id: ctx.release.id
      ]

      insert(:card, [stage: ctx.stage, title: "A", position: 1] ++ mapped)
      insert(:card, [stage: ctx.stage, title: "B", position: 2] ++ mapped)

      dropped = place(ctx.stage, "Dropped", ctx.step, ctx.release, %{position: 2})

      assert cell_order(ctx.step, ctx.release) == ["A", "B", "Dropped"]
      assert dropped.story_map_position == 3
    end

    test "an out-of-range index is clamped, not an error", ctx do
      place(ctx.stage, "First", ctx.step, ctx.release)
      high = place(ctx.stage, "High", ctx.step, ctx.release, %{position: 99})
      low = place(ctx.stage, "Low", ctx.step, ctx.release, %{position: -5})

      assert high.story_map_position == 2
      assert low.story_map_position == 1
      assert cell_order(ctx.step, ctx.release) == ["Low", "First", "High"]
    end

    test "the renumber is scoped to the target cell", ctx do
      other_column = place(ctx.stage, "Other column", ctx.other_step, ctx.release)
      other_lane_release = insert(:release, board: ctx.board, position: 2)
      other_lane = place(ctx.stage, "Other lane", ctx.step, other_lane_release)

      place(ctx.stage, "Target A", ctx.step, ctx.release)
      place(ctx.stage, "Target B", ctx.step, ctx.release, %{position: 0})

      assert Repo.get!(Card, other_column.id).story_map_position == other_column.story_map_position
      assert Repo.get!(Card, other_lane.id).story_map_position == other_lane.story_map_position
      assert cell_order(ctx.step, ctx.release) == ["Target B", "Target A"]
    end

    test "unassign_card/1 nils story_map_position along with the three columns", ctx do
      card = place(ctx.stage, "Mapped", ctx.step, ctx.release)
      assert card.story_map_position == 1

      {:ok, cleared} = StoryMap.unassign_card(card)

      assert cleared.story_activity_id == nil
      assert cleared.story_step_id == nil
      assert cleared.release_id == nil
      assert cleared.story_map_position == nil
    end

    test "a foreign id writes nothing at all — including no renumber", ctx do
      first = place(ctx.stage, "First", ctx.step, ctx.release)
      second = place(ctx.stage, "Second", ctx.step, ctx.release)
      foreign = insert(:release, board: insert(:board))
      intruder = insert(:card, stage: ctx.stage, title: "Intruder")

      assert {:error, _changeset} =
               StoryMap.assign_card(intruder, %{story_step_id: ctx.step.id, release_id: foreign.id})

      assert Repo.get!(Card, first.id).story_map_position == 1
      assert Repo.get!(Card, second.id).story_map_position == 2
      assert Repo.get!(Card, intruder.id).story_map_position == nil
    end

    test "a renumbered sibling keeps its updated_at; the moved card's is refreshed", ctx do
      # `updated_at` is this app's recency proxy behind two board-side orderings the story map
      # never shows — the Done column's render window (Cards.list_stage_cards/2) and everyone's
      # needs-you feed (Cards.needs_you_feed/1). A cell spans every stage by construction, so
      # re-stamping a sibling on a map drag would silently reorder both lenses.
      sibling = place(ctx.stage, "Sibling", ctx.step, ctx.release)
      moved = place(ctx.stage, "Moved", ctx.step, ctx.release)

      stale = ~U[2020-01-01 00:00:00Z]

      {2, _} =
        Repo.update_all(from(c in Card, where: c.id in ^[sibling.id, moved.id]), set: [updated_at: stale])

      {:ok, _} =
        StoryMap.assign_card(Repo.get!(Card, moved.id), %{
          story_step_id: ctx.step.id,
          release_id: ctx.release.id,
          position: 0
        })

      renumbered = Repo.get!(Card, sibling.id)
      assert renumbered.story_map_position == 2
      assert renumbered.updated_at == stale

      assert Repo.get!(Card, moved.id).updated_at != stale
    end

    test "exactly one {:card_upserted, _} is broadcast per placement — the moved card", ctx do
      place(ctx.stage, "First", ctx.step, ctx.release)
      place(ctx.stage, "Second", ctx.step, ctx.release)

      :ok = Events.subscribe(ctx.board.id)

      moved = place(ctx.stage, "Third", ctx.step, ctx.release, %{position: 0})
      moved_id = moved.id

      assert_receive {:card_upserted, %Card{id: ^moved_id}}
      refute_receive {:card_upserted, _other}, 100
    end
  end

  describe "realtime" do
    setup %{board: board} do
      :ok = Events.subscribe(board.id)
      :ok
    end

    test "a structure write broadcasts {:story_map_changed, board_id}", %{board: board} do
      board_id = board.id

      {:ok, activity} = StoryMap.create_activity(board, %{name: "Onboard", position: 1})
      assert_receive {:story_map_changed, ^board_id}

      {:ok, _} = StoryMap.update_activity(activity, %{name: "Onboarding"})
      assert_receive {:story_map_changed, ^board_id}

      {:ok, _step} = StoryMap.create_step(activity, %{name: "Sign in", position: 1})
      assert_receive {:story_map_changed, ^board_id}

      {:ok, _} = StoryMap.delete_activity(activity)
      assert_receive {:story_map_changed, ^board_id}
    end

    test "a failed structure write broadcasts nothing", %{board: board} do
      {:error, _changeset} = StoryMap.create_activity(board, %{name: "", position: 1})

      refute_receive {:story_map_changed, _board_id}, 100
    end

    test "assign_card/2 broadcasts {:card_upserted, card} with owners preloaded",
         %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      {:ok, card} = Cards.create_card(stage, %{title: "Mapped"})
      card_id = card.id
      activity_id = activity.id

      {:ok, _} = StoryMap.assign_card(card, %{story_activity_id: activity.id})

      assert_receive {:card_upserted, %Card{id: ^card_id, story_activity_id: ^activity_id, owners: owners}}
                     when is_list(owners)
    end

    test "unassign_card/1 broadcasts {:card_upserted, card}", %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      card = insert(:card, stage: stage, story_activity_id: activity.id)
      card_id = card.id

      {:ok, _} = StoryMap.unassign_card(card)

      assert_receive {:card_upserted, %Card{id: ^card_id, story_activity_id: nil}}
    end
  end

  describe "replace_cards/3" do
    setup %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board, position: 1)
      s1 = insert(:story_step, story_activity: activity, position: 1)
      s2 = insert(:story_step, story_activity: activity, position: 2)
      s3 = insert(:story_step, story_activity: insert(:story_activity, board: board, position: 2))
      r1 = insert(:release, board: board, position: 1)
      r2 = insert(:release, board: board, position: 2)

      %{activity: activity, s1: s1, s2: s2, s3: s3, r1: r1, r2: r2, stage: stage}
    end

    test ":release re-places each card in its new release, keeping its step, appended in order", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      b = place(ctx.stage, "B", ctx.s2, ctx.r1)
      place(ctx.stage, "C", ctx.s1, ctx.r2)

      assert {:ok, [a2, b2]} = StoryMap.replace_cards([a, b], :release, ctx.r2.id)

      assert {a2.id, a2.story_step_id, a2.story_activity_id, a2.release_id} ==
               {a.id, ctx.s1.id, ctx.activity.id, ctx.r2.id}

      assert {b2.id, b2.story_step_id, b2.story_activity_id, b2.release_id} ==
               {b.id, ctx.s2.id, ctx.activity.id, ctx.r2.id}

      assert cell_order(ctx.s1, ctx.r2) == ["C", "A"]
      assert Repo.get!(Card, a.id).stage_id == a.stage_id
      assert Repo.get!(Card, b.id).stage_id == b.stage_id
    end

    test ":release with nil moves the cards to (No release), keeping their step", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)

      assert {:ok, [_]} = StoryMap.replace_cards([a], :release, nil)

      reloaded = Repo.get!(Card, a.id)
      assert reloaded.release_id == nil
      assert reloaded.story_step_id == ctx.s1.id
    end

    test ":step re-places each card in the new step, keeping its release, with the derived activity", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      b = place(ctx.stage, "B", ctx.s1, ctx.r2)

      assert {:ok, [_, _]} = StoryMap.replace_cards([a, b], :step, ctx.s3.id)

      a2 = Repo.get!(Card, a.id)
      b2 = Repo.get!(Card, b.id)
      assert {a2.story_step_id, a2.release_id} == {ctx.s3.id, ctx.r1.id}
      assert {b2.story_step_id, b2.release_id} == {ctx.s3.id, ctx.r2.id}
      assert a2.story_activity_id == ctx.s3.story_activity_id
      assert b2.story_activity_id == ctx.s3.story_activity_id
    end

    test "a card already on that value is left untouched and not returned", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      b = place(ctx.stage, "B", ctx.s2, ctx.r1)
      stale = ~U[2020-01-01 00:00:00Z]
      {1, _} = Repo.update_all(from(c in Card, where: c.id == ^a.id), set: [updated_at: stale])

      assert {:ok, [b2]} = StoryMap.replace_cards([a, b], :step, ctx.s1.id)

      assert b2.id == b.id
      untouched = Repo.get!(Card, a.id)
      assert untouched.story_map_position == a.story_map_position
      assert untouched.updated_at == stale
    end

    test "a foreign id rolls everything back", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      foreign = insert(:release, board: insert(:board))

      assert {:error, %Ecto.Changeset{}} = StoryMap.replace_cards([a], :release, foreign.id)

      unchanged = Repo.get!(Card, a.id)

      assert {unchanged.story_step_id, unchanged.release_id, unchanged.story_map_position} ==
               {ctx.s1.id, ctx.r1.id, a.story_map_position}
    end

    test "a failure part-way leaves the earlier cards unwritten", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      other_board_card = insert(:card, stage: insert(:stage, board: insert(:board)))

      assert {:error, %Ecto.Changeset{}} = StoryMap.replace_cards([a, other_board_card], :release, ctx.r2.id)

      assert Repo.get!(Card, a.id).release_id == ctx.r1.id
    end

    test "broadcasts {:card_upserted, card} exactly once per changed card, with the new value", ctx do
      a = place(ctx.stage, "A", ctx.s1, ctx.r1)
      b = place(ctx.stage, "B", ctx.s1, ctx.r1)
      :ok = Events.subscribe(ctx.board.id)
      {a_id, b_id, r2_id} = {a.id, b.id, ctx.r2.id}

      assert {:ok, _} = StoryMap.replace_cards([a, b], :release, ctx.r2.id)

      assert_receive {:card_upserted, %Card{id: ^a_id, release_id: ^r2_id}}
      assert_receive {:card_upserted, %Card{id: ^b_id, release_id: ^r2_id}}
      refute_receive {:card_upserted, _another}, 100
    end
  end

  # The cell's cards in the order the grid would render them: story_map_position ascending
  # (nils last), ties broken by the board order list_cards/1 returns.
  defp cell_order(step, release) do
    Card
    |> where([c], c.story_step_id == ^step.id and c.release_id == ^release.id)
    |> order_by([c], asc: c.story_map_position, asc: c.stage_id, asc: c.position, asc: c.id)
    |> Repo.all()
    |> Enum.map(& &1.title)
  end

  defp place(stage, title, step, release, attrs \\ %{}) do
    card = insert(:card, stage: stage, title: title)
    attrs = Map.merge(%{story_step_id: step.id, release_id: release.id}, attrs)
    {:ok, placed} = StoryMap.assign_card(card, attrs)
    placed
  end

  describe "shared map view settings (RE257)" do
    setup do
      user = insert(:user)
      board = Boards.get_or_create_default_board(user)
      %{user: user, board: board}
    end

    test "view_defaults/0 is the one definition of the shared key set" do
      # RE257 — every setting that drives grid GEOMETRY lives here, because raw-pixel cursors
      # are only sound while every viewer renders the same grid. jsonb, so zoom is a string.
      # RE259 adds the four filter/focus keys: two lists and one nullable id. RE276 adds the
      # eighth, and it is the first key whose default is ON — the map opens filtered.
      assert StoryMap.view_defaults() == %{
               "tray_open" => true,
               "zoom" => "compact",
               "hide_steps" => false,
               "owner_filter" => [],
               "needs_input_filter" => false,
               "collapsed" => [],
               "focus" => nil,
               "hide_complete" => true
             }
    end

    test "filter_keys/0 is the FILTER subset — not collapse, focus, zoom, tray or hide_steps" do
      assert StoryMap.filter_keys() == ["owner_filter", "needs_input_filter", "hide_complete"]

      # Every filter key is a real view key: `Clear` merges Map.take(view_defaults(), …) and a
      # key outside the set would be refused by merge_view/2 at run time instead of here.
      for key <- StoryMap.filter_keys() do
        assert Map.has_key?(StoryMap.view_defaults(), key)
      end

      # RE259 drew this line and it stands: these narrow or resize the view, they do not filter.
      refute "collapsed" in StoryMap.filter_keys()
      refute "focus" in StoryMap.filter_keys()
      refute "zoom" in StoryMap.filter_keys()
      refute "hide_steps" in StoryMap.filter_keys()
      refute "tray_open" in StoryMap.filter_keys()
    end

    test "filters_active?/1 compares against the DEFAULTS, so hide-complete OFF is active" do
      defaults = StoryMap.view_defaults()

      refute StoryMap.filters_active?(defaults)

      # With a default-ON filter, "off" and "default" are no longer the same place.
      assert StoryMap.filters_active?(%{defaults | "hide_complete" => false})
      assert StoryMap.filters_active?(%{defaults | "owner_filter" => ["u:3"]})
      assert StoryMap.filters_active?(%{defaults | "needs_input_filter" => true})

      # Collapse and focus narrow the view but are not filters — Clear does not clear them.
      refute StoryMap.filters_active?(%{defaults | "collapsed" => [7]})
      refute StoryMap.filters_active?(%{defaults | "focus" => 7})
      refute StoryMap.filters_active?(%{defaults | "hide_steps" => true})
    end

    test "toggle_view/2 flips hide_complete off its default and back", %{board: board} do
      # The key's default is a boolean, so it goes through the same committed-row toggle every
      # other boolean key does — no new writer.
      assert {:ok, %{"hide_complete" => false}} = StoryMap.toggle_view(board, "hide_complete")
      assert {:ok, %{"hide_complete" => true}} = StoryMap.toggle_view(board, "hide_complete")
    end

    test "view/1 merges the defaults under a board that has never been written", %{board: board} do
      assert StoryMap.view(board) == StoryMap.view_defaults()
    end

    test "view/1 drops a stored key that is no longer part of the set", %{board: board} do
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"tray_open" => false, "removed_setting" => 42}]
        )

      view = StoryMap.view(Repo.get!(Board, board.id))

      assert view == %{StoryMap.view_defaults() | "tray_open" => false}
      refute Map.has_key?(view, "removed_setting")
    end

    test "put_view/3 persists, broadcasts and returns the whole view", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      assert {:ok, %{"tray_open" => false}} = StoryMap.put_view(board, "tray_open", false)

      board_id = board.id
      assert_receive {:story_map_view_changed, ^board_id, %{"tray_open" => false}}

      assert Repo.get!(Board, board.id).story_map_view ==
               %{StoryMap.view_defaults() | "tray_open" => false}
    end

    test "put_view/3 reads the CURRENT row, so a concurrent key write is not clobbered",
         %{board: board} do
      # `board` is the caller's possibly-stale struct; another session has since written.
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"tray_open" => false}]
        )

      assert {:ok, %{"tray_open" => true}} = StoryMap.put_view(board, "tray_open", true)
    end

    test "put_view/3 rejects an unknown key and writes nothing", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      assert StoryMap.put_view(board, "shoe_size", 11) == {:error, :unknown_key}

      assert Repo.get!(Board, board.id).story_map_view == %{}
      refute_receive {:story_map_view_changed, _board_id, _view}, 100
    end

    test "put_view/3 stores zoom as a string the component's parser accepts", %{board: board} do
      assert {:ok, %{"zoom" => "full"}} = StoryMap.put_view(board, "zoom", "full")

      stored = StoryMap.view(Repo.get!(Board, board.id))["zoom"]
      assert HamacaWeb.StoryMapComponents.parse_zoom(stored) == {:ok, :full}
      # And the default is parseable too — the LiveView's fallback destructures on it.
      assert {:ok, _level} = HamacaWeb.StoryMapComponents.parse_zoom(StoryMap.view_defaults()["zoom"])
    end

    test "toggle_view/2 flips the COMMITTED row even when the caller's struct is stale",
         %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      # This is the two-fast-clicks case: `board` still says tray_open=true (the assign a
      # LiveView would flip from, since its broadcast is still queued behind the second click)
      # while the row already says false. A `put_view(board, "tray_open", not true)` here would
      # write false a second time and the two clicks would net to ONE toggle.
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"tray_open" => false}]
        )

      assert {:ok, %{"tray_open" => true}} = StoryMap.toggle_view(board, "tray_open")

      board_id = board.id
      assert_receive {:story_map_view_changed, ^board_id, %{"tray_open" => true}}
      assert StoryMap.view(Repo.get!(Board, board.id))["tray_open"] == true
    end

    test "toggle_view/2 flips hide_steps off its default and back", %{board: board} do
      assert {:ok, %{"hide_steps" => true}} = StoryMap.toggle_view(board, "hide_steps")
      assert {:ok, %{"hide_steps" => false}} = StoryMap.toggle_view(board, "hide_steps")
    end

    test "toggle_view/2 rejects an unknown key and writes nothing", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      assert StoryMap.toggle_view(board, "shoe_size") == {:error, :unknown_key}

      assert Repo.get!(Board, board.id).story_map_view == %{}
      refute_receive {:story_map_view_changed, _board_id, _view}, 100
    end

    test "merge_view/2 writes several keys in ONE broadcast", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      assert {:ok, view} =
               StoryMap.merge_view(board, %{"hide_steps" => true, "focus" => 7})

      assert view["hide_steps"] == true
      assert view["focus"] == 7

      board_id = board.id
      assert_receive {:story_map_view_changed, ^board_id, %{"focus" => 7}}
      # ONE broadcast, not one per key: "expand this activity AND turn Hide steps off" is
      # atomic, which is the whole reason this writer exists.
      refute_receive {:story_map_view_changed, ^board_id, _view}, 100
    end

    test "merge_view/2 refuses a batch containing an unknown key and writes NOTHING",
         %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      assert StoryMap.merge_view(board, %{"hide_steps" => true, "shoe_size" => 11}) ==
               {:error, :unknown_key}

      assert Repo.get!(Board, board.id).story_map_view == %{}
      refute_receive {:story_map_view_changed, _board_id, _view}, 100
    end

    test "merge_view/2 re-reads the committed row, so a concurrent key write survives",
         %{board: board} do
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"tray_open" => false}]
        )

      assert {:ok, view} = StoryMap.merge_view(board, %{"needs_input_filter" => true})
      assert view["tray_open"] == false
    end

    test "put_view/3 still writes exactly one key through merge_view/2", %{board: board} do
      assert {:ok, %{"zoom" => "full", "tray_open" => true}} =
               StoryMap.put_view(board, "zoom", "full")
    end

    test "toggle_view/2 refuses a key whose default is not a boolean", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)

      # Without this guard `flip/1`'s "anything not true is off" fallback would replace the
      # "collapsed" LIST with `true` and every viewer's map would break.
      assert StoryMap.toggle_view(board, "collapsed") == {:error, :not_a_toggle}
      assert StoryMap.toggle_view(board, "focus") == {:error, :not_a_toggle}

      assert Repo.get!(Board, board.id).story_map_view == %{}
      refute_receive {:story_map_view_changed, _board_id, _view}, 100
    end

    test "toggle_view/2 flips needs_input_filter off its default and back", %{board: board} do
      assert {:ok, %{"needs_input_filter" => true}} =
               StoryMap.toggle_view(board, "needs_input_filter")

      assert {:ok, %{"needs_input_filter" => false}} =
               StoryMap.toggle_view(board, "needs_input_filter")
    end

    test "toggle_view_member/3 adds a member, then removes it", %{board: board} do
      assert {:ok, %{"owner_filter" => ["u:3"]}} =
               StoryMap.toggle_view_member(board, "owner_filter", "u:3")

      assert {:ok, %{"owner_filter" => ["u:3", "agent"]}} =
               StoryMap.toggle_view_member(board, "owner_filter", "agent")

      assert {:ok, %{"owner_filter" => ["agent"]}} =
               StoryMap.toggle_view_member(board, "owner_filter", "u:3")
    end

    test "toggle_view_member/3 flips the COMMITTED row, not the caller's stale struct",
         %{board: board} do
      # Two fast clicks computed from a render-lagged assign would both flip from the same
      # stale value — the reason toggle_view/2 exists, generalised to a list key.
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"collapsed" => [4]}]
        )

      assert {:ok, %{"collapsed" => []}} = StoryMap.toggle_view_member(board, "collapsed", 4)
    end

    test "toggle_view_member/4 merges `extra` into the SAME write", %{board: board} do
      :ok = StoryMap.subscribe_view(board.id)
      {:ok, _view} = StoryMap.merge_view(board, %{"focus" => 9})

      assert {:ok, %{"collapsed" => [4], "focus" => nil}} =
               StoryMap.toggle_view_member(board, "collapsed", 4, %{"focus" => nil})

      board_id = board.id
      assert_receive {:story_map_view_changed, ^board_id, %{"focus" => 9}}
      assert_receive {:story_map_view_changed, ^board_id, %{"collapsed" => [4], "focus" => nil}}
      refute_receive {:story_map_view_changed, ^board_id, _view}, 100
    end

    test "toggle_view_member/3 refuses a key whose default is not a list", %{board: board} do
      assert StoryMap.toggle_view_member(board, "hide_steps", true) == {:error, :not_a_list}
      assert StoryMap.toggle_view_member(board, "shoe_size", 1) == {:error, :unknown_key}
      assert Repo.get!(Board, board.id).story_map_view == %{}
    end

    test "toggle_view_member/4 refuses an unknown key inside `extra`", %{board: board} do
      assert StoryMap.toggle_view_member(board, "collapsed", 4, %{"shoe_size" => 1}) ==
               {:error, :unknown_key}

      assert Repo.get!(Board, board.id).story_map_view == %{}
    end

    test "view/1 still drops a stored key outside the grown set", %{board: board} do
      {1, _} =
        Repo.update_all(from(b in Board, where: b.id == ^board.id),
          set: [story_map_view: %{"collapsed" => [1, 2], "removed_setting" => 42}]
        )

      view = StoryMap.view(Repo.get!(Board, board.id))

      assert view == %{StoryMap.view_defaults() | "collapsed" => [1, 2]}
      refute Map.has_key?(view, "removed_setting")
    end
  end

  # RE526 — the story map's relative placement and the create-into-a-cell write the ＋ composer
  # and the agent API share.
  describe "create_card_in_cell/4" do
    setup %{board: board} do
      backlog = insert(:stage, board: board, name: "Backlog", position: -1)
      activity = insert(:story_activity, board: board, position: 1)
      step = insert(:story_step, story_activity: activity, position: 1)
      release = insert(:release, board: board, position: 1)
      %{backlog: backlog, activity: activity, step: step, release: release}
    end

    test "creates the card in the intake stage and places it in the cell",
         %{board: board, backlog: backlog, activity: activity, step: step, release: release} do
      :ok = Events.subscribe(board.id)

      assert {:ok, card} =
               StoryMap.create_card_in_cell(
                 board,
                 %{"title" => "Split story"},
                 %{story_step_id: step.id, release_id: release.id},
                 :agent
               )

      assert card.stage_id == backlog.id
      assert card.story_step_id == step.id
      assert card.story_activity_id == activity.id
      assert card.release_id == release.id
      assert card.story_map_position == 1

      card_id = card.id
      assert_receive {:card_upserted, %Card{id: ^card_id}}
    end

    test "an :after anchor places the new card right after it",
         %{board: board, backlog: backlog, activity: activity, step: step, release: release} do
      c1 = mapped_card(backlog, activity, step, release, 1)
      c2 = mapped_card(backlog, activity, step, release, 2)

      assert {:ok, new} =
               StoryMap.create_card_in_cell(
                 board,
                 %{"title" => "New"},
                 %{story_step_id: step.id, release_id: release.id, anchor: {:after, c1}},
                 :agent
               )

      assert cell_ids(step, release) == [c1.id, new.id, c2.id]
    end

    test "a blank title is a changeset error and creates nothing",
         %{board: board, step: step, release: release} do
      before = board_card_count(board)

      assert {:error, %Ecto.Changeset{} = changeset} =
               StoryMap.create_card_in_cell(
                 board,
                 %{"title" => "  "},
                 %{story_step_id: step.id, release_id: release.id},
                 :agent
               )

      assert Map.has_key?(errors_on(changeset), :title)
      assert board_card_count(board) == before
    end

    test "an anchor in a different cell is :invalid_anchor and creates nothing",
         %{board: board, backlog: backlog, activity: activity, step: step, release: release} do
      other_release = insert(:release, board: board, position: 2)
      c9 = mapped_card(backlog, activity, step, other_release, 1)
      before = board_card_count(board)

      assert {:error, :invalid_anchor} =
               StoryMap.create_card_in_cell(
                 board,
                 %{"title" => "New"},
                 %{story_step_id: step.id, release_id: release.id, anchor: {:before, c9}},
                 :agent
               )

      assert board_card_count(board) == before
    end

    test "a placement that no longer resolves still creates the card, unmapped",
         %{board: board, backlog: backlog, release: release} do
      foreign_step = insert(:story_step, story_activity: insert(:story_activity, board: insert(:board)))

      assert {:ok, card} =
               StoryMap.create_card_in_cell(
                 board,
                 %{"title" => "Orphan"},
                 %{story_step_id: foreign_step.id, release_id: release.id},
                 :agent
               )

      assert card.story_activity_id == nil
      assert Repo.get!(Card, card.id).stage_id == backlog.id
    end

    test "a board with no stage is {:error, :no_intake_stage}", %{step: step, release: release} do
      bare = insert(:board)

      assert {:error, :no_intake_stage} =
               StoryMap.create_card_in_cell(
                 bare,
                 %{"title" => "Nowhere"},
                 %{story_step_id: step.id, release_id: release.id},
                 :agent
               )
    end
  end

  describe "create_activity_at/3 and reposition_activity/2" do
    setup %{board: board} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      a3 = insert(:story_activity, board: board, position: 3)
      %{a1: a1, a2: a2, a3: a3}
    end

    test "a :before anchor inserts the new activity in front of it",
         %{board: board, a1: a1, a2: a2, a3: a3} do
      assert {:ok, new} = StoryMap.create_activity_at(board, %{"name" => "Onboard"}, {:before, a2.id})

      assert activity_ids(board) == [a1.id, new.id, a2.id, a3.id]
      assert new.position == 2
      assert new.name == "Onboard"
    end

    test "a nil anchor appends at the end", %{board: board, a1: a1, a2: a2, a3: a3} do
      assert {:ok, last} = StoryMap.create_activity_at(board, %{"name" => "Last"}, nil)

      assert activity_ids(board) == [a1.id, a2.id, a3.id, last.id]
    end

    test "an anchor from another board is :invalid_anchor and inserts nothing", %{board: board} do
      foreign = insert(:story_activity, board: insert(:board))
      before = activity_ids(board)

      assert {:error, :invalid_anchor} = StoryMap.create_activity_at(board, %{"name" => "N"}, {:after, foreign.id})

      assert activity_ids(board) == before
    end

    test "reposition_activity/2 moves it before its anchor and broadcasts",
         %{board: board, a1: a1, a2: a2, a3: a3} do
      board_id = board.id
      :ok = Events.subscribe(board_id)

      assert {:ok, moved} = StoryMap.reposition_activity(a3, {:before, a1.id})

      assert moved.id == a3.id
      assert activity_ids(board) == [a3.id, a1.id, a2.id]
      assert_receive {:story_map_changed, ^board_id}
    end

    test "reposition_activity/2 with a nil anchor is a no-op", %{board: board, a1: a1, a2: a2, a3: a3} do
      assert {:ok, ^a1} = StoryMap.reposition_activity(a1, nil)

      assert activity_ids(board) == [a1.id, a2.id, a3.id]
    end

    test "reposition_activity/2 with a foreign anchor is :invalid_anchor", %{a1: a1} do
      foreign = insert(:story_activity, board: insert(:board))

      assert {:error, :invalid_anchor} = StoryMap.reposition_activity(a1, {:after, foreign.id})
    end
  end

  describe "create_release_at/3 and reposition_release/2" do
    test "creates after an anchor, then repositions another", %{board: board} do
      r1 = insert(:release, board: board, position: 1)
      r2 = insert(:release, board: board, position: 2)
      r3 = insert(:release, board: board, position: 3)

      assert {:ok, someday} = StoryMap.create_release_at(board, %{"name" => "Someday"}, {:after, r3.id})
      assert {:ok, _moved} = StoryMap.reposition_release(r1, {:after, r2.id})

      assert Enum.map(StoryMap.list_releases(board), & &1.id) == [r2.id, r1.id, r3.id, someday.id]
    end

    test "a foreign anchor is :invalid_anchor and inserts nothing", %{board: board} do
      r1 = insert(:release, board: board, position: 1)
      foreign = insert(:release, board: insert(:board))

      assert {:error, :invalid_anchor} = StoryMap.create_release_at(board, %{"name" => "N"}, {:before, foreign.id})
      assert Enum.map(StoryMap.list_releases(board), & &1.id) == [r1.id]
    end
  end

  describe "create_step_at/3" do
    test "an :after anchor puts the new step right after it", %{board: board} do
      activity = insert(:story_activity, board: board)
      s1 = insert(:story_step, story_activity: activity, position: 1)
      s2 = insert(:story_step, story_activity: activity, position: 2)

      assert {:ok, mid} = StoryMap.create_step_at(activity, %{"name" => "Mid"}, {:after, s1.id})

      assert step_ids(board, activity) == [s1.id, mid.id, s2.id]
      assert mid.position == 2
      assert mid.name == "Mid"
    end

    test "an anchor that is a step of a different activity is :invalid_anchor and inserts nothing",
         %{board: board} do
      activity = insert(:story_activity, board: board, position: 1)
      s1 = insert(:story_step, story_activity: activity, position: 1)
      other = insert(:story_activity, board: board, position: 2)
      elsewhere = insert(:story_step, story_activity: other, position: 1)

      assert {:error, :invalid_anchor} = StoryMap.create_step_at(activity, %{"name" => "Mid"}, {:after, elsewhere.id})

      assert step_ids(board, activity) == [s1.id]
      assert step_ids(board, other) == [elsewhere.id]
    end
  end

  describe "reposition_step/3" do
    test "moves a step into another activity before its anchor, dragging its card", %{board: board, stage: stage} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      s1 = insert(:story_step, story_activity: a1, position: 1)
      s2 = insert(:story_step, story_activity: a1, position: 2)
      t1 = insert(:story_step, story_activity: a2, position: 1)
      {:ok, card} = StoryMap.assign_card(insert(:card, stage: stage), %{story_step_id: s2.id})

      assert {:ok, moved} = StoryMap.reposition_step(s2, a2.id, {:before, t1.id})

      assert moved.story_activity_id == a2.id
      assert step_ids(board, a2) == [s2.id, t1.id]
      assert step_ids(board, a1) == [s1.id]
      assert Repo.get!(Card, card.id).story_activity_id == a2.id
    end

    test "a foreign target activity is a changeset error and leaves the step alone", %{board: board} do
      activity = insert(:story_activity, board: board)
      s1 = insert(:story_step, story_activity: activity, position: 1)
      foreign = insert(:story_activity, board: insert(:board))

      assert {:error, %Ecto.Changeset{}} = StoryMap.reposition_step(s1, foreign.id, nil)

      reloaded = Repo.get!(StoryStep, s1.id)
      assert reloaded.story_activity_id == activity.id
      assert reloaded.position == 1
    end

    test "an anchor that is not a step of the target activity is :invalid_anchor", %{board: board} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      s1 = insert(:story_step, story_activity: a1, position: 1)
      s2 = insert(:story_step, story_activity: a1, position: 2)

      assert {:error, :invalid_anchor} = StoryMap.reposition_step(s1, a2.id, {:after, s2.id})
      assert Repo.get!(StoryStep, s1.id).story_activity_id == a1.id
    end
  end

  describe "place_card/2" do
    setup %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      release = insert(:release, board: board, position: 1)
      c1 = mapped_card(stage, activity, step, release, 1)
      c2 = mapped_card(stage, activity, step, release, 2)
      c3 = mapped_card(stage, activity, step, release, 3)
      x = insert(:card, stage: stage)
      %{activity: activity, step: step, release: release, c1: c1, c2: c2, c3: c3, x: x}
    end

    test "places a tray card after an anchor, then moves an in-cell card before another",
         %{step: step, release: release, c1: c1, c2: c2, c3: c3, x: x} do
      assert {:ok, placed} =
               StoryMap.place_card(x, %{story_step_id: step.id, release_id: release.id, anchor: {:after, c1}})

      assert placed.story_step_id == step.id
      assert cell_ids(step, release) == [c1.id, x.id, c2.id, c3.id]

      c3 = Repo.get!(Card, c3.id)

      assert {:ok, _moved} =
               StoryMap.place_card(c3, %{story_step_id: step.id, release_id: release.id, anchor: {:before, c1}})

      assert cell_ids(step, release) == [c3.id, c1.id, x.id, c2.id]
    end

    test "with no anchor the card is appended", %{step: step, release: release, c1: c1, c2: c2, c3: c3, x: x} do
      assert {:ok, _placed} = StoryMap.place_card(x, %{story_step_id: step.id, release_id: release.id})

      assert cell_ids(step, release) == [c1.id, c2.id, c3.id, x.id]
    end

    test "an anchor in another cell is :invalid_anchor and leaves the card alone",
         %{board: board, stage: stage, activity: activity, step: step, release: release, x: x} do
      r2 = insert(:release, board: board, position: 2)
      anchor = mapped_card(stage, activity, step, r2, 1)

      assert {:error, :invalid_anchor} =
               StoryMap.place_card(x, %{story_step_id: step.id, release_id: release.id, anchor: {:before, anchor}})

      unchanged = Repo.get!(Card, x.id)
      assert unchanged.story_activity_id == nil
      assert unchanged.story_step_id == nil
      assert unchanged.release_id == nil
    end

    test "anchoring a card on itself is :invalid_anchor", %{step: step, release: release, c1: c1, c2: c2, c3: c3} do
      assert {:error, :invalid_anchor} =
               StoryMap.place_card(c2, %{story_step_id: step.id, release_id: release.id, anchor: {:after, c2}})

      assert cell_ids(step, release) == [c1.id, c2.id, c3.id]
    end
  end

  describe "count_cards/1 and not_empty_message/2" do
    test "counts only non-archived cards pointing at the structure", %{board: board, stage: stage} do
      release = insert(:release, board: board)
      insert(:card, stage: stage, release_id: release.id)
      insert(:card, stage: stage, release_id: release.id)
      insert(:card, stage: stage, release_id: release.id, archived_at: DateTime.truncate(DateTime.utc_now(), :second))
      insert(:card, stage: stage)

      assert StoryMap.count_cards(release) == 2
    end

    test "counts a step's and an activity's cards", %{board: board, stage: stage} do
      activity = insert(:story_activity, board: board)
      step = insert(:story_step, story_activity: activity)
      insert(:card, stage: stage, story_activity_id: activity.id, story_step_id: step.id)
      insert(:card, stage: stage, story_activity_id: activity.id)

      assert StoryMap.count_cards(step) == 1
      assert StoryMap.count_cards(activity) == 2
    end

    test "not_empty_message/2 is the one refusal sentence" do
      assert StoryMap.not_empty_message("MVP", 2) == ~s("MVP" still holds 2 cards — move them first)
    end
  end

  describe "list_mapped_cards/1 and count_unmapped/1" do
    test "returns the non-archived mapped cards in cell order, and counts the unmapped ones",
         %{board: board, stage: stage} do
      a1 = insert(:story_activity, board: board, position: 1)
      a2 = insert(:story_activity, board: board, position: 2)
      s1 = insert(:story_step, story_activity: a1)
      s2 = insert(:story_step, story_activity: a2)
      release = insert(:release, board: board)

      unpositioned = insert(:card, stage: stage, story_activity_id: a1.id, story_step_id: s1.id, release_id: release.id)
      positioned = mapped_card(stage, a1, s1, release, 1)
      other_cell = mapped_card(stage, a2, s2, release, 1)
      insert(:card, stage: stage)

      insert(:card,
        stage: stage,
        story_activity_id: a1.id,
        story_step_id: s1.id,
        release_id: release.id,
        story_map_position: 2,
        archived_at: DateTime.truncate(DateTime.utc_now(), :second)
      )

      insert(:card, stage: insert(:stage, board: insert(:board)))

      assert Enum.map(StoryMap.list_mapped_cards(board), & &1.id) == [positioned.id, unpositioned.id, other_cell.id]
      assert StoryMap.count_unmapped(board) == 1
    end
  end

  defp mapped_card(stage, activity, step, release, position) do
    insert(:card,
      stage: stage,
      story_activity_id: activity.id,
      story_step_id: step.id,
      release_id: release.id,
      story_map_position: position
    )
  end

  defp cell_ids(step, release) do
    Repo.all(
      from c in Card,
        where: c.story_step_id == ^step.id and c.release_id == ^release.id,
        order_by: [asc: c.story_map_position, asc: c.id],
        select: c.id
    )
  end

  defp board_card_count(board), do: Repo.aggregate(from(c in Card, where: c.board_id == ^board.id), :count)

  defp activity_ids(board), do: Enum.map(StoryMap.list_activities(board), & &1.id)

  defp step_ids(board, activity) do
    for step <- StoryMap.list_steps(board), step.story_activity_id == activity.id, do: step.id
  end
end
