defmodule Mix.Tasks.Hamaca.DemoAccount do
  @shortdoc "Create or reset the App Review demo account and its Streaks board (RE511)"

  @moduledoc """
  Upserts the App Review demo user (`Hamaca.DemoAccount.reset!/1`) and rebuilds its private
  copy of the Streaks (bare-minimum) example board, discarding whatever the previous reviewer
  approved or answered. Prints `user <email>` and `board <name> (<slug>)`. Idempotent: rerun it
  before each App Store submission and the user still owns exactly one Streaks board.

      mix hamaca.demo_account [--email review@example.com]

  Without `--email`, the configured `DEMO_LOGIN_EMAIL` is used — only when
  `DEMO_LOGIN_PASSWORD` is set too. On Fly, use `Hamaca.Release.demo_account/0` over
  `bin/relay rpc` instead.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  @impl Mix.Task
  def run(args) do
    {opts, _rest} = OptionParser.parse!(args, strict: [email: :string])

    Mix.Task.run("app.start")
    email = opts[:email] || configured_email()
    %{user: user, board: board} = Hamaca.DemoAccount.reset!(email)

    Mix.shell().info("user #{user.email}")
    Mix.shell().info("board #{board.name} (#{board.slug})")
  end

  defp configured_email do
    case Hamaca.DemoAccount.credentials() do
      {email, _password} -> email
      nil -> Mix.raise("--email <email> is required (or set DEMO_LOGIN_EMAIL and DEMO_LOGIN_PASSWORD)")
    end
  end
end
