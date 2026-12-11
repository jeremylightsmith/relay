defmodule Hamaca.Push.Delivery.APNS do
  @moduledoc """
  Production delivery: a real token-based APNs send (RLY-81 spec §7).

  `POST https://{host}/3/device/{token}` with the `Hamaca.Push` §5 payload, where
  host is `api.sandbox.push.apple.com` (dev/TestFlight) or `api.push.apple.com`
  (App Store), chosen by `APNS_ENV`. Auth is the cached ES256 provider JWT
  (`Hamaca.Push.Delivery.APNS.JWT`).

  Sent with `Req` over `Hamaca.Push.APNSFinch`, a dedicated HTTP/2 Finch pool —
  APNs is HTTP/2-only, and we stay Req-first with no push framework.
  Tests inject a `Req.Test` plug via `:apns_req_options`, mirroring
  `Hamaca.Accounts.GoogleTokenValidator`, so the suite never contacts Apple,
  and pass their APNs credentials to `deliver/3` directly rather than writing them into
  application env (ADR 0009).

  Priority is always `10` (normal alert): per ADR 0005 / RLY-90 there are **no**
  server-side quiet hours — iOS Do-Not-Disturb / Focus does the suppressing.

  Never raises — the caller is a supervised `Task` under `Hamaca.Push`.
  """

  @behaviour Hamaca.Push.Delivery

  alias Hamaca.Push
  alias Hamaca.Push.Delivery.APNS.JWT
  alias Schemas.DeviceToken

  require Logger

  # 400 reasons that mean the token itself is dead for this app — `BadDeviceToken` (a sandbox
  # token on production, or garbage) and `DeviceTokenNotForTopic` (a token minted for another
  # bundle id, e.g. the legacy app's tokens after the move to app.hamaca.Hamaca). Prune the row.
  @prunable_400_reasons ~w(BadDeviceToken DeviceTokenNotForTopic)

  @impl Hamaca.Push.Delivery
  def deliver(%DeviceToken{token: token}, payload), do: deliver(token, payload, Push.config().apns)

  @doc """
  Sends `payload` to the APNs device `token` (a string) using `apns_config` (`[key:, key_id:, team_id:, topic:, env:]`).

  The config is an argument, never an application-env read (ADR 0009 rule 1): `deliver/2` — the
  `Hamaca.Push.Delivery` callback — resolves it once at the boundary from `Hamaca.Push.config/0`,
  and tests pass their own.
  """
  def deliver(token, payload, apns_config) when is_list(apns_config) do
    case Req.post(req(apns_config), url: "/3/device/#{token}", json: payload) do
      {:ok, %{status: status}} when status in 200..299 ->
        :ok

      {:ok, %{status: status, body: body}} when status in [400, 410] ->
        maybe_prune(token, status, body)
        {:error, {:apns, status}}

      {:ok, %{status: status, body: body}} ->
        Logger.error("[apns] #{status} for #{mask(token)}: #{inspect(body)}")
        {:error, {:apns, status}}

      {:error, reason} ->
        Logger.error("[apns] transport error for #{mask(token)}: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp req(config) do
    [
      base_url: "https://#{host(config)}",
      finch: Hamaca.Push.APNSFinch,
      retry: false,
      headers: [
        {"authorization", "bearer " <> JWT.fetch(config)},
        {"apns-topic", Keyword.fetch!(config, :topic)},
        {"apns-push-type", "alert"},
        {"apns-priority", "10"}
      ]
    ]
    |> Keyword.merge(Application.get_env(:hamaca, :apns_req_options, []))
    |> Req.new()
  end

  defp host(config) do
    case Keyword.get(config, :env) do
      "production" -> "api.push.apple.com"
      _sandbox -> "api.sandbox.push.apple.com"
    end
  end

  # Apple says the device is gone: drop the row so we stop paying for it.
  # Any other 400 (a payload bug on our side) leaves the device alone.
  defp maybe_prune(token, 410, body) do
    Logger.info("[apns] 410 Unregistered — pruning #{mask(token)}: #{inspect(body)}")
    Push.delete_device_token(token)
  end

  defp maybe_prune(token, 400, %{"reason" => reason} = body) when reason in @prunable_400_reasons do
    Logger.info("[apns] 400 #{reason} — pruning #{mask(token)}: #{inspect(body)}")
    Push.delete_device_token(token)
  end

  defp maybe_prune(token, status, body) do
    Logger.error("[apns] #{status} for #{mask(token)}: #{inspect(body)}")
    :ok
  end

  defp mask(token) when byte_size(token) > 8, do: String.slice(token, 0, 8) <> "…"
  defp mask(token), do: token
end
