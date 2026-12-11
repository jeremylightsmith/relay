# Hamaca architecture — the system, today

The current-state map of how Hamaca is built: what the pieces are, how a request and a card
move through them, and where each piece's code lives. Start with the system map below, then
follow the page that covers the layer you care about — the domain contexts, the runtime and
its supervised processes, the runner, the state machines, or the dependencies.

The *why* behind these shapes lives in [`docs/adr/`](../adr/README.md); terms are defined in
[`../glossary.md`](../glossary.md); the product north star is [`../vision.md`](../vision.md);
UI truth is [`../designs/`](../designs/README.md); the agent-facing CLI/REST surface is
[`../../hamaca.md`](../../hamaca.md).

## System map

```mermaid
flowchart LR
    subgraph client["Clients"]
        browser["Browser<br/>(LiveView over WebSocket)"]
        mobile["Mobile app (Flutter, iOS-first)<br/>hybrid: native decision layer + embedded LiveView — ADR 0001/0005"]
        agents["Agents & runner<br/>./hamaca · claude sessions"]
        claude["Claude clients<br/>claude.ai · Desktop · mobile · Claude Code — ADR 0015"]
    end
    subgraph fly["Phoenix app — Fly app 'relayboard'"]
        web["HamacaWeb<br/>LiveViews · REST controllers"]
        domain["Hamaca<br/>domain contexts"]
        schemas["Schemas (peer)<br/>Ecto structs — ADR 0002"]
        web --> domain
        web --> schemas
        domain --> schemas
    end
    pg[("Postgres<br/>Fly 'relayboard-db'")]
    google["Google OAuth"]
    apple["Sign in with Apple"]
    apns["APNs push"]
    fcm["FCM push"]
    browser <--> web
    mobile <-- "/api/all + embedded LiveView" --> web
    agents -- "board-key REST /api" --> web
    claude -- "OAuth 2.1 /oauth/* · /.well-known/*" --> web
    claude -- "/mcp (OAuth)" --> web
    domain --> pg
    web --> google
    web --> apple
    domain --> apns
    domain --> fcm
```

Three layers, enforced by the `boundary` compiler: **`HamacaWeb`** (LiveViews + REST
controllers) may call the domain only through **`Hamaca`**'s exported contexts; contexts
never reach into the web layer; **`Schemas`** is a peer both may use (ADR 0002). LiveView
is the primary UI: it serves the web, and the mobile app embeds it for content (board, card
body, spec/plan, comments, mockups). Around it, ADR 0005 scopes a small native (Flutter)
decision layer — sign-in, push, the Needs-you inbox, the review bar, the answer stepper and
the like — fed by the human-authed `/api/all` + `/api/auth/native` API (ADR 0001, ADR
0005). Agents drive the same domain through the board-key REST API and the `./hamaca`
CLI/runner. Claude clients connect over OAuth 2.1 (`/.well-known/*`, `/oauth/*`), then call the
MCP endpoint `/mcp` with the resulting bearer token, acting as the signed-in human — never as an
agent and never with a board key (ADR 0015).

## Pages

| Page | Question it answers |
| --- | --- |
| [domain.md](domain.md) | What are the contexts and core schemas? What invariants govern them? |
| [runtime.md](runtime.md) | What processes run? What PubSub topics exist? How does real-time flow? |
| [runner.md](runner.md) | How does work physically get done by agents? |
| [state.md](state.md) | What are the closed vocabularies, the four state machines and their transitions? |
| [failures.md](failures.md) | How does each known failure mode get handled, and where does the card end up? |
| [deps.md](deps.md) | What do modules and the app depend on, internally and externally? |

---
*Sources of truth: `lib/hamaca.ex`, `lib/hamaca_web.ex`, `lib/schemas.ex`,
`docs/adr/0001`, `docs/adr/0002`, `fly.toml`.*

## Keeping these pages current

**Keeping this current is a gate, not a virtue** (see `AGENTS.md`): adding a context,
PubSub topic, API endpoint, or supervised process means updating the matching page here in
the same branch. Each page is capped at roughly two pages and ends with the modules it
describes — if a page wants to grow past that, push detail into `@moduledoc` and link.
