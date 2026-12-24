defmodule HamacaWeb.Browser.EmbedBoardStageRestoreTest do
  @moduledoc """
  Real-browser (Playwright) test for RE452: `/board/<slug>?embed=1&stage=<id>` opens the
  phone-width pager on that stage page (a sub-lane id resolves to its parent's page), and the
  BoardPager hook reports the showing page (`relayStageChanged`) and an id that is not on the
  board (`relayStageMissing`) to the native shell. Only a real browser runs the hook, the
  pager round-trip and the scroll.

  RE534: the hook then tells the shell, once per mount, that the board is on its stage
  (`relayBoardReady`), which is when the shell uncovers it.
  """
  use PhoenixTest.Playwright.Case, async: false

  alias Hamaca.Accounts
  alias Hamaca.Boards
  alias PlaywrightEx.BrowserContext
  alias PlaywrightEx.Frame

  @moduletag :playwright
  @moduletag browser_context_opts: [viewport: %{width: 390, height: 844}]

  # Installed before any page script, so the stub exists when the hook mounts.
  @stub "window.__calls = []; window.flutter_inappwebview = {callHandler: (...a) => window.__calls.push(a)};"

  # Counts, for the callback now running, how many animation frames in a row led to it. The
  # first runs before the frame is painted, so only a second one means a frame was painted.
  @frame_depth """
  window.__depth = 0;
  const raf = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = cb => {
    const depth = window.__depth + 1;
    return raf(t => {
      window.__depth = depth;
      try { cb(t); } finally { window.__depth = 0; }
    });
  };
  """

  # The same stub, which also notes how far the pager had scrolled, and after how many frames,
  # when ready was sent.
  @ready_stub """
  window.__calls = [];
  window.flutter_inappwebview = {
    callHandler: (...a) => {
      if (a[0] === "relayBoardReady") {
        window.__readyScroll = document.querySelector("#board-bands").scrollLeft;
        window.__readyDepth = window.__depth;
      }
      window.__calls.push(a);
    }
  };
  """

  # What iOS does to a page that is off screen (a board restored under a card): the document
  # is hidden and its animation frames never run.
  @off_screen """
  if (location.pathname.startsWith("/board/")) {
    Object.defineProperty(document, "hidden", {get: () => true});
    window.requestAnimationFrame = () => 0;
  }
  """

  # A slow connection: every socket message lands 300 ms late, so the pager's observer sees the
  # first page long before the reply that runs the `?stage=` restore.
  @slow_socket """
  const onmessage = Object.getOwnPropertyDescriptor(WebSocket.prototype, "onmessage");
  Object.defineProperty(WebSocket.prototype, "onmessage", {
    configurable: true,
    get() { return onmessage.get.call(this); },
    set(handler) { onmessage.set.call(this, e => setTimeout(() => handler.call(this, e), 300)); }
  });
  """

  # Lets two animation frames pass, so a call deferred to the next one has landed.
  @two_frames "new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))"

  # Records uncaught page errors — the plain-browser case must raise none.
  @error_trap """
  window.__errors = [];
  window.addEventListener("error", e => window.__errors.push(String(e.message)));
  window.addEventListener("unhandledrejection", e => window.__errors.push(String(e.reason)));
  """

  setup do
    user = Accounts.ensure_dev_user!()
    board = Boards.get_or_create_default_board(user)
    top = fn name -> Enum.find(board.stages, &(is_nil(&1.parent_id) and &1.name == name)) end
    spec = top.("Spec")
    spec_review = Enum.find(board.stages, &(&1.parent_id == spec.id and &1.type == :review))

    %{board: board, backlog: top.("Backlog"), code: top.("Code"), spec: spec, spec_review: spec_review}
  end

  defp init_script(conn, source) do
    {:ok, _} = BrowserContext.add_init_script(conn.context_id, source: source, timeout: 2_000)
    conn
  end

  defp measure(conn, expression) do
    parent = self()

    unwrap(conn, fn %{frame_id: frame_id} ->
      {:ok, value} = Frame.evaluate(frame_id, expression: expression, timeout: 2_000)
      send(parent, {:measured, value})
    end)

    assert_received {:measured, value}
    value
  end

  # Waits for a JS condition; on a timeout the assertion that follows reports what is there.
  defp await_js(conn, expression) do
    unwrap(conn, fn %{frame_id: frame_id} ->
      _ = Frame.wait_for_function(frame_id, expression: expression, timeout: 5_000)
    end)
  end

  # The pager round-trip has landed: the empty (collapsed) Backlog renders as a compact page
  # only once the server has @pager_mode on, which is when the `?stage=` restore runs.
  defp await_pager(conn, backlog) do
    unwrap(conn, fn %{frame_id: frame_id} ->
      {:ok, _} =
        Frame.wait_for_selector(frame_id,
          selector: ~s(.stage-column.stage-compact[data-stage-id="#{backlog.id}"]),
          state: "attached",
          timeout: 5_000
        )
    end)
  end

  defp visit_board(conn, query) do
    conn
    |> visit("/dev/login")
    |> assert_has("body .phx-connected")
    |> visit("/board/#{query}")
    |> assert_has("body .phx-connected")
  end

  defp calls(conn), do: measure(conn, "window.__calls")

  defp missing_calls(conn), do: Enum.filter(calls(conn), &match?(["relayStageMissing" | _], &1))

  defp stage_calls(conn), do: Enum.filter(calls(conn), &match?(["relayStageChanged" | _], &1))

  defp ready_calls(conn), do: Enum.filter(calls(conn), &match?(["relayBoardReady" | _], &1))

  defp await_ready(conn), do: await_js(conn, ~s|window.__calls.some(c => c[0] === "relayBoardReady")|)

  # `PlaywrightEx.Page` has no viewport call, so this sends Playwright's own message.
  defp resize(conn, width, height) do
    unwrap(conn, fn %{page_id: page_id} ->
      message = %{guid: page_id, method: :setViewportSize, params: %{viewportSize: %{width: width, height: height}}}
      refute Map.has_key?(PlaywrightEx.send(message, timeout: 2_000), :error)
    end)
  end

  test "2. ?stage= opens the pager on that stage and reports it", %{conn: conn} = ctx do
    %{board: board, code: code} = ctx

    conn =
      conn
      |> init_script(@stub)
      |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")
      |> assert_has("#stage-chip-#{code.id}[data-active]")

    page = ~s|document.querySelector('.stage-column[data-stage-id="#{code.id}"]')|
    bands = ~s|document.querySelector('#board-bands')|
    gap = "Math.abs(#{page}.getBoundingClientRect().left - #{bands}.getBoundingClientRect().left)"
    await_js(conn, "#{gap} <= 1")

    assert measure(conn, gap) <= 1

    assert ["relayStageChanged", %{"board" => board.slug, "stage_id" => code.id, "stage_name" => "Code"}] in calls(conn)
  end

  test "3. a sub-lane id opens its parent's page, and is not missing", %{conn: conn} = ctx do
    %{board: board, backlog: backlog, spec: spec, spec_review: spec_review} = ctx

    conn =
      conn
      |> init_script(@stub)
      |> visit_board("#{board.slug}?embed=1&stage=#{spec_review.id}")
      |> assert_has("#stage-chip-#{spec.id}[data-active]")

    await_pager(conn, backlog)

    assert missing_calls(conn) == []
  end

  test "4. an id not on the board stays on the first stage and reports it missing once",
       %{conn: conn} = ctx do
    %{board: board, backlog: backlog} = ctx

    conn =
      conn
      |> init_script(@stub)
      |> visit_board("#{board.slug}?embed=1&stage=999999")

    await_pager(conn, backlog)
    await_js(conn, ~s|window.__calls.some(c => c[0] === "relayStageMissing")|)

    assert_has(conn, "#stage-chip-#{backlog.id}[data-active]")
    assert missing_calls(conn) == [["relayStageMissing", %{"stage_id" => 999_999}]]
  end

  test "5. no ?stage= keeps the default first stage and reports nothing missing",
       %{conn: conn} = ctx do
    %{board: board, backlog: backlog} = ctx

    conn =
      conn
      |> init_script(@stub)
      |> visit_board("#{board.slug}?embed=1")
      |> assert_has("#stage-chip-#{backlog.id}[data-active]")

    await_pager(conn, backlog)

    assert missing_calls(conn) == []
  end

  test "6. a plain browser (no native bridge) restores the stage without a JS error",
       %{conn: conn} = ctx do
    %{board: board, code: code} = ctx

    conn =
      conn
      |> init_script(@error_trap)
      |> visit_board("#{board.slug}?stage=#{code.id}")
      |> assert_has("#stage-chip-#{code.id}[data-active]")

    assert measure(conn, "typeof window.flutter_inappwebview") == "undefined"
    assert measure(conn, "window.__errors") == []
  end

  # The native shell re-applies the stage when a board that loaded under a pushed card is
  # revealed (its one-shot restore ran hidden and drifted) — a sub-lane id resolves too.
  test "7. relay:show-stage re-shows that stage page after the pager drifted", %{conn: conn} = ctx do
    %{board: board, backlog: backlog, code: code, spec: spec, spec_review: spec_review} = ctx

    conn =
      conn
      |> init_script(@stub)
      |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")
      |> assert_has("#stage-chip-#{code.id}[data-active]")

    await_pager(conn, backlog)

    # Drift: the page ends up somewhere else.
    measure(
      conn,
      ~s|document.querySelector('.stage-column[data-stage-id="#{backlog.id}"]').scrollIntoView({behavior: "instant", inline: "start"}), true|
    )

    assert_has(conn, "#stage-chip-#{backlog.id}[data-active]")

    measure(
      conn,
      ~s|window.dispatchEvent(new CustomEvent("relay:show-stage", {detail: {stage_id: #{code.id}}})), true|
    )

    assert_has(conn, "#stage-chip-#{code.id}[data-active]")

    measure(
      conn,
      ~s|window.dispatchEvent(new CustomEvent("relay:show-stage", {detail: {stage_id: #{spec_review.id}}})), true|
    )

    assert_has(conn, "#stage-chip-#{spec.id}[data-active]")
    assert ["relayStageChanged", %{"board" => board.slug, "stage_id" => spec.id, "stage_name" => "Spec"}] in calls(conn)
  end

  # The shell remembers every stage reported, so the first page must not be reported while the
  # board is still on its way to the remembered one.
  describe "relayStageChanged waits for the restore (RE534)" do
    test "never names the first stage on the way to ?stage=", %{conn: conn, board: board, code: code} do
      conn =
        conn
        |> init_script(@slow_socket)
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")
        |> assert_has("#stage-chip-#{code.id}[data-active]")

      await_ready(conn)
      measure(conn, @two_frames)

      code_report = ["relayStageChanged", %{"board" => board.slug, "stage_id" => code.id, "stage_name" => "Code"}]
      assert conn |> stage_calls() |> Enum.uniq() == [code_report]
    end

    test "names the first stage after the missing report, for an id not on the board", %{conn: conn} = ctx do
      %{board: board, backlog: backlog} = ctx

      conn =
        conn
        |> init_script(@slow_socket)
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=999999")

      await_ready(conn)
      measure(conn, @two_frames)

      assert Enum.uniq(calls(conn)) == [
               ["relayStageMissing", %{"stage_id" => 999_999}],
               ["relayStageChanged", %{"board" => board.slug, "stage_id" => backlog.id, "stage_name" => "Backlog"}],
               ["relayBoardReady", %{"board" => board.slug, "stage_id" => backlog.id}]
             ]
    end

    test "names the first stage with no ?stage=", %{conn: conn, board: board, backlog: backlog} do
      conn =
        conn
        |> init_script(@slow_socket)
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1")

      await_ready(conn)
      measure(conn, @two_frames)

      assert Enum.uniq(calls(conn)) == [
               ["relayStageChanged", %{"board" => board.slug, "stage_id" => backlog.id, "stage_name" => "Backlog"}],
               ["relayBoardReady", %{"board" => board.slug, "stage_id" => backlog.id}]
             ]
    end
  end

  describe "relayBoardReady (RE534)" do
    test "10. is sent once the board is already on its ?stage=", %{conn: conn, board: board, code: code} do
      conn =
        conn
        |> init_script(@ready_stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")

      await_ready(conn)

      assert ready_calls(conn) == [["relayBoardReady", %{"board" => board.slug, "stage_id" => code.id}]]

      ready_scroll = measure(conn, "window.__readyScroll")
      assert ready_scroll > 0
      assert abs(ready_scroll - measure(conn, ~s|document.querySelector("#board-bands").scrollLeft|)) <= 1
    end

    # The browser can't show what the shell uncovers, so this pins the timing the recordings
    # call for: sent in the first frame, the app still showed the first stage.
    test "is sent only after a frame with the board on its ?stage= was painted", %{conn: conn} = ctx do
      %{board: board, code: code} = ctx

      conn =
        conn
        |> init_script(@frame_depth)
        |> init_script(@ready_stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")

      await_ready(conn)

      assert measure(conn, "window.__readyDepth") >= 2
    end

    test "10. names the parent stage of a sub-lane ?stage=", %{conn: conn} = ctx do
      %{board: board, spec: spec, spec_review: spec_review} = ctx

      conn =
        conn
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{spec_review.id}")

      await_ready(conn)

      assert ready_calls(conn) == [["relayBoardReady", %{"board" => board.slug, "stage_id" => spec.id}]]
    end

    test "11. follows the missing report for an id not on the board, on the first stage",
         %{conn: conn, board: board, backlog: backlog} do
      conn =
        conn
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=999999")

      await_ready(conn)

      assert ready_calls(conn) == [["relayBoardReady", %{"board" => board.slug, "stage_id" => backlog.id}]]

      names = conn |> calls() |> Enum.map(&hd/1)
      missing_at = Enum.find_index(names, &(&1 == "relayStageMissing"))
      assert missing_at
      assert Enum.find_index(names, &(&1 == "relayBoardReady")) > missing_at
    end

    test "12. is sent on the first stage with no ?stage=", %{conn: conn, board: board, backlog: backlog} do
      conn =
        conn
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1")

      await_pager(conn, backlog)
      await_ready(conn)

      assert ready_calls(conn) == [["relayBoardReady", %{"board" => board.slug, "stage_id" => backlog.id}]]
    end

    test "13. is not sent again when the pager turns off and on", %{conn: conn} = ctx do
      %{board: board, backlog: backlog, code: code} = ctx

      conn =
        conn
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")

      await_ready(conn)

      # Each resize lands on the server: Backlog's compact page goes, then comes back.
      compact = ~s|document.querySelector('.stage-column.stage-compact[data-stage-id="#{backlog.id}"]')|
      conn = resize(conn, 1200, 844)
      await_js(conn, "!#{compact}")
      refute measure(conn, "!!#{compact}")

      conn = resize(conn, 390, 844)
      await_pager(conn, backlog)
      measure(conn, @two_frames)

      assert length(ready_calls(conn)) == 1
    end

    test "is sent by a board that loads off screen, where no frame ever runs", %{conn: conn} = ctx do
      %{board: board, code: code} = ctx

      conn =
        conn
        |> init_script(@off_screen)
        |> init_script(@stub)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")

      await_ready(conn)

      assert ready_calls(conn) == [["relayBoardReady", %{"board" => board.slug, "stage_id" => code.id}]]
    end

    test "14. does nothing in a plain browser", %{conn: conn, board: board, backlog: backlog, code: code} do
      conn =
        conn
        |> init_script(@error_trap)
        |> visit_board("#{board.slug}?embed=1&stage=#{code.id}")

      await_pager(conn, backlog)
      measure(conn, @two_frames)

      assert measure(conn, "typeof window.flutter_inappwebview") == "undefined"
      assert measure(conn, "window.__errors") == []
    end
  end
end
