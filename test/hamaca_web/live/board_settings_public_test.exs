defmodule HamacaWeb.BoardSettingsPublicTest do
  use HamacaWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Hamaca.Boards
  alias Hamaca.Moderation
  alias Hamaca.Repo
  alias Schemas.BoardBlock
  alias Schemas.Membership

  setup %{conn: conn} do
    user = insert(:user)
    board = Boards.get_or_create_default_board(user)
    %{conn: log_in_user(conn, user), board: board, owner: user}
  end

  test "enabling shows the URL row + intake picker and persists", %{conn: conn, board: board} do
    {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")

    refute has_element?(view, "#public-url-row")

    view
    |> element("#public-settings-form")
    |> render_change(%{"board" => %{"public_enabled" => "true"}})

    assert has_element?(view, "#public-url-row", "/board/#{board.slug}/public")
    assert has_element?(view, "#intake-stage-picker")
    assert Boards.get_public_board(board.slug) != :error
  end

  test "the URL row uses the field-surface token, not the base-200 canvas token", %{conn: conn, board: board} do
    {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")

    view
    |> element("#public-settings-form")
    |> render_change(%{"board" => %{"public_enabled" => "true"}})

    assert has_element?(view, "#public-url-row[style*='background:var(--color-field-bg)']")
  end

  # RE480 scenario 4
  test "the public URL follows the configured host, not the request's", %{conn: conn, board: board} do
    {:ok, view, _html} = live(%{conn | host: "relayboard.fly.dev"}, ~p"/board/#{board.slug}/settings?section=public")

    view
    |> element("#public-settings-form")
    |> render_change(%{"board" => %{"public_enabled" => "true"}})

    text = view |> element("#public-url-row") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim()
    assert text == "#{HamacaWeb.Endpoint.url()}/board/#{board.slug}/public"
  end

  describe "RE523 Blocked people" do
    setup %{board: board} do
      stage = hd(Repo.preload(board, :stages).stages)
      s = insert(:user, name: "Dana V.")
      t = insert(:user, name: nil, email: "qx_9921@example.com")
      idea_s = insert(:card, stage: stage, posted_by_user_id: s.id, title: "Dark mode for the widget")
      idea_t = insert(:card, stage: stage, posted_by_user_id: t.id, title: "FREE CRYPTO")
      %{s: s, t: t, idea_s: idea_s, idea_t: idea_t}
    end

    defp block!(board, owner, card, poster, at) do
      {:ok, _} = Moderation.block(board, owner, card)

      Repo.update_all(
        from(bb in BoardBlock, where: bb.board_id == ^board.id and bb.user_id == ^poster.id),
        set: [inserted_at: at]
      )
    end

    defp text_of(view, selector) do
      view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() |> squish()
    end

    defp squish(text), do: text |> String.split() |> Enum.join(" ")

    defp open_public(conn, board), do: live(conn, ~p"/board/#{board.slug}/settings?section=public")

    test "1. the owner sees each blocked person, when and from which card, newest first",
         %{conn: conn, board: board, owner: o, s: s, t: t, idea_s: idea_s, idea_t: idea_t} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])
      block!(board, o, idea_t, t, ~U[2026-11-02 10:00:00Z])

      {:ok, view, html} = open_public(conn, board)

      block = text_of(view, "#blocked-people")
      assert block =~ "Blocked people"

      assert block =~
               "They can't post ideas or vote on this public board, and what they posted is hidden. Cards they posted stay on your board."

      s_row = text_of(view, "#blocked-person-#{s.id}")
      assert s_row =~ "Dana V."
      assert s_row =~ "Blocked Nov 24 · from “Dark mode for the widget”"

      t_row = text_of(view, "#blocked-person-#{t.id}")
      assert t_row =~ "qx_9921@example.com"
      assert t_row =~ "Blocked Nov 2 · from “FREE CRYPTO”"

      ids =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("#blocked-people li[id^='blocked-person-']")
        |> LazyHTML.attribute("id")

      assert ids == ["blocked-person-#{s.id}", "blocked-person-#{t.id}"]
    end

    test "1. the block matches the mockup's markup", %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])

      {:ok, view, _html} = open_public(conn, board)

      assert has_element?(view, "div#blocked-people.mt-7")
      assert has_element?(view, "#blocked-people label.text-xs.font-semibold.text-base-content\\/80", "Blocked people")
      assert has_element?(view, "#blocked-people p.mt-1.max-w-md.text-xs.text-base-content\\/65")

      assert has_element?(
               view,
               "#blocked-people ul.mt-3.max-w-md.divide-y.divide-base-300.rounded-xl.border.border-base-300"
             )

      assert has_element?(view, "li#blocked-person-#{s.id}.flex.items-center.gap-3.px-4.py-3")
      assert has_element?(view, "#blocked-person-#{s.id} .flex-1.min-w-0 div.truncate.text-sm.font-medium", "Dana V.")
      assert has_element?(view, "#blocked-person-#{s.id} div.truncate.text-xs.text-base-content\\/55", "Blocked Nov 24")
      assert has_element?(view, "button#unblock-#{s.id}.btn.btn-ghost.btn-xs", "Unblock")
      # the 32px identity avatar
      assert has_element?(view, "#blocked-person-#{s.id} [style*='width:32px']")
      # outside the phx-change form
      refute has_element?(view, "#public-settings-form #blocked-people")
    end

    test "2. Unblock removes the row in one click, no confirmation",
         %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])

      {:ok, view, _html} = open_public(conn, board)

      refute has_element?(view, "#unblock-#{s.id}[data-confirm]")
      view |> element("#unblock-#{s.id}") |> render_click()

      refute has_element?(view, "#blocked-person-#{s.id}")
      refute Moderation.blocked?(board, s)
      refute has_element?(view, ".modal-open")
    end

    test "3. with no blocks the empty-state line shows and there are no rows", %{conn: conn, board: board} do
      {:ok, view, _html} = open_public(conn, board)

      assert text_of(view, "#blocked-people-empty") ==
               "No one is blocked. You can block someone from the ⋯ menu on an idea they posted."

      assert has_element?(view, "p#blocked-people-empty.mt-3.text-xs.text-base-content\\/50")
      refute has_element?(view, "[id^='blocked-person-']")
    end

    test "3. unblocking the last person brings back the empty-state line",
         %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])

      {:ok, view, _html} = open_public(conn, board)
      refute has_element?(view, "#blocked-people-empty")

      view |> element("#unblock-#{s.id}") |> render_click()

      assert has_element?(view, "#blocked-people-empty")
    end

    test "4. a block whose source card was deleted shows only the date",
         %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])
      Repo.delete!(idea_s)

      {:ok, view, _html} = open_public(conn, board)

      row = text_of(view, "#blocked-person-#{s.id}")
      assert row =~ "Blocked Nov 24"
      refute row =~ " · from"
    end

    test "5. a non-owner member sees no Blocked people and can't unblock",
         %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])
      m = insert(:user)
      insert(:membership, board: board, user: m, email: m.email)

      {:ok, view, _html} = open_public(log_in_user(conn, m), board)

      refute has_element?(view, "#blocked-people")

      render_hook(view, "unblock", %{"user-id" => to_string(s.id)})

      assert Moderation.blocked?(board, s)
    end

    test "6. Blocked people renders while the public board is off",
         %{conn: conn, board: board, owner: o, s: s, idea_s: idea_s} do
      {:ok, board} = board |> Ecto.Changeset.change(public_enabled: false) |> Repo.update()
      block!(board, o, idea_s, s, ~U[2026-11-24 10:00:00Z])

      {:ok, view, _html} = open_public(conn, board)

      assert has_element?(view, "#blocked-people #blocked-person-#{s.id}")
    end
  end

  describe "RE533 daily idea-summary switch" do
    @helper "listing ideas other people posted here. Nothing on days without any. Other members choose for themselves."

    defp enable_public(view) do
      view
      |> element("#public-settings-form")
      |> render_change(%{"board" => %{"public_enabled" => "true"}})
    end

    defp summary_switch(board, user) do
      Repo.get_by!(Membership, board_id: board.id, user_id: user.id).idea_summary_email
    end

    test "1. the Email block is absent while the public board is off", %{conn: conn, board: board} do
      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")

      refute has_element?(view, "#idea-summary-email-block")
    end

    test "2. enabling the public board shows the Email block, switched on", %{conn: conn, board: board, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      enable_public(view)

      assert has_element?(view, "#idea-summary-email-block", "Email")
      assert has_element?(view, "#idea-summary-email-block", "JUST YOU")
      assert has_element?(view, "#idea-summary-email-block", "Email me a daily summary of new ideas")
      assert has_element?(view, "#idea-summary-email-block", "One email a day to #{owner.email} #{@helper}")
      assert has_element?(view, "#idea-summary-email-toggle[checked]")
    end

    test "3. turning the public board back off hides the Email block", %{conn: conn, board: board} do
      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      enable_public(view)
      assert has_element?(view, "#idea-summary-email-block")

      # The browser's payload for an unchecked checkbox has no public_enabled key — only the picked
      # intake radio. element/render_change would re-merge the DOM's still-checked value.
      stage_id = to_string(hd(Repo.preload(board, :stages).stages).id)
      render_change(view, "save_public_settings", %{"board" => %{"public_intake_stage_id" => stage_id}})
      refute Repo.reload!(board).public_enabled

      refute has_element?(view, "#idea-summary-email-block")
    end

    test "4. clicking the switch flips and persists the viewer's own setting",
         %{conn: conn, board: board, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      enable_public(view)
      assert has_element?(view, "#idea-summary-email-toggle[checked]")

      view |> element("#idea-summary-email-toggle") |> render_click()

      refute has_element?(view, "#idea-summary-email-toggle[checked]")
      assert summary_switch(board, owner) == false

      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      assert has_element?(view, "#idea-summary-email-toggle")
      refute has_element?(view, "#idea-summary-email-toggle[checked]")

      view |> element("#idea-summary-email-toggle") |> render_click()

      assert summary_switch(board, owner) == true
      assert has_element?(view, "#idea-summary-email-toggle[checked]")
    end

    test "5. the switch is per member", %{conn: conn, board: board, owner: owner} do
      b = insert(:user)
      insert(:membership, board: board, user: b)

      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      enable_public(view)
      view |> element("#idea-summary-email-toggle") |> render_click()

      assert summary_switch(board, owner) == false
      assert summary_switch(board, b) == true

      {:ok, b_view, _html} = live(log_in_user(build_conn(), b), ~p"/board/#{board.slug}/settings?section=public")

      assert has_element?(b_view, "#idea-summary-email-toggle[checked]")
      assert has_element?(b_view, "#idea-summary-email-block", "One email a day to #{b.email} #{@helper}")
    end

    test "6. the settings link from the email shows the Email block on first render",
         %{conn: conn, board: board} do
      {:ok, _board} = Boards.update_public_settings(board, %{"public_enabled" => true})

      {:ok, view, html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")

      assert has_element?(view, "#public-pane")
      assert has_element?(view, "#idea-summary-email-block")
      assert html =~ "idea-summary-email-block"
    end

    test "7. the switch and badge match the mockup's classes", %{conn: conn, board: board} do
      {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}/settings?section=public")
      enable_public(view)

      assert has_element?(view, "#idea-summary-email-toggle.toggle.toggle-primary")

      assert has_element?(
               view,
               "#idea-summary-email-block .badge.badge-xs.badge-primary.badge-outline.font-mono",
               "JUST YOU"
             )
    end
  end
end
