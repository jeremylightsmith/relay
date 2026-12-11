defmodule Hamaca.FCMFixtures do
  @moduledoc """
  RE528 test fixtures for FCM HTTP v1 delivery: a throwaway Firebase service account (an RSA
  key wrapped in the JSON shape Google issues) and the test-local `fcm` config built around it,
  plus `Req.Test` stubs for the OAuth token grant. Shared by the `Hamaca.Push.Delivery.FCM`,
  `FCM.Auth` and `Router` tests, so no real Google contact happens in the suite. Boundary checks
  are off — test-only support.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  @key_cache {__MODULE__, :private_key_pem}

  @project_id "hamaca-test"
  @client_email "firebase-adminsdk@hamaca-test.iam.gserviceaccount.com"
  @private_key_id "test-private-key-id"
  @token_uri "https://oauth2.googleapis.com/token"

  def project_id, do: @project_id
  def client_email, do: @client_email
  def private_key_id, do: @private_key_id
  def token_uri, do: @token_uri

  @doc """
  An RSA-2048 private key in PEM form. Generated once per test run and cached in
  `:persistent_term` — RSA generation is slow. The cache is write-once and every test gets the
  identical key, so it is not test-varying global state in ADR 0009's sense.
  """
  @spec private_key_pem() :: String.t()
  def private_key_pem do
    case :persistent_term.get(@key_cache, nil) do
      nil ->
        key = :public_key.generate_key({:rsa, 2048, 65_537})
        pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)])
        :persistent_term.put(@key_cache, pem)
        pem

      pem ->
        pem
    end
  end

  @doc "The test service account, as the decoded JSON map Google hands out."
  @spec service_account() :: map()
  def service_account do
    %{
      "type" => "service_account",
      "project_id" => @project_id,
      "private_key_id" => @private_key_id,
      "private_key" => private_key_pem(),
      "client_email" => @client_email,
      "token_uri" => @token_uri
    }
  end

  @doc "The test-local `fcm` config passed to `deliver/3` / `Auth.fetch/1` (ADR 0009 rule 1)."
  @spec fcm_config() :: keyword()
  def fcm_config, do: [service_account_json: Jason.encode!(service_account())]

  @doc """
  Stubs the OAuth token grant to answer `status` with `body`, sending
  `{:fcm_auth_request, form_params}` to `test_pid` on every request.
  """
  @spec stub_auth(pid(), non_neg_integer(), map()) :: :ok
  def stub_auth(test_pid, status \\ 200, body \\ %{"access_token" => "ya29.test", "expires_in" => 3599}) do
    Req.Test.stub(Hamaca.Push.Delivery.FCM.Auth, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:fcm_auth_request, URI.decode_query(raw)})

      conn
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(body)
    end)
  end
end
