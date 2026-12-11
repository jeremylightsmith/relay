defmodule Hamaca.Push.Delivery.FCM.Auth do
  @moduledoc """
  The FCM HTTP v1 **OAuth2 access token** (RE528), minted from the Firebase service account
  with the JWT-bearer grant — what Goth would do, in one Req call and no new dependency.

  The service account arrives as its raw JSON (`fcm_config[:service_account_json]`) and is
  parsed here with `Jason`, lazily, so `config/runtime.exs` never parses it. Its
  `private_key` signs an RS256 assertion
  `{iss: client_email, scope: firebase.messaging, aud: token_uri, iat, exp: iat + 3600}`
  (header `kid: private_key_id`), POSTed form-encoded to `token_uri`.

  Google's tokens live an hour. The cache is `:persistent_term` — written about once an hour,
  read on every push — holding `{access_token, project_id, expires_at}`, reused while more
  than five minutes remain. `Hamaca.Push.Delivery.FCM` calls `reset/0` when FCM answers 401/403,
  so a revoked token is re-minted on the next send.

  A failed grant is logged here, once per mint attempt, and returned as `{:error, reason}`;
  the caller does not log it again. The service-account JSON and the access token are never
  logged.
  """

  require Logger

  @key {__MODULE__, :token}
  @scope "https://www.googleapis.com/auth/firebase.messaging"
  @grant_type "urn:ietf:params:oauth:grant-type:jwt-bearer"
  @default_token_uri "https://oauth2.googleapis.com/token"
  @assertion_ttl_seconds 3600
  @refresh_margin_seconds 300
  @service_account_fields ~w(project_id client_email private_key private_key_id)

  @doc """
  The current access token and project id for `fcm_config` (`[service_account_json: json]`),
  minting a fresh token when the cache is empty or within five minutes of expiry.

  Raises `KeyError` when `fcm_config` has no `:service_account_json` (a mis-configured
  caller); every other failure is `{:error, reason}`.
  """
  @spec fetch(keyword()) :: {:ok, %{access_token: String.t(), project_id: String.t()}} | {:error, term()}
  def fetch(fcm_config) do
    json = Keyword.fetch!(fcm_config, :service_account_json)
    now = System.system_time(:second)

    case :persistent_term.get(@key, nil) do
      {access_token, project_id, expires_at} when expires_at - now > @refresh_margin_seconds ->
        {:ok, %{access_token: access_token, project_id: project_id}}

      _stale_or_missing ->
        mint(json, now)
    end
  end

  @doc "Drops the cached token — forces the next `fetch/1` to re-mint. Used on 401/403 and by tests."
  @spec reset() :: :ok
  def reset do
    :persistent_term.erase(@key)
    :ok
  end

  defp mint(json, now) do
    with {:ok, account} <- parse(json),
         {:ok, assertion} <- sign(account, now),
         {:ok, access_token, expires_in} <- grant(account, assertion) do
      :persistent_term.put(@key, {access_token, account["project_id"], now + expires_in})
      {:ok, %{access_token: access_token, project_id: account["project_id"]}}
    else
      {:error, reason} = error ->
        Logger.error("[fcm] auth error minting an access token: #{inspect(reason)}")
        error
    end
  end

  defp parse(json) do
    case Jason.decode(json) do
      {:ok, %{} = account} ->
        case Enum.reject(@service_account_fields, &is_binary(account[&1])) do
          [] -> {:ok, Map.put_new(account, "token_uri", @default_token_uri)}
          missing -> {:error, {:service_account_missing, missing}}
        end

      _not_an_object ->
        {:error, :service_account_not_json}
    end
  end

  defp sign(account, now) do
    case JOSE.JWK.from_pem(account["private_key"]) do
      %JOSE.JWK{} = jwk ->
        jws = %{"alg" => "RS256", "typ" => "JWT", "kid" => account["private_key_id"]}

        claims = %{
          "iss" => account["client_email"],
          "scope" => @scope,
          "aud" => account["token_uri"],
          "iat" => now,
          "exp" => now + @assertion_ttl_seconds
        }

        {_meta, jwt} = jwk |> JOSE.JWT.sign(jws, claims) |> JOSE.JWS.compact()
        {:ok, jwt}

      _unreadable ->
        {:error, :service_account_bad_private_key}
    end
  end

  defp grant(account, assertion) do
    [url: account["token_uri"], form: [grant_type: @grant_type, assertion: assertion], retry: false]
    |> Req.post(Application.get_env(:hamaca, :fcm_auth_req_options, []))
    |> case do
      {:ok, %{status: 200, body: %{"access_token" => token, "expires_in" => expires_in}}}
      when is_binary(token) and is_integer(expires_in) ->
        {:ok, token, expires_in}

      {:ok, %{status: status, body: body}} ->
        {:error, {:token_grant, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
