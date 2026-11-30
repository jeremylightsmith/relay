defmodule Hamaca.ModerationBlocksTest do
  @moduledoc "RE523 — the board owner's block / unblock and Hide from public board / Show on public board."

  use Hamaca.DataCase, async: true

  alias Hamaca.Moderation
  alias Schemas.BoardBlock
  alias Schemas.Card
  alias Schemas.User

  setup do
    o = insert(:user, name: "Owner")
    board = insert(:board, owner: o, public_enabled: true, name: "Acme Roadmap", key: "AC")
    stage = insert(:stage, board: board, category: :unstarted)

    s = insert(:user, name: "Stranger")
    m = insert(:user, name: "Member")
    insert(:membership, board: board, user: m, email: m.email)

    idea_s = insert(:card, stage: stage, posted_by_user_id: s.id, title: "Dark mode")
    idea_m = insert(:card, stage: stage, posted_by_user_id: m.id)
    idea_o = insert(:card, stage: stage, posted_by_user_id: o.id)
    plain = insert(:card, stage: stage)

    %{
      o: o,
      board: board,
      stage: stage,
      s: s,
      m: m,
      idea_s: idea_s,
      idea_m: idea_m,
      idea_o: idea_o,
      plain: plain
    }
  end

  describe "block/3" do
    test "1. the owner blocks a stranger who posted through the public board",
         %{board: board, o: o, s: s, idea_s: idea_s} do
      assert {:ok, %BoardBlock{} = block} = Moderation.block(board, o, idea_s)
      assert block.board_id == board.id
      assert block.user_id == s.id
      assert block.blocked_by_id == o.id
      assert block.source_card_id == idea_s.id
      assert Moderation.blocked?(board, s)
    end

    test "2. a repeat block answers the existing row and changes nothing", %{board: board, o: o, idea_s: idea_s} do
      {:ok, first} = Moderation.block(board, o, idea_s)

      assert {:ok, again} = Moderation.block(board, o, idea_s)
      assert again.id == first.id
      assert Repo.aggregate(BoardBlock, :count) == 1
    end

    test "3. someone other than the owner can't block", %{board: board, m: m, idea_s: idea_s} do
      assert {:error, :not_owner} = Moderation.block(board, m, idea_s)
      assert Repo.aggregate(BoardBlock, :count) == 0
    end

    test "4. members, the owner and cards with no poster aren't blockable",
         %{board: board, o: o, idea_m: idea_m, idea_o: idea_o, plain: plain} do
      assert {:error, :not_blockable} = Moderation.block(board, o, idea_m)
      assert {:error, :not_blockable} = Moderation.block(board, o, idea_o)
      assert {:error, :not_blockable} = Moderation.block(board, o, plain)
      assert Repo.aggregate(BoardBlock, :count) == 0
    end

    test "5. a card from another board isn't blockable", %{board: board, o: o, s: s} do
      other_board = insert(:board, public_enabled: true, key: "OT")
      other_stage = insert(:stage, board: other_board, category: :unstarted)
      other_idea = insert(:card, stage: other_stage, posted_by_user_id: s.id)

      assert {:error, :not_blockable} = Moderation.block(board, o, other_idea)
      assert Repo.aggregate(BoardBlock, :count) == 0
    end
  end

  describe "unblock/3" do
    test "6. only the owner unblocks, and a repeat is :ok", %{board: board, o: o, m: m, s: s, idea_s: idea_s} do
      {:ok, _} = Moderation.block(board, o, idea_s)

      assert {:error, :not_owner} = Moderation.unblock(board, m, s.id)
      assert Moderation.blocked?(board, s)

      assert :ok = Moderation.unblock(board, o, s.id)
      refute Moderation.blocked?(board, s)

      assert :ok = Moderation.unblock(board, o, s.id)
    end
  end

  describe "blocked?/2 and blocked_user_ids/1" do
    test "7. a block is per board; nil is never blocked; a board id works too",
         %{board: board, o: o, s: s, idea_s: idea_s} do
      {:ok, _} = Moderation.block(board, o, idea_s)
      other_board = insert(:board, key: "OT")

      refute Moderation.blocked?(other_board, s)
      refute Moderation.blocked?(board, nil)
      assert Moderation.blocked?(board.id, s)
      assert Moderation.blocked_user_ids(board) == MapSet.new([s.id])
    end
  end

  describe "list_blocks/1" do
    test "8. newest first, with user and source card loaded; a deleted source card leaves the block",
         %{board: board, stage: stage, o: o, s: s, idea_s: idea_s} do
      t = insert(:user, name: "Troll")
      idea_t = insert(:card, stage: stage, posted_by_user_id: t.id, title: "FREE CRYPTO")

      {:ok, s_block} = Moderation.block(board, o, idea_s)
      {:ok, t_block} = Moderation.block(board, o, idea_t)

      assert [first, second] = Moderation.list_blocks(board)
      assert first.id == t_block.id
      assert second.id == s_block.id
      assert %User{id: t_id} = first.user
      assert t_id == t.id
      assert first.source_card.title == "FREE CRYPTO"
      assert %User{id: s_id} = second.user
      assert s_id == s.id
      assert second.source_card.title == "Dark mode"

      Repo.delete!(idea_s)

      assert [_t, %BoardBlock{id: s_block_id, source_card_id: nil}] = Moderation.list_blocks(board)
      assert s_block_id == s_block.id
    end
  end

  describe "blockable_poster?/3" do
    test "9. only a non-member, non-owner poster is blockable", %{board: board, o: o, s: s, m: m} do
      members = MapSet.new([m.id])

      assert Moderation.blockable_poster?(board, %{posted_by_user_id: s.id}, members)
      refute Moderation.blockable_poster?(board, %{posted_by_user_id: m.id}, members)
      refute Moderation.blockable_poster?(board, %{posted_by_user_id: o.id}, members)
      refute Moderation.blockable_poster?(board, %{posted_by_user_id: nil}, members)
    end
  end

  describe "blockable_poster_ids/2" do
    test "10. keeps blockable posters not yet blocked",
         %{board: board, o: o, s: s, idea_s: idea_s, idea_m: idea_m, idea_o: idea_o, plain: plain} do
      cards = [idea_s, idea_m, idea_o, plain]

      assert Moderation.blockable_poster_ids(board, cards) == MapSet.new([s.id])

      {:ok, _} = Moderation.block(board, o, idea_s)

      assert Moderation.blockable_poster_ids(board, cards) == MapSet.new([])
    end
  end

  describe "hide_from_public/3" do
    test "11. the owner hides a card; a repeat is :already_hidden; a non-owner can't",
         %{board: board, o: o, m: m, idea_s: idea_s, plain: plain} do
      assert {:ok, %Card{} = card} = Moderation.hide_from_public(board, o, idea_s)
      assert card.hidden_reason == :owner
      assert %DateTime{} = card.hidden_at
      assert Moderation.public_visibility(card) == :owner_hidden
      assert Repo.get!(Card, idea_s.id).hidden_reason == :owner

      assert {:error, :already_hidden} = Moderation.hide_from_public(board, o, card)
      assert {:error, :not_owner} = Moderation.hide_from_public(board, m, plain)
      assert is_nil(Repo.get!(Card, plain.id).hidden_at)
    end
  end

  describe "show_on_public/3 and public_visibility/1" do
    test "12. the owner shows an owner-hidden card again, but not a moderation hide",
         %{board: board, o: o, stage: stage, idea_s: idea_s} do
      {:ok, hidden} = Moderation.hide_from_public(board, o, idea_s)

      assert {:ok, %Card{} = card} = Moderation.show_on_public(board, o, hidden)
      assert card.hidden_at == nil
      assert card.hidden_reason == nil
      assert Moderation.public_visibility(card) == :visible

      admin_hidden =
        :card
        |> insert(stage: stage)
        |> Ecto.Changeset.change(hidden_at: ~U[2026-01-01 00:00:00Z], hidden_reason: :admin)
        |> Repo.update!()

      assert {:error, :not_owner_hidden} = Moderation.show_on_public(board, o, admin_hidden)
      assert Repo.get!(Card, admin_hidden.id).hidden_reason == :admin

      auto_hidden = %{admin_hidden | hidden_reason: :auto_reports}
      assert Moderation.public_visibility(admin_hidden) == :moderation_hidden
      assert Moderation.public_visibility(auto_hidden) == :moderation_hidden
    end

    test "12. a non-owner can't show a card", %{board: board, o: o, m: m, idea_s: idea_s} do
      {:ok, hidden} = Moderation.hide_from_public(board, o, idea_s)

      assert {:error, :not_owner} = Moderation.show_on_public(board, m, hidden)
      assert Repo.get!(Card, idea_s.id).hidden_reason == :owner
    end
  end

  describe "exclude_blocked_posters/2" do
    test "drops a blocked poster's cards on that board and keeps cards with no poster",
         %{board: board, o: o, idea_s: idea_s, idea_m: idea_m, idea_o: idea_o, plain: plain} do
      {:ok, _} = Moderation.block(board, o, idea_s)

      ids =
        from(c in Card, where: c.board_id == ^board.id)
        |> Moderation.exclude_blocked_posters(board.id)
        |> select([c], c.id)
        |> Repo.all()
        |> Enum.sort()

      assert ids == Enum.sort([idea_m.id, idea_o.id, plain.id])
    end
  end
end
