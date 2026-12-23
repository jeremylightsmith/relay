defmodule Hamaca.IdeaSummaries do
  @moduledoc """
  The daily email summary of new public-board ideas (RE533).

  An *idea* is a card posted through the public board (`posted_by_user_id` set). Once a day, from
  `send_hour/0` UTC, every resolved member of a board whose public board is on, and whose own
  `board_members.idea_summary_email` switch is on, gets one email listing the ideas other people
  posted in `window/1`, oldest first. A member's own ideas are left out; a day with nothing new
  for a member sends that member nothing.

  Ideas moderation took off the public board are never emailed: hidden ideas, ideas by a suspended
  poster (`Hamaca.Moderation.exclude_hidden_cards/1`) and ideas by a poster the board owner blocked
  (`exclude_blocked_posters/2`). An idea a member reported is left out of that member's own email.
  Archived and moved ideas are still listed, tagged.

  `notify_due/1` (run hourly by `Hamaca.IdeaSummaries.Clock`) sends each summary **at most once
  per member, board and date**: a `Schemas.IdeaSummary` row is inserted (`on_conflict: :nothing`)
  before the email is dispatched through `Hamaca.Mail`, and only an insert that created a row
  sends. The unique index `idea_summaries_once`, not this code, is the guarantee. Rows are
  recorded even while mail is off, so switching a provider on later never sends a backlog.

  Links are built from the `:app_url` config (read through `Hamaca.Config`) — the domain may not
  depend on the web layer.
  """

  use Boundary,
    deps: [Hamaca.Brand, Hamaca.Config, Hamaca.Mail, Hamaca.Moderation, Hamaca.Repo, Hamaca.Votes, Schemas]

  import Ecto.Query
  import Swoosh.Email, except: [from: 2]

  alias Hamaca.Brand
  alias Hamaca.Mail
  alias Hamaca.Moderation
  alias Hamaca.Repo
  alias Hamaca.Votes
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.IdeaSummary
  alias Schemas.Membership
  alias Schemas.User

  require Logger

  @send_hour 14
  @no_description "No description."
  @once_target [:board_id, :user_id, :summary_date]

  # Inline email styles: email clients ignore the app CSS and most cannot read oklch(), so these
  # are the light theme's tokens (assets/css/app.css) as hex, each defined once.
  @surface "#ffffff"
  # --color-base-200
  @canvas "#f8fafd"
  # --color-base-300
  @line "#e2e5e9"
  # --color-base-content, and it mixed into the surface at 85/80/75/65/60/55/50 %
  @ink "#1e252e"
  @ink_85 "#3f454d"
  @ink_80 "#4b5058"
  @ink_75 "#565b62"
  @ink_65 "#6c7177"
  @ink_60 "#787c81"
  @ink_55 "#83878c"
  @ink_50 "#8e9296"
  # --color-primary / --color-primary-content
  @primary "#3284d0"
  @primary_content "#f4f9ff"
  @font "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif"
  @mono "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace"

  @type idea :: %{
          card: Card.t(),
          ref: String.t(),
          poster: User.t(),
          votes: non_neg_integer(),
          state: :open | :archived | {:moved, String.t()}
        }
  @type summary :: %{board: Board.t(), user: User.t(), ideas: [idea, ...]}

  @doc "The UTC hour from which the day's summaries go out."
  @spec send_hour() :: 14
  def send_hour, do: @send_hour

  @doc """
  The ideas a summary for `date` covers: `{from, to}`, the 24 hours up to `send_hour/0` on
  `date`, used as `inserted_at >= from and inserted_at < to`.
  """
  @spec window(Date.t()) :: {DateTime.t(), DateTime.t()}
  def window(%Date{} = date) do
    at = Time.new!(@send_hour, 0, 0)
    {DateTime.new!(Date.add(date, -1), at), DateTime.new!(date, at)}
  end

  @doc """
  Every summary due for `date`: for each board with its public board on and public ideas in
  `window(date)`, one per resolved member with `idea_summary_email` on, each without the member's
  own ideas or any they reported (a member left with none gets no summary). Ideas moderation
  removed from the public board (hidden, or by a suspended or blocked poster) are left out. Ordered by board id, then membership.
  """
  @spec summaries_due(Date.t()) :: [summary]
  def summaries_due(%Date{} = date) do
    window = window(date)
    window |> candidate_boards() |> Enum.flat_map(&board_summaries(&1, window))
  end

  @doc """
  Records and dispatches every summary due for `date`, each at most once per member, board and
  date, and answers how many it newly recorded. Each board is isolated: one failing board is
  logged and never stops the rest, and this never raises into the clock.
  """
  @spec notify_due(Date.t()) :: non_neg_integer()
  def notify_due(%Date{} = date) do
    window = window(date)

    window
    |> candidate_boards_rescued()
    |> Enum.map(&notify_board(&1, window, date))
    |> Enum.sum()
  end

  defp candidate_boards_rescued(window) do
    candidate_boards(window)
  rescue
    error ->
      Logger.error("IdeaSummaries: finding boards failed. " <> Exception.format(:error, error, __STACKTRACE__))
      []
  end

  defp notify_board(board, window, date) do
    board
    |> board_summaries(window)
    |> Enum.count(&record_and_send(&1, date))
  rescue
    error ->
      Logger.error(
        "IdeaSummaries: board #{board.id} was not summarised. " <> Exception.format(:error, error, __STACKTRACE__)
      )

      0
  end

  # Built before the insert, so a summary that cannot be rendered is never recorded as sent.
  # Inserted outside any transaction, so the row has committed before the delivery starts. A
  # conflict answers a row with a nil id: this summary was already sent.
  defp record_and_send(%{board: board, user: user, ideas: ideas}, date) do
    email = summary_email(user, board, ideas, date)
    row = %IdeaSummary{board_id: board.id, user_id: user.id, summary_date: date, idea_count: length(ideas)}

    case Repo.insert(row, on_conflict: :nothing, conflict_target: @once_target) do
      {:ok, %IdeaSummary{id: nil}} ->
        false

      {:ok, %IdeaSummary{}} ->
        Mail.dispatch(fn -> Mail.deliver(email) end)
        true
    end
  end

  defp candidate_boards({from, to}) do
    ideas =
      from c in Card,
        where: c.board_id == parent_as(:board).id and not is_nil(c.posted_by_user_id),
        where: c.inserted_at >= ^from and c.inserted_at < ^to

    Repo.all(
      from(b in Board,
        as: :board,
        where: b.public_enabled == true and exists(ideas),
        order_by: b.id,
        preload: :public_intake_stage
      )
    )
  end

  defp board_summaries(%Board{} = board, window) do
    case board_ideas(board, window) do
      [] ->
        []

      ideas ->
        board
        |> recipients()
        |> Enum.map(&%{board: board, user: &1, ideas: ideas_for(&1, ideas)})
        |> Enum.reject(&(&1.ideas == []))
    end
  end

  defp ideas_for(user, ideas) do
    reported = Moderation.hidden_for_reporter_ids(user, :card)
    Enum.reject(ideas, &(&1.poster.id == user.id or MapSet.member?(reported, &1.card.id)))
  end

  defp board_ideas(board, {from, to}) do
    cards =
      from(c in Card,
        where: c.board_id == ^board.id and not is_nil(c.posted_by_user_id),
        where: c.inserted_at >= ^from and c.inserted_at < ^to,
        order_by: [asc: c.inserted_at, asc: c.id],
        preload: [:posted_by_user, stage: :parent]
      )
      |> Moderation.exclude_hidden_cards()
      |> Moderation.exclude_blocked_posters(board.id)
      |> Repo.all()

    votes = cards |> Enum.map(& &1.id) |> Votes.counts_for_cards()

    Enum.map(cards, fn card ->
      %{
        card: card,
        ref: Card.ref(board, card),
        poster: card.posted_by_user,
        votes: Map.get(votes, card.id, 0),
        state: state(card, board)
      }
    end)
  end

  # Resolved members with the switch on. `board_members` has no unique (board_id, user_id) index,
  # so a user is taken once.
  defp recipients(board) do
    from(m in Membership,
      where: m.board_id == ^board.id and not is_nil(m.user_id) and m.idea_summary_email == true,
      order_by: [asc: m.inserted_at, asc: m.id],
      preload: :user
    )
    |> Repo.all()
    |> Enum.uniq_by(& &1.user_id)
    |> Enum.map(& &1.user)
  end

  # An idea still in the intake stage (or one of its sub-lanes) is :open; with no intake stage
  # there is nothing to compare against, so it is :open too.
  defp state(card, board) do
    top = card.stage.parent || card.stage

    cond do
      Card.archived?(card) -> :archived
      is_nil(board.public_intake_stage_id) or top.id == board.public_intake_stage_id -> :open
      true -> {:moved, top.name}
    end
  end

  @doc "The summary email for `user` of `ideas` posted on `board`, for `date`."
  @spec summary_email(User.t(), Board.t(), [idea], Date.t()) :: Swoosh.Email.t()
  def summary_email(%User{email: address}, %Board{} = board, [_ | _] = ideas, %Date{} = date) do
    copy = copy(board, ideas, date)

    new()
    |> to(address)
    |> Swoosh.Email.from(Mail.noreply_sender())
    |> subject(copy.heading)
    |> text_body(summary_text(copy, ideas, board))
    |> html_body(summary_html(copy, ideas, board))
  end

  defp copy(board, ideas, date) do
    count = length(ideas)

    %{
      kicker: String.upcase("#{Brand.name()} · Daily summary · #{Calendar.strftime(date, "%a %d %b")}"),
      heading: "#{count} new #{if count == 1, do: "idea", else: "ideas"} on #{board.name}",
      intro: "People posted these on your public board in the last 24 hours.",
      intake: board.public_intake_stage && board.public_intake_stage.name,
      footer:
        "You get this because you're a member of #{board.name} and its public board is on. " <>
          "Days with no new ideas send nothing.",
      settings_url: app_url() <> "/board/#{board.slug}/settings?section=public"
    }
  end

  defp app_url, do: Hamaca.Config.get(:app_url)

  defp card_url(board, idea), do: app_url() <> "/board/#{board.slug}?card=#{idea.ref}"

  defp posted_at(idea), do: "posted " <> Calendar.strftime(idea.card.inserted_at, "%-I:%M %p") <> " UTC"

  defp votes(%{votes: 1}), do: "▲ 1 vote"
  defp votes(%{votes: n}), do: "▲ #{n} votes"

  defp poster_name(%User{name: name, email: email}), do: if(name in [nil, ""], do: email, else: name)

  defp description(%{card: %Card{public_description: text}}), do: if(text in [nil, ""], do: nil, else: text)

  defp tag(%{state: :open}), do: nil
  defp tag(%{state: :archived}), do: "since archived"
  defp tag(%{state: {:moved, stage}}), do: "now in #{stage}"

  defp summary_text(copy, ideas, board) do
    intro = if copy.intake, do: copy.intro <> " Each one is a card in #{copy.intake}.", else: copy.intro

    sections =
      Enum.map_join(ideas, "\n\n", fn idea ->
        meta =
          Enum.join(
            Enum.reject(
              [
                "#{poster_name(idea.poster)} · #{idea.poster.email}",
                posted_at(idea),
                votes(idea),
                idea.ref,
                tag(idea)
              ],
              &is_nil/1
            ),
            " · "
          )

        Enum.join(
          [
            idea.card.title,
            description(idea) || @no_description,
            meta,
            "Open card in #{Brand.name()}: #{card_url(board, idea)}"
          ],
          "\n"
        )
      end)

    Enum.join(
      [
        copy.kicker,
        copy.heading,
        intro,
        sections,
        "—",
        copy.footer,
        "Turn off these emails in Settings → Public board: #{copy.settings_url}"
      ],
      "\n\n"
    ) <> "\n"
  end

  defp summary_html(copy, ideas, board) do
    intake =
      if copy.intake,
        do: ~s( Each one is a card in <b style="color: #{@ink_80};">#{escape(copy.intake)}</b>.),
        else: ""

    """
    <div style="margin: 0; padding: 24px 12px; background: #{@canvas}; font-family: #{@font}; color: #{@ink};">
    <div style="max-width: 680px; margin: 0 auto; background: #{@surface}; border: 1px solid #{@line}; border-radius: 12px; overflow: hidden;">
    <div style="padding: 24px 32px 20px; border-bottom: 1px solid #{@canvas};">
    <div style="font-family: #{@mono}; font-size: 10px; font-weight: 600; letter-spacing: 0.05em; color: #{@ink_55};">#{escape(copy.kicker)}</div>
    <h1 style="margin: 8px 0 0; font-size: 20px; font-weight: 600; letter-spacing: -0.01em; color: #{@ink};">#{escape(copy.heading)}</h1>
    <p style="margin: 6px 0 0; font-size: 14px; line-height: 1.5; color: #{@ink_65};">#{escape(copy.intro)}#{intake}</p>
    </div>
    #{Enum.map_join(Enum.with_index(ideas), "\n", fn {idea, i} -> idea_html(idea, i, board) end)}
    <div style="padding: 16px 32px; border-top: 1px solid #{@canvas}; background: #{@canvas}; font-size: 12px; line-height: 1.6; color: #{@ink_60};">
    #{escape(copy.footer)}
    <a href="#{escape(copy.settings_url)}" style="color: #{@ink_80}; text-decoration: underline;">Turn off these emails</a> in Settings → Public board.
    </div>
    </div>
    </div>
    """
  end

  defp idea_html(idea, index, board) do
    divider = if index > 0, do: " border-top: 1px solid #{@canvas};", else: ""

    description =
      case description(idea) do
        nil ->
          ~s(<p style="margin: 6px 0 0; font-size: 14px; line-height: 1.6; font-style: italic; color: #{@ink_50};">#{@no_description}</p>)

        text ->
          ~s(<p style="margin: 6px 0 0; font-size: 14px; line-height: 1.6; color: #{@ink_75};">#{escape(text)}</p>)
      end

    tag =
      case tag(idea) do
        nil ->
          ""

        text ->
          ~s(<span style="display: inline-block; margin-right: 12px; padding: 1px 8px; border-radius: 999px; background: #{@canvas}; border: 1px solid #{@line}; color: #{@ink_65};">#{escape(text)}</span>)
      end

    """
    <div style="padding: 20px 32px;#{divider}">
    <div style="font-size: 16px; font-weight: 600; color: #{@ink};">#{escape(idea.card.title)}</div>
    #{description}
    <div style="margin-top: 12px; font-size: 12px; line-height: 1.8; color: #{@ink_60};">
    <span style="margin-right: 12px; word-break: break-all;"><b style="font-weight: 500; color: #{@ink_85};">#{escape(poster_name(idea.poster))}</b> · #{escape(idea.poster.email)}</span>
    <span style="margin-right: 12px;">#{escape(posted_at(idea))}</span>
    <span style="margin-right: 12px;">#{votes(idea)}</span>
    <span style="margin-right: 12px; font-family: #{@mono}; font-size: 11px;">#{escape(idea.ref)}</span>
    #{tag}
    </div>
    <a href="#{escape(card_url(board, idea))}" style="display: inline-block; margin-top: 16px; padding: 7px 14px; border-radius: 8px; background: #{@primary}; color: #{@primary_content}; font-size: 13px; font-weight: 600; text-decoration: none;">Open card in #{escape(Brand.name())}</a>
    </div>
    """
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
