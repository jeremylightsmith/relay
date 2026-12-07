defmodule HamacaWeb.Browser.StoryMapHeaderRowsTest do
  @moduledoc """
  Real-browser (Playwright) coverage for RE527. A long activity or step name wraps and grows its
  header row instead of painting over the first body cell. The step row pins under the activity
  row at the activity row's MEASURED height: `StoryMapHeaderRows` writes the grid's first resolved
  track into `--story-map-h1` on `#story-map-surface`, and `HamacaWeb.StoryMapComponents` renders
  the step row's sticky `top` as `var(--story-map-h1, 56px)`.

  Layout only exists in a browser, so every assertion reads live rects and computed styles via
  `Frame.evaluate/2`. The drop is driven with synthetic `DragEvent`s at a point just under the
  cell's top edge (the strip a header used to cover), as in `StoryMapDropLineTest`.
  """
  use PhoenixTest.Playwright.Case, async: false

  alias Hamaca.Accounts
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.StoryMap
  alias PlaywrightEx.Frame

  @moduletag :playwright
  @moduletag browser_context_opts: [viewport: %{width: 1440, height: 900}]

  @releases 12

  @nudge_name "Nudge me when I drift off task during a focus block"
  @tomato_name "Tomato sends the right data to be summarized to the server"

  describe "long header names" do
    setup :long_names

    test "the step header wraps to 3+ lines and ends above its first body cell", ctx do
      step = rect(ctx.session, step(ctx.tomato))
      cell = rect(ctx.session, cell(ctx.tomato, ctx.mvp))
      activity = rect(ctx.session, activity(ctx.nudge))

      line_height =
        js(ctx.session, """
        (() => parseFloat(getComputedStyle(
          document.querySelector(#{Jason.encode!(step(ctx.tomato) <> " [style*=\"line-height\"]")})
        ).lineHeight))()
        """)

      assert step["height"] >= 3 * line_height,
             "expected the step header to wrap to 3+ lines (#{3 * line_height}px), got #{step["height"]}px"

      assert step["bottom"] <= cell["top"] + 0.5
      assert activity["bottom"] <= step["top"] + 0.5
    end

    test "the top of the long step's first cell is the drop zone, not a header", ctx do
      cell = cell(ctx.tomato, ctx.mvp)

      hit =
        js(ctx.session, """
        (() => {
          const cell = document.querySelector(#{Jason.encode!(cell)})
          const r = cell.getBoundingClientRect()
          const hit = document.elementFromPoint(r.left + r.width / 2, r.top + 4)
          const zone = hit && hit.closest(".story-map-drop")
          return zone ? zone.id : (hit ? hit.outerHTML.slice(0, 120) : null)
        })()
        """)

      assert hit == String.trim_leading(cell, "#")
    end

    test "a card dropped just under the long step header lands in that cell", ctx do
      cell = cell(ctx.tomato, ctx.mvp)

      dispatch(ctx.session, "dragstart", card(ctx.a))
      dispatch(ctx.session, "dragover", cell, y: "r.top + 4")
      dispatch(ctx.session, "drop", cell, y: "r.top + 4")
      dispatch(ctx.session, "dragend", card(ctx.a))

      assert_has(ctx.session, ~s{#{cell} .story-map-card[data-ref="#{ctx.a}"]})
    end

    test "every step header stretches to the row's height, flush under the activity row", ctx do
      tomato = rect(ctx.session, step(ctx.tomato))
      organize = rect(ctx.session, step(ctx.organize))
      activity_bottom = rect(ctx.session, activity(ctx.nudge))["bottom"]

      assert_in_delta organize["height"], tomato["height"], 0.5
      assert_in_delta tomato["top"], activity_bottom, 0.5
      assert_in_delta organize["top"], activity_bottom, 0.5
    end

    test "scrolled down, the activity row pins at the top and the step row right under it", ctx do
      assert js(ctx.session, "(() => { const s = #{surface()}; return s.scrollHeight > s.clientHeight })()"),
             "precondition: the story map must overflow #story-map-surface vertically"

      js(ctx.session, """
      (async () => {
        #{surface()}.scrollTop = 400
        await new Promise(r => requestAnimationFrame(r))
        return true
      })()
      """)

      surface_top = rect(ctx.session, "#story-map-surface")["top"]
      band = rect(ctx.session, activity(ctx.nudge))
      step = rect(ctx.session, step(ctx.tomato))

      assert_in_delta band["top"], surface_top, 0.5
      assert_in_delta step["top"], band["bottom"], 0.5

      h1 = h1(ctx.session)
      assert h1 =~ ~r/^\d+(\.\d+)?px$/
      assert round(parse_px(h1)) == round(band["height"])
    end

    test "renaming the long activity re-measures the row back to 56px after the patch", ctx do
      assert parse_px(h1(ctx.session)) > 56

      {:ok, _} = StoryMap.update_activity(ctx.nudge, %{name: "Short"})
      assert_has(ctx.session, activity(ctx.nudge), text: "Short")

      assert settled_h1(ctx.session, "56px") == "56px"
    end
  end

  describe "short header names" do
    setup :short_names

    test "the activity row stays 56px and the step row 40px", ctx do
      assert_in_delta rect(ctx.session, activity(ctx.onboard))["height"], 56, 0.5
      assert_in_delta rect(ctx.session, step(ctx.sign_in))["height"], 40, 0.5
    end
  end

  # --- setup --------------------------------------------------------------------------------

  defp long_names(%{conn: conn}) do
    user = Accounts.ensure_dev_user!()
    {:ok, board} = Boards.create_board(user, %{name: "Story map header rows"})
    {:ok, nudge} = StoryMap.create_activity(board, %{name: @nudge_name, position: 1})
    {:ok, plan} = StoryMap.create_activity(board, %{name: "Plan the backlog", position: 2})
    {:ok, tomato} = StoryMap.create_step(nudge, %{name: @tomato_name, position: 1})
    {:ok, organize} = StoryMap.create_step(plan, %{name: "Organize cards", position: 1})

    defaults = StoryMap.list_releases(board)

    for position <- (length(defaults) + 1)..@releases do
      {:ok, _} = StoryMap.create_release(board, %{name: "Release #{position}", position: position})
    end

    [mvp | _rest] = StoryMap.list_releases(board)

    [backlog | _rest] = Boards.get_board!(user, board.slug).stages
    {:ok, a} = Cards.create_card(backlog, %{title: "Card A"})
    {:ok, b} = Cards.create_card(backlog, %{title: "Card B"})
    {:ok, _} = StoryMap.assign_card(a, %{story_step_id: organize.id, release_id: mvp.id})
    {:ok, _} = StoryMap.assign_card(b, %{story_step_id: tomato.id, release_id: mvp.id})

    %{
      session: open_story_map(conn, board),
      nudge: nudge,
      tomato: tomato,
      organize: organize,
      mvp: mvp,
      a: Cards.ref(board, a)
    }
  end

  defp short_names(%{conn: conn}) do
    user = Accounts.ensure_dev_user!()
    {:ok, board} = Boards.create_board(user, %{name: "Story map short headers"})
    {:ok, onboard} = StoryMap.create_activity(board, %{name: "Onboard & access", position: 1})
    {:ok, sign_in} = StoryMap.create_step(onboard, %{name: "Sign in", position: 1})

    %{session: open_story_map(conn, board), onboard: onboard, sign_in: sign_in}
  end

  defp open_story_map(conn, board) do
    conn
    |> visit("/dev/login")
    |> assert_has("body .phx-connected")
    |> visit("/board/#{board.slug}/story-map")
    |> assert_has("body .phx-connected")
    |> assert_has("#story-map-grid")
  end

  # --- helpers ------------------------------------------------------------------------------

  defp activity(activity), do: "#story-map-activity-#{activity.id}"
  defp step(step), do: "#story-map-step-#{step.id}"
  defp cell(step, release), do: "#story-map-cell-s-#{step.id}-r-#{release.id}"
  defp card(ref), do: ~s(.story-map-card[data-ref="#{ref}"])
  defp surface, do: ~s{document.getElementById("story-map-surface")}

  defp parse_px(value), do: value |> String.trim_trailing("px") |> Float.parse() |> elem(0)

  # `--story-map-h1` as the grid sees it — inherited from the surface, where the hook writes it.
  defp h1(session) do
    js(
      session,
      ~s{(() => getComputedStyle(document.getElementById("story-map-grid")).getPropertyValue("--story-map-h1").trim())()}
    )
  end

  # The hook re-measures in `updated()` and on the grid's ResizeObserver, which fires after the
  # next layout — so give the page a few frames (in the page, never `Process.sleep`) for the value
  # to become `expected`, and return whatever it settled on.
  defp settled_h1(session, expected) do
    js(session, """
    (async () => {
      const read = () => getComputedStyle(document.getElementById("story-map-grid"))
        .getPropertyValue("--story-map-h1").trim()
      for (let i = 0; i < 30 && read() !== #{Jason.encode!(expected)}; i++) {
        await new Promise(r => requestAnimationFrame(r))
      }
      return read()
    })()
    """)
  end

  # Dispatches one synthetic DragEvent on `selector`'s element at a point inside its rect `r`
  # (`x` / `y` are JS expressions over `r`, defaulting to its centre). A `dragstart` begins a
  # fresh DataTransfer the rest of the drag shares. Copied from `StoryMapDropLineTest`.
  defp dispatch(session, type, selector, opts \\ []) do
    x = Keyword.get(opts, :x, "r.left + r.width / 2")
    y = Keyword.get(opts, :y, "r.top + r.height / 2")

    js(session, """
    (() => {
      const el = document.querySelector(#{Jason.encode!(selector)})
      if (!el) throw new Error("no element for " + #{Jason.encode!(selector)})
      const r = el.getBoundingClientRect()
      if (#{Jason.encode!(type)} === "dragstart") window.__smDataTransfer = new DataTransfer()
      const e = new DragEvent(#{Jason.encode!(type)}, {
        bubbles: true, cancelable: true, clientX: #{x}, clientY: #{y},
        dataTransfer: window.__smDataTransfer,
      })
      el.dispatchEvent(e)
      return e.defaultPrevented
    })()
    """)
  end

  defp rect(session, selector) do
    js(session, """
    (() => {
      const r = document.querySelector(#{Jason.encode!(selector)}).getBoundingClientRect()
      return {left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height}
    })()
    """)
  end

  defp js(session, expression) do
    unwrap(session, fn %{frame_id: frame_id} ->
      {:ok, value} = Frame.evaluate(frame_id, expression: expression, timeout: 2_000)
      send(self(), {:evaluated, value})
    end)

    receive do
      {:evaluated, value} -> value
    end
  end
end
