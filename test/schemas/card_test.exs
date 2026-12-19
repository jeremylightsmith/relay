defmodule Schemas.CardTest do
  use Hamaca.DataCase, async: true

  alias Hamaca.Cards
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.Stage

  describe "changeset/2" do
    test "requires a title" do
      changeset = Card.changeset(%Card{}, %{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).title
    end

    test "casts title and tag" do
      changeset = Card.changeset(%Card{}, %{title: "Ship it", tag: "infra"})

      assert changeset.valid?
      assert get_field(changeset, :title) == "Ship it"
      assert get_field(changeset, :tag) == "infra"
    end

    test "casts spec and treats it as optional (nullable)" do
      changeset = Card.changeset(%Card{}, %{title: "T", spec: "## Design\n\nDetails"})

      assert changeset.valid?
      assert get_field(changeset, :spec) == "## Design\n\nDetails"

      without = Card.changeset(%Card{}, %{title: "T"})
      assert without.valid?
      assert get_field(without, :spec) == nil
    end

    test "does not cast programmatically-set fields" do
      changeset = Card.changeset(%Card{}, %{board_id: 99, stage_id: 99, position: 5, ref_number: 7})

      assert get_field(changeset, :board_id) == nil
      assert get_field(changeset, :stage_id) == nil
      assert get_field(changeset, :position) == nil
      assert get_field(changeset, :ref_number) == nil
    end
  end

  describe "persistence" do
    test "insert(:card) persists a card whose stage belongs to the card's board" do
      card = insert(:card)

      assert card.id
      stage = Repo.get!(Stage, card.stage_id)
      assert stage.board_id == card.board_id
    end

    test "boards start with card_seq 0" do
      board = insert(:board)

      assert Repo.get!(Board, board.id).card_seq == 0
    end
  end

  describe "Schemas.Card.ref/2 and format_ref/2" do
    test "ref/2 formats the human-facing ref from the board key and ref_number" do
      assert Card.ref(%Board{key: "RLY"}, %Card{ref_number: 12}) == "RLY12"
    end

    test "format_ref/2 is dashless and unpadded" do
      assert Card.format_ref("RL", 230) == "RL230"
    end

    test "Cards.ref/2 and Cards.format_ref/2 delegate to the Schemas.Card definition" do
      expected = Card.ref(%Board{key: "RLY"}, %Card{ref_number: 12})

      assert expected == "RLY12"
      assert Cards.ref(%Board{key: "RLY"}, %Card{ref_number: 12}) == expected
      assert Cards.format_ref("RLY", 12) == expected
    end
  end

  describe "status and progress" do
    test "a new card defaults to :ready" do
      card = insert(:card)

      reloaded = Repo.get!(Card, card.id)
      assert reloaded.status == :ready
    end

    test "changeset/2 does not cast status" do
      changeset = Card.changeset(%Card{}, %{title: "T", status: "in_review"})

      assert get_field(changeset, :status) == :ready
    end

    test "status enum includes :queued (RLY-133), defaulting to :ready" do
      assert %Card{}.status == :ready

      ok = Card.status_changeset(%Card{}, %{status: :in_review})
      assert ok.valid?

      queued = Card.status_changeset(%Card{}, %{status: :queued})
      assert queued.valid?

      bad = Card.status_changeset(%Card{}, %{status: :bogus})
      refute bad.valid?
      assert %{status: ["is invalid"]} = errors_on(bad)
    end

    test "entering :ready clears blocked_since" do
      blocked = %Card{status: :needs_input, blocked_since: ~U[2026-07-01 00:00:00Z]}
      changeset = Card.status_changeset(blocked, %{status: :ready})
      assert Ecto.Changeset.get_change(changeset, :blocked_since) == nil
    end
  end

  describe "status_changeset/2" do
    test "casts status only" do
      changeset = Card.status_changeset(%Card{}, %{status: "working"})

      assert changeset.valid?
      assert get_field(changeset, :status) == :working
    end

    test "rejects an unknown status" do
      changeset = Card.status_changeset(%Card{}, %{status: "sleeping"})

      refute changeset.valid?
      assert "is invalid" in errors_on(changeset).status
    end

    test "ignores a progress key (progress is no longer stored)" do
      changeset = Card.status_changeset(%Card{}, %{status: "working", progress: 40})

      assert changeset.valid?
      refute Map.has_key?(changeset.changes, :progress)
    end
  end

  describe "archived?/1" do
    test "false when archived_at is nil" do
      refute Card.archived?(%Card{archived_at: nil})
    end

    test "true when archived_at is set" do
      assert Card.archived?(%Card{archived_at: DateTime.utc_now()})
    end

    test "archived_at is never cast from user input" do
      changeset =
        Card.changeset(%Card{}, %{title: "T", archived_at: DateTime.utc_now()})

      assert get_field(changeset, :archived_at) == nil
    end
  end

  describe "nav_kind/1" do
    test "maps the card-tap kinds; any other status has none" do
      assert Card.nav_kind(%Card{status: :in_review}) == "in_review"
      assert Card.nav_kind(%Card{status: :needs_input}) == "needs_input"
      assert Card.nav_kind(%Card{status: :failed}) == "failed"
      assert Card.nav_kind(%Card{status: :working}) == nil
    end
  end

  describe "awaiting_human_statuses/0 and needs_you_statuses/0" do
    test "awaiting_human_statuses/0 is exactly needs_input and in_review, all real statuses" do
      assert Card.awaiting_human_statuses() == [:needs_input, :in_review]
      assert Card.awaiting_human_statuses() -- Card.statuses() == []
    end

    test "needs_you_statuses/0 is awaiting-human plus failed, all real statuses" do
      assert Card.needs_you_statuses() == [:needs_input, :in_review, :failed]
      assert Card.needs_you_statuses() -- Card.statuses() == []
      assert Card.needs_you_statuses() -- Card.awaiting_human_statuses() == [:failed]
    end

    test "an awaiting-human status is one awaiting an answer or a review; no other status is" do
      for status <- Card.awaiting_human_statuses() do
        card = %Card{status: status, archived_at: nil}
        assert Card.awaiting_answer?(card) or Card.awaiting_review?(card)
      end

      for status <- Card.statuses() -- Card.awaiting_human_statuses() do
        card = %Card{status: status, archived_at: nil}
        refute Card.awaiting_answer?(card)
        refute Card.awaiting_review?(card)
      end
    end
  end

  describe "awaiting_answer?/1 and /2" do
    test "true only for a needs_input card that is not archived" do
      assert Card.awaiting_answer?(%Card{status: :needs_input, archived_at: nil})
      refute Card.awaiting_answer?(%Card{status: :needs_input, archived_at: DateTime.utc_now()})
    end

    test "no other status awaits an answer" do
      for status <- Card.statuses() -- [:needs_input] do
        refute Card.awaiting_answer?(%Card{status: status, archived_at: nil})
      end
    end

    test "the /2 form takes the status and the archived flag the drawer component is given" do
      assert Card.awaiting_answer?(:needs_input, false)
      refute Card.awaiting_answer?(:needs_input, true)
      refute Card.awaiting_answer?(:in_review, false)
    end
  end

  describe "awaiting_review?/1" do
    test "true for an in_review card" do
      assert Card.awaiting_review?(%Card{status: :in_review})
    end

    test "false for a ready card" do
      refute Card.awaiting_review?(%Card{status: :ready})
    end
  end

  describe "mockup_entries/1" do
    test "keeps only /attachments/<id> entries, in order, with a binary caption or nil" do
      mockups = [
        %{"url" => "/attachments/a1", "caption" => "Empty"},
        %{"url" => "/attachments/b2"},
        %{"url" => "https://x/y"},
        %{"caption" => "no url"},
        %{"url" => "/attachments/c3", "caption" => 7}
      ]

      assert Card.mockup_entries(mockups) == [
               %{id: "a1", caption: "Empty"},
               %{id: "b2", caption: nil},
               %{id: "c3", caption: nil}
             ]
    end

    test "a non-list value has no mockups" do
      assert Card.mockup_entries(nil) == []
      assert Card.mockup_entries("junk") == []
    end
  end

  describe "done_at_after_stage_change/4 (RE504)" do
    @now ~U[2026-11-04 10:00:00Z]

    test "entering the terminal stage stamps now" do
      assert Card.done_at_after_stage_change(nil, false, true, @now) == ~U[2026-11-04 10:00:00Z]
    end

    test "entering the terminal stage truncates now to the second" do
      assert Card.done_at_after_stage_change(nil, false, true, ~U[2026-11-04 10:00:00.123456Z]) ==
               ~U[2026-11-04 10:00:00Z]
    end

    test "leaving the terminal stage clears it" do
      assert Card.done_at_after_stage_change(~U[2026-10-01 00:00:00Z], true, false, @now) == nil
    end

    test "staying non-terminal keeps it nil" do
      assert Card.done_at_after_stage_change(nil, false, false, @now) == nil
    end

    test "staying in the terminal stage keeps the original stamp" do
      assert Card.done_at_after_stage_change(~U[2026-10-01 00:00:00Z], true, true, @now) ==
               ~U[2026-10-01 00:00:00Z]
    end

    test "staying in the terminal stage with no stamp stamps now" do
      assert Card.done_at_after_stage_change(nil, true, true, @now) == @now
    end
  end

  describe "done_time/1 (RE504)" do
    test "falls back to updated_at when done_at is nil" do
      card = %Card{done_at: nil, updated_at: ~U[2026-09-01 00:00:00Z]}
      assert Card.done_time(card) == ~U[2026-09-01 00:00:00Z]
    end

    test "is done_at when set" do
      card = %Card{done_at: ~U[2026-10-01 00:00:00Z], updated_at: ~U[2026-09-01 00:00:00Z]}
      assert Card.done_time(card) == ~U[2026-10-01 00:00:00Z]
    end
  end

  describe "valid_branch_name?/1 (RE458)" do
    test "accepts ordinary branch names" do
      for name <- ["main", "exp/flows", "feature/x-1.2"] do
        assert Card.valid_branch_name?(name), "expected #{inspect(name)} to be valid"
      end
    end

    test "refuses names git's ref-name rules reject" do
      for name <- [
            "a b",
            "a..b",
            "a~b",
            "a^b",
            "a:b",
            "a?b",
            "a*b",
            "a[b",
            "a\\b",
            "a@{b",
            "-a",
            "/a",
            "a/",
            "a.",
            "a.lock",
            "a//b",
            "a\tb"
          ] do
        refute Card.valid_branch_name?(name), "expected #{inspect(name)} to be invalid"
      end
    end
  end

  describe "target_changeset/2 (RE458)" do
    test "trims the name and clears the inherited-from pointer" do
      changeset = Card.target_changeset(%Card{target_inherited_from_id: 42}, %{"target_branch" => "  exp/flows  "})

      assert changeset.valid?
      assert get_change(changeset, :target_branch) == "exp/flows"
      assert fetch_change(changeset, :target_inherited_from_id) == {:ok, nil}
    end

    test "a whitespace-only name clears the override to nil" do
      changeset = Card.target_changeset(%Card{target_branch: "exp/flows"}, %{"target_branch" => "   "})

      assert changeset.valid?
      assert fetch_change(changeset, :target_branch) == {:ok, nil}
    end

    test "a name longer than the max length is an error" do
      changeset = Card.target_changeset(%Card{}, %{"target_branch" => String.duplicate("a", 201)})

      refute changeset.valid?
      assert errors_on(changeset).target_branch != []
      assert Card.target_branch_max_length() == 200
    end
  end
end
