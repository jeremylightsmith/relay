defmodule HamacaWeb.BoardLiveOwnerModerationTest do
  @moduledoc """
  RE523 — on the private board the card drawer names who posted a card from the public board,
  the board owner gets a ⋯ beside it (Hide / Show on public board, Report this idea, Block), and a
  blocked poster reads as ⊘ "Blocked user" on the board card, the drawer line and the rail.
  """
  use HamacaWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Hamaca.Activity
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Moderation
  alias Hamaca.Repo
  alias Schemas.ContentReport

  setup :register_and_log_in_user

  # `o` (the signed-in user) owns "Acme Roadmap"; `m` is a member; `s` a stranger who posted
  # `card_s` from the public board. `card_plain` has no poster and `card_m` was posted by `m`.
  setup %{user: o} do
    board = Boards.get_or_create_default_board(o)
    intake = Enum.find(board.stages, &(&1.category == :unstarted))

    {:ok, board} =
      board
      |> Ecto.Changeset.change(public_enabled: true, name: "Acme Roadmap", public_intake_stage_id: intake.id)
      |> Repo.update()

    m = insert(:user, name: "Morgan Keys")
    insert(:membership, board: board, user: m, email: m.email)
    s = insert(:user, name: "Dana V.", avatar_url: nil)

    {:ok, card_s} =
      Cards.post_public_idea(board, s, %{
        "title" => "Dark mode for the widget",
        "public_description" => "Our site is dark"
      })

    {:ok, card_plain} = Cards.create_card(intake, %{title: "Roadmap item"})
    {:ok, card_m} = Cards.post_public_idea(board, m, %{"title" => "Member idea"})

    %{board: board, o: o, m: m, s: s, card_s: card_s, card_plain: card_plain, card_m: card_m}
  end

  defp open_card(conn, board, card) do
    {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}?card=#{Cards.ref(board, card)}")
    render_async(view)
    view
  end

  defp text(view, selector),
    do: view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() |> squish()

  defp squish(text), do: text |> String.split() |> Enum.join(" ")

  defp menu_item_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#card-drawer-poster-menu [role=menuitem]")
    |> LazyHTML.attribute("id")
  end

  defp block_from_drawer(view) do
    view |> element("#card-drawer-block-poster") |> render_click()
    view |> element("#block-confirm-submit") |> render_click()
  end

  defp report_card_as_spam(view) do
    view |> element("#card-drawer-report-idea") |> render_click()
    view |> form("#report-form", report: %{reason: "spam"}) |> render_change()
    view |> form("#report-form", report: %{reason: "spam"}) |> render_submit()
  end

  # Phoenix's default stream DOM id for a card in its stage's stream.
  defp board_card_dom_id(card), do: "#stage_cards_#{card.stage_id}-#{card.id}"

  describe "the posted-by line and the owner's ⋯" do
    test "1. a stranger's card names the poster with an avatar, and the owner's ⋯ has Hide, Report, Block", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      assert text(view, "#card-drawer-posted-by") =~ "Posted from the public board by Dana V."
      assert has_element?(view, ~s(#card-drawer-posted-by [data-avatar][style*="width:20px"]))

      assert menu_item_ids(view) == [
               "card-drawer-hide-public",
               "card-drawer-report-idea",
               "card-drawer-block-poster"
             ]

      assert text(view, "#card-drawer-hide-public") =~ "Hide from public board"
      assert text(view, "#card-drawer-report-idea") =~ "Report this idea"
      assert text(view, "#card-drawer-block-poster") =~ "Block Dana V."

      assert has_element?(
               view,
               "#card-drawer-poster-menu li.mt-1.border-t.border-base-300.pt-1 > button#card-drawer-block-poster.gap-2.text-warning"
             )
    end

    test "2. a card with no poster has no line; a member's card has Hide but no Block", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_plain)

      refute has_element?(view, "#card-drawer-posted-by")
      refute has_element?(view, "#card-drawer-poster-menu")

      view = open_card(ctx.conn, ctx.board, ctx.card_m)

      assert text(view, "#card-drawer-posted-by") =~ "Posted from the public board by Morgan Keys"
      assert has_element?(view, "#card-drawer-hide-public")
      refute has_element?(view, "#card-drawer-block-poster")
    end

    test "3. a member sees the line but no ⋯", ctx do
      conn = log_in_user(build_conn(), ctx.m)
      view = open_card(conn, ctx.board, ctx.card_s)

      assert text(view, "#card-drawer-posted-by") =~ "Posted from the public board by Dana V."
      refute has_element?(view, "#card-drawer-poster-menu")
    end
  end

  describe "Hide / Show on public board" do
    test "4. Hide hides the card for the owner's reason and offers Show, which undoes it", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      view |> element("#card-drawer-hide-public") |> render_click()

      assert Repo.reload!(ctx.card_s).hidden_reason == :owner
      assert text(view, "#card-drawer-show-public") =~ "Show on public board"
      refute has_element?(view, "#card-drawer-hide-public")

      view |> element("#card-drawer-show-public") |> render_click()

      assert is_nil(Repo.reload!(ctx.card_s).hidden_at)
      assert has_element?(view, "#card-drawer-hide-public")
      refute has_element?(view, "#card-drawer-show-public")
    end

    test "5. a card hidden by moderation shows a disabled item, and a forged Show changes nothing", ctx do
      ctx.card_s
      |> Ecto.Changeset.change(hidden_at: DateTime.truncate(DateTime.utc_now(), :second), hidden_reason: :admin)
      |> Repo.update!()

      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      assert text(view, "#card-drawer-moderation-hidden") =~ "Hidden by Hamaca moderation"

      assert has_element?(view, ~s(#card-drawer-moderation-hidden[aria-disabled="true"][disabled]))

      refute has_element?(view, "#card-drawer-show-public")
      refute has_element?(view, "#card-drawer-hide-public")

      render_hook(view, "show_on_public", %{})

      card = Repo.reload!(ctx.card_s)
      assert card.hidden_reason == :admin
      assert card.hidden_at
    end
  end

  describe "Block from the drawer" do
    test "6. Block asks first, then blocks and the line reads Blocked user", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      view |> element("#card-drawer-block-poster") |> render_click()

      assert text(view, "#block-confirm-modal h3") == "Block Dana V. from Acme Roadmap?"

      view |> element("#block-confirm-submit") |> render_click()

      assert Moderation.blocked?(ctx.board, ctx.s)
      refute has_element?(view, "#block-confirm-modal")
      assert text(view, "#card-drawer-posted-by") =~ "Posted from the public board by Blocked user"

      assert has_element?(
               view,
               "#card-drawer-posted-by span.grid.size-5.place-items-center.rounded-full.bg-base-300",
               "⊘"
             )

      refute text(view, "#card-drawer-posted-by") =~ "Dana"
      refute has_element?(view, "#card-drawer-block-poster")
    end

    test "7. after Block the board card, the rail and the title reflect it", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_s)
      block_from_drawer(view)

      assert has_element?(
               view,
               ~s(#{board_card_dom_id(ctx.card_s)} .card-requester[data-requester="blocked"][title="Blocked user · via public board"])
             )

      assert text(view, "#card-drawer-requested-by") =~ "Blocked user"
      refute text(view, "#card-drawer-requested-by") =~ ctx.s.email
      assert text(view, "#card-drawer-title") =~ "Dark mode for the widget"
    end

    test "8. a poster blocked before mount reads as Blocked user on their board card only", ctx do
      {:ok, _block} = Moderation.block(ctx.board, ctx.o, ctx.card_s)

      {:ok, view, _html} = live(ctx.conn, ~p"/board/#{ctx.board.slug}")

      assert has_element?(view, ~s(#{board_card_dom_id(ctx.card_s)} .card-requester[data-requester="blocked"]))

      # card_plain has no creator, so card_requester/2 reads it as :ai.
      assert has_element?(view, ~s(#{board_card_dom_id(ctx.card_plain)} .card-requester[data-requester="ai"]))
    end

    test "9. a member's forged owner events change nothing", ctx do
      conn = log_in_user(build_conn(), ctx.m)
      view = open_card(conn, ctx.board, ctx.card_s)

      render_hook(view, "confirm_block", %{"id" => to_string(ctx.card_s.id)})
      render_hook(view, "hide_from_public", %{"id" => to_string(ctx.card_s.id)})

      refute has_element?(view, "#block-confirm-modal")
      refute Moderation.blocked?(ctx.board, ctx.s)
      assert is_nil(Repo.reload!(ctx.card_s).hidden_at)
    end
  end

  describe "Report this idea from the drawer" do
    test "10. the sent step offers Also block, which blocks and keeps the report", ctx do
      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      report_card_as_spam(view)

      assert has_element?(view, "#report-sent #report-also-block")
      assert text(view, "#report-sent") =~ "Also block Dana V."

      view |> form("#report-sent-form", %{also_block: "true"}) |> render_submit()

      assert Moderation.blocked?(ctx.board, ctx.s)

      assert Repo.exists?(from(r in ContentReport, where: r.card_id == ^ctx.card_s.id and r.reporter_id == ^ctx.o.id))
    end

    test "11. reporting the card never collapses a comment, and Done without ticking blocks no one", ctx do
      {:ok, comment} =
        Activity.add_comment(ctx.card_s, %{actor: {:user, ctx.m.id}, body: "Agreed, after theme tokens"})

      view = open_card(ctx.conn, ctx.board, ctx.card_s)

      report_card_as_spam(view)
      view |> form("#report-sent-form") |> render_submit()

      refute has_element?(view, "#report-modal")
      assert render(view) =~ "Agreed, after theme tokens"
      refute has_element?(view, "#timeline-comment-#{comment.id}-reported")
      refute Moderation.blocked?(ctx.board, ctx.s)

      socket = :sys.get_state(view.pid).socket
      refute MapSet.member?(socket.assigns.reported_ids, ctx.card_s.id)
    end
  end
end
