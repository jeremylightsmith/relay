defmodule Hamaca.IdeaSummariesTest do
  use Hamaca.DataCase, async: true

  import Swoosh.TestAssertions

  alias Hamaca.IdeaSummaries
  alias Hamaca.Repo
  alias Schemas.IdeaSummary

  @date ~D[2026-12-22]
  @in_window ~U[2026-12-22 09:00:00Z]

  setup do
    Process.put(:app_url, "https://hamaca.test")

    board = insert(:board, name: "Relay Engineering", key: "RE", public_enabled: true)
    intake = insert(:stage, board: board, name: "Suggested")
    board = board |> Ecto.Changeset.change(public_intake_stage_id: intake.id) |> Repo.update!()

    a = insert(:user, email: "a@example.com", name: "Ana Member")
    b = insert(:user, email: "b@example.com", name: "Ben Member")
    c = insert(:user, email: "dana@ortiz.studio", name: "Dana Ortiz")

    insert(:membership, board: board, user: a, email: a.email)
    insert(:membership, board: board, user: b, email: b.email)

    %{board: board, intake: intake, a: a, b: b, c: c}
  end

  defp idea(ctx, attrs \\ []) do
    insert(:card, Keyword.merge([stage: ctx.intake, posted_by_user_id: ctx.c.id, inserted_at: @in_window], attrs))
  end

  defp summary_for(summaries, user), do: Enum.find(summaries, &(&1.user.id == user.id))

  defp rows, do: Repo.all(from s in IdeaSummary, order_by: s.id)

  describe "send_hour/0 and window/1" do
    test "the window is the 24 hours up to send_hour on the date" do
      assert IdeaSummaries.window(@date) == {~U[2026-12-21 14:00:00Z], ~U[2026-12-22 14:00:00Z]}
      assert IdeaSummaries.send_hour() == 14
    end
  end

  describe "summaries_due/1" do
    test "lists exactly the ideas inside the half-open window, oldest first", ctx do
      first = idea(ctx, title: "First", inserted_at: ~U[2026-12-21 14:00:00Z])
      _late = idea(ctx, title: "Too late", inserted_at: ~U[2026-12-22 14:00:00Z])
      last = idea(ctx, title: "Last", inserted_at: ~U[2026-12-22 13:59:59Z])
      _early = idea(ctx, title: "Too early", inserted_at: ~U[2026-12-21 13:59:59Z])

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert Enum.map(summary.ideas, & &1.card.id) == [first.id, last.id]
    end

    test "leaves out member-created cards (no poster)", ctx do
      public = idea(ctx)
      _member_card = idea(ctx, posted_by_user_id: nil)

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert Enum.map(summary.ideas, & &1.card.id) == [public.id]
    end

    test "builds each idea's ref, poster, votes and board", ctx do
      card = idea(ctx, ref_number: 541)
      insert(:vote, card: card, user: insert(:user))
      insert(:vote, card: card, user: insert(:user))

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert summary.board.id == ctx.board.id
      assert summary.board.public_intake_stage.name == "Suggested"
      assert [%{ref: "RE541", poster: %{email: "dana@ortiz.studio"}, votes: 2, state: :open}] = summary.ideas
    end

    test "marks an archived idea :archived and one moved to another main stage {:moved, name}", ctx do
      backlog = insert(:stage, board: ctx.board, name: "Backlog")
      archived = idea(ctx, title: "Archived one", archived_at: ~U[2026-12-22 10:00:00Z])
      moved = idea(ctx, title: "Moved one", stage: backlog)
      open = idea(ctx, title: "Open one")

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)
      states = Map.new(summary.ideas, &{&1.card.id, &1.state})

      assert states[archived.id] == :archived
      assert states[moved.id] == {:moved, "Backlog"}
      assert states[open.id] == :open

      html = IdeaSummaries.summary_email(ctx.a, summary.board, summary.ideas, @date).html_body
      assert html =~ "since archived"
      assert html =~ "now in Backlog"
      refute html =~ "now in Suggested"
    end

    test "an idea in a sub-lane of the intake stage is still :open", ctx do
      sublane = insert(:stage, board: ctx.board, name: "Suggested:Review", parent_id: ctx.intake.id, type: :review)
      card = idea(ctx, stage: sublane)

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert [%{card: %{id: id}, state: :open}] = summary.ideas
      assert id == card.id
    end

    test "a hard-deleted card is not listed", ctx do
      kept = idea(ctx)
      ctx |> idea() |> Repo.delete!()

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert Enum.map(summary.ideas, & &1.card.id) == [kept.id]
    end

    test "leaves out hidden ideas and those by a suspended or blocked poster", ctx do
      suspended = insert(:user, suspended_at: ~U[2026-12-22 10:00:00Z])
      blocked = insert(:user)
      insert(:board_block, board: ctx.board, user: blocked)

      kept = idea(ctx)
      _hidden = idea(ctx, hidden_at: ~U[2026-12-22 10:00:00Z], hidden_reason: :auto_reports)
      _by_suspended = idea(ctx, posted_by_user_id: suspended.id)
      _by_blocked = idea(ctx, posted_by_user_id: blocked.id)

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

      assert Enum.map(summary.ideas, & &1.card.id) == [kept.id]
    end

    test "leaves an idea a member reported out of that member's summary only", ctx do
      reported = idea(ctx)
      insert(:content_report, card: reported, reporter: ctx.a)

      summaries = IdeaSummaries.summaries_due(@date)

      refute summary_for(summaries, ctx.a)
      assert [%{card: %{id: id}}] = summary_for(summaries, ctx.b).ideas
      assert id == reported.id
    end
  end

  describe "notify_due/1" do
    test "sends and records nothing when the only idea is hidden", ctx do
      idea(ctx, hidden_at: ~U[2026-12-22 10:00:00Z], hidden_reason: :admin)

      assert IdeaSummaries.notify_due(@date) == 0
      assert_no_email_sent()
      assert rows() == []
    end

    test "a member's own idea is left out, and a member left with none gets nothing", ctx do
      idea(ctx, posted_by_user_id: ctx.b.id)

      assert IdeaSummaries.notify_due(@date) == 1

      assert_email_sent(to: "a@example.com", subject: "1 new idea on Relay Engineering")
      refute_email_sent(to: "b@example.com")
      refute Repo.get_by(IdeaSummary, user_id: ctx.b.id)
    end

    test "skips pending invites and members who switched the email off", ctx do
      insert(:membership, board: ctx.board, user: nil, email: "pending@example.com")
      {:ok, false} = Hamaca.Boards.set_idea_summary_email(ctx.b, ctx.board.slug, false)
      idea(ctx)

      assert IdeaSummaries.notify_due(@date) == 1

      assert_email_sent(to: "a@example.com")
      assert_no_email_sent()
      assert [%IdeaSummary{user_id: user_id}] = rows()
      assert user_id == ctx.a.id
    end

    test "sends nothing for a board whose public board is off", ctx do
      ctx.board |> Ecto.Changeset.change(public_enabled: false) |> Repo.update!()
      idea(ctx)

      assert IdeaSummaries.notify_due(@date) == 0
      assert_no_email_sent()
      assert Repo.aggregate(IdeaSummary, :count) == 0
    end

    test "sends nothing on a day with no new public ideas", ctx do
      idea(ctx, inserted_at: ~U[2026-12-20 09:00:00Z])

      assert IdeaSummaries.notify_due(@date) == 0
      assert_no_email_sent()
    end

    test "sends each member's summary at most once per date", ctx do
      {:ok, false} = Hamaca.Boards.set_idea_summary_email(ctx.b, ctx.board.slug, false)
      idea(ctx)

      assert IdeaSummaries.notify_due(@date) == 1
      assert_email_sent(to: "a@example.com")
      assert_no_email_sent()

      assert IdeaSummaries.notify_due(@date) == 0
      assert_no_email_sent()

      assert [%IdeaSummary{idea_count: 1, summary_date: @date}] = rows()
    end

    test "records the summary even while mail is off, sending nothing", ctx do
      Process.put(:mail_enabled, false)
      {:ok, false} = Hamaca.Boards.set_idea_summary_email(ctx.b, ctx.board.slug, false)
      idea(ctx)

      assert IdeaSummaries.notify_due(@date) == 1
      assert Repo.get_by(IdeaSummary, user_id: ctx.a.id, board_id: ctx.board.id, summary_date: @date)
      assert_no_email_sent()
    end

    test "the unique index, not the code, refuses a second identical summary", ctx do
      row = %IdeaSummary{board_id: ctx.board.id, user_id: ctx.a.id, summary_date: @date, idea_count: 1}
      Repo.insert!(row)

      assert_raise Ecto.ConstraintError, ~r/idea_summaries_once/, fn -> Repo.insert(row) end
    end
  end

  describe "summary_email/4" do
    setup ctx do
      first =
        idea(ctx,
          title: "Weekly summary emailed to me",
          public_description: "A short Monday email.",
          inserted_at: ~U[2026-12-22 09:14:00Z],
          ref_number: 541
        )

      for _ <- 1..4, do: insert(:vote, card: first, user: insert(:user))

      second =
        idea(ctx, title: "Let me pin a card", public_description: nil, inserted_at: ~U[2026-12-22 10:40:00Z])

      insert(:vote, card: second, user: insert(:user))

      summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)
      %{summary: summary, email: IdeaSummaries.summary_email(ctx.a, summary.board, summary.ideas, @date)}
    end

    test "the subject and heading count the ideas", %{summary: summary, email: email} = ctx do
      assert email.subject == "2 new ideas on Relay Engineering"
      assert email.html_body =~ "2 new ideas on Relay Engineering"

      one = IdeaSummaries.summary_email(ctx.a, summary.board, Enum.take(summary.ideas, 1), @date)
      assert one.subject == "1 new idea on Relay Engineering"
    end

    test "carries the mockup's copy and each idea's details", %{email: email} do
      html = email.html_body

      for expected <- [
            "HAMACA · DAILY SUMMARY · TUE 22 DEC",
            "People posted these on your public board in the last 24 hours. Each one is a card in",
            "Suggested",
            "Weekly summary emailed to me",
            "A short Monday email.",
            "Dana Ortiz",
            "dana@ortiz.studio",
            "posted 9:14 AM UTC",
            "▲ 4 votes",
            "▲ 1 vote",
            "RE541",
            "No description.",
            "Open card in Hamaca"
          ] do
        assert html =~ expected
      end

      refute html =~ "▲ 1 votes"
    end

    test "links each idea to its card and the footer to the Public board settings", %{summary: summary, email: email} do
      slug = summary.board.slug
      card_url = "https://hamaca.test/board/#{slug}?card=RE541"
      settings_url = "https://hamaca.test/board/#{slug}/settings?section=public"

      assert email.html_body =~ ~s(href="#{card_url}")
      assert email.html_body =~ ~r/href="#{Regex.escape(settings_url)}"[^>]*>Turn off these emails<\/a>/

      assert email.html_body =~
               "You get this because you&#39;re a member of Relay Engineering and its public board is on. " <>
                 "Days with no new ideas send nothing."

      for expected <- [card_url, settings_url, "Weekly summary emailed to me", "Let me pin a card", "posted 9:14 AM UTC"] do
        assert email.text_body =~ expected
      end

      assert email.text_body =~
               "You get this because you're a member of Relay Engineering and its public board is on. " <>
                 "Days with no new ideas send nothing."
    end

    test "comes from the no-reply sender with no Reply-To", %{email: email} do
      assert email.from == {"Hamaca", "no-reply@localhost"}
      assert email.reply_to == nil
      assert [{_, "a@example.com"}] = email.to
      refute Enum.any?(email.headers, fn {name, value} -> String.downcase(name) == "reply-to" and value =~ "dana" end)
    end

    test "drops the intake sentence when the board has no intake stage", %{summary: summary} = ctx do
      board = %{summary.board | public_intake_stage: nil, public_intake_stage_id: nil}
      email = IdeaSummaries.summary_email(ctx.a, board, summary.ideas, @date)

      refute email.html_body =~ "Each one is a card in"
      assert email.html_body =~ "People posted these on your public board in the last 24 hours."
    end
  end

  test "summary_email/4 says so in both bodies when the description is an empty string", ctx do
    idea(ctx, public_description: "")
    summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)
    email = IdeaSummaries.summary_email(ctx.a, summary.board, summary.ideas, @date)

    assert email.text_body =~ "No description."
    assert email.html_body =~ "No description."
  end

  test "summary_email/4 escapes idea text", ctx do
    idea(ctx, title: "<script>alert(1)</script>", public_description: "a & b")
    summary = summary_for(IdeaSummaries.summaries_due(@date), ctx.a)

    html = IdeaSummaries.summary_email(ctx.a, summary.board, summary.ideas, @date).html_body

    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    assert html =~ "a &amp; b"
    refute html =~ "<script>"
  end
end
