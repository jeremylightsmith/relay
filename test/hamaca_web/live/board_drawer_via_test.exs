defmodule HamacaWeb.BoardDrawerViaTest do
  @moduledoc """
  RE520 — a note or activity entry a user made through Claude (`via: :claude`) carries a grey
  `VIA CLAUDE` tag in the card drawer; direct and agent entries carry none, and the via entry is
  still the human's (their name, `data-actor-type="user"`).
  """
  use HamacaWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Hamaca.Activity
  alias Hamaca.Attachments
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Repo

  setup :register_and_log_in_user

  setup %{user: user} do
    board = Boards.get_or_create_default_board(user)
    code = Enum.find(board.stages, &(&1.name == "Code"))
    {:ok, card} = Cards.create_card(code, %{title: "Mockups for the onboarding flow"})
    %{board: board, card: card, ref: Cards.ref(board, card)}
  end

  # The drawer body loads async (RLY-68): without render_async the timeline is still a skeleton.
  defp open(conn, board, ref) do
    {:ok, view, _html} = live(conn, ~p"/board/#{board.slug}?card=#{ref}")
    render_async(view)
    view
  end

  defp via_claude(user), do: {:user, user.id, via: :claude}

  defp text(view, selector), do: view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

  defp index!(haystack, needle) do
    case :binary.match(haystack, needle) do
      {index, _length} -> index
      :nomatch -> flunk("#{inspect(needle)} not found in #{haystack}")
    end
  end

  describe "Notes" do
    setup %{card: card, user: user} do
      {:ok, c1} = Activity.add_comment(card, %{actor: via_claude(user), body: "Mockups look good"})
      {:ok, c2} = Activity.add_comment(card, %{actor: {:user, user.id}, body: "Typed in Hamaca directly"})
      {:ok, c3} = Activity.add_comment(card, %{actor: :agent, body: "Plan drafted"})
      %{c1: c1, c2: c2, c3: c3}
    end

    test "only the via-Claude note carries the tag, and it is still the user's note", %{
      conn: conn,
      board: board,
      ref: ref,
      user: user,
      c1: c1,
      c2: c2,
      c3: c3
    } do
      view = open(conn, board, ref)

      assert has_element?(view, "#timeline-comment-#{c1.id}-via", "VIA CLAUDE")
      refute has_element?(view, "#timeline-comment-#{c2.id}-via")
      refute has_element?(view, "#timeline-comment-#{c3.id}-via")

      assert has_element?(view, ~s|li#timeline-comment-#{c1.id}[data-actor-type="user"]|)
      assert text(view, "#timeline-comment-#{c1.id} .timeline-author") =~ user.name
    end

    test "the tag sits after the author and the timestamp", %{conn: conn, board: board, ref: ref, c1: c1} do
      view = open(conn, board, ref)

      row = view |> element("#timeline-comment-#{c1.id}") |> render()

      author = index!(row, "timeline-author")
      time = index!(row, ~s|class="timeline-time|)
      tag = index!(row, ~s|id="timeline-comment-#{c1.id}-via"|)

      assert author < time
      assert time < tag
    end
  end

  describe "Activity" do
    test "via-Claude rows carry the tag after the phrase; direct and agent rows do not", %{
      conn: conn,
      board: board,
      card: card,
      ref: ref,
      user: user
    } do
      {:ok, created} = Activity.log(card, %{type: :created, actor: via_claude(user)})
      {:ok, commented} = Activity.log(card, %{type: :commented, actor: via_claude(user)})

      {:ok, direct} =
        Activity.log(card, %{type: :status_changed, actor: {:user, user.id}, meta: %{"to" => "working"}})

      {:ok, agent} = Activity.log(card, %{type: :action, actor: :agent, text: "Ran the plan"})

      view = open(conn, board, ref)

      assert has_element?(view, "#timeline-activity-#{created.id}-via", "VIA CLAUDE")
      assert has_element?(view, "#timeline-activity-#{commented.id}-via", "VIA CLAUDE")
      assert has_element?(view, "#timeline-activity-#{direct.id}")
      refute has_element?(view, "#timeline-activity-#{direct.id}-via")
      assert has_element?(view, "#timeline-activity-#{agent.id}")
      refute has_element?(view, "#timeline-activity-#{agent.id}-via")

      row = view |> element("#timeline-activity-#{created.id}") |> render()

      phrase = index!(row, "created this card")
      tag = index!(row, ~s|id="timeline-activity-#{created.id}-via"|)
      time = index!(row, "<time")

      assert phrase < tag
      assert tag < time
    end
  end

  # RE529 task 4, scenarios 12-13 — the grey move pill carries the tag on a white chip.
  describe "the move pill" do
    defp move_entry!(card) do
      [entry] = card |> Activity.list_timeline() |> Enum.filter(&match?(%Schemas.Activity{type: :moved}, &1))
      entry
    end

    defp chip_text(view, entry_id) do
      view
      |> element("#timeline-activity-#{entry_id} .activity-move-chip")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    test "a via-Claude move shows VIA CLAUDE inside the chip, after the stages and before the time", %{
      conn: conn,
      board: board,
      card: card,
      ref: ref,
      user: user
    } do
      backlog = Enum.find(board.stages, &(&1.name == "Backlog"))
      {:ok, _moved} = Cards.move_card(card, backlog, Cards.append_index(), via_claude(user))
      entry = move_entry!(card)

      view = open(conn, board, ref)
      tag = "#timeline-activity-#{entry.id} .activity-move-chip #timeline-activity-#{entry.id}-via"

      assert has_element?(view, tag, "VIA CLAUDE")

      [class] = view |> element(tag) |> render() |> LazyHTML.from_fragment() |> LazyHTML.attribute("class")
      classes = String.split(class)
      assert "bg-base-100" in classes
      assert "whitespace-nowrap" in classes
      assert "shrink-0" in classes
      refute "bg-base-200" in classes

      chip = chip_text(view, entry.id)
      moved = index!(chip, "moved")
      to = index!(chip, "→ Backlog")
      via = index!(chip, "VIA CLAUDE")
      dot = index!(chip, "·")

      assert moved < to
      assert to < via
      assert via < dot
      assert chip =~ ~r/· \S/
    end

    test "a direct move's chip has no via tag", %{conn: conn, board: board, card: card, ref: ref, user: user} do
      backlog = Enum.find(board.stages, &(&1.name == "Backlog"))
      {:ok, _moved} = Cards.move_card(card, backlog, Cards.append_index(), {:user, user.id})
      entry = move_entry!(card)

      view = open(conn, board, ref)

      assert has_element?(view, "#timeline-activity-#{entry.id} .activity-move-chip")
      refute has_element?(view, "#timeline-activity-#{entry.id}-via")
    end
  end

  # RE529 task 4, scenario 14 — the decision rows Claude can now make carry the tag.
  test "approved, rejected and input_answered rows, and the reject note, carry VIA CLAUDE", %{
    conn: conn,
    board: board,
    card: card,
    ref: ref,
    user: user
  } do
    code = Enum.find(board.stages, &(&1.name == "Code"))
    {:ok, review_lane} = Boards.enable_lane(code, :review)

    # Reject from the review sub-lane (back to Code), answer a question, then approve.
    {:ok, card} = Cards.move_card(card, review_lane, Cards.append_index(), {:user, user.id})
    {:ok, card} = Cards.reject(card, "Tighten the copy", via_claude(user))
    {:ok, card} = Cards.answer_input(card, "Use the short one", via_claude(user))
    {:ok, card} = Cards.move_card(card, review_lane, Cards.append_index(), {:user, user.id})
    {:ok, _card} = Cards.approve(card, via_claude(user))

    entries = Activity.list_timeline(card)
    row = fn type -> Enum.find(entries, &match?(%Schemas.Activity{type: ^type}, &1)) end

    note =
      Repo.one!(from(c in Schemas.Comment, where: c.card_id == ^card.id and c.kind == :changes_requested))

    view = open(conn, board, ref)

    for type <- [:approved, :rejected, :input_answered] do
      entry = row.(type)
      assert entry, "expected a #{type} activity row"
      assert has_element?(view, "#timeline-activity-#{entry.id}-via", "VIA CLAUDE")
    end

    # The reject's text note wears FROM REJECTION, then VIA CLAUDE (card mockup 04) — the origin
    # tag stands in for the CHANGES REQUESTED kind tag, which would say the same thing twice.
    assert note.origin == :rejection
    assert has_element?(view, "#timeline-comment-#{note.id}-origin", "FROM REJECTION")
    assert has_element?(view, "#timeline-comment-#{note.id}-via", "VIA CLAUDE")
    refute has_element?(view, "#timeline-comment-#{note.id}", "CHANGES REQUESTED")

    tags = view |> element("#timeline-comment-#{note.id}") |> render()
    {origin_at, _} = :binary.match(tags, "FROM REJECTION")
    {via_at, _} = :binary.match(tags, "VIA CLAUDE")
    assert origin_at < via_at
  end

  # RE529 task 4, scenario 15 — two tags: the origin tag first, then VIA CLAUDE.
  test "an image note from a rejection shows FROM REJECTION before VIA CLAUDE", %{
    conn: conn,
    board: board,
    card: card,
    ref: ref,
    user: user
  } do
    {:ok, img} =
      Attachments.create_attachment(card, %{filename: "shot.png", content_type: "image/png", bytes: "png shot"})

    {:ok, note} =
      Activity.add_comment(card, %{actor: via_claude(user), body: "", image_ids: [img.id], origin: :rejection})

    view = open(conn, board, ref)

    assert has_element?(view, "#timeline-comment-#{note.id}-origin", "FROM REJECTION")
    assert has_element?(view, "#timeline-comment-#{note.id}-via", "VIA CLAUDE")

    html = view |> element("#timeline-comment-#{note.id}") |> render()

    assert index!(html, ~s|id="timeline-comment-#{note.id}-origin"|) <
             index!(html, ~s|id="timeline-comment-#{note.id}-via"|)
  end

  test "a comment Claude posts while the drawer is open arrives tagged in Notes and Activity", %{
    conn: conn,
    board: board,
    card: card,
    ref: ref,
    user: user
  } do
    view = open(conn, board, ref)

    {:ok, comment} = Activity.add_comment_with_entry(card, %{actor: via_claude(user), body: "Live from Claude"})
    [entry] = card |> Activity.list_timeline() |> Enum.filter(&match?(%Schemas.Activity{type: :commented}, &1))

    html = render(view)
    doc = LazyHTML.from_fragment(html)

    assert doc |> LazyHTML.query("#timeline-comment-#{comment.id}-via") |> LazyHTML.text() =~ "VIA CLAUDE"
    assert doc |> LazyHTML.query("#timeline-activity-#{entry.id}-via") |> LazyHTML.text() =~ "VIA CLAUDE"
  end
end
