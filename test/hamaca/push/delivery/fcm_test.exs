defmodule Hamaca.Push.Delivery.FCMTest do
  # The access-token cache (`FCM.Auth`) is a process-global `:persistent_term` shared with the
  # Auth and Router tests, so this file runs synchronously and resets it around each test.
  use Hamaca.DataCase, async: false

  import ExUnit.CaptureLog
  import Hamaca.FCMFixtures

  alias Hamaca.Push
  alias Hamaca.Push.Delivery.FCM
  alias Schemas.DeviceToken

  # Error-response cases log `[fcm] ...` errors on purpose; capture them (shown only on failure).
  @moduletag :capture_log

  setup do
    FCM.Auth.reset()
    on_exit(&FCM.Auth.reset/0)
    %{fcm: fcm_config()}
  end

  defp payload(token) do
    %{
      "message" => %{
        "token" => token,
        "notification" => %{"title" => "Ready for your review", "body" => "RLY-1: A card"},
        "data" => %{"card_ref" => "RLY-1", "board_slug" => "my-board", "kind" => "in_review"},
        "android" => %{"priority" => "HIGH", "notification" => Push.android_notification()}
      }
    }
  end

  defp stub_fcm(status, body) do
    test_pid = self()

    Req.Test.stub(FCM, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:fcm_request, conn.request_path, Map.new(conn.req_headers), raw})

      conn
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(body)
    end)
  end

  defp register_android(token) do
    {:ok, _} = Push.register_device(insert(:user), token, :android)
  end

  test "posts the payload verbatim to the project's messages:send with the bearer token", %{fcm: fcm} do
    stub_auth(self(), 200, %{"access_token" => "ya29.test", "expires_in" => 3599})
    stub_fcm(200, %{"name" => "projects/hamaca-test/messages/1"})

    assert :ok = FCM.deliver("fcm-tok", payload("fcm-tok"), fcm)

    assert_received {:fcm_request, path, headers, raw}
    assert path == "/v1/projects/hamaca-test/messages:send"
    assert headers["authorization"] == "Bearer ya29.test"
    assert Jason.decode!(raw) == payload("fcm-tok")
  end

  test "a 404 UNREGISTERED prunes the device row", %{fcm: fcm} do
    register_android("fcm-gone")
    stub_auth(self())

    stub_fcm(404, %{
      "error" => %{
        "code" => 404,
        "status" => "NOT_FOUND",
        "details" => [
          %{"@type" => "type.googleapis.com/google.firebase.fcm.v1.FcmError", "errorCode" => "UNREGISTERED"}
        ]
      }
    })

    assert {:error, {:fcm, 404}} = FCM.deliver("fcm-gone", payload("fcm-gone"), fcm)
    assert Repo.aggregate(DeviceToken, :count) == 0
  end

  test "a 400 naming the registration token prunes the device row", %{fcm: fcm} do
    register_android("fcm-bad")
    stub_auth(self())

    stub_fcm(400, %{
      "error" => %{
        "status" => "INVALID_ARGUMENT",
        "message" => "The registration token is not a valid FCM registration token"
      }
    })

    assert {:error, {:fcm, 400}} = FCM.deliver("fcm-bad", payload("fcm-bad"), fcm)
    assert Repo.aggregate(DeviceToken, :count) == 0
  end

  test "a 400 for a payload bug does not prune", %{fcm: fcm} do
    register_android("fcm-keep")
    stub_auth(self())

    stub_fcm(400, %{
      "error" => %{
        "status" => "INVALID_ARGUMENT",
        "message" => "Invalid JSON payload received. Unknown name \"badge\""
      }
    })

    assert {:error, {:fcm, 400}} = FCM.deliver("fcm-keep", payload("fcm-keep"), fcm)
    assert Repo.aggregate(DeviceToken, :count) == 1
  end

  test "a 500 returns an error and does not prune", %{fcm: fcm} do
    register_android("fcm-5xx")
    stub_auth(self())
    stub_fcm(500, %{"error" => %{"status" => "INTERNAL"}})

    assert {:error, {:fcm, 500}} = FCM.deliver("fcm-5xx", payload("fcm-5xx"), fcm)
    assert Repo.aggregate(DeviceToken, :count) == 1
  end

  test "a transport error returns an error and never raises", %{fcm: fcm} do
    stub_auth(self())
    Req.Test.stub(FCM, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

    assert {:error, _reason} = FCM.deliver("fcm-x", payload("fcm-x"), fcm)
  end

  test "a 401 clears the cached access token so the next send re-mints, and does not prune", %{fcm: fcm} do
    register_android("fcm-401")
    stub_auth(self())
    stub_fcm(401, %{"error" => %{"status" => "UNAUTHENTICATED"}})

    assert {:error, {:fcm, 401}} = FCM.deliver("fcm-401", payload("fcm-401"), fcm)
    assert_received {:fcm_auth_request, _first}

    assert {:error, {:fcm, 401}} = FCM.deliver("fcm-401", payload("fcm-401"), fcm)
    assert_received {:fcm_auth_request, _second}

    assert Repo.aggregate(DeviceToken, :count) == 1
  end

  test "an auth failure is logged once per mint and never reaches FCM", %{fcm: fcm} do
    stub_auth(self(), 400, %{"error" => "invalid_grant"})
    stub_fcm(200, %{})

    log =
      capture_log(fn ->
        assert {:error, {:fcm_auth, _}} = FCM.deliver("fcm-auth", payload("fcm-auth"), fcm)
        assert {:error, {:fcm_auth, _}} = FCM.deliver("fcm-auth", payload("fcm-auth"), fcm)
      end)

    refute_received {:fcm_request, _path, _headers, _raw}

    fcm_lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ "[fcm]"))
    assert length(fcm_lines) == 2
    assert Enum.all?(fcm_lines, &(&1 =~ "auth"))
  end

  # The behaviour callback still works with no config passed: it reads the app's configured FCM
  # credentials once, at the boundary. In :test that keyword list is empty, so this proves the
  # delegation compiles and fails the way a mis-configured production would — mirroring APNS.
  test "deliver/2 delegates to deliver/3 with the application's configured credentials" do
    assert_raise KeyError, fn -> FCM.deliver(%DeviceToken{token: "t", platform: :android}, %{}) end
  end
end
