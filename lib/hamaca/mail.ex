defmodule Hamaca.Mail do
  @moduledoc """
  The app's gated, off-process mail delivery (RE464, extracted from `Hamaca.Billing.Notifier` in
  RE533). Domain email goes through here, except `Hamaca.Moderation.Notifier`, which keeps its own
  gate and dispatch; `Hamaca.Mailer` stays the bare Swoosh mailer, whose `use Swoosh.Mailer`
  already defines `deliver/1,2`.

  `deliver/1` only sends when `:mail_enabled` (read through `Hamaca.Config`) is exactly `true`;
  otherwise it logs what it would have sent — a self-hosted install with no mail provider never
  fails because of email. `dispatch/1` runs a delivery off the caller's process under
  `Hamaca.Mail.TaskSupervisor`, so a clock or request never waits on (or fails because of) the
  mail provider.

  `sender/1` parses a `"Name <address>"` config value into Swoosh's `{name, address}`;
  `noreply_sender/0` is that for the `:mail_noreply_from` config, the address of mail nobody
  should reply to.
  """

  use Boundary, deps: [Hamaca.Config, Hamaca.Mailer]

  require Logger

  @doc """
  Parses a sender config (`"Hamaca <billing@example.com>"` or a bare `"billing@example.com"`)
  into Swoosh's `{name, address}`. Handing Swoosh the raw `"Name <addr>"` string makes the whole
  thing the address, which breaks every path that renders it (the `/dev/mailbox` preview
  punycodes the domain `example.com>`).
  """
  @spec sender(String.t()) :: {String.t(), String.t()}
  def sender(mail_from) when is_binary(mail_from) do
    case Regex.run(~r/^\s*(.*?)\s*<([^<>]+)>\s*$/, mail_from) do
      [_, name, address] -> {String.trim(name, "\""), String.trim(address)}
      nil -> {"", String.trim(mail_from)}
    end
  end

  @doc "The `{name, address}` of the `:mail_noreply_from` config (read through `Hamaca.Config`)."
  @spec noreply_sender() :: {String.t(), String.t()}
  def noreply_sender, do: sender(Hamaca.Config.get(:mail_noreply_from))

  @doc """
  Sends `email` through `Hamaca.Mailer` when `:mail_enabled` is `true`; otherwise logs that it
  was not sent. Always `:ok` — a failed or raising delivery is logged, never raised.
  """
  @spec deliver(Swoosh.Email.t()) :: :ok
  def deliver(%Swoosh.Email{} = email) do
    if Hamaca.Config.get(:mail_enabled, false) == true do
      send_now(email)
    else
      Logger.info(~s(Mail: no mail provider configured; not sending "#{email.subject}" to #{recipient(email)}))
    end

    :ok
  end

  @doc """
  Runs `fun` under `Hamaca.Mail.TaskSupervisor` (inline when this module's config `:async` is
  false, as in test). Never raises or exits into the caller.
  """
  @spec dispatch((-> any())) :: :ok
  def dispatch(fun) when is_function(fun, 0) do
    safely(fn -> dispatch_now(config(), fun) end)
  end

  # Read once at the boundary (ADR 0009 rule 1), like `Hamaca.Push.config/0`.
  defp config do
    env = Application.get_env(:hamaca, __MODULE__, [])

    %{
      async: Keyword.get(env, :async, true),
      task_supervisor: Keyword.get(env, :task_supervisor, Hamaca.Mail.TaskSupervisor)
    }
  end

  # `start_child` is a `GenServer.call` to the named supervisor, which *exits* if that process is
  # unavailable — so the whole decision runs under `safely/1`.
  defp dispatch_now(%{async: true} = config, fun) do
    Task.Supervisor.start_child(config.task_supervisor, fn -> safely(fun) end)
  end

  defp dispatch_now(%{async: false}, fun), do: fun.()

  defp safely(fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.error("Mail: dispatch failed: #{Exception.format(:error, error, __STACKTRACE__)}")
      :ok
  catch
    kind, reason ->
      Logger.error("Mail: dispatch #{kind}: #{inspect(reason)}")
      :ok
  end

  defp send_now(email) do
    case Hamaca.Mailer.deliver(email) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.error(~s(Mail: sending "#{email.subject}" to #{recipient(email)} failed: #{inspect(reason)}))
    end
  rescue
    error ->
      Logger.error("Mail: delivery raised: #{Exception.format(:error, error, __STACKTRACE__)}")
  catch
    kind, reason ->
      Logger.error("Mail: delivery #{kind}: #{inspect(reason)}")
  end

  defp recipient(%Swoosh.Email{to: [{_name, address} | _]}), do: address
  defp recipient(%Swoosh.Email{}), do: "nobody"
end
