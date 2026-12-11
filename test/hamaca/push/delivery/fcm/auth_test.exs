defmodule Hamaca.Push.Delivery.FCM.AuthTest do
  # The access-token cache is a process-global `:persistent_term` shared with the FCM and Router
  # tests, so every file that touches it runs synchronously and resets it around each test.
  use ExUnit.Case, async: false

  import Hamaca.FCMFixtures

  alias Hamaca.Push.Delivery.FCM.Auth

  # Auth-failure cases log `[fcm] ...` errors on purpose; capture them (shown only on failure).
  @moduletag :capture_log

  setup do
    Auth.reset()
    on_exit(&Auth.reset/0)
    %{fcm: fcm_config()}
  end

  defp decode_segment(segment), do: segment |> Base.url_decode64!(padding: false) |> Jason.decode!()

  test "mints once and reuses the cached access token", %{fcm: fcm} do
    stub_auth(self(), 200, %{"access_token" => "ya29.a", "expires_in" => 3600})

    assert {:ok, %{access_token: "ya29.a", project_id: "hamaca-test"}} = Auth.fetch(fcm)
    assert {:ok, %{access_token: "ya29.a", project_id: "hamaca-test"}} = Auth.fetch(fcm)

    assert_received {:fcm_auth_request, _form}
    refute_received {:fcm_auth_request, _form}
  end

  test "posts a jwt-bearer grant carrying an RS256 assertion signed by the service account", %{fcm: fcm} do
    stub_auth(self(), 200, %{"access_token" => "ya29.a", "expires_in" => 3600})

    assert {:ok, _token} = Auth.fetch(fcm)
    assert_received {:fcm_auth_request, form}

    assert form["grant_type"] == "urn:ietf:params:oauth:grant-type:jwt-bearer"

    [header, claims, _sig] = String.split(form["assertion"], ".")
    header = decode_segment(header)
    claims = decode_segment(claims)

    assert header["alg"] == "RS256"
    assert header["typ"] == "JWT"
    assert header["kid"] == private_key_id()

    assert claims["iss"] == client_email()
    assert claims["scope"] == "https://www.googleapis.com/auth/firebase.messaging"
    assert claims["aud"] == token_uri()
    assert claims["exp"] - claims["iat"] == 3600

    jwk = JOSE.JWK.from_pem(private_key_pem())
    assert {true, _jwt, _jws} = JOSE.JWT.verify_strict(jwk, ["RS256"], form["assertion"])
  end

  test "re-mints a token that expires inside the five-minute refresh margin", %{fcm: fcm} do
    stub_auth(self(), 200, %{"access_token" => "ya29.short", "expires_in" => 200})

    assert {:ok, %{access_token: "ya29.short"}} = Auth.fetch(fcm)
    assert {:ok, %{access_token: "ya29.short"}} = Auth.fetch(fcm)

    assert_received {:fcm_auth_request, _first}
    assert_received {:fcm_auth_request, _second}
  end

  test "a service account that is not JSON is an error, with no HTTP request" do
    stub_auth(self())

    assert {:error, _reason} = Auth.fetch(service_account_json: "not json")
    refute_received {:fcm_auth_request, _form}
  end
end
