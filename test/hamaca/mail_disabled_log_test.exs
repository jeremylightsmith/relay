defmodule Hamaca.MailDisabledLogTest do
  # `async: false`: config/test.exs logs warnings and up, and Erlang's primary level filters before
  # Elixir's process level — so letting `Hamaca.Mail`'s info line reach `capture_log` takes a
  # VM-wide module level. It only widens what is logged (never steers the code under test), and is
  # removed on exit.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Swoosh.TestAssertions

  alias Hamaca.Mail

  setup do
    Logger.put_module_level(Mail, :info)
    on_exit(fn -> Logger.delete_module_level(Mail) end)
  end

  test "deliver/1 only logs when no mail provider is configured" do
    Process.put(:mail_enabled, false)
    email = Swoosh.Email.new(from: Mail.noreply_sender(), to: "a@example.com", subject: "Hi", text_body: "Hello")

    log =
      capture_log([level: :info], fn ->
        assert Mail.deliver(email) == :ok
      end)

    assert_no_email_sent()
    assert log =~ "no mail provider configured"
    assert log =~ ~s(not sending "Hi" to a@example.com)
  end
end
