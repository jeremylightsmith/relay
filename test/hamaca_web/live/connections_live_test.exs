defmodule HamacaWeb.ConnectionsLiveTest do
  use HamacaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Connections
  alias Hamaca.Repo
  alias HamacaWeb.McpAuth
  alias HamacaWeb.OAuthMetadata
  alias Schemas.OAuthGrant

  @redirect_uri "https://claude.ai/api/mcp/auth_callback"

  setup :register_and_log_in_user

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp squish(text), do: text |> String.split() |> Enum.join(" ")

  defp text_of(view, selector) do
    view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> LazyHTML.text() |> squish()
  end

  defp classes_of(view, selector) do
    [class] = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> LazyHTML.attribute("class")
    String.split(class)
  end

  # A real relaym_ token pair for `user` through register_client → authorize → exchange_code
  # (the minting in mcp_controller_test.exs), plus what a refresh needs.
  defp connect!(user, client \\ nil) do
    client =
      client ||
        elem(Connections.register_client(%{"client_name" => "claude.ai", "redirect_uris" => [@redirect_uri]}), 1)

    verifier = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    challenge = :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)

    {:ok, code} =
      Connections.authorize(user, client, %{redirect_uri: @redirect_uri, code_challenge: challenge, resource: nil})

    {:ok, tokens} =
      Connections.exchange_code(%{
        "code" => code,
        "redirect_uri" => @redirect_uri,
        "client_id" => client.client_id,
        "code_verifier" => verifier
      })

    %{
      client: client,
      client_id: client.client_id,
      token: tokens.access_token,
      refresh_token: tokens.refresh_token,
      grant: Repo.get_by!(OAuthGrant, user_id: user.id, oauth_client_id: client.id)
    }
  end

  defp mcp_ping(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/mcp", Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "ping"}))
  end

  defp grant!(user, client_name, attrs) do
    insert(:oauth_grant, [user: user, oauth_client: build(:oauth_client, client_name: client_name)] ++ attrs)
  end

  describe "the Claude card (scenario 1)" do
    test "shows the absolute MCP URL and the Claude Code command, each with its own Copy", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/account/connections")
      url = OAuthMetadata.resource_url()
      command = "claude mcp add --transport http hamaca " <> url

      assert has_element?(view, "#connections-page")
      assert has_element?(view, "#connections-page h1", "Connections")
      assert has_element?(view, ~s(#connections-mcp-url[value="#{url}"][readonly]))
      assert has_element?(view, ~s(#connections-mcp-url-copy[data-copy-text="#{url}"]))
      assert text_of(view, "#connections-claude-code-command") == command
      assert has_element?(view, ~s(#connections-claude-code-copy[data-copy-text="#{command}"]))
    end

    test "claude_code_command/1 prefixes the Claude Code add command" do
      assert HamacaWeb.ConnectionsLive.claude_code_command("https://x/mcp") ==
               "claude mcp add --transport http hamaca https://x/mcp"
    end
  end

  describe "no connections (scenario 2)" do
    test "shows the dashed empty state and no count, list or revoke note", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert has_element?(view, "#connections-empty.border-dashed.border-base-300")

      assert text_of(view, "#connections-empty") ==
               "No Claude clients yet. Add the URL above to Claude and it will show up here."

      refute has_element?(view, "#connections-count")
      refute has_element?(view, "#connections-list")
      refute has_element?(view, "#connections-revoke-note")
    end
  end

  describe "what Claude can do (scenario 3)" do
    test "renders capabilities/1 for the user's board count", %{conn: conn, user: user} do
      for _ <- 1..3, do: insert(:membership, user: user, email: user.email)

      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert has_element?(view, "#connections-capabilities li.claude-can", "Read all 3 of your boards")

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#connections-capabilities li.claude-can")
             |> Enum.count() ==
               length(Connections.capabilities(3).can)
    end
  end

  # RE529 task 4, scenario 10
  describe "a connection made before the new abilities" do
    test "gets them silently: the new list and copy, no cannot item, no re-consent prompt", %{conn: conn, user: user} do
      grant = insert(:oauth_grant, user: user)

      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert text_of(view, "#connections-page > p") ==
               "Talk to your boards from Claude: ask what's going on, add cards and comments, and clear what's waiting on you."

      doc = view |> render() |> LazyHTML.from_fragment()
      assert doc |> LazyHTML.query("#connections-capabilities li.claude-can") |> Enum.count() == 6

      # The three new rows in card mockup 02's wording, not the consent screen's (mockup 01).
      assert doc
             |> LazyHTML.query("#connections-capabilities li.claude-can")
             |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
             |> Enum.drop(3) == [
               "Approve or reject cards waiting on your review. Claude asks before it rejects, and a rejection needs a note",
               "Answer a card's questions. All the answers go in one reply, so the baton goes back once",
               "Move cards to another stage, after asking you. Never while an agent is working the card"
             ]

      refute has_element?(view, "#connections-cannot")

      assert has_element?(view, "#connection-#{grant.id}")
      assert has_element?(view, "#connection-#{grant.id}-revoke")

      assert text_of(view, "#connections-revoke-note") ==
               "Revoking signs that client out immediately. Its past cards, comments, approvals and answers stay."

      page_text = text_of(view, "#connections-page")
      refute page_text =~ "re-approve"
      refute page_text =~ "Reconnect"
    end
  end

  describe "connected clients (scenario 4)" do
    setup %{user: user} do
      now = now()

      web =
        grant!(user, "claude.ai",
          connected_at: ~U[2026-11-20 10:00:00Z],
          last_used_at: DateTime.add(now, -4 * 60, :second)
        )

      code =
        grant!(user, "Claude Code",
          connected_at: ~U[2026-11-24 10:00:00Z],
          last_used_at: DateTime.add(now, -2 * 86_400, :second)
        )

      others = insert(:oauth_grant, oauth_client: build(:oauth_client, client_name: "Someone else's"))
      revoked = grant!(user, "Revoked client", revoked_at: now)

      %{web: web, code: code, others: others, revoked: revoked}
    end

    test "lists the user's live grants with their connected date and last use", %{conn: conn} = ctx do
      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert text_of(view, "#connections-count") == "2 connections"

      assert view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#connections-list > div") |> Enum.count() ==
               2

      assert text_of(view, "#connection-#{ctx.web.id}-meta") == "Connected Nov 20 · last used 4m ago"
      assert has_element?(view, "#connection-#{ctx.web.id}-meta span.font-medium.text-base-content", "4m ago")
      assert has_element?(view, "#connection-#{ctx.web.id} .hero-globe-alt")

      assert text_of(view, "#connection-#{ctx.code.id}-meta") == "Connected Nov 24 · last used 2d ago"
      refute has_element?(view, "#connection-#{ctx.code.id}-meta .font-medium")
      assert has_element?(view, "#connection-#{ctx.code.id} .hero-command-line")

      refute has_element?(view, "#connection-#{ctx.others.id}")
      refute has_element?(view, "#connection-#{ctx.revoked.id}")

      assert text_of(view, "#connections-revoke-note") ==
               "Revoking signs that client out immediately. Its past cards, comments, approvals and answers stay."
    end
  end

  describe "a nameless, never-used client (scenario 5)" do
    test "reads An application, 1 connection, last used never", %{conn: conn, user: user} do
      grant = grant!(user, nil, last_used_at: nil)

      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert text_of(view, "#connections-count") == "1 connection"
      assert text_of(view, "#connection-#{grant.id} .font-medium") == "An application"
      assert text_of(view, "#connection-#{grant.id}-meta") =~ ~r/last used never$/
      refute has_element?(view, "#connection-#{grant.id}-meta span.font-medium")
    end
  end

  describe "the avatar menu (scenarios 6, 7)" do
    defp account_menu_items(view) do
      view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#account-menu > li") |> Enum.to_list()
    end

    defp index_holding(items, selector) do
      Enum.find_index(items, fn li -> li |> LazyHTML.query(selector) |> Enum.count() > 0 end)
    end

    test "billing disabled: Connections is the menu's first item", %{conn: conn} do
      Process.put(:billing_enabled, false)

      {:ok, view, _html} = live(conn, ~p"/boards")

      assert has_element?(view, ~s(#account-menu li #connections-link[href="/account/connections"]), "Connections")
      assert has_element?(view, "#connections-link .hero-link")
      refute has_element?(view, "#billing-link")
      assert view |> account_menu_items() |> index_holding("#connections-link") == 0
    end

    test "billing enabled: Connections sits directly under Billing", %{conn: conn} do
      Process.put(:billing_enabled, true)

      {:ok, view, _html} = live(conn, ~p"/boards")
      items = account_menu_items(view)
      billing = index_holding(items, "#billing-link")

      assert is_integer(billing)
      assert index_holding(items, "#connections-link") == billing + 1
    end
  end

  describe "the page shell (scenario 8)" do
    test "the Claude mark is the violet sparkles tile and every section is a bordered card", %{conn: conn, user: user} do
      for state <- [:empty, :connected] do
        if state == :connected, do: grant!(user, "claude.ai", last_used_at: nil)

        {:ok, view, _html} = live(conn, ~p"/account/connections")

        assert has_element?(view, "#connections-claude-mark.bg-secondary\\/15.text-secondary .hero-sparkles")

        sections = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#connections-page section")
        assert Enum.count(sections) == 3

        for section <- sections do
          [class] = LazyHTML.attribute(section, "class")
          assert Enum.all?(~w(card border border-base-300 bg-base-100 p-5), &(&1 in String.split(class))), class
        end
      end
    end

    test "the Claude Code command truncates on narrow screens", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/account/connections")
      assert ~w(min-w-0 flex-1 truncate) -- classes_of(view, "#connections-claude-code-command") == []
    end
  end

  describe "revoking a connection (task 3)" do
    # Scenario 1
    test "removes the row, shows the empty state and flashes the client's name", %{conn: conn, user: user} do
      grant = grant!(user, "claude.ai", last_used_at: nil)
      {:ok, view, _html} = live(conn, ~p"/account/connections")

      view |> element("#connection-#{grant.id}-revoke") |> render_click()

      refute has_element?(view, "#connection-#{grant.id}")
      assert has_element?(view, "#connections-empty")
      assert text_of(view, "#flash-info p") == "Signed claude.ai out of Hamaca."
      assert Repo.get!(OAuthGrant, grant.id).revoked_at
    end

    # Scenario 2
    test "each row's Revoke is a ghost error button that asks for a confirm", %{conn: conn, user: user} do
      grant = grant!(user, "claude.ai", last_used_at: nil)
      {:ok, view, _html} = live(conn, ~p"/account/connections")
      selector = "#connection-#{grant.id}-revoke"

      assert ~w(btn btn-ghost btn-xs text-error) -- classes_of(view, selector) == []
      assert text_of(view, selector) == "Revoke"

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(selector)
             |> LazyHTML.attribute("data-confirm") ==
               ["Revoke claude.ai? It will be signed out of Hamaca immediately."]

      assert has_element?(view, "#connection-#{grant.id} > button:last-child#connection-#{grant.id}-revoke")
    end

    # Scenario 3
    test "the revoked client's bearer gets 401 on /mcp and its refresh is invalid_grant", %{conn: conn, user: user} do
      %{grant: grant, token: token, refresh_token: refresh, client_id: client_id} = connect!(user)

      assert mcp_ping(token).status == 200

      {:ok, view, _html} = live(conn, ~p"/account/connections")
      view |> element("#connection-#{grant.id}-revoke") |> render_click()

      # RE529: the revoked connection's 401 says why.
      assert token |> mcp_ping() |> json_response(401) == %{
               "error" => "unauthorized",
               "error_description" => McpAuth.revoked_description()
             }

      assert {:error, :invalid_grant} =
               Connections.refresh(%{"refresh_token" => refresh, "client_id" => client_id})
    end

    # Scenario 4
    test "another user's grant id is refused with a flash and left alone", %{conn: conn} do
      other = insert(:oauth_grant)
      {:ok, view, _html} = live(conn, ~p"/account/connections")

      render_hook(view, "revoke", %{"id" => to_string(other.id)})

      assert text_of(view, "#flash-error p") == "That connection is already gone."
      assert Repo.get!(OAuthGrant, other.id).revoked_at == nil
      assert has_element?(view, "#connections-page")
    end

    # Scenario 5
    test "a non-numeric id is refused with a flash, not a crash", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/account/connections")

      render_hook(view, "revoke", %{"id" => "abc"})

      assert text_of(view, "#flash-error p") == "That connection is already gone."
      assert has_element?(view, "#connections-page")
    end

    # Scenario 6
    test "reconnecting a revoked client brings its row back, connected today", %{conn: conn, user: user} do
      %{client: client, grant: grant} = connect!(user)
      grant |> Ecto.Changeset.change(connected_at: ~U[2026-01-05 10:00:00Z]) |> Repo.update!()
      assert :ok = Connections.revoke_grant(user, grant.id)

      {:ok, view, _html} = live(conn, ~p"/account/connections")
      refute has_element?(view, "#connection-#{grant.id}")

      %{grant: reconnected} = connect!(user, client)
      assert reconnected.id == grant.id

      {:ok, view, _html} = live(conn, ~p"/account/connections")

      assert has_element?(view, "#connection-#{grant.id}")

      assert text_of(view, "#connection-#{grant.id}-meta") =~
               "Connected #{Calendar.strftime(Date.utc_today(), "%b %-d")} ·"
    end
  end
end
