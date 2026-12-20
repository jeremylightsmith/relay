defmodule HamacaWeb.Router do
  use HamacaWeb, :router

  import HamacaWeb.Auth
  import PhoenixStorybook.Router

  alias HamacaWeb.ContentSecurityPolicy
  alias HamacaWeb.Plugs.ApiLogger
  alias HamacaWeb.Plugs.CanonicalHost
  alias HamacaWeb.Plugs.Embed
  alias HamacaWeb.Plugs.UsageTrack

  pipeline :browser do
    # RE480: first, so a redirect off an extra host never sets a cookie there.
    plug CanonicalHost
    plug :accepts, ["html"]
    plug :fetch_session
    plug Embed
    plug :fetch_live_flash
    plug :put_root_layout, html: {HamacaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => ContentSecurityPolicy.header()}
    plug :fetch_current_scope
    plug UsageTrack
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug ApiLogger
  end

  # RE460: Stripe's webhook — JSON, no session, no CSRF; the Stripe-Signature is the auth.
  pipeline :webhook do
    plug :accepts, ["json"]
  end

  pipeline :api_auth do
    plug HamacaWeb.ApiAuth
    # RE460: after ApiAuth — it reads :current_board, and a bad key must still be 401.
    plug HamacaWeb.Plugs.RequireActivePlan
  end

  pipeline :api_user_auth do
    plug HamacaWeb.ApiUserAuth
  end

  pipeline :native_auth do
    plug :accepts, ["json"]
    plug :fetch_session
    plug ApiLogger
  end

  # The native shell's device-registration API (RLY-81). Authenticated by the
  # session cookie F2's native sign-in issued, NOT F4 (RLY-80)'s `relayu_…`
  # bearer token below — the Flutter shell has no bearer token to send yet
  # (native sign-in mints only a session cookie). This is a deliberate, known
  # second credential on the `/api/all` prefix pending consolidation onto F4's
  # bearer scope (see plan.md's Deviation 1 / Deferred).
  pipeline :native_user_auth do
    plug :accepts, ["json"]
    plug :fetch_session
    plug ApiLogger
    plug :fetch_current_scope
    plug HamacaWeb.Plugs.RequireApiUser
  end

  # RE519: the MCP endpoint (ADR 0015). No `:accepts` (clients send `application/json,
  # text/event-stream`) and no ApiLogger (tool arguments would be recorded).
  pipeline :mcp do
    plug HamacaWeb.McpAuth
  end

  pipeline :require_authenticated_user do
    plug :require_authenticated
  end

  pipeline :require_superadmin_user do
    plug :require_superadmin
  end

  scope "/", HamacaWeb do
    pipe_through :browser

    get "/", PageController, :home
    get "/privacy", PageController, :privacy
    get "/terms", PageController, :terms
    get "/support", PageController, :support
    get "/docs", DocsController, :index
    get "/docs/:page", DocsController, :show
    delete "/logout", AuthController, :delete

    # RE519 — the OAuth consent screen. In :browser for the session and CSRF; signed-out
    # visitors are sent to sign in and come back here (see OAuthController).
    get "/oauth/authorize", OAuthController, :authorize
    post "/oauth/authorize", OAuthController, :decide

    # In test, HamacaWeb.LiveAcceptance must run first so the auth hook's DB query
    # runs inside the browser test's shared sandbox transaction.
    live_session :require_authenticated,
      on_mount:
        if(Application.compile_env(:hamaca, :sql_sandbox),
          do: [HamacaWeb.LiveAcceptance],
          else: []
        ) ++
          [
            {HamacaWeb.Auth, :require_authenticated},
            HamacaWeb.UsageTrack,
            {HamacaWeb.Auth, :mount_embed},
            HamacaWeb.BrowserNotify
          ] do
      live "/boards", BoardsLive
      # RE460 — the board owner's plan: Free board count, card, payments, cancel/resume. 404 while billing
      # is disabled (a self-hosted install).
      live "/account/billing", BillingLive
      # RE521 — the user's Claude connections: the MCP URL, setup steps, what Claude can do, and
      # the connected clients. Not gated by billing.
      live "/account/connections", ConnectionsLive
      live "/board/:slug", BoardLive
      # RE264 — the story map is a second lens on the SAME board, and clicking a card must open
      # the full card drawer in place. The drawer's ~50 assigns and ~40 events live in
      # BoardLive, so this is a live_action on it, not a separate LiveView. If a third view ever
      # needs the drawer, extract it then — that is the trigger, not this route.
      live "/board/:slug/story-map", BoardLive, :story_map
      live "/board/:slug/value-stream", ValueStreamLive
      live "/board/:slug/value-stream/:flow_key", ValueStreamFlowLive
      live "/board/:slug/settings", BoardSettingsLive
      live "/board/:slug/runners", BoardRunnersLive
      live "/board/:slug/flows/:key", FlowEditorLive
      live "/board/:slug/flows/:key/metrics", FlowMetricsLive

      # RLY-87 — the native app's card host: BoardLive rendering the drawer alone.
      # Chromeless by construction (the :card mount forces embed: true), so it can
      # never render half-native-half-web. This is a **native-host surface, not a
      # browser destination** — the web opens a card at /board/:slug?card=:ref.
      live "/cards/:ref", BoardLive, :card
    end

    # RLY-69 — the public, read-only roadmap. Deliberately its own `live_session`
    # (not `:require_authenticated`): it must render for signed-out visitors, and
    # `mount_current_scope` (not `require_authenticated`) assigns `current_scope`
    # (nil when signed out) instead of redirecting.
    live_session :public,
      on_mount:
        if(Application.compile_env(:hamaca, :sql_sandbox),
          do: [HamacaWeb.LiveAcceptance],
          else: []
        ) ++ [{HamacaWeb.Auth, :mount_current_scope}, {HamacaWeb.Auth, :mount_embed}] do
      live "/board/:slug/public", PublicBoardLive

      # RE444 — a template's seeded example board, read-only for anyone (signed in or out).
      live "/examples/:template", ExampleBoardLive
    end
  end

  scope "/", HamacaWeb do
    pipe_through [:browser, :require_authenticated_user]

    get "/board", BoardRedirectController, :index
    get "/attachments/:id", AttachmentController, :show
  end

  scope "/admin", HamacaWeb.Admin do
    pipe_through [:browser, :require_superadmin_user]

    live_session :admin,
      on_mount:
        if(Application.compile_env(:hamaca, :sql_sandbox),
          do: [HamacaWeb.LiveAcceptance],
          else: []
        ) ++ [{HamacaWeb.Auth, :require_superadmin}, HamacaWeb.UsageTrack, HamacaWeb.BrowserNotify] do
      live "/", IndexLive
      live "/boards", BoardsLive
      live "/onboarding", OnboardingLive
      live "/users", UsersLive
      live "/users/usage", UsageLive
      live "/users/promo-codes", PromoCodesLive
      live "/users/renewals", RenewalsLive
      live "/api", ApiLive
      live "/reports", ReportsLive
    end
  end

  scope "/auth", HamacaWeb do
    pipe_through :browser

    get "/:provider", AuthController, :request
    get "/:provider/callback", AuthController, :callback
  end

  scope "/api/auth/native", HamacaWeb do
    pipe_through :native_auth

    post "/google", NativeAuthController, :google
    post "/apple", NativeAuthController, :apple
    post "/demo", NativeAuthController, :demo
    get "/me", NativeAuthController, :me
  end

  # RLY-81 device registration. Shares the `/api/all` prefix with the bearer-token scope below
  # but is authenticated separately (session cookie, not `relayu_…` bearer) — see the
  # `:native_user_auth` pipeline doc above for why, and plan.md's Deviation 1 for the tracked
  # follow-up to consolidate onto one credential.
  scope "/api/all", HamacaWeb.Api do
    pipe_through :native_user_auth

    post "/devices", DeviceController, :create
    delete "/devices/:token", DeviceController, :delete
  end

  # RLY-80 — the native app's human-authed decision surface. Deliberately separate from the
  # agent-only board-key /api scope below: different credential, different actor, and it must
  # not collide with the board API's payloads (RLY-67). RLY-126 extends this same scoped
  # exception (ADR 0005's native API) with the native New-card sheet's create path, RE376
  # with the board switcher's list (GET /boards), RE396 with the switcher's star
  # (POST /boards/:slug/star), RE406 with the switcher's mute (POST /boards/:slug/mute), and
  # RE509 with account deletion (GET /account/deletion, DELETE /account).
  scope "/api/all", HamacaWeb.Api do
    pipe_through [:api, :api_user_auth]

    post "/cards", AllController, :create
    get "/feed", AllController, :feed
    get "/boards", AllController, :boards
    post "/boards/:slug/star", AllController, :star
    post "/boards/:slug/mute", AllController, :mute
    get "/cards/:ref", AllController, :show
    post "/cards/:ref/approve", AllController, :approve
    post "/cards/:ref/reject", AllController, :reject
    post "/cards/:ref/answer", AllController, :answer
    get "/account/deletion", AccountController, :deletion
    delete "/account", AccountController, :delete
  end

  # Unauthenticated on purpose (RLY-177): the deployed SHA leaks nothing a deploy does not,
  # and "which release is live?" must be answerable before you have a board key in hand.
  # RE304 puts the scaffold here for the same reason: the board's install script downloads
  # `./hamaca` before anything has authenticated. The exact route precedes the glob so `/api/scaffold`
  # is the manifest, not a zero-segment file lookup.
  # RE443: the board's install script, piped into `sh`. Public and pipeline-free on purpose —
  # it carries no secret, curl sends no `Accept: json`, and it answers plain text.
  scope "/", HamacaWeb do
    get "/b/:slug/install", InstallController, :show
  end

  # RE519: OAuth 2.1 discovery, dynamic registration and the token endpoint for Claude clients
  # (ADR 0015). Pipeline-free on purpose: no `:accepts` (clients send `*/*`, a form type or
  # nothing) and no ApiLogger (token params carry codes and refresh tokens). They answer in
  # place on every host — no CanonicalHost redirect.
  scope "/", HamacaWeb do
    get "/.well-known/oauth-protected-resource", WellKnownController, :protected_resource
    get "/.well-known/oauth-protected-resource/mcp", WellKnownController, :protected_resource
    get "/.well-known/oauth-authorization-server", WellKnownController, :authorization_server
    post "/oauth/register", OAuthController, :register
    post "/oauth/token", OAuthController, :token
  end

  # RE519: Claude clients' MCP endpoint, as the signed-in user (bearer relaym_…). Like the OAuth
  # routes above it answers in place on every host — no CanonicalHost redirect.
  scope "/", HamacaWeb do
    pipe_through :mcp

    post "/mcp", McpController, :handle
    get "/mcp", McpController, :method_not_allowed
    # `match :delete` is exactly `delete`. It is spelled out because Sobelow's Config.CSRFRoute
    # flags a GET and a DELETE sharing an action, and its line-keyed skips file can't hold a
    # router finding stably. Here the shared action only answers 405 `allow: POST`: it changes
    # nothing, and the pipeline is bearer-only with no cookie, so nothing can be reused cross-site.
    match :delete, "/mcp", McpController, :method_not_allowed
  end

  scope "/webhooks", HamacaWeb do
    pipe_through :webhook

    post "/stripe", StripeWebhookController, :create
  end

  scope "/api", HamacaWeb.Api do
    pipe_through :api

    get "/version", VersionController, :show
    get "/scaffold", ScaffoldController, :manifest
    get "/scaffold/*path", ScaffoldController, :show
  end

  scope "/api", HamacaWeb.Api do
    pipe_through [:api, :api_auth]

    get "/board", BoardController, :show
    get "/board/version", BoardController, :version
    post "/board/logs", BoardController, :logs
    post "/board/heartbeat", BoardController, :heartbeat
    post "/board/restart-stalled", RunController, :restart_stalled
    get "/cards", CardController, :index
    post "/cards", CardController, :create
    get "/cards/:ref", CardController, :show
    get "/cards/:ref/diagnosis", DiagnosisController, :show
    get "/cards/:ref/runs", RunController, :index
    get "/runners", RunnerController, :index
    get "/harnesses", HarnessController, :index
    get "/flows", FlowController, :index
    get "/flows/:key", FlowController, :show
    get "/flows/:key/metrics", FlowMetricsController, :metrics
    get "/flows/:key/audit", AuditController, :audit
    put "/flows/:key", FlowController, :update
    patch "/cards/:ref", CardController, :update
    patch "/cards/:ref/sub-tasks/:id", CardController, :toggle_sub_task
    get "/cards/:ref/tasks", TaskController, :index
    get "/cards/:ref/tasks/:id", TaskController, :show
    post "/cards/:ref/tasks", TaskController, :create
    patch "/cards/:ref/tasks/:id", TaskController, :update
    delete "/cards/:ref/tasks/:id", TaskController, :delete
    post "/cards/:ref/mockups", CardController, :append_mockups
    delete "/cards/:ref/mockups/:attachment_id", CardController, :remove_mockup
    get "/stages", StageController, :index
    post "/stages", StageController, :create
    patch "/stages/:id", StageController, :update
    delete "/stages/:id", StageController, :delete
    post "/stages/:id/place", StageController, :place
    put "/stages/:id/substages/:lane", StageController, :enable_lane
    delete "/stages/:id/substages/:lane", StageController, :disable_lane
    post "/cards/:ref/move", CardController, :move
    get "/story-map", StoryMapController, :show
    post "/story-map/activities", StoryMapController, :create_activity
    patch "/story-map/activities/:id", StoryMapController, :update_activity
    delete "/story-map/activities/:id", StoryMapController, :delete_activity
    post "/story-map/steps", StoryMapController, :create_step
    patch "/story-map/steps/:id", StoryMapController, :update_step
    delete "/story-map/steps/:id", StoryMapController, :delete_step
    post "/story-map/releases", StoryMapController, :create_release
    patch "/story-map/releases/:id", StoryMapController, :update_release
    delete "/story-map/releases/:id", StoryMapController, :delete_release
    post "/story-map/cards", StoryMapController, :create_card
    put "/cards/:ref/story-map", StoryMapController, :place_card
    delete "/cards/:ref/story-map", StoryMapController, :unplace_card
    post "/cards/:ref/archive", CardController, :archive
    post "/cards/:ref/unarchive", CardController, :unarchive
    post "/cards/:ref/comments", CardController, :comments
    post "/cards/:ref/attachments", CardController, :attachments
    get "/attachments/:id", AttachmentController, :show
    post "/cards/:ref/needs-input", CardController, :needs_input
    post "/cards/:ref/approve", CardController, :approve
    post "/cards/:ref/reject", CardController, :reject
    post "/cards/:ref/retry", RunController, :retry_card
    post "/runs/:id/retry", RunController, :retry
    post "/cards/:ref/cancel", RunController, :cancel_card
    post "/runs/:id/cancel", RunController, :cancel
    post "/cards/:ref/advance", RunController, :advance_card
    post "/runs/:id/advance", RunController, :advance
    post "/node-jobs/claim", NodeJobController, :claim
    post "/node-jobs/heartbeat", NodeJobController, :heartbeat
    post "/node-jobs/:id/outcome", NodeJobController, :outcome
    post "/talk/turns/:id/events", TalkController, :events
    post "/talk/turns/:id/outcome", TalkController, :outcome
    post "/setup/preflight", SetupController, :preflight
    post "/setup/installed", SetupController, :installed
    get "/setup", SetupController, :status
    post "/setup/steps/:step", SetupController, :report
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:hamaca, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: HamacaWeb.Telemetry
      # Billing emails delivered to Swoosh's Local adapter (RE464).
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end

    scope "/" do
      storybook_assets()
    end

    scope "/", HamacaWeb do
      pipe_through :browser
      live_storybook "/storybook", backend_module: HamacaWeb.Storybook
    end

    # Dev/test-only login bypass — the acceptance smoke and local
    # development sign in here instead of real Google.
    scope "/dev", HamacaWeb do
      pipe_through :browser

      get "/login", DevLoginController, :create
      # RE460: Local payments' stand-in for Stripe Checkout.
      get "/billing-checkout", DevBillingCheckoutController, :show
    end
  end
end
