defmodule Hamaca.Push.Delivery.RouterTest do
  # Routes through FCM, whose access-token cache (`FCM.Auth`) is a process-global
  # `:persistent_term` shared with the FCM and Auth tests, so this file runs synchronously.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Hamaca.FCMFixtures

  alias Hamaca.Push
  alias Hamaca.Push.Delivery.APNS
  alias Hamaca.Push.Delivery.FCM
  alias Hamaca.Push.Delivery.Log
  alias Hamaca.Push.Delivery.Router
  alias Schemas.DeviceToken

  @apns_payload %{
    "aps" => %{"alert" => %{"title" => "Ready for your review", "body" => "RLY-1: A card"}, "badge" => 1},
    "card_ref" => "RLY-1",
    "board_slug" => "my-board",
    "kind" => "in_review"
  }

  setup do
    APNS.JWT.reset()
    FCM.Auth.reset()

    on_exit(fn ->
      APNS.JWT.reset()
      FCM.Auth.reset()
    end)

    key = :public_key.generate_key({:namedCurve, :secp256r1})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])

    apns = [key: pem, key_id: "ABC1234567", team_id: "TEAM123456", topic: "com.relay.mobile", env: "sandbox"]

    test_pid = self()
    stub_auth(test_pid)

    Req.Test.stub(APNS, fn conn ->
      send(test_pid, {:apns, conn.request_path})
      Plug.Conn.send_resp(conn, 200, "")
    end)

    Req.Test.stub(FCM, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:fcm, Jason.decode!(raw)})
      Req.Test.json(conn, %{"name" => "projects/hamaca-test/messages/1"})
    end)

    %{apns: apns, fcm: fcm_config()}
  end

  # A Task-1-shaped FCM v1 body: the shade notification comes from `Push.android_notification/0`.
  defp fcm_payload(token) do
    %{
      "message" => %{
        "token" => token,
        "notification" => %{"title" => "Ready for your review", "body" => "RLY-1: A card"},
        "data" => %{"card_ref" => "RLY-1", "board_slug" => "my-board", "kind" => "in_review"},
        "android" => %{"priority" => "HIGH", "notification" => Push.android_notification()}
      }
    }
  end

  test "routes :android to FCM and :ios to APNs", %{apns: apns, fcm: fcm} do
    config = %{apns: apns, fcm: fcm}

    assert :ok = Router.deliver(%DeviceToken{token: "fcm-r", platform: :android}, fcm_payload("fcm-r"), config)

    assert_received {:fcm, body}
    assert body["message"]["android"]["notification"]["icon"] == "ic_stat_hamaca"
    assert body["message"]["android"]["notification"]["color"] == "#1A6EFF"
    refute_received {:apns, _path}

    assert :ok = Router.deliver(%DeviceToken{token: "tok-r", platform: :ios}, @apns_payload, config)

    assert_received {:apns, "/3/device/tok-r"}
    refute_received {:fcm, _body}
  end

  describe "a platform without credentials falls back to the Log adapter" do
    # `config :logger, level: :warning` in :test drops the Log adapter's info line; raise it here.
    setup do
      Logger.put_module_level(Log, :info)
      on_exit(fn -> Logger.delete_module_level(Log) end)
    end

    test "an :android device when fcm is []", %{apns: apns} do
      log =
        capture_log([level: :info], fn ->
          assert :ok =
                   Router.deliver(
                     %DeviceToken{token: "fcm-log", platform: :android},
                     fcm_payload("fcm-log"),
                     %{apns: apns, fcm: []}
                   )
        end)

      assert log =~ "[push] → android"
      refute_received {:fcm, _body}
      refute_received {:fcm_auth_request, _form}
      refute_received {:apns, _path}
    end

    test "an :ios device when apns is []", %{fcm: fcm} do
      log =
        capture_log([level: :info], fn ->
          assert :ok =
                   Router.deliver(%DeviceToken{token: "tok-log", platform: :ios}, @apns_payload, %{apns: [], fcm: fcm})
        end)

      assert log =~ "[push] → ios"
      refute_received {:apns, _path}
      refute_received {:fcm, _body}
      refute_received {:fcm_auth_request, _form}
    end
  end
end
