defmodule Hamaca.MailTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Swoosh.TestAssertions

  alias Hamaca.Mail

  describe "sender/1" do
    test "splits a display name from the address" do
      assert Mail.sender("Hamaca <no-reply@hamaca.app>") == {"Hamaca", "no-reply@hamaca.app"}
    end

    test "takes a bare address as the address with no name" do
      assert Mail.sender(" no-reply@hamaca.app ") == {"", "no-reply@hamaca.app"}
    end
  end

  describe "noreply_sender/0" do
    test "parses the :mail_noreply_from override" do
      Process.put(:mail_noreply_from, "Relay <bot@relay.example>")

      assert Mail.noreply_sender() == {"Relay", "bot@relay.example"}
    end

    test "defaults to the config/config.exs no-reply address" do
      assert Mail.noreply_sender() == {"Hamaca", "no-reply@localhost"}
    end
  end

  describe "deliver/1" do
    test "sends the email through the mailer when mail is enabled" do
      # Swoosh refuses an email with no sender (`{:error, :from_not_set}`).
      email = Swoosh.Email.new(from: Mail.noreply_sender(), to: "a@example.com", subject: "Hi", text_body: "Hello")

      assert Mail.deliver(email) == :ok

      assert_email_sent(subject: "Hi", to: "a@example.com")
    end
  end

  describe "dispatch/1" do
    test "never raises into the caller" do
      log =
        capture_log(fn ->
          assert Mail.dispatch(fn -> raise "boom" end) == :ok
        end)

      assert log =~ "boom"
    end

    test "runs the function inline in test" do
      test_pid = self()

      assert Mail.dispatch(fn -> send(test_pid, :ran) end) == :ok
      assert_received :ran
    end
  end
end
