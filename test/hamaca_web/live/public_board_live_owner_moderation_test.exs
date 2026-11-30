defmodule HamacaWeb.PublicBoardLiveOwnerModerationTest do
  @moduledoc "RE523 — the owner's Hide / Block / Also block on the public board, and the blocked visitor's notice."

  use HamacaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Moderation
  alias Hamaca.Repo
  alias Hamaca.Votes
  alias Schemas.BoardBlock
  alias Schemas.Card

  setup do
    o = insert(:user, name: "Olive Owner")
    board = insert(:board, owner: o, name: "Acme Roadmap")
    unstarted = insert(:stage, board: board, category: :unstarted)

    {:ok, board} =
      board
      |> Ecto.Changeset.change(public_enabled: true, public_intake_stage_id: unstarted.id)
      |> Repo.update()

    m = insert(:user)
    insert(:membership, board: board, user: o, email: o.email)
    insert(:membership, board: board, user: m, email: m.email)

    s = insert(:user, name: "Dana V.")
    t = insert(:user, name: nil, email: "qx_9921@example.com")

    idea_s = insert(:card, stage: unstarted, title: "Dark mode", posted_by_user_id: s.id)
    idea_t = insert(:card, stage: unstarted, title: "FREE CRYPTO", posted_by_user_id: t.id)
    idea_o = insert(:card, stage: unstarted, title: "Owner idea", posted_by_user_id: o.id)
    idea_m = insert(:card, stage: unstarted, title: "Member idea", posted_by_user_id: m.id)
    plain = insert(:card, stage: unstarted, title: "Roadmap item")

    %{
      board: board,
      o: o,
      m: m,
      s: s,
      t: t,
      idea_s: idea_s,
      idea_t: idea_t,
      idea_o: idea_o,
      idea_m: idea_m,
      plain: plain
    }
  end

  defp visit(conn, board, user) do
    conn = if user, do: log_in_user(conn, user), else: conn
    {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/public")
    view
  end

  defp report_as_spam(view, card) do
    view |> element("#public-card-report-#{card.id}") |> render_click()
    view |> form("#report-form", report: %{reason: "spam"}) |> render_change()
    view |> form("#report-form", report: %{reason: "spam"}) |> render_submit()
  end

  defp menu_item_ids(view, card) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#public-card-menu-#{card.id} [role=menuitem]")
    |> LazyHTML.attribute("id")
  end

  describe "the owner's ⋯ menu" do
    test "a stranger's idea has Hide, Report and Block <name>, in that order", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)
      id = ctx.idea_s.id

      assert menu_item_ids(view, ctx.idea_s) == [
               "public-card-hide-#{id}",
               "public-card-report-#{id}",
               "public-card-block-#{id}"
             ]

      assert has_element?(view, "#public-card-menu-#{id} #public-card-hide-#{id}", "Hide from public board")
      assert has_element?(view, "#public-card-menu-#{id} #public-card-report-#{id}", "Report this idea")
      assert has_element?(view, "#public-card-menu-#{id} #public-card-block-#{id}", "Block Dana V.")

      assert has_element?(
               view,
               "li.mt-1.border-t.border-base-300.pt-1 > button#public-card-block-#{id}.gap-2.text-warning"
             )
    end

    test "Block names a nameless poster by email and only strangers get it", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)

      assert has_element?(view, "#public-card-block-#{ctx.idea_t.id}", "Block qx_9921@example.com")

      for card <- [ctx.idea_o, ctx.idea_m, ctx.plain] do
        refute has_element?(view, "#public-card-block-#{card.id}")
      end

      assert has_element?(view, "#public-card-hide-#{ctx.idea_o.id}")
      refute has_element?(view, "#public-card-report-#{ctx.idea_o.id}")
      assert has_element?(view, "#public-card-hide-#{ctx.plain.id}")
      assert has_element?(view, "#public-card-report-#{ctx.plain.id}")
    end

    test "a member gets Report only, and a signed-out visitor no Hide or Block", ctx do
      view = visit(ctx.conn, ctx.board, ctx.m)

      assert has_element?(view, "#public-card-report-#{ctx.idea_s.id}")
      refute has_element?(view, "#public-card-hide-#{ctx.idea_s.id}")
      refute has_element?(view, "#public-card-block-#{ctx.idea_s.id}")

      signed_out = visit(build_conn(), ctx.board, nil)
      refute has_element?(signed_out, "[id^=public-card-hide-]")
      refute has_element?(signed_out, "[id^=public-card-block-]")
    end

    test "the owner sees posted by <name> after the age; a member sees no poster", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)

      assert has_element?(view, "#public-card-poster-#{ctx.idea_s.id}", "posted by Dana V.")

      assert has_element?(
               view,
               "#public-card-body-#{ctx.idea_s.id} span.text-base-content\\/40 #public-card-poster-#{ctx.idea_s.id}"
             )

      refute has_element?(view, "#public-card-poster-#{ctx.plain.id}")

      member_view = visit(build_conn(), ctx.board, ctx.m)
      refute has_element?(member_view, "[id^=public-card-poster-]")
    end
  end

  describe "Hide from public board" do
    test "the owner's Hide removes the idea for everyone", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)

      view |> element("#public-card-hide-#{ctx.idea_s.id}") |> render_click()

      refute has_element?(view, "#public-card-#{ctx.idea_s.id}")
      assert Repo.reload!(ctx.idea_s).hidden_reason == :owner

      signed_out = visit(build_conn(), ctx.board, nil)
      refute has_element?(signed_out, "#public-card-#{ctx.idea_s.id}")
    end

    test "a forged hide from a member changes nothing", ctx do
      view = visit(ctx.conn, ctx.board, ctx.m)

      render_hook(view, "hide_from_public", %{"id" => to_string(ctx.idea_s.id)})

      assert is_nil(Repo.reload!(ctx.idea_s).hidden_at)
      assert has_element?(view, "#public-card-#{ctx.idea_s.id}")
    end
  end

  describe "Block <name>" do
    test "Block asks first, and Cancel blocks nobody", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)

      view |> element("#public-card-block-#{ctx.idea_s.id}") |> render_click()

      assert has_element?(view, "#block-confirm-modal h3", "Block Dana V. from Acme Roadmap?")
      refute Moderation.blocked?(ctx.board, ctx.s)

      view |> element("#block-confirm-cancel") |> render_click()

      refute has_element?(view, "#block-confirm-modal")
      refute Moderation.blocked?(ctx.board, ctx.s)
    end

    test "confirming blocks the poster and drops their idea", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)

      view |> element("#public-card-block-#{ctx.idea_s.id}") |> render_click()
      view |> element("#block-confirm-submit") |> render_click()

      refute has_element?(view, "#block-confirm-modal")
      assert Moderation.blocked?(ctx.board, ctx.s)
      refute has_element?(view, "#public-card-#{ctx.idea_s.id}")
    end

    test "a forged confirm_block from a member opens nothing", ctx do
      view = visit(ctx.conn, ctx.board, ctx.m)
      render_hook(view, "confirm_block", %{"id" => to_string(ctx.idea_s.id)})
      refute has_element?(view, "#block-confirm-modal")
    end

    test "the owner can't open a block for a member's idea", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)
      render_hook(view, "confirm_block", %{"id" => to_string(ctx.idea_m.id)})
      refute has_element?(view, "#block-confirm-modal")
    end
  end

  describe "Also block, after the owner reports" do
    test "the owner's sent step offers an unchecked Also block and drops the hidden-for-you line", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)
      report_as_spam(view, ctx.idea_t)

      assert has_element?(view, "#report-sent", "The Hamaca team reviews every report within 24 hours.")
      refute has_element?(view, "#report-sent", "hidden for you")
      assert has_element?(view, "input#report-also-block[type=checkbox]")
      refute has_element?(view, "input#report-also-block[checked]")
      assert has_element?(view, "label:has(#report-also-block)", "Also block qx_9921@example.com")

      assert has_element?(
               view,
               "label:has(#report-also-block)",
               "They won't be able to post or vote here, and their ideas are hidden."
             )
    end

    test "ticking Also block blocks the poster from that idea", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)
      report_as_spam(view, ctx.idea_t)

      view |> form("#report-sent-form", %{"also_block" => "true"}) |> render_submit()

      refute has_element?(view, "#report-modal")
      assert Moderation.blocked?(ctx.board, ctx.t)
      assert Repo.get_by!(BoardBlock, board_id: ctx.board.id, user_id: ctx.t.id).source_card_id == ctx.idea_t.id
    end

    test "Done without Also block blocks nobody", ctx do
      view = visit(ctx.conn, ctx.board, ctx.o)
      report_as_spam(view, ctx.idea_t)

      view |> form("#report-sent-form") |> render_submit()

      refute has_element?(view, "#report-modal")
      refute Moderation.blocked?(ctx.board, ctx.t)
    end

    test "a member's sent step is RE510's, with no Also block", ctx do
      view = visit(ctx.conn, ctx.board, ctx.m)
      report_as_spam(view, ctx.idea_s)

      refute has_element?(view, "#report-also-block")
      assert has_element?(view, "#report-sent", "The idea is hidden for you in the meantime.")
      assert has_element?(view, "#report-done[phx-click=close_report]")
    end
  end

  describe "the blocked visitor" do
    test "sees the notice, no Post an idea, static counts and none of their ideas", ctx do
      insert(:board_block, board: ctx.board, user: ctx.s, blocked_by: ctx.o)
      view = visit(ctx.conn, ctx.board, ctx.s)

      assert has_element?(
               view,
               "#public-blocked-notice[role=status].alert.alert-soft",
               "You can't post or vote on this board."
             )

      refute has_element?(view, "#open-composer")

      for card <- [ctx.idea_t, ctx.idea_o, ctx.idea_m, ctx.plain] do
        assert has_element?(view, "span#public-vote-#{card.id}")
        refute has_element?(view, "button#public-vote-#{card.id}")
      end

      refute has_element?(view, "[id^=public-vote-][phx-click]")
      refute has_element?(view, "#public-card-#{ctx.idea_s.id}")
    end

    test "the detail modal's vote pill is a static count too", ctx do
      insert(:board_block, board: ctx.board, user: ctx.s, blocked_by: ctx.o)
      view = visit(ctx.conn, ctx.board, ctx.s)

      view |> element("#public-card-open-#{ctx.plain.id}") |> render_click()

      assert has_element?(view, "span#public-vote-modal-#{ctx.plain.id}")
      refute has_element?(view, "#public-vote-modal-#{ctx.plain.id}[phx-click]")
    end

    test "a vote after being blocked mid-session is refused and shows the notice", ctx do
      view = visit(ctx.conn, ctx.board, ctx.s)
      before = Votes.count(ctx.plain.id)

      {:ok, _block} = Moderation.block(ctx.board, ctx.o, ctx.idea_s)
      view |> element("#public-vote-#{ctx.plain.id}") |> render_click()

      assert Votes.count(ctx.plain.id) == before
      assert has_element?(view, "#public-blocked-notice")
    end

    test "a post after being blocked mid-session is refused and shows the notice", ctx do
      view = visit(ctx.conn, ctx.board, ctx.s)
      view |> element("#open-composer") |> render_click()

      {:ok, _block} = Moderation.block(ctx.board, ctx.o, ctx.idea_s)
      view |> form("#public-idea-composer", idea: %{title: "Again"}) |> render_submit()

      refute Repo.get_by(Card, title: "Again")
      assert has_element?(view, "#public-blocked-notice")
    end

    test "after an unblock everything is back", ctx do
      {:ok, _block} = Moderation.block(ctx.board, ctx.o, ctx.idea_s)
      :ok = Moderation.unblock(ctx.board, ctx.o, ctx.s.id)

      view = visit(ctx.conn, ctx.board, ctx.s)

      assert has_element?(view, "#open-composer")
      assert has_element?(view, "button#public-vote-#{ctx.plain.id}")
      assert has_element?(view, "#public-card-#{ctx.idea_s.id}")
      refute has_element?(view, "#public-blocked-notice")
    end
  end
end
