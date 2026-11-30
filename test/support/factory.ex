defmodule Hamaca.Factory do
  @moduledoc """
  ExMachina factories for tests. Boundary checks are disabled because
  this is test-only support code that may reach into any context.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]
  use ExMachina.Ecto, repo: Hamaca.Repo

  def user_factory do
    %Schemas.User{
      email: sequence(:email, &"user#{&1}@example.com"),
      # Unique per user: the default board's slug derives from the name, and `boards.slug` is a
      # unique index — a shared name made concurrent async tests block on each other's
      # uncommitted "test-user" board until the query timeout (Postgrex 57014) under load.
      name: sequence(:user_name, &"Test User #{&1}"),
      avatar_url: "https://example.com/avatar.png",
      provider: "google",
      provider_uid: sequence(:provider_uid, &"google-uid-#{&1}")
    }
  end

  def board_factory do
    %Schemas.Board{
      name: "My board",
      slug: sequence(:slug, &"board-#{&1}"),
      key: "RL",
      owner: build(:user)
    }
  end

  def billing_account_factory do
    %Schemas.BillingAccount{
      user: build(:user)
    }
  end

  def billing_payment_attempt_factory do
    today = Date.utc_today()

    %Schemas.BillingPaymentAttempt{
      status: :pending,
      kind: :renewal,
      source: :clock,
      amount_cents: Hamaca.Billing.price_cents(),
      period_start: today,
      period_end: today |> Date.shift(month: 1) |> Date.add(-1),
      billing_day: today.day,
      attempt_number: 1,
      idempotency_key: sequence(:idempotency_key, &"billing-attempt-#{&1}"),
      billing_account: build(:billing_account)
    }
  end

  def billing_admin_entry_factory do
    %Schemas.BillingAdminEntry{
      action: :comp,
      billing_account: build(:billing_account),
      actor: build(:user)
    }
  end

  def billing_notice_factory do
    %Schemas.BillingNotice{
      kind: :card_declined,
      period_key: Date.utc_today(),
      billing_account: build(:billing_account)
    }
  end

  def promo_code_factory do
    %Schemas.PromoCode{
      code: sequence(:promo_code, &"CODE#{&1}"),
      percent_off: 50,
      months: 3
    }
  end

  def membership_factory do
    %Schemas.Membership{
      email: sequence(:membership_email, &"member#{&1}@example.com"),
      board: build(:board),
      user: build(:user)
    }
  end

  def board_block_factory do
    %Schemas.BoardBlock{
      board: build(:board),
      user: build(:user),
      blocked_by: build(:user)
    }
  end

  def device_token_factory do
    %Schemas.DeviceToken{
      token: sequence(:device_token, &"apns-device-token-#{&1}"),
      platform: :ios,
      last_registered_at: DateTime.truncate(DateTime.utc_now(), :second),
      user: build(:user)
    }
  end

  # A persisted key whose raw token is intentionally unknown — use
  # Hamaca.ApiKeys.create_key/2 in tests that need the raw secret.
  def api_key_factory do
    secret = 32 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

    %Schemas.ApiKey{
      name: "Board API key",
      token_prefix: sequence(:token_prefix, &String.pad_leading("#{&1}", 12, "0")),
      token_hash: Base.encode16(:crypto.hash(:sha256, secret), case: :lower),
      last_four: String.slice(secret, -4, 4),
      board: build(:board),
      created_by: build(:user)
    }
  end

  # A persisted user token whose raw token is intentionally unknown — use
  # Hamaca.Accounts.create_user_api_token/2 in tests that need the raw secret.
  def user_api_token_factory do
    secret = 32 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

    %Schemas.UserApiToken{
      context: "mobile",
      token_prefix: sequence(:user_token_prefix, &String.pad_leading("#{&1}", 12, "0")),
      token_hash: Base.encode16(:crypto.hash(:sha256, secret), case: :lower),
      last_four: String.slice(secret, -4, 4),
      user: build(:user)
    }
  end

  # A registered OAuth client (RE519) — the shape claude.ai's dynamic registration produces.
  def oauth_client_factory do
    %Schemas.OAuthClient{
      client_id: sequence(:oauth_client_id, &"client-#{&1}"),
      client_name: "claude.ai",
      redirect_uris: ["https://claude.ai/api/mcp/auth_callback"]
    }
  end

  # A live user × client grant (RE519). Its codes and tokens are minted through
  # Hamaca.Connections, whose raw values only exist in that call's return.
  def oauth_grant_factory(attrs) do
    grant = %Schemas.OAuthGrant{
      user: build(:user),
      oauth_client: build(:oauth_client),
      connected_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    grant |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  def stage_factory do
    %Schemas.Stage{
      name: sequence(:stage_name, &"Stage #{&1}"),
      position: sequence(:stage_position, & &1),
      category: :unstarted,
      type: :queue,
      board: build(:board)
    }
  end

  # Full-control factory: `stage` (when overridden) must be a *persisted*
  # stage — the card's `stage_id`/`board_id` are derived from it so card and
  # stage always share a board. When no stage is given one is inserted, so
  # even `build(:card)` touches the database.
  def card_factory(attrs) do
    {stage, attrs} = Map.pop_lazy(attrs, :stage, fn -> insert(:stage) end)

    card = %Schemas.Card{
      title: sequence(:card_title, &"Card #{&1}"),
      tag: nil,
      position: sequence(:card_position, &(&1 + 1)),
      ref_number: sequence(:card_ref_number, &(&1 + 1)),
      stage_id: stage.id,
      board_id: stage.board_id
    }

    card |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `board` (when overridden) must be persisted. A flow belongs to exactly
  # one stage (RE429): pass `stage:` or `stage_id:`; with neither, a fresh `:work` main stage is
  # inserted on the flow's board so the NOT NULL / one-flow-per-stage rules hold. `enabled` is
  # set explicitly by the caller.
  def flow_factory(attrs) do
    {board, attrs} = Map.pop_lazy(attrs, :board, fn -> insert(:board) end)
    {stage, attrs} = Map.pop(attrs, :stage)

    stage_id =
      cond do
        Map.has_key?(attrs, :stage_id) -> attrs.stage_id
        stage -> stage.id
        true -> insert(:stage, board: board, type: :work, category: :in_progress).id
      end

    flow = %Schemas.Flow{
      board_id: board.id,
      stage_id: stage_id,
      key: sequence(:flow_key, &"flow-#{&1}"),
      enabled: false,
      isolation: :shared_clean,
      nodes: [],
      edges: []
    }

    flow |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  # With a `user`, builds a human owner; without, the single AI agent owner.
  def card_owner_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)
    {user, attrs} = Map.pop(attrs, :user)

    owner = %Schemas.CardOwner{
      card_id: card.id,
      actor_type: if(user, do: :user, else: :agent),
      user_id: user && user.id
    }

    owner |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  def sub_task_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)

    sub_task = %Schemas.SubTask{
      card_id: card.id,
      title: sequence(:sub_task_title, &"Sub-task #{&1}"),
      done: false,
      position: sequence(:sub_task_position, & &1)
    }

    sub_task |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory (RE93): `card` and `depends_on_card` (when overridden) must be
  # persisted cards on the SAME board.
  def card_dependency_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)
    {blocker, attrs} = Map.pop_lazy(attrs, :depends_on_card, fn -> insert(:card, stage: card.stage) end)

    dependency = %Schemas.CardDependency{card_id: card.id, depends_on_card_id: blocker.id}

    dependency |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  # With a `user`, a human comment; without, an agent ("Hamaca AI") comment.
  def comment_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)
    {user, attrs} = Map.pop(attrs, :user)

    comment = %Schemas.Comment{
      card_id: card.id,
      actor_type: if(user, do: :user, else: :agent),
      user_id: user && user.id,
      body: sequence(:comment_body, &"Comment #{&1}")
    }

    comment |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory (RE510): `reporter` and `card` / `comment` (when overridden) must be
  # persisted. Targets a fresh card unless a `comment` is given.
  def content_report_factory(attrs) do
    {reporter, attrs} = Map.pop_lazy(attrs, :reporter, fn -> insert(:user) end)
    {comment, attrs} = Map.pop(attrs, :comment)

    {card, attrs} =
      Map.pop_lazy(attrs, :card, fn -> if comment, do: nil, else: insert(:card) end)

    report = %Schemas.ContentReport{
      reporter_id: reporter.id,
      card_id: card && card.id,
      comment_id: comment && comment.id,
      reason: :spam
    }

    report |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  # With a `user`, a human actor; without, the agent. Defaults to a :moved
  # entry with a sample string-keyed meta.
  def activity_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)
    {user, attrs} = Map.pop(attrs, :user)

    activity = %Schemas.Activity{
      card_id: card.id,
      type: :moved,
      meta: %{"from_stage" => "Spec", "to_stage" => "Code"},
      actor_type: if(user, do: :user, else: :agent),
      user_id: user && user.id
    }

    activity |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  def run_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)

    run = %Schemas.Run{
      card_id: card.id,
      flow_key: "code",
      status: :running,
      current_node: "implement",
      started_at: DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -300, :second)
    }

    run |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `run` (when overridden) must be a persisted run.
  # `:node` and `:duration_s` are convenience params, not schema fields —
  # `:node` maps onto `Schemas.NodeExecution`'s `node_key`, and `:duration_s`
  # derives `started_at`/`finished_at` (the schema has no stored duration
  # column; the read side sums the timestamp gap instead).
  def node_execution_factory(attrs) do
    {run, attrs} = Map.pop_lazy(attrs, :run, fn -> insert(:run) end)
    {node_key, attrs} = pop_first(attrs, [:node_key, :node], "implement")
    {duration_s, attrs} = Map.pop(attrs, :duration_s, 42)

    started_at = DateTime.truncate(DateTime.utc_now(), :second)
    finished_at = duration_s && DateTime.add(started_at, duration_s, :second)

    node_execution = %Schemas.NodeExecution{
      run_id: run.id,
      node_key: node_key,
      visit: 1,
      attempt: 1,
      outcome: :succeeded,
      started_at: started_at,
      finished_at: finished_at
    }

    node_execution |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory (RE440): `run` and `fan_out_execution` (when overridden) must be
  # persisted. The default `fan_out_execution` is a fresh `fo` execution of `run`.
  def run_branch_factory(attrs) do
    {run, attrs} = Map.pop_lazy(attrs, :run, fn -> insert(:run) end)
    {fan_out, attrs} = Map.pop_lazy(attrs, :fan_out_execution, fn -> insert(:node_execution, run: run, node: "fo") end)

    run_branch = %Schemas.RunBranch{
      run_id: run.id,
      fan_out_execution_id: fan_out.id,
      branch: "a",
      position: 0,
      state: :queued
    }

    run_branch |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `board` (when overridden) must be persisted. `last_heartbeat`
  # defaults to now, so the row reads :fresh — backdate it to exercise :stale / :gone.
  # `version` is the highest floor the server applies (RE268, RE366): the default runner is a
  # fully current one, able to claim flow jobs, exclusive talk AND `shared_clean` talk
  # (`Hamaca.Runs.shared_talk_min_version/0`). Override it to exercise an old runner.
  def runner_factory(attrs) do
    {board, attrs} = Map.pop_lazy(attrs, :board, fn -> insert(:board) end)

    runner = %Schemas.Runner{
      board_id: board.id,
      name: sequence(:runner_name, &"mac-#{&1}"),
      host: "mac.local",
      interval: 30,
      capacity: %{"shared_clean" => 3, "exclusive" => 1},
      # A fully current runner: the base floor, which RE482 raised to or past the shared-talk floor.
      version: Hamaca.Runs.min_runner_version(),
      # RE486: a runner installed as ./hamaca, so the default reads as NOT pre-rename whatever
      # its version sits relative to Hamaca.Runs.first_hamaca_runner_version/0. Pass
      # `cli: "relay"` (or `cli: nil`) to exercise a pre-rename runner.
      cli: "hamaca",
      last_heartbeat: DateTime.truncate(DateTime.utc_now(), :second)
    }

    runner |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # RE436: one harness entry exactly as `Schemas.Runner.normalize_harnesses/1` stores it —
  # `insert(:runner, harnesses: [runner_harness("codex", usage: paused_usage(at))])`. Installed,
  # signed in, and reading usage from its own output with no windows and no pause unless
  # `:usage` says otherwise; `installed: false` for an entry the runner reported missing.
  def runner_harness(key, opts \\ []) do
    %{
      "key" => key,
      "installed" => Keyword.get(opts, :installed, true),
      "version" => "1.0",
      "signed_in" => true,
      "usage" => Keyword.get(opts, :usage, %{"source" => "output", "read_at" => nil, "windows" => [], "paused" => nil})
    }
  end

  # RE436: a normalized usage reading paused until `resets_at` — 95% of a 5h window against a
  # PAUSE AT of 90. `label: nil` / `reason: "rejected"` for a refusal.
  def paused_usage(%DateTime{} = resets_at, opts \\ []) do
    %{
      "source" => "output",
      "read_at" => nil,
      "windows" => [],
      "paused" => %{
        "label" => Keyword.get(opts, :label, "5h"),
        "used_pct" => 95.0,
        "pause_at" => 90,
        "resets_at" => DateTime.to_unix(resets_at),
        "reason" => opts[:reason] || "limit"
      }
    }
  end

  # Full-control factory: `node_execution` (when overridden) must be persisted — the job's
  # `run_id` and `node_key` are derived from it so job, execution and run always agree.
  def node_job_factory(attrs) do
    {node_execution, attrs} =
      Map.pop_lazy(attrs, :node_execution, fn -> insert(:node_execution) end)

    run = Hamaca.Repo.get!(Schemas.Run, node_execution.run_id)

    node_job = %Schemas.NodeJob{
      run_id: node_execution.run_id,
      node_execution_id: node_execution.id,
      card_id: run.card_id,
      kind: :node,
      node_key: node_execution.node_key,
      state: :claimed,
      runner_name: "mac-1",
      payload: %{"isolation" => "shared_clean"},
      claimed_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    node_job |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  def talk_session_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)

    %Schemas.TalkSession{card_id: card.id, seed_summary: "2 fields · no plan yet · 0 runs", seed_fields: []}
    |> merge_attributes(attrs)
    |> evaluate_lazy_attributes()
  end

  def talk_turn_factory(attrs) do
    {session, attrs} = Map.pop_lazy(attrs, :talk_session, fn -> insert(:talk_session) end)

    %Schemas.TalkTurn{talk_session_id: session.id, prompt: "why is this stuck?", status: :queued}
    |> merge_attributes(attrs)
    |> evaluate_lazy_attributes()
  end

  defp pop_first(attrs, [], default), do: {default, attrs}

  defp pop_first(attrs, [key | rest], default) do
    if Map.has_key?(attrs, key) do
      Map.pop(attrs, key)
    else
      pop_first(attrs, rest, default)
    end
  end

  # Full-control factory: `card` (when overridden) must be a persisted card.
  # Metadata only — no bytes are written to storage by the factory.
  def attachment_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)

    attachment = %Schemas.Attachment{
      card_id: card.id,
      filename: sequence(:attachment_filename, &"shot-#{&1}.png"),
      content_type: "image/png",
      byte_size: 1024,
      storage_key: Ecto.UUID.generate()
    }

    attachment |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `card`/`user` (when overridden) must be persisted.
  def vote_factory(attrs) do
    {card, attrs} = Map.pop_lazy(attrs, :card, fn -> insert(:card) end)
    {user, attrs} = Map.pop_lazy(attrs, :user, fn -> insert(:user) end)

    vote = %Schemas.Vote{card_id: card.id, user_id: user.id}
    vote |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `board` (when overridden) must be persisted.
  def story_activity_factory(attrs) do
    {board, attrs} = Map.pop_lazy(attrs, :board, fn -> insert(:board) end)

    activity = %Schemas.StoryActivity{
      board_id: board.id,
      name: sequence(:story_activity_name, &"Activity #{&1}"),
      position: sequence(:story_activity_position, &(&1 + 1))
    }

    activity |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `story_activity` (when overridden) must be a *persisted* activity —
  # the step's `board_id` is derived from it so step and activity always share a board.
  def story_step_factory(attrs) do
    {activity, attrs} = Map.pop_lazy(attrs, :story_activity, fn -> insert(:story_activity) end)

    step = %Schemas.StoryStep{
      board_id: activity.board_id,
      story_activity_id: activity.id,
      name: sequence(:story_step_name, &"Step #{&1}"),
      position: sequence(:story_step_position, &(&1 + 1))
    }

    step |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  # Full-control factory: `board` (when overridden) must be persisted.
  def release_factory(attrs) do
    {board, attrs} = Map.pop_lazy(attrs, :board, fn -> insert(:board) end)

    release = %Schemas.Release{
      board_id: board.id,
      name: sequence(:release_name, &"Release #{&1}"),
      position: sequence(:release_position, &(&1 + 1))
    }

    release |> merge_attributes(attrs) |> evaluate_lazy_attributes()
  end

  @doc """
  A `:flow` on `stage`'s board that belongs to `stage` (RE409/RE429: a stage is AI-enabled iff
  a flow belongs to it). Defaults `enabled: false` so it never feeds the scheduler; `attrs` overrides.
  """
  def insert_flow_working_in(%Schemas.Stage{} = stage, attrs \\ []) do
    insert(
      :flow,
      Map.merge(
        %{board: %Schemas.Board{id: stage.board_id}, stage_id: stage.id, enabled: false},
        Map.new(attrs)
      )
    )
  end

  @doc """
  An AI-enabled stage (RE409): inserts a `:stage` (default `type: :work`,
  `category: :in_progress`, merged with `attrs`) and a flow working in it
  (`insert_flow_working_in/2` with `flow_attrs`). Returns the stage.
  """
  def insert_ai_stage(attrs \\ [], flow_attrs \\ []) do
    stage = insert(:stage, Map.merge(%{type: :work, category: :in_progress}, Map.new(attrs)))
    insert_flow_working_in(stage, flow_attrs)
    stage
  end
end
