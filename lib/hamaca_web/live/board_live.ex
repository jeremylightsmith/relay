defmodule HamacaWeb.BoardLive do
  @moduledoc """
  The authenticated home (`/board`): the user's board rendered as stage
  columns grouped under category bands (Unstarted → In progress →
  Complete). Cards live in one LiveView stream per stage; each column's
  composer creates cards via `Hamaca.Cards` (MMF 03).

  MMF 04 adds the URL-driven card detail drawer ("?card=<ref>", handled
  in handle_params/3) rendered via HamacaWeb.CoreComponents.card_drawer/1.

  MMF 05 makes cards movable: the BoardDnD drag-and-drop hook and the drawer's "Move to…"
  menu both push a "move_card" event; the server persists via Cards.move_card/3, resets the
  affected stage streams, and keeps the lane counts in sync.

  MMF 18 makes the board realtime: mount subscribes to `Hamaca.Events` for this
  board, and handle_info/2 applies the broadcast domain events (card_upserted,
  card_moved, timeline_appended, stages_changed) idempotently to the streams,
  counts, and open drawer — whether the change came from another browser
  session or from the REST API.

  RE264 adds the story map as a `:story_map` live_action at `/board/:slug/story-map` —
  the backbone × releases grid rendered by `HamacaWeb.StoryMapComponents` over
  `HamacaWeb.StoryMapGrid`'s pure view model. It is an action on THIS LiveView rather than
  its own, because clicking a card must open the full card drawer in place, and the drawer's
  ~50 assigns and ~40 event handlers live here. The grid itself is fully isolated in those
  two modules; this LiveView grows only by its mount assigns, one render branch, the
  action-derived patch targets (`board_path/1` / `card_path/2`) and `refresh_story_map/1`.

  RE263 adds the map's three create affordances. One assign, `:story_map_draft`
  (`nil | :activity | :release | {:step, activity_id}`), holds at most one open inline draft
  anywhere on the page, with `:story_map_draft_name` carrying its text; both are deliberately
  untouched by `refresh_story_map/1`, so a realtime refresh from another tab never eats what
  you are typing. Creates append via `Hamaca.StoryMap.next_position/1` and let the resulting
  `{:story_map_changed, board_id}` broadcast do the refetch — the creating tab included.

  RE260 adds the map's two view-only chrome controls: `:story_map_zoom` (`:map` | `:compact` |
  `:full`, defaulting to `:compact`) and `:story_map_hide_steps`. Both are keys of the
  board-wide shared view alongside `:story_map_tray_open` (RE257) — **not** per-socket assigns:
  they change the grid's geometry, which is the coordinate space RE257's raw-pixel cursors are
  measured in, so viewers who disagree see each other's cursor over the wrong card.
  `:story_map_hide_steps` is the sixth argument to `StoryMapGrid.build/7`; `:story_map_zoom`
  reaches only the renderer. Opening a `{:step, _}` draft turns Hide steps off (through
  `merge_view/2`, which now also drops the activity from `collapsed` and clears a focus that is
  elsewhere), because a new step column has nowhere to render while the activity is merged.

  RE262 makes it writable: `"assign_card"` / `"unassign_card"` come from the `StoryMapDnD`
  hook rooted on `#story-map`, and both re-render through the `{:card_upserted, _}` echo rather
  than touching story-map assigns directly; `"compose_cell"` / `"cancel_compose_cell"` /
  `"create_card_in_cell"` drive the per-cell inline composer, whose open cell is
  `:story_map_compose` and whose form is the board's own `:compose_form`.

  RE261 makes the structure editable: `:story_map_edit` / `:story_map_edit_name` are the rename
  pair, mirroring the draft pair exactly (one open rename page-wide, untouched by
  `refresh_story_map/1`, mutually exclusive with the draft). `"story_map_delete"` refuses a
  structure that still holds cards — the ✕ is already `disabled` in that state, so the flash is
  defence in depth. Every new event joins the `read_only?` guard list.

  RE257 makes the map multi-user. `:presence_people` is `Hamaca.Presence`'s roster (empty
  anywhere but the map, re-derived on every `"presence_diff"`), rendered by
  `StoryMapComponents.presence_stack/1` in the `<:actions>` slot. `:story_map_tray_open`,
  `:story_map_zoom` and `:story_map_hide_steps` are no longer private socket assigns: they are
  the board-wide shared view (`Hamaca.StoryMap.view/1` plus `merge_view/2`, the one writer that
  `put_view/3`, `toggle_view/2` and `toggle_view_member/4` all compose), so a
  toggle writes and re-renders from the write's own broadcast — the clicker included, one path,
  no optimistic local assign, and `assign_story_map_view/2` is the one place they are assigned.
  Every flip goes through `toggle_view/2` so it is computed on the committed row rather than the
  render-lagged assign. Tracking happens only for `live_action == :story_map`; untracking is the
  LiveView's exit.

  Cursors never touch assigns: `"cursor_moved"` is floored per socket (`@cursor_floor_ms`) and
  relayed on `Hamaca.Presence`'s cursor topic, and every receiver forwards it to its own client
  with `push_event/3`, which sends no template diff. The `StoryMapCursors` hook owns
  `#story-map-cursor-layer` (`phx-update="ignore"`), so the server holds no cursor state at all.

  RE259 adds the filter bar and the two view-narrowing controls. Four more keys of the same
  board-wide shared view — `:story_map_owner_filter`, `:story_map_needs_filter`,
  `:story_map_collapsed`, `:story_map_focus` — assigned in the same one place
  (`assign_story_map_view/2`) and written by the same event pattern — seven handlers, counting
  RE276's `hide_complete` below: parse the wire value,
  write through `Hamaca.StoryMap`, re-render from that write's own broadcast. **Filtering is a
  pre-pass**: `story_map_grid/1` (shared by the viewport and RE502's selection handlers) narrows
  the card list with `HamacaWeb.StoryMapSelection.visible_cards/5` and builds the grid from the
  result, so no placement
  rule in `StoryMapGrid` knows filtering exists, `grid.total` is the visible count and
  `length(@story_map_cards)` is the total. Collapse and focus reach the grid as one MapSet via
  `StoryMapGrid.collapsed_set/3` — focus IS a collapse of everything else, and that rule lives
  in the grid, not here. Opening a step draft now expands its activity (dropping it from
  `collapsed` and clearing a focus that is elsewhere) in the same `merge_view/2` that turns
  Hide steps off, because `＋ Add step` must never open an input the user cannot see.

  RE276 adds an eighth key, `:story_map_hide_complete`, and it is the first defaulting to ON:
  the map opens showing only incomplete cards. `HamacaWeb.StoryMapSelection.visible_cards/5`
  turns it into the `hidden_stage_ids` set the pre-pass excludes —
  `Hamaca.Boards.top_level_done_stage_ids/1` when on, empty when off — so the meaning of
  "complete" lives in that one definition and
  `StoryMapFilter` stays a pure set-exclusion. It is deliberately NOT `Cards.done?/2` (the
  terminal stage's `:ready` cards, which drives the card face's strikethrough); the two answer
  different questions and are not merged. The tray narrows for free, because `grid.unmapped`
  comes out of the same filtered list. `:story_map_filter_active` is
  `Hamaca.StoryMap.filters_active?/1` over the same view map — filters differ from the board's
  DEFAULTS — assigned in `assign_story_map_view/2` and passed down as an attr, and `Clear`
  merges `Map.take(view_defaults(), filter_keys())` rather than re-typing which keys are
  filters. RE351 pipes the grid through `StoryMapGrid.apply_completion/6` in
  `story_map_grid/1` — over the UNFILTERED cards and the same done-stage set — so a release
  whose cards are all done is marked complete, and leaves the grid while Hide complete is on.

  RE443 adds the setup wizard for a board created from a template: `:setup` is
  `Hamaca.Setup.checklist/1` (nil for a board without one), rendered by `HamacaWeb.SetupComponents`
  as the docked-left panel and top-bar chip at ≥45rem and as a read-only checklist in place of the
  columns below it. `{:setup_changed, _}` re-reads only the checklist. The shown-once step-3 key
  lives only in `:setup_token`, never persisted, broadcast or put in the URL.

  RE505: the panel's ⟨ (`"setup_minimize"`) hides setup for everyone — `Hamaca.Setup.hide/1`,
  persisted and delivered to every open view by `{:setup_changed, _}` — and ⋯ Setup
  (`"setup_open"`) brings it back with `Hamaca.Setup.reopen/1`. A hidden unfinished setup keeps
  the ⋯ Setup item (a grey `hidden · n of 7` chip) and gives phones the columns and pager back.
  Only connect mode keeps the per-socket `:setup_minimized`, reset on entering and leaving it.

  RE455: the key stays on screen until "I've saved it — next" (`"setup_key_saved"`,
  `Hamaca.Setup.key_saved/1` on the board or the connect's machine) finishes step 3 and drops
  `:setup_token`; "Lost it? Mint a new key" is `"setup_mint_key"` again, which reopens step 3 while
  the key is saved but unconfirmed.

  RE446 adds connect a machine: `?setup=connect` (read in `handle_params/3`, beside any `?card=`)
  puts the panel in connect mode, showing this member's `Hamaca.Setup.connect_checklist/2` in
  `:setup_connect` whatever the board's own `closed?`, with the board's chip and callout hidden.
  Mounting mints nothing; the first "Mint my key" (`"setup_mint_key"`) calls
  `Hamaca.Setup.connect_machine/2`, later ones `Hamaca.Setup.remint_key/2` on that machine. Close
  setup there only patches back to the board.

  RE456: a finished step can be peeked at. `:setup_peeks` is this socket's set of open top-level
  step ids (never persisted or broadcast; reset when the panel switches mode), toggled by
  `"setup_toggle_peek"`. Step 2's peek switches the default LLM (`"setup_switch_llm"`,
  `Hamaca.Setup.switch_llm/3`) and step 3's re-mints the key in place; the shown-once key then
  survives `{:setup_changed, _}` while step 3's peek is open, and closing that peek drops it.

  RE471: the owner's read-only-on-Free banner offers **Make this the editable one…**
  (`"open_make_editable"`), which opens `HamacaWeb.FreeBoardComponents.make_editable_confirm/1`
  (`@make_editable_confirm?`). Cancel sends `"cancel_make_editable"`; the confirm sends
  `"confirm_make_editable"` (`%{"board-id" => id}`), which — for the owner only, and only for this
  board — calls `Hamaca.Billing.choose_free_board/2`. Its `{:billing_changed, _}` broadcast flips
  every open session of the owner's boards; a member never sees the switch and a forged confirm
  from one does nothing.

  RE502 — the story map's multi-select. `:story_map_selection` is a `MapSet` of card ids and
  `:story_map_bulk_menu` the bulk bar's open menu (`StoryMapComponents.bulk_menus/0`, or nil).
  Both are per-socket view state — never persisted or broadcast — and every rule about them is
  `HamacaWeb.StoryMapSelection`'s. The selection only holds visible, placed cards: it is pruned
  against `story_map_grid/1`'s visible set whenever the cards (`refresh_story_map/1`) or the
  shared view (`assign_story_map_view/2`) change. A read-only board has no selection at all.
  Esc is layered: the bar's Esc binding renders only while the drawer is closed, and means Keep
  while the batched confirm is open, then closes an open menu, and only then clears the
  selection.

  The bulk bar's Stage / Release / Step menus are `HamacaWeb.StagePickerComponents.stage_picker/1`
  panels filtered by `:story_map_bulk_filter` (reset whenever the menu opens, closes or
  changes). A Stage move is silent — no WIP warning, no AI-stage confirm — unless runs would
  strand, in which case `:pending_bulk_move` holds the intent for the batched RLY-217 confirm
  (`#bulk-move-modal`): cancel the runs and move all, move the others only, or keep. Every move
  writes through the per-card domain paths, whose broadcasts refresh this socket too, and the
  selection is kept afterwards.
  """

  use HamacaWeb, :live_view

  alias Hamaca.Accounts
  alias Hamaca.Activity
  alias Hamaca.AgentLog
  alias Hamaca.Attachments
  alias Hamaca.Billing
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Cards.DoneWeeks
  alias Hamaca.Events
  alias Hamaca.Flows
  alias Hamaca.Members
  alias Hamaca.Moderation
  alias Hamaca.Presence
  alias Hamaca.Runs
  alias Hamaca.Setup
  alias Hamaca.StoryMap
  alias Hamaca.Talk
  alias Hamaca.Votes
  alias HamacaWeb.BlockFlow
  alias HamacaWeb.BoardBarComponents
  alias HamacaWeb.BoardCrumbs
  alias HamacaWeb.CardMedia
  alias HamacaWeb.ChangesetErrors
  alias HamacaWeb.FlowShapeComponents
  alias HamacaWeb.FreeBoardComponents
  alias HamacaWeb.NativeCardNav
  alias HamacaWeb.ReportFlow
  alias HamacaWeb.RunComponents
  alias HamacaWeb.SetupComponents
  alias HamacaWeb.StagePickerComponents
  alias HamacaWeb.StoryMapComponents
  alias HamacaWeb.StoryMapFilter
  alias HamacaWeb.StoryMapGrid
  alias HamacaWeb.StoryMapSelection
  alias Schemas.Attachment
  alias Schemas.Board
  alias Schemas.BoardSetupStep
  alias Schemas.Card
  alias Schemas.Comment
  alias Schemas.Run
  alias Schemas.SetupMachine
  alias Schemas.Stage
  alias Schemas.TalkEvent
  alias Schemas.TalkSession
  alias Schemas.TalkTurn

  require Logger

  @category_order Stage.categories()

  # RLY-112: nothing broadcasts when a card GOES QUIET — that is exactly what staleness
  # is. Without this clock a card never goes amber until something unrelated re-renders it.
  @health_tick_ms to_timeout(second: 30)

  # RLY-204: coalesce a burst of run events per socket into ONE scoped refetch. A board that
  # gets N run events for a card in this window does one flush, not N whole-board refetches.
  # Mirrors Hamaca.Runs.Scheduler.Server's Process.send_after + pending debounce.
  @run_flush_debounce_ms 150

  # RE257 — the per-socket floor on relayed cursor frames. The StoryMapCursors hook already
  # throttles to <=20/s; this is the guard against a client that does not, so a hostile tab
  # cannot flood the board's cursor topic.
  @cursor_floor_ms 40

  # RLY-112: bounds ONE render (distinct from Pruner's storage retention). The artboard
  # rules a filter/expand toggle out of v1, so without this a card mid-run would try to
  # paint thousands of :action rows into the drawer. 200 covers the readable recent history.
  @activity_render_limit 200

  # RE198 — how many search rows the header popover shows before it says "keep typing". A
  # popover, not a page: eight rows is what fits without becoming a second board.
  @search_result_limit 8

  # The flash when a setup action lands after the checklist moved on (another tab, the runner).
  @setup_moved_on "Setup has moved on since this page loaded. Try again from the current step."

  # RE362 — the drawer's multiline markdown editors whose unsaved text is kept as a draft, each
  # mapped to its {editing flag, form} assigns. The ONE definition of the drafted-field set:
  # every draft helper reads it, nothing re-types these five names.
  @draftable_fields %{
    description: {:editing_description, :description_form},
    acceptance_criteria: {:editing_acceptance_criteria, :acceptance_criteria_form},
    spec: {:editing_spec, :spec_form},
    plan: {:editing_plan, :plan_form},
    public_description: {:editing_public_desc, :public_desc_form}
  }

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      wide
      board_bar={!viewer_open?(assigns)}
      crumbs={top_bar_crumbs(assigns)}
      embed={@embed}
    >
      <:title>
        <%!-- RE380 / RE390 — viewer mode: `Boards / <board> / <card title> / Mockups` (or
        Screenshots), and none of the board's own title or actions (the board stays mounted under
        the overlay). Otherwise RE497's board bar: name ▾ (the switcher) and the view switch. --%>
        <span :if={viewer_open?(assigns)} id="mockup-viewer-title" class="truncate">
          {viewer_label(@viewer.section)}
        </span>
        <BoardBarComponents.board_bar_title
          :if={!viewer_open?(assigns)}
          board={@board}
          user={@current_scope.user}
          active_view={active_view(@live_action)}
        />
      </:title>
      <:actions :if={!viewer_open?(assigns)}>
        <StoryMapComponents.presence_stack
          :if={@live_action == :story_map}
          people={@presence_people}
          current_user_id={@current_scope.user.id}
        />
        <.card_search
          query={@search_query}
          results={@search_results}
          limit={@search_result_limit}
          class={if(@live_action == :story_map, do: "hidden xl:block", else: "hidden lg:block")}
        />
        <button
          :if={@stalled_count > 0 and not @read_only?}
          type="button"
          id="restart-stalled-button"
          phx-click="open_stalled"
          class="btn btn-warning btn-sm min-h-[44px]"
          aria-label={"Review #{@stalled_count} stalled cards"}
        >
          <.icon name="hero-arrow-path" class="size-4" />
          <span class="hidden sm:inline">Restart stalled</span>
          <span class="badge badge-sm badge-neutral">{@stalled_count}</span>
        </button>
        <%!-- RE497 — Agent log, Board settings and the setup chip (RE443: `Setup · <position>
            of 7`; RE505: `hidden · <position> of 7` while an unfinished setup is hidden, gone once
            a finished one is closed) live in ⋯ now. --%>
        <BoardBarComponents.board_more_menu
          board_slug={@board.slug}
          active_view={active_view(@live_action)}
          show_logs={true}
          logs_open={@logs_open}
          settings_path={if(not @plan_read_only?, do: ~p"/board/#{@board.slug}/settings")}
          setup={
            if(
              @live_action not in [:card, :story_map] and setup_menu_item?(@setup) and
                not @setup_connect_mode,
              do: @setup
            )
          }
        />
      </:actions>
      <:menu_items>
        <li>
          <button type="button" id="archived-cards-menu-item" phx-click="open_archived">
            <.icon name="hero-archive-box" class="size-4" />
            <span class="flex-1">Archived cards</span>
            <span class="font-mono text-xs text-base-content/65">{@archived_count}</span>
          </button>
        </li>
      </:menu_items>
      <div
        :if={@live_action not in [:card, :story_map]}
        id="board-viewport"
        class={[
          "flex min-h-0 flex-col",
          if(@embed, do: "h-dvh", else: "h-[calc(100dvh_-_53px)]")
        ]}
      >
        <%!-- RE443 — below 45rem an unfinished setup checklist replaces the columns, read-only. --%>
        <SetupComponents.setup_mobile
          :if={setup_unfinished?(@setup)}
          id="setup-mobile"
          checklist={@setup}
          class="min-h-0 flex-1 overflow-y-auto bg-base-200 drawer:hidden"
        />
        <%!-- RE443 — the setup wizard docks left of the board (≥45rem); #board is untouched.
            RE446 — the payoff callout is positioned against this row, outside every stream. --%>
        <div
          id="board-row"
          class={[
            "relative flex min-h-0",
            if(setup_unfinished?(@setup), do: "drawer:flex-1", else: "flex-1")
          ]}
        >
          <SetupComponents.setup_callout
            :if={setup_callout?(assigns)}
            id="setup-callout"
            callout={@setup.callout}
          />
          <SetupComponents.setup_panel
            :if={setup_panel_checklist(assigns) && not @setup_minimized}
            id="setup-panel"
            class="hidden drawer:flex"
            checklist={setup_panel_checklist(assigns)}
            user_name={if(@setup_connect_mode, do: user_name(@current_scope.user))}
            board_name={@board.name}
            board_slug={@board.slug}
            hide_explanations={@setup_hide_explanations}
            token={@setup_token}
            install_command={@setup_install_command}
            selected_llm={@setup_llm_selected}
            peeks={@setup_peeks}
          />
          <div id="board" phx-hook="BoardDnD" class="flex min-h-0 min-w-0 flex-1 flex-col">
            <div
              :if={@read_only?}
              id="read-only-banner"
              class="mx-4 mb-2 mt-2 flex items-center gap-3 rounded-lg px-4 py-2.5 text-sm sm:mx-5 action-group"
              style="background:color-mix(in oklab, var(--color-warning) 10%, var(--color-base-100));border:1px solid color-mix(in oklab, var(--color-warning) 50%, var(--color-base-100));color:color-mix(in oklab, var(--color-warning) 35%, var(--color-base-content));"
            >
              <%= cond do %>
                <% @billing_notice == :paused and @board_owner? -> %>
                  <.icon name="hero-credit-card" class="size-4" />
                  <span class="flex-1">
                    <b>Your plan is paused, so this board is read-only.</b>
                    Nothing's been deleted. Pay to pick up where you left off.
                  </span>
                  <.link
                    :if={not @embed}
                    navigate={~p"/account/billing"}
                    id="billing-paused-update-card"
                    class="btn btn-warning btn-sm"
                  >
                    Update card
                  </.link>
                <% @billing_notice == :paused -> %>
                  <.icon name="hero-credit-card" class="size-4" />
                  <span class="flex-1">This board's owner's plan is paused.</span>
                <% match?({:free_read_only, _}, @billing_notice) and @board_owner? -> %>
                  <.icon name="hero-lock-closed" class="size-4" />
                  <span id="billing-free-read-only-owner" class="flex-1">
                    <b>This board is read-only on Free.</b>
                    {elem(@billing_notice, 1)} is your editable board. Nothing's been deleted.
                  </span>
                  <%!-- RE471 — the switch shows embedded too (it sells nothing); only Upgrade hides. --%>
                  <div class="flex gap-2">
                    <button
                      type="button"
                      id="billing-free-make-editable"
                      phx-click="open_make_editable"
                      class="btn btn-sm"
                    >
                      Make this the editable one…
                    </button>
                    <.link
                      :if={not @embed}
                      navigate={~p"/account/billing"}
                      id="billing-free-upgrade"
                      class="btn btn-warning btn-sm"
                    >
                      Upgrade
                    </.link>
                  </div>
                <% match?({:free_read_only, _}, @billing_notice) -> %>
                  <.icon name="hero-lock-closed" class="size-4" />
                  <span id="billing-free-read-only-member" class="flex-1">
                    This board is read-only. Its owner is on the Free plan.
                  </span>
                <% true -> %>
                  <.icon name="hero-archive-box" class="size-4" />
                  <span class="flex-1">This board is archived and read-only.</span>
                  <.button
                    type="button"
                    id="restore-board-button"
                    phx-click="restore_board"
                    class="btn btn-sm"
                    pending="Restoring…"
                  >
                    Restore
                  </.button>
              <% end %>
            </div>
            <%!-- RE460 — past due: the board stays editable; only its owner is told to pay. Embedded in
                 the native app (RE466) there is no Update card: the app sells nothing. --%>
            <div
              :if={@billing_notice == :past_due and @board_owner?}
              id="billing-past-due-banner"
              class="mx-4 mb-2 mt-2 flex flex-wrap items-center gap-3 rounded-lg px-4 py-2.5 text-sm sm:mx-5"
              style="background:color-mix(in oklab, var(--color-warning) 10%, var(--color-base-100));border:1px solid color-mix(in oklab, var(--color-warning) 50%, var(--color-base-100));color:color-mix(in oklab, var(--color-warning) 35%, var(--color-base-content));"
            >
              <span class="flex-1">
                Your card was declined. Update it today to keep your boards editable.
              </span>
              <.link
                :if={not @embed}
                navigate={~p"/account/billing"}
                id="billing-past-due-update-card"
                class="btn btn-sm"
              >
                Update card
              </.link>
            </div>
            <RunComponents.stopped_work_banner
              :if={@stopped_work}
              id="stopped-work-banner"
              verdict={@stopped_work}
              runners_path={~p"/board/#{@board.slug}/runners"}
              class="mx-4 mb-2 mt-2 sm:mx-5"
            />
            <%!-- RE432 — one amber banner per flow paused by a broken board shape. --%>
            <div :if={@paused_flows != []} class="mx-4 mb-2 mt-2 sm:mx-5">
              <FlowShapeComponents.paused_flow_banners
                id="paused-flow-banners"
                flows={@paused_flows}
                slug={@board.slug}
                editor?={not @read_only?}
              />
            </div>
            <%!-- RLY-94 · BOARD-01 — phone-width pager nav: compact header + stage chip
                strip. Hidden at ≥45rem; the BoardPager hook owns the data-active
                highlight and chip-tap scrolling (see assets/js/hooks/board_pager.js). --%>
            <nav
              id="board-pager-nav"
              phx-hook="BoardPager"
              class={["board-pager-nav drawer:hidden", setup_unfinished?(@setup) && "hidden"]}
              aria-label="Stages"
            >
              <%!-- RLY-95 · BOARD-01 — plain web: ‹ back · board name (the ‹ is the route
                  back to /boards; ?from= drives the CURRENT badge). RE376: embedded, the
                  native shell owns board switching, so the name becomes the switcher
                  title instead. --%>
              <div id="board-pager-header" class="board-pager-header">
                <%!-- RE376 · BOARD-01 — embedded, the board name is the switcher: the BoardPager
                    hook bridges a tap to the native shell (relayOpenBoardSwitcher), which
                    opens the native "Switch board" sheet. Plain web keeps ‹ + title. --%>
                <button
                  :if={@embed}
                  type="button"
                  id="board-switch-board"
                  class="board-pager-switch"
                  aria-label="Switch board"
                  data-board={@board.slug}
                >
                  <span class="board-pager-title">{@board.name}</span>
                  <.icon
                    name="hero-chevron-down"
                    class="board-pager-caret size-6 text-base-content/45"
                  />
                </button>
                <.link
                  :if={not @embed}
                  id="board-pager-back"
                  navigate={~p"/boards?from=#{@board.slug}"}
                  class="board-pager-back"
                  aria-label="All boards"
                >
                  ‹
                </.link>
                <span :if={not @embed} class="board-pager-title">{@board.name}</span>
                <%!-- RLY-126 · BOARD-04 — embed-only: opens the NATIVE New-card sheet via the
                    BoardPager hook's relayCreateCard bridge. Plain web has no native handler,
                    so the button does not render outside embed mode. --%>
                <button
                  :if={@embed}
                  type="button"
                  id="board-create-card"
                  class="board-pager-create btn btn-primary btn-circle size-11 min-h-11"
                  aria-label="New card"
                  data-board={@board.slug}
                  data-stages={Jason.encode!(for stage <- flat_stages(@stage_groups), do: stage.name)}
                >
                  <.icon name="hero-plus" class="size-6" />
                </button>
              </div>
              <div class="board-pager-chips">
                <button
                  :for={
                    {stage, collapsed?} <-
                      pager_chips(
                        @stage_groups,
                        @stage_counts,
                        @sublanes_by_parent,
                        @force_open,
                        @stage_force_closed
                      )
                  }
                  type="button"
                  id={"stage-chip-#{stage.id}"}
                  class="board-pager-chip"
                  data-chip-stage-id={stage.id}
                  data-stage-name={stage.name}
                  data-sublane-ids={
                    @sublanes_by_parent |> Map.get(stage.id, []) |> Enum.map_join(",", & &1.id)
                  }
                  data-ai={to_string(Map.has_key?(@stage_flows, stage.id))}
                  data-collapsed={to_string(collapsed?)}
                >
                  <span :if={collapsed?} class="board-pager-chip-caret" aria-hidden="true">▸</span>
                  <span class="board-pager-chip-dot"></span>
                  {stage.name}
                  <span class="board-pager-chip-count">
                    {total_count(stage, @stage_counts, @sublanes_by_parent)}
                  </span>
                </button>
              </div>
              <span class="board-pager-fade" aria-hidden="true"></span>
            </nav>
            <%!-- RE443 — while setup is unfinished the columns hide below 45rem (`hidden
                drawer:flex`), so `display` moves off the inline style, which would beat `hidden`. --%>
            <div
              id="board-bands"
              class={[
                "drawer:min-w-0 drawer:w-auto drawer:overflow-x-auto drawer:overflow-y-hidden drawer:[-webkit-overflow-scrolling:touch] drawer:[overscroll-behavior-x:contain]",
                setup_unfinished?(@setup) && "hidden drawer:flex"
              ]}
              style={board_bands_style(@setup)}
            >
              <section
                :for={{category, stages} <- @stage_groups}
                id={"category-#{category}"}
                style="display:flex;flex-direction:column;gap:9px;flex:0 0 auto;"
              >
                <div
                  class="category-band-header"
                  style="display:flex;align-items:center;gap:8px;padding:0 4px;height:20px;flex:0 0 auto;"
                >
                  <.category_dot category={category} />
                  <h2
                    class="category-band"
                    style="font-size:10.5px;font-weight:600;letter-spacing:0.09em;text-transform:uppercase;font-family:var(--font-mono);color:color-mix(in oklab, var(--color-base-content) 65%, transparent);margin:0;"
                  >
                    {category_label(category)}
                  </h2>
                  <span style="font-size:10.5px;font-family:var(--font-mono);color:color-mix(in oklab, var(--color-base-content) 45%, transparent);">
                    {category_card_count(category, stages, @stage_counts, @sublanes_by_parent)}
                  </span>
                </div>
                <div
                  class="category-stages"
                  style="display:flex;gap:9px;align-items:stretch;flex:1;min-height:0;"
                >
                  <.stage_column
                    :for={stage <- stages}
                    id={"stage-col-#{stage.position}"}
                    name={stage.name}
                    type={stage.type}
                    flow={Map.get(@stage_flows, stage.id)}
                    paused={MapSet.member?(@paused_stage_ids, stage.id)}
                    board_slug={@board.slug}
                    category={category}
                    stage_id={stage.id}
                    collapsed={
                      stage_collapsed?(
                        stage,
                        @stage_counts,
                        @sublanes_by_parent,
                        @force_open,
                        @stage_force_closed
                      )
                    }
                    pager={@pager_mode}
                    main_collapsed={
                      lane_collapsed?(stage.id, :main, @stage_counts, @force_open, @force_closed)
                    }
                    count={Map.fetch!(@stage_counts, stage.id)}
                    wip_limit={stage.wip_limit}
                    board_key={@board.key}
                    terminal={stage.id == @terminal_stage_id}
                    done_more={if(stage.id == @terminal_stage_id, do: @done_more?)}
                    questions={@needs_input_questions}
                    health={@health_by_card}
                    runs={@face_runs}
                    run_meta={@run_face_meta}
                    vote_counts={@vote_counts}
                    blocked_by={@blocked_by}
                    blocked_poster_ids={@blocked_poster_ids}
                    open_ref={@open_ref}
                    cards={Map.fetch!(@streams, stream_name(stage.id))}
                    composing={@composing_stage_id == stage.id}
                    compose_form={@compose_form}
                    composable={not @embed}
                    read_only={@read_only?}
                    sublanes={
                      for sub <- Map.get(@sublanes_by_parent, stage.id, []) do
                        %{
                          id: sub.id,
                          name: lane_label(sub.type),
                          lane: sub.type,
                          owner: :human,
                          count: Map.fetch!(@stage_counts, sub.id),
                          cards: Map.fetch!(@streams, stream_name(sub.id)),
                          collapsed:
                            lane_collapsed?(
                              sub.id,
                              sub.type,
                              @stage_counts,
                              @force_open,
                              @force_closed
                            )
                        }
                      end
                    }
                  />
                </div>
              </section>
            </div>
          </div>
        </div>
        <div
          :if={@logs_open}
          id="agent-log-sheet"
          class="flex-none border-t border-base-300 bg-base-100"
          role="log"
          aria-label="Agent log"
        >
          <div class="flex items-center justify-between border-b border-base-200 px-4 py-1.5">
            <div class="flex items-center gap-2 font-mono text-xs uppercase tracking-wider text-base-content/65">
              <.icon name="hero-command-line" class="size-4" /> Agent log
            </div>
            <button
              type="button"
              id="agent-log-close"
              phx-click="close_logs"
              class="btn btn-ghost btn-xs btn-circle"
              aria-label="Close agent log"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
          <div
            id="agent-log-lines"
            phx-update="stream"
            class="h-48 overflow-y-auto px-4 py-2 font-mono text-xs leading-relaxed"
          >
            <div
              id="agent-log-empty"
              class="hidden py-6 text-center text-base-content/55 only:block"
            >
              Waiting for agent activity…
            </div>
            <div
              :for={{dom_id, entry} <- @streams.agent_logs}
              id={dom_id}
              class={["flex gap-2 py-0.5", agent_log_class(entry.kind)]}
            >
              <span class="shrink-0 text-base-content/40">
                {Calendar.strftime(entry.ts, "%H:%M:%S")}
              </span>
              <span :if={entry.ref} class="shrink-0 text-base-content/65">[{entry.ref}]</span>
              <span class="whitespace-pre-wrap break-all">{entry.text}</span>
            </div>
          </div>
        </div>
      </div>
      <.story_map_viewport
        :if={@live_action == :story_map}
        board={@board}
        activities={@story_activities}
        steps={@story_steps}
        releases={@releases}
        cards={@story_map_cards}
        stalled_cards={@stalled_cards}
        tray_open={@story_map_tray_open}
        draft={@story_map_draft}
        draft_name={@story_map_draft_name}
        edit={@story_map_edit}
        edit_name={@story_map_edit_name}
        read_only={@read_only?}
        compose={@story_map_compose}
        compose_form={@compose_form}
        embed={@embed}
        zoom={@story_map_zoom}
        hide_steps={@story_map_hide_steps}
        owner_filter={@story_map_owner_filter}
        needs_input_filter={@story_map_needs_filter}
        collapsed={@story_map_collapsed}
        focus={@story_map_focus}
        hide_complete={@story_map_hide_complete}
        filter_active={@story_map_filter_active}
        open_ref={@open_ref}
        selection={@story_map_selection}
        bulk_menu={@story_map_bulk_menu}
        bulk_filter={@story_map_bulk_filter}
        stage_flows={@stage_flows}
      />
      <.card_drawer
        :if={@selected_card}
        id="card-drawer"
        board_slug={@board.slug}
        embed={@embed}
        back_label={@nav_back_label}
        card_nav_enabled={card_nav_enabled?(assigns)}
        native_nav={@native_nav}
        hidden={viewer_open?(assigns)}
        prev_ref={@prev_ref}
        next_ref={@next_ref}
        ref={Cards.ref(@board, @selected_card)}
        card={@selected_card}
        attachment_types={@attachment_types}
        mockup_href={&viewer_path(assigns, Cards.ref(@board, @selected_card), :mockups, &1)}
        screenshot_href={&viewer_path(assigns, Cards.ref(@board, @selected_card), :screenshots, &1)}
        image_href={&viewer_path(assigns, Cards.ref(@board, @selected_card), :images, &1)}
        stage_name={drawer_stage_name(@selected_stage, @board.stages)}
        stage_owner={stage_owner(@selected_stage, @stage_flows)}
        stages={move_targets(@board, @stage_flows)}
        stage_marks={%{@selected_card.stage_id => :all}}
        active_owner={Cards.active_owner_type(@selected_card)}
        health={health_state(@health_by_card, @selected_card.id)}
        done={Cards.done?(@selected_card, @board.stages)}
        close_patch={board_path(assigns)}
        dependency_href={&card_path(assigns, &1)}
        hold_open={markdown_editor_open?(assigns)}
        title_form={@title_form}
        editing_title={@editing_title}
        editing_tag={@editing_tag}
        tag_form={@tag_form}
        tag_suggestions={@tag_suggestions}
        editing_description={@editing_description}
        description_form={@description_form}
        editing_acceptance_criteria={@editing_acceptance_criteria}
        expanded_acceptance_criteria={@expanded_acceptance_criteria?}
        acceptance_criteria_form={@acceptance_criteria_form}
        editing_spec={@editing_spec}
        editing_plan={@editing_plan}
        expanded_spec={@expanded_spec?}
        expanded_plan={@expanded_plan?}
        open_task_id={@open_task_id}
        task_full?={@task_full?}
        in_flight_task_id={@in_flight_task_id}
        locked={@tasks_locked?}
        editing_task_id={@editing_task_id}
        task_form={@task_form}
        task_menu_id={@task_menu_id}
        confirm_delete_task_id={@confirm_delete_task_id}
        adding_task={@adding_task?}
        add_form={@add_task_form}
        expanded_ai_result={@expanded_ai_result?}
        spec_form={@spec_form}
        plan_form={@plan_form}
        current_user_id={@current_scope.user.id}
        members={@members}
        reassign_open={@reassign_open}
        unused_fields_open={@unused_fields_open}
        overflow_open={@overflow_open}
        stage_menu_open={@stage_menu_open}
        stage_filter={@stage_filter}
        conversation={@streams.conversation}
        reported_comment_ids={@reported_ids}
        shown_comment_ids={@shown_reported_ids}
        note_count={MapSet.size(@note_ids)}
        activity={@streams.activity}
        comment_form={@comment_form}
        note_mode={@note_mode}
        steer_state={@steer_state}
        steer_receipts={@steer_receipts}
        uploads={@uploads}
        note_images_pending={@note_images_pending}
        note_image_errors={@note_image_errors}
        reject_images_pending={@reject_images_pending}
        reject_image_errors={@reject_image_errors}
        answer_images_pending={@answer_images_pending}
        answer_image_errors={@answer_image_errors}
        question={@question}
        answer_form={@answer_form}
        answer_questions={@answer_questions}
        answer_step={@answer_step}
        answer_values={@answer_values}
        review_gate={@review_gate}
        reject_open={@reject_open}
        reject_form={@reject_form}
        reject_error={@reject_error}
        archived={Card.archived?(@selected_card)}
        active_run?={drawer_active_run?(@card_runs)}
        body_loading={@body_loading?}
        drawer_tab={@drawer_tab}
        talk_session={@talk_session}
        talk_active_turn={@talk_active_turn}
        talk_seed_open?={@talk_seed_open?}
        talk_events={@streams.talk_events}
        runs={@card_runs}
        card_cost={@card_cost}
        run_flow={@card_runs != [] && Enum.find(@flows, &(&1.key == hd(@card_runs).flow_key))}
        advance_available?={@card_runs != [] and Runs.advance_foreach_available?(hd(@card_runs))}
        rate_limited={@run_face_meta |> Map.get(@selected_card.id, %{}) |> Map.get(:rate_limited)}
        queued_flow={
          Runs.queued_flow(
            @selected_card,
            Cards.active_owner_type(@selected_card),
            @flows,
            Map.get(@run_summaries, @selected_card.id),
            Map.get(@blocked_by, @selected_card.id, [])
          )
        }
        dependencies={@card_dependencies}
        dependents={@card_dependents}
        dependency_options={@dependency_options}
        dependency_error={@dependency_error}
        dependency_input={@dependency_input}
        dependency_adding?={@dependency_adding?}
        dependency_suggestions={@dependency_suggestions}
        supporter_count={@drawer_supporter_count}
        supporters={@drawer_supporters}
        public_description={@selected_card.public_description}
        editing_public_desc={@editing_public_desc}
        public_desc_form={@public_desc_form}
        restored_drafts={MapSet.to_list(@restored_drafts)}
        board_owner?={@board_owner?}
        blocked_poster_ids={@blocked_poster_ids}
        poster_blockable?={poster_blockable?(assigns)}
        public_visibility={Moderation.public_visibility(@selected_card)}
      />
      <.report_modal
        :if={@report_target}
        target={@report_target}
        step={@report_step}
        form={@report_form}
        sla_hours={@report_sla_hours}
      />
      <.block_confirm_modal :if={@block_target} name={@block_target.name} board_name={@board.name} />
      <.card_mockup_viewer
        :if={viewer_open?(assigns)}
        ref={Cards.ref(@board, @selected_card)}
        card={@selected_card}
        stage_name={drawer_stage_name(@selected_stage, @board.stages)}
        stage_owner={stage_owner(@selected_stage, @stage_flows)}
        items={viewer_items(assigns, @viewer.section)}
        current_key={@viewer.key}
        back_patch={viewer_back_path(assigns, Cards.ref(@board, @selected_card))}
        item_href={&viewer_path(assigns, Cards.ref(@board, @selected_card), @viewer.section, &1)}
        noun={viewer_noun(@viewer.section)}
        embed={@embed}
        {viewer_section_attrs(assigns)}
      >
        <:gate>
          <.card_gate_panel
            compact
            quote_caption={viewer_caption(assigns)}
            card={@selected_card}
            archived={Card.archived?(@selected_card)}
            runs={@card_runs}
            run_flow={@card_runs != [] && Enum.find(@flows, &(&1.key == hd(@card_runs).flow_key))}
            advance_available?={@card_runs != [] and Runs.advance_foreach_available?(hd(@card_runs))}
            question={@question}
            answer_questions={@answer_questions}
            answer_step={@answer_step}
            answer_values={@answer_values}
            answer_form={@answer_form}
            body_loading={@body_loading?}
            review_gate={@review_gate}
            reject_open={@reject_open}
            reject_form={@reject_form}
            reject_error={@reject_error}
            embed={@embed}
            uploads={@uploads}
            reject_images_pending={@reject_images_pending}
            reject_image_errors={@reject_image_errors}
            answer_images_pending={@answer_images_pending}
            answer_image_errors={@answer_image_errors}
          />
        </:gate>
      </.card_mockup_viewer>
      <div
        :if={@archived_open}
        id="archived-modal"
        class="modal modal-open"
        role="dialog"
        aria-label="Archived cards"
      >
        <div class="modal-box max-w-2xl">
          <div class="flex items-center justify-between">
            <h3 class="text-lg font-semibold">Archived cards</h3>
            <button
              type="button"
              id="archived-modal-close"
              phx-click="close_archived"
              class="btn btn-sm btn-circle btn-ghost"
              aria-label="Close"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
          <ul id="archived-list" class="mt-4 divide-y divide-base-200">
            <li
              :for={card <- @archived_cards}
              id={"archived-row-#{card.id}"}
              class="flex items-center gap-3 py-2.5 action-group"
            >
              <button
                type="button"
                id={"open-archived-card-#{card.id}"}
                phx-click="open_archived_card"
                phx-value-ref={Cards.ref(@board, card)}
                class="min-w-0 flex-1 text-left"
              >
                <div class="flex items-baseline gap-2">
                  <span class="font-mono text-xs text-base-content/65">
                    {Cards.ref(@board, card)}
                  </span>
                  <span class="truncate font-medium">{card.title}</span>
                </div>
                <div class="text-xs text-base-content/55">
                  {drawer_stage_name(card.stage, @board.stages)} · archived {Calendar.strftime(
                    card.archived_at,
                    "%b %d, %Y"
                  )}
                </div>
              </button>
              <.button
                type="button"
                id={"archived-restore-#{card.id}"}
                phx-click="restore_card"
                phx-value-ref={Cards.ref(@board, card)}
                class="btn btn-sm"
                pending="Restoring…"
              >
                Restore
              </.button>
            </li>
            <li :if={@archived_cards == []} class="py-3 text-sm text-base-content/55">
              No archived cards.
            </li>
          </ul>
        </div>
        <label class="modal-backdrop" phx-click="close_archived">Close</label>
      </div>
      <div
        :if={@stalled_open}
        id="stalled-modal"
        class="modal modal-open"
        role="dialog"
        aria-label="Stalled cards"
      >
        <div class="modal-box max-w-2xl">
          <div class="flex items-center justify-between">
            <h3 class="text-lg font-semibold">Stalled cards</h3>
            <button
              type="button"
              id="stalled-modal-close"
              phx-click="close_stalled"
              class="btn btn-sm btn-circle btn-ghost"
              aria-label="Close"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
          <div :if={@stalled_error} id="stalled-error" class="alert alert-error mt-4 text-sm">
            {@stalled_error}
          </div>
          <ul id="stalled-list" class="mt-4 divide-y divide-base-200">
            <li
              :for={%{card: card, run: run, reason: reason} <- @stalled_cards}
              id={"stalled-row-#{card.id}"}
              class="flex items-center gap-3 py-2.5 action-group"
            >
              <button
                type="button"
                id={"open-stalled-card-#{card.id}"}
                phx-click="open_stalled_card"
                phx-value-ref={Cards.ref(@board, card)}
                class="min-w-0 flex-1 text-left"
              >
                <div class="flex items-baseline gap-2">
                  <span class="font-mono text-xs text-base-content/65">
                    {Cards.ref(@board, card)}
                  </span>
                  <span class="truncate font-medium">{card.title}</span>
                </div>
                <div class="text-xs text-base-content/55">
                  {drawer_stage_name(card.stage, @board.stages)} · {reason}
                </div>
                <%!-- RE297: `stall_reason/1` stays the headline (RE247 owns that copy); the
                engine's own `failure_detail` rides UNDER it, so a run the scheduler gave up on
                names its cause here and not only in the drawer. nil for an escalation park, and
                clamped because a reaper detail is a full sentence or three. --%>
                <div
                  :if={run.failure_detail}
                  id={"stalled-detail-#{card.id}"}
                  class="mt-0.5 line-clamp-2 text-xs text-base-content/45"
                >
                  {run.failure_detail}
                </div>
              </button>
              <.button
                type="button"
                id={"stalled-restart-#{card.id}"}
                phx-click="restart_one"
                phx-value-ref={Cards.ref(@board, card)}
                class="btn btn-sm btn-warning"
                pending="Restarting…"
              >
                Restart
              </.button>
            </li>
            <li :if={@stalled_cards == []} class="py-3 text-sm text-base-content/55">
              No stalled cards.
            </li>
          </ul>
        </div>
        <label class="modal-backdrop" phx-click="close_stalled">Close</label>
      </div>
      <div
        :if={@pending_move}
        id="stranded-move-modal"
        class="modal modal-open"
        role="dialog"
        aria-label="Confirm move"
      >
        <div class="modal-box max-w-md">
          <h3 class="text-lg font-semibold">Cancel this run and move the card?</h3>
          <p class="mt-3 text-sm text-base-content/80">
            <span class="font-medium">{@pending_move.ref}</span>
            has a {@pending_move.status} run
            (<span class="font-medium">{@pending_move.node}</span>, {@pending_move.flow_key} flow).
            Moving it to <span class="font-medium">{@pending_move.target_stage_name}</span>
            will cancel that run and free its runner slot.
          </p>
          <div class="modal-action action-group">
            <button
              type="button"
              id="stranded-move-cancel"
              phx-click="cancel_move"
              class="btn btn-ghost"
            >
              Keep it here
            </button>
            <.button
              type="button"
              id="stranded-move-confirm"
              phx-click="confirm_move"
              class="btn btn-error"
              pending="Moving…"
            >
              Cancel run &amp; move
            </.button>
          </div>
        </div>
        <label class="modal-backdrop" phx-click="cancel_move">Close</label>
      </div>
      <.bulk_move_modal :if={@pending_bulk_move} pending={@pending_bulk_move} />
      <FreeBoardComponents.make_editable_confirm
        :if={
          @make_editable_confirm? and @board_owner? and match?({:free_read_only, _}, @billing_notice)
        }
        board_id={@board.id}
        board_name={@board.name}
        editable_name={elem(@billing_notice, 1)}
      />
    </Layouts.app>
    """
  end

  # RE264 — the story-map viewport: the tray on the left, the scrolling map body on the right
  # (artboard line ~78). The grid is built HERE, once, so both the tray and the grid read the
  # same view model without a second `StoryMapGrid.build/7`.
  attr :board, :any, required: true
  attr :activities, :list, required: true
  attr :steps, :list, required: true
  attr :releases, :list, required: true
  attr :cards, :list, required: true
  attr :stalled_cards, :list, required: true
  attr :tray_open, :boolean, required: true
  attr :draft, :any, required: true
  attr :draft_name, :string, required: true
  attr :edit, :any, required: true
  attr :edit_name, :string, required: true
  attr :read_only, :boolean, required: true
  attr :compose, :any, required: true
  attr :compose_form, :any, required: true
  attr :embed, :boolean, required: true
  attr :zoom, :atom, required: true
  attr :hide_steps, :boolean, required: true
  attr :owner_filter, :list, required: true
  attr :needs_input_filter, :boolean, required: true
  attr :collapsed, :list, required: true
  attr :focus, :any, required: true, doc: "the focused activity id, or nil"
  attr :hide_complete, :boolean, required: true
  attr :filter_active, :boolean, required: true
  attr :open_ref, :string, default: nil, doc: "the drawer's open card ref (BoardLive's :open_ref), or nil"
  attr :selection, :any, required: true, doc: "RE502 — MapSet of selected card ids"
  attr :bulk_menu, :atom, required: true, doc: "RE502 — the bulk bar's open menu, or nil"
  attr :bulk_filter, :string, required: true, doc: "RE502 — the open bulk menu's filter text"
  attr :stage_flows, :map, required: true, doc: "stage id => flow; its keys are the AI stages"

  defp story_map_viewport(assigns) do
    {_visible, grid} = story_map_grid(assigns)

    assigns =
      assigns
      |> assign(:grid, grid)
      # Chips come from the UNFILTERED list plus the selection, so selecting an owner
      # never removes the other chips.
      |> assign(:chips, StoryMapFilter.chips(assigns.cards, assigns.owner_filter))
      |> assign(:focus_activity, StoryMapGrid.resolve_focus(assigns.activities, assigns.focus))
      |> assign(:stalled_ids, MapSet.new(assigns.stalled_cards, & &1.card.id))

    ~H"""
    <%!-- RE259 — the filter bar and the map share ONE height-owning flex column, so the
          two `h-[calc(100dvh_-_53px)]` magic numbers stay at one and `#story-map` becomes
          `flex-1 min-h-0` instead of the arithmetic doubling. --%>
    <%!-- `isolation:isolate` scopes the map's whole z-index scale. Those values come from the
          artboard, where the only thing they had to out-rank was the map's own sticky headers
          (8..35) — so the filter bar is 55, the UNMAPPED tray 50 and the presence cursor layer
          40, all at or above `.drawer-side`'s 40. The drawer is a SIBLING of this element, not a
          child, so all three were painting over an open card. One stacking context contains
          every one of them, instead of hand-tuning three numbers against an app-level scale the
          artboard never saw. --%>
    <div
      id="story-map-viewport"
      style="isolation:isolate;"
      class={[
        "relative flex min-h-0 flex-col",
        if(@embed, do: "h-dvh", else: "h-[calc(100dvh_-_53px)]")
      ]}
    >
      <StoryMapComponents.story_map_filter_bar
        chips={@chips}
        needs_input={@needs_input_filter}
        hide_complete={@hide_complete}
        focus_name={@focus_activity && @focus_activity.name}
        filter_active={@filter_active}
        visible={@grid.total}
        total={length(@cards)}
        zoom={@zoom}
        hide_steps={@hide_steps}
      />
      <div
        id="story-map"
        phx-hook="StoryMapDnD"
        class="flex min-h-0 flex-1 bg-base-200"
      >
        <%!--
        RE262 — the tray renders unconditionally, unlike the artboard's `trayShown:
        unmappedAll.length>0`. It is the only drop target that unmaps a card, so hiding it when
        the list empties makes unmapping unreachable exactly when every card is placed — the
        steady state this feature drives a board toward.
        --%>
        <StoryMapComponents.unmapped_tray
          cards={@grid.unmapped}
          board={@board}
          stages={@board.stages}
          stalled_ids={@stalled_ids}
          open={@tray_open}
          open_ref={@open_ref}
        />
        <%!--
        RE527 — StoryMapHeaderRows writes the activity row's measured height to
        `--story-map-h1` here, and it inherits into #story-map-grid, where the step row pins at
        `top:var(--story-map-h1, 56px)`. The hook sits on the surface, not the grid, because the
        grid's server-rendered `style` changes with the map; the hook re-applies the value in
        `updated()` after each patch.
        --%>
        <div
          id="story-map-surface"
          phx-hook="StoryMapHeaderRows"
          class="relative min-w-0 flex-1 overflow-auto"
        >
          <%!--
          RE257 — the cursor overlay. Absolutely positioned at the scroll container's
          CONTENT origin (which is #story-map-grid's origin) and 0x0, so its children are
          placed in the same raw-pixel content space the hook measures, scroll with the
          map, and are never clipped. phx-update="ignore" because the hook owns every node
          inside it; the server holds no cursor state.
          --%>
          <div
            id="story-map-cursor-layer"
            phx-hook="StoryMapCursors"
            phx-update="ignore"
            style="position:absolute;top:0;left:0;width:0;height:0;z-index:40;pointer-events:none;"
          >
          </div>
          <%!--
          RE272 — the drop line's overlay, the same 0x0 content-origin layer as the cursors so
          the line StoryMapDnD positions in #story-map-grid's coordinates scrolls with the map
          and never reflows a cell. phx-update="ignore" because the hook owns the one line
          inside it; the server renders it empty.
          --%>
          <div
            id="story-map-drop-layer"
            phx-update="ignore"
            aria-hidden="true"
            style="position:absolute;top:0;left:0;width:0;height:0;z-index:40;pointer-events:none;"
          >
          </div>
          <%!-- RE259 — the branch is on ACTIVITIES, not `grid.bands`: a board whose every
                activity is collapsed has no bands but is not empty, and would otherwise
                render the day-one panel on top of its own stubs. --%>
          <StoryMapComponents.story_map
            :if={@activities != []}
            grid={@grid}
            board={@board}
            stages={@board.stages}
            stalled_ids={@stalled_ids}
            draft={@draft}
            draft_name={@draft_name}
            edit={@edit}
            edit_name={@edit_name}
            read_only={@read_only}
            compose={@compose}
            compose_form={@compose_form}
            zoom={@zoom}
            focus={@focus_activity}
            open_ref={@open_ref}
            selection={@selection}
            selectable={not @read_only}
          />
          <StoryMapComponents.story_map_empty
            :if={@activities == []}
            draft={@draft}
            draft_name={@draft_name}
            read_only={@read_only}
          />
        </div>
      </div>
      <%!-- RE502 — the bulk bar floats over the map's bottom edge; the viewport is `relative`
            and the bar's wrapper is z-[60], above the filter bar's 55 inside this stacking
            context. --%>
      <StoryMapComponents.story_map_bulk_bar
        :if={MapSet.size(@selection) > 0}
        count={MapSet.size(@selection)}
        open_menu={@bulk_menu}
      >
        <:menu>
          <.bulk_menu
            menu={@bulk_menu}
            board={@board}
            stage_flows={@stage_flows}
            activities={@activities}
            steps={@steps}
            releases={@releases}
            selected={Enum.filter(@cards, &MapSet.member?(@selection, &1.id))}
            filter={@bulk_filter}
          />
        </:menu>
      </StoryMapComponents.story_map_bulk_bar>
      <%!-- RE502 — layered Esc. Bound only while the drawer is closed: the drawer binds its own
            window Esc (`close_drawer`), and one keypress must never both close the drawer and
            clear the selection. --%>
      <div
        :if={MapSet.size(@selection) > 0 and is_nil(@open_ref)}
        id="story-map-selection-escape"
        phx-window-keydown="story_map_selection_escape"
        phx-key="Escape"
        hidden
      >
      </div>
    </div>
    """
  end

  # RE502 — the batched RLY-217 confirm: `#stranded-move-modal`'s markup for N cards, K of them
  # with a live run. The counts and both labels are over the N cards actually moving (the ones
  # already in the target are not), and "Move the other … only" is absent when every one runs.
  attr :pending, :map, required: true, doc: "the :pending_bulk_move intent"

  defp bulk_move_modal(assigns) do
    assigns =
      assign(
        assigns,
        :copy,
        StoryMapSelection.confirm_copy(
          length(assigns.pending.stranded),
          length(assigns.pending.card_ids),
          assigns.pending.target_stage_name
        )
      )

    ~H"""
    <div id="bulk-move-modal" class="modal modal-open" role="dialog" aria-label="Confirm bulk move">
      <div class="modal-box max-w-md">
        <h3 class="text-lg font-semibold">{@copy.title}</h3>
        <ul id="bulk-move-running" class="mt-3 flex flex-col gap-1 text-sm text-base-content/80">
          <li :for={run <- @pending.stranded}>
            <span class="font-medium">{run.ref}</span>
            · {run.status} · <span class="font-medium">{run.node}</span>
            · {run.flow_key} flow
          </li>
        </ul>
        <p class="mt-3 text-sm text-base-content/80">{@copy.consequence}</p>
        <div class="modal-action action-group flex-wrap">
          <button type="button" id="bulk-move-keep" phx-click="bulk_move_keep" class="btn btn-ghost">
            Keep all here
          </button>
          <.button
            :if={@copy.others}
            type="button"
            id="bulk-move-others"
            phx-click="bulk_move_confirm"
            phx-value-mode="others"
            pending="Moving…"
          >
            {@copy.others}
          </.button>
          <.button
            type="button"
            id="bulk-move-cancel-runs"
            phx-click="bulk_move_confirm"
            phx-value-mode="all"
            class="btn btn-error"
            pending="Moving…"
          >
            {@copy.cancel_all}
          </.button>
        </div>
      </div>
      <label class="modal-backdrop" phx-click="bulk_move_keep">Close</label>
    </div>
    """
  end

  # RE502 — the bulk bar's open menu: one shared picker, configured per axis. The heading counts
  # the selection; the marks say where the selection already is.
  attr :menu, :atom, required: true
  attr :board, :any, required: true
  attr :stage_flows, :map, required: true
  attr :activities, :list, required: true
  attr :steps, :list, required: true
  attr :releases, :list, required: true
  attr :selected, :list, required: true, doc: "the selected cards on the map"
  attr :filter, :string, required: true

  defp bulk_menu(assigns) do
    count = length(assigns.selected)
    noun = if count == 1, do: "CARD", else: "CARDS"

    assigns =
      assigns
      |> assign(bulk_menu_config(assigns.menu, assigns))
      |> assign(:heading_prefix, "MOVE #{count} #{noun} TO")

    ~H"""
    <StagePickerComponents.stage_picker
      id={"bulk-#{@menu}-menu"}
      heading={"#{@heading_prefix} #{@axis_word}"}
      rows={@rows}
      marks={StoryMapSelection.marks(@selected, @menu)}
      event={"bulk_move_#{@menu}"}
      value_name={"#{@menu}_id"}
      filter={@filter}
      filter_event="filter_bulk_menu"
      filter_placeholder={@placeholder}
      class="max-h-[60vh] max-w-[calc(100vw-1.5rem)]"
    />
    """
  end

  defp bulk_menu_config(:stage, assigns) do
    %{axis_word: "STAGE", rows: move_targets(assigns.board, assigns.stage_flows), placeholder: "Filter stages…"}
  end

  defp bulk_menu_config(:release, assigns) do
    %{axis_word: "RELEASE", rows: StagePickerComponents.release_rows(assigns.releases), placeholder: "Filter releases…"}
  end

  defp bulk_menu_config(:step, assigns) do
    %{
      axis_word: "STEP",
      rows: StagePickerComponents.step_rows(assigns.activities, assigns.steps),
      placeholder: "Filter steps…"
    }
  end

  # The map's grid, built ONCE per caller from the viewport-shaped inputs: the viewport renders
  # from it and the RE502 selection handlers read the same visible set and cells, so a box can
  # only ever select what is drawn under it.
  #
  # RE259 — filtering is a PRE-PASS, not a grid concern: the grid is built from the VISIBLE
  # cards, so its placement rules are untouched, `grid.total` is the visible count and
  # `length(@cards)` is the total — the two numbers the count label needs. Every count the map
  # already shows (band badges, lane `N cards`, the ✕ block) then narrows with the filter for
  # free, exactly as the artboard does.
  #
  # Consequence worth stating: the ✕ delete button un-blocks when a filter hides an activity's
  # last card. The SERVER still refuses a non-empty delete with `{:error, :not_empty}` (the
  # existing defence in depth), so the outcome is a refused click, not lost cards. Accepted; the
  # alternative is a second set of unfiltered counts threaded through the grid for one edge case.
  #
  # RE276 — what "complete" means is resolved in `StoryMapSelection.visible_cards/5`, the one
  # definition of the pre-pass (see its doc for why it is not `Cards.done?/2`).
  defp story_map_grid(inputs) do
    visible =
      StoryMapSelection.visible_cards(
        inputs.cards,
        inputs.board.stages,
        inputs.owner_filter,
        inputs.needs_input_filter,
        inputs.hide_complete
      )

    grid =
      inputs.activities
      |> StoryMapGrid.build(
        inputs.steps,
        inputs.releases,
        visible,
        inputs.draft,
        inputs.hide_steps,
        StoryMapGrid.collapsed_set(inputs.activities, inputs.collapsed, inputs.focus)
      )
      |> StoryMapGrid.apply_completion(
        inputs.cards,
        inputs.steps,
        inputs.activities,
        Boards.top_level_done_stage_ids(inputs.board.stages),
        inputs.hide_complete
      )

    {visible, grid}
  end

  # The socket's assigns in the viewport's shape — the one mapping, so a handler and the
  # rendered map can never be built from different inputs.
  defp story_map_inputs(assigns) do
    %{
      board: assigns.board,
      activities: assigns.story_activities,
      steps: assigns.story_steps,
      releases: assigns.releases,
      cards: assigns.story_map_cards,
      draft: assigns.story_map_draft,
      hide_steps: assigns.story_map_hide_steps,
      collapsed: assigns.story_map_collapsed,
      focus: assigns.story_map_focus,
      owner_filter: assigns.story_map_owner_filter,
      needs_input_filter: assigns.story_map_needs_filter,
      hide_complete: assigns.story_map_hide_complete
    }
  end

  @impl true
  def mount(%{"slug" => slug}, _session, socket), do: mount_board(socket, slug)

  # RLY-87 — /cards/:ref, the native card host. Resolves the ref across the user's boards
  # (Cards.resolve_ref/3, the same rule the /api/all surface uses), then runs the *same*
  # board setup as the slug clause, so every assign card_drawer/1 expects is present and
  # identical to the board path.
  #
  # resolve_ref/3 returns a board from list_boards/1 — no stages preloaded — so we reload by
  # slug through Boards.get_board!/2, which is exactly what mount_board/2 already does.
  #
  # Card mode implies embed: this route exists to be hosted in the app's webview, so it is
  # chromeless by construction rather than by the caller passing ?embed=1. The on_mount
  # :mount_embed hook assign_new's :embed from the session before mount/3 runs; assigning
  # here overrides it.
  @impl true
  def mount(%{"ref" => ref} = params, _session, socket) do
    case Cards.resolve_ref(socket.assigns.current_scope.user, ref, params["board"]) do
      {:ok, board, _card} ->
        # RE498 — set once the page has asked the native shell to leave (leave_card/2).
        socket |> assign(embed: true, card_left?: false) |> mount_board(board.slug)

      # Unknown ref, a board the user cannot see, or an ambiguous duplicate-key ref: all 404.
      # Never leak the difference, and never guess a card.
      {:error, _reason} ->
        raise Ecto.NoResultsError, queryable: Card
    end
  end

  defp mount_board(socket, slug) do
    board = Boards.get_board!(socket.assigns.current_scope.user, slug)

    live? = connected?(socket)
    story_map? = socket.assigns.live_action == :story_map

    # RE504 — the viewer's time zone buckets the Done column's weeks. Connect params exist only
    # on the connected mount; the dead render (and an absent or unknown zone) reads UTC.
    viewer_zone = if live?, do: DoneWeeks.zone(get_connect_params(socket)["timezone"]), else: DoneWeeks.zone(nil)

    if live? do
      Events.subscribe(board.id)
      Runs.subscribe(board.id)
      # RE460 — the board's standing is its OWNER's, so this is the owner's topic, not the viewer's.
      if Billing.enabled?(), do: Billing.subscribe(board.owner_id)
      :timer.send_interval(@health_tick_ms, self(), :health_tick)
    end

    # RE257 — presence is scoped to the STORY MAP (interview decision 3): only people viewing
    # the map appear in the stack, so the kanban board neither tracks nor subscribes. There is
    # no untrack call anywhere: Phoenix.Presence untracks on the tracked pid's exit, and the
    # Board ↔ Story map switch is a `<.link navigate>`, which shuts this LiveView down.
    if live? and story_map?, do: join_story_map_presence(board, socket.assigns.current_scope.user)

    presence_people = if live? and story_map?, do: Presence.list_people(board.id), else: []

    cards = Cards.list_cards(board)
    flows = Flows.list_flows(board)
    run_summaries = Runs.run_summaries_for_board(board)
    cards_by_stage = Enum.group_by(cards, & &1.stage_id)
    stage_flows = Flows.stage_flows(board)
    # RE93 — %{card_id => [unmet blocker id]}. One board-scoped query; the ONE definition of
    # "blocked", shared with the scheduler.
    blocked_by = Cards.unmet_dependencies(board, board.stages)

    socket =
      socket
      |> assign(:page_title, board.name)
      |> assign(:board, board)
      # RE264 — the story map's inputs, loaded unconditionally: three small board-scoped indexed
      # selects, negligible next to the ~10 queries already here, and unconditional means there
      # is no stale-assign branch to get wrong. `story_map_cards` is the SAME list this mount
      # already loaded — no extra query.
      |> assign(:story_activities, StoryMap.list_activities(board))
      |> assign(:story_steps, StoryMap.list_steps(board))
      |> assign(:releases, StoryMap.list_releases(board))
      |> assign(:story_map_cards, cards)
      # RE502 — the selection and the bulk bar's open menu: per-socket view state, assigned
      # before the shared view so its prune (assign_story_map_view/2) has a selection to read.
      |> assign(:story_map_selection, MapSet.new())
      |> assign(:story_map_bulk_menu, nil)
      |> assign(:story_map_bulk_filter, "")
      |> assign(:pending_bulk_move, nil)
      # RE257 — the map's view settings are SHARED, board-wide, not per-socket assigns: every
      # viewer of a board must be looking at the same map, which is what makes a raw-pixel
      # cursor land on the right card. Seeded from the persisted view so a late joiner opens on
      # what everyone else is already on, and re-assigned only from the write's own
      # {:story_map_view_changed, _, _} broadcast.
      |> assign_story_map_view(StoryMap.view(board))
      # RE257 — the story-map roster, [] anywhere but the map. Re-derived from Hamaca.Presence on
      # every diff, never patched from the diff payload: one person with three tabs is three
      # joins and one avatar, and only list_people/1 knows that.
      |> assign(:presence_people, presence_people)
      # RE257 — the per-socket floor on relayed cursor frames. Seeded a full floor in the past
      # so the first move of a session always relays.
      |> assign(:cursor_last_ms, System.monotonic_time(:millisecond) - @cursor_floor_ms)
      # RE263 — the ONE open inline draft: nil | :activity | :release | {:step, activity_id}.
      # Deliberately untouched by refresh_story_map/1, so another tab creating an activity never
      # eats what you are typing. `story_map_draft_name` tracks the text server-side for the
      # same reason `compose_form` does (see validate_card): LiveView only patches an input whose
      # server-rendered value changed.
      |> assign(:story_map_draft, nil)
      |> assign(:story_map_draft_name, "")
      # RE380 — the mockup on screen in the same-tab viewer (`?mockup=<attachment id>`), or nil.
      # nil | %{section: :mockups | :screenshots, key: _} — see assign_viewer/2.
      |> assign(:viewer, nil)
      |> assign(:nav_back_label, nil)
      # RE400 — the native card host's neighbors (`nav=prev,next`): nil | %{prev?:, next?:}.
      |> assign(:native_nav, nil)
      # RE390 — the open card's `%{attachment_id => content_type}` (`Attachments.content_types/1`):
      # whether each mockup / screenshot tile is drawn as HTML or an image. Loaded with the card.
      |> assign(:attachment_types, %{})
      # RE261 — the ONE open inline rename: nil | {:activity, id} | {:step, id} | {:release,
      # id}, at most one anywhere on the page. Untouched by refresh_story_map/1 for exactly the
      # reason the draft pair is: another tab's edit must never eat what you are typing.
      |> assign(:story_map_edit, nil)
      |> assign(:story_map_edit_name, "")
      # RE262 — the {column_key, lane_key} whose inline composer is open, or nil. The form
      # itself is the board's existing :compose_form: one composer is open at a time anywhere
      # on this socket, so one form assign is the whole state.
      |> assign(:story_map_compose, nil)
      |> assign_stalled()
      |> assign(:stalled_open, false)
      |> assign(:stalled_error, nil)
      |> assign_read_only(board)
      # RE471 — whether the owner's "Make <board> editable?" confirm is open (this socket only).
      |> assign(:make_editable_confirm?, false)
      # RE443 — the setup wizard: the board's checklist (nil when it has none), the shown-once
      # step-3 key (socket-only, never persisted or broadcast), whether this socket minimized
      # the connect-mode panel (RE505: the board's own ⟨ hides it for everyone instead), the
      # step-2 picker's selection and the user's expert toggle.
      |> assign(:setup, Setup.checklist(board))
      # RE446 — `?setup=connect` (set in handle_params/3): this member's connect-a-machine
      # checklist replaces the board's in the panel. `:setup_token` is whichever panel's key.
      |> assign(:setup_connect_mode, false)
      |> assign(:setup_connect, nil)
      |> assign(:setup_token, nil)
      |> assign(:setup_install_command, Setup.install_command(HamacaWeb.Endpoint.url(), board.slug))
      |> assign(:setup_minimized, false)
      |> assign(:setup_llm_selected, recommended_llm())
      |> assign(:setup_peeks, MapSet.new())
      |> assign(:setup_hide_explanations, socket.assigns.current_scope.user.setup_explanations_hidden)
      |> assign(:archived_count, Cards.count_archived_cards(board))
      |> assign(:archived_open, false)
      |> assign(:archived_cards, [])
      |> assign(:pending_move, nil)
      |> assign(:logs_open, false)
      |> assign(:agent_log_ids, [])
      |> stream_configure(:agent_logs, dom_id: &"agent-log-#{&1.id}")
      |> assign(:stage_groups, group_stages(board.stages))
      |> assign(:stage_flows, stage_flows)
      |> assign(:stage_counts, stage_counts(board.stages, cards_by_stage))
      |> assign(:sublanes_by_parent, sublanes_by_parent(board.stages))
      |> assign(:pager_mode, false)
      |> assign_board_derivations(board)
      |> assign(:health_by_card, health_by_card(cards, stage_flows))
      |> assign(:viewer_zone, viewer_zone)
      |> assign(:done_cutoff, nil)
      |> assign(:done_more?, false)
      |> assign(:force_open, MapSet.new())
      |> assign(:force_closed, MapSet.new())
      |> assign(:stage_force_closed, MapSet.new())
      |> assign(:composing_stage_id, nil)
      |> assign(:compose_form, empty_compose_form())
      |> assign(:members, Members.list_members(board))
      # RE523 — who the owner blocked: their cards' requester reads ⊘ Blocked user.
      |> assign(:blocked_poster_ids, Moderation.blocked_user_ids(board))
      |> assign(:reassign_open, false)
      |> assign(:unused_fields_open, false)
      # RE356 — the drawer Plan section's accordion: the one open task, whether its clamp is
      # released, and the last computed in-flight task (see assign_in_flight_task/3).
      |> assign(:open_task_id, nil)
      |> assign(:task_full?, false)
      |> assign(:in_flight_task_id, nil)
      # RE507 — human task editing: whether a :running run locks the list, plus the one row being
      # edited / confirmed / menu'd and the add row (see reset_task_edit/1).
      |> assign(:tasks_locked?, false)
      |> reset_task_edit()
      |> assign(:overflow_open, false)
      |> assign(:stage_menu_open, false)
      |> assign(:stage_filter, "")
      # RE198 — the header search box's whole state: what is typed, and the rows to show. The
      # popover is a point-in-time query and deliberately does NOT live-update while open:
      # results are clicked within seconds, and re-querying on every board PubSub message would
      # be churn for no benefit.
      |> assign(:search_query, "")
      |> assign(:search_results, [])
      |> assign(:search_result_limit, @search_result_limit)
      |> assign(:body_loading?, false)
      |> assign(:flows, flows)
      |> assign_paused_flows()
      |> assign(:run_summaries, run_summaries)
      |> assign(:blocked_by, blocked_by)
      |> assign(:face_runs, face_runs(cards, flows, run_summaries, blocked_by))
      |> assign(:vote_counts, Votes.counts_for_cards(Enum.map(cards, & &1.id)))
      |> assign(:drawer_supporters, [])
      |> assign(:drawer_supporter_count, 0)
      |> assign(:card_dependencies, [])
      |> assign(:card_dependents, [])
      |> assign(:dependency_options, [])
      |> assign(:dependency_error, nil)
      |> assign(:dependency_input, "")
      |> assign(:dependency_adding?, false)
      |> assign(:dependency_suggestions, [])
      |> assign(:editing_public_desc, false)
      |> assign(:public_desc_form, nil)
      # RE362 — unsaved drawer text, keyed {card_id, field}; survives card switches and drawer
      # close for the life of this LiveView (never persisted). restored_drafts: which of the
      # selected card's editors were reopened from a draft (drives the "restored" note).
      |> assign(:field_drafts, %{})
      |> assign(:restored_drafts, MapSet.new())
      # RE389 — the ref the board highlights as open (data-open); see open_ref/1.
      |> assign(:open_ref, nil)
      |> assign(:dirty_run_cards, MapSet.new())
      |> assign(:run_flush_events, 0)
      |> assign(:run_flush_pending?, false)
      |> assign_run_diagnostics(board, run_summaries)
      |> assign(:note_ids, MapSet.new())
      |> assign(:note_image_comments, [])
      # RE510 — the drawer's comment Report: the viewer's reported comment ids, set before the
      # first stream_notes/2 so a comment they reported earlier streams in collapsed.
      |> ReportFlow.init(:comment)
      # RE523 — the owner's Block confirmation from the drawer's posted-by ⋯.
      |> BlockFlow.init()
      |> allow_image_upload(:note_images)
      |> allow_image_upload(:reject_images)
      |> allow_image_upload(:answer_images)
      |> stream_configure(:conversation, dom_id: &conversation_dom_id/1)
      |> stream_configure(:activity, dom_id: &activity_dom_id/1)
      |> stream_configure(:talk_events, dom_id: &"talk-event-#{&1.id}")
      |> reset_talk()
      |> reset_steer()

    socket =
      Enum.reduce(board.stages, socket, fn stage, acc ->
        stream_stage(acc, stage.id, cards_by_stage)
      end)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # RE460 — a paused (or, RE469, read-only-on-Free) board opens no card (the native card host included).
    ref = if socket.assigns.plan_read_only?, do: nil, else: card_ref(socket.assigns.live_action, params)
    previous_ref = selected_ref(socket)
    previous_card = socket.assigns[:selected_card]

    viewer = requested_viewer(params)
    # RE393 — assigned on every params pass, viewer-only or not, so a patch can never strand it.
    socket =
      socket
      |> assign(:nav_back_label, nav_back_label(params))
      |> assign(:native_nav, native_nav(socket.assigns.live_action, params))
      |> assign_setup_connect(params["setup"] == "connect")

    if viewer_only_change?(socket, ref, previous_ref, viewer) do
      {:noreply, assign_viewer(socket, viewer)}
    else
      socket = socket |> maybe_clear_search(ref) |> assign_selected_card(ref)

      {:noreply,
       socket
       |> assign(:open_ref, open_ref(socket))
       |> reinsert_open_pair(previous_card, socket.assigns.selected_card)
       |> maybe_push_card_focus(previous_ref, selected_ref(socket))
       |> maybe_push_card_scroll(previous_ref, selected_ref(socket))
       |> assign_viewer(viewer)}
    end
  end

  # RE393 — the embed nav bar's back label: the native screen the card was pushed from (`back=Board`,
  # `back=Needs+you`). Blank or absent is nil — mobile_nav_bar/1 owns the "Back" fallback.
  defp nav_back_label(%{"back" => label}) when is_binary(label) do
    if String.trim(label) == "", do: nil, else: label
  end

  defp nav_back_label(_params), do: nil

  # RE400 — only the native card host honours `nav`; the board and story map never do.
  defp native_nav(:card, params), do: NativeCardNav.parse(params)
  defp native_nav(_live_action, _params), do: nil

  # RE380 / RE390 — opening, switching or leaving the viewer on the SAME card only re-assigns the
  # viewer: assign_selected_card/2 would reset Talk, the streams and the editors, and its async
  # body load re-runs assign_review/2, which empties a half-typed reject note. The ref compare is
  # case-insensitive (RE326: `?card=my1` and `?card=MY1` are the same card).
  defp viewer_only_change?(_socket, _ref, nil, _viewer), do: false
  defp viewer_only_change?(_socket, nil, _previous_ref, _viewer), do: false

  defp viewer_only_change?(socket, ref, previous_ref, viewer) do
    String.upcase(ref) == String.upcase(previous_ref) and
      (viewer != nil or socket.assigns.viewer != nil)
  end

  # RE390 / RE427 — the viewer a URL asks for: `mockup=<attachment id>`, `screenshot=<n>` (a
  # decimal integer ≥ 1, parsed exactly) or `image=<attachment id>` (a note image). Precedence is
  # mockup > screenshot > image; a malformed `n` is `:invalid`, which falls straight back to the
  # drawer.
  defp requested_viewer(%{"mockup" => id}) when is_binary(id), do: %{section: :mockups, key: id}

  defp requested_viewer(%{"screenshot" => n}) when is_binary(n) do
    if n =~ ~r/\A[0-9]+\z/ and String.to_integer(n) >= 1,
      do: %{section: :screenshots, key: String.to_integer(n)},
      else: :invalid
  end

  defp requested_viewer(%{"image" => id}) when is_binary(id), do: %{section: :images, key: id}

  defp requested_viewer(_params), do: nil

  # RE380 — the viewer opens only on one of the open card's items in the requested section
  # (`section_items/2`, from `HamacaWeb.CardMedia`). Anything else — an unknown id, another card's
  # mockup, a non-mockup attachment, an out-of-range screenshot — falls back to the card's drawer
  # URL. The patch waits for the connected render: a dead render has no socket to patch, and the
  # connected mount's handle_params/3 lands here again and patches then.
  #
  # RE390 — screenshots live in `ai_result`, which the light card lacks: while the body is still
  # loading a screenshot request is kept as-is (`viewer_pending?/1`, the drawer's skeleton shows
  # meanwhile), and the async body fill's drop_stale_viewer/1 validates it.
  #
  # The replace patch is sent to ourselves rather than pushed in place: a patch pushed from the
  # connected MOUNT's handle_params/3 rides on the join reply, which a reload honours but no
  # handle_info-driven code path (nor LiveViewTest's assert_patch) ever sees. One message later
  # it is an ordinary patch from every caller — mount, a same-card patch, a card_upserted, the
  # async body fill.
  defp assign_viewer(socket, nil), do: assign(socket, :viewer, nil)
  defp assign_viewer(socket, :invalid), do: viewer_fallback(socket)
  defp assign_viewer(socket, viewer), do: socket |> assign(:viewer, viewer) |> drop_stale_viewer()

  defp viewer_fallback(%{assigns: %{selected_card: %Card{} = card}} = socket) do
    socket = assign(socket, :viewer, nil)

    if connected?(socket), do: send(self(), {:viewer_fallback, Cards.ref(socket.assigns.board, card)})

    socket
  end

  defp viewer_fallback(socket), do: assign(socket, :viewer, nil)

  # RE380 — the item on screen went away (a `card_upserted` or the async body fill replaced
  # `selected_card` with one whose section no longer holds its key): back to the drawer.
  defp drop_stale_viewer(%{assigns: %{viewer: nil}} = socket), do: socket

  defp drop_stale_viewer(socket) do
    if viewer_open?(socket.assigns) or viewer_pending?(socket.assigns), do: socket, else: viewer_fallback(socket)
  end

  # RE427 — note images come from the conversation, which the async body load fills too.
  defp viewer_pending?(%{viewer: %{section: section}, body_loading?: true}) when section in [:screenshots, :images],
    do: true

  defp viewer_pending?(_assigns), do: false

  # RE390 — whether the viewer is showing: one is requested AND its key is among the open card's
  # items in that section. Every "is the viewer up" check reads this.
  defp viewer_open?(assigns), do: viewer_item(assigns) != nil

  # RE443 / RE446 — the setup chip and panel show while the board has a checklist that isn't
  # closed: unfinished, or finished with its "You're set up" box until Close setup.
  defp setup_shown?(%{closed?: false}), do: true
  defp setup_shown?(_none_or_closed), do: false

  # RE443 — only an unfinished checklist swaps the columns for the read-only checklist on phones
  # and hides the pager; a finished one must never hide the board. RE505 — nor a hidden one
  # (`closed?`): a phone then gets the columns and pager like a board with no setup.
  defp setup_unfinished?(%{finished?: false, closed?: false}), do: true
  defp setup_unfinished?(_none_finished_or_hidden), do: false

  # RE497 / RE505 — the ⋯ Setup item: while the checklist is shown, and while an unfinished one is
  # hidden (its grey `hidden · n of 7` chip reopens it). A finished-and-closed one has none.
  defp setup_menu_item?(%{closed?: false}), do: true
  defp setup_menu_item?(%{finished?: false}), do: true
  defp setup_menu_item?(_none_or_finished_and_closed), do: false

  # RE446 — the payoff callout: a callout to show, and a board in the DOM to pin it to.
  defp setup_callout?(%{setup_connect_mode: true}), do: false
  defp setup_callout?(%{setup: %{callout: %{}}} = assigns), do: board_in_dom?(%{assigns: assigns})
  defp setup_callout?(_assigns), do: false

  @board_bands_style "gap:22px;padding:16px 18px 18px 18px;align-items:stretch;background:var(--color-base-200);flex:1 1 auto;min-height:0;"

  # `display:flex` is inline only when setup is finished or absent; otherwise the classes own
  # `display` so `hidden` can win below 45rem.
  defp board_bands_style(setup) do
    if setup_unfinished?(setup), do: @board_bands_style, else: "display:flex;" <> @board_bands_style
  end

  # RE446 — the checklist the panel shows: in connect mode this member's connect (whatever the
  # board's own `closed?`), else the board's while it is shown; nil hides the panel.
  defp setup_panel_checklist(%{setup_connect_mode: true, setup_connect: connect}), do: connect
  defp setup_panel_checklist(%{setup: setup}), do: if(setup_shown?(setup), do: setup)

  defp user_name(user), do: user.name || user.email

  # RE446 — entering connect mode reads this member's connect checklist (an unsaved preview until
  # "Mint my key"; mounting never mints); leaving it drops it. Either way drops the shown-once key,
  # which belonged to the other panel. A params pass that keeps the mode changes nothing.
  defp assign_setup_connect(%{assigns: %{setup_connect_mode: mode}} = socket, mode), do: socket

  defp assign_setup_connect(socket, true) do
    %{board: board, current_scope: scope} = socket.assigns

    assign(socket,
      setup_connect_mode: true,
      setup_connect: Setup.connect_checklist(board, scope.user),
      setup_token: nil,
      setup_peeks: MapSet.new(),
      setup_minimized: false
    )
  end

  # RE505 — leaving also drops a connect-mode ⟨: the tab-only minimize must not hide the board's
  # own (shown) panel.
  defp assign_setup_connect(socket, false) do
    assign(socket,
      setup_connect_mode: false,
      setup_connect: nil,
      setup_token: nil,
      setup_peeks: MapSet.new(),
      setup_minimized: false
    )
  end

  # The connect checklist re-read: its machine's once minted, else the member's latest unfinished
  # machine or a fresh preview.
  defp read_setup_connect(%{setup_connect: %{machine_id: id}}) when is_integer(id), do: Setup.machine_checklist(id)
  defp read_setup_connect(%{board: board, current_scope: scope}), do: Setup.connect_checklist(board, scope.user)

  # Step 3 on a connect: the first click connects the machine, later ones re-mint its key.
  defp mint_connect_key(%{board: board, current_scope: scope, setup_connect: connect}) do
    case connect do
      %{machine_id: nil} -> Setup.connect_machine(board, scope.user)
      %{machine_id: id} -> Setup.remint_key(%SetupMachine{id: id, board_id: board.id}, scope.user)
    end
  end

  defp assign_connect_key(socket, {:ok, %{checklist: checklist, token: token}}),
    do: assign(socket, setup_connect: checklist, setup_token: token)

  defp assign_connect_key(socket, {:error, _reason}) do
    socket
    |> assign(:setup_connect, read_setup_connect(socket.assigns))
    |> put_flash(:error, @setup_moved_on)
  end

  defp recommended_llm, do: Enum.find(Setup.onboarding_llms(), & &1.recommended?).harness

  defp close_setup(socket), do: assign_setup_result(socket, Setup.close(socket.assigns.board))

  # A `Hamaca.Setup` payoff write's result: its checklist, else (none, or not finished) a re-read.
  defp assign_setup_result(socket, {:ok, checklist}), do: assign(socket, :setup, checklist)

  defp assign_setup_result(socket, {:error, _not_finished_or_none}),
    do: assign(socket, :setup, Setup.checklist(socket.assigns.board))

  defp assign_setup_key(socket, {:ok, %{checklist: checklist, token: token}}) do
    assign(socket, setup: checklist, setup_token: token)
  end

  defp assign_setup_key(socket, {:error, _reason}) do
    socket
    |> assign(:setup, Setup.checklist(socket.assigns.board))
    |> put_flash(:error, @setup_moved_on)
  end

  # The shown panel's checklist: the connect's in connect mode, else the board's.
  defp shown_setup(%{setup_connect_mode: true, setup_connect: connect}), do: connect
  defp shown_setup(%{setup: setup}), do: setup

  defp setup_step_finished?(nil, _id), do: false

  defp setup_step_finished?(%{steps: steps}, id),
    do: Enum.any?(steps, &(&1.id == id and &1.status in BoardSetupStep.finished_statuses()))

  # RE456 — the shown-once key stays while step 3 is current, or while its finished step's peek is
  # open (a key re-minted there).
  defp keep_setup_token?(shown, peeks) do
    key = Setup.step_id(:key)
    (shown && shown.current_id == key) || (MapSet.member?(peeks, key) and setup_step_finished?(shown, key))
  end

  defp setup_top_ids, do: for(%{parent: nil, id: id} <- Setup.steps(), do: id)

  defp toggle_setup_peek(socket, id) do
    peeks = socket.assigns.setup_peeks
    shown = shown_setup(socket.assigns)

    if MapSet.member?(peeks, id),
      do: socket |> assign(:setup_peeks, MapSet.delete(peeks, id)) |> closed_setup_peek(shown, id),
      else: socket |> assign(:setup_peeks, MapSet.put(peeks, id)) |> opened_setup_peek(shown, id)
  end

  # Step 2's peek starts on the current default, so its switch button starts disabled.
  defp opened_setup_peek(socket, %{llm: %{harness: harness}}, id) do
    if id == Setup.step_id(:llm), do: assign(socket, :setup_llm_selected, harness), else: socket
  end

  defp opened_setup_peek(socket, _shown, _id), do: socket

  # Closing a finished step 3's peek drops the key re-minted there.
  defp closed_setup_peek(socket, shown, id) do
    key = Setup.step_id(:key)
    if id == key and setup_step_finished?(shown, key), do: assign(socket, :setup_token, nil), else: socket
  end

  # RLY-234 / RE400 — the drawer's ‹ › cluster: server-driven on the web board drawer, or native
  # mode on the card host when the shell named its neighbors. Never while the viewer covers it.
  defp card_nav_enabled?(%{embed: embed, live_action: action, native_nav: native_nav} = assigns) do
    web? = not embed and action not in [:card, :story_map]
    native? = action == :card and native_nav != nil
    (web? or native?) and not viewer_open?(assigns)
  end

  defp viewer_item(%{viewer: %{section: section, key: key}, selected_card: %Card{}} = assigns),
    do: Enum.find(viewer_items(assigns, section), &(&1.key == key))

  defp viewer_item(_assigns), do: nil

  # RE390 — the viewer's section vocabulary, each spelled once.
  defp viewer_items(%{selected_card: card, attachment_types: types}, :mockups),
    do: CardMedia.mockup_items(card.mockups, types)

  defp viewer_items(%{selected_card: card, attachment_types: types}, :screenshots),
    do: CardMedia.screenshot_items(card.ai_result, types)

  # RE510 — a comment hidden for everyone (admin-hidden or suspended author), or one the viewer
  # reported and hasn't revealed with Show anyway, contributes no image: not to the items, the
  # `Images · N` count, prev/next, nor a viewer URL keyed to its attachment.
  defp viewer_items(%{note_image_comments: comments} = assigns, :images) do
    comments
    |> Enum.reject(&(Moderation.hidden_for_everyone?(&1) or ReportFlow.collapsed?(assigns, &1.id)))
    |> CardMedia.note_image_items()
  end

  defp viewer_label(:mockups), do: "Mockups"
  defp viewer_label(:screenshots), do: "Screenshots"
  defp viewer_label(:images), do: "Images"

  defp viewer_noun(:mockups), do: "Mockup"
  defp viewer_noun(:screenshots), do: "Screenshot"
  defp viewer_noun(:images), do: "Image"

  # RE427 — the images section's sheet and header: `Images · N`, filenames under the tiles,
  # `Image n of N`, and the note's byline. Mockups and screenshots keep the plain label.
  defp viewer_section_attrs(%{viewer: %{section: :images}} = assigns) do
    items = viewer_items(assigns, :images)
    current = viewer_item(assigns) || %{}

    %{
      label: "#{viewer_label(:images)} · #{length(items)}",
      count_noun: viewer_noun(:images),
      show_captions: true,
      byline: Map.get(current, :byline)
    }
  end

  defp viewer_section_attrs(%{viewer: %{section: section}}), do: %{label: viewer_label(section)}

  # Card mode selects from the path (/cards/:ref); board mode from ?card=<ref>. In card mode
  # the selection is never nil'd — there is no board behind the drawer to close back to.
  defp card_ref(:card, params), do: params["ref"]
  defp card_ref(_action, params), do: params["card"]

  # Opening a card is the search's terminal action, so the box empties and the popover closes
  # here rather than at each call site — the result link, Enter, and a deep link all patch
  # through handle_params/3.
  defp maybe_clear_search(socket, nil), do: socket
  defp maybe_clear_search(socket, _ref), do: assign_search(socket, "")

  # RE326 — the ref of the card the drawer is showing, or nil when it is closed. It reads the
  # resolved @selected_card rather than the raw URL param, so `?card=my2` and `?card=MY2` are the
  # same card and an unknown ref reads as a close. Before the first handle_params/3 there is no
  # :selected_card assign at all, which is a closed drawer too.
  defp selected_ref(%{assigns: %{selected_card: %Card{} = card, board: board}}), do: Cards.ref(board, card)
  defp selected_ref(_socket), do: nil

  # RE389 — whether a board is rendered behind the drawer. Embed and card mode have no board in
  # the DOM, so nothing there is highlighted, re-inserted, scrolled or focused. The one home of
  # that exemption: open_ref/1, reinsert_open_pair/3, maybe_push_card_focus/3 and
  # maybe_push_card_scroll/3 all ask it.
  defp board_in_dom?(%{assigns: %{embed: true}}), do: false
  defp board_in_dom?(%{assigns: %{live_action: :card}}), do: false
  defp board_in_dom?(_socket), do: true

  # RE389 — the ref the board renders as open (data-open): the drawer's card, or nil when no
  # board is in the DOM (board_in_dom?/1).
  defp open_ref(socket), do: if(board_in_dom?(socket), do: selected_ref(socket))

  # RE326 — board focus follows the drawer. Every open, switch and close is a URL change that
  # lands in handle_params/3 (chevron, ←/→, scrim, Esc/✕, archive, browser back/forward), so the
  # rule lives here once, as a table of the selection before → after (RE389 adds the open
  # highlight column — kanban stream items only re-render when re-inserted):
  #
  #                      focus / scroll                       open highlight (reinsert_open_pair/3)
  #                      (maybe_push_card_focus/3,
  #                       maybe_push_card_scroll/3)
  #   embed / card mode  never: no board in the DOM (board_in_dom?/1, for both columns)
  #   nil → A            push scroll_card: reveal the card,   re-insert A
  #                      never focus it — a click already
  #                      focused A, and a search result or
  #                      deep link must not steal focus
  #   A → A              no push                              nothing
  #   A → nil (close)    focus A, so Tab carries on from      re-insert A
  #                      the last card viewed
  #   A → B (switch)     focus B, which the hook scrolls      re-insert A and B
  #                      into view (block: "nearest")
  #
  # BoardDnD and StoryMapDnD both no-op when the ref isn't rendered (just archived, filtered out).
  defp maybe_push_card_focus(socket, previous_ref, ref) do
    if board_in_dom?(socket), do: push_focus_change(socket, previous_ref, ref), else: socket
  end

  defp push_focus_change(socket, nil, _ref), do: socket
  defp push_focus_change(socket, ref, ref), do: socket
  defp push_focus_change(socket, previous_ref, nil), do: push_card_focus(socket, previous_ref)
  defp push_focus_change(socket, _previous_ref, ref), do: push_card_focus(socket, ref)

  # RE389 — the nil → A row of the table above: scroll the opened card into view, focus untouched.
  defp maybe_push_card_scroll(socket, nil, ref) when is_binary(ref) do
    if board_in_dom?(socket), do: push_card_scroll(socket, ref), else: socket
  end

  defp maybe_push_card_scroll(socket, _previous_ref, _ref), do: socket

  # RE389 — re-insert the before and after cards so both re-render against the new @open_ref
  # (assigned just before). Each is refetched, never the possibly stale @selected_card struct, and
  # restreamed only when the board renders it: unarchived, in a loaded stage, and — through
  # upsert_card_stream/3's terminal branch — inside the Done window.
  defp reinsert_open_pair(socket, previous, card) do
    if board_in_dom?(socket), do: reinsert_changed_pair(socket, previous, card), else: socket
  end

  defp reinsert_changed_pair(socket, %Card{id: id}, %Card{id: id}), do: socket

  defp reinsert_changed_pair(socket, previous, card) do
    [previous, card]
    |> Enum.filter(&match?(%Card{}, &1))
    |> Enum.reduce(socket, &reinsert_board_card(&2, &1.id))
  end

  defp reinsert_board_card(socket, card_id) do
    case Cards.get_card(socket.assigns.board, card_id) do
      %Card{} = card ->
        if is_nil(card.archived_at) and find_stage_by_id(socket, card.stage_id),
          # %{}: upsert_card_stream/3 reads cards_by_stage only via the terminal window, which ignores it.
          do: upsert_card_stream(socket, card, %{}),
          else: socket

      nil ->
        socket
    end
  end

  # The one place the `focus_card` hook event is named: create_card and the drawer focus rule
  # above both push it.
  defp push_card_focus(socket, ref), do: push_event(socket, "focus_card", %{ref: ref})

  # RE389 — the one place the scroll-only `scroll_card` hook event is named (maybe_push_card_scroll/3).
  defp push_card_scroll(socket, ref), do: push_event(socket, "scroll_card", %{ref: ref})

  # RLY-68 — the async heavy-body fetch kicked off by
  # maybe_start_body_load/4. Compares the result's card id against the
  # live selected_card so a fill that resolves after the user has since
  # switched cards (or closed the drawer) is dropped instead of
  # overwriting the wrong content.
  @impl true
  def handle_async(:load_card_body, {:ok, result}, socket) do
    %{card_id: card_id, card: card, activity: activity, conversation: conversation} = result

    case socket.assigns.selected_card do
      %Card{id: ^card_id} ->
        runs = Runs.list_runs_for_card(card)
        latest = List.first(runs)
        default_tab = default_drawer_tab(card, latest)
        # RE500 — the drawer lists the supporters other than the requester.
        {supporters, supporter_count} = Votes.supporters(card, 5, exclude_user_id: card.created_by_user_id)

        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> drop_unchanged_drafts(card)
         |> assign(:body_loading?, false)
         |> assign(:question, latest_question(card, activity))
         |> assign(:answer_questions, latest_questions(card, activity))
         |> assign(:answer_step, 0)
         |> assign(:answer_values, %{})
         |> reset_images(:answer_images)
         |> assign_review(card)
         |> assign_card_runs(runs)
         |> assign_in_flight_task(card, :refresh)
         |> assign(:drawer_tab, default_tab)
         |> assign(:note_mode, :note)
         |> assign_steer(card)
         |> assign(:drawer_supporters, supporters)
         |> assign(:drawer_supporter_count, supporter_count)
         |> assign(:dependency_input, "")
         |> assign(:dependency_adding?, false)
         |> assign_card_dependencies(card)
         |> stream_notes(conversation)
         |> stream(:activity, activity, reset: true)
         |> drop_stale_viewer()}

      _stale ->
        {:noreply, socket}
    end
  end

  def handle_async(:load_card_body, {:exit, reason}, socket) do
    Logger.warning("optimistic drawer body load failed: #{inspect(reason)}")
    {:noreply, assign(socket, :body_loading?, false)}
  end

  # RE507 — the task-editing events that write or open an editing surface; each re-checks the run
  # lock and archived state (see their handle_event clause).
  @guarded_task_events ~w(
    open_task_menu edit_task save_task move_task confirm_delete_task delete_task
    start_add_task save_new_task
  )

  # RE502 — the story-map selection's events; see the read-only clause above their handlers.
  @selection_events ~w(
    toggle_card_selection toggle_selection_group clear_card_selection
    open_bulk_menu close_bulk_menu story_map_selection_escape filter_bulk_menu
  )

  @impl true
  def handle_event(event, _params, %{assigns: %{read_only?: true}} = socket) when event in ~w(
        compose create_card move_card assign_card unassign_card compose_cell create_card_in_cell
        save_card_title save_card_tag
        save_card_description draft_field discard_draft
        save_card_acceptance_criteria save_card_spec save_card_plan
        add_owner remove_owner take_over post_comment answer_input
        answer_select answer_custom answer_commit answer_next answer_back answer_goto answer_submit
        review_approve review_reject retry_card retry_run advance_run confirm_move cancel_move
        bulk_move_stage bulk_move_release bulk_move_step bulk_move_confirm bulk_move_keep
        archive_card restore_card toggle_sub_task restart_one
        edit_task save_task move_task confirm_delete_task delete_task start_add_task save_new_task
        open_task_menu
        story_map_add_activity story_map_add_step story_map_add_release story_map_draft_submit
        story_map_rename_start story_map_rename_change story_map_rename_submit
        story_map_rename_cancel story_map_delete story_map_reorder
        talk_send talk_stop talk_clear talk_slash
        setup_choose_llm setup_mint_key setup_key_saved setup_toggle_peek setup_switch_llm
      ) do
    {:noreply, put_flash(socket, :error, read_only_flash(socket.assigns.billing_notice))}
  end

  # RE443 — the setup wizard. The picker's selection is per socket; choosing it (step 2) and
  # re-minting the key (step 3) hold the returned token ONLY in this socket's assigns.
  def handle_event("setup_select_llm", %{"llm" => harness}, socket) do
    case Setup.onboarding_llm(harness) do
      %{enabled?: true} -> {:noreply, assign(socket, :setup_llm_selected, harness)}
      _unknown_or_disabled -> {:noreply, socket}
    end
  end

  def handle_event("setup_choose_llm", %{"llm" => harness}, socket) do
    %{board: board, current_scope: scope} = socket.assigns
    {:noreply, assign_setup_key(socket, Setup.choose_llm(board, scope.user, harness))}
  end

  # RE456 — a finished step's peek, per socket: no domain call, nothing persisted or broadcast.
  # Opening step 2's starts its picker on the current default; closing a finished step 3's drops
  # the key re-minted there. Anything but a top-level step id is ignored.
  def handle_event("setup_toggle_peek", %{"step" => id}, socket) do
    if id in setup_top_ids(), do: {:noreply, toggle_setup_peek(socket, id)}, else: {:noreply, socket}
  end

  def handle_event("setup_switch_llm", %{"llm" => harness}, socket) do
    %{board: board, current_scope: scope} = socket.assigns

    case Setup.switch_llm(board, scope.user, harness) do
      {:ok, checklist} ->
        {:noreply, assign(socket, setup: checklist, setup_llm_selected: harness)}

      {:error, _reason} ->
        {:noreply, socket |> assign(:setup, Setup.checklist(board)) |> put_flash(:error, @setup_moved_on)}
    end
  end

  def handle_event("setup_mint_key", _params, %{assigns: %{setup_connect_mode: true, setup_connect: %{}}} = socket),
    do: {:noreply, assign_connect_key(socket, mint_connect_key(socket.assigns))}

  def handle_event("setup_mint_key", _params, socket) do
    %{board: board, current_scope: scope} = socket.assigns
    {:noreply, assign_setup_key(socket, Setup.remint_key(board, scope.user))}
  end

  # RE455 — "I've saved it — next" finishes step 3 (saved, unconfirmed) and drops the shown-once key
  # in the reply itself: the `{:setup_changed, _}` broadcast lands after it. An unsaved connect has
  # no machine (and no key on screen) to save.
  def handle_event("setup_key_saved", _params, %{assigns: %{setup_connect_mode: true, setup_connect: %{}}} = socket) do
    %{board: board, setup_connect: connect} = socket.assigns

    case connect do
      %{machine_id: nil} ->
        {:noreply, assign_connect_key(socket, {:error, :not_current})}

      %{machine_id: id} ->
        case Setup.key_saved(%SetupMachine{id: id, board_id: board.id}) do
          {:ok, checklist} -> {:noreply, assign(socket, setup_connect: checklist, setup_token: nil)}
          {:error, _reason} = error -> {:noreply, assign_connect_key(socket, error)}
        end
    end
  end

  def handle_event("setup_key_saved", _params, socket) do
    case Setup.key_saved(socket.assigns.board) do
      {:ok, checklist} -> {:noreply, assign(socket, setup: checklist, setup_token: nil)}
      {:error, _reason} = error -> {:noreply, assign_setup_key(socket, error)}
    end
  end

  def handle_event("setup_toggle_explanations", _params, socket) do
    scope = socket.assigns.current_scope

    case Accounts.set_setup_explanations_hidden(scope.user, not socket.assigns.setup_hide_explanations) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:current_scope, %{scope | user: user})
         |> assign(:setup_hide_explanations, user.setup_explanations_hidden)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Couldn't save that preference. Try again.")}
    end
  end

  # RE505 — ⟨ hides the board's setup for everyone (`Hamaca.Setup.hide/1`, delivered to every view
  # by `{:setup_changed, _}`); ⋯ Setup reopens it for everyone. Hiding isn't a board edit, so an
  # archived board allows it, like `setup_close`. In connect mode ⟨ only minimizes this tab: the
  # board's own setup is not this member's to hide.
  def handle_event("setup_minimize", _params, %{assigns: %{setup_connect_mode: true}} = socket),
    do: {:noreply, assign(socket, :setup_minimized, true)}

  def handle_event("setup_minimize", _params, socket),
    do: {:noreply, assign_setup_result(socket, Setup.hide(socket.assigns.board))}

  def handle_event("setup_open", _params, socket) do
    socket = assign_setup_result(socket, Setup.reopen(socket.assigns.board))
    {:noreply, assign(socket, :setup_minimized, false)}
  end

  # RE446 — the payoff. Close setup and Got it close it for every viewer (`{:setup_changed, _}`);
  # Watch it work also opens the claimed card. Closing the wizard isn't a board edit, so an
  # archived board allows it too.
  # In connect mode, Close setup only leaves connect mode: the board's own setup is not this
  # member's to close.
  def handle_event("setup_close", _params, %{assigns: %{setup_connect_mode: true}} = socket),
    do: {:noreply, push_patch(socket, to: ~p"/board/#{socket.assigns.board.slug}")}

  def handle_event("setup_close", _params, socket), do: {:noreply, close_setup(socket)}

  def handle_event("setup_callout_watch", _params, socket) do
    %{board: board, setup: setup} = socket.assigns
    ref = setup && setup.callout && setup.callout.card_ref
    socket = close_setup(socket)
    {:noreply, if(ref, do: push_patch(socket, to: ~p"/board/#{board.slug}?card=#{ref}"), else: socket)}
  end

  # Already in connect mode (a finished connect), the patch keeps the mode, so start the next
  # machine here: the member's next connect is an unsaved preview.
  def handle_event("setup_connect_another", _params, socket) do
    %{board: board, current_scope: scope, setup_connect_mode: connect_mode} = socket.assigns

    socket =
      if connect_mode,
        do: assign(socket, setup_connect: Setup.connect_checklist(board, scope.user), setup_token: nil),
        else: socket

    {:noreply, push_patch(socket, to: ~p"/board/#{board.slug}?setup=connect")}
  end

  # RE469 — unarchiving adds a counted board, so a Free owner at the limit is refused; a restore
  # re-derives the owner's other open pages (Boards, Billing, their other boards).
  def handle_event("restore_board", _params, socket) do
    board = socket.assigns.board

    if Billing.can_add_board?(board.owner_id) do
      {:ok, _board} = Boards.unarchive_board(board)
      _ = Billing.broadcast_changed(board.owner_id)
      {:noreply, reload_board(socket)}
    else
      {:noreply, put_flash(socket, :error, "Free includes one board. Upgrade, or archive another board first.")}
    end
  end

  # RE471 — switch the owner's editable Free board to this one. Only the owner, only this board
  # (the component's `board-id` must name it); `choose_free_board/2` refuses anything uncounted.
  # Its broadcast re-derives every other open session; this one re-derives in place.
  def handle_event("open_make_editable", _params, socket),
    do: {:noreply, assign(socket, :make_editable_confirm?, socket.assigns.board_owner?)}

  def handle_event("cancel_make_editable", _params, socket),
    do: {:noreply, assign(socket, :make_editable_confirm?, false)}

  def handle_event("confirm_make_editable", %{"board-id" => board_id}, socket) do
    %{board: board, board_owner?: owner?, current_scope: scope} = socket.assigns
    socket = assign(socket, :make_editable_confirm?, false)

    cond do
      not owner? ->
        {:noreply, socket}

      board_id != to_string(board.id) ->
        {:noreply, put_flash(socket, :error, FreeBoardComponents.not_counted_message())}

      true ->
        case Billing.choose_free_board(scope.user, board.id) do
          {:ok, _account} ->
            {:noreply, assign_read_only(socket, board)}

          {:error, :not_counted} ->
            {:noreply, put_flash(socket, :error, FreeBoardComponents.not_counted_message())}
        end
    end
  end

  def handle_event("compose", %{"stage-id" => stage_id}, socket) do
    {:noreply,
     socket
     |> assign(:composing_stage_id, String.to_integer(stage_id))
     |> assign(:compose_form, empty_compose_form())}
  end

  def handle_event("cancel_compose", _params, socket) do
    {:noreply, assign(socket, :composing_stage_id, nil)}
  end

  # RE504 — reveal the next done_weeks_per_page/0 non-empty weeks of the terminal Done column:
  # move done_cutoff back to the start of the oldest of them and re-derive the terminal stream
  # (reset keeps only the revealed weeks in the DOM). With nothing older the cutoff stays put.
  def handle_event("load_more_done_weeks", %{"stage-id" => stage_id}, socket) do
    stage_id = String.to_integer(stage_id)
    %{terminal_stage_id: terminal_id, done_cutoff: cutoff, viewer_zone: zone} = socket.assigns

    if stage_id == terminal_id and cutoff != nil do
      terminal = find_stage_by_id(socket, stage_id)
      older = Cards.older_done_cutoff(terminal, cutoff, zone, Cards.done_weeks_per_page())

      {:noreply,
       socket
       |> assign(:done_cutoff, older || cutoff)
       |> stream_stage(stage_id, %{}, reset: true)}
    else
      {:noreply, socket}
    end
  end

  # Tracks the composer's live value server-side (LiveView only patches the
  # client DOM when a tracked assign's rendered value actually changes). Without
  # this, the server's view of the input is always "" before and after create,
  # so resetting to empty_compose_form/0 in create_card is a no-op diff and the
  # just-submitted text is left showing in the browser.
  def handle_event("validate_card", %{"card" => card_params}, socket) do
    {:noreply, assign(socket, :compose_form, to_form(card_params, as: :card))}
  end

  def handle_event("create_card", %{"stage_id" => stage_id, "card" => card_params}, socket) do
    stage = find_stage(socket, stage_id)

    case stage && Cards.create_card(stage, card_params, current_actor(socket)) do
      nil ->
        {:noreply, socket}

      {:ok, card} ->
        {:noreply,
         socket
         |> insert_created_card(card)
         |> update(:stage_counts, &Map.update!(&1, stage.id, fn count -> count + 1 end))
         |> assign(:compose_form, empty_compose_form())
         |> push_card_focus(Cards.ref(socket.assigns.board, card))}

      {:error, changeset} ->
        {:noreply, assign(socket, :compose_form, to_form(changeset))}
    end
  end

  # RLY-94 — in embed mode a card tap escapes the webview: the shell pushes the
  # native CardScreen (BOARD-03) instead of the in-webview drawer opening. On web
  # (non-embed) the drawer keeps working at every width.
  # RE460 — a paused (or, RE469, read-only-on-Free) board opens no card.
  def handle_event("select_card", _params, %{assigns: %{plan_read_only?: true}} = socket) do
    {:noreply, socket}
  end

  def handle_event("select_card", %{"ref" => ref}, %{assigns: %{embed: true}} = socket) do
    {:noreply, push_card_tap(socket, ref)}
  end

  def handle_event("select_card", %{"ref" => ref}, socket) do
    {:noreply, push_patch(socket, to: card_path(socket.assigns, ref))}
  end

  # RE281 — Esc is layered inside the drawer: an open header popover swallows the first Esc
  # and closes, leaving the drawer up; only once nothing is open does Esc reach the drawer
  # itself. These clauses sit ABOVE the card-mode clause on purpose — /cards/:ref never
  # closes the drawer, but Esc must still close a popover there.
  def handle_event("close_drawer", _params, %{assigns: %{stage_menu_open: true}} = socket) do
    {:noreply, close_header_popovers(socket)}
  end

  def handle_event("close_drawer", _params, %{assigns: %{overflow_open: true}} = socket) do
    {:noreply, close_header_popovers(socket)}
  end

  # RE507 — a task's ⋯ menu and its inline delete confirm are layers too. (The task editor and
  # the add row stop Esc themselves in CommitField.)
  def handle_event("close_drawer", _params, %{assigns: %{task_menu_id: id}} = socket) when not is_nil(id) do
    {:noreply, assign(socket, :task_menu_id, nil)}
  end

  def handle_event("close_drawer", _params, %{assigns: %{confirm_delete_task_id: id}} = socket) when not is_nil(id) do
    {:noreply, assign(socket, :confirm_delete_task_id, nil)}
  end

  # Card mode (/cards/:ref) has no board behind the drawer to close back to — the native
  # back chevron owns dismissal (RLY-87).
  def handle_event("close_drawer", _params, %{assigns: %{live_action: :card}} = socket) do
    {:noreply, socket}
  end

  def handle_event("close_drawer", _params, socket) do
    {:noreply, push_patch(socket, to: board_path(socket.assigns))}
  end

  # RLY-227 — step to the prev/next card in the open card's stage column. The refs
  # come from @prev_ref/@next_ref (Cards.stage_neighbors/2); a nil neighbor is a
  # no-op, which is the authoritative "stop at the column's ends" — held here
  # regardless of client state (disabled chevron, swipe bounce, or arrow key).
  def handle_event("prev_card", _params, socket) do
    {:noreply, navigate_neighbor(socket, socket.assigns.prev_ref)}
  end

  def handle_event("next_card", _params, socket) do
    {:noreply, navigate_neighbor(socket, socket.assigns.next_ref)}
  end

  # RE380 / RE390 — step through the open section's items. A nil neighbor (either end, or no viewer open)
  # is a no-op: the server owns the clamp, whatever the client's disabled ‹ › or swipe said.
  # Switching replaces the history entry, so one browser Back leaves the viewer.
  def handle_event("mockup_prev", _params, socket) do
    {:noreply, navigate_viewer(socket, viewer_neighbor(socket.assigns, -1))}
  end

  def handle_event("mockup_next", _params, socket) do
    {:noreply, navigate_viewer(socket, viewer_neighbor(socket.assigns, 1))}
  end

  # Esc in the viewer: back to the card's drawer, as a history push (unlike switching).
  def handle_event("mockup_back", _params, %{assigns: %{viewer: %{}}} = socket) do
    ref = Cards.ref(socket.assigns.board, socket.assigns.selected_card)
    {:noreply, push_patch(socket, to: viewer_back_path(socket.assigns, ref))}
  end

  def handle_event("mockup_back", _params, socket), do: {:noreply, socket}

  def handle_event("retry_card", %{"ref" => ref}, socket) do
    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         {:ok, _card} <- Cards.retry(card, current_actor(socket)) do
      # The {:card_log_appended, ...} + {:card_upserted, ...} broadcasts update this
      # session's strip/timeline like any other subscriber's — nothing local to assign.
      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("archive_card", %{"ref" => ref}, socket) do
    socket = close_header_popovers(socket)

    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         {:ok, archived} <- Cards.archive_card(card, current_actor(socket)) do
      socket = socket |> apply_archive(archived) |> leave_card("#{Cards.ref(socket.assigns.board, archived)} archived")
      {:noreply, flash_archived(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("restore_card", %{"ref" => ref}, socket) do
    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         {:ok, _restored} <- Cards.unarchive_card(card, current_actor(socket)) do
      # unarchive broadcasts {:card_upserted, card}; this session's own
      # handle_info re-inserts the card + recomputes counts. Locally just
      # refresh the archived count, close the modal, and flash.
      {:noreply,
       socket
       |> assign_archived_count()
       |> assign(:archived_open, false)
       |> put_flash(:info, "Card restored.")}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("open_archived", _params, socket) do
    {:noreply,
     socket
     |> assign(:archived_open, true)
     |> assign(:archived_cards, Cards.list_archived_cards(socket.assigns.board))}
  end

  def handle_event("close_archived", _params, socket) do
    {:noreply, assign(socket, :archived_open, false)}
  end

  def handle_event("open_logs", _params, socket) do
    if connected?(socket), do: AgentLog.subscribe(socket.assigns.board.id)

    {:noreply,
     socket
     |> assign(:logs_open, true)
     |> assign(:agent_log_ids, [])
     |> stream(:agent_logs, [], reset: true)}
  end

  def handle_event("close_logs", _params, socket) do
    AgentLog.unsubscribe(socket.assigns.board.id)

    {:noreply,
     socket
     |> assign(:logs_open, false)
     |> assign(:agent_log_ids, [])
     |> stream(:agent_logs, [], reset: true)}
  end

  # A row click: close the modal and open that card — bridged to the shell in embed
  # mode (RLY-94), the URL-driven drawer otherwise.
  def handle_event("open_archived_card", %{"ref" => ref}, %{assigns: %{embed: true}} = socket) do
    {:noreply, socket |> assign(:archived_open, false) |> push_card_tap(ref)}
  end

  def handle_event("open_archived_card", %{"ref" => ref}, socket) do
    {:noreply,
     socket
     |> assign(:archived_open, false)
     |> push_patch(to: card_path(socket.assigns, ref))}
  end

  # RE247 — the stalled dialog. Naming the cards is the whole point, so the list is refetched
  # at open time rather than rendered from whatever the last run-event flush cached.
  def handle_event("open_stalled", _params, socket) do
    {:noreply, socket |> assign_stalled() |> assign(stalled_open: true, stalled_error: nil)}
  end

  def handle_event("close_stalled", _params, socket) do
    {:noreply, assign(socket, stalled_open: false, stalled_error: nil)}
  end

  # A row click: close the modal and open that card — bridged to the shell in embed mode
  # (RLY-94), the URL-driven drawer otherwise. Mirrors "open_archived_card" exactly.
  def handle_event("open_stalled_card", %{"ref" => ref}, %{assigns: %{embed: true}} = socket) do
    {:noreply, socket |> assign(:stalled_open, false) |> push_card_tap(ref)}
  end

  def handle_event("open_stalled_card", %{"ref" => ref}, socket) do
    {:noreply,
     socket
     |> assign(:stalled_open, false)
     |> push_patch(to: card_path(socket.assigns, ref))}
  end

  # One move path, two entry points (drag-and-drop hook and the drawer's
  # "Move to…" menu). `index` is the 0-based drop index among the target
  # stage's other cards; when omitted (drawer) the card appends to the
  # bottom. Anything that doesn't resolve on THIS board is a silent no-op.
  # RE506 — only the DnD hook sends `"drag" => true` (a JSON boolean); a drag that lands
  # opens its collapsed target lane for this session. The drawer never sends it.
  def handle_event("move_card", %{"ref" => ref, "stage_id" => stage_id} = params, socket) do
    socket = close_header_popovers(socket)
    drag? = params["drag"] == true

    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         %Stage{} = stage <- resolve_stage(socket, stage_id),
         index when is_integer(index) <- resolve_index(params, socket, stage) do
      move_or_prompt(socket, ref, card, stage, index, drag?)
    else
      _ -> {:noreply, socket}
    end
  end

  # RE262 — a story-map drop. The client sends the target cell's column and lane keys, which
  # HamacaWeb.StoryMapGrid (their one definition) decodes; the activity is derived from the step
  # by StoryMap.assign_card/2, so a drop never sends one. `index` is the 0-based slot within the
  # cell, the same contract move_card uses. Every failure is a silent no-op — an unknown ref, an
  # undecodable key, or a foreign id — the contract move_card already uses for a stale drop.
  #
  # The re-render is NOT done here: the write broadcasts {:card_upserted, card}, and this socket
  # receives its own echo, whose handle_info already runs refresh_story_map/1. One path, so a
  # second tab and the acting tab can never disagree.
  def handle_event("assign_card", %{"ref" => ref, "column" => column, "lane" => lane} = params, socket) do
    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         {:ok, placement} <- StoryMapGrid.decode_placement(column, lane),
         {:ok, _assigned} <-
           StoryMap.assign_card(
             card,
             placement
             |> merged_drop_attrs(column, card, socket.assigns.story_steps)
             |> Map.put(:position, parse_int(params["index"]))
           ) do
      {:noreply, socket}
    else
      _other -> {:noreply, socket}
    end
  end

  def handle_event("unassign_card", %{"ref" => ref}, socket) do
    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         {:ok, _cleared} <- StoryMap.unassign_card(card) do
      # The artboard's `onTrayDrop` sets `trayOpen:true` (line ~565): a drop onto the collapsed
      # 42px rail expands it, so the card you just unmapped is visible where it landed.
      #
      # RE257 — the tray is a SHARED view setting, so this writes through put_view/3 and this
      # socket re-renders from the write's own broadcast, exactly like
      # "toggle_story_map_tray". An optimistic local assign here would be a SECOND writer of
      # one piece of state: the dropper's tray would open while every other viewer's (and the
      # persisted row) stayed collapsed, and nothing would ever reconcile them.
      log_view_write(StoryMap.put_view(socket.assigns.board, "tray_open", true), "tray_open")
      {:noreply, socket}
    else
      _other -> {:noreply, socket}
    end
  end

  # RE262 — the inline ＋ in a story-map cell. `story_map_compose` holds the open cell's
  # {column_key, lane_key}; the form is the board's own :compose_form, so one composer is open
  # anywhere on this socket at a time and "validate_card" already tracks its value server-side
  # (without that, resetting to empty_compose_form/0 below is a no-op diff and the
  # just-submitted text stays in the browser).
  def handle_event("compose_cell", %{"column" => column, "lane" => lane}, socket) do
    {:noreply,
     socket
     |> assign(:story_map_compose, {column, lane})
     |> assign(:compose_form, empty_compose_form())}
  end

  def handle_event("cancel_compose_cell", _params, socket) do
    {:noreply, assign(socket, :story_map_compose, nil)}
  end

  # The create-then-place write (and its soft race handling) is StoryMap.create_card_in_cell/4,
  # shared with the agent API (RE526). Both writes broadcast: the board's {:card_upserted, _}
  # stream surgery puts the card in the intake column live, and refresh_story_map/1 puts it in
  # the cell. On success the composer reopens empty in the same cell (Q4), so a whole cell can be
  # typed without touching the mouse; Esc, the ✕ or a click away closes it. A blank title fails
  # Cards.create_card/3's changeset: no card is created and the composer stays open showing the
  # error.
  def handle_event("create_card_in_cell", %{"column" => column, "lane" => lane, "card" => card_params}, socket) do
    with {:ok, placement} <- StoryMapGrid.decode_placement(column, lane),
         {:ok, _card} <-
           StoryMap.create_card_in_cell(socket.assigns.board, card_params, placement, current_actor(socket)) do
      {:noreply,
       socket
       |> assign(:story_map_compose, {column, lane})
       |> assign(:compose_form, empty_compose_form())}
    else
      {:error, %Ecto.Changeset{} = changeset} -> {:noreply, assign(socket, :compose_form, to_form(changeset))}
      _other -> {:noreply, socket}
    end
  end

  # RLY-217 — the user confirmed a stranding move: cancel the run (frees its runner slot via the
  # existing revoke/release path) THEN apply the now-safe move. After cancel the run is terminal,
  # so move_card no longer refuses. cancel_run/2 logs the "run cancelled" timeline entry,
  # credited to the human who confirmed it (RE309) rather than to the agent.
  def handle_event("confirm_move", _params, %{assigns: %{pending_move: %{} = pm}} = socket) do
    socket = assign(socket, :pending_move, nil)

    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, pm.ref),
         %Stage{} = stage <- resolve_stage(socket, pm.target_stage_id),
         %Run{} = run <- Runs.get_run(pm.run_id) do
      _ = Runs.cancel_run(run, actor: current_actor(socket))
      reveal = if pm.drag?, do: drop_reveal(socket, stage)

      case Cards.move_card(card, stage, pm.index, current_actor(socket)) do
        {:ok, moved} -> {:noreply, socket |> apply_move(card.stage_id, moved) |> reveal_drop_target(stage, reveal)}
        _error -> {:noreply, socket}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("confirm_move", _params, socket), do: {:noreply, socket}

  # RLY-217 — the user declined: the card never moved. Clear the intent and restream the affected
  # lanes so the board is pristine (belt-and-suspenders; the DnD hook never mutates the DOM list).
  def handle_event("cancel_move", _params, %{assigns: %{pending_move: %{} = pm}} = socket) do
    {:noreply,
     socket
     |> assign(:pending_move, nil)
     |> restream_lanes([pm.source_stage_id, pm.target_stage_id])}
  end

  def handle_event("cancel_move", _params, socket), do: {:noreply, socket}

  # MMF 12c — clicking a collapsed stage strip force-opens it for this session only
  # (a MapSet in the socket; not persisted, not broadcast). RLY-111: also clears any
  # session re-collapse, so force_open and stage_force_closed never both hold one id.
  # RLY-145: restream everything the expand reveals — stream items are consumed at
  # render time, so cards streamed while the stage was collapsed never reached the
  # DOM and the revealed containers would otherwise come up empty.
  def handle_event("expand_stage", %{"stage-id" => stage_id}, socket) do
    case resolve_stage(socket, stage_id) do
      nil ->
        {:noreply, socket}

      %Stage{id: id} ->
        {:noreply, open_stage(socket, id)}
    end
  end

  # RLY-94 — the BoardPager hook reports whether the phone-width pager is active
  # (below --breakpoint-drawer). RE377: a collapsed stage stays collapsed in pager mode
  # but renders as a compact row list, whose stream containers the desktop strip never
  # had — so turning the pager on (false → true) restreams every collapsed stage's lanes
  # (stream items are consumed at render time; see expand_stage, RLY-145). A repeat, or
  # turning it off (strips render no cards), needs no restream.
  def handle_event("pager", %{"active" => active}, socket) when is_boolean(active) do
    turning_on? = active and not socket.assigns.pager_mode
    socket = assign(socket, :pager_mode, active)

    if turning_on? do
      {:noreply, restream_lanes(socket, collapsed_lane_ids(socket))}
    else
      {:noreply, socket}
    end
  end

  # RLY-111/RLY-145 — clicking an expanded stage's name collapses it for this
  # session, without a reload. Works on every stage; complementary to expand_stage.
  # RE377: in pager mode the collapsed stage renders compact rows from its streams,
  # so re-send its lanes (the same restream expand_stage does).
  def handle_event("collapse_stage", %{"stage-id" => stage_id}, socket) do
    case parse_int(stage_id) do
      nil ->
        {:noreply, socket}

      id ->
        {:noreply,
         socket
         |> update(:force_open, &MapSet.delete(&1, id))
         |> update(:stage_force_closed, &MapSet.put(&1, id))
         |> restream_lanes([id | sublane_ids(socket, id)])}
    end
  end

  # RLY-1 items 2 & 3 — a lane header/strip click flips that lane's collapse state
  # for this session only. force_open and force_closed are complementary: entering
  # one clears the other, so a lane is never forced both ways at once.
  def handle_event("toggle_collapse", %{"stage-id" => stage_id}, socket) do
    case resolve_stage(socket, stage_id) do
      %Stage{id: id} = stage ->
        lane = stage_lane(stage)

        collapsed? =
          lane_collapsed?(id, lane, socket.assigns.stage_counts, socket.assigns.force_open, socket.assigns.force_closed)

        socket =
          if collapsed? do
            open_lane(socket, id)
          else
            socket
            |> update(:force_open, &MapSet.delete(&1, id))
            |> update(:force_closed, &MapSet.put(&1, id))
          end

        {:noreply, socket}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("edit_title", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply,
     socket
     |> assign(:editing_title, true)
     |> assign(:title_form, to_form(%{"title" => card.title}, as: :card))}
  end

  def handle_event("edit_title", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_title", _params, socket) do
    {:noreply, assign(socket, :editing_title, false)}
  end

  def handle_event("save_card_title", %{"card" => card_params}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case Cards.update_card(card, card_params) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> assign(:editing_title, false)
         |> assign(:title_form, to_form(%{"title" => card.title}, as: :card))
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :title_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_title", _params, socket), do: {:noreply, socket}

  def handle_event("edit_tag", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply,
     socket
     |> assign(:editing_tag, true)
     |> assign(:tag_form, to_form(%{"tag" => card.tag || ""}, as: :card))
     |> assign(:tag_suggestions, Cards.list_board_tags(socket.assigns.board.id))}
  end

  def handle_event("edit_tag", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_tag", _params, socket) do
    {:noreply, assign(socket, editing_tag: false, tag_form: nil)}
  end

  def handle_event("save_card_tag", %{"card" => card_params}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case Cards.update_card(card, card_params) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> assign(:editing_tag, false)
         |> assign(:tag_form, nil)
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :tag_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_tag", _params, socket), do: {:noreply, socket}

  # RE93 — the rail edits the whole set, not one edge: the LiveView sends the full new ref list
  # to Cards.set_dependencies/4, which is the one write path the API and CLI also use. The
  # refusal is rendered INLINE under the input rather than as a flash, because it is about the
  # text you just typed.
  # The input's value is server-held (RE93): a bare uncontrolled <input> keeps whatever the user
  # typed after a successful add, because nothing in the re-rendered markup changes and morphdom
  # will not touch a `value` property it never wrote. Holding it in an assign is what lets the
  # success path empty the box — the same reason the comment and compose forms hold theirs.
  def handle_event("validate_dependency", %{"ref" => ref}, socket) do
    {:noreply,
     socket
     |> assign(:dependency_input, ref)
     |> assign(
       :dependency_suggestions,
       dependency_suggestions(socket.assigns.dependency_options, socket.assigns.card_dependencies, ref)
     )}
  end

  # RE474 — the embedded card's touch add box (Properties tab) is server state: open shows the
  # input + suggestion list; cancel closes it and drops everything typed into it.
  def handle_event("open_add_dependency", _params, socket) do
    {:noreply, assign(socket, :dependency_adding?, true)}
  end

  def handle_event("cancel_add_dependency", _params, socket) do
    {:noreply,
     socket
     |> assign(:dependency_adding?, false)
     |> assign(:dependency_input, "")
     |> assign(:dependency_error, nil)
     |> assign(:dependency_suggestions, [])}
  end

  def handle_event("add_dependency", %{"ref" => ref}, socket) do
    case String.trim(ref) do
      "" -> {:noreply, socket}
      trimmed -> apply_dependency_change(socket, Enum.map(socket.assigns.card_dependencies, & &1.ref) ++ [trimmed])
    end
  end

  def handle_event("remove_dependency", %{"ref" => ref}, socket) do
    remaining = socket.assigns.card_dependencies |> Enum.map(& &1.ref) |> List.delete(ref)
    apply_dependency_change(socket, remaining)
  end

  def handle_event("edit_description", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply, open_field_editor(socket, card, :description)}
  end

  def handle_event("edit_description", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_description", _params, socket) do
    {:noreply, close_field_editor(socket, :description)}
  end

  def handle_event(
        "save_card_description",
        %{"card" => card_params},
        %{assigns: %{selected_card: %Card{} = card}} = socket
      ) do
    case Cards.update_card(card, card_params) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> close_field_editor(:description)
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :description_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_description", _params, socket), do: {:noreply, socket}

  def handle_event("start_public_desc", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    # RE282 — opening the editor moves the description out of the unused-fields group (an open
    # editor counts as in use), so the group collapses and reads its new, smaller count.
    {:noreply,
     socket
     |> assign(:unused_fields_open, false)
     |> open_field_editor(card, :public_description)}
  end

  def handle_event("cancel_public_desc", _params, socket) do
    {:noreply, close_field_editor(socket, :public_description)}
  end

  def handle_event(
        "save_public_desc",
        %{"public_description" => text},
        %{assigns: %{selected_card: %Card{} = card}} = socket
      ) do
    {:ok, updated} = Cards.set_public_description(card, text)

    {:noreply,
     socket
     |> assign(:selected_card, updated)
     |> close_field_editor(:public_description)}
  end

  def handle_event("edit_acceptance_criteria", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply, open_field_editor(socket, card, :acceptance_criteria)}
  end

  def handle_event("edit_acceptance_criteria", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_acceptance_criteria", _params, socket) do
    {:noreply, close_field_editor(socket, :acceptance_criteria)}
  end

  def handle_event(
        "save_card_acceptance_criteria",
        %{"card" => card_params},
        %{assigns: %{selected_card: %Card{} = card}} = socket
      ) do
    case Cards.update_card(card, Map.take(card_params, ["acceptance_criteria"])) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> close_field_editor(:acceptance_criteria)
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :acceptance_criteria_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_acceptance_criteria", _params, socket), do: {:noreply, socket}

  def handle_event("edit_spec", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply, open_field_editor(socket, card, :spec)}
  end

  def handle_event("edit_spec", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_spec", _params, socket) do
    {:noreply, close_field_editor(socket, :spec)}
  end

  def handle_event("save_card_spec", %{"card" => card_params}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case Cards.update_card(card, Map.take(card_params, ["spec"])) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> close_field_editor(:spec)
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :spec_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_spec", _params, socket), do: {:noreply, socket}

  def handle_event("edit_plan", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    {:noreply, open_field_editor(socket, card, :plan)}
  end

  def handle_event("edit_plan", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_plan", _params, socket) do
    {:noreply, close_field_editor(socket, :plan)}
  end

  def handle_event("save_card_plan", %{"card" => card_params}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case Cards.update_card(card, Map.take(card_params, ["plan"])) do
      {:ok, card} ->
        {:noreply,
         socket
         |> assign(:selected_card, card)
         |> close_field_editor(:plan)
         |> stream_insert(stream_name(card.stage_id), card)}

      {:error, changeset} ->
        {:noreply, assign(socket, :plan_form, to_form(changeset))}
    end
  end

  def handle_event("save_card_plan", _params, socket), do: {:noreply, socket}

  # RE362 — a debounced keystroke from a drafted editor. Only an OPEN editor's text is kept: a
  # change that lands after Save/Cancel closed it (the 300ms debounce) must not resurrect a draft.
  def handle_event("draft_field", params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    with {field, text} <- draft_param(params),
         {editing, form} = Map.fetch!(@draftable_fields, field),
         true <- Map.get(socket.assigns, editing, false) do
      {:noreply,
       socket
       |> update(:field_drafts, &Map.put(&1, {card.id, field}, text))
       |> assign(form, field_form(field, text))}
    else
      _ignored -> {:noreply, socket}
    end
  end

  def handle_event("draft_field", _params, socket), do: {:noreply, socket}

  # RE362 — Discard on the "Unsaved draft restored" note: drop the draft and reset the text to
  # the saved value, leaving the editor open.
  def handle_event("discard_draft", %{"field" => name}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case draftable_field(name) do
      nil ->
        {:noreply, socket}

      field ->
        {_editing, form} = Map.fetch!(@draftable_fields, field)

        {:noreply,
         socket
         |> drop_field_draft(field)
         |> assign(form, field_form(field, saved_field_value(card, field)))}
    end
  end

  def handle_event("discard_draft", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_acceptance_criteria", _params, socket) do
    {:noreply, update(socket, :expanded_acceptance_criteria?, &(!&1))}
  end

  def handle_event("toggle_spec", _params, socket) do
    {:noreply, update(socket, :expanded_spec?, &(!&1))}
  end

  def handle_event("toggle_plan", _params, socket) do
    {:noreply, update(socket, :expanded_plan?, &(!&1))}
  end

  def handle_event("toggle_ai_result", _params, socket) do
    {:noreply, update(socket, :expanded_ai_result?, &(!&1))}
  end

  # RE502 — building a story-map selection. Selection is per-socket VIEW state, like the view
  # toggles below, but it is guarded explicitly rather than left live: a read-only board (archived,
  # or plan-read-only — `read_only?` covers both) has no selection at all, so every event is a
  # silent no-op there, with no flash, exactly as an unknown target is.
  def handle_event(event, _params, %{assigns: %{read_only?: true}} = socket) when event in @selection_events do
    {:noreply, socket}
  end

  # ⇧-click (the StoryMapDnD hook) and the card's checkbox. A ref that is not a VISIBLE, PLACED
  # card on this map — unknown, in the tray, or hidden by a filter — is a silent no-op.
  def handle_event("toggle_card_selection", %{"ref" => ref}, socket) do
    %{board: board, story_map_selection: selection} = socket.assigns
    {visible, _grid} = socket.assigns |> story_map_inputs() |> story_map_grid()

    case Enum.find(visible, &(Cards.ref(board, &1) == ref)) do
      %Card{id: id} = card when not is_nil(card.story_activity_id) ->
        {:noreply, put_story_map_selection(socket, StoryMapSelection.toggle(selection, id))}

      _unknown_unmapped_or_hidden ->
        {:noreply, socket}
    end
  end

  # A step header's or release row's select-all box: the cards the grid draws under it.
  def handle_event("toggle_selection_group", %{"kind" => kind, "key" => key}, socket) when kind in ~w(column lane) do
    {_visible, grid} = socket.assigns |> story_map_inputs() |> story_map_grid()
    ids = StoryMapSelection.group_ids(grid, if(kind == "column", do: :column, else: :lane), key)
    selection = StoryMapSelection.toggle_group(socket.assigns.story_map_selection, ids)

    {:noreply, put_story_map_selection(socket, selection)}
  end

  def handle_event("toggle_selection_group", _params, socket), do: {:noreply, socket}

  def handle_event("clear_card_selection", _params, socket) do
    {:noreply, put_story_map_selection(socket, MapSet.new())}
  end

  # The same menu again closes it; an unknown menu, or no selection to move, is a no-op.
  def handle_event("open_bulk_menu", %{"menu" => menu}, socket) do
    with {:ok, parsed} <- StoryMapComponents.parse_bulk_menu(menu),
         false <- MapSet.size(socket.assigns.story_map_selection) == 0 do
      open = if socket.assigns.story_map_bulk_menu == parsed, do: nil, else: parsed
      {:noreply, put_bulk_menu(socket, open)}
    else
      _no_op -> {:noreply, socket}
    end
  end

  def handle_event("close_bulk_menu", _params, socket) do
    {:noreply, put_bulk_menu(socket, nil)}
  end

  def handle_event("filter_bulk_menu", %{"q" => q}, socket) when is_binary(q) do
    {:noreply, assign(socket, :story_map_bulk_filter, q)}
  end

  def handle_event("filter_bulk_menu", _params, socket), do: {:noreply, socket}

  # Layered Esc: an open batched confirm means Keep; then an open menu swallows it; only then
  # does Esc clear the selection.
  def handle_event("story_map_selection_escape", _params, %{assigns: %{pending_bulk_move: %{}}} = socket) do
    {:noreply, assign(socket, :pending_bulk_move, nil)}
  end

  def handle_event("story_map_selection_escape", _params, %{assigns: %{story_map_bulk_menu: menu}} = socket)
      when not is_nil(menu) do
    {:noreply, put_bulk_menu(socket, nil)}
  end

  def handle_event("story_map_selection_escape", _params, socket) do
    {:noreply, put_story_map_selection(socket, MapSet.new())}
  end

  # RE502 — the bulk Stage move. N is the selected, mapped cards (in map order) minus the ones
  # already in the target. Silent when nothing would strand — no WIP warning, no AI-stage
  # confirm, which are the single-card path's — else nothing moves and the batched confirm
  # opens. A foreign or unknown stage is a silent no-op. The re-render comes from the moves' own
  # broadcasts (this socket's echo runs refresh_story_map/1), never a hand restream.
  def handle_event("bulk_move_stage", %{"stage_id" => stage_id}, socket) do
    case resolve_stage(socket, stage_id) do
      %Stage{} = stage ->
        cards = socket.assigns |> selected_map_cards() |> Enum.reject(&(&1.stage_id == stage.id))
        socket = put_bulk_menu(socket, nil)

        case Cards.stranded_runs(cards, stage) do
          stranded when map_size(stranded) == 0 -> {:noreply, bulk_move_to_stage(socket, cards, stage, 0, false)}
          stranded -> {:noreply, assign(socket, :pending_bulk_move, pending_bulk_move(socket, cards, stage, stranded))}
        end

      nil ->
        {:noreply, socket}
    end
  end

  # Release and Step re-place the selection on one axis, keeping the other. An id that is not
  # one of this map's releases / steps is a silent no-op.
  def handle_event("bulk_move_release", %{"release_id" => raw}, socket) do
    case resolve_bulk_release(socket.assigns.releases, raw) do
      {:ok, release_id} -> {:noreply, bulk_replace(socket, :release, release_id)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("bulk_move_step", %{"step_id" => raw}, socket) do
    step_id = parse_int(raw)

    if Enum.any?(socket.assigns.story_steps, &(&1.id == step_id)),
      do: {:noreply, bulk_replace(socket, :step, step_id)},
      else: {:noreply, socket}
  end

  # RLY-217, batched. The intent is cleared first, then re-checked against the map as it is
  # NOW: an id that no longer resolves (archived, deleted, unmapped) counts as skipped, and
  # Runs.bulk_move_cards/4 re-reads every card and skips what it cannot move. `:all` cancels the
  # stranding runs and moves every card; `:others` moves only the ones that had no live run.
  def handle_event("bulk_move_confirm", %{"mode" => raw}, %{assigns: %{pending_bulk_move: %{} = pending}} = socket) do
    with {:ok, mode} <- StoryMapSelection.parse_confirm_mode(raw),
         socket = assign(socket, :pending_bulk_move, nil),
         %Stage{} = stage <- resolve_stage(socket, pending.target_stage_id) do
      stranded_ids = MapSet.new(pending.stranded, & &1.card_id)
      ids = if mode == :all, do: pending.card_ids, else: Enum.reject(pending.card_ids, &MapSet.member?(stranded_ids, &1))
      by_id = Map.new(socket.assigns.story_map_cards, &{&1.id, &1})
      cards = Enum.flat_map(ids, &List.wrap(Map.get(by_id, &1)))

      {:noreply, bulk_move_to_stage(socket, cards, stage, length(ids) - length(cards), mode == :all)}
    else
      _bogus_or_stale -> {:noreply, socket}
    end
  end

  def handle_event("bulk_move_confirm", _params, socket), do: {:noreply, socket}

  def handle_event("bulk_move_keep", _params, socket) do
    {:noreply, assign(socket, :pending_bulk_move, nil)}
  end

  # RE257 — the tray's open state is SHARED board-wide, so the click writes through
  # Hamaca.StoryMap.toggle_view/2 and assigns nothing here: the write's own broadcast lands in
  # this socket's mailbox too (local PubSub dispatch is synchronous in the writer's process) and
  # re-assigns in handle_info/2. One path, so the clicker and every other viewer can never
  # disagree. toggle_view/2 rather than put_view/3 with `not assigns...`: the assign lags a
  # render behind, so two fast clicks would both flip from the same stale value (see its doc).
  # Still deliberately OUTSIDE the read_only? guard list — view state is not board data, so it
  # stays live on an archived board, whose map is still readable.
  def handle_event("toggle_story_map_tray", _params, socket) do
    log_view_write(StoryMap.toggle_view(socket.assigns.board, "tray_open"), "tray_open")
    {:noreply, socket}
  end

  # RE260 — the two view-only chrome controls, shared board-wide for the same reason the tray is
  # (both change grid GEOMETRY, which raw-pixel cursors are measured in). `parse_zoom/1` is the
  # ONLY parser for the closed set and never calls String.to_atom/1, so a forged value is a
  # silent no-op rather than a new atom — and it still guards the wire value BEFORE the write.
  # Neither event is in the read_only? guard above, for the reason above the tray toggle.
  def handle_event("set_story_map_zoom", %{"zoom" => zoom}, socket) do
    case StoryMapComponents.parse_zoom(zoom) do
      {:ok, level} ->
        log_view_write(StoryMap.put_view(socket.assigns.board, "zoom", Atom.to_string(level)), "zoom")
        {:noreply, socket}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_story_map_hide_steps", _params, socket) do
    log_view_write(StoryMap.toggle_view(socket.assigns.board, "hide_steps"), "hide_steps")
    {:noreply, socket}
  end

  # RE259 + RE276 — the filter bar and the two view-narrowing controls. All seven are shared view
  # writes: the wire value is parsed BEFORE the write and a value this board does not have is
  # a silent no-op (`set_story_map_zoom`'s pattern), and none of them is in the read_only?
  # guard list, for the reason written above `toggle_story_map_tray` — view state is not
  # board data, so it stays live on an archived board.
  def handle_event("toggle_story_map_owner_filter", %{"owner" => owner}, socket) do
    case StoryMapFilter.parse_owner_key(owner) do
      {:ok, parsed} ->
        # parse |> owner_key NORMALIZES, so "u:007" can only ever be stored as "u:7".
        log_view_write(
          StoryMap.toggle_view_member(
            socket.assigns.board,
            "owner_filter",
            StoryMapFilter.owner_key(parsed)
          ),
          "owner_filter"
        )

        {:noreply, socket}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_story_map_needs_filter", _params, socket) do
    log_view_write(
      StoryMap.toggle_view(socket.assigns.board, "needs_input_filter"),
      "needs_input_filter"
    )

    {:noreply, socket}
  end

  def handle_event("toggle_story_map_hide_complete", _params, socket) do
    log_view_write(
      StoryMap.toggle_view(socket.assigns.board, "hide_complete"),
      "hide_complete"
    )

    {:noreply, socket}
  end

  # One write, one broadcast: `Clear` must never leave a half-cleared bar visible.
  #
  # RE276 — it resets to the board's DEFAULTS, derived from `StoryMap.filter_keys/0`, not to a
  # re-typed literal of "everything off". Two reasons: a fourth filter key later needs no
  # change here, and with `hide_complete` defaulting to true "off" and "default" are different
  # places — `Clear` means "put the filters back how this board starts", which is the one
  # worth one-clicking back to.
  def handle_event("clear_story_map_filters", _params, socket) do
    defaults = Map.take(StoryMap.view_defaults(), StoryMap.filter_keys())

    log_view_write(StoryMap.merge_view(socket.assigns.board, defaults), "filters")

    {:noreply, socket}
  end

  def handle_event("toggle_story_map_collapse", %{"activity-id" => activity_id}, socket) do
    case find_story_activity(socket, activity_id) do
      nil ->
        {:noreply, socket}

      activity ->
        # The artboard's `toggleCollapse` clears focus in the SAME update (line ~659), and it
        # must: while focusing, ▾ on the focused band is the only expanded activity.
        log_view_write(
          StoryMap.toggle_view_member(
            socket.assigns.board,
            "collapsed",
            activity.id,
            %{"focus" => nil}
          ),
          "collapsed"
        )

        {:noreply, socket}
    end
  end

  # The artboard's `setFocusEv` (line ~661): focusing the already-focused activity exits.
  # Computed from the assign rather than the committed row, unlike the toggles above,
  # because the two-fast-clicks outcome here is benign — both clicks land on "focus this
  # one", which is what a double-click means — where a lost boolean flip is a dead button.
  def handle_event("set_story_map_focus", %{"activity-id" => activity_id}, socket) do
    case find_story_activity(socket, activity_id) do
      nil ->
        {:noreply, socket}

      activity ->
        focus = if socket.assigns.story_map_focus == activity.id, do: nil, else: activity.id
        log_view_write(StoryMap.merge_view(socket.assigns.board, %{"focus" => focus}), "focus")
        {:noreply, socket}
    end
  end

  def handle_event("clear_story_map_focus", _params, socket) do
    log_view_write(StoryMap.merge_view(socket.assigns.board, %{"focus" => nil}), "focus")
    {:noreply, socket}
  end

  # RE257 — one cursor frame from this socket's pointer. Gated on the story map (interview
  # decision 3: only people viewing the map have a cursor), floored per socket, and relayed
  # through Hamaca.Presence's cursor topic — never Hamaca.Events, which would bump the board
  # version 20 times a second. Deliberately OUTSIDE the read_only? guard list, like
  # toggle_story_map_tray/set_story_map_zoom above — a cursor changes no card data, so it stays
  # live on an archived (read-only) board too.
  def handle_event("cursor_moved", %{"x" => x, "y" => y}, socket) when is_number(x) and is_number(y) do
    now = System.monotonic_time(:millisecond)

    cond do
      socket.assigns.live_action != :story_map ->
        {:noreply, socket}

      now - socket.assigns.cursor_last_ms < @cursor_floor_ms ->
        {:noreply, socket}

      true ->
        Presence.broadcast_cursor(
          socket.assigns.board.id,
          socket.assigns.current_scope.user,
          round(x),
          round(y)
        )

        {:noreply, assign(socket, :cursor_last_ms, now)}
    end
  end

  # A malformed frame is a silent no-op, never a crash: this is client input on a 20Hz path.
  def handle_event("cursor_moved", _params, socket), do: {:noreply, socket}

  # Also deliberately outside the read_only? guard list — see cursor_moved/3 above.
  def handle_event("cursor_left", _params, socket) do
    if socket.assigns.live_action == :story_map do
      Presence.broadcast_cursor_gone(socket.assigns.board.id, socket.assigns.current_scope.user.id)
    end

    {:noreply, socket}
  end

  # RE263 — the three create affordances. Opening a draft replaces any other open one; the
  # discarded draft creates nothing.
  def handle_event("story_map_add_activity", _params, socket) do
    {:noreply, open_story_map_draft(socket, :activity)}
  end

  def handle_event("story_map_add_step", %{"activity-id" => activity_id}, socket) do
    case find_story_activity(socket, activity_id) do
      nil -> {:noreply, socket}
      activity -> {:noreply, open_story_map_draft(socket, {:step, activity.id})}
    end
  end

  def handle_event("story_map_add_release", _params, socket) do
    {:noreply, open_story_map_draft(socket, :release)}
  end

  # Every keystroke, for the same reason validate_card exists: without the server's own copy of
  # the text there is nothing to diff against when the input has to come back empty.
  def handle_event("story_map_draft_change", %{"name" => name}, socket) do
    {:noreply, assign(socket, :story_map_draft_name, name)}
  end

  def handle_event("story_map_draft_submit", %{"name" => name}, socket) do
    {:noreply, commit_story_map_draft(socket, socket.assigns.story_map_draft, String.trim(name))}
  end

  # Escape and clicking away both land here — NOT blur, which LiveView fires itself around
  # every submit and would use to cancel the draft it is about to commit (see
  # `inline_name_input/1`). A no-op when no draft is open.
  def handle_event("story_map_draft_cancel", _params, socket) do
    {:noreply, close_story_map_draft(socket)}
  end

  # RE261 — the inline rename. `kind` and `id` arrive as strings and are resolved against the
  # ALREADY board-scoped assigns, never by id from the database — the rule story_map_add_step
  # established. An unknown kind or a forged id resolves to nil and the event is a no-op.
  def handle_event("story_map_rename_start", %{"kind" => kind, "id" => id}, socket) do
    case resolve_story_map_target(socket, kind, id) do
      {kind_atom, record} -> {:noreply, open_story_map_edit(socket, {kind_atom, record.id}, record.name)}
      nil -> {:noreply, socket}
    end
  end

  # Every keystroke, for the same reason story_map_draft_change exists: LiveView only patches an
  # input whose server-rendered value changed.
  def handle_event("story_map_rename_change", %{"name" => name}, socket) do
    {:noreply, assign(socket, :story_map_edit_name, name)}
  end

  def handle_event("story_map_rename_submit", %{"name" => name}, socket) do
    {:noreply, commit_story_map_rename(socket, socket.assigns.story_map_edit, String.trim(name))}
  end

  # Escape and clicking away both land here — NOT blur, for the reason inline_name_input/1
  # documents at length. A no-op when no rename is open.
  def handle_event("story_map_rename_cancel", _params, socket) do
    {:noreply, close_story_map_edit(socket)}
  end

  # RE261 — the ✕. The rendered button is `disabled` while the structure holds cards, so this
  # is reachable only by a forged event or by a card assigned between render and click; the
  # context refuses either way and the flash is the defence-in-depth message. The re-render
  # comes from the delete's own {:story_map_changed, _} broadcast, like every other structure
  # write on this page.
  def handle_event("story_map_delete", %{"kind" => kind, "id" => id}, socket) do
    case resolve_story_map_target(socket, kind, id) do
      {kind_atom, record} -> {:noreply, apply_story_map_delete(socket, delete_structure(kind_atom, record))}
      nil -> {:noreply, socket}
    end
  end

  # RE261 — a header drop. The client sends IDS ONLY (plus, since RE272, an optional "side");
  # the server resolves both ends from its board-scoped assigns, computes the new order with
  # StoryMap.insert_at/4 and calls the context, so a forged payload can at worst reorder
  # something the user can already see. "side" is read from the params rather than matched, so
  # a stale client that sends none still lands — StoryMap.parse_drop_side/1 maps that to
  # :before. Every failure is a silent no-op — the contract assign_card already uses for a stale
  # drop. The re-render comes from the write's own {:story_map_changed, _} broadcast.
  def handle_event(
        "story_map_reorder",
        %{"kind" => kind, "id" => id, "target_kind" => target_kind, "target_id" => target_id} = params,
        socket
      ) do
    side = StoryMap.parse_drop_side(Map.get(params, "side"))

    with {_kind, _record} = dragged <- resolve_story_map_target(socket, kind, id),
         {_target_kind, _target} = target <- resolve_story_map_target(socket, target_kind, target_id) do
      {:noreply, apply_story_map_reorder(socket, dragged, target, side)}
    else
      _other -> {:noreply, socket}
    end
  end

  # SUB-TASKS panel toggle (RLY-18): flip the item's done flag and refresh the
  # drawer + board card so the done/total count and stage badge stay in sync.
  def handle_event("toggle_sub_task", %{"id" => id}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    with %{id: sub_task_id, done: done} <- Enum.find(card.sub_tasks, &(to_string(&1.id) == id)),
         {:ok, updated} <- Cards.set_sub_task_done(card, sub_task_id, !done) do
      {:noreply, refresh_card(socket, updated)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_sub_task", _params, socket), do: {:noreply, socket}

  # RE356 — the Plan section's accordion: one task open at a time; clicking the open one
  # collapses it. Either way the newly shown body starts clamped. View-only state, so it is
  # allowed on a read-only board.
  def handle_event("toggle_task_open", %{"id" => id}, socket) do
    case Integer.parse(id) do
      {task_id, ""} ->
        open = if socket.assigns.open_task_id == task_id, do: nil, else: task_id
        {:noreply, assign(socket, open_task_id: open, task_full?: false)}

      _invalid ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_task_open", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_task_full", _params, socket), do: {:noreply, update(socket, :task_full?, &(!&1))}

  # RE507 — human task editing. Every write AND every opener re-checks the lock fresh
  # (`Runs.tasks_locked?/1`, never the `tasks_locked?` assign, which can trail a run starting by a
  # debounce) and the card's archived state, so a stale page cannot write mid-run.
  def handle_event(event, params, %{assigns: %{selected_card: %Card{} = card}} = socket)
      when event in @guarded_task_events do
    case task_edit_refusal(card) do
      nil ->
        {:noreply, task_event(event, params, card, socket)}

      {message, locked?} ->
        {:noreply,
         socket
         |> put_flash(:error, message)
         |> assign(:tasks_locked?, locked?)
         |> reset_task_edit()}
    end
  end

  def handle_event(event, _params, socket) when event in @guarded_task_events, do: {:noreply, socket}

  def handle_event("close_task_menu", _params, socket), do: {:noreply, assign(socket, :task_menu_id, nil)}

  def handle_event("cancel_task_edit", _params, socket),
    do: {:noreply, assign(socket, editing_task_id: nil, task_form: nil)}

  def handle_event("cancel_delete_task", _params, socket), do: {:noreply, assign(socket, :confirm_delete_task_id, nil)}

  def handle_event("cancel_add_task", _params, socket),
    do: {:noreply, assign(socket, adding_task?: false, add_task_form: nil)}

  def handle_event("toggle_reassign", _params, socket) do
    {:noreply, update(socket, :reassign_open, &(not &1))}
  end

  # RE282 — expand/collapse the drawer rail's unused-fields group (empty public fields).
  def handle_event("toggle_unused_fields", _params, socket) do
    {:noreply, update(socket, :unused_fields_open, &(not &1))}
  end

  # RE281 — the two header popovers are mutually exclusive: opening either closes the
  # other. Both toggles route through close_header_popovers/1 first, so "what closing
  # means" (including clearing the filter) is stated once.
  def handle_event("toggle_stage_menu", _params, socket) do
    open? = not socket.assigns.stage_menu_open

    {:noreply,
     socket
     |> close_header_popovers()
     |> assign(:stage_menu_open, open?)}
  end

  def handle_event("toggle_overflow_menu", _params, socket) do
    open? = not socket.assigns.overflow_open

    {:noreply,
     socket
     |> close_header_popovers()
     |> assign(:overflow_open, open?)}
  end

  # Server-side filtering on purpose: a JS hook would filter without a round trip, but
  # would be invisible to Phoenix.LiveViewTest. Over a board's handful of stages the
  # round trip is not the cost.
  def handle_event("filter_stages", %{"q" => query}, socket) do
    {:noreply, assign(socket, :stage_filter, query)}
  end

  # RE198 — the header card search. `Cards.search/3` is the ONE definition of what matches;
  # there is deliberately no in-memory predicate here. Server-side on purpose, exactly as
  # filter_stages/2 is: a JS hook would avoid the round trip but would be invisible to
  # Phoenix.LiveViewTest, and this query is board-indexed and small.
  #
  # None of the three is in the read_only? guard above: searching an archived board is
  # reading it.
  def handle_event("search", %{"q" => query}, socket) do
    {:noreply, assign_search(socket, query)}
  end

  def handle_event("search_clear", _params, socket) do
    {:noreply, assign_search(socket, "")}
  end

  # Enter opens the top result — the form's phx-submit, so it needs no JavaScript. The patch
  # runs through handle_params/3, which is what clears the box.
  def handle_event("search_open_first", _params, socket) do
    case socket.assigns.search_results do
      [%{path: path} | _rest] -> {:noreply, push_patch(socket, to: path)}
      [] -> {:noreply, socket}
    end
  end

  # RLY-32: any board member (or the agent) can be assigned — the old "only yourself"
  # restriction is lifted. Membership is Hamaca.Cards' rule (RE344): a non-member {:user, id}
  # comes back {:error, :owner_not_member}, which apply_owner_change/2 treats as a no-op.
  def handle_event("add_owner", params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case resolve_actor(params) do
      nil -> {:noreply, socket}
      actor -> apply_owner_change(socket, Cards.add_owner(card, actor, current_actor(socket)))
    end
  end

  def handle_event("add_owner", _params, socket), do: {:noreply, socket}

  def handle_event("remove_owner", params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case resolve_actor(params) do
      nil -> {:noreply, socket}
      actor -> apply_owner_change(socket, Cards.remove_owner(card, actor, current_actor(socket)))
    end
  end

  def handle_event("remove_owner", _params, socket), do: {:noreply, socket}

  def handle_event("validate_comment", %{"comment" => comment_params}, socket) do
    {:noreply,
     socket
     |> assign(:comment_form, to_form(comment_params, as: :comment))
     |> check_new_images(:note_images)}
  end

  # RE427 — ⌘↩ submits through `form.requestSubmit()`, which ignores the disabled Add note
  # button, so the server itself refuses to post while an image is still uploading.
  def handle_event("post_comment", _params, %{assigns: %{uploads: %{note_images: %{entries: [_ | _]}}}} = socket),
    do: {:noreply, socket}

  # RE358 — Steer now: the same form, but the note stops and restarts the running agent node. A
  # steer that lost its node meanwhile is still saved as a `:steer` note (`Runs.steer/4` degrades
  # it), so this never falls back to `Activity.add_comment/2`.
  def handle_event(
        "post_comment",
        %{"comment" => comment_params},
        %{assigns: %{selected_card: %Card{} = card, note_mode: :steer}} = socket
      ) do
    image_ids = Enum.map(pending_images(socket, :note_images), & &1.id)

    case Runs.steer(card, current_actor(socket), comment_params["body"], image_ids) do
      {:ok, comment, _restarted_or_noted} ->
        {:noreply,
         socket
         |> assign(:note_mode, :note)
         |> assign_steer(card)
         |> insert_note(comment)
         |> assign(:comment_form, empty_comment_form())
         |> reset_images(:note_images)}

      {:error, changeset} ->
        {:noreply, assign(socket, :comment_form, to_form(changeset))}
    end
  end

  def handle_event("post_comment", %{"comment" => comment_params}, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    image_ids = Enum.map(pending_images(socket, :note_images), & &1.id)

    case Activity.add_comment(card, %{actor: current_actor(socket), body: comment_params["body"], image_ids: image_ids}) do
      # `add_comment` broadcasts `:timeline_appended`, and this LiveView is subscribed to
      # its own board topic, so `handle_info/2` below inserts the note again for every
      # viewer, this one included. Insert it locally anyway: `Hamaca.Events.broadcast/2` is
      # fire-and-forget, so relying on the echo alone would let a dropped broadcast leave
      # the author's own note missing from their own drawer. Both `insert_note/2` and the
      # stream are idempotent per note id, so the echo is a no-op.
      {:ok, comment} ->
        {:noreply,
         socket
         |> insert_note(comment)
         |> assign(:comment_form, empty_comment_form())
         |> reset_images(:note_images)}

      {:error, changeset} ->
        {:noreply, assign(socket, :comment_form, to_form(changeset))}
    end
  end

  def handle_event("post_comment", _params, socket), do: {:noreply, socket}

  # RE510 — comment Report. The drawer reports only comments, and only one on the open card that
  # `ReportFlow.reportable_comment?/2` allows (so a forged id for another card, your own comment or
  # an agent's opens nothing); `Hamaca.Moderation.report/3` re-checks. The state lives in
  # `HamacaWeb.ReportFlow`. Notes are a stream, which never re-renders on an assign change, so a
  # report or a Show anyway re-inserts that one comment.
  #
  # RE523 — the board owner also reports the open card's idea from the posted-by ⋯ (`kind: "card"`),
  # when someone other than the owner posted it; a blockable poster adds "Also block" to the sent
  # step (`"finish_report"`).
  def handle_event("open_report", %{"kind" => kind, "id" => id}, socket) do
    case ReportFlow.kind_param(kind) do
      :comment -> {:noreply, open_comment_report(socket, id)}
      :card -> {:noreply, open_card_report(socket, id)}
      nil -> {:noreply, socket}
    end
  end

  def handle_event("change_report", %{"report" => params}, socket), do: {:noreply, ReportFlow.change(socket, params)}

  def handle_event("submit_report", %{"report" => params}, socket) do
    case ReportFlow.submit(socket, socket.assigns.current_scope.user, params) do
      # RE523 — only a reported comment re-renders; a card report collapses nothing here.
      {:ok, %{assigns: %{report_target: %{kind: :comment, id: id}}} = socket} ->
        {:noreply, restream_comment(socket, id)}

      {_ok_or_error, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event("close_report", _params, socket), do: {:noreply, ReportFlow.close(socket)}

  # RE523 — the owner's sent step: Done submits the form, and a ticked "Also block" blocks the
  # reported idea's poster.
  def handle_event("finish_report", params, socket) do
    socket =
      case ReportFlow.also_block_target_id(socket, params) do
        id when is_integer(id) -> block_selected_poster(socket, %{"id" => id})
        nil -> socket
      end

    {:noreply, ReportFlow.close(socket)}
  end

  # RE523 — the board owner's posted-by ⋯ in the drawer. Each acts on `@selected_card` (an `"id"`,
  # when sent, must be that card's) and only for the owner (`owner_selected_card/2`);
  # `Hamaca.Moderation` re-checks. No event announces the change, so this socket re-renders itself.
  def handle_event("hide_from_public", params, socket) do
    with %Card{} = card <- owner_selected_card(socket, params),
         {:ok, hidden} <- Moderation.hide_from_public(socket.assigns.board, socket.assigns.current_scope.user, card) do
      {:noreply, assign_public_visibility(socket, hidden)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("show_on_public", params, socket) do
    with %Card{} = card <- owner_selected_card(socket, params),
         {:ok, shown} <- Moderation.show_on_public(socket.assigns.board, socket.assigns.current_scope.user, card) do
      {:noreply, assign_public_visibility(socket, shown)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("confirm_block", params, socket) do
    with %Card{} = card <- owner_selected_card(socket, params),
         true <- poster_blockable?(socket.assigns),
         %{} = poster <- card_requester(card) do
      {:noreply, BlockFlow.open(socket, %{card_id: card.id, name: BlockFlow.poster_name(poster)})}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_block", _params, socket), do: {:noreply, BlockFlow.close(socket)}

  def handle_event("block_poster", _params, socket) do
    socket =
      case socket.assigns.block_target do
        %{card_id: card_id} -> block_selected_poster(socket, %{"id" => card_id})
        nil -> socket
      end

    {:noreply, BlockFlow.close(socket)}
  end

  def handle_event("show_reported", %{"id" => id}, socket) do
    case Integer.parse(to_string(id)) do
      {comment_id, ""} -> {:noreply, socket |> ReportFlow.show_anyway(comment_id) |> restream_comment(comment_id)}
      _ -> {:noreply, socket}
    end
  end

  # RE358 — the Notes composer's Note | ↪ Steer now toggle.
  def handle_event("note_mode", %{"mode" => "steer"}, socket), do: {:noreply, set_note_mode(socket, :steer)}
  def handle_event("note_mode", %{"mode" => "note"}, socket), do: {:noreply, set_note_mode(socket, :note)}
  def handle_event("note_mode", _params, socket), do: {:noreply, socket}

  # RE358 — the Talk pane's notice: Talk can't reach the working agent, Steer now on Detail can.
  def handle_event("steer_from_talk", _params, socket) do
    {:noreply, socket |> select_drawer_tab(:detail) |> set_note_mode(:steer)}
  end

  # RE427 — the ✕ on a thumbnail still uploading.
  def handle_event("cancel_note_image", %{"ref" => ref}, socket), do: {:noreply, cancel_image(socket, :note_images, ref)}

  # RE427 — the ✕ on an uploaded thumbnail: it leaves the note; the attachment stays, unlinked.
  def handle_event("remove_note_image", %{"id" => id}, socket), do: {:noreply, remove_image(socket, :note_images, id)}

  # MMF 14 — the drawer's amber panel submits the human's answer: log it,
  # return the baton (working on an AI-meant stage, queued otherwise), and
  # clear the block. Attributed to the signed-in user; refresh_card re-streams
  # the board card so the amber badge flips off (and MMF 18 broadcasts do the
  # same everywhere else).
  #
  # RE428 — the single answer box's images are step 0's; they post as one FROM ANSWER · Q1 note
  # with the answer. ⌘↵ submits past the disabled Send, so the server refuses while one uploads.
  # A failed answer resets nothing: the text and the pending images stay for a retry.
  def handle_event("answer_input", _params, %{assigns: %{uploads: %{answer_images: %{entries: [_ | _]}}}} = socket),
    do: {:noreply, socket}

  def handle_event(
        "answer_input",
        %{"answer" => %{"body" => body}},
        %{assigns: %{selected_card: %Card{status: :needs_input} = card}} = socket
      ) do
    case Cards.answer_input(card, body, current_actor(socket), image_notes: answer_image_notes(socket)) do
      {:ok, card} -> {:noreply, socket |> after_answer(card) |> reset_images(:answer_images)}
      {:error, _changeset} -> {:noreply, socket}
    end
  end

  def handle_event("answer_input", _params, socket), do: {:noreply, socket}

  # RE428 — the single answer box's change: it holds the typed text server-side, announces newly
  # chosen images, and carries the `.ImagePaste` hook's link edits back.
  def handle_event("answer_change", %{"answer" => %{"body" => _} = params}, socket) do
    {:noreply,
     socket
     |> assign(:answer_form, to_form(params, as: :answer))
     |> check_new_images(:answer_images)}
  end

  def handle_event("answer_change", _params, socket), do: {:noreply, socket}

  # RE428 — the ✕ on an answer image still uploading, and on an uploaded one.
  def handle_event("cancel_answer_image", %{"ref" => ref}, socket),
    do: {:noreply, cancel_image(socket, :answer_images, ref)}

  def handle_event("remove_answer_image", %{"id" => id}, socket), do: {:noreply, remove_image(socket, :answer_images, id)}

  # RLY-71/RE323 — stepper: clicking an option records it for its step (single-select) and
  # commits that step — the next question, or the whole batch sent on the last one. A click
  # whose index is not the step on screen (a stale render) only records; it never advances or
  # sends a different step.
  #
  # phx-value-option, not phx-value-value: "value" collides with the button's intrinsic DOM
  # .value property (empty for a value-less <button>), which wins over the phx-value-*
  # attribute when a real browser serializes the click.
  def handle_event(
        "answer_select",
        %{"index" => index, "option" => option},
        %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket
      ) do
    step = String.to_integer(index)
    socket = assign(socket, :answer_values, Map.put(socket.assigns.answer_values, step, option))
    {:noreply, maybe_commit_step(socket, step)}
  end

  def handle_event("answer_select", _params, socket), do: {:noreply, socket}

  # RLY-71 — stepper: a typed custom answer for the current step (see record_text/3). Clearing
  # the box unanswers the step so Next stays disabled until the human picks or types something.
  # RE428 — the same change announces newly chosen images, and carries the hook's link edits.
  def handle_event(
        "answer_custom",
        %{"answer" => %{"index" => index, "text" => text}},
        %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket
      ) do
    step = String.to_integer(index)

    {:noreply,
     socket
     |> assign(:answer_values, record_text(socket.assigns, step, text))
     |> check_new_images(:answer_images)}
  end

  def handle_event("answer_custom", _params, socket), do: {:noreply, socket}

  # RE323 — ⌘/Ctrl+Enter in the stepper's textarea (phx-submit on #needs-input-text-form). The
  # submitted text is recorded here rather than trusting that the last phx-change landed, then
  # the step commits only if it now has an answer: a blank ⌘+Enter on an unanswered step is a
  # no-op, and on a step with a picked option it commits that option.
  def handle_event(
        "answer_commit",
        %{"answer" => %{"index" => index, "text" => text}},
        %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket
      ) do
    step = String.to_integer(index)
    socket = assign(socket, :answer_values, record_text(socket.assigns, step, text))
    {:noreply, maybe_commit_step(socket, step)}
  end

  def handle_event("answer_commit", _params, socket), do: {:noreply, socket}

  # RE428 — while an answer image uploads, the stepper stays on its step and nothing is sent: a
  # finishing upload always belongs to the step on screen (the reused textarea swaps its text on
  # a step change, which would strand the image's link).
  def handle_event(event, _params, %{assigns: %{uploads: %{answer_images: %{entries: [_ | _]}}}} = socket)
      when event in ["answer_next", "answer_back", "answer_goto", "answer_submit"], do: {:noreply, socket}

  # RLY-71 — stepper navigation, clamped to the question range.
  def handle_event("answer_next", _params, %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket) do
    {:noreply, advance_step(socket)}
  end

  def handle_event("answer_next", _params, socket), do: {:noreply, socket}

  def handle_event(
        "answer_back",
        _params,
        %{assigns: %{selected_card: %Card{status: :needs_input}, answer_step: step}} = socket
      ) do
    {:noreply, go_to_step(socket, max(step - 1, 0))}
  end

  def handle_event("answer_back", _params, socket), do: {:noreply, socket}

  def handle_event(
        "answer_goto",
        %{"index" => index},
        %{assigns: %{selected_card: %Card{status: :needs_input}, answer_questions: questions}} = socket
      ) do
    step = index |> String.to_integer() |> max(0) |> min(length(questions) - 1)
    {:noreply, go_to_step(socket, step)}
  end

  def handle_event("answer_goto", _params, socket), do: {:noreply, socket}

  # RLY-71 — submit the batch: compose one numbered Q->A comment and reuse Cards.answer_input/3,
  # which records the comment, resumes the card, and logs one :input_answered (unchanged contract).
  def handle_event("answer_submit", _params, %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket) do
    {:noreply, submit_answers(socket)}
  end

  def handle_event("answer_submit", _params, socket), do: {:noreply, socket}

  # RLY-189 — re-enter a terminally failed run at the node that died. Acts on the
  # run this socket already has in `:card_runs` (the one whose banner is on screen)
  # rather than re-querying "the latest run": a run started by someone else between
  # render and click must surface as `retry_run/2`'s :active_run_exists refusal, not
  # silently retry a run the human never looked at. The run's own {:run_resumed, _} /
  # {:node_started, _} broadcasts refresh every OTHER session; the acting socket
  # re-reads synchronously so the banner clears in the same round-trip.
  def handle_event("retry_run", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case List.first(socket.assigns.card_runs) do
      nil ->
        {:noreply, put_flash(socket, :error, "This card has no run to retry.")}

      run ->
        case Runs.retry_run(run, actor: current_actor(socket)) do
          {:ok, _run} ->
            {:noreply, assign_card_runs(socket, Runs.list_runs_for_card(card))}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, Runs.retry_refusal_message(reason))}
        end
    end
  end

  def handle_event("retry_run", _params, socket), do: {:noreply, socket}

  # RE310 — check the bound foreach task off and continue with the next one. Acts on the run this
  # socket already has in `:card_runs` (the one whose banner is on screen), exactly like
  # "retry_run" above and for the same reason: a run started by someone else between render and
  # click must surface as a refusal, not silently advance a run the human never looked at.
  def handle_event("advance_run", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    case List.first(socket.assigns.card_runs) do
      nil ->
        {:noreply, put_flash(socket, :error, "This card has no run to advance.")}

      run ->
        case Runs.advance_foreach(run, actor: current_actor(socket)) do
          {:ok, _run} ->
            {:noreply, assign_card_runs(socket, Runs.list_runs_for_card(card))}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, Runs.retry_refusal_message(reason))}
        end
    end
  end

  def handle_event("advance_run", _params, socket), do: {:noreply, socket}

  # RE247 — one row's Restart. The ref is resolved through THIS board (never a client-supplied
  # run id), then revived through retry_run/2 — the identical path the drawer's retry and the
  # API's bulk sweep use, so its guards (active run, runner liveness, genuine-question
  # refusal) still apply and refuse by name. An unknown ref, or a card with no run at all, is
  # a silent no-op like move_card. revive_run's {:run_resumed, _} broadcast refreshes every
  # other session; this socket recomputes synchronously so the row leaves the list in the same
  # round-trip.
  def handle_event("restart_one", %{"ref" => ref}, socket) do
    with %Card{} = card <- Cards.get_card_by_ref(socket.assigns.board, ref),
         %Run{} = run <- Runs.latest_run_for_retry(card) do
      {:noreply, after_restart_one(socket, ref, Runs.retry_run(run, actor: current_actor(socket)))}
    else
      _missing -> {:noreply, socket}
    end
  end

  # MMF 15 — the drawer's green review panel: the four human review actions,
  # each a thin wrapper over an existing context transition (Cards.approve/
  # reject from MMF 13, set_status/add_owner from MMF 06), attributed to the
  # signed-in user. Approve/reject move the card, so the acting session
  # re-streams the source and target columns synchronously; MMF 18 echoes
  # keep every other session in sync.
  def handle_event("review_approve", _params, %{assigns: %{selected_card: %Card{status: :in_review} = card}} = socket) do
    lane = lane_ids(socket, card)

    case Cards.approve(card, current_actor(socket)) do
      {:ok, updated} ->
        {:noreply, after_review_decision(socket, :approved, card, updated, lane)}

      # RE492 — a stale drawer offered Approve at a gate with no next stage or substage: say why,
      # and refresh the panel so it swaps Approve for the blocked line.
      {:error, :no_next_stage} ->
        {:noreply, socket |> put_flash(:error, Cards.no_next_stage_message(card)) |> assign_review(card)}

      {:error, _reason} ->
        {:noreply, socket}
    end
  end

  def handle_event("review_approve", _params, socket), do: {:noreply, socket}

  def handle_event("review_open_reject", _params, socket) do
    {:noreply,
     socket
     |> assign(reject_open: true, reject_form: empty_reject_form(), reject_error: nil)
     |> reset_images(:reject_images)}
  end

  # RE380 — the reject note is held server-side as it is typed, so a re-render (switching mockups
  # in the viewer) never wipes a half-written note. The panel's open state and error are untouched.
  # RE428 — the same change announces newly chosen images, and carries the `.ImagePaste` hook's
  # link edits back (it dispatches `input` after each).
  def handle_event("review_reject_change", %{"reject" => params}, socket) do
    {:noreply,
     socket
     |> assign(reject_form: to_form(params, as: :reject))
     |> check_new_images(:reject_images)}
  end

  def handle_event("review_cancel_reject", _params, socket) do
    {:noreply,
     socket
     |> assign(reject_open: false, reject_error: nil)
     |> reset_images(:reject_images)}
  end

  # RE428 — the ✕ on a reject image still uploading, and on an uploaded one.
  def handle_event("cancel_reject_image", %{"ref" => ref}, socket),
    do: {:noreply, cancel_image(socket, :reject_images, ref)}

  def handle_event("remove_reject_image", %{"id" => id}, socket), do: {:noreply, remove_image(socket, :reject_images, id)}

  # RE428 — ⌘↩ submits through `form.requestSubmit()`, which ignores the disabled Reject button,
  # so the server itself refuses to reject while an image is still uploading.
  def handle_event("review_reject", _params, %{assigns: %{uploads: %{reject_images: %{entries: [_ | _]}}}} = socket),
    do: {:noreply, socket}

  def handle_event(
        "review_reject",
        %{"reject" => %{"note" => note} = params},
        %{assigns: %{selected_card: %Card{status: :in_review} = card}} = socket
      ) do
    if String.trim(note) == "" do
      {:noreply,
       assign(socket,
         reject_form: to_form(params, as: :reject),
         reject_error: "Add a note — the AI needs to know what to change."
       )}
    else
      lane = lane_ids(socket, card)
      image_ids = Enum.map(pending_images(socket, :reject_images), & &1.id)

      case Cards.reject(card, note, current_actor(socket), image_ids: image_ids) do
        {:ok, updated} ->
          {:noreply,
           socket
           |> after_review_decision(:rejected, card, updated, lane)
           |> reset_images(:reject_images)}

        {:error, _reason} ->
          {:noreply, socket}
      end
    end
  end

  def handle_event("review_reject", _params, socket), do: {:noreply, socket}

  # RLY-47 — "Take over": flip ownership to the signed-in user (drops the AI via the
  # exclusivity invariant). Status is untouched — provenance changes, not the baton's substate.
  def handle_event("take_over", _params, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    apply_owner_change(socket, Cards.take_over(card, current_actor(socket)))
  end

  def handle_event("take_over", _params, socket), do: {:noreply, socket}

  # RLY-137/RE268 — the drawer's Detail | Run | Talk | Activity tab bar. Talk is the one tab
  # with a server-side subscription (select_drawer_tab/2 below); the other three are a plain
  # local assign, no round trip beyond the click itself.
  def handle_event("drawer_tab", %{"tab" => tab}, socket) when tab in ~w(detail run talk activity) do
    {:noreply, select_drawer_tab(socket, String.to_existing_atom(tab))}
  end

  # RE474 — Properties is the embedded card's own tab (the rail, which web shows beside the body
  # on every tab). Web has no such segment, so the event is ignored there.
  def handle_event("drawer_tab", %{"tab" => "properties"}, %{assigns: %{embed: true}} = socket) do
    {:noreply, select_drawer_tab(socket, :properties)}
  end

  def handle_event("drawer_tab", %{"tab" => "properties"}, socket), do: {:noreply, socket}

  # RE279 — the blocked strip's Answer: select Detail through the ordinary tab path (so leaving
  # Talk still unsubscribes), then ask the strip's `.BlockedStrip` hook to focus the first answer
  # control. The focus has to happen after this patch: until the server re-renders, the Detail
  # panel is still `hidden` and cannot take focus. Already on Detail, the tab change is a no-op and
  # this only refocuses.
  def handle_event("answer_jump", _params, %{assigns: %{selected_card: %Card{status: :needs_input}}} = socket) do
    {:noreply, socket |> select_drawer_tab(:detail) |> push_event("focus-answer", %{})}
  end

  def handle_event("answer_jump", _params, socket), do: {:noreply, socket}

  # RE268/RE306 — the `t` shortcut (guarded against typing by TypingKeyGuard on the tabs nav).
  # Params are deliberately ignored. LiveView has already filtered on `phx-key` before it pushes,
  # and it matches case-INSENSITIVELY, so a second key check here buys nothing and made Shift+T
  # (`%{"key" => "T"}`) a FunctionClauseError that killed the whole board LiveView. It also keeps
  # the literal "t" defined once, in the HEEx, next to the guard that shares it.
  #
  # RE306 round 2 — and it stands down entirely while the drawer has a text surface open. See
  # `drawer_text_entry_open?/1` for the two focus windows the client-side guard structurally
  # cannot see.
  def handle_event("talk_shortcut", _params, socket) do
    if drawer_text_entry_open?(socket) do
      {:noreply, socket}
    else
      {:noreply, select_drawer_tab(socket, :talk)}
    end
  end

  # RE268 — the composer and the slash-chip row post the same way; a leading "/clear" routes to
  # Talk.clear/1 instead of starting a turn. Applied locally from post_message/3's own return
  # (not the PubSub echo alone): the echo is a same-process self-send that lands in a LATER
  # handle_info, so relying on it here would leave the very submit that just happened missing
  # from the diff `render_submit/1` hands back to the caller.
  def handle_event("talk_send", %{"text" => text}, socket) do
    {:noreply, submit_talk(socket, text)}
  end

  def handle_event("talk_slash", %{"text" => text}, socket) do
    {:noreply, submit_talk(socket, text)}
  end

  def handle_event("talk_stop", _params, %{assigns: %{talk_active_turn: %TalkTurn{} = turn}} = socket) do
    {:ok, _stopped} = Talk.stop_turn(turn)
    {:noreply, socket}
  end

  def handle_event("talk_stop", _params, socket), do: {:noreply, socket}

  def handle_event("talk_toggle_seed", _params, socket) do
    {:noreply, update(socket, :talk_seed_open?, &(!&1))}
  end

  def handle_event("talk_clear", _params, socket) do
    {:noreply, clear_talk(socket)}
  end

  # MMF 18 — realtime application of Hamaca.Events broadcasts. Every open
  # session applies every event for its board, including the acting
  # session's own echo: streams upsert by DOM id and counts/stages are
  # recomputed from the DB, so double-apply is a no-op by construction.
  # RE380 — the deferred half of viewer_fallback/1. Dropped if the user has since left the card
  # or opened a (valid) viewer item: the fallback must never drag them back.
  @impl true
  def handle_info({:viewer_fallback, ref}, socket) do
    if is_nil(socket.assigns.viewer) and selected_ref(socket) == ref do
      {:noreply, push_patch(socket, to: viewer_back_path(socket.assigns, ref), replace: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:card_upserted, %Card{} = card}, socket) do
    if find_stage_by_id(socket, card.stage_id) do
      cards_by_stage = socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)
      placed = place_card(cards_by_stage, card)

      {:noreply,
       socket
       |> refresh_card_health(card.id)
       |> assign(:needs_input_questions, Cards.needs_input_questions(socket.assigns.board))
       |> delete_card_from_other_streams(card)
       |> upsert_card_stream(card, placed)
       |> assign(:stage_counts, stage_counts(socket.assigns.board.stages, placed))
       |> assign_archived_count()
       |> refresh_blocked_by(cards_by_stage)
       |> refresh_face_runs(cards_by_stage)
       |> maybe_refresh_drawer(card)
       |> drop_stale_viewer()
       |> refresh_story_map()}
    else
      # The card sits in a stage this socket hasn't loaded yet (e.g. a
      # just-enabled sub-lane racing its stages_changed event): rebuild.
      {:noreply, reload_board(socket)}
    end
  end

  def handle_info({:card_moved, %Card{} = moved, from_stage_id}, socket) do
    if find_stage_by_id(socket, moved.stage_id) do
      cards_by_stage = socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)

      {:noreply,
       socket
       |> refresh_card_health(moved.id)
       |> apply_move(from_stage_id, moved)
       |> refresh_blocked_by(cards_by_stage)
       |> refresh_face_runs(cards_by_stage)
       |> refresh_story_map()}
    else
      {:noreply, reload_board(socket)}
    end
  end

  # RLY-4 — a card was archived elsewhere: drop it from its column here too
  # (idempotent on the acting session's own echo) and close this session's
  # drawer if the archived card is the one open here.
  def handle_info({:card_archived, %Card{} = card}, socket) do
    if find_stage_by_id(socket, card.stage_id) do
      # RE93 — archiving a card deletes the dependency rows pointing AT it, so its dependents
      # are freed in this same beat and their chips must repaint. apply_archive/2 loads its own
      # card list (it is also the local-action path); the second load here is one indexed select.
      cards_by_stage = socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)

      {:noreply,
       socket
       |> apply_archive(card)
       |> refresh_blocked_by(cards_by_stage)
       |> refresh_face_runs(cards_by_stage)
       |> close_drawer_if_selected(card)
       |> refresh_story_map()}
    else
      {:noreply, reload_board(socket)}
    end
  end

  def handle_info({:timeline_appended, card_id, entry}, socket) do
    case socket.assigns.selected_card do
      %Card{id: ^card_id} = card ->
        {:noreply, socket |> insert_timeline_entry(entry) |> refresh_needs_input_question(card, entry)}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_info({:stages_changed, _board_id}, socket) do
    {:noreply, reload_board(socket)}
  end

  # RE265/RE264 — the story map is a second lens onto the same board and rides the shared
  # "board:<id>" topic, so this socket receives the event even when it is rendering the kanban
  # view. refresh_story_map/1 no-ops off the story map, so an open board pays nothing; a clause
  # is required either way (LiveView dispatches every message here, and an unmatched one is a
  # FunctionClauseError that kills the LiveView).
  def handle_info({:story_map_changed, _board_id}, socket), do: {:noreply, refresh_story_map(socket)}

  # RE257 — the roster changed. Re-derived from Hamaca.Presence rather than patched from the diff
  # payload: the payload counts TABS, the stack counts PEOPLE. A leaving tab clears that
  # person's cursor only when the fresh roster says they are actually gone — closing one of
  # three tabs must not blank a cursor the other two are still driving.
  #
  # RE526 — the roster also carries agent faces keyed `"ai:<api_key_id>"`. They have no user id
  # and no cursor, so only keys that parse as a whole integer count as human leaves.
  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff", payload: payload}, socket) do
    people = Presence.list_people(socket.assigns.board.id)
    present = for %{actor: :human, user_id: user_id} <- people, into: MapSet.new(), do: user_id

    socket =
      payload
      |> Map.get(:leaves, %{})
      |> Map.keys()
      |> Enum.flat_map(&human_leave/1)
      |> Enum.reject(&MapSet.member?(present, &1))
      |> Enum.reduce(socket, &push_event(&2, "story_map_cursor_gone", %{user_id: &1}))

    {:noreply, assign(socket, :presence_people, people)}
  end

  # RE257 — a shared view setting changed, here or in someone else's tab. The whole view arrives
  # in the payload, so there is nothing to refetch.
  def handle_info({:story_map_view_changed, _board_id, view}, socket) do
    {:noreply, assign_story_map_view(socket, view)}
  end

  # RE257 — someone else's pointer. push_event/3 rather than an assign: it sends no template
  # diff, so a 20Hz stream costs nothing but the message. Your OWN frames are skipped, so two
  # tabs of one person never see a ghost of themselves. The colour is derived here, from the
  # sender's email, so the cursor and that person's avatar are provably the same hue.
  def handle_info({:story_map_cursor, user_id, name, email, x, y}, socket) do
    if user_id == socket.assigns.current_scope.user.id do
      {:noreply, socket}
    else
      {:noreply,
       push_event(socket, "story_map_cursor", %{
         user_id: user_id,
         name: name,
         color: identity_color(email),
         x: x,
         y: y
       })}
    end
  end

  def handle_info({:story_map_cursor_gone, user_id}, socket) do
    {:noreply, push_event(socket, "story_map_cursor_gone", %{user_id: user_id})}
  end

  # RLY-69 — a vote toggled somewhere (this board, the public board, another
  # session). Refresh the affected card's count (and, if its drawer is open,
  # the supporters block), then re-stream the card so its face badge repaints
  # with the new @vote_counts value — mirrors the {:card_upserted, …} idiom.
  def handle_info({:vote_changed, card_id}, socket) do
    counts = Map.put(socket.assigns.vote_counts, card_id, Votes.count(card_id))
    socket = assign(socket, :vote_counts, counts)

    socket =
      case socket.assigns.selected_card do
        %Card{id: ^card_id} = card ->
          {supporters, supporter_count} = Votes.supporters(card, 5, exclude_user_id: card.created_by_user_id)
          assign(socket, drawer_supporters: supporters, drawer_supporter_count: supporter_count)

        _ ->
          socket
      end

    case Cards.get_card(socket.assigns.board, card_id) do
      %Card{} = card -> {:noreply, stream_insert(socket, stream_name(card.stage_id), card)}
      _ -> {:noreply, socket}
    end
  end

  # RLY-204 — every run event names exactly one card. Rather than refetch the whole board
  # (Cards.list_cards/1 + Runs.run_summaries_for_board/1) per event per session, funnel each
  # into mark_run_dirty/2: accumulate the dirty card_id and arm a single ~150ms debounce timer.
  # The burst flushes once, scoped to the cards that changed (handle_info(:flush_run_changes, …)).
  #
  # The engine's fine-grained events (Hamaca.Runs.Listener / Hamaca.Runs.RunServer broadcast on the
  # same `board:<id>:runs` topic as the coarse {:run_changed, card_id}) all carry the %Run{} that
  # changed, so each just contributes its card_id to the dirty set.
  def handle_info({:run_changed, card_id}, socket), do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:run_started, %Run{card_id: card_id}}, socket), do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:run_parked, %Run{card_id: card_id}}, socket), do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:run_resumed, %Run{card_id: card_id}}, socket), do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:run_finished, %Run{card_id: card_id}}, socket), do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:node_started, %Run{card_id: card_id}, _execution}, socket),
    do: {:noreply, mark_run_dirty(socket, card_id)}

  def handle_info({:node_finished, %Run{card_id: card_id}, _execution}, socket),
    do: {:noreply, mark_run_dirty(socket, card_id)}

  # RE268 — Talk's transcript, applied only while the open drawer's session matches (the socket
  # is subscribed only for the card whose Talk tab is open, but a message already in flight when
  # the tab is switched away is a real race — this guard makes that a no-op instead of a crash
  # or a leak onto the wrong card).
  def handle_info({:talk_event, %TalkEvent{talk_session_id: session_id} = event}, socket) do
    case socket.assigns.talk_session do
      %TalkSession{id: ^session_id} -> {:noreply, stream_insert(socket, :talk_events, event)}
      _other -> {:noreply, socket}
    end
  end

  def handle_info({:talk_turn_changed, %TalkTurn{talk_session_id: session_id}}, socket) do
    case socket.assigns.talk_session do
      %TalkSession{id: ^session_id} = session ->
        {:noreply, assign(socket, :talk_active_turn, Talk.active_turn(session))}

      _other ->
        {:noreply, socket}
    end
  end

  # RLY-204 — flush the coalesced burst: refetch ONLY the dirty cards' summaries/faces, restream
  # each, and refresh the open drawer's timeline when its card is dirty. This replaces the old
  # per-event Cards.list_cards/1 + Runs.run_summaries_for_board/1 + refresh_face_runs/2 whole-board
  # refetch. Emits [:hamaca, :board, :run_flush] with the coalescing win in numbers.
  def handle_info(:flush_run_changes, socket) do
    board = socket.assigns.board
    dirty = socket.assigns.dirty_run_cards
    flows = socket.assigns.flows

    socket = Enum.reduce(dirty, socket, &flush_dirty_card(&2, &1, board, flows))

    :telemetry.execute(
      [:hamaca, :board, :run_flush],
      %{card_count: MapSet.size(dirty), event_count: socket.assigns.run_flush_events},
      %{board_id: board.id}
    )

    {:noreply,
     socket
     |> assign_stalled()
     |> assign(:dirty_run_cards, MapSet.new())
     |> assign(:run_flush_events, 0)
     |> assign(:run_flush_pending?, false)}
  end

  # RE460 — the owner's standing changed (paid, card saved, cancelled): re-derive the read-only
  # mode and banners in place. A board that just paused closes its open drawer.
  def handle_info({:billing_changed, _user_id}, socket) do
    socket = assign_read_only(socket, socket.assigns.board)

    if socket.assigns.plan_read_only? and not is_nil(socket.assigns.selected_card) and
         socket.assigns.live_action != :card do
      {:noreply, push_patch(socket, to: board_path(socket.assigns))}
    else
      {:noreply, socket}
    end
  end

  # RLY-10 — a board rename (this or another session): retitle live. The
  # broadcast board carries no preloaded stages, so merge just the name onto
  # the already-loaded @board (the open drawer reads @board.stages).
  def handle_info({:board_updated, %Board{} = board}, socket) do
    updated = %{socket.assigns.board | name: board.name, archived_at: board.archived_at}

    {:noreply,
     socket
     |> assign(:board, updated)
     |> assign(:page_title, board.name)
     |> assign_read_only(updated)}
  end

  # RLY-32: a member was removed elsewhere — eject the affected session's open
  # board (access is revoked); every other open session just refreshes its
  # reassign-picker member list.
  def handle_info({:member_removed, user_id}, socket) do
    if socket.assigns.current_scope.user.id == user_id do
      {:noreply,
       socket
       |> put_flash(:info, "You were removed from this board.")
       |> push_navigate(to: ~p"/boards")}
    else
      {:noreply, assign(socket, :members, Members.list_members(socket.assigns.board))}
    end
  end

  @impl true
  def handle_info({:agent_log, entry}, socket) do
    {kept, dropped} = Enum.split([entry.id | socket.assigns.agent_log_ids], 500)

    socket =
      Enum.reduce(dropped, stream_insert(socket, :agent_logs, entry, at: 0), fn id, acc ->
        stream_delete_by_dom_id(acc, :agent_logs, "agent-log-#{id}")
      end)

    {:noreply, assign(socket, :agent_log_ids, kept)}
  end

  # RLY-112: recompute every card's health and re-render ONLY the cards whose state
  # actually changed. list_cards/1 is the same read mount does; it is also how the
  # heartbeat column reaches this socket, since heartbeats deliberately never broadcast.
  def handle_info(:health_tick, socket) do
    cards = Cards.list_cards(socket.assigns.board)
    fresh = health_by_card(cards, socket.assigns.stage_flows)
    previous = socket.assigns.health_by_card

    changed = Enum.filter(cards, &(health_state(fresh, &1.id) != health_state(previous, &1.id)))

    socket =
      socket
      |> assign(:health_by_card, fresh)
      |> assign_run_diagnostics(socket.assigns.board, socket.assigns.run_summaries)

    {:noreply,
     Enum.reduce(changed, socket, fn card, acc ->
       if find_stage_by_id(acc, card.stage_id) do
         stream_insert(acc, stream_name(card.stage_id), card)
       else
         acc
       end
     end)}
  end

  # RLY-112: one event per card per flush, carrying the whole batch. Entries are
  # chronological ascending, so inserting each at: 0 leaves the newest on top.
  def handle_info({:card_log_appended, card_id, entries}, socket) do
    socket =
      case socket.assigns.selected_card do
        %Card{id: ^card_id} -> Enum.reduce(entries, socket, &stream_insert(&2, :activity, &1, at: 0))
        _other -> socket
      end

    {:noreply, refresh_card_health(socket, card_id, List.last(entries))}
  end

  # RE443: the board's setup checklist changed (`Hamaca.Setup`) — another tab, or the install
  # script's API calls. Re-read only the checklist (one query), never the whole board. The
  # shown-once key stays on screen only while step 3 is still the current step.
  # RE446 — in connect mode the connect checklist is re-read too, and the key follows it.
  def handle_info({:setup_changed, _board_id}, socket) do
    setup = Setup.checklist(socket.assigns.board)
    connect = if socket.assigns.setup_connect_mode, do: read_setup_connect(socket.assigns)
    shown = if socket.assigns.setup_connect_mode, do: connect, else: setup
    token = if keep_setup_token?(shown, socket.assigns.setup_peeks), do: socket.assigns.setup_token

    {:noreply, assign(socket, setup: setup, setup_connect: connect, setup_token: token)}
  end

  # `Phoenix.Ecto.SQL.Sandbox` traps exits on the request process by default (recommended for
  # browser-driven tests, so DB connections shut down cleanly instead of corrupting the sandbox
  # when a browser navigates away mid-request) — that requires a catch-all clause here so a
  # linked process exiting normally doesn't crash the LiveView.
  def handle_info({:EXIT, _pid, _reason}, socket), do: {:noreply, socket}

  # Must stay the LAST `handle_info/2` clause. A message with no clause above — a `Hamaca.Events`
  # broadcast this view doesn't consume yet, an orphaned `Task` reply — would otherwise crash
  # every open board with a `FunctionClauseError`. Logged at debug so it stays visible without
  # spamming prod logs.
  def handle_info(msg, socket) do
    Logger.debug("BoardLive ignored unexpected message: #{inspect(msg)}")
    {:noreply, socket}
  end

  defp insert_timeline_entry(socket, %Comment{} = comment) do
    insert_note(socket, comment)
  end

  defp insert_timeline_entry(socket, %Schemas.Activity{} = activity) do
    stream_insert(socket, :activity, activity, at: 0)
  end

  # `stage_flows` is the socket's `Flows.stage_flows/1` snapshot (RE409): a stage is AI-enabled
  # iff it has an entry.
  defp health_by_card(cards, stage_flows) do
    newest = Activity.newest_per_card(Enum.map(cards, & &1.id))
    now = DateTime.utc_now()

    Map.new(cards, fn card ->
      entry = Map.get(newest, card.id)

      state =
        Cards.health(%{
          newest: entry,
          heartbeat_at: card.agent_heartbeat_at,
          ai_active?: Cards.active_owner_type(card) == :ai,
          ai_stage?: Map.has_key?(stage_flows, card.stage_id),
          now: now
        })

      {card.id, %{state: state, entry: entry}}
    end)
  end

  defp health_state(health_by_card, card_id) do
    health_by_card |> Map.get(card_id, %{}) |> Map.get(:state, :none)
  end

  # RLY-137 — the board-face run affordance per card, rebuilt from a fresh card list
  # whenever one is on hand (mount, card_upserted, card_moved, reload_board) rather
  # than patched incrementally like health: face_summary/5 is cheap (pure map lookups
  # over already-loaded :flows / :run_summaries) and a card's stage/status/owner can
  # all move its face at once (e.g. into the queued or review states).
  defp face_runs(cards, flows, summaries, blocked_by) do
    Map.new(cards, fn card ->
      {card.id,
       Runs.face_summary(
         card,
         Cards.active_owner_type(card),
         flows,
         summaries,
         Map.get(blocked_by, card.id, [])
       )}
    end)
  end

  # RLY-191: the two board-level diagnostics recomputed on every :health_tick — the run-face
  # age/stall map (keyed by card_id for the template) and the stopped-work banner. Both read
  # the one diagnosis path in Hamaca.Runs; no re-derivation here. RE320 adds the run face's
  # "Rate limited" chip: one roster read per tick, and the queued-run query only when the whole
  # roster is paused — never a snapshot per card.
  defp assign_run_diagnostics(socket, board, run_summaries) do
    now = DateTime.utc_now()
    progress = Runs.last_progress_by_run(board)
    working = Runs.working_run_ids(board, now)
    roster_rate_limit = Runs.roster_rate_limit(board, now)
    queued = if roster_rate_limit, do: Runs.queued_run_ids(board), else: MapSet.new()

    meta =
      for {card_id, s} <- run_summaries, s.status in Run.active_statuses(), into: %{} do
        progress_at = Map.get(progress, s.run_id) || s.started_at
        rate_limited = if MapSet.member?(queued, s.run_id), do: roster_rate_limit

        stalled? =
          is_nil(rate_limited) and Runs.run_stalled?(progress_at, MapSet.member?(working, s.run_id), now)

        {card_id, %{progress_at: progress_at, stalled?: stalled?, rate_limited: rate_limited}}
      end

    socket
    |> assign(:run_face_meta, meta)
    |> assign(:stopped_work, Runs.stopped_work(board, now))
  end

  defp refresh_face_runs(socket, cards_by_stage) do
    cards = cards_by_stage |> Map.values() |> List.flatten()

    assign(
      socket,
      :face_runs,
      face_runs(cards, socket.assigns.flows, socket.assigns.run_summaries, socket.assigns.blocked_by)
    )
  end

  # RE93 — when a blocker reaches a Done column (or is archived), it is the DEPENDENT's stream
  # entry that must change, and nothing in the dependent's own row did, so no other handler would
  # restream it. Recompute the map, diff it against the previous one, and repaint exactly the
  # cards whose blocker list moved. @vote_counts (the :vote_changed handler) is the existing
  # precedent for this assign-plus-restream idiom.
  #
  # Routed through upsert_card_stream/3 (not a bare stream_insert) so a DEPENDENT sitting in the
  # terminal Done column also repaints: that column is a paged window rebuilt with reset:, which
  # upsert_card_stream already owns, rather than being skipped and left stale until reload.
  defp refresh_blocked_by(socket, cards_by_stage) do
    board = socket.assigns.board
    previous = socket.assigns.blocked_by
    current = Cards.unmet_dependencies(board, board.stages)

    changed =
      previous
      |> Map.keys()
      |> Kernel.++(Map.keys(current))
      |> Enum.uniq()
      |> Enum.filter(&(Enum.sort(Map.get(previous, &1, [])) != Enum.sort(Map.get(current, &1, []))))

    # list_cards/1's own ordering, so the datalist reads the same on this path as on the
    # drawer-open one; the sort is in-memory over a list already in hand.
    flat_cards = cards_by_stage |> Map.values() |> List.flatten() |> Enum.sort_by(&{&1.stage_id, &1.position, &1.id})
    by_id = Map.new(flat_cards, &{&1.id, &1})
    socket = assign(socket, :blocked_by, current)

    # RE93 — a blocker reaching Done changes the SELECTED card's ticks too, and that card's own
    # row did not change, so maybe_refresh_drawer/2 would never fire for it.
    socket =
      case socket.assigns.selected_card do
        # clear_error?: false — this fires on EVERY board broadcast, including ones about other
        # cards entirely. Clearing here would erase the drawer's inline refusal mid-read.
        #
        # cards: — this path runs on every board broadcast, and the caller has ALREADY loaded the
        # whole board into cards_by_stage one line earlier. Handing that list over keeps the
        # datalist as fresh as a re-query would while costing zero extra selects: on an AI-first
        # board, agents emit card_upserted on every status write, and a second
        # list_cards + preload per open drawer per event is the hottest path there is.
        %Card{} = selected -> assign_card_dependencies(socket, selected, clear_error?: false, cards: flat_cards)
        _other -> socket
      end

    Enum.reduce(changed, socket, fn id, acc ->
      card = Map.get(by_id, id)

      if card && find_stage_by_id(acc, card.stage_id) do
        upsert_card_stream(acc, card, cards_by_stage)
      else
        acc
      end
    end)
  end

  # RLY-204 — record that `card_id`'s run changed and arm the debounce timer once per burst.
  # `run_flush_events` counts every event in the burst (across all cards); the dirty MapSet
  # dedupes to the cards to refetch. The pending? gate arms exactly one send_after per burst,
  # mirroring Hamaca.Runs.Scheduler.Server.mark_dirty/1.
  defp mark_run_dirty(socket, card_id) do
    socket =
      socket
      |> assign(:dirty_run_cards, MapSet.put(socket.assigns.dirty_run_cards, card_id))
      |> assign(:run_flush_events, socket.assigns.run_flush_events + 1)

    if socket.assigns.run_flush_pending? do
      socket
    else
      Process.send_after(self(), :flush_run_changes, @run_flush_debounce_ms)
      assign(socket, :run_flush_pending?, true)
    end
  end

  # RLY-204 — refetch one dirty card: recompute its summary + face (scoped, not whole-board),
  # restream it when its stage is loaded and it is unarchived, and refresh the open drawer's
  # timeline when this is the selected card. A hard-deleted card drops out of both maps.
  defp flush_dirty_card(socket, card_id, board, flows) do
    case Cards.get_card(board, card_id) do
      %Card{} = card ->
        summary = Runs.run_summary_for_card(card)

        run_summaries =
          if summary,
            do: Map.put(socket.assigns.run_summaries, card_id, summary),
            else: Map.delete(socket.assigns.run_summaries, card_id)

        face =
          Runs.face_summary(
            card,
            Cards.active_owner_type(card),
            flows,
            run_summaries,
            Map.get(socket.assigns.blocked_by, card_id, [])
          )

        socket =
          socket
          |> assign(:run_summaries, run_summaries)
          |> assign(:face_runs, Map.put(socket.assigns.face_runs, card_id, face))

        socket =
          if is_nil(card.archived_at) and find_stage_by_id(socket, card.stage_id) do
            stream_insert(socket, stream_name(card.stage_id), card)
          else
            socket
          end

        case socket.assigns.selected_card do
          %Card{id: ^card_id} ->
            socket
            |> assign_card_runs(Runs.list_runs_for_card(card))
            |> assign_in_flight_task(card, :refresh)
            |> refresh_steer(card)

          _other ->
            socket
        end

      nil ->
        socket
        |> assign(:run_summaries, Map.delete(socket.assigns.run_summaries, card_id))
        |> assign(:face_runs, Map.delete(socket.assigns.face_runs, card_id))
    end
  end

  # A new newest entry arrived ({:card_log_appended, …}): store it, recompute,
  # and restream the card so the strip updates in place.
  defp refresh_card_health(socket, card_id, newest_entry) do
    case Cards.get_card(socket.assigns.board, card_id) do
      nil ->
        socket

      card ->
        socket = put_card_health(socket, card, newest_entry)

        if is_nil(card.archived_at) and find_stage_by_id(socket, card.stage_id) do
          stream_insert(socket, stream_name(card.stage_id), card)
        else
          socket
        end
    end
  end

  # The card's stage or owners changed but its newest entry did not ({:card_moved, …} /
  # {:card_upserted, …}): recompute from the stored entry; the caller restreams.
  defp refresh_card_health(socket, card_id) do
    entry = socket.assigns.health_by_card |> Map.get(card_id, %{}) |> Map.get(:entry)

    case Cards.get_card(socket.assigns.board, card_id) do
      nil -> socket
      card -> put_card_health(socket, card, entry)
    end
  end

  defp put_card_health(socket, %Card{} = card, entry) do
    state =
      Cards.health(%{
        newest: entry,
        heartbeat_at: card.agent_heartbeat_at,
        ai_active?: Cards.active_owner_type(card) == :ai,
        ai_stage?: ai_stage?(socket, card.stage_id),
        now: DateTime.utc_now()
      })

    assign(socket, :health_by_card, Map.put(socket.assigns.health_by_card, card.id, %{state: state, entry: entry}))
  end

  # "Hamaca AI works here" — a flow works in the stage (RE409), the fact that gates the whole
  # health surface (2026-07-16 rejection). A stage this socket can't see gates closed.
  defp ai_stage?(socket, stage_id), do: Map.has_key?(socket.assigns.stage_flows, stage_id)

  # Groups position-ordered stages under their category, keeping the fixed
  # category order and dropping empty categories (per spec: headers render
  # only for non-empty categories).
  defp group_stages(stages) do
    groups = stages |> Enum.filter(&is_nil(&1.parent_id)) |> Enum.group_by(& &1.category)

    @category_order
    |> Enum.map(&{&1, Map.get(groups, &1, [])})
    |> Enum.reject(fn {_category, category_stages} -> category_stages == [] end)
  end

  # RLY-94 — the chip strip flattens category bands into one ordered stage list.
  defp flat_stages(stage_groups) do
    for {_category, stages} <- stage_groups, stage <- stages, do: stage
  end

  # RE377 — each chip paired with its stage's collapse state (dashed ▸ treatment).
  defp pager_chips(stage_groups, stage_counts, sublanes_by_parent, force_open, stage_force_closed) do
    for stage <- flat_stages(stage_groups) do
      {stage, stage_collapsed?(stage, stage_counts, sublanes_by_parent, force_open, stage_force_closed)}
    end
  end

  # Children grouped under their parent's id, each list ordered Review→Done.
  defp sublanes_by_parent(stages) do
    stages
    |> Enum.filter(&(not is_nil(&1.parent_id)))
    |> Enum.group_by(& &1.parent_id)
    |> Map.new(fn {parent_id, children} -> {parent_id, Enum.sort_by(children, &Stage.sublane_rank(&1.type))} end)
  end

  defp lane_label(:review), do: "Review"
  defp lane_label(:done), do: "Done"
  defp lane_label(type), do: type |> Atom.to_string() |> String.capitalize()

  # The owner dot's color: AI iff a flow works in the stage (RE409 — derived from
  # `Flows.stage_flows/1`, read from the socket's snapshot rather than per card).
  defp stage_owner(%Stage{id: stage_id}, stage_flows) do
    if Map.has_key?(stage_flows, stage_id), do: :ai, else: :human
  end

  # Streams can't be counted, so lane counts live in their own assign,
  # recomputed from the grouped cards (mount, moves) and bumped on create.
  defp stage_counts(stages, cards_by_stage) do
    Map.new(stages, fn stage -> {stage.id, length(Map.get(cards_by_stage, stage.id, []))} end)
  end

  # RLY-48 board derivations: the terminal stage id (for the Done rendering) and the per-card
  # needs_input question previews. Cheap; recomputed alongside the stage counts.
  #
  # RE504 — a different terminal stage drops the Done week cutoff, so the gate re-anchors on the
  # new terminal stage's latest week.
  defp assign_board_derivations(socket, board) do
    terminal_id = terminal_stage_id(board.stages)

    socket
    |> reset_done_cutoff_unless(socket.assigns[:terminal_stage_id] == terminal_id)
    |> assign(:terminal_stage_id, terminal_id)
    |> assign(:needs_input_questions, Cards.needs_input_questions(board))
  end

  defp reset_done_cutoff_unless(socket, true = _same_terminal?), do: socket
  defp reset_done_cutoff_unless(socket, false), do: assign(socket, :done_cutoff, nil)

  defp terminal_stage_id(stages) do
    case Boards.terminal_stage(stages) do
      %Stage{id: id} -> id
      nil -> nil
    end
  end

  # MMF 12c + RLY-111 — a stage renders as the mockup's 44px strip when: the user
  # re-collapsed it this session (stage_force_closed, RLY-111); else NOT when they
  # force-opened it; else when it is collapsed-by-default (RLY-111, count-independent);
  # else when it is empty across its main lane AND all sub-lanes (MMF 12c). An explicit
  # session gesture beats the board-wide setting; the setting beats the count.
  defp stage_collapsed?(%Stage{} = stage, stage_counts, sublanes_by_parent, force_open, stage_force_closed) do
    cond do
      MapSet.member?(stage_force_closed, stage.id) -> true
      MapSet.member?(force_open, stage.id) -> false
      stage.collapsed_by_default -> true
      true -> total_count(stage, stage_counts, sublanes_by_parent) == 0
    end
  end

  defp total_count(stage, stage_counts, sublanes_by_parent) do
    sublanes_by_parent
    |> Map.get(stage.id, [])
    |> Enum.reduce(Map.fetch!(stage_counts, stage.id), fn sub, acc ->
      acc + Map.fetch!(stage_counts, sub.id)
    end)
  end

  # RLY-1 items 2 & 3 — effective per-session collapse state for a main lane or a
  # sub-lane: force_closed wins (user-collapsed), then force_open (user-expanded an
  # empty lane), then the auto default — a sub-lane auto-collapses to its strip when
  # empty (MMF 12c); a main "In progress" lane never auto-collapses.
  defp lane_collapsed?(id, lane, stage_counts, force_open, force_closed) do
    cond do
      MapSet.member?(force_closed, id) -> true
      MapSet.member?(force_open, id) -> false
      lane == :main -> false
      true -> Map.fetch!(stage_counts, id) == 0
    end
  end

  # Only stages of the user's own board are addressable from events.
  # Every action taken in this LiveView is attributed to the signed-in
  # human; the :agent default on the Cards mutators is the API's (MMF 09).
  defp current_actor(socket), do: {:user, socket.assigns.current_scope.user.id}

  # RE247 — the header badge AND the dialog's rows from ONE Runs.stalled_cards/1 call, so the
  # count can never claim a different set than the list names (it replaces RLY-228's
  # count-only assign). Recomputed on mount, on every coalesced run-event flush, when the
  # dialog opens, and after each per-row restart.
  defp assign_stalled(socket) do
    stalled = Runs.stalled_cards(socket.assigns.board)

    socket
    |> assign(:stalled_cards, stalled)
    |> assign(:stalled_count, length(stalled))
  end

  # The list is refreshed either way, so a refused restart still re-renders honest rows.
  # Emptying the list closes the dialog: the header control that opened it is about to
  # disappear, and an empty modal would strand the user behind a backdrop.
  defp after_restart_one(socket, ref, {:ok, _run}) do
    socket =
      socket
      |> assign_stalled()
      |> assign(:stalled_error, nil)
      |> put_flash(:info, "Restarted #{ref}.")

    if socket.assigns.stalled_cards == [], do: assign(socket, :stalled_open, false), else: socket
  end

  # The dialog deliberately stays open on a refusal (RE247 review), so the toast alone is
  # not enough feedback — it paints under the modal's 40% overlay (z-50 vs the modal's
  # z-999), and the natural next click lands on the backdrop and dismisses the dialog
  # instead of the flash. `:stalled_error` renders the same sentence inside `.modal-box`,
  # where the refusal is actually visible; the flash is kept too for parity with the
  # success path and any non-modal (embed) surface.
  defp after_restart_one(socket, _ref, {:error, reason}) do
    message = Runs.retry_refusal_message(reason)

    socket
    |> assign_stalled()
    |> assign(:stalled_error, message)
    |> put_flash(:error, message)
  end

  # RLY-94 — the card-tap bridge payload. `kind` tells the shell which native
  # action bar to render without a fetch: "in_review" at a review gate,
  # "needs_input" when blocked on a human, "failed" for a dead run (RLY-179),
  # nil otherwise. The first two mirror the push deep-link convention
  # (Hamaca.Push.copy/1); "failed" has no push counterpart, since
  # card_status_changed/3 never pushes for :failed. An unknown ref is a silent
  # no-op, like move_card.
  #
  # RLY-234 — also carries `cards`: the tapped card's stage column, ordered
  # exactly as the board renders it (Cards.stage_column/2), each entry with
  # its own `kind`. This `cards` key is the wire contract the native shell
  # reads (board_screen.dart navContextForTap → payload['cards']); keep the
  # two in lockstep. Native swipe (CardScreen) computes prev/next from this
  # list locally, with no per-swipe network round trip.
  defp push_card_tap(socket, ref) do
    board = socket.assigns.board

    case Cards.get_card_by_ref(board, ref) do
      %Card{} = card ->
        push_event(socket, "card-tap", %{
          ref: ref,
          board: board.slug,
          kind: card_tap_kind(card),
          cards: tapped_column(board, card)
        })

      nil ->
        socket
    end
  end

  defp tapped_column(board, %Card{stage_id: stage_id}) do
    board
    |> Cards.stage_column(stage_id)
    |> Enum.map(&%{ref: Cards.ref(board, &1), kind: card_tap_kind(&1)})
  end

  defp card_tap_kind(%Card{status: :in_review}), do: "in_review"
  defp card_tap_kind(%Card{status: :needs_input}), do: "needs_input"
  defp card_tap_kind(%Card{status: :failed}), do: "failed"
  defp card_tap_kind(%Card{}), do: nil

  defp find_stage(socket, stage_id) do
    find_stage_by_id(socket, String.to_integer(stage_id))
  end

  defp find_stage_by_id(socket, stage_id) do
    Enum.find(socket.assigns.board.stages, &(&1.id == stage_id))
  end

  # RE281 — ONE place that shuts the drawer header's popovers, so every path that must
  # dismiss them (a selection, Esc, opening a different card) says it once instead of
  # each re-listing which popovers exist. Clearing the filter here is what makes the
  # stage list always reopen on a clean query.
  defp close_header_popovers(socket) do
    socket
    |> assign(:overflow_open, false)
    |> assign(:stage_menu_open, false)
    |> assign(:stage_filter, "")
  end

  # Drawer move targets: EVERY stage on this board, in hierarchical order, as shared
  # <.stage_picker> rows (RE502). RE281 — the header's Move-to popover LISTS the current stage,
  # marked (the call site's `stage_marks`) and inert, rather than hiding it, so the picker
  # doubles as a "where am I" readout. A sub-lane is a nested "Review" / "Done" row whose
  # display name ("Code · Review") is never the composite internal Stage.name ("Code:Review").
  defp move_targets(board, stage_flows) do
    StagePickerComponents.stage_rows(board.stages, stage_flows |> Map.keys() |> MapSet.new())
  end

  # The drawer header chip and "Stage" rail label render whatever stage
  # is selected, including a sub-lane child — sanitize it the same way the
  # move menu's rows do, so the composite internal Stage.name ("Code:Review")
  # never reaches either spot. The parent resolves from `stages`, never the DB.
  defp drawer_stage_name(%Stage{parent_id: nil} = stage, _stages), do: stage.name

  defp drawer_stage_name(%Stage{parent_id: parent_id} = stage, stages) do
    Boards.stage_display_name(stage, Enum.find(stages, &(&1.id == parent_id)))
  end

  defp resolve_stage(socket, stage_id) do
    case parse_int(stage_id) do
      nil -> nil
      id -> find_stage_by_id(socket, id)
    end
  end

  # The drop index from the DnD hook; the drawer omits it, meaning
  # "append to the bottom" — the target's current count clamps to the
  # last slot inside Cards.move_card/3.
  defp resolve_index(%{"index" => index}, _socket, _stage), do: parse_int(index)
  defp resolve_index(_params, socket, stage), do: Map.fetch!(socket.assigns.stage_counts, stage.id)

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_int(_value), do: nil

  # RE260 — a merged (Hide steps) column names an ACTIVITY, not a step, and
  # StoryMap.resolve_placement/2 is total: passing the decoded `%{story_activity_id: _}` straight
  # through would write `story_step_id: nil`. So a user who hides steps and drags a card one lane
  # down to change its RELEASE would silently lose the card's step — data loss from a gesture
  # that looks purely vertical. The artboard does exactly that (`onDropCell(e, (col.merged ||
  # col.noTask) ? null : …)`, line ~530) and gets away with it because the mock persists nothing.
  #
  # Rule instead: keep the existing step when it belongs to the activity being dropped on, and
  # clear it only when the card genuinely changes activities. A `ns:` (`— No step yet`) drop is a
  # different key and still clears — that is the point of that column.
  defp merged_drop_attrs(placement, column, card, steps) do
    if StoryMapGrid.merged_column?(column) and keeps_step?(card, placement, steps) do
      placement |> Map.delete(:story_activity_id) |> Map.put(:story_step_id, card.story_step_id)
    else
      placement
    end
  end

  defp keeps_step?(%Card{story_step_id: nil}, _placement, _steps), do: false

  defp keeps_step?(%Card{story_step_id: step_id}, %{story_activity_id: activity_id}, steps) do
    Enum.any?(steps, &(&1.id == step_id and &1.story_activity_id == activity_id))
  end

  defp resolve_actor(%{"actor_type" => "agent"}), do: :agent

  defp resolve_actor(%{"actor_type" => "user", "user_id" => user_id}) do
    case parse_int(user_id) do
      nil -> nil
      id -> {:user, id}
    end
  end

  defp resolve_actor(_params), do: nil

  defp apply_owner_change(socket, {:ok, %Card{} = card}), do: {:noreply, refresh_card(socket, card)}
  defp apply_owner_change(socket, {:error, _reason}), do: {:noreply, socket}

  # A persisted baton change: sync the drawer assigns and re-stream the
  # card so the board card re-renders its colour/badge. Also recomputes
  # the needs-input panel's question from the fresh timeline (MMF 14).
  defp refresh_card(socket, %Card{} = card) do
    activity = Activity.list_activity(card, limit: @activity_render_limit)

    socket
    |> assign(:selected_card, card)
    |> prune_task_edit(card)
    |> assign(:attachment_types, Attachments.content_types(card))
    |> assign(:body_loading?, false)
    |> assign_question(card, activity)
    |> assign(:answer_step, 0)
    |> assign(:answer_values, %{})
    |> reset_images(:answer_images)
    |> assign(:answer_form, empty_answer_form())
    |> assign_review(card)
    # the card may have parked/resumed a run since the last refresh
    |> assign_card_runs(Runs.list_runs_for_card(card))
    |> assign_in_flight_task(card, :refresh)
    |> assign_steer(card)
    |> stream_notes(Activity.list_conversation(card))
    |> stream(:activity, activity, reset: true)
    |> assign_card_dependencies(card)
    |> stream_insert(stream_name(card.stage_id), card)
  end

  # RE356 — the baton at task level. `:open` (a fresh drawer) opens exactly the in-flight task,
  # so no active run means everything collapsed. `:refresh` (any card/run refresh) moves the open
  # task only when the in-flight task CHANGED — the new one opens, the finished one collapses —
  # and otherwise leaves the reader's own open/closed choice alone. Either move re-clamps.
  defp assign_in_flight_task(socket, %Card{} = card, :open) do
    id = Runs.in_flight_sub_task_id(card)

    socket
    |> assign(in_flight_task_id: id, open_task_id: id, task_full?: false)
    |> assign_tasks_lock(card)
  end

  defp assign_in_flight_task(socket, %Card{} = card, :refresh) do
    current = socket.assigns.in_flight_task_id

    socket =
      case Runs.in_flight_sub_task_id(card) do
        ^current -> socket
        id -> assign(socket, in_flight_task_id: id, open_task_id: id, task_full?: false)
      end

    assign_tasks_lock(socket, card)
  end

  # RE507 — a run starting (the lock turning true) closes whatever task editing is open; the
  # violet note replaces it. A parked or finished run gives the list back.
  defp assign_tasks_lock(socket, %Card{} = card) do
    if Runs.tasks_locked?(card) do
      socket |> assign(:tasks_locked?, true) |> reset_task_edit()
    else
      assign(socket, :tasks_locked?, false)
    end
  end

  # RE507 — every piece of task-editing state, closed: mount, drawer open, a lock, and each opener
  # (only one task surface is ever open at a time).
  defp reset_task_edit(socket) do
    assign(socket,
      editing_task_id: nil,
      task_form: nil,
      task_menu_id: nil,
      confirm_delete_task_id: nil,
      adding_task?: false,
      add_task_form: nil
    )
  end

  # RE507 — a task named by the edit state that is no longer on the card (deleted elsewhere, or a
  # Plan full replace) drops out of it silently. Tolerates state already reset by a prior refresh.
  defp prune_task_edit(socket, %Card{sub_tasks: tasks}) when is_list(tasks) do
    ids = MapSet.new(tasks, & &1.id)

    socket
    |> drop_stale_task(:editing_task_id, ids, task_form: nil)
    |> drop_stale_task(:confirm_delete_task_id, ids)
    |> drop_stale_task(:task_menu_id, ids)
  end

  defp prune_task_edit(socket, _card), do: socket

  defp drop_stale_task(socket, key, ids, also \\ []) do
    id = Map.fetch!(socket.assigns, key)
    if is_nil(id) or MapSet.member?(ids, id), do: socket, else: assign(socket, [{key, nil} | also])
  end

  @locked_tasks_flash "Tasks are read-only while the agent works them."
  @archived_tasks_flash "Archived cards are read-only."

  # nil when a human may edit `card`'s tasks now; otherwise {flash, whether the run lock is why}.
  defp task_edit_refusal(%Card{archived_at: %DateTime{}}), do: {@archived_tasks_flash, false}

  defp task_edit_refusal(%Card{} = card) do
    if Runs.tasks_locked?(card), do: {@locked_tasks_flash, true}
  end

  defp task_event("open_task_menu", %{"id" => id}, _card, socket) do
    case parse_int(id) do
      nil ->
        socket

      task_id ->
        menu = if socket.assigns.task_menu_id == task_id, do: nil, else: task_id
        socket |> reset_task_edit() |> assign(:task_menu_id, menu)
    end
  end

  defp task_event("edit_task", %{"id" => id}, card, socket) do
    with task_id when is_integer(task_id) <- parse_int(id),
         {:ok, task} <- Cards.get_task(card, task_id) do
      socket
      |> reset_task_edit()
      |> assign(
        editing_task_id: task.id,
        task_form: to_form(%{"title" => task.title, "body" => task.body || ""}, as: :task),
        open_task_id: task.id,
        task_full?: false
      )
    else
      _ -> socket
    end
  end

  defp task_event("save_task", %{"id" => id, "task" => %{} = attrs}, card, socket) do
    case parse_int(id) do
      task_id when is_integer(task_id) ->
        case Cards.update_task(card, task_id, Map.take(attrs, ["title", "body"])) do
          {:ok, _task} ->
            socket |> assign(editing_task_id: nil, task_form: nil) |> reload_selected_card(card)

          {:error, %Ecto.Changeset{} = changeset} ->
            assign(socket, :task_form, to_form(Map.put(changeset, :action, :update), as: :task))

          {:error, :not_found} ->
            assign(socket, editing_task_id: nil, task_form: nil)
        end

      _ ->
        socket
    end
  end

  defp task_event("move_task", %{"id" => id, "to_position" => to_position}, card, socket) do
    socket = assign(socket, :task_menu_id, nil)

    with task_id when is_integer(task_id) <- parse_int(id),
         position when is_integer(position) <- parse_int(to_position),
         {:ok, _task} <- Cards.move_task(card, task_id, position) do
      reload_selected_card(socket, card)
    else
      _ -> socket
    end
  end

  defp task_event("confirm_delete_task", %{"id" => id}, _card, socket) do
    case parse_int(id) do
      nil -> socket
      task_id -> socket |> reset_task_edit() |> assign(:confirm_delete_task_id, task_id)
    end
  end

  defp task_event("delete_task", %{"id" => id}, card, socket) do
    socket = assign(socket, :confirm_delete_task_id, nil)

    with task_id when is_integer(task_id) <- parse_int(id),
         {:ok, _task} <- Cards.delete_task(card, task_id) do
      reload_selected_card(socket, card)
    else
      _ -> socket
    end
  end

  defp task_event("start_add_task", _params, _card, socket) do
    socket
    |> reset_task_edit()
    |> assign(adding_task?: true, add_task_form: empty_add_task_form())
  end

  # Enter on a blank title stops adding (no write, no error); a title saves and keeps adding with a
  # fresh empty row (its input id is keyed on the task count, so it re-mounts focused).
  defp task_event("save_new_task", %{"task" => %{"title" => title}}, card, socket) when is_binary(title) do
    case String.trim(title) do
      "" ->
        assign(socket, adding_task?: false, add_task_form: nil)

      trimmed ->
        case Cards.add_tasks(card, [%{"title" => trimmed}]) do
          {:ok, _tasks} ->
            socket |> assign(:add_task_form, empty_add_task_form()) |> reload_selected_card(card)

          {:error, %Ecto.Changeset{} = changeset} ->
            assign(socket, :add_task_form, to_form(Map.put(changeset, :action, :insert), as: :task))
        end
    end
  end

  defp task_event(_event, _params, _card, socket), do: socket

  defp empty_add_task_form, do: to_form(%{"title" => ""}, as: :task)

  # RE507 — after a task write, the drawer and the board card refresh at once from a fresh card
  # (the same path as toggle_sub_task); the {:card_upserted, _} broadcast that follows re-runs it.
  defp reload_selected_card(socket, %Card{id: id}) do
    case Cards.get_card(socket.assigns.board, id) do
      %Card{} = fresh -> refresh_card(socket, fresh)
      nil -> socket
    end
  end

  # RE93 — the drawer's two rails plus the add-input's datalist. The two rails are cheap indexed
  # selects on the dependency table; the datalist needs the board's whole card list, which is the
  # expensive part, so `:cards` lets a caller that already holds one hand it over instead of
  # paying for a second `list_cards` + preload. Only the drawer-fill path (which holds no card
  # list) falls back to querying.
  #
  # `:clear_error?` distinguishes the WRITE paths (opening/refreshing the drawer, and a successful
  # set_dependencies) — which own the error assign and reset it — from the passive board-broadcast
  # refresh, which must leave whatever the reader is looking at alone.
  defp assign_card_dependencies(socket, %Card{} = card, opts \\ []) do
    board = socket.assigns.board
    cards = Keyword.get_lazy(opts, :cards, fn -> Cards.list_cards(board) end)

    options =
      for c <- cards,
          c.id != card.id,
          do: %{ref: Card.format_ref(board.key, c.ref_number), title: c.title}

    dependencies = Cards.list_dependencies(board, card)

    socket
    |> assign(:card_dependencies, dependencies)
    |> assign(:card_dependents, Cards.list_dependents(board, card))
    |> assign(:dependency_options, options)
    |> assign(:dependency_suggestions, dependency_suggestions(options, dependencies, socket.assigns.dependency_input))
    |> then(&if Keyword.get(opts, :clear_error?, true), do: assign(&1, :dependency_error, nil), else: &1)
  end

  # RE474 — the embedded touch box's in-page suggestion list (the native host has no working
  # <datalist>). The filter lives here, never in the template: a case-insensitive substring on
  # ref or title, minus the card's current blockers, in option order, capped.
  @dependency_suggestion_limit 5
  @spec dependency_suggestions([%{ref: String.t(), title: String.t()}], [%{ref: String.t()}], String.t()) ::
          [%{ref: String.t(), title: String.t()}]
  defp dependency_suggestions(options, current_dependencies, query) do
    case query |> String.trim() |> String.downcase() do
      "" ->
        []

      needle ->
        taken = MapSet.new(current_dependencies, & &1.ref)

        options
        |> Enum.filter(fn opt ->
          not MapSet.member?(taken, opt.ref) and
            (String.contains?(String.downcase(opt.ref), needle) or String.contains?(String.downcase(opt.title), needle))
        end)
        |> Enum.take(@dependency_suggestion_limit)
    end
  end

  # RE93 — the add/remove_dependency handlers both funnel here: the rail edits the whole set, not
  # one edge, so both send the full new ref list to Cards.set_dependencies/4, the one write path
  # the API and CLI also use. assign_card_dependencies/3 clears :dependency_error on success and
  # the add-input empties with it; the failure branch does NOT route through it, so both the
  # just-set error AND the text that caused it survive for the reader to correct.
  defp apply_dependency_change(socket, refs) do
    board = socket.assigns.board
    card = socket.assigns.selected_card
    actor = {:user, socket.assigns.current_scope.user.id}

    case Cards.set_dependencies(board, card, refs, actor) do
      {:ok, _card} ->
        {:noreply,
         socket
         |> assign(:dependency_input, "")
         |> assign(:dependency_adding?, false)
         |> assign_card_dependencies(card)
         |> push_event("dependency_added", %{})}

      {:error, reason} ->
        {:noreply, assign(socket, :dependency_error, Cards.dependency_error_message(reason))}
    end
  end

  # Approve/reject moved the card: re-stream the source and target stage
  # columns (and counts) exactly like any move, then refresh the drawer to
  # the updated card — review panel and timeline included.
  defp refresh_after_review(socket, %Card{} = before, %Card{} = updated) do
    socket
    |> apply_move(before.stage_id, updated)
    |> refresh_card(updated)
  end

  # RE388 (revisits RLY-115 for board mode) — a primary review decision (Approve / Request
  # changes) dispatches the card, so the drawer moves on to the next card in the SAME lane (the
  # exact stage row the card sat in — a substage like Spec:Review, never its parent) that is still
  # awaiting review: the one below the decided card, wrapping to the top. The lane order is the
  # pre-decision Cards.stage_column/2 order the handler captured, because the decided card has
  # usually left the lane by now. Advancing flashes where the decided card went and patches via
  # card_path/2 (select_card's path), whose handle_params resets the review panel and closes the
  # mockup viewer. No other card awaiting review → close the drawer silently, as RLY-115 did.
  # apply_move/3 always runs first: the acting session's column re-stream depends on it.
  # Card mode (/cards/:ref) keeps refresh-in-place — the native shell owns dismissal (RLY-87)
  # and there is no board behind the drawer.
  defp after_review_decision(
         %{assigns: %{live_action: :card}} = socket,
         _decision,
         %Card{} = before,
         %Card{} = updated,
         _lane_ids
       ) do
    refresh_after_review(socket, before, updated)
  end

  defp after_review_decision(socket, decision, %Card{} = before, %Card{} = updated, lane_ids) do
    socket = apply_move(socket, before.stage_id, updated)

    case Cards.next_awaiting_review(socket.assigns.board, before.stage_id, lane_ids, before.id) do
      nil ->
        close_drawer_after_action(socket)

      next_ref ->
        socket
        |> put_flash(:info, review_decision_flash(socket, decision, before, updated))
        |> push_patch(to: card_path(socket.assigns, next_ref))
    end
  end

  # The lane's card ids in column order — captured BEFORE the decision moves the card out of it.
  defp lane_ids(socket, %Card{stage_id: stage_id}) do
    socket.assigns.board |> Cards.stage_column(stage_id) |> Enum.map(& &1.id)
  end

  # Names where the decided card actually landed. A decision always moves the card (an Approve with
  # no next stage or substage is refused, never completed in place).
  defp review_decision_flash(socket, decision, %Card{} = before, %Card{} = updated) do
    ref = Cards.ref(socket.assigns.board, before)
    destination = Boards.stage_display_name(find_stage_by_id(socket, updated.stage_id))

    case decision do
      :approved -> "Approved #{ref} → #{destination}"
      :rejected -> "Sent #{ref} back to #{destination}"
    end
  end

  defp close_drawer_after_action(socket) do
    push_patch(socket, to: board_path(socket.assigns))
  end

  # RE323 — the one advance-or-send rule for the needs-input stepper: a non-final step moves on
  # to the next question, the final step sends the batch. Next and Send to AI are the two halves.
  # RE428 — an option click or ⌘↵ while an answer image uploads records the value but commits
  # nothing (see the in-flight answer_* clause).
  defp commit_step(%{assigns: %{uploads: %{answer_images: %{entries: [_ | _]}}}} = socket), do: socket

  defp commit_step(%{assigns: %{answer_questions: questions, answer_step: step}} = socket)
       when step < length(questions) - 1, do: advance_step(socket)

  defp commit_step(socket), do: submit_answers(socket)

  # RE323 — commit `step` only when it is the step on screen and it now has an answer.
  defp maybe_commit_step(%{assigns: %{answer_step: step, answer_values: values}} = socket, step)
       when is_map_key(values, step), do: commit_step(socket)

  defp maybe_commit_step(socket, _step), do: socket

  defp advance_step(%{assigns: %{answer_questions: questions, answer_step: step}} = socket),
    do: go_to_step(socket, min(step + 1, length(questions) - 1))

  # RE428 — a step change shows the target step's images; the refused-image errors were the
  # previous step's.
  defp go_to_step(socket, step) do
    socket
    |> assign(:answer_step, step)
    |> put_image_errors(:answer_images, [])
  end

  # RLY-71 — compose one numbered Q->A comment and reuse Cards.answer_input/4, which records the
  # comment, resumes the card, and logs one :input_answered (unchanged contract). RE428 — each
  # question's images post as its own FROM ANSWER · Q<n> note, in the same transaction.
  defp submit_answers(%{assigns: %{selected_card: card, answer_questions: questions, answer_values: values}} = socket) do
    answer = Cards.compose_answer(questions, values)

    case Cards.answer_input(card, answer, current_actor(socket), image_notes: answer_image_notes(socket)) do
      {:ok, updated} -> socket |> after_answer(updated) |> reset_images(:answer_images)
      {:error, _changeset} -> socket
    end
  end

  # RE428 — `[{question number, image ids}]` for every question with pending images, ascending.
  defp answer_image_notes(socket) do
    for {step, [_ | _] = images} <- Enum.sort(socket.assigns.answer_images_pending),
        do: {step + 1, Enum.map(images, & &1.id)}
  end

  # RLY-71/RE323 — the stepper's answer_values after typing `text` for `step`. Non-blank text is
  # the answer. Blank clears a typed answer but keeps a picked option: the textarea shows "" for a
  # picked option, so a blank ⌘+Enter there means "commit the option", not "unanswer the step".
  defp record_text(%{answer_questions: questions, answer_values: values}, step, text) do
    options = questions |> Enum.at(step, %{}) |> Map.get("options", [])

    cond do
      String.trim(text) != "" -> Map.put(values, step, text)
      Map.get(values, step) in options -> values
      true -> Map.delete(values, step)
    end
  end

  # RLY-115 — an answered block resumes the card, so the drawer's job is done:
  # re-stream the card tile (the amber badge flips off synchronously, as
  # refresh_card/2 does today), refresh the board-level question previews, then
  # patch back to the board URL. Card mode keeps refresh-in-place (RLY-87).
  defp after_answer(%{assigns: %{live_action: :card}} = socket, %Card{} = updated) do
    refresh_card(socket, updated)
  end

  defp after_answer(socket, %Card{} = updated) do
    socket
    |> stream_insert(stream_name(updated.stage_id), updated)
    |> assign(:needs_input_questions, Cards.needs_input_questions(socket.assigns.board))
    |> close_drawer_after_action()
  end

  # MMF 15 — the drawer's review-panel assigns. Recomputed on every drawer
  # refresh so the panel appears/disappears as the status changes and the
  # note sub-panel collapses after a transition.
  defp assign_review(socket, %Card{status: :in_review} = card) do
    socket
    |> assign(
      review_gate: review_gate_info(socket, card),
      reject_open: false,
      reject_form: empty_reject_form(),
      reject_error: nil
    )
    |> reset_images(:reject_images)
  end

  defp assign_review(socket, _card) do
    socket
    |> assign(
      review_gate: nil,
      reject_open: false,
      reject_form: empty_reject_form(),
      reject_error: nil
    )
    |> reset_images(:reject_images)
  end

  # Gate info for the review panel, or nil unless the card sits in a review-type stage —
  # mirroring Cards.approve/reject's :not_in_review guard so Approve/Request changes only
  # render where the transition can succeed.
  defp review_gate_info(socket, %Card{} = card) do
    stage = find_stage_by_id(socket, card.stage_id)

    if stage.type == :review do
      approve_target = Cards.approve_target(card)
      reject_target = Cards.reject_target(card)
      can_approve = approve_target != nil

      %{
        approve_label: approve_target && approve_label(approve_target),
        can_approve: can_approve,
        approve_blocked_reason: if(!can_approve, do: Cards.no_next_stage_message(card)),
        reject_target_name: reject_target && Boards.stage_display_name(reject_target),
        can_reject: reject_target != nil
      }
    end
  end

  # Derived from the domain target (Cards.approve_target/1) so the label can never drift from the
  # actual move. stage_display_name/1 renders a Done substage as "<Parent> · Done" (not the
  # internal composite "<Parent>:Done"). A gate with no target offers no Approve at all (RE492).
  defp approve_label(%Stage{} = target), do: "Approve → #{Boards.stage_display_name(target)}"

  defp empty_reject_form, do: to_form(%{"note" => ""}, as: :reject)

  # The move already persisted; stream items can't be reordered in
  # place, so refetch and reset the source and target stage streams,
  # refresh the lane counts, and keep the drawer in sync when the moved
  # card is the selected one.
  # RLY-217 — the stranding pre-check: a live run out of its work lane prompts instead of
  # moving (prompt_stranded_move/7); otherwise the move proceeds as before.
  defp move_or_prompt(socket, ref, %Card{} = card, %Stage{} = stage, index, drag?) do
    case Cards.stranded_run(card, stage) do
      nil -> apply_ordinary_move(socket, card, stage, index, drag?)
      %Run{} = run -> {:noreply, prompt_stranded_move(socket, ref, card, stage, index, run, drag?)}
    end
  end

  defp apply_ordinary_move(socket, %Card{} = card, %Stage{} = stage, index, drag?) do
    reveal = if drag?, do: drop_reveal(socket, stage)

    case Cards.move_card(card, stage, index, current_actor(socket)) do
      {:ok, moved} ->
        {:noreply,
         socket
         |> apply_move(card.stage_id, moved)
         |> reveal_drop_target(stage, reveal)
         |> maybe_warn_over_wip(stage, card.stage_id)}

      _error ->
        {:noreply, socket}
    end
  end

  # RLY-217 — a drop/menu-move that would strand a live run: do NOT move. Stash the intent so
  # the modal (rendered from @pending_move) can name the exact consequence, and restream the
  # source + destination lanes so the optimistically-dragged card visibly returns to origin.
  # RE506: `drag?` rides along so confirm_move opens a collapsed target exactly as a direct drop.
  defp prompt_stranded_move(socket, ref, %Card{} = card, %Stage{} = stage, index, %Run{} = run, drag?) do
    pending = %{
      ref: ref,
      source_stage_id: card.stage_id,
      target_stage_id: stage.id,
      target_stage_name: stage.name,
      index: index,
      run_id: run.id,
      status: run.status,
      node: run.current_node,
      flow_key: run.flow_key,
      drag?: drag?
    }

    socket
    |> assign(:pending_move, pending)
    |> restream_lanes([card.stage_id, stage.id])
  end

  # RE386 — the re-read can be stale (the event raced the commit), so the moved card
  # is placed authoritatively: never in the source column, always in the target.
  defp apply_move(socket, source_stage_id, %Card{} = moved) do
    cards_by_stage =
      socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id) |> place_card(moved)

    socket
    |> restream_source(source_stage_id, moved, cards_by_stage)
    |> restream_stage(moved.stage_id, cards_by_stage)
    |> assign(:stage_counts, stage_counts(socket.assigns.board.stages, cards_by_stage))
    |> refresh_selected_after_move(moved)
  end

  # RLY-53 / RE504 — the single windowing gate: the terminal Done column streams only its
  # revealed weeks (cards done at or after @done_cutoff), each preceded by a week marker item;
  # every other stage streams its full list from cards_by_stage. Route every (re)stream of a
  # stage through here so the Done window, its markers and @done_more? hold identically on
  # mount, load-more, reload, move, and realtime restream. `drop?` filters cards out of the
  # window before grouping (restream_source/4's departed card), so an emptied week loses its
  # marker too.
  defp stream_stage(socket, stage_id, cards_by_stage, opts \\ []) do
    {socket, window} = stage_window(socket, stage_id, cards_by_stage)
    stream(socket, stream_name(stage_id), window, opts)
  end

  defp stage_window(socket, stage_id, cards_by_stage, drop? \\ fn _card -> false end) do
    if stage_id == socket.assigns.terminal_stage_id do
      done_window(socket, find_stage_by_id(socket, stage_id), drop?)
    else
      {socket, cards_by_stage |> Map.get(stage_id, []) |> Enum.reject(drop?)}
    end
  end

  # RE504 — ensure the cutoff, then read the revealed weeks. A missing cutoff, or one that now
  # reveals nothing (its weeks emptied), re-anchors on the latest non-empty week, so the column
  # never shows a button over nothing. No Done cards: no cutoff, no items, no button.
  defp done_window(socket, %Stage{} = terminal, drop?) do
    %{done_cutoff: cutoff, viewer_zone: zone} = socket.assigns
    revealed = if cutoff, do: done_cards(terminal, cutoff, drop?), else: []

    {cutoff, revealed} =
      case revealed do
        [] -> anchor_latest_week(terminal, zone, drop?)
        revealed -> {cutoff, revealed}
      end

    socket =
      socket
      |> assign(:done_cutoff, cutoff)
      |> assign(:done_more?, cutoff != nil and Cards.done_before?(terminal, cutoff))

    {socket, done_week_items(revealed, zone)}
  end

  defp anchor_latest_week(terminal, zone, drop?) do
    case Cards.latest_done_cutoff(terminal, zone) do
      nil -> {nil, []}
      latest -> {latest, done_cards(terminal, latest, drop?)}
    end
  end

  defp done_cards(terminal, cutoff, drop?), do: terminal |> Cards.list_done_cards(cutoff) |> Enum.reject(drop?)

  # RE504 — the terminal stream's items: each week's marker map, then that week's cards, newest
  # week first. A marker's id ("week-<iso monday>") gives it the stream's default
  # stage_cards_<id>-week-<date> DOM id; labels read the clock at stream time.
  defp done_week_items(cards, zone) do
    now = DateTime.utc_now()

    cards
    |> DoneWeeks.group(zone)
    |> Enum.with_index()
    |> Enum.flat_map(fn {{week_start, week_cards}, index} ->
      %{title: title, range: range} = DoneWeeks.label(week_start, now, zone)

      marker = %{
        id: "week-" <> Date.to_iso8601(week_start),
        week_start: week_start,
        title: title,
        range: range,
        count: length(week_cards),
        first?: index == 0
      }

      [marker | week_cards]
    end)
  end

  # RLY-53 — the terminal Done column is a bounded window, so an upsert there
  # re-derives the window (a blind stream_insert could surface a card meant to
  # stay behind "Show more"). Every other stage upserts in place by DOM id.
  defp upsert_card_stream(socket, %Card{stage_id: stage_id} = card, cards_by_stage) do
    if stage_id == socket.assigns.terminal_stage_id do
      stream_stage(socket, stage_id, cards_by_stage, reset: true)
    else
      stream_insert(socket, stream_name(stage_id), card)
    end
  end

  defp restream_stage(socket, stage_id, cards_by_stage) do
    stream_stage(socket, stage_id, cards_by_stage, reset: true)
  end

  # RE386 — a move's source column. The terminal Done window is read from the DB
  # (stage_window/4), which may still hold the card that just left, so it is
  # filtered out there too — before grouping, so an emptied week drops its marker
  # (RE504); a reorder (source == target) keeps it.
  defp restream_source(socket, source_stage_id, %Card{} = moved, cards_by_stage) do
    departed? = &(&1.id == moved.id and moved.stage_id != source_stage_id)
    {socket, window} = stage_window(socket, source_stage_id, cards_by_stage, departed?)

    stream(socket, stream_name(source_stage_id), window, reset: true)
  end

  # A card composed into a column: on top of a non-terminal column; through the gate in the
  # terminal Done column, so it lands under This week's marker (RE504).
  defp insert_created_card(socket, %Card{stage_id: stage_id} = card) do
    if stage_id == socket.assigns.terminal_stage_id do
      stream_stage(socket, stage_id, %{}, reset: true)
    else
      stream_insert(socket, stream_name(stage_id), card, at: 0)
    end
  end

  # RE386 — a card lives in exactly one column: drop its DOM id from every stage
  # stream but its own (main lanes, sub-lanes and Done; deleting an absent id is a
  # no-op). The target stream is left alone so a re-insert updates in place.
  defp delete_card_from_other_streams(socket, %Card{} = card) do
    socket.assigns.board.stages
    |> Enum.reject(&(&1.id == card.stage_id))
    |> Enum.reduce(socket, fn stage, acc ->
      stream_delete_by_dom_id(acc, stream_name(stage.id), card_dom_id(stage.id, card))
    end)
  end

  # RE386 — reconcile a (possibly stale) cards_by_stage read with the authoritative
  # card from an event: remove it from every other stage, and replace it in place in
  # its own stage, or insert it at its position order (appending as a fallback).
  defp place_card(cards_by_stage, %Card{id: id, stage_id: stage_id} = card) do
    cards_by_stage
    |> Map.new(fn {sid, cards} -> {sid, Enum.reject(cards, &(&1.id == id and sid != stage_id))} end)
    |> Map.update(stage_id, [card], &put_card(&1, card))
  end

  defp put_card(cards, %Card{id: id} = card) do
    if Enum.any?(cards, &(&1.id == id)) do
      Enum.map(cards, &if(&1.id == id, do: card, else: &1))
    else
      {before, rest} = Enum.split_while(cards, &before_position?(&1, card))
      before ++ [card | rest]
    end
  end

  defp before_position?(%Card{position: a}, %Card{position: b}) when is_integer(a) and is_integer(b), do: a <= b
  defp before_position?(_other, _card), do: true

  # RLY-145 — refetch all board cards once and stream-reset each given lane.
  # Every expand gesture routes here: items streamed while a container was
  # hidden were consumed at render time and dropped, so revealing a lane must
  # re-send its cards. Goes through stream_stage/4 (via restream_stage/3) so
  # the Done week window (RLY-53, RE504) still holds.
  defp restream_lanes(socket, []), do: socket

  defp restream_lanes(socket, stage_ids) do
    cards_by_stage = socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)
    Enum.reduce(stage_ids, socket, &restream_stage(&2, &1, cards_by_stage))
  end

  defp sublane_ids(socket, stage_id) do
    socket.assigns.sublanes_by_parent |> Map.get(stage_id, []) |> Enum.map(& &1.id)
  end

  # The one definition of "open" for this session (MMF 12c / RLY-1 / RLY-111) — the strip click,
  # the lane-header toggle and a drag-drop (RE506) all route here. A stage opens by leaving
  # stage_force_closed and entering force_open; a lane by leaving force_closed and entering
  # force_open. RLY-145: everything revealed is restreamed (stream items are consumed at render,
  # so lanes streamed while collapsed would otherwise come up empty).
  defp open_stage(socket, stage_id) do
    socket
    |> update(:stage_force_closed, &MapSet.delete(&1, stage_id))
    |> update(:force_open, &MapSet.put(&1, stage_id))
    |> restream_lanes([stage_id | sublane_ids(socket, stage_id)])
  end

  defp open_lane(socket, lane_id) do
    socket
    |> update(:force_closed, &MapSet.delete(&1, lane_id))
    |> update(:force_open, &MapSet.put(&1, lane_id))
    |> restream_lanes([lane_id])
  end

  # A top-level stage's own cards are its :main lane; a sub-lane is the lane of its type.
  defp stage_lane(%Stage{parent_id: nil}), do: :main
  defp stage_lane(%Stage{type: type}), do: type

  # RE506 — decided on the PRE-move socket: after the move an empty auto-collapsed sub-lane is
  # no longer empty, and apply_move/3 replaces :stage_counts. `:stage` = the drop hit a stage
  # strip; `:lane` = a main-lane or sub-lane strip; nil = nothing to open. Callers only ask for
  # a drag — a drawer move (or a non-boolean flag) reveals nothing.
  defp drop_reveal(socket, %Stage{id: id} = stage) do
    %{stage_counts: counts, sublanes_by_parent: subs, force_open: open, force_closed: closed} = socket.assigns

    cond do
      is_nil(stage.parent_id) and stage_collapsed?(stage, counts, subs, open, socket.assigns.stage_force_closed) ->
        :stage

      lane_collapsed?(id, stage_lane(stage), counts, open, closed) ->
        :lane

      true ->
        nil
    end
  end

  # Applied AFTER apply_move/3, so the opened lanes restream the post-move order. A stage strip
  # also opens a main lane the user collapsed earlier — force_closed is lane-only, so otherwise
  # the newly opened stage would still show its In progress lane as a strip.
  defp reveal_drop_target(socket, _stage, nil), do: socket
  defp reveal_drop_target(socket, %Stage{id: id}, :lane), do: open_lane(socket, id)

  defp reveal_drop_target(socket, %Stage{id: id}, :stage) do
    socket = open_stage(socket, id)
    if MapSet.member?(socket.assigns.force_closed, id), do: open_lane(socket, id), else: socket
  end

  # RE377 — every lane (main + sub-lanes) of every stage that currently renders collapsed.
  defp collapsed_lane_ids(socket) do
    %{stage_counts: counts, sublanes_by_parent: subs, force_open: open, stage_force_closed: closed} =
      socket.assigns

    for stage <- flat_stages(socket.assigns.stage_groups),
        stage_collapsed?(stage, counts, subs, open, closed),
        id <- [stage.id | sublane_ids(socket, stage.id)],
        do: id
  end

  # RLY-4 — a card was archived (locally or via broadcast): drop it from its
  # column, recompute every stage count from the DB (list_cards now excludes
  # archived, so counts fall for free — idempotent on the acting session's own
  # echo), and refresh the archived-count badge.
  defp apply_archive(socket, %Card{} = card) do
    cards_by_stage = socket.assigns.board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)

    socket
    |> remove_archived_card(card, cards_by_stage)
    |> assign(:stage_counts, stage_counts(socket.assigns.board.stages, cards_by_stage))
    |> assign_archived_count()
  end

  # RE504 — archiving a Done card re-derives the terminal window (its week's marker count, or the
  # marker itself, changes); any other column drops the card by DOM id.
  defp remove_archived_card(socket, %Card{stage_id: stage_id} = card, cards_by_stage) do
    if stage_id == socket.assigns.terminal_stage_id do
      stream_stage(socket, stage_id, cards_by_stage, reset: true)
    else
      stream_delete(socket, stream_name(stage_id), card)
    end
  end

  # Close the drawer when the just-archived card is the one open here.
  defp close_drawer_if_selected(socket, %Card{id: id} = card) do
    case socket.assigns.selected_card do
      %Card{id: ^id} -> leave_card(socket, "#{Cards.ref(socket.assigns.board, card)} was archived")
      _other -> socket
    end
  end

  # RE498 — the open card is gone; leave it. Card mode (/cards/:ref) has no board behind the
  # drawer — the native shell owns dismissal (RLY-87) — so ask it to go back (the `.NativeBack`
  # hook's relayNavBack bridge), carrying the toast it shows where it lands. Once only: the
  # acting session's own {:card_archived, _} echo would otherwise pop the native stack twice.
  defp leave_card(%{assigns: %{live_action: :card, card_left?: true}} = socket, _message), do: socket

  defp leave_card(%{assigns: %{live_action: :card}} = socket, message) do
    socket |> push_event("native-back", %{message: message}) |> assign(:card_left?, true)
  end

  defp leave_card(socket, _message), do: push_patch(socket, to: board_path(socket.assigns))

  # Card mode has no flash group to show it — the native toast carries the message instead.
  defp flash_archived(%{assigns: %{live_action: :card}} = socket), do: socket
  defp flash_archived(socket), do: put_flash(socket, :info, "Card archived.")

  defp assign_archived_count(socket) do
    assign(socket, :archived_count, Cards.count_archived_cards(socket.assigns.board))
  end

  # MMF 11 / RLY-35 — soft enforcement, now sub-lane-aware. A move that lands
  # in a limited main stage OR any of its sub-lanes still succeeds; the acting
  # session gets a non-blocking flash when the governing main stage's total
  # (main + sub-lanes, from the freshly recomputed @stage_counts) is over
  # limit. A move whose source and target share the same governing main stage
  # (a reorder, or shuffling between a stage and its own sub-lanes) never
  # warns, and only this handler flashes — broadcast-applied moves stay silent.
  defp maybe_warn_over_wip(socket, %Stage{} = target, from_stage_id) do
    case governing_main_stage(socket, target) do
      %Stage{wip_limit: limit} = gate when is_integer(limit) ->
        used = wip_used(socket, gate)

        if governing_main_id(socket, from_stage_id) != gate.id and used > limit do
          put_flash(socket, :error, "#{gate.name} is over its WIP limit — #{used}/#{limit}")
        else
          socket
        end

      _ ->
        socket
    end
  end

  # The main-lane stage a WIP limit is charged against: the stage itself when
  # it's a main lane, else its parent. A move into any sub-lane counts here.
  defp governing_main_stage(_socket, %Stage{parent_id: nil} = stage), do: stage
  defp governing_main_stage(socket, %Stage{parent_id: parent_id}), do: find_stage_by_id(socket, parent_id)

  # The id of the governing main stage for an arbitrary stage id (source of a move).
  defp governing_main_id(socket, stage_id) do
    case find_stage_by_id(socket, stage_id) do
      %Stage{} = stage -> governing_main_stage(socket, stage).id
      _ -> nil
    end
  end

  # Effective WIP count for a main stage: its own cards plus every sub-lane's,
  # read from the freshly recomputed @stage_counts.
  defp wip_used(socket, %Stage{id: id}) do
    counts = socket.assigns.stage_counts

    socket.assigns.sublanes_by_parent
    |> Map.get(id, [])
    |> Enum.reduce(Map.fetch!(counts, id), fn sub, acc -> acc + Map.fetch!(counts, sub.id) end)
  end

  defp refresh_selected_after_move(socket, %Card{} = moved) do
    moved_id = moved.id

    case socket.assigns.selected_card do
      %Card{id: ^moved_id} ->
        socket
        |> assign(:selected_card, moved)
        |> assign(:body_loading?, false)
        |> assign(:selected_stage, find_stage_by_id(socket, moved.stage_id))
        |> assign_review(moved)
        |> stream_notes(Activity.list_conversation(moved))
        |> stream(:activity, Activity.list_activity(moved, limit: @activity_render_limit), reset: true)

      _ ->
        socket
    end
  end

  # A remotely upserted card that is open in this session's drawer: sync
  # the drawer assigns (selected card, status form, timeline) through the
  # same refresh_card/2 path local drawer actions use.
  defp maybe_refresh_drawer(socket, %Card{id: id} = card) do
    case socket.assigns.selected_card do
      %Card{id: ^id} -> refresh_card(socket, card)
      _other -> socket
    end
  end

  # `:card_upserted` (fired inside Cards.set_status/3, before Cards.request_input/3 logs the
  # question) can beat the `:needs_input` Activity entry to this session, so refresh_card/2's
  # question ends up blank until this later `:timeline_appended` for that entry lands — recompute
  # it here too rather than waiting on the next unrelated card_upserted to paper over it.
  # `entry` already carries the full `:needs_input` meta (question/questions) that
  # latest_question/2 and latest_questions/2 scan for, so it stands in for a freshly-fetched
  # activity list without the round trip.
  defp refresh_needs_input_question(socket, %Card{} = card, %Schemas.Activity{type: :needs_input} = entry) do
    assign_question(socket, card, [entry])
  end

  defp refresh_needs_input_question(socket, %Card{}, _entry), do: socket

  # Shared by refresh_card/2 and refresh_needs_input_question/3: recompute the
  # needs-input panel's current question/step options from a freshly-fetched
  # activity timeline.
  defp assign_question(socket, %Card{} = card, activity) do
    socket
    |> assign(:question, latest_question(card, activity))
    |> assign(:answer_questions, latest_questions(card, activity))
  end

  # stages_changed (or an event for a stage this socket doesn't know yet):
  # refetch the board and rebuild every stage-derived assign and stream,
  # exactly like mount does. Streams reset from the DB, so this is
  # idempotent and safe to run on the acting session's own echo too.
  # RE432 — the flows paused by a broken board shape (`Flows.paused?/1`), in board order, and
  # the stages they belong to. Derived from `@flows`, so call it wherever `@flows` is assigned.
  defp assign_paused_flows(%{assigns: %{flows: flows, board: board}} = socket) do
    position = Map.new(board.stages, &{&1.id, &1.position})
    paused = flows |> Enum.filter(&Flows.paused?/1) |> Enum.sort_by(&Map.get(position, &1.stage_id))

    socket
    |> assign(:paused_flows, paused)
    |> assign(:paused_stage_ids, MapSet.new(paused, & &1.stage_id))
  end

  # RE460 — the ONE writer of the read-only mode: an archived board, or one the owner's plan makes
  # read-only (`@plan_read_only?`: paused, or RE469 read-only on Free — `Hamaca.Billing.board_notice/1`,
  # always nil while billing is disabled). Every path that (re)loads the board calls this, so a
  # rename or archive in another tab can't un-pause it.
  defp assign_read_only(socket, board) do
    notice = Billing.board_notice(board)
    plan_read_only? = notice == :paused or match?({:free_read_only, _}, notice)

    socket
    |> assign(:billing_notice, notice)
    |> assign(:plan_read_only?, plan_read_only?)
    |> assign(:board_owner?, board.owner_id == socket.assigns.current_scope.user.id)
    |> assign(:read_only?, Board.archived?(board) or plan_read_only?)
  end

  defp read_only_flash(:paused), do: "This board's plan is paused (read-only)."
  defp read_only_flash({:free_read_only, _editable_name}), do: "This board is read-only on Free."
  defp read_only_flash(_notice), do: "This board is archived (read-only)."

  defp reload_board(socket) do
    board = Boards.get_board!(socket.assigns.current_scope.user, socket.assigns.board.slug)
    cards_by_stage = board |> Cards.list_cards() |> Enum.group_by(& &1.stage_id)

    socket =
      socket
      |> assign(:board, board)
      |> assign_read_only(board)
      |> assign(:blocked_poster_ids, Moderation.blocked_user_ids(board))
      |> assign(:stage_groups, group_stages(board.stages))
      |> assign(:stage_flows, Flows.stage_flows(board))
      # RE429 — pulls-from / lands-on are derived from board order at read time, so a reorder,
      # substage toggle or stage delete changes them (or drops a flow): re-read before the faces.
      |> assign(:flows, Flows.list_flows(board))
      |> assign_paused_flows()
      |> assign(:stage_counts, stage_counts(board.stages, cards_by_stage))
      |> assign(:sublanes_by_parent, sublanes_by_parent(board.stages))
      |> assign_board_derivations(board)
      |> assign_archived_count()
      |> assign(:blocked_by, Cards.unmet_dependencies(board, board.stages))
      |> refresh_face_runs(cards_by_stage)

    board.stages
    |> Enum.reduce(socket, fn stage, acc ->
      stream_stage(acc, stage.id, cards_by_stage, reset: true)
    end)
    |> refresh_selected_stage()
    |> refresh_story_map()
  end

  # RE264 — refetch-and-reassign, the same coarse contract PublicBoardLive uses: cards move
  # between cells and the tray live, and RE263's new activities appear without a reload. It
  # no-ops unless this socket is actually rendering the map.
  defp refresh_story_map(%{assigns: %{live_action: :story_map}} = socket) do
    board = socket.assigns.board

    socket
    |> assign(:story_activities, StoryMap.list_activities(board))
    |> assign(:story_steps, StoryMap.list_steps(board))
    |> assign(:releases, StoryMap.list_releases(board))
    |> assign(:story_map_cards, Cards.list_cards(board))
    |> prune_story_map_selection()
  end

  defp refresh_story_map(socket), do: socket

  # RE502 — the selection only ever holds VISIBLE, PLACED cards: a card that another actor
  # unmapped or archived, or that a filter now hides, drops out rather than being moved by a bulk
  # action the human can no longer see. Run on both refresh paths — the cards
  # (refresh_story_map/1) and the shared view (assign_story_map_view/2). Only the map has a
  # selection, so the board lens skips it.
  defp prune_story_map_selection(%{assigns: %{live_action: :story_map, story_map_selection: selection}} = socket) do
    if MapSet.size(selection) == 0 do
      socket
    else
      a = socket.assigns

      selectable =
        a.story_map_cards
        |> StoryMapSelection.visible_cards(
          a.board.stages,
          a.story_map_owner_filter,
          a.story_map_needs_filter,
          a.story_map_hide_complete
        )
        |> StoryMapSelection.selectable_ids()

      put_story_map_selection(socket, StoryMapSelection.prune(selection, selectable))
    end
  end

  defp prune_story_map_selection(socket), do: socket

  # The one writer of the selection: an emptied selection closes the bulk menu with it, so a menu
  # can never be open over nothing.
  defp put_story_map_selection(socket, selection) do
    socket
    |> assign(:story_map_selection, selection)
    |> then(&if(MapSet.size(selection) == 0, do: put_bulk_menu(&1, nil), else: &1))
  end

  # The one writer of the open bulk menu: opening, closing or switching it resets its filter.
  defp put_bulk_menu(socket, menu) do
    socket
    |> assign(:story_map_bulk_menu, menu)
    |> assign(:story_map_bulk_filter, "")
  end

  # RE502 — the selection's cards that are still on the map, in the order the map draws them.
  defp selected_map_cards(assigns) do
    assigns.story_map_cards
    |> Enum.filter(&MapSet.member?(assigns.story_map_selection, &1.id))
    |> StoryMapSelection.order_by_map_position(assigns.story_activities, assigns.story_steps, assigns.releases)
  end

  # Moves `cards` and flashes "Moved M · S skipped" only when something was skipped — S counts
  # the `unresolved` ids the caller could not find plus the cards the move refused. The menu
  # stays closed and the selection is kept, running cards left behind included.
  defp bulk_move_to_stage(socket, cards, %Stage{} = stage, unresolved, cancel_runs?) do
    %{moved: moved, skipped: skipped} =
      Runs.bulk_move_cards(cards, stage, current_actor(socket), cancel_runs: cancel_runs?)

    case unresolved + length(skipped) do
      0 -> socket
      skipped_count -> put_flash(socket, :info, "Moved #{length(moved)} · #{skipped_count} skipped")
    end
  end

  defp pending_bulk_move(socket, cards, %Stage{} = stage, stranded) do
    %{board: board} = socket.assigns

    %{
      target_stage_id: stage.id,
      target_stage_name: drawer_stage_name(stage, board.stages),
      card_ids: Enum.map(cards, & &1.id),
      stranded:
        for card <- cards, run = Map.get(stranded, card.id) do
          %{
            card_id: card.id,
            ref: Cards.ref(board, card),
            status: run.status,
            node: run.current_node,
            flow_key: run.flow_key
          }
        end
    }
  end

  defp resolve_bulk_release(releases, raw) do
    if raw == StagePickerComponents.no_release_id() do
      {:ok, nil}
    else
      release_id = parse_int(raw)
      if Enum.any?(releases, &(&1.id == release_id)), do: {:ok, release_id}, else: :error
    end
  end

  # A soft `_ =`: the ids were just checked against this map, so a failure is a race (the
  # release or step was deleted meanwhile) — the transaction rolls back and nothing moves.
  defp bulk_replace(socket, axis, value) do
    _ = StoryMap.replace_cards(selected_map_cards(socket.assigns), axis, value)
    put_bulk_menu(socket, nil)
  end

  # RE257 — one place that joins everything the map's realtime surfaces need: the roster, the
  # cursor stream and the shared view.
  defp join_story_map_presence(board, user) do
    Presence.track_viewer(self(), board.id, user)
    Presence.subscribe(board.id)
    StoryMap.subscribe_view(board.id)
    :ok
  end

  # RE526 — a presence leave key → `[user_id]` for a human tab, `[]` for anything else (an agent
  # face's `"ai:<api_key_id>"`), which has no cursor to clear.
  defp human_leave(key) do
    case Integer.parse(key) do
      {user_id, ""} -> [user_id]
      _not_a_user -> []
    end
  end

  defp open_story_map_draft(socket, draft) do
    socket
    |> assign(:story_map_draft, draft)
    |> assign(:story_map_draft_name, "")
    # RE261 — mutual exclusion with an open rename, the other direction of the same rule
    # open_story_map_edit/3 enforces.
    |> assign(:story_map_edit, nil)
    |> assign(:story_map_edit_name, "")
    |> show_steps_for_draft(draft)
  end

  # RE260 — a step draft is a NEW STEP COLUMN, and there is nowhere to render one while the
  # activity is merged. RE259 adds the other two ways it can be invisible: collapsed, or
  # focused away. The user asked to add a step, so showing that activity is the coherent
  # response (the artboard's `addTask`, line ~617) — otherwise `＋ Add step` opens an input
  # they cannot see. The other two draft shapes (activity, release) are unaffected.
  #
  # RE257 — through the shared view, NOT a local assign: these are shared board-wide now, and
  # an optimistic assign here would make this a SECOND writer of one piece of state. This
  # socket re-renders from the write's own broadcast like every other viewer. ONE
  # `merge_view/2` so the three keys land together.
  defp show_steps_for_draft(socket, {:step, activity_id}) do
    changes = %{
      "hide_steps" => false,
      "collapsed" => List.delete(socket.assigns.story_map_collapsed, activity_id),
      "focus" => focus_after_add_step(socket.assigns.story_map_focus, activity_id)
    }

    log_view_write(StoryMap.merge_view(socket.assigns.board, changes), "hide_steps")
    socket
  end

  defp show_steps_for_draft(socket, _draft), do: socket

  # Focusing THIS activity already shows it; focusing another one hides it, so the focus goes.
  defp focus_after_add_step(activity_id, activity_id), do: activity_id
  defp focus_after_add_step(_focus, _activity_id), do: nil

  # RE257 — the shared view, assigned in exactly one place so mount and the broadcast cannot
  # drift. `zoom` round-trips through jsonb as a string and comes back through `parse_zoom/1`,
  # never `String.to_atom/1`; a row holding an unparseable value falls back to the shared
  # default rather than crashing the viewer.
  defp assign_story_map_view(socket, view) do
    socket
    |> assign(:story_map_tray_open, view["tray_open"])
    |> assign(:story_map_zoom, zoom_from_view(view))
    |> assign(:story_map_hide_steps, view["hide_steps"] == true)
    |> assign(:story_map_owner_filter, List.wrap(view["owner_filter"]))
    |> assign(:story_map_needs_filter, view["needs_input_filter"] == true)
    |> assign(:story_map_collapsed, List.wrap(view["collapsed"]))
    # Raw here on purpose: resolving it needs the activity list, and story_map_viewport/1
    # already holds that. `List.wrap/1` and `== true` keep a hand-edited jsonb row from
    # crashing a viewer, the same way zoom_from_view/1 does.
    |> assign(:story_map_focus, view["focus"])
    |> assign(:story_map_hide_complete, view["hide_complete"] == true)
    # RE276 — derived HERE, the one place that already explodes the view map, so the `Clear`
    # link cannot fall out of step with the filters it clears. `story_map_viewport/1` takes it
    # as an attr rather than recomputing it.
    |> assign(:story_map_filter_active, StoryMap.filters_active?(view))
    |> prune_story_map_selection()
  end

  defp zoom_from_view(view) do
    case StoryMapComponents.parse_zoom(view["zoom"]) do
      {:ok, level} -> level
      :error -> default_zoom()
    end
  end

  defp default_zoom do
    {:ok, level} = StoryMapComponents.parse_zoom(StoryMap.view_defaults()["zoom"])
    level
  end

  # A view write that fails leaves state consistent (nothing was assigned optimistically), but a
  # click that vanishes with no trace is a black hole — say so in the log.
  defp log_view_write({:ok, _view}, _key), do: :ok

  defp log_view_write({:error, reason}, key) do
    Logger.warning("story-map view write failed for #{key}: #{inspect(reason)}")
  end

  defp close_story_map_draft(socket) do
    socket
    |> assign(:story_map_draft, nil)
    |> assign(:story_map_draft_name, "")
  end

  # RE263 — commit. Everything appends: `position` is StoryMap.next_position/1 over the lists
  # this socket has already loaded (for a step, that activity's steps only), so no call site
  # re-types `max + 1` and no extra query is issued. The create's own
  # `{:story_map_changed, board_id}` broadcast does the refetch through refresh_story_map/1 —
  # the creating tab included — so no clause here rebuilds the lists by hand.
  defp commit_story_map_draft(socket, nil, _name), do: socket
  defp commit_story_map_draft(socket, _draft, ""), do: socket

  defp commit_story_map_draft(socket, :activity, name) do
    position = StoryMap.next_position(socket.assigns.story_activities)

    after_story_map_create(
      socket,
      StoryMap.create_activity(socket.assigns.board, %{name: name, position: position})
    )
  end

  defp commit_story_map_draft(socket, :release, name) do
    position = StoryMap.next_position(socket.assigns.releases)

    after_story_map_create(
      socket,
      StoryMap.create_release(socket.assigns.board, %{name: name, position: position})
    )
  end

  defp commit_story_map_draft(socket, {:step, activity_id}, name) do
    case Enum.find(socket.assigns.story_activities, &(&1.id == activity_id)) do
      nil ->
        close_story_map_draft(socket)

      activity ->
        position =
          socket.assigns.story_steps
          |> Enum.filter(&(&1.story_activity_id == activity_id))
          |> StoryMap.next_position()

        after_story_map_create(socket, StoryMap.create_step(activity, %{name: name, position: position}))
    end
  end

  # The draft stays open either way. On success the input has to come back EMPTY and still
  # focused, and only the client can do that — LiveView never patches a focused input's value
  # (it would clobber active typing), so the InlineNameInput hook clears it on this event.
  # Pushing on success only is what leaves the text intact on the error path.
  defp after_story_map_create(socket, {:ok, _record}) do
    socket
    |> assign(:story_map_draft_name, "")
    |> push_event("story_map_draft_cleared", %{})
  end

  defp after_story_map_create(socket, {:error, changeset}) do
    put_flash(socket, :error, Enum.join(ChangesetErrors.messages(changeset), ", "))
  end

  # The activity is resolved from @story_activities — already board-scoped by mount_board/2,
  # which gates on Boards.get_board!/2 — never by id from the database. A forged activity-id
  # from another board finds nothing and every caller is a silent no-op.
  defp find_story_activity(socket, activity_id) do
    Enum.find(socket.assigns.story_activities, &(to_string(&1.id) == activity_id))
  end

  # RE261 — the three kinds, resolved from the assigns mount_board/2 already loaded
  # board-scoped (it gates on Boards.get_board!/2). `kind` is mapped through a total function
  # rather than String.to_atom/1, so a forged kind can never mint an atom.
  defp resolve_story_map_target(socket, kind, id) do
    with kind_atom when not is_nil(kind_atom) <- story_map_kind(kind),
         %{} = record <- Enum.find(story_map_list(socket, kind_atom), &(to_string(&1.id) == to_string(id))) do
      {kind_atom, record}
    else
      _other -> nil
    end
  end

  defp story_map_kind("activity"), do: :activity
  defp story_map_kind("step"), do: :step
  defp story_map_kind("release"), do: :release
  defp story_map_kind(_other), do: nil

  defp story_map_list(socket, :activity), do: socket.assigns.story_activities
  defp story_map_list(socket, :step), do: socket.assigns.story_steps
  defp story_map_list(socket, :release), do: socket.assigns.releases

  defp open_story_map_edit(socket, edit, name) do
    socket
    |> assign(:story_map_edit, edit)
    |> assign(:story_map_edit_name, name)
    # Mutual exclusion with the create draft. phx-click-away already handles the common case
    # (LiveView dispatches it before the clicked element's own phx-click), but clearing
    # explicitly makes it deterministic rather than ordering-dependent.
    |> assign(:story_map_draft, nil)
    |> assign(:story_map_draft_name, "")
  end

  defp close_story_map_edit(socket) do
    socket
    |> assign(:story_map_edit, nil)
    |> assign(:story_map_edit_name, "")
  end

  # The artboard's `commitEdit` (line ~590): a BLANK name cancels — the context is never
  # called. On success the rename closes; on an invalid name (over-long) it stays open with the
  # flash, exactly like the create draft, so the user can fix it rather than retype it.
  defp commit_story_map_rename(socket, nil, _name), do: socket
  defp commit_story_map_rename(socket, _edit, ""), do: close_story_map_edit(socket)

  defp commit_story_map_rename(socket, {kind, id}, name) do
    case Enum.find(story_map_list(socket, kind), &(&1.id == id)) do
      nil ->
        close_story_map_edit(socket)

      record ->
        case rename_structure(kind, record, name) do
          {:ok, _renamed} -> close_story_map_edit(socket)
          {:error, changeset} -> put_flash(socket, :error, Enum.join(ChangesetErrors.messages(changeset), ", "))
        end
    end
  end

  defp rename_structure(:activity, record, name), do: StoryMap.update_activity(record, %{name: name})
  defp rename_structure(:step, record, name), do: StoryMap.update_step(record, %{name: name})
  defp rename_structure(:release, record, name), do: StoryMap.update_release(record, %{name: name})

  defp delete_structure(:activity, record), do: StoryMap.delete_activity(record)
  defp delete_structure(:step, record), do: StoryMap.delete_step(record)
  defp delete_structure(:release, record), do: StoryMap.delete_release(record)

  # A stale :story_map_edit pointing at a just-deleted record simply matches nothing when the
  # grid re-renders, so success needs no cleanup — the same contract a stale draft has.
  defp apply_story_map_delete(socket, {:ok, _record}), do: socket
  defp apply_story_map_delete(socket, {:error, :not_empty}), do: put_flash(socket, :error, "Move its cards out first.")
  defp apply_story_map_delete(socket, {:error, _changeset}), do: socket

  # The artboard's onDropAct / onDropTask (Relay Story Map.dc.html, lines ~681-682) as one
  # total function, each pair landing on `side` (:before | :after, RE272) of its target. Every
  # pair the matrix does not name — a release onto the backbone, a backbone header onto a
  # release — falls through to the no-op clause.
  defp apply_story_map_reorder(socket, {:activity, dragged}, {:activity, target}, side) do
    reorder_story_activities(socket, dragged.id, target.id, side)
  end

  # Dropping an activity on a STEP header targets that step's activity.
  defp apply_story_map_reorder(socket, {:activity, dragged}, {:step, target}, side) do
    reorder_story_activities(socket, dragged.id, target.story_activity_id, side)
  end

  # A step dropped on itself is a no-op on either side, like an activity on itself (RE272
  # removed RE261's "push it to the end of its own activity" quirk). It must stay its own clause
  # ABOVE the general case below: that clause appends `dragged.id` to build a list for
  # insert_at/4 to dedupe, but insert_at/4 short-circuits to a verbatim return when
  # `id == target_id`, so the append would survive as a genuine duplicate id.
  defp apply_story_map_reorder(socket, {:step, %{id: id}}, {:step, %{id: id}}, _side), do: socket

  defp apply_story_map_reorder(socket, {:step, dragged}, {:step, target}, side) do
    # The target activity's step ids WITH the dragged one appended, so insert_at/4's own
    # "remove every copy of `id` first" makes "already in this activity" and "arriving from
    # another" the same list. `dragged.id != target.id` here — the self-drop clause above
    # handles that case, where this append would instead create a genuine duplicate.
    ids =
      StoryMap.insert_at(
        story_map_step_ids(socket, target.story_activity_id) ++ [dragged.id],
        dragged.id,
        target.id,
        side
      )

    _ = StoryMap.move_step(dragged, target.story_activity_id, ids)
    socket
  end

  # Dropped on an activity header, the step goes FIRST (:before) or LAST (:after) in that
  # activity — the artboard's `moveTask(s, task, targetAct, null)` is the :after case. Works for
  # an activity with no steps yet.
  defp apply_story_map_reorder(socket, {:step, dragged}, {:activity, target}, side) do
    others = Enum.reject(story_map_step_ids(socket, target.id), &(&1 == dragged.id))

    ids =
      case side do
        :before -> [dragged.id | others]
        :after -> others ++ [dragged.id]
      end

    _ = StoryMap.move_step(dragged, target.id, ids)
    socket
  end

  defp apply_story_map_reorder(socket, {:release, dragged}, {:release, target}, side) do
    ids = StoryMap.insert_at(Enum.map(socket.assigns.releases, & &1.id), dragged.id, target.id, side)

    _ = StoryMap.reorder_releases(socket.assigns.board, ids)
    socket
  end

  defp apply_story_map_reorder(socket, _dragged, _target, _side), do: socket

  defp reorder_story_activities(socket, dragged_id, target_activity_id, side) do
    ids =
      StoryMap.insert_at(
        Enum.map(socket.assigns.story_activities, & &1.id),
        dragged_id,
        target_activity_id,
        side
      )

    _ = StoryMap.reorder_activities(socket.assigns.board, ids)
    socket
  end

  # `@story_steps` is already ordered by (activity, position), so this is that activity's step
  # order as the user sees it.
  defp story_map_step_ids(socket, activity_id) do
    socket.assigns.story_steps
    |> Enum.filter(&(&1.story_activity_id == activity_id))
    |> Enum.map(& &1.id)
  end

  # After a stage reload, re-derive the open drawer's stage from the new
  # board (disable_lane refuses to remove a non-empty lane, so the
  # selected card's stage always still exists).
  defp refresh_selected_stage(socket) do
    case socket.assigns.selected_card do
      %Card{} = card ->
        socket
        |> assign(:selected_stage, find_stage_by_id(socket, card.stage_id))
        |> assign(:body_loading?, false)

      _other ->
        socket
    end
  end

  # RE268 — entering Talk subscribes to the card's transcript topic and (re)loads the
  # session/active turn, so a stale seed or a stale Stop affordance can never survive a tab
  # switch; leaving it unsubscribes — a card can accrue a long session over its life and there
  # is no reason to stream every line to a socket sitting on Detail.
  defp select_drawer_tab(%{assigns: %{drawer_tab: :talk, selected_card: %Card{} = card}} = socket, tab)
       when tab != :talk do
    Talk.unsubscribe(card.id)
    assign(socket, :drawer_tab, tab)
  end

  # An archived board is read-only, and `Talk.session_for_card/1` WRITES (it inserts the session
  # and rewrites the seed on every call). So the read-only path looks the transcript up instead —
  # `Talk.get_session/1`, which may legitimately return nil for a card nobody ever talked to, a
  # case the pane already renders (RE268).
  defp select_drawer_tab(%{assigns: %{selected_card: %Card{} = card}} = socket, :talk) do
    if socket.assigns.drawer_tab != :talk, do: Talk.subscribe(card.id)
    session = if socket.assigns.read_only?, do: Talk.get_session(card), else: Talk.session_for_card(card)

    socket
    |> assign(:drawer_tab, :talk)
    |> assign(:talk_session, session)
    |> assign(:talk_active_turn, session && Talk.active_turn(session))
    |> stream(:talk_events, (session && Talk.events(session)) || [], reset: true)
  end

  defp select_drawer_tab(socket, tab), do: assign(socket, :drawer_tab, tab)

  # RE335 — whether the open card holds an active run, for the Archive confirm copy. Reads the
  # drawer's already-loaded runs through Schemas.Run.active?/1 — no query from the component.
  defp drawer_active_run?(runs), do: Enum.any?(runs, &Run.active?(&1.status))

  # RE325 — the tab a card opens on, chosen once when its body loads (never re-chosen while the
  # drawer is open, so a tab the human picked is kept). A card awaiting an answer opens on Detail,
  # where its needs_input_panel lives — `Card.awaiting_answer?` is the same predicate that renders
  # that panel, so the two cannot disagree. Otherwise an active run opens on Run; otherwise Detail.
  defp default_drawer_tab(%Card{} = card, latest_run) do
    cond do
      Card.awaiting_answer?(card) -> :detail
      latest_run && latest_run.status in Run.active_statuses() -> :run
      true -> :detail
    end
  end

  # RE306 round 2 — the drawer's text-entry surfaces, named once, because `TypingKeyGuard` cannot
  # see them. The hook only answers "is focus in a text field at this instant", and there are two
  # reproduced windows where the user is typing but focus is not (yet) in the field:
  #
  #   * a click-to-edit field — the click pushes `edit_*` and the <textarea> only exists after
  #     the round trip, so the first keystrokes land on the display <div>. `t` opened Talk and
  #     tore the half-open editor down mid-word; the slower the link, the more characters fall in
  #     the hole, which is why this survived a fix that only case-folded the key match.
  #   * the Move-to menu — it opens with focus still on the chip <button>, so every key aimed at
  #     "Filter stages…" reaches the guard as a keystroke on a button and `t` switched tabs.
  #
  # The server has no such blind spot: LiveView delivers one client's pushes in order, so the
  # `toggle_stage_menu` / `edit_*` click is always handled BEFORE the keydown racing it, and by
  # then these assigns already say a text surface is open. One list, one predicate — a new drawer
  # editor is added here and nowhere else.
  @drawer_text_entry_assigns [
    :stage_menu_open,
    :reject_open,
    :editing_title,
    :editing_tag,
    :editing_description,
    :editing_public_desc,
    :editing_acceptance_criteria,
    :editing_spec,
    :editing_plan,
    :editing_task_id,
    :adding_task?
  ]

  # RE362 — a drafted markdown editor is open, so the drawer's scrim must not close the drawer.
  defp markdown_editor_open?(assigns) do
    Enum.any?(@draftable_fields, fn {_field, {editing, _form}} -> Map.get(assigns, editing, false) end)
  end

  defp drawer_text_entry_open?(%{assigns: assigns}) do
    Enum.any?(@drawer_text_entry_assigns, &Map.get(assigns, &1, false))
  end

  # RE362 — open a drafted field's editor. A kept draft that differs from the saved text wins
  # and is flagged restored; otherwise (none, or identical) the editor seeds from the saved text.
  defp open_field_editor(socket, %Card{} = card, field) do
    {editing, form} = Map.fetch!(@draftable_fields, field)
    saved = saved_field_value(card, field)

    case Map.fetch(socket.assigns.field_drafts, {card.id, field}) do
      {:ok, draft} when draft != saved ->
        socket
        |> assign(editing, true)
        |> assign(form, field_form(field, draft))
        |> update(:restored_drafts, &MapSet.put(&1, field))

      _none_or_unchanged ->
        socket
        |> drop_field_draft(field)
        |> assign(editing, true)
        |> assign(form, field_form(field, saved))
    end
  end

  # Save / Cancel / Esc: close the editor and forget its draft.
  defp close_field_editor(socket, field) do
    {editing, form} = Map.fetch!(@draftable_fields, field)

    socket
    |> assign(editing, false)
    |> assign(form, nil)
    |> drop_field_draft(field)
  end

  defp drop_field_draft(%{assigns: %{selected_card: %Card{id: card_id}}} = socket, field) do
    socket
    |> update(:field_drafts, &Map.delete(&1, {card_id, field}))
    |> update(:restored_drafts, &MapSet.delete(&1, field))
  end

  defp drop_field_draft(socket, _field), do: socket

  # Called by assign_selected_card/2 AFTER it has reset every editor: reopen one per draft this
  # card has. The light card's heavy text is nil, so "is it unchanged?" waits for the body load
  # (drop_unchanged_drafts/2).
  defp restore_field_drafts(socket, %Card{id: card_id}) do
    Enum.reduce(socket.assigns.field_drafts, assign(socket, :restored_drafts, MapSet.new()), fn
      {{^card_id, field}, draft}, acc ->
        {editing, form} = Map.fetch!(@draftable_fields, field)

        acc
        |> assign(editing, true)
        |> assign(form, field_form(field, draft))
        |> update(:restored_drafts, &MapSet.put(&1, field))

      _other_card, acc ->
        acc
    end)
  end

  # Once the full card is loaded: a restored draft identical to the saved text is not a draft —
  # drop it and close its editor, so no "restored" note appears.
  defp drop_unchanged_drafts(socket, %Card{id: card_id} = card) do
    Enum.reduce(socket.assigns.restored_drafts, socket, fn field, acc ->
      if Map.get(acc.assigns.field_drafts, {card_id, field}) == saved_field_value(card, field),
        do: close_field_editor(acc, field),
        else: acc
    end)
  end

  # boxed_field editors post `card[<field>]`; the public description's hand-rolled form posts a
  # bare `public_description`. Returns {field, text} for the first drafted field present.
  defp draft_param(params) do
    source =
      case params do
        %{"card" => %{} = card_params} -> card_params
        other -> other
      end

    Enum.find_value(@draftable_fields, fn {field, _assigns} ->
      case Map.fetch(source, Atom.to_string(field)) do
        {:ok, text} when is_binary(text) -> {field, text}
        _missing -> nil
      end
    end)
  end

  # A client-sent field name → its atom, only if it is drafted (never String.to_atom on input).
  defp draftable_field(name) do
    @draftable_fields |> Map.keys() |> Enum.find(&(Atom.to_string(&1) == name))
  end

  defp field_form(:public_description, text), do: to_form(%{"public_description" => text})
  defp field_form(field, text), do: to_form(%{Atom.to_string(field) => text}, as: :card)

  defp saved_field_value(%Card{} = card, field), do: Map.get(card, field) || ""

  defp submit_talk(socket, raw_text) do
    text = String.trim(raw_text || "")

    if text == HamacaWeb.TalkComponents.slash_clear() do
      clear_talk(socket)
    else
      do_submit_talk(socket, text)
    end
  end

  defp do_submit_talk(%{assigns: %{selected_card: %Card{} = card}} = socket, text) do
    case Talk.post_message(card, socket.assigns.current_scope.user, text) do
      {:ok, turn} ->
        session = Talk.session_for_card(card)
        # RE268 quality review — insert just the one new line instead of re-streaming the whole
        # transcript (`Talk.events/2` defaults to a 500-event fetch): `post_message/3` just
        # appended exactly one `client_seq: 0` user event, so it is the newest (highest-`seq`)
        # row, which `limit: 1` returns.
        [event] = Talk.events(session, limit: 1)

        socket
        |> assign(:talk_session, session)
        |> assign(:talk_active_turn, turn)
        |> stream_insert(:talk_events, event)

      # A blank draft and "one turn in flight at a time" are both silent no-ops: the composer
      # already prevents the empty case, and while a turn is live the composer is REMOVED (Stop
      # renders in its place) and the prompt chips are hidden, so nothing a person can click
      # reaches here. What remains is a race against the runner's own claim.
      {:error, _reason} ->
        socket
    end
  end

  defp clear_talk(%{assigns: %{talk_session: %TalkSession{} = session}} = socket) do
    {:ok, cleared} = Talk.clear(session)
    socket |> assign(:talk_session, cleared) |> stream(:talk_events, [], reset: true)
  end

  defp clear_talk(socket), do: socket

  defp maybe_unsubscribe_talk(socket) do
    case {Map.get(socket.assigns, :drawer_tab), Map.get(socket.assigns, :selected_card)} do
      {:talk, %Card{} = card} -> Talk.unsubscribe(card.id)
      _other -> :ok
    end

    socket
  end

  # The drawer is URL-driven: ?card=<ref> selects a card; no param — or a
  # ref that doesn't resolve on this user's board (unknown, malformed, or
  # another board's card) — means no drawer. Authorization is the board
  # scoping inside Cards.get_card_light_by_ref/2.
  #
  # RLY-68 optimistic open: paint from the light card immediately, then
  # (when connected) fetch the heavy body/timeline/conversation async.
  # RE514 — the one place `:card_runs` is assigned, so the drawer's card cost (`Runs.card_cost/1`,
  # one query) is recomputed on every refresh — open, `:run_changed` flush, retry, advance, close —
  # and never in the render path. `[]` gives `card_cost: nil` without a query.
  defp assign_card_runs(socket, runs) do
    socket
    |> assign(:card_runs, runs)
    |> assign(:card_cost, Runs.card_cost(runs))
  end

  defp assign_selected_card(socket, ref) do
    # RE268 — a card switch (or a close, which routes here with ref: nil) always leaves
    # Talk's subscription behind if the drawer was open on it; the branches below reset the
    # Talk assigns for the new selection regardless.
    socket = maybe_unsubscribe_talk(socket)
    card = if ref, do: Cards.get_card_light_by_ref(socket.assigns.board, ref)

    case card do
      %Card{} = card ->
        socket =
          socket
          |> assign(:selected_card, card)
          # RE390 — synchronously with the light card, not in the async body load: the light
          # card already carries `mockups`, and a cold `?mockup=` open renders before the body.
          |> assign(:attachment_types, Attachments.content_types(card))
          |> assign(:selected_stage, find_stage_by_id(socket, card.stage_id))
          |> assign_stage_neighbors(card)
          |> assign(:title_form, to_form(%{"title" => card.title}, as: :card))
          |> assign(:editing_title, false)
          |> assign(:editing_tag, false)
          |> assign(:tag_form, nil)
          |> assign(:tag_suggestions, [])
          |> assign(:editing_description, false)
          |> assign(:description_form, nil)
          # RE306 — this editor's own Save/Cancel were the only things that ever cleared it, so
          # leaving the card with it open left the assign true for the life of the LiveView, and
          # `drawer_text_entry_open?/1` then reported a text surface open on every later card.
          |> assign(:editing_public_desc, false)
          |> assign(:public_desc_form, nil)
          # RE282 — the unused-fields group is per-card: a switch always lands collapsed.
          |> assign(:unused_fields_open, false)
          |> assign(:editing_acceptance_criteria, false)
          |> assign(:expanded_acceptance_criteria?, false)
          |> assign(:acceptance_criteria_form, nil)
          |> assign(:editing_spec, false)
          |> assign(:editing_plan, false)
          |> assign(:expanded_spec?, false)
          |> assign(:expanded_plan?, false)
          |> reset_task_edit()
          |> assign_in_flight_task(card, :open)
          |> assign(:expanded_ai_result?, false)
          |> assign(:spec_form, nil)
          |> assign(:plan_form, nil)
          |> assign(:comment_form, empty_comment_form())
          |> reset_images(:note_images)
          |> assign(:answer_form, empty_answer_form())
          |> assign(:body_loading?, true)
          |> assign(:question, nil)
          |> assign(:answer_questions, nil)
          |> assign(:answer_step, 0)
          |> assign(:answer_values, %{})
          |> reset_images(:answer_images)
          |> assign(:review_gate, nil)
          |> assign(:reject_open, false)
          |> assign(:reject_form, empty_reject_form())
          |> assign(:reject_error, nil)
          |> reset_images(:reject_images)
          |> close_header_popovers()
          |> assign_card_runs([])
          |> assign(:drawer_tab, :detail)
          |> reset_talk()
          |> reset_steer()
          |> stream_notes([])
          |> stream(:activity, [], reset: true)
          # RE362 — field_drafts is deliberately NOT reset: coming back to a card reopens its
          # drafted editors, after the resets above.
          |> restore_field_drafts(card)

        maybe_start_body_load(socket, card, ref, connected?(socket))

      nil ->
        socket
        |> assign(
          selected_card: nil,
          viewer: nil,
          attachment_types: %{},
          selected_stage: nil,
          prev_ref: nil,
          next_ref: nil,
          title_form: nil,
          editing_title: false,
          editing_tag: false,
          tag_form: nil,
          tag_suggestions: [],
          editing_description: false,
          description_form: nil,
          editing_public_desc: false,
          public_desc_form: nil,
          restored_drafts: MapSet.new(),
          unused_fields_open: false,
          editing_acceptance_criteria: false,
          expanded_acceptance_criteria?: false,
          acceptance_criteria_form: nil,
          editing_spec: false,
          editing_plan: false,
          expanded_spec?: false,
          expanded_plan?: false,
          open_task_id: nil,
          task_full?: false,
          in_flight_task_id: nil,
          tasks_locked?: false,
          editing_task_id: nil,
          task_form: nil,
          task_menu_id: nil,
          confirm_delete_task_id: nil,
          adding_task?: false,
          add_task_form: nil,
          expanded_ai_result?: false,
          spec_form: nil,
          plan_form: nil,
          comment_form: nil,
          question: nil,
          answer_questions: nil,
          answer_step: 0,
          answer_values: %{},
          answer_form: nil,
          review_gate: nil,
          reject_open: false,
          reject_form: nil,
          reject_error: nil,
          body_loading?: false
        )
        |> reset_talk()
        |> reset_steer()
        |> reset_images(:note_images)
        |> reset_images(:reject_images)
        |> reset_images(:answer_images)
        |> stream_notes([])
        |> stream(:activity, [], reset: true)
    end
  end

  # RE268 — the four Talk assigns that describe "no Talk state is loaded for this card"; used at
  # mount and both branches of assign_selected_card/2 so a fourth Talk assign can never be added
  # to two of those sites and missed on the third.
  defp reset_talk(socket) do
    socket
    |> assign(:talk_session, nil)
    |> assign(:talk_active_turn, nil)
    |> assign(:talk_seed_open?, false)
    |> stream(:talk_events, [], reset: true)
  end

  # RE358 — the Steer now assigns with nothing loaded: Note mode, nothing to steer, no receipts.
  defp reset_steer(socket) do
    assign(socket, note_mode: :note, steer_state: nil, steer_receipts: %{})
  end

  # RE358 — reread what the drawer's Steer now control needs. Nothing left to steer drops the
  # composer back to Note. Call it BEFORE (re)streaming the card's notes: a steer note renders its
  # "sending…" marker or its receipt from @steer_receipts at insert time.
  defp assign_steer(socket, %Card{} = card) do
    steer_state = Runs.steer_state(card)

    socket
    |> assign(:steer_state, steer_state)
    |> assign(:steer_receipts, Runs.steer_receipts(card))
    |> then(&if(steer_state, do: &1, else: assign(&1, :note_mode, :note)))
  end

  # RE358 — a run flush for the open card: refresh the steer assigns, then re-insert every steer
  # note whose receipt changed (a stream item only re-renders when it is re-inserted).
  defp refresh_steer(socket, %Card{} = card) do
    before = socket.assigns.steer_receipts
    socket = assign_steer(socket, card)
    receipts = socket.assigns.steer_receipts

    changed =
      before
      |> Map.keys()
      |> Enum.concat(Map.keys(receipts))
      |> Enum.filter(&(Map.get(before, &1) != Map.get(receipts, &1)))
      |> MapSet.new()

    if MapSet.size(changed) == 0 do
      socket
    else
      card
      |> Activity.list_conversation()
      |> Enum.filter(&MapSet.member?(changed, &1.id))
      |> Enum.reduce(socket, &insert_note(&2, &1))
    end
  end

  # RE358 — Steer mode is only ever entered while there is an agent node to steer.
  defp set_note_mode(socket, :steer) do
    if socket.assigns.steer_state, do: assign(socket, :note_mode, :steer), else: socket
  end

  defp set_note_mode(socket, :note), do: assign(socket, :note_mode, :note)

  # RLY-227 — the refs the drawer's prev/next chevrons + swipe navigate to, from
  # the card's own stage column (server is the single source of order and of the
  # stop-at-ends rule). Requires board.stages, which @board always carries.
  defp assign_stage_neighbors(socket, %Card{} = card) do
    %{prev: prev, next: next} = Cards.stage_neighbors(socket.assigns.board, card)
    assign(socket, prev_ref: prev, next_ref: next)
  end

  defp viewer_neighbor(%{viewer: %{section: section, key: key}, selected_card: %Card{}} = assigns, step) do
    keys = assigns |> viewer_items(section) |> Enum.map(& &1.key)

    case Enum.find_index(keys, &(&1 == key)) do
      nil -> nil
      index when index + step < 0 -> nil
      index -> Enum.at(keys, index + step)
    end
  end

  defp viewer_neighbor(_assigns, _step), do: nil

  defp navigate_viewer(socket, nil), do: socket

  defp navigate_viewer(socket, key) do
    %{board: board, selected_card: card, viewer: %{section: section}} = socket.assigns
    push_patch(socket, to: viewer_path(socket.assigns, Cards.ref(board, card), section, key), replace: true)
  end

  defp navigate_neighbor(socket, nil), do: socket

  # card_path/2, not a hardcoded kanban URL: patching a :story_map socket onto the nil-action
  # route does not remount, so it would stay tracked in Hamaca.Presence as a ghost avatar.
  defp navigate_neighbor(socket, ref) do
    push_patch(socket, to: card_path(socket.assigns, ref))
  end

  # Kick off the async heavy-body fetch when the socket is connected. On a
  # dead render (cold deep-link / refresh) there is no async — the skeleton
  # renders and the reconnect's handle_params performs the fill. The result
  # carries card_id so handle_async can drop a stale fill.
  defp maybe_start_body_load(socket, _card, _ref, false), do: socket

  defp maybe_start_body_load(socket, %Card{id: card_id}, ref, true) do
    board = socket.assigns.board

    start_async(socket, :load_card_body, fn ->
      full = Cards.get_card_by_ref(board, ref)

      %{
        card_id: card_id,
        card: full,
        activity: Activity.list_activity(full, limit: @activity_render_limit),
        conversation: Activity.list_conversation(full)
      }
    end)
  end

  # Streams are keyed per stage so each column gets its own
  # phx-update="stream" container. Stage ids come from this user's board
  # rows (a small, trusted set), not from user input, so building one atom
  # per stage is safe.
  # sobelow_skip ["DOS.BinToAtom"]
  defp stream_name(stage_id), do: :"stage_cards_#{stage_id}"

  # Phoenix's default stream DOM id for a card in a stage stream (no stream_configure
  # is set for stage streams) — derived from stream_name/1 so the two never drift.
  defp card_dom_id(stage_id, %Card{id: id}), do: "#{stream_name(stage_id)}-#{id}"

  # RE264 — the board URL this socket belongs to. On the story map, closing the drawer (or an
  # archive/review/answer that dismisses it) must land back on the map, not bounce the user to
  # the kanban board. Both take the **assigns map**, not the socket, so `render/1` can call
  # them for the drawer's close_patch with the `assigns` it already has.
  defp board_path(%{live_action: :story_map, board: board}), do: ~p"/board/#{board.slug}/story-map"
  defp board_path(%{board: board}), do: ~p"/board/#{board.slug}"

  defp card_path(%{live_action: :story_map, board: board}, ref), do: ~p"/board/#{board.slug}/story-map?card=#{ref}"

  defp card_path(%{board: board}, ref), do: ~p"/board/#{board.slug}?card=#{ref}"

  # RE380 / RE390 — the same-tab viewer is the card's own drawer URL plus `mockup=<attachment id>`
  # or `screenshot=<n>` (1-based among the openable screenshots), on whichever host this socket is
  # (board, story map, or the native `/cards/:ref` page). A tile patches here; a patch to another
  # LiveView's route would not be a same-view patch.
  defp viewer_path(%{live_action: :story_map, board: board}, ref, section, key),
    do: ~p"/board/#{board.slug}/story-map?#{[{:card, ref}, viewer_param(section, key)]}"

  defp viewer_path(%{live_action: :card, board: board} = assigns, ref, section, key),
    do: ~p"/cards/#{ref}?#{[{:board, board.slug}, viewer_param(section, key) | card_mode_params(assigns)]}"

  defp viewer_path(%{board: board}, ref, section, key),
    do: ~p"/board/#{board.slug}?#{[{:card, ref}, viewer_param(section, key)]}"

  defp viewer_param(:mockups, id), do: {:mockup, id}
  defp viewer_param(:screenshots, n), do: {:screenshot, n}
  defp viewer_param(:images, id), do: {:image, id}

  # RE380 — in viewer mode the top bar's trail is `Boards / <board> / <card>`, whose card crumb
  # patches back to the drawer. Otherwise the board bar (RE497) carries no crumbs.
  defp top_bar_crumbs(%{board: board} = assigns) do
    if viewer_open?(assigns) do
      card = assigns.selected_card
      BoardCrumbs.card_mockups(board, card, viewer_back_path(assigns, Cards.ref(board, card)))
    else
      []
    end
  end

  # RE497 — the board bar's current view (the title's view switch and ⋯'s View section).
  defp active_view(:story_map), do: :story_map
  defp active_view(_board_or_card), do: :board

  # RE380 / RE390 — the caption the sheet's "+ Quote" offers: the item on screen, else its noun.
  defp viewer_caption(%{viewer: %{section: section}} = assigns) do
    case viewer_item(assigns) do
      %{caption: caption} when is_binary(caption) -> caption
      _uncaptioned -> viewer_noun(section)
    end
  end

  # RE380 — where the viewer's Back / Esc / card crumb lands: the card's drawer on this host. In
  # card mode that is `/cards/:ref` with `board=` kept, since mount/3 resolves the ref with it.
  defp viewer_back_path(%{live_action: :card, board: board} = assigns, ref),
    do: ~p"/cards/#{ref}?#{[{:board, board.slug} | card_mode_params(assigns)]}"

  defp viewer_back_path(assigns, ref), do: card_path(assigns, ref)

  # RE393 / RE400 — card mode carries the native back label and the native neighbors (`nav`)
  # through its own patches, only when the URL had them (never a synthesised `back=Back`).
  defp card_mode_params(assigns), do: card_back_param(assigns) ++ NativeCardNav.to_param(assigns.native_nav)

  defp card_back_param(%{nav_back_label: label}) when is_binary(label), do: [back: label]
  defp card_back_param(_assigns), do: []

  # The header search's assigns, always set as a pair so query and rows can never disagree.
  # Archived cards are deliberately OUT of the UI search: they have their own dedicated
  # browser (the "Archived cards" menu item), and `--archived` stays a CLI affordance —
  # keeping the header box to live cards is the less surprising default.
  defp assign_search(socket, query) do
    results =
      case String.trim(query) do
        "" ->
          []

        _matchable ->
          socket.assigns.board
          |> Cards.search(query, limit: socket.assigns.search_result_limit)
          |> Enum.map(&search_row(socket.assigns, &1))
      end

    socket
    |> maybe_push_search_cleared(query)
    |> assign(:search_query, query)
    |> assign(:search_results, results)
  end

  # The box emptying is the one thing the server cannot do alone: LiveView never patches a
  # FOCUSED input's value (dom.js `mergeFocusedInput`), and Escape leaves the cursor in the box,
  # so the popover would close with the typed text still on screen. Push only on the
  # something -> nothing transition, so an ordinary keystroke never clears what is being typed;
  # the BoardSearchInput hook does the rest. Same split as InlineNameInput (RE263).
  defp maybe_push_search_cleared(socket, query) do
    if String.trim(query) == "" and String.trim(socket.assigns[:search_query] || "") != "" do
      push_event(socket, "board_search_cleared", %{})
    else
      socket
    end
  end

  # One rendered row, resolved here so card_search/1 stays a pure presentation function.
  # `card_path/2` already branches on the story map, so a result opens the drawer from either
  # view; `drawer_stage_name/2` is reused so a sub-lane never leaks its composite internal
  # name ("Code:Review") into the popover.
  defp search_row(assigns, %Card{} = card) do
    ref = Cards.ref(assigns.board, card)

    %{
      ref: ref,
      title: card.title,
      stage: search_stage_name(assigns.board, card.stage_id),
      archived: not is_nil(card.archived_at),
      path: card_path(assigns, ref)
    }
  end

  defp search_stage_name(board, stage_id) do
    case Enum.find(board.stages, &(&1.id == stage_id)) do
      %Stage{} = stage -> drawer_stage_name(stage, board.stages)
      nil -> ""
    end
  end

  defp empty_compose_form, do: to_form(%{"title" => ""}, as: :card)

  defp empty_comment_form, do: to_form(%{"body" => ""}, as: :comment)

  # RE427 / RE428 — images upload the moment they land (auto_upload), each into an unlinked
  # attachment on the open card. One helper set serves every image upload — `:note_images` (the
  # Notes composer; Add note links them), `:reject_images` (Request changes; Reject posts them
  # as a FROM REJECTION note) and `:answer_images` (answering, per question; Send posts a
  # FROM ANSWER · Q<n> note per question) — with one set of limits. LiveView's max_entries only counts entries
  # still in flight, so check_new_images/2 enforces the per-note cap against the pending ones.
  # A *linked* upload (link_box/1 names its image_attach_box) also has the box's `.ImagePaste`
  # hook keep a `![name](url)` line per image in the textarea, driven by `image_link_*` pushes.
  defp allow_image_upload(socket, name) do
    socket
    |> allow_upload(name,
      accept: Attachment.image_types(),
      max_entries: Comment.max_images(),
      max_file_size: Attachment.max_bytes(),
      auto_upload: true,
      progress: &handle_image_progress/3
    )
    |> assign(pending_assign(name), no_pending(name))
    |> assign(errors_assign(name), [])
    |> assign_new(:announced_image_refs, fn -> MapSet.new() end)
  end

  defp pending_assign(:note_images), do: :note_images_pending
  defp pending_assign(:reject_images), do: :reject_images_pending
  defp pending_assign(:answer_images), do: :answer_images_pending

  defp errors_assign(:note_images), do: :note_image_errors
  defp errors_assign(:reject_images), do: :reject_image_errors
  defp errors_assign(:answer_images), do: :answer_image_errors

  # The empty pending value: one list per box, except answers — one list per question (the
  # stepper's 0-based step; the single answer box is step 0).
  defp no_pending(:answer_images), do: %{}
  defp no_pending(_name), do: []

  # The image_attach_box whose textarea carries the upload's links; nil = no links.
  defp link_box(:note_images), do: nil
  defp link_box(:reject_images), do: "review-reject-images"
  defp link_box(:answer_images), do: "needs-input-images"

  # For answers, the images of the question on screen.
  defp pending_images(socket, :answer_images),
    do: Map.get(socket.assigns.answer_images_pending, socket.assigns.answer_step, [])

  defp pending_images(socket, name), do: Map.fetch!(socket.assigns, pending_assign(name))

  defp put_pending_image(socket, :answer_images, image), do: update_answer_images(socket, &(&1 ++ [image]))

  defp put_pending_image(socket, name, image), do: update(socket, pending_assign(name), &(&1 ++ [image]))

  defp remove_pending_image(socket, :answer_images, id),
    do: update_answer_images(socket, &Enum.reject(&1, fn image -> image.id == id end))

  defp remove_pending_image(socket, name, id),
    do: update(socket, pending_assign(name), &Enum.reject(&1, fn image -> image.id == id end))

  defp update_answer_images(%{assigns: %{answer_step: step}} = socket, fun),
    do: update(socket, :answer_images_pending, &Map.put(&1, step, fun.(Map.get(&1, step, []))))

  defp put_image_errors(socket, name, errors), do: assign(socket, errors_assign(name), errors)

  defp add_image_error(socket, name, error),
    do: put_image_errors(socket, name, Map.fetch!(socket.assigns, errors_assign(name)) ++ [error])

  # A card switch, a close and a successful post all start the box over. An entry still in
  # flight belongs to the card being left, so it is cancelled rather than landing on the next one.
  defp reset_images(socket, name) do
    socket.assigns.uploads
    |> Map.fetch!(name)
    |> Map.fetch!(:entries)
    |> Enum.reduce(socket, &cancel_upload(&2, name, &1.ref))
    |> assign(pending_assign(name), no_pending(name))
    |> put_image_errors(name, [])
  end

  defp handle_image_progress(name, entry, %{assigns: %{selected_card: %Card{} = card}} = socket) do
    if entry.done? do
      {:noreply, store_image(socket, name, card, entry)}
    else
      {:noreply, socket}
    end
  end

  defp handle_image_progress(name, entry, socket), do: {:noreply, cancel_upload(socket, name, entry.ref)}

  defp store_image(socket, name, card, entry) do
    bytes = consume_uploaded_entry(socket, entry, &read_upload/1)
    attrs = %{filename: entry.client_name, content_type: entry.client_type, bytes: bytes}
    socket = forget_announced(socket, entry.ref)

    case Attachments.create_attachment(card, attrs) do
      {:ok, attachment} ->
        image = %{id: attachment.id, filename: attachment.filename, src: Attachment.path(attachment.id)}

        socket
        |> put_pending_image(name, image)
        |> push_link(name, "image_link_done", %{placeholder: image_placeholder(entry), markdown: image_link(image)})

      {:error, _changeset} ->
        socket
        |> add_image_error(name, "#{entry.client_name} couldn’t be attached.")
        |> push_link(name, "image_link_failed", %{placeholder: image_placeholder(entry)})
    end
  end

  # The ✕ on a thumbnail still uploading: the entry is dropped, and so is its placeholder line.
  defp cancel_image(socket, name, ref) do
    placeholders = for entry <- socket.assigns.uploads[name].entries, entry.ref == ref, do: image_placeholder(entry)

    placeholders
    |> Enum.reduce(socket, &push_link(&2, name, "image_link_failed", %{placeholder: &1}))
    |> cancel_upload(name, ref)
    |> forget_announced(ref)
  end

  # The ✕ on an uploaded thumbnail: it leaves the box (the attachment stays, unlinked), and its
  # link leaves the text.
  defp remove_image(socket, name, id) do
    removed = Enum.filter(pending_images(socket, name), &(&1.id == id))

    removed
    |> Enum.reduce(socket, &push_link(&2, name, "image_link_remove", %{markdown: image_link(&1)}))
    |> remove_pending_image(name, id)
  end

  defp image_placeholder(entry), do: HamacaWeb.image_markdown("Uploading #{entry.client_name}…", "")

  defp image_link(image), do: HamacaWeb.image_markdown(image.filename, HamacaWeb.attachment_url(image.id))

  defp push_link(socket, name, event, payload) do
    case link_box(name) do
      nil -> socket
      box -> push_event(socket, event, Map.put(payload, :box, box))
    end
  end

  defp forget_announced(socket, ref), do: update(socket, :announced_image_refs, &MapSet.delete(&1, ref))

  # The temp file LiveView wrote the chunks to; it is deleted once the consume callback returns.
  # sobelow_skip ["Traversal.FileModule"]
  defp read_upload(%{path: path}), do: {:ok, File.read!(path)}

  # Runs on the phx-change that announces newly chosen/dropped/pasted files (they are not yet
  # preflighted): refuses each bad file by name and anything past the note's room, cancelling them
  # so the rest of the batch still uploads. The typed text is untouched (it is the same change).
  # For a linked upload each accepted new file gets its placeholder line — once: a further change
  # before its preflight (the hook's own `input`, a keystroke) must not announce it again.
  defp check_new_images(socket, name) do
    conf = socket.assigns.uploads[name]

    if Enum.all?(conf.entries, & &1.preflighted?) do
      socket
    else
      {bad, good} = Enum.split_with(conf.entries, &(upload_errors(conf, &1) != []))
      room = max(Comment.max_images() - length(pending_images(socket, name)), 0)
      {accepted, over} = Enum.split(good, room)

      errors =
        Enum.map(bad, &image_error(&1, upload_errors(conf, &1))) ++
          if(over == [], do: [], else: [over_cap_error()])

      (bad ++ over)
      |> Enum.reduce(socket, &cancel_upload(&2, name, &1.ref))
      |> put_image_errors(name, errors)
      |> announce_images(name, Enum.reject(accepted, & &1.preflighted?))
    end
  end

  defp announce_images(socket, name, entries) do
    Enum.reduce(entries, socket, fn entry, socket ->
      if MapSet.member?(socket.assigns.announced_image_refs, entry.ref) or link_box(name) == nil do
        socket
      else
        socket
        |> update(:announced_image_refs, &MapSet.put(&1, entry.ref))
        |> push_link(name, "image_link_placeholder", %{placeholder: image_placeholder(entry)})
      end
    end)
  end

  @mb 1_048_576

  defp image_error(entry, [:too_large | _]) do
    size = :erlang.float_to_binary(entry.client_size / @mb, decimals: 1)
    "#{entry.client_name} is #{size} MB — the limit is #{div(Attachment.max_bytes(), @mb)} MB."
  end

  defp image_error(entry, _not_accepted) do
    {last, rest} = List.pop_at(Attachment.image_type_names(), -1)
    "#{entry.client_name} isn’t an image (#{Enum.join(rest, ", ")} or #{last})."
  end

  defp over_cap_error,
    do: "That’s #{Comment.max_images()} — the most one note can carry. Post this one and start another."

  defp empty_answer_form, do: to_form(%{"body" => ""}, as: :answer)

  # The panel shows the newest :needs_input question. A human-blocked card
  # (status control — no question recorded) yields nil, and the panel
  # renders with just the composer (spec edge case).
  defp latest_question(%Card{status: :needs_input}, activity) do
    Enum.find_value(activity, fn
      %Schemas.Activity{type: :needs_input, meta: meta} -> meta["question"]
      _entry -> nil
    end)
  end

  defp latest_question(_card, _activity), do: nil

  # RLY-71 — the structured payload behind the newest :needs_input block, or nil when that block
  # carries only a plain string (the drawer then renders the single-textarea fallback). Mirrors
  # latest_question/2: it looks at the newest :needs_input activity only.
  defp latest_questions(%Card{status: :needs_input}, activity) do
    case Enum.find(activity, &match?(%Schemas.Activity{type: :needs_input}, &1)) do
      %Schemas.Activity{meta: %{"questions" => questions}}
      when is_list(questions) and questions != [] ->
        questions

      _entry ->
        nil
    end
  end

  defp latest_questions(_card, _activity), do: nil

  defp conversation_dom_id(%Comment{id: id}), do: "timeline-comment-#{id}"
  defp activity_dom_id(%Schemas.Activity{id: id}), do: "timeline-activity-#{id}"

  # RE277 — the Notes header shows a count, and LiveView streams cannot be counted.
  # These two helpers are the ONLY places :conversation is streamed, so the count
  # cannot drift from the list the drawer renders. @note_ids holds the note ids
  # rather than a running total so that, like the stream itself, both helpers are
  # idempotent per note id: re-applying an event (a duplicate broadcast, or a
  # drawer refresh that already recounted the note the following
  # :timeline_appended carries) can never inflate the header past the list.
  #
  # RE427 — @note_image_comments (the notes carrying images, oldest first) feeds the images
  # viewer, and is kept here for the same reason: it can never drift from the Notes list.
  defp stream_notes(socket, comments) do
    socket
    |> stream(:conversation, comments, reset: true)
    |> assign(:note_ids, MapSet.new(comments, & &1.id))
    |> assign(:note_image_comments, Enum.filter(comments, &note_images?/1))
  end

  defp open_comment_report(socket, id) do
    case reportable_comment(socket, id) do
      %Comment{} = comment ->
        ReportFlow.open(socket, %{kind: :comment, id: comment.id, quote: Moderation.excerpt(comment.body)})

      nil ->
        socket
    end
  end

  # RE523 — the owner reports the open card's idea, posted by someone else; a blockable poster
  # carries `block_name`, which offers "Also block" on the sent step.
  defp open_card_report(socket, id) do
    with %Card{posted_by_user_id: poster_id} = card when not is_nil(poster_id) <-
           owner_selected_card(socket, %{"id" => id}),
         true <- poster_id != socket.assigns.current_scope.user.id do
      target = %{kind: :card, id: card.id, quote: card.title}

      target =
        case {poster_blockable?(socket.assigns), card_requester(card)} do
          {true, %{} = poster} -> Map.put(target, :block_name, BlockFlow.poster_name(poster))
          _ -> target
        end

      ReportFlow.open(socket, target)
    else
      _ -> socket
    end
  end

  # RE523 — `@selected_card` when the viewer owns the board and `params`' `"id"` (if any) names it,
  # else nil. Authorization for the drawer's owner events; `Hamaca.Moderation` re-checks.
  defp owner_selected_card(%{assigns: %{board_owner?: true, selected_card: %Card{} = card}}, params) do
    case Map.fetch(params, "id") do
      :error -> card
      {:ok, id} -> if to_string(id) == to_string(card.id), do: card
    end
  end

  defp owner_selected_card(_socket, _params), do: nil

  # RE523 — the ONE blockability check for the drawer: the owner, a blockable poster
  # (`Moderation.blockable_poster?/3` against the board's members) not already blocked.
  defp poster_blockable?(%{board_owner?: true, selected_card: %Card{} = card} = assigns) do
    member_ids = MapSet.new(assigns.members, & &1.user_id)

    Moderation.blockable_poster?(assigns.board, card, member_ids) and
      not MapSet.member?(assigns.blocked_poster_ids, card.posted_by_user_id)
  end

  defp poster_blockable?(_assigns), do: false

  # RE523 — after Hide / Show the drawer card carries its new hidden state, so the ⋯ flips.
  defp assign_public_visibility(%{assigns: %{selected_card: %Card{} = card}} = socket, %Card{} = updated) do
    assign(socket, :selected_card, %{card | hidden_at: updated.hidden_at, hidden_reason: updated.hidden_reason})
  end

  # RE523 — blocks the open card's poster (`params` as `owner_selected_card/2`), then re-reads the
  # blocked set and re-inserts every board card they posted: board cards are streams, which never
  # re-render on an assign change.
  defp block_selected_poster(socket, params) do
    %{board: board, current_scope: %{user: owner}} = socket.assigns

    with %Card{} = card <- owner_selected_card(socket, params),
         true <- poster_blockable?(socket.assigns),
         {:ok, _block} <- Moderation.block(board, owner, card) do
      socket
      |> assign(:blocked_poster_ids, Moderation.blocked_user_ids(board))
      |> restream_poster_cards(card.posted_by_user_id)
    else
      _ -> socket
    end
  end

  defp restream_poster_cards(socket, poster_id) do
    cards = Cards.list_cards(socket.assigns.board)
    cards_by_stage = Enum.group_by(cards, & &1.stage_id)

    cards
    |> Enum.filter(&(&1.posted_by_user_id == poster_id))
    |> Enum.reduce(socket, &upsert_card_stream(&2, &1, cards_by_stage))
  end

  # RE510 — the open card's comment `id` when the viewer may report it, else nil.
  defp reportable_comment(%{assigns: %{selected_card: %Card{} = card}} = socket, id) do
    with {comment_id, ""} <- Integer.parse(to_string(id)),
         %Comment{} = comment <- Activity.get_conversation_comment(card, comment_id),
         true <- ReportFlow.reportable_comment?(comment, socket.assigns.current_scope.user.id) do
      comment
    else
      _ -> nil
    end
  end

  defp reportable_comment(_socket, _id), do: nil

  # RE510 — re-renders one note after its reported / shown state changed.
  defp restream_comment(%{assigns: %{selected_card: %Card{} = card}} = socket, id) do
    case Activity.get_conversation_comment(card, id) do
      %Comment{} = comment -> insert_note(socket, comment)
      nil -> socket
    end
  end

  defp restream_comment(socket, _id), do: socket

  defp insert_note(socket, comment) do
    socket
    |> stream_insert(:conversation, comment)
    |> update(:note_ids, &MapSet.put(&1, comment.id))
    |> update(:note_image_comments, &put_note_image_comment(&1, comment))
  end

  defp note_images?(%Comment{images: [_ | _]}), do: true
  defp note_images?(_comment), do: false

  # Replace in place when the note is already listed (a duplicate broadcast), append otherwise.
  defp put_note_image_comment(comments, comment) do
    case Enum.find_index(comments, &(&1.id == comment.id)) do
      nil -> if note_images?(comment), do: comments ++ [comment], else: comments
      index when is_integer(index) -> replace_or_drop(comments, index, comment)
    end
  end

  defp replace_or_drop(comments, index, comment) do
    if note_images?(comment), do: List.replace_at(comments, index, comment), else: List.delete_at(comments, index)
  end

  defp category_label(:unstarted), do: "Unstarted"
  defp category_label(:planning), do: "Planning"
  defp category_label(:in_progress), do: "In progress"
  defp category_label(:complete), do: "Complete"

  # The category band's total: every card in the category's main stages plus
  # their Review/Done sub-lanes.
  defp category_card_count(_category, stages, stage_counts, sublanes_by_parent) do
    Enum.reduce(stages, 0, fn stage, acc ->
      sub_total =
        sublanes_by_parent
        |> Map.get(stage.id, [])
        |> Enum.reduce(0, fn sub, sub_acc -> sub_acc + Map.fetch!(stage_counts, sub.id) end)

      acc + Map.fetch!(stage_counts, stage.id) + sub_total
    end)
  end

  defp agent_log_class(:error), do: "text-error"
  defp agent_log_class(:lifecycle), do: "text-base-content/65"
  defp agent_log_class(_), do: "text-base-content"
end
