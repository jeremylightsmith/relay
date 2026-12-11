defmodule Hamaca.Push.Delivery.LogTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Hamaca.Push.Delivery.Log
  alias Schemas.DeviceToken

  # `config :logger, level: :warning` in :test drops this adapter's info line; raise it for this
  # module only (the same pattern as Hamaca.Billing.NotifierTest).
  setup do
    Logger.put_module_level(Log, :info)
    on_exit(fn -> Logger.delete_module_level(Log) end)
  end

  test "logs the platform and a masked token, never the full token" do
    log =
      capture_log([level: :info], fn ->
        assert :ok = Log.deliver(%DeviceToken{token: "abcdefghijk", platform: :android}, %{})
      end)

    assert log =~ "[push] → android abcdefgh…"
    refute log =~ "abcdefghijk"
  end
end
