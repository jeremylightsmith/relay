defmodule HamacaWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use HamacaWeb, :html

  alias Hamaca.Billing
  alias Schemas.Scope

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  # The light/dark logo pair (RE237): only `width` differs between the app top bar (23px)
  # and the docs nav (22px). `dark:` is reliable because the root-layout resolver always
  # sets an explicit `data-theme` before first paint.
  attr :width, :string, required: true

  defp logo(assigns) do
    ~H"""
    <img
      src={~p"/images/logo_light_128.png"}
      width={@width}
      alt={Hamaca.Brand.name()}
      class="dark:hidden"
    />
    <img
      src={~p"/images/logo_dark_128.png"}
      width={@width}
      alt={Hamaca.Brand.name()}
      class="hidden dark:block"
    />
    """
  end

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :wide, :boolean,
    default: false,
    doc: "when true, use the full-width content container (board pages)"

  attr :crumbs, :list,
    default: [],
    doc:
      "the breadcrumb trail rendered before the title (RE334) — build it with " <>
        "`HamacaWeb.BoardCrumbs`; see `CoreComponents.breadcrumbs/1`"

  attr :embed, :boolean,
    default: false,
    doc: "when true, suppress the web top-bar chrome (surface hosted in the native shell)"

  attr :board_bar, :boolean,
    default: false,
    doc:
      "when true, lay the bar out as the board bar (RE497): logo without the wordmark, no " <>
        "divider, no crumbs (`crumbs` is ignored), and a `<:title>` that grows instead of a spacer"

  # No default (RE397): an absent key lets `HamacaWeb.Feedback.url/1` fall back to config;
  # a `default: nil` would always win and hide the item in prod.
  attr :feedback_url, :string,
    doc:
      "the \"Suggest an idea\" URL; omit it to use `RELAY_FEEDBACK_URL` " <>
        "(`HamacaWeb.Feedback`), nil hides the item"

  slot :title, doc: "the bar's title node (editable board name, or a plain span)"
  slot :actions, doc: "the view's contextual right-side controls"
  slot :menu_items, doc: "view-specific entries at the top of the avatar dropdown"
  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :feedback_url, HamacaWeb.Feedback.url(assigns))

    ~H"""
    <header
      :if={!@embed}
      id="top-bar"
      class={[
        if(@board_bar, do: "flex items-center gap-2 sm:gap-3", else: "flex items-center gap-3"),
        "border-b border-base-300 bg-base-100 px-4 sm:px-5"
      ]}
      style="height:53px;"
    >
      <.link
        navigate={~p"/boards"}
        id="top-bar-logo"
        title="All boards"
        class={[
          "flex items-center gap-2",
          @board_bar && "min-h-[44px] min-w-[44px] flex-none justify-center"
        ]}
      >
        <.logo width="23" />
        <span
          :if={!@board_bar}
          class="hidden md:inline text-[15px] font-semibold tracking-[-0.02em]"
        >
          {Hamaca.Brand.name()}
        </span>
      </.link>
      <div
        :if={!@board_bar and (@crumbs != [] or @title != [])}
        id="top-bar-divider"
        style="width:1px;height:18px;background:var(--color-field-border);flex:0 0 auto;"
      >
      </div>
      <.breadcrumbs :if={!@board_bar} crumbs={@crumbs} />
      <div
        id="top-bar-title"
        class={
          if(@board_bar,
            do: "flex min-w-0 flex-1 items-center gap-1",
            else: "flex min-w-0 items-center text-[13px] font-medium"
          )
        }
      >
        {render_slot(@title)}
      </div>
      <span :if={!@board_bar} class="flex-1"></span>
      {render_slot(@actions)}
      <div :if={@current_scope} id="top-bar-account" class="dropdown dropdown-end flex-none">
        <div
          tabindex="0"
          role="button"
          id="user-avatar"
          title={@current_scope.user.email}
          class="flex min-h-[44px] min-w-[44px] items-center justify-center"
        >
          <.avatar
            size={28}
            tint={:role}
            src={@current_scope.user.avatar_url}
            name={@current_scope.user.name}
            email={@current_scope.user.email}
          />
        </div>
        <ul
          tabindex="0"
          id="account-menu"
          class="menu dropdown-content z-50 mt-2 w-60 rounded-box bg-base-100 p-2 shadow"
        >
          {render_slot(@menu_items)}
          <li :if={Billing.enabled?()}>
            <.link navigate={~p"/account/billing"} id="billing-link">
              <.icon name="hero-credit-card" class="size-4" /> Billing
            </.link>
          </li>
          <li>
            <.link navigate={~p"/account/connections"} id="connections-link">
              <.icon name="hero-link" class="size-4" /> Connections
            </.link>
          </li>
          <li :if={Scope.superadmin?(@current_scope)}>
            <.link navigate={~p"/admin"} id="admin-link">
              <.icon name="hero-shield-check" class="size-4" /> Admin
            </.link>
          </li>
          <.notification_settings />
          <li class="menu-title px-2 text-[10px] uppercase tracking-wider">Theme</li>
          <li>
            <div class="pointer-events-auto px-1 py-1 hover:bg-transparent">
              <.theme_toggle />
            </div>
          </li>
          <%= if @feedback_url do %>
            <li class="divider my-1 h-px" aria-hidden="true"></li>
            <li>
              <a href={@feedback_url} target="_blank" rel="noopener" id="suggest-idea-link">
                <.icon name="hero-light-bulb" class="size-4" /> Suggest an idea
                <.icon
                  name="hero-arrow-top-right-on-square"
                  class="ml-auto size-3.5 text-base-content/45"
                />
              </a>
            </li>
            <li class="divider my-1 h-px" aria-hidden="true"></li>
          <% end %>
          <li>
            <.link href={~p"/logout"} method="delete" id="sign-out">
              <.icon name="hero-arrow-right-on-rectangle" class="size-4" /> Sign out
            </.link>
          </li>
        </ul>
      </div>
    </header>

    <%!-- RE393: data-embed scopes the embed-only mobile type scale rules in app.css. --%>
    <main
      data-embed={@embed}
      class={[
        if(@wide, do: "px-0 py-0", else: "px-4 py-20 sm:px-6 lg:px-8")
      ]}
    >
      <div class={[if(@wide, do: "max-w-none", else: "mx-auto max-w-2xl space-y-4")]}>
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />

    <%!-- RE399: browser notifications. HamacaWeb.BrowserNotify pushes "relay:notify" to this hook;
    the JS clones a kind's <template> toast into #browser-notify-toasts. Never in the native shell. --%>
    <%= if @current_scope && !@embed do %>
      <div
        id="browser-notify"
        phx-hook="BrowserNotify"
        data-sound={Hamaca.Push.web_sound_path()}
        hidden
      >
      </div>
      <template :for={kind <- Hamaca.Push.notification_statuses()} id={"browser-notify-toast-#{kind}"}>
        <.notification_toast kind={kind} card_ref="" title="" card_title="" />
      </template>
      <div
        id="browser-notify-toasts"
        phx-update="ignore"
        class="toast toast-top toast-end z-50 flex flex-col gap-2 max-sm:left-0 max-sm:right-0 max-sm:top-[53px] max-sm:w-full"
      >
      </div>
    <% end %>
    """
  end

  @doc """
  The public roadmap shell (RLY-69, `/board/:slug/public`): board name, a "Public
  roadmap" label, the plain-text public URL, and a Sign in button (or the visitor's
  avatar when signed in) — no board-switcher nav, no `embed` handling, no
  `require_authenticated` assumptions. `current_scope` is nil for the majority
  signed-out visitor; here it only decides the sign-in-button-vs-avatar swap. The Sign
  in button `phx-click`s `"open_signin"` on the parent LiveView (`PublicBoardLive`)
  rather than linking straight to OAuth, so it opens the sign-in modal with the
  "browse" reason copy instead of bypassing it. Every public board ends with the support footer
  (RE510): "Powered by", plus "Report a problem" and "Contact support" links into `/support`.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_scope, :map, default: nil
  attr :board_name, :string, required: true
  attr :public_path, :string, required: true, doc: "…/board/:slug/public, shown as plain text"
  slot :inner_block, required: true

  def public_board(assigns) do
    ~H"""
    <div class="min-h-screen bg-base-200">
      <header
        id="public-board-header"
        class="flex items-center gap-3 border-b border-base-300 bg-base-100 px-4 sm:px-6"
        style="height:53px;"
      >
        <span class="truncate text-[15px] font-semibold">{@board_name}</span>
        <span class="badge badge-ghost badge-sm uppercase tracking-wider">Public roadmap</span>
        <span class="hidden truncate font-mono text-xs text-base-content/55 sm:inline">
          {@public_path}
        </span>
        <span class="flex-1"></span>
        <div :if={@current_scope} id="public-board-avatar">
          <.avatar
            size={28}
            tint={:role}
            src={@current_scope.user.avatar_url}
            name={@current_scope.user.name}
            email={@current_scope.user.email}
          />
        </div>
        <button
          :if={!@current_scope}
          type="button"
          phx-click="open_signin"
          id="public-board-sign-in"
          class="btn btn-sm btn-primary"
        >
          Sign in
        </button>
      </header>

      <main class="mx-auto max-w-6xl px-4 py-8 sm:px-6">
        {render_slot(@inner_block)}
      </main>

      <footer id="public-board-footer" class="mt-10 border-t border-base-300 bg-base-100">
        <div class="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-2 px-4 py-4 text-xs text-base-content/55">
          <span>Powered by {Hamaca.Brand.name()}</span>
          <span class="flex gap-4">
            <a id="public-footer-report" href={~p"/support" <> "#reporting"} class="link link-hover">
              Report a problem
            </a>
            <a id="public-footer-contact" href={~p"/support" <> "#contact"} class="link link-hover">
              Contact support
            </a>
          </span>
        </div>
      </footer>

      <.flash_group flash={@flash} />
    </div>
    """
  end

  @doc """
  Public documentation layout: top nav (wordmark → `/`, "/ Docs" eyebrow, "Open the board"
  → `/board`), a left sidebar grouped by section with the active page highlighted, the article
  slot, and an "on this page" TOC rail. Public — never reads `current_scope`. Docs are static
  controller pages, so links use plain `href`. Loads the docs-only `docs.js` bundle (mermaid)
  — deliberately not in `app.js`, so board pages never fetch it.
  """
  attr :sidebar, :list, required: true, doc: "[%{slug, title, section}] in sidebar order"
  attr :sections, :list, required: true, doc: "ordered, de-duplicated section names"
  attr :active_slug, :string, required: true
  attr :default_slug, :string, required: true, doc: "the slug served at bare `/docs`"
  attr :toc, :list, default: [], doc: "[%{level, text, anchor}] for the current page"
  slot :inner_block, required: true

  def docs(assigns) do
    ~H"""
    <div class="docs-shell">
      <script defer phx-track-static type="text/javascript" src={~p"/assets/js/mermaid.min.js"}>
      </script>
      <script defer phx-track-static type="text/javascript" src={~p"/assets/js/docs.js"}>
      </script>
      <header class="docs-nav">
        <a href={~p"/"} class="docs-nav-brand">
          <.logo width="22" />
          <span>{Hamaca.Brand.name()}</span>
        </a>
        <span class="docs-nav-eyebrow">/ Docs</span>
        <a href={~p"/board"} class="docs-nav-cta">Open the board</a>
      </header>

      <div class="docs-body">
        <details class="docs-menu" open>
          <summary class="docs-menu-summary">
            <.icon name="hero-bars-3" class="size-4" /> Menu
          </summary>
          <nav class="docs-sidebar" aria-label="Documentation">
            <div :for={section <- @sections} class="docs-sidebar-section">
              <p class="docs-sidebar-heading">{section}</p>
              <ul>
                <li :for={page <- Enum.filter(@sidebar, &(&1.section == section))}>
                  <a
                    href={docs_link(page, @default_slug)}
                    class={["docs-sidebar-link", page.slug == @active_slug && "is-active"]}
                    aria-current={page.slug == @active_slug && "page"}
                  >
                    {page.title}
                  </a>
                </li>
              </ul>
            </div>
          </nav>
        </details>

        <main class="docs-main">
          <% current = docs_current(@sidebar, @active_slug) %>
          <nav class="docs-breadcrumb" aria-label="Breadcrumb">
            <a href={~p"/docs"}>Docs</a>
            <span class="docs-breadcrumb-sep">/</span>
            <span>{current.section}</span>
            <span class="docs-breadcrumb-sep">/</span>
            <span class="docs-breadcrumb-current">{current.title}</span>
          </nav>
          <p class="docs-eyebrow">{String.upcase(current.section)}</p>

          {render_slot(@inner_block)}

          <% prev = docs_adjacent(@sidebar, @active_slug, -1) %>
          <% next = docs_adjacent(@sidebar, @active_slug, 1) %>
          <nav :if={prev || next} class="docs-pager" aria-label="Page navigation">
            <a
              :if={prev}
              href={docs_link(prev, @default_slug)}
              class="docs-pager-link docs-pager-prev"
            >
              <span class="docs-pager-label">← Previous</span>
              <span class="docs-pager-title">{prev.title}</span>
            </a>
            <a
              :if={next}
              href={docs_link(next, @default_slug)}
              class="docs-pager-link docs-pager-next"
            >
              <span class="docs-pager-label">Next →</span>
              <span class="docs-pager-title">{next.title}</span>
            </a>
          </nav>
        </main>

        <nav :if={@toc != []} class="docs-toc" aria-label="On this page">
          <p class="docs-toc-heading">On this page</p>
          <ul>
            <li :for={item <- @toc} class={["docs-toc-item", "docs-toc-#{item.level}"]}>
              <a href={"##{item.anchor}"}>{item.text}</a>
            </li>
          </ul>
        </nav>
      </div>
    </div>
    """
  end

  # The landing page is reachable at bare `/docs`, so its sidebar and pager links point
  # there rather than at its own slug. Which page that is comes from the controller's
  # `@default_slug` — `@pages_meta` stays the single source.
  defp docs_link(%{slug: slug}, default_slug) when slug == default_slug, do: ~p"/docs"
  defp docs_link(%{slug: slug}, _default_slug), do: ~p"/docs/#{slug}"

  # The active page's own sidebar entry (title + section), for the breadcrumb and eyebrow
  # above the article.
  defp docs_current(sidebar, active_slug), do: Enum.find(sidebar, &(&1.slug == active_slug))

  # The page immediately before/after the active one in sidebar (reading) order, or nil
  # at either end. Powers the "prev / next" pager at the article foot.
  defp docs_adjacent(sidebar, active_slug, offset) do
    case Enum.find_index(sidebar, &(&1.slug == active_slug)) do
      nil -> nil
      index when index + offset < 0 -> nil
      index -> Enum.at(sidebar, index + offset)
    end
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:info}
        title={gettext("%{name} is updating", name: Hamaca.Brand.name())}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Standby — reconnecting…")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:info}
        title={gettext("%{name} is updating", name: Hamaca.Brand.name())}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Standby — reconnecting…")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  The 3-way system / light / dark theme control (RE237).

  The sliding indicator keys off `data-theme-pref` — the user's raw choice — not off
  `data-theme`, which carries the *resolved* theme. Keying it off the resolved theme would
  park the indicator on "light" or "dark" whenever the preference is "system".

  `aria-checked` renders as `"false"` on all three and is synced from `data-theme-pref` by the
  resolver script in `root.html.heex`; the preference lives in localStorage, so the server
  cannot know it.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div
      class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full"
      role="radiogroup"
      aria-label="Theme"
    >
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 left-0 [[data-theme-pref=light]_&]:left-1/3 [[data-theme-pref=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="relative flex p-2 cursor-pointer w-1/3"
        role="radio"
        aria-checked="false"
        aria-label="Use the system theme"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="relative flex p-2 cursor-pointer w-1/3"
        role="radio"
        aria-checked="false"
        aria-label="Use the light theme"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="relative flex p-2 cursor-pointer w-1/3"
        role="radio"
        aria-checked="false"
        aria-label="Use the dark theme"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
