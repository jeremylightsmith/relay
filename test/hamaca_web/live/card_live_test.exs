defmodule HamacaWeb.CardLiveTest do
  use HamacaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Boards
  alias Hamaca.Cards

  setup :register_and_log_in_user

  setup %{user: user} do
    board = Boards.get_or_create_default_board(user)
    review = Enum.find(board.stages, &(&1.name == "Review"))
    {:ok, card} = Cards.create_card(review, %{title: "Review me"})
    {:ok, card} = Cards.set_status(card, %{status: :in_review})

    %{board: board, card: card, ref: Cards.ref(board, card)}
  end

  # LiveViewTest has `refute_redirected/1` but no patch counterpart; a push_patch lands in the
  # test process as this message, so its absence is "no patch happened".
  defp refute_patched(%{proxy: {ref, topic, _}}), do: refute_received({^ref, {:patch, ^topic, _}})

  describe "/cards/:ref" do
    test "renders the card body with no board and no web chrome", %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      assert has_element?(view, "#card-drawer")
      refute has_element?(view, "#board-viewport")
      refute has_element?(view, "#top-bar")
    end

    test "the dead render is already chromeless — no header flash under the native bar", %{
      conn: conn,
      board: board,
      ref: ref
    } do
      html = conn |> get(~p"/cards/#{ref}?board=#{board.slug}") |> html_response(200)

      refute html =~ ~s(id="top-bar")
      refute html =~ ~s(id="board-viewport")
    end

    test "card mode is chromeless without ?embed=1 — the route implies it", %{
      conn: conn,
      board: board,
      ref: ref
    } do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")

      refute has_element?(view, "#top-bar")
    end

    test "keeps the review context but drops the web actions and dismissal", %{
      conn: conn,
      board: board,
      ref: ref
    } do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      # The context for the decision is the whole point of the screen.
      assert has_element?(view, "#review-panel", "READY FOR YOUR REVIEW")
      # The native bar is the only actor; the native back chevron owns dismissal.
      refute has_element?(view, "#review-approve")
      refute has_element?(view, "#review-request-changes")
      refute has_element?(view, "#card-drawer-scrim")
      refute has_element?(view, "#card-drawer-close")
    end

    test "approving stays on the card and updates in place (RLY-115)",
         %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      assert has_element?(view, "#review-panel", "READY FOR YOUR REVIEW")

      # Card mode drops the web review buttons (the native bar is the actor, RLY-87), so
      # push the event straight to the view — the handler is shared with board mode.
      render_click(view, "review_approve", %{})

      assert has_element?(view, "#card-drawer")
      refute has_element?(view, "#review-panel")
      assert has_element?(view, "#card-drawer .drawer-stage-chip", "Deploy")
      assert Cards.get_card_by_ref(board, ref).status == :working
    end

    test "approving in card mode never advances to the next card awaiting review (RE388)",
         %{conn: conn, board: board, ref: ref} do
      review = Enum.find(board.stages, &(&1.name == "Review"))
      {:ok, other} = Cards.create_card(review, %{title: "Other"})
      {:ok, _other} = Cards.set_status(other, %{status: :in_review})

      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      render_click(view, "review_approve", %{})

      refute_patched(view)
      assert has_element?(view, "#card-drawer .drawer-stage-chip", "Deploy")
      assert has_element?(view, "#card-drawer", "Review me")
      refute has_element?(view, "#card-drawer", "Other")
      refute has_element?(view, "#flash-info")
    end

    test "answering stays on the card and updates in place (RLY-115)",
         %{conn: conn, board: board} do
      code = Enum.find(board.stages, &(&1.name == "Code"))
      {:ok, card} = Cards.create_card(code, %{title: "Blocked native"})
      {:ok, _blocked} = Cards.request_input(card, "Which bucket?")
      ref = Cards.ref(board, card)

      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      assert has_element?(view, "#needs-input-panel", "Which bucket?")

      view
      |> form("#needs-input-form", answer: %{body: "The relay-exports bucket"})
      |> render_submit()

      assert has_element?(view, "#card-drawer")
      refute has_element?(view, "#needs-input-panel")
      assert Cards.get_card_by_ref(board, ref).status == :working
    end

    test "an unknown ref is a 404", %{conn: conn} do
      assert_raise Ecto.NoResultsError, fn -> live(conn, ~p"/cards/ZZZ-9999") end
    end

    # Deliberately a *different* board key: every board defaults to "RLY", so an
    # other-user board with the default key would collide with this user's own RLY-1
    # and resolve to their card — the assertion would pass for the wrong reason.
    test "another user's card is a 404 — never leaking that it exists", %{conn: conn} do
      other_board = insert(:board, key: "ZZZ", slug: unique_slug("other-board"))
      insert(:membership, board: other_board, user: insert(:user))
      other_stage = insert(:stage, board: other_board, name: "Review", type: :review)
      insert(:card, stage: other_stage, ref_number: 1, title: "Not yours")

      assert_raise Ecto.NoResultsError, fn -> live(conn, ~p"/cards/ZZZ-1") end
    end

    test "the native card host shows no web prev/next chevrons", %{conn: conn, board: board, ref: ref} do
      for path <- [~p"/cards/#{ref}?board=#{board.slug}", ~p"/cards/#{ref}?board=#{board.slug}&nav=bogus"] do
        {:ok, view, _html} = live(conn, path)
        render_async(view)

        refute has_element?(view, "#card-drawer-nav")
        refute has_element?(view, "#card-drawer-prev")
        refute has_element?(view, "#card-drawer-next")
      end
    end

    # RE400 — `nav=` names the native neighbors; the chevrons call the `relayCardNav` bridge and
    # never the server's prev_card / next_card.
    test "nav=prev,next renders native-mode chevrons that call the bridge, never the server",
         %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&nav=prev,next")
      render_async(view)

      native = ~s([phx-hook$="NativeCardNav"][data-handler="relayCardNav"])

      assert has_element?(view, "#card-drawer-nav")
      assert has_element?(view, ~s|button#card-drawer-prev:not([disabled])#{native}[data-dir="prev"]|)
      assert has_element?(view, ~s|button#card-drawer-next:not([disabled])#{native}[data-dir="next"]|)

      for id <- ~w(#card-drawer-prev #card-drawer-next), attr <- ~w(phx-click phx-window-keydown phx-key) do
        refute has_element?(view, "#{id}[#{attr}]")
      end
    end

    test "nav=next disables the previous chevron", %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&nav=next")
      render_async(view)

      assert has_element?(view, "#card-drawer-prev[disabled]")
      assert has_element?(view, "#card-drawer-next:not([disabled])")
    end

    test "native mode binds no arrow keys and mounts no ArrowKeyGuard", %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&nav=prev,next")
      doc = view |> render_async() |> LazyHTML.from_document()

      assert doc |> LazyHTML.query("#card-drawer-panel") |> Enum.count() == 1
      assert doc |> LazyHTML.query("#card-drawer-panel[phx-hook]") |> Enum.count() == 0
      assert doc |> LazyHTML.query(~s([phx-window-keydown="prev_card"])) |> Enum.count() == 0
      assert doc |> LazyHTML.query(~s([phx-window-keydown="next_card"])) |> Enum.count() == 0
    end

    # RE380 — card mode hosts the same-tab mockup viewer too, keeping `board=` in every URL.
    test "?mockup= opens the chromeless mockup viewer and steps / backs out within /cards/:ref",
         %{conn: conn, board: board, card: card, ref: ref} do
      [a, b] =
        for name <- ~w(a b) do
          {:ok, attachment} =
            Hamaca.Attachments.create_attachment(card, %{
              filename: "#{name}.html",
              content_type: Schemas.Attachment.html_type(),
              bytes: "<p>#{name}</p>"
            })

          attachment
        end

      {:ok, _card} =
        Cards.set_mockups(card, [
          %{"url" => HamacaWeb.attachment_path(a.id), "caption" => "A"},
          %{"url" => HamacaWeb.attachment_path(b.id), "caption" => "B"}
        ])

      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&mockup=#{a.id}")
      render_async(view)

      assert has_element?(view, "#mockup-viewer")
      assert has_element?(view, "iframe#mockup-viewer-frame")
      refute has_element?(view, "#top-bar")
      refute view |> element("#mockup-viewer") |> render() =~ "drawer:top-[53px]"

      render_hook(view, "mockup_next", %{})
      assert_patch(view, ~p"/cards/#{ref}?board=#{board.slug}&mockup=#{b.id}")

      view |> element("#mockup-viewer-bar-back") |> render_click()
      assert_patch(view, ~p"/cards/#{ref}?board=#{board.slug}")
    end

    test "the native card host does not mount the ArrowKeyGuard hook", %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)

      refute has_element?(view, ~s([phx-hook="ArrowKeyGuard"]))
    end
  end

  # RE393 — the embedded review card owns its top bar: a web nav bar replaces the native AppBar.
  describe "/cards/:ref embed nav bar (RE393)" do
    defp embed_view(conn, path) do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      view
    end

    defp back_text(view) do
      view
      |> element("#card-drawer-nav-bar-back")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.trim()
    end

    test "one nav bar: the back label, the NativeBack hook, the ref title and the only ⋯",
         %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1&back=Board")

      assert back_text(view) == "Board"
      assert has_element?(view, ~s(button#card-drawer-nav-bar-back[phx-hook$="NativeBack"]))
      assert has_element?(view, "#card-drawer-nav-bar-title", ref)

      doc = view |> render() |> LazyHTML.from_fragment()
      assert doc |> LazyHTML.query("#card-drawer-overflow") |> Enum.count() == 1
      assert doc |> LazyHTML.query("#card-drawer-nav-bar #card-drawer-overflow") |> Enum.count() == 1
      assert doc |> LazyHTML.query(".drawer-card-ref") |> Enum.count() == 0
    end

    test "the back label decodes from the URL and falls back to Back",
         %{conn: conn, board: board, ref: ref} do
      assert conn |> embed_view("/cards/#{ref}?board=#{board.slug}&embed=1&back=Needs+you") |> back_text() ==
               "Needs you"

      assert conn |> embed_view(~p"/cards/#{ref}?board=#{board.slug}&embed=1") |> back_text() == "Back"
    end

    test "the tab row is a segmented control with no Talk segment", %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1")

      assert has_element?(view, ~s(#card-drawer-tabs [role="group"] #card-drawer-tab-detail[data-active="true"]))
      assert has_element?(view, ~s(#card-drawer-tabs [role="group"] #card-drawer-tab-activity[data-active="false"]))
      refute has_element?(view, "#card-drawer-tab-talk")

      view |> element("#card-drawer-tab-activity") |> render_click()
      assert has_element?(view, ~s(#card-drawer-tab-activity[data-active="true"]))
    end

    # RE474 — the rail moves to its own Properties segment in the embed.
    defp segment_ids(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(#card-drawer-tabs [role="group"] [id^="card-drawer-tab-"]))
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
    end

    defp rail_labels(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#card-drawer-rail > .rail-section > span:first-child")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    end

    test "Properties sits between Detail and Activity, and Detail has no rail",
         %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1")

      assert segment_ids(view) == ["card-drawer-tab-detail", "card-drawer-tab-properties", "card-drawer-tab-activity"]
      assert has_element?(view, ~s(#card-drawer-tab-properties[data-active="false"]))
      refute has_element?(view, "#card-drawer-rail")
    end

    test "Properties shows the rail on its own surface and hides the body",
         %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1")

      view |> element("#card-drawer-tab-properties") |> render_click()

      assert has_element?(view, ~s(#card-drawer-tab-properties[data-active="true"]))
      assert has_element?(view, "#card-drawer-rail.border-t-0.bg-base-100")
      assert has_element?(view, "#card-drawer-main.hidden")
      assert view |> rail_labels() |> Enum.take(3) == ["Status", "Blocked by", "Owners"]
    end

    test "back on Detail, the rail is gone and the body is shown again",
         %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1")

      view |> element("#card-drawer-tab-properties") |> render_click()
      view |> element("#card-drawer-tab-detail") |> render_click()

      refute has_element?(view, "#card-drawer-rail")
      assert has_element?(view, "#card-drawer-main")
      refute has_element?(view, "#card-drawer-main.hidden")
    end

    test "the review hint points at the native bar; no web decision buttons",
         %{conn: conn, board: board, ref: ref} do
      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1")

      assert has_element?(view, "#review-panel", "Approve or reject below.")
      refute has_element?(view, "#review-approve")
      refute has_element?(view, "#review-request-changes")
    end

    test "the back label survives opening a mockup and coming back",
         %{conn: conn, board: board, card: card, ref: ref} do
      {:ok, a} =
        Hamaca.Attachments.create_attachment(card, %{
          filename: "a.html",
          content_type: Schemas.Attachment.html_type(),
          bytes: "<p>a</p>"
        })

      {:ok, _card} = Cards.set_mockups(card, [%{"url" => HamacaWeb.attachment_path(a.id), "caption" => "A"}])

      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1&back=Board")

      view |> element("#card-drawer-mockup-0-open") |> render_click()
      # ~p canonicalises the query (keys in order), so `back` leads.
      assert_patch(view, "/cards/#{ref}?back=Board&board=#{board.slug}&mockup=#{a.id}")

      view |> element("#mockup-viewer-bar-back") |> render_click()
      assert_patch(view, "/cards/#{ref}?back=Board&board=#{board.slug}")
      assert back_text(view) == "Board"
    end

    test "nav survives opening a mockup and coming back", %{conn: conn, board: board, card: card, ref: ref} do
      {:ok, a} =
        Hamaca.Attachments.create_attachment(card, %{
          filename: "a.html",
          content_type: Schemas.Attachment.html_type(),
          bytes: "<p>a</p>"
        })

      {:ok, _card} = Cards.set_mockups(card, [%{"url" => HamacaWeb.attachment_path(a.id), "caption" => "A"}])

      view = embed_view(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1&back=Board&nav=prev,next")

      view |> element("#card-drawer-mockup-0-open") |> render_click()
      assert_patch(view, "/cards/#{ref}?back=Board&board=#{board.slug}&mockup=#{a.id}&nav=prev%2Cnext")

      view |> element("#mockup-viewer-bar-back") |> render_click()
      assert_patch(view, "/cards/#{ref}?back=Board&board=#{board.slug}&nav=prev%2Cnext")
      assert has_element?(view, "#card-drawer-next:not([disabled])")
    end

    test "the dead render covers the notch and scopes the embed scale; the plain board does neither",
         %{conn: conn, user: user, board: board, ref: ref} do
      html = conn |> get(~p"/cards/#{ref}?board=#{board.slug}&embed=1") |> html_response(200)
      assert html =~ "viewport-fit=cover"
      # RE400: the native shell pins the scale, so pinch-zoom can never leave a field zoomed.
      assert html =~ "maximum-scale=1"
      assert html =~ "user-scalable=no"
      assert html =~ "data-embed"

      board_html = build_conn() |> log_in_user(user) |> get(~p"/board/#{board.slug}") |> html_response(200)
      refute board_html =~ "viewport-fit=cover"
      refute board_html =~ "maximum-scale=1"
      refute board_html =~ "user-scalable=no"
      refute board_html =~ "data-embed"
    end
  end

  describe "/cards/:ref archive (RE498)" do
    # Card mode never navigates itself to the board: leaving the card asks the native shell to
    # go back (the `.NativeBack` bridge), carrying the toast the app shows where it lands.
    defp card_mode(conn, board, ref) do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1&back=Board")
      render_async(view)
      view
    end

    defp archive_from_overflow(view) do
      view |> element("#card-drawer-overflow") |> render_click()
      view |> element("#archive-card-button") |> render_click()
    end

    test "archiving from the ⋯ menu asks the native shell to go back, never patches to the board",
         %{conn: conn, board: board, ref: ref} do
      view = card_mode(conn, board, ref)

      archive_from_overflow(view)

      assert_push_event(view, "native-back", %{message: message})
      assert message == "#{ref} archived"
      refute_patched(view)
      assert has_element?(view, "#card-drawer")
      refute has_element?(view, "#board-viewport")
      assert Cards.get_card_by_ref(board, ref).archived_at
    end

    test "the acting session's own archive echo does not push native-back a second time",
         %{conn: conn, board: board, ref: ref} do
      view = card_mode(conn, board, ref)

      archive_from_overflow(view)
      # A synchronous call to the view: the {:card_archived, _} echo is processed before it.
      render(view)

      assert_push_event(view, "native-back", %{message: _})
      refute_push_event(view, "native-back", _)
      refute_patched(view)
    end

    test "the open card archived elsewhere asks the native shell to go back with a was-archived message",
         %{conn: conn, board: board, card: card, ref: ref} do
      view = card_mode(conn, board, ref)

      {:ok, _archived} = Cards.archive_card(card, :agent)
      render(view)

      assert_push_event(view, "native-back", %{message: message})
      assert message == "#{ref} was archived"
      refute_patched(view)
      refute has_element?(view, "#board-viewport")
    end

    test "another card on the board archived elsewhere leaves this card alone",
         %{conn: conn, board: board, card: card, ref: ref} do
      {:ok, other} = Cards.create_card(Enum.find(board.stages, &(&1.id == card.stage_id)), %{title: "Other"})
      view = card_mode(conn, board, ref)

      {:ok, _archived} = Cards.archive_card(other, :agent)
      render(view)

      refute_push_event(view, "native-back", _)
      refute_patched(view)
    end

    test "the page mounts exactly one native-back listener beside the back button",
         %{conn: conn, board: board, ref: ref} do
      view = card_mode(conn, board, ref)

      assert has_element?(view, ~s(#card-drawer-native-back[phx-hook$="NativeBack"][data-native-back-listener]))
      assert has_element?(view, ~s(#card-drawer-nav-bar-back[phx-hook$="NativeBack"]))
      refute has_element?(view, ~s(#card-drawer-nav-bar-back[data-native-back-listener]))

      doc = view |> render() |> LazyHTML.from_fragment()
      assert doc |> LazyHTML.query("[data-native-back-listener]") |> Enum.count() == 1
    end

    test "the page mounts exactly one hidden page-ready hook", %{conn: conn, board: board, ref: ref} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}&embed=1&back=Board")
      render_async(view)

      doc = view |> render() |> LazyHTML.from_fragment()

      assert doc |> LazyHTML.query(~s(#card-drawer-native-ready[phx-hook$="NativePageReady"][hidden])) |> Enum.count() ==
               1

      # The hook waits for the body: once loaded, its flag reads false.
      assert has_element?(view, ~s(#card-drawer-native-ready[data-body-loading="false"]))
    end
  end

  describe "/cards/:ref with duplicate board keys" do
    # Board keys are not unique. Derive the twin's key and ref_number from the card the
    # outer setup made, so the two boards genuinely produce the same ref string.
    setup %{user: user, board: board, card: card} do
      twin = insert(:board, key: board.key, slug: "twin-board")
      insert(:membership, board: twin, user: user)
      stage = insert(:stage, board: twin, name: "Review", type: :review)
      insert(:card, stage: stage, ref_number: card.ref_number, title: "The twin")

      %{twin: twin}
    end

    test "an ambiguous ref is a 404, not a guess at the wrong card", %{conn: conn, ref: ref} do
      assert_raise Ecto.NoResultsError, fn -> live(conn, ~p"/cards/#{ref}") end
    end

    test "?board= disambiguates", %{conn: conn, board: board, ref: ref, twin: twin} do
      {:ok, view, _html} = live(conn, ~p"/cards/#{ref}?board=#{board.slug}")
      render_async(view)
      assert has_element?(view, "#card-drawer", "Review me")

      {:ok, twin_view, _html} = live(conn, ~p"/cards/#{ref}?board=#{twin.slug}")
      render_async(twin_view)
      assert has_element?(twin_view, "#card-drawer", "The twin")
    end
  end
end
