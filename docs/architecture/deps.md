# Dependencies

## Module boundaries

Enforced at compile time by [`boundary`](https://hexdocs.pm/boundary) — a violation fails
the build. The macro view (each context is additionally its own sub-boundary inside
`Hamaca`; see [domain.md](domain.md) for the list):

```mermaid
flowchart LR
    App["Hamaca.Application"] --> Web["HamacaWeb"]
    App --> Domain["Hamaca"]
    Web --> Domain
    Web --> Schemas
    Web --> Dagre["dagre_ex (vendored OTP app)"]
    Domain --> Schemas["Schemas (peer)"]
    Storybook["Storybook"] --> Web
```

Inside `Hamaca`, cross-context deps are declared per sub-boundary (e.g. `Events` depends on
`BoardWatch`; contexts that notify depend on `Events`). When adding a context: `use
Boundary`, add it to `Hamaca`'s `exports`, and update [domain.md](domain.md).

The graph below is generated from the `boundary` compiler by `mix hamaca.deps_graph` —
don't hand-edit between the markers; regenerate instead (`mix hamaca.deps_graph --check`
verifies it's current).

<!-- BEGIN generated: boundary-graph -->
```mermaid
flowchart LR
    Markdown
    Accounts --> ApiKeys
    Accounts --> Billing
    Accounts --> Config
    Accounts --> Events
    Accounts --> Repo
    Activity --> Events
    Activity --> Repo
    AgentLog --> Activity
    Agents --> Repo
    ApiKeys --> Repo
    Attachments --> Boards
    Attachments --> Repo
    Billing --> Brand
    Billing --> Config
    Billing --> Mail
    Billing --> Repo
    Boards --> Activity
    Boards --> Agents
    Boards --> Events
    Boards --> Flows
    Boards --> Moderation
    Boards --> Repo
    Boards --> Setup
    Cards --> Activity
    Cards --> Boards
    Cards --> Brand
    Cards --> Events
    Cards --> Flows
    Cards --> Members
    Cards --> Moderation
    Cards --> Push
    Cards --> Repo
    Cards --> Setup
    Cards --> Votes
    Connections --> Accounts
    Connections --> Repo
    DemoAccount --> Accounts
    DemoAccount --> Examples
    Events --> BoardWatch
    Events --> Repo
    Examples --> Boards
    Examples --> Cards
    Examples --> Repo
    Flows --> Agents
    Flows --> Repo
    Flows --> Setup
    IdeaSummaries --> Brand
    IdeaSummaries --> Config
    IdeaSummaries --> Mail
    IdeaSummaries --> Moderation
    IdeaSummaries --> Repo
    IdeaSummaries --> Votes
    Mail --> Config
    Mail --> Mailer
    Members --> Events
    Members --> Repo
    Moderation --> Brand
    Moderation --> Config
    Moderation --> Mailer
    Moderation --> Repo
    Presence --> Repo
    Push --> Members
    Push --> Repo
    Runs --> Activity
    Runs --> Agents
    Runs --> Billing
    Runs --> Boards
    Runs --> Brand
    Runs --> Cards
    Runs --> Config
    Runs --> Events
    Runs --> Flows
    Runs --> Repo
    Runs --> Scaffold
    Runs --> Setup
    Setup --> Agents
    Setup --> ApiKeys
    Setup --> Events
    Setup --> Repo
    Setup --> Scaffold
    StoryMap --> Boards
    StoryMap --> Cards
    StoryMap --> Events
    StoryMap --> Repo
    Talk --> Cards
    Talk --> Repo
    Talk --> Runs
    Usage --> Boards
    Usage --> Config
    Usage --> Repo
    ValueStream --> Boards
    ValueStream --> Cards
    ValueStream --> Flows
    ValueStream --> Repo
    ValueStream --> Runs
    Votes --> Events
    Votes --> Moderation
    Votes --> Repo
```
<!-- END generated: boundary-graph -->

## Load-bearing hex deps

| Dep | Why we have it |
| --- | --- |
| `phoenix`, `phoenix_live_view` | the app; LiveView is the primary UI (ADR 0001/0005) |
| `ecto_sql` + `postgrex` | persistence |
| `bandit` | HTTP server |
| `boundary` | compile-time layer enforcement (ADR 0002) |
| `req` (+ its `finch`) | the only sanctioned HTTP client; a dedicated h2 Finch pool exists for APNs (FCM uses Req's default pool) |
| `swoosh` | billing emails (RE464) through `Hamaca.Mailer`; Resend adapter in prod over `Swoosh.ApiClient.Req` (no hackney), Local + `/dev/mailbox` in dev, Test adapter in test |
| `ueberauth` + `ueberauth_google` | Google sign-in |
| `jose` | APNs JWT signing; the FCM service-account JWT (RS256) for the OAuth token grant; Apple identity-token verification |
| `esbuild`, `tailwind` (+ daisyUI in `assets/`) | asset pipeline; daisyUI is the component kit |
| `heroicons` | the `<.icon>` component |
| `lazy_html` | test-side HTML assertions |
| `phoenix_live_dashboard`, `telemetry_*` | ops visibility |
| `credo`, `styler`, `sobelow`, `mix_audit` | the `mix precommit` gate |

## Android (Gradle)

The Flutter app's Android-only native dependencies, declared in `flutter/android/` (Dart deps
live in `flutter/pubspec.yaml`).

| Dep | Version | Why we have it |
| --- | --- | --- |
| `com.google.gms.google-services` (Gradle plugin) | 4.6.0 | reads `app/google-services.json` into the FirebaseApp config. Declared `apply false` in `settings.gradle.kts` and applied by `app/build.gradle.kts` **only when that file exists**, so the APK builds without it (no FirebaseApp, so the `relay/push` channel reports no token) |
| `com.google.firebase:firebase-bom` | 35.3.0 | pins the Firebase library versions |
| `com.google.firebase:firebase-messaging` | (BoM) | Android push (RE528): the FCM token and `HamacaMessagingService` for foreground pushes, behind the native `relay/push` MethodChannel in `MainActivity.kt`. Native on purpose, not the `firebase_messaging` Flutter plugin |
| `androidx.core:core-ktx` | 1.17.0 | `NotificationCompat` / `NotificationManagerCompat` / `ContextCompat` for the channel, permission check and foreground notification |

## Vendored libraries

| Library | Path | Why we have it |
| --- | --- | --- |
| `dagre_ex` (`Dagre`) | `vendor/dagre_ex` | Layered (Sugiyama) graph layout — a dependency-free Elixir port of [dagre](https://github.com/dagrejs/dagre). Consumed only by `HamacaWeb`, for the flow diagram's layout (`FlowLayout`, wired in RE333). |

`dagre_ex` is a **separate OTP app**, not a context: its own `mix.exs`, `LICENSE`, tests,
`.formatter.exs` and `precommit` alias, which the root `mix precommit` runs
(`cmd --cd vendor/dagre_ex env MIX_ENV=test mix do deps.get + precommit`). It is **dependency-free and bound for
extraction** as a hex package, so it must never reference a Hamaca module or concept. It sits
outside the `boundary` graph — `boundary` governs modules inside this project — so it has no
`use Boundary` and is not in `Hamaca`'s exports. If `boundary` ever flags a `HamacaWeb` call into
`Dagre`, the fix is a `deps` entry on `HamacaWeb`, not a change to the library.

## External services

| Service | Role | Notes |
| --- | --- | --- |
| Fly.io | hosting: app `relayboard`, unmanaged Postgres `relayboard-db` | deploy target |
| Google OAuth | web sign-in + native token validation | |
| Sign in with Apple | native iOS sign-in; identity tokens verified against Apple's JWKS (appleid.apple.com/auth/keys) | iOS only, no caching |
| APNs | iOS push | h2-only, hence the dedicated Finch pool |
| FCM HTTP v1 (Firebase Cloud Messaging) | Android push (RE528) | HTTP/1.1 on Req's default pool; OAuth2 access token from the service account at `oauth2.googleapis.com/token`, cached ~1h |
| App Store / TestFlight | mobile shell distribution | crash-feedback fetch script (RLY-99) |
| GitHub (`gh`) | PRs + squash-merge in the Code stage | driven by the runner, not the app |
| Anthropic (`claude` CLI) | every agent node | runs on the developer machine, not on Fly |

---
*Sources of truth: `mix.exs`, `vendor/dagre_ex/mix.exs`, `flutter/android/settings.gradle.kts` /
`flutter/android/app/build.gradle.kts`, `lib/hamaca.ex` / `lib/hamaca_web.ex` / `lib/schemas.ex`
(`use Boundary` declarations), `fly.toml`, `assets/css/app.css`.*
