defmodule HamacaWeb.BoardDrawerViaTest do
  @moduledoc """
  RE520 — a note or activity entry a user made through Claude (`via: :claude`) carries a grey
  `VIA CLAUDE` tag in the card drawer; direct and agent entries carry none, and the via entry is
  still the human's (their name, `data-actor-type="user"`).
  """
  use HamacaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Activity
  alias Hamaca.Boards
  alias Hamaca.Cards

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
