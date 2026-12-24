defmodule Hamaca.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Hamaca.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox
  alias Hamaca.Runs.Capacity
  alias Hamaca.Runs.Instance

  using do
    quote do
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Hamaca.DataCase
      import Hamaca.Factory

      alias Hamaca.Repo
    end
  end

  setup tags do
    Hamaca.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Sandbox.start_owner!(Hamaca.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)
  end

  @doc ~S"""
  Grants `pid` access to the calling test's sandbox connection and returns it, so it composes
  with `start_supervised!/1` (ADR 0009 rule 2):

      pruner = allow!(start_supervised!({Pruner, name: :"pruner_#{System.unique_integer([:positive])}"}))

  Use this whenever the test itself holds the pid of a process that touches the database. When a
  `DynamicSupervisor` severs the chain and the test never sees the pid, use `$callers`
  propagation instead (`Hamaca.Runs.Instance.adopt_callers/1`).

  Tolerates a process that is already an owner or already allowed, and the shared-mode case, so
  the call is safe in a module that is still `async: false`.

  > #### Only for a pid this test owns {: .warning}
  >
  > `Sandbox.allow/3` binds a pid to exactly **one** connection, so this cannot isolate an
  > app-wide singleton. If a concurrent test allowed it first, the `{:already, :allowed}` branch
  > below leaves it on *that* test's connection and this test's queries silently see nothing.
  > A shared singleton needs an instance seam (its own supervised process per test) to go
  > `async: true` — see ADR 0009's Consequences and `board_logs_test.exs`.
  """
  def allow!(pid) when is_pid(pid) do
    case Sandbox.allow(Hamaca.Repo, self(), pid) do
      :ok ->
        pid

      # NOT necessarily bound to THIS test's connection — see the warning above.
      {:already, _owner_or_allowed} ->
        pid

      # Shared mode (`async: false`): the caller holds no checkout of its own, so there is
      # nothing to grant — every process in the VM already shares the owner's connection.
      :not_found ->
        pid
    end
  end

  @doc """
  Starts a `Hamaca.Runs.Capacity` owning this test's own ETS table and registers it on the calling
  process's `Hamaca.Runs.Instance`, so the test's advertised capacity is invisible to — and
  unwipeable by — every concurrent test (ADR 0009). Returns the table name.

  `start_engine!/1` already does this; call one or the other, never both (they share the
  `Hamaca.Runs.Capacity` supervised-child id).
  """
  def start_capacity! do
    n = System.unique_integer([:positive])
    table = :"relay_runs_capacity_#{n}"
    :ok = Instance.register(%{capacity_table: table})

    ExUnit.Callbacks.start_supervised!(
      Supervisor.child_spec({Capacity, name: :"relay_runs_capacity_server_#{n}", table: table},
        id: Capacity
      )
    )

    table
  end

  @doc """
  Starts this test's own runs engine — Registry, run `DynamicSupervisor`, `Listener`,
  `RunnerReaper`, boot-resume `Task` and a private capacity table — under unique names, and
  registers them on the calling process's `Hamaca.Runs.Instance`. Returns the instance.

  Replaces `start_supervised!(Hamaca.Runs.Supervisor)`, which started a globally-named tree and so
  could only ever exist once per VM (ADR 0009 rule 2). `callers: [self()]` re-seeds the chain the
  supervisor would sever, which is what gives every engine process the test's sandbox connection
  and its instance.

  Returns only once the boot task has finished, so it can never adopt a run the test starts next.

  Supervised under the child id `Hamaca.Runs.Supervisor`, so `stop_supervised!(Hamaca.Runs.Supervisor)`
  still stops it; use `restart_engine!/0` to bring it back under the same names.

  > #### The `Listener` is NOT isolated {: .warning}
  >
  > The names are per-instance; the event topic is not. `Hamaca.Runs.Listener` subscribes to the
  > process-global `Hamaca.Events.subscribe_firehose/0`, so the `Listener` this starts receives
  > **every concurrent test's** card events and reconciles them on *this* test's sandbox
  > connection. Harmless when a test's cards are its own (a foreign reconcile is a no-op), but a
  > test that asserts on *how many times* the engine reacted, or that stops the tree mid-flight,
  > will race. That is why `runner_reaper_test` and `board_settings_flow_preflight_test` are
  > `async: false`. See the "Known limitation" bullet in ADR 0009's Consequences.
  """
  def start_engine!(opts \\ []) do
    n = System.unique_integer([:positive])

    :ok =
      Instance.register(%{
        registry: :"relay_runs_registry_#{n}",
        run_supervisor: :"relay_runs_run_supervisor_#{n}"
      })

    _table = start_capacity!()
    start_engine_tree!(opts)
    Instance.current()
  end

  @doc """
  RE412: makes every later run-server start on this test's engine fail with
  `{:error, :max_children}` — a `DynamicSupervisor` with `max_children: 0`, registered as this
  test's `run_supervisor`. Returns its name.

  Call it AFTER `start_engine!/0` and after any setup that still needs a working server (start,
  park, fail): from here on `DynamicSupervisor.start_child/2` refuses every RunServer.
  """
  def refuse_run_server_starts! do
    n = System.unique_integer([:positive])
    name = :"relay_runs_refusing_run_supervisor_#{n}"

    ExUnit.Callbacks.start_supervised!(
      Supervisor.child_spec({DynamicSupervisor, name: name, strategy: :one_for_one, max_children: 0},
        id: {:refusing_run_sup, n}
      )
    )

    :ok = Instance.register(%{run_supervisor: name})
    name
  end

  @doc """
  Stops and restarts this test's engine tree under the **same** registry, run-supervisor,
  listener, runner-reaper and capacity names — what a test that simulates an application
  restart needs (the boot-resume `Task` runs again against the same rows), and what a test that
  pinned a name via `start_engine!(listener: Listener)` needs the pin to survive.

  Tolerates the tree already being down (a test that needs a real down window — e.g. answering a
  card while nothing is listening — calls `stop_supervised!(Hamaca.Runs.Supervisor)` itself first,
  then this to bring it back), so it is safe whether or not a stop already ran.
  """
  def restart_engine!(opts \\ []) do
    quiesce_engine!()

    case ExUnit.Callbacks.stop_supervised(Hamaca.Runs.Supervisor) do
      :ok -> :ok
      {:error, :not_found} -> :ok
    end

    start_engine_tree!(opts)
    Instance.current()
  end

  # Names are stashed in the calling process's dictionary (not `Hamaca.Runs.Instance` — this is a
  # `DataCase`-only stability contract, not part of "which engine tree do I belong to") so a bare
  # `restart_engine!()` reuses the exact names `start_engine!/1` picked, instead of rolling fresh
  # random ones that orphan any `Process.whereis(pinned_name)` the test relies on.
  @engine_opts_key :relay_data_case_engine_opts

  # Blocks until the boot task (`Hamaca.Runs.resume_all/0`) of the tree just started has finished.
  # Otherwise, under load, it can list a run the test inserts a moment later and adopt it in
  # `:attach` first, so the test's own `{:dispatch, job_ids}` start finds the server already
  # running and nothing is dispatched.
  defp await_engine_boot!(supervisor) do
    boot_task =
      Enum.find_value(Supervisor.which_children(supervisor), fn
        {:runs_boot_resume, pid, _, _} when is_pid(pid) -> pid
        _child -> nil
      end)

    if boot_task do
      ref = Process.monitor(boot_task)

      receive do
        {:DOWN, ^ref, :process, ^boot_task, _reason} -> :ok
      after
        10_000 -> raise "the engine boot task did not finish within 10s"
      end
    end

    :ok
  end

  # Every engine process shares the test's ONE sandbox connection. Killing one while it holds
  # that connection mid-query (the shutdown `restart_engine!/1` does) makes DBConnection tear the
  # ownership proxy down: the in-flight query fails with "client … exited", and every later query
  # — the test's own included — raises `DBConnection.OwnershipError`. So before stopping the
  # tree, let it go idle: drain each run server, the Listener and the RunnerReaper (the boot task
  # already finished: `start_engine_tree!/1` waits for it). Two rounds, because a run server's
  # work emits card events the Listener then reconciles, and a reconcile can poke a run server.
  # A no-op when the tree is already down.
  defp quiesce_engine! do
    with opts when is_list(opts) <- Process.get(@engine_opts_key),
         sup when is_pid(sup) <- Process.whereis(Keyword.fetch!(opts, :name)) do
      for _round <- 1..2 do
        opts |> Keyword.fetch!(:run_supervisor) |> run_server_pids() |> Enum.each(&sync_process/1)
        opts |> Keyword.fetch!(:listener) |> sync_process()
        opts |> Keyword.fetch!(:runner_reaper) |> sync_process()
      end
    end

    :ok
  end

  defp run_server_pids(run_supervisor) do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(run_supervisor), is_pid(pid), do: pid
  catch
    :exit, _not_running -> []
  end

  # `:sys.get_state/1` returns once the process has handled everything already in its mailbox.
  defp sync_process(name_or_pid) do
    _ = :sys.get_state(name_or_pid)
    :ok
  catch
    :exit, _not_running -> :ok
  end

  defp start_engine_tree!(opts) do
    instance = Instance.current()
    n = System.unique_integer([:positive])

    defaults = [
      name: :"relay_runs_supervisor_#{n}",
      registry: instance.registry,
      run_supervisor: instance.run_supervisor,
      listener: :"relay_runs_listener_#{n}",
      runner_reaper: :"relay_runs_runner_reaper_#{n}",
      callers: [self()]
    ]

    resolved = Keyword.merge(Process.get(@engine_opts_key, defaults), opts)
    Process.put(@engine_opts_key, resolved)

    supervisor =
      ExUnit.Callbacks.start_supervised!(
        Supervisor.child_spec({Hamaca.Runs.Supervisor, resolved}, id: Hamaca.Runs.Supervisor)
      )

    await_engine_boot!(supervisor)
  end

  @doc """
  Runs `fun` and returns `{result, count}`, where `count` is the number of Repo queries
  (`[:hamaca, :repo, :query]` telemetry events) **issued by `pid`** while it ran.

  Ecto emits repo telemetry in the process that issued the query, so filtering on `pid` keeps
  this safe under `async: true` — pass `self()` to count the test's own queries, or a server's
  pid to count what a `GenServer.call` made it do. A query from a task `pid` spawned (`$callers`)
  counts too: Ecto runs a query's several preloads in parallel tasks. The handler is detached
  afterwards.
  """
  def count_repo_queries(pid, fun) when is_pid(pid) and is_function(fun, 0) do
    test = self()
    tag = make_ref()
    handler_id = {__MODULE__, :count_repo_queries, tag}

    :telemetry.attach(
      handler_id,
      [:hamaca, :repo, :query],
      fn _event, _measurements, _meta, _config ->
        if self() == pid or pid in (Process.get(:"$callers") || []), do: send(test, {:repo_query, tag})
      end,
      nil
    )

    try do
      result = fun.()
      {result, drain_repo_queries(tag, 0)}
    after
      :telemetry.detach(handler_id)
    end
  end

  defp drain_repo_queries(tag, count) do
    receive do
      {:repo_query, ^tag} -> drain_repo_queries(tag, count + 1)
    after
      0 -> count
    end
  end

  @doc """
  A board slug no other test can be using: `base` plus a unique suffix.

  `boards.slug` is unique across the whole table, and an async test's rows sit in an
  uncommitted sandbox transaction that other tests can't see. So two async test files that
  insert the same literal slug make Postgres block one on the other, and when they insert two
  shared slugs in opposite orders, Postgres aborts one with `deadlock_detected`. Use this
  wherever a test would otherwise hardcode a slug or create a board from a literal name, and
  assert against the returned `board.slug`.
  """
  def unique_slug(base), do: "#{base}-#{System.unique_integer([:positive])}"

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
