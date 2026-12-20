defmodule Hamaca.DemoAccount do
  @moduledoc """
  The App Review demo account (RE511): one env-allowlisted email + password that signs in
  through the native app and lands on a populated, private copy of the Streaks
  (bare-minimum) example board.

  The credentials come from `DEMO_LOGIN_EMAIL` / `DEMO_LOGIN_PASSWORD`, written by
  `config/runtime.exs` to `:hamaca, :demo_login` as `[email: ..., password: ...]`. Either one
  unset or blank means the demo login is disabled (`credentials/0` is nil). There is no
  password column — the password is a long random secret held only in Fly secrets and App
  Store Connect, compared in constant time (`valid_credentials?/3`).

  This module is the **only** reader of `:hamaca, :demo_login`, the ONE builder of the demo
  provider claims (`claims/1`), and the ONE place the demo board's template is named
  (`demo_template/0`). `reset!/1` upserts the synthetic `Schemas.User.demo_provider/0` user
  and rebuilds its board with `Hamaca.Examples.seed_copy!/2`; it runs from
  `mix hamaca.demo_account` and `Hamaca.Release.demo_account/0` before each submission.

  `credentials/1` exists for ADR 0009 rule 1 (`docs/adr/0009-test-isolation.md`): the app env
  is a boot-time-only read that no test mutates — the rule's sanctioned exception — so tests
  never `Application.put_env/3` it. Instead a caller's assigns may carry an explicit
  `:demo_login` key, which wins over the app env (even when `nil`).
  """

  use Boundary, deps: [Hamaca.Accounts, Hamaca.Examples, Schemas]

  alias Hamaca.Accounts
  alias Hamaca.Examples
  alias Schemas.Board
  alias Schemas.User

  @demo_template "bare-minimum"
  @demo_name "App Review"

  @doc "The configured `{email, password}`, or `nil` when either is unset or blank."
  @spec credentials() :: {email :: String.t(), password :: String.t()} | nil
  def credentials, do: normalize(Application.get_env(:hamaca, :demo_login))

  @doc """
  The demo credentials for an assigns map (a `conn.assigns`): an explicit `:demo_login` key
  wins, even when `nil`; otherwise falls back to `credentials/0`.
  """
  @spec credentials(map()) :: {String.t(), String.t()} | nil
  def credentials(%{demo_login: demo_login}), do: normalize(demo_login)
  def credentials(assigns) when is_map(assigns), do: credentials()

  @doc """
  True iff `email` and `password` match the `configured` pair. The email is compared
  normalized (`Schemas.User.normalize_email/1`) on both sides, the password exactly. Both
  comparisons always run, in constant time, so a mismatch leaks neither which field was wrong
  nor how much of it matched.
  """
  @spec valid_credentials?(email :: String.t(), password :: String.t(), {String.t(), String.t()}) :: boolean()
  def valid_credentials?(email, password, {configured_email, configured_password})
      when is_binary(email) and is_binary(password) do
    email_ok? = Plug.Crypto.secure_compare(User.normalize_email(email), User.normalize_email(configured_email))
    password_ok? = Plug.Crypto.secure_compare(password, configured_password)
    email_ok? and password_ok?
  end

  @doc "The demo provider claims for `email` — the input to `Hamaca.Accounts.upsert_user_from_provider/2`."
  @spec claims(email :: String.t()) :: %{
          provider: String.t(),
          provider_uid: String.t(),
          email: String.t(),
          name: String.t()
        }
  def claims(email) when is_binary(email) do
    normalized = User.normalize_email(email)
    %{provider: User.demo_provider(), provider_uid: "demo:" <> normalized, email: normalized, name: @demo_name}
  end

  @doc "The template of the demo user's board — the ONE place it is named."
  @spec demo_template() :: String.t()
  def demo_template, do: @demo_template

  @doc """
  Upserts the demo user for `email` and rebuilds its private Streaks board, discarding any
  approvals or answers a previous reviewer made. Idempotent: the same user, one board.
  """
  @spec reset!(email :: String.t()) :: %{user: User.t(), board: Board.t()}
  def reset!(email) when is_binary(email) do
    {:ok, user} = Accounts.upsert_user_from_provider(claims(email), [])
    %{user: user, board: Examples.seed_copy!(user, @demo_template)}
  end

  defp normalize(demo_login) when is_list(demo_login) do
    email = demo_login[:email]
    password = demo_login[:password]
    if present?(email) and present?(password), do: {email, password}
  end

  defp normalize(_demo_login), do: nil

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
