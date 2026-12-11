defmodule Hamaca.Push.Delivery.FCM do
  @moduledoc """
  Production Android delivery (RE528): a real FCM HTTP v1 send.

  `POST https://fcm.googleapis.com/v1/projects/{project_id}/messages:send` with the
  `%{"message" => …}` body `Hamaca.Push` already built for the `:android` device, verbatim, and
  `authorization: Bearer <access token>` from the cached OAuth2 token
  (`Hamaca.Push.Delivery.FCM.Auth`). Sent with `Req` on its default pool — FCM speaks HTTP/1.1,
  so unlike APNs it needs no dedicated Finch pool. Tests inject a `Req.Test` plug via
  `:fcm_req_options` and pass their service account to `deliver/3` directly rather than writing
  it into application env (ADR 0009).

  Responses:

    * 2xx — `:ok`.
    * 404 (`UNREGISTERED`) — the install is gone: prune the row.
    * 400 `INVALID_ARGUMENT` — pruned only when the error is about the token (the message names
      the registration token, or the `FcmError` code is `UNREGISTERED`). The same status is
      what a payload bug returns, and that must not delete a good device.
    * 401/403 — the access token is bad or revoked: `Auth.reset/0`, so the next send re-mints.
      Never prunes.
    * An auth failure is `{:error, {:fcm_auth, reason}}`, already logged once by `Auth`.

  Never raises once configured — the caller is a supervised `Task` under `Hamaca.Push`. Device
  tokens are masked in logs; the access token is never logged.
  """

  @behaviour Hamaca.Push.Delivery

  alias Hamaca.Push
  alias Hamaca.Push.Delivery.FCM.Auth
  alias Schemas.DeviceToken

  require Logger

  @impl Hamaca.Push.Delivery
  def deliver(%DeviceToken{token: token}, payload), do: deliver(token, payload, Push.config().fcm)

  @doc """
  Sends `payload` (an FCM v1 `%{"message" => …}` body) for the device `token` using
  `fcm_config` (`[service_account_json: json]`).

  The config is an argument, never an application-env read (ADR 0009 rule 1): `deliver/2` — the
  `Hamaca.Push.Delivery` callback — resolves it once at the boundary from `Hamaca.Push.config/0`,
  and tests pass their own.
  """
  @spec deliver(String.t(), map(), keyword()) ::
          :ok | {:error, {:fcm, integer()} | {:fcm_auth, term()} | term()}
  def deliver(token, payload, fcm_config) when is_list(fcm_config) do
    case Auth.fetch(fcm_config) do
      {:ok, auth} -> send_message(token, payload, auth)
      {:error, reason} -> {:error, {:fcm_auth, reason}}
    end
  end

  defp send_message(token, payload, %{access_token: access_token, project_id: project_id}) do
    case Req.post(req(access_token), url: "/v1/projects/#{project_id}/messages:send", json: payload) do
      {:ok, %{status: status}} when status in 200..299 ->
        :ok

      {:ok, %{status: status, body: body}} when status in [400, 404] ->
        maybe_prune(token, status, body)
        {:error, {:fcm, status}}

      {:ok, %{status: status, body: body}} when status in [401, 403] ->
        Logger.error("[fcm] #{status} for #{mask(token)} — dropping the access token: #{inspect(body)}")
        Auth.reset()
        {:error, {:fcm, status}}

      {:ok, %{status: status, body: body}} ->
        Logger.error("[fcm] #{status} for #{mask(token)}: #{inspect(body)}")
        {:error, {:fcm, status}}

      {:error, reason} ->
        Logger.error("[fcm] transport error for #{mask(token)}: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp req(access_token) do
    [
      base_url: "https://fcm.googleapis.com",
      retry: false,
      headers: [{"authorization", "Bearer " <> access_token}]
    ]
    |> Keyword.merge(Application.get_env(:hamaca, :fcm_req_options, []))
    |> Req.new()
  end

  # Google says the install is gone (404) or the token itself is invalid (a 400 that names it):
  # drop the row so we stop paying for it. Any other 400 is a payload bug on our side and leaves
  # the device alone.
  defp maybe_prune(token, status, body) do
    if status == 404 or dead_token?(body) do
      Logger.info("[fcm] #{status} — pruning #{mask(token)}: #{inspect(body)}")
      Push.delete_device_token(token)
    else
      Logger.error("[fcm] #{status} for #{mask(token)}: #{inspect(body)}")
      :ok
    end
  end

  defp dead_token?(%{"error" => %{} = error}) do
    unregistered? =
      error
      |> Map.get("details", [])
      |> List.wrap()
      |> Enum.any?(&match?(%{"errorCode" => "UNREGISTERED"}, &1))

    unregistered? or (is_binary(error["message"]) and error["message"] =~ ~r/registration token/i)
  end

  defp dead_token?(_body), do: false

  defp mask(token) when byte_size(token) > 8, do: String.slice(token, 0, 8) <> "…"
  defp mask(token), do: token
end
