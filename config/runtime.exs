import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/hamaca start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :hamaca, HamacaWeb.Endpoint, server: true
end

# The web server binds PORT (default 4003) in dev and prod. In :test the
# endpoint port stays as config/test.exs sets it (4002), so the suite can run
# alongside a running dev server (on 4003) without a port clash.
if config_env() != :test do
  config :hamaca, HamacaWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4003"))]
end

# Billing emails (RE464): dev mail links point at the port the dev server actually binds. Prod
# overrides this with the public origin below.
if config_env() == :dev do
  config :hamaca, app_url: "http://localhost:#{System.get_env("PORT", "4003")}"
end

# Google OAuth credentials. Dev reads these from .envrc.local (direnv);
# prod from `fly secrets set`. Test uses static dummies from
# config/test.exs, which this must not override with nils.
if config_env() != :test do
  # App Review demo login (RE511); either unset/blank disables it. Read only via
  # Hamaca.DemoAccount.
  config :hamaca,
    demo_login: [
      email: System.get_env("DEMO_LOGIN_EMAIL"),
      password: System.get_env("DEMO_LOGIN_PASSWORD")
    ]

  # "Suggest an idea" URL (RE397); unset/blank hides it. Read only via HamacaWeb.Feedback.
  config :hamaca, feedback_url: System.get_env("RELAY_FEEDBACK_URL")

  config :hamaca,
    google_client_id: System.get_env("GOOGLE_CLIENT_ID"),
    google_ios_client_id: System.get_env("GOOGLE_IOS_CLIENT_ID")

  config :ueberauth, Ueberauth.Strategy.Google.OAuth,
    client_id: System.get_env("GOOGLE_CLIENT_ID"),
    client_secret: System.get_env("GOOGLE_CLIENT_SECRET")

  # Sign in with Apple audiences (RE106). The default lives in config/config.exs;
  # only an explicitly set APPLE_CLIENT_IDS (comma-separated) replaces it.
  if apple_client_ids = System.get_env("APPLE_CLIENT_IDS") do
    config :hamaca,
           :apple_client_ids,
           apple_client_ids |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end
end

# Billing (RE460, ADR 0012). BILLING_ENABLED=true turns it on only with both Stripe keys set,
# charging through Stripe at STRIPE_PRICE_CENTS (default: `Hamaca.Billing.price_cents/0`). Dev alone may switch it on with
# no Stripe keys, charging through the in-process Local adapter. Unset → off (self-host).
# Test configures billing in config/test.exs and turns it on per test; never here.
if config_env() != :test do
  blank? = fn value -> is_nil(value) or String.trim(value) == "" end
  stripe_secret_key = System.get_env("STRIPE_SECRET_KEY")
  stripe_webhook_secret = System.get_env("STRIPE_WEBHOOK_SECRET")

  cond do
    System.get_env("BILLING_ENABLED") != "true" ->
      :ok

    not blank?.(stripe_secret_key) and not blank?.(stripe_webhook_secret) ->
      # Only an explicit STRIPE_PRICE_CENTS is written; unset falls through to the one default
      # in `Hamaca.Billing.price_cents/0`.
      price_cents = System.get_env("STRIPE_PRICE_CENTS")

      config :hamaca,
        billing_enabled: true,
        billing_payments: Hamaca.Billing.Payments.Stripe,
        stripe_secret_key: stripe_secret_key,
        stripe_webhook_secret: stripe_webhook_secret

      if not blank?.(price_cents), do: config(:hamaca, billing_price_cents: String.to_integer(price_cents))

    config_env() == :dev ->
      config :hamaca, billing_enabled: true, billing_payments: Hamaca.Billing.Payments.Local

    true ->
      :ok
  end
end

# PHX_EXTRA_HOSTS (comma-separated, RE480): other hostnames that serve this app, e.g. the old
# domain. Their browser pages 301 to PHX_HOST (`HamacaWeb.Plugs.CanonicalHost`), and everything
# else (the API, install scripts, webhooks, OAuth, attachments, the LiveView socket) keeps
# answering. Parsed here, once, into `:hamaca, :extra_hosts`; the prod `check_origin` below uses
# the same list. Never in :test — a shell exporting it must not redirect the suite, which sets
# the list per test (default `[]` in config/config.exs). Every absolute URL the app generates
# still uses PHX_HOST.
extra_hosts =
  if config_env() == :test do
    []
  else
    "PHX_EXTRA_HOSTS"
    |> System.get_env("")
    |> String.split(",")
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

if config_env() != :test do
  config :hamaca, extra_hosts: extra_hosts
end

if config_env() == :prod do
  require Logger

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  mail_blank? = fn value -> is_nil(value) or String.trim(value) == "" end
  resend_api_key = System.get_env("RESEND_API_KEY")
  mail_from = System.get_env("MAIL_FROM")
  mail_noreply_from = System.get_env("MAIL_NOREPLY_FROM")

  # App email (RE464, RE533). Links in mail point at the public origin. Mail is sent through Resend
  # only when both RESEND_API_KEY and MAIL_FROM are set; otherwise it stays disabled and
  # `Hamaca.Mail` just logs what it would have sent. The no-reply sender is MAIL_NOREPLY_FROM,
  # falling back to MAIL_FROM so prod never sends from the `localhost` default.
  config :hamaca, app_url: "https://#{host}"

  if not mail_blank?.(resend_api_key) and not mail_blank?.(mail_from) do
    config :hamaca, Hamaca.Mailer, adapter: Swoosh.Adapters.Resend, api_key: resend_api_key

    config :hamaca,
      mail_enabled: true,
      mail_from: mail_from,
      mail_noreply_from: if(mail_blank?.(mail_noreply_from), do: mail_from, else: mail_noreply_from)
  end

  tigris_endpoint =
    URI.parse(System.get_env("AWS_ENDPOINT_URL_S3") || "https://fly.storage.tigris.dev")

  # Push (RLY-81, RE528). Prod always delivers through the per-platform Router; each
  # platform's credentials are set only when present, and a platform without them is logged,
  # not sent — a prod boot missing one provider's secrets never crashes the release and keeps
  # delivering to the other. Secrets come from `fly secrets set`. No JSON parsing here: the FCM
  # service account is decoded from base64 only, and `Hamaca.Push.Delivery.FCM.Auth` parses it.
  apns_key = System.get_env("APNS_KEY_P8")
  apns_key_id = System.get_env("APNS_KEY_ID")
  apns_team_id = System.get_env("APNS_TEAM_ID")
  apns_topic = System.get_env("APNS_TOPIC")

  apns =
    if apns_key && apns_key_id && apns_team_id && apns_topic do
      [
        key: apns_key,
        key_id: apns_key_id,
        team_id: apns_team_id,
        topic: apns_topic,
        env: System.get_env("APNS_ENV", "sandbox")
      ]
    else
      Logger.warning("[push] APNs credentials absent — iOS pushes are logged, not sent")
      []
    end

  fcm =
    case System.get_env("FCM_SERVICE_ACCOUNT_JSON_BASE64") do
      nil ->
        Logger.warning("[push] FCM credentials absent — Android pushes are logged, not sent")
        []

      encoded ->
        case Base.decode64(String.trim(encoded)) do
          {:ok, json} ->
            [service_account_json: json]

          :error ->
            Logger.warning(
              "[push] FCM_SERVICE_ACCOUNT_JSON_BASE64 is not valid base64 — Android pushes are logged, not sent"
            )

            []
        end
    end

  config :ex_aws, :s3,
    scheme: "#{tigris_endpoint.scheme}://",
    host: tigris_endpoint.host,
    region: "auto"

  config :ex_aws,
    access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
    secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
    region: "auto"

  config :hamaca, Hamaca.Push, adapter: Hamaca.Push.Delivery.Router, async: true, apns: apns, fcm: fcm

  # Sign in with Apple token revoke at account deletion (RE509). Each key is set only when its
  # env var is present; without the three secrets, deleting an Apple account fails closed
  # (`apple_revoke_failed`). APPLE_SIGNIN_CLIENT_ID is optional — it defaults to the first
  # `:apple_client_ids` entry. Secrets come from `fly secrets set`.
  for {env, key} <- [
        {"APPLE_TEAM_ID", :apple_team_id},
        {"APPLE_SIGNIN_KEY_ID", :apple_signin_key_id},
        {"APPLE_SIGNIN_PRIVATE_KEY", :apple_signin_private_key},
        {"APPLE_SIGNIN_CLIENT_ID", :apple_signin_client_id}
      ],
      value = System.get_env(env),
      value != nil do
    config :hamaca, key, value
  end

  # RLY-13: attachments go to Tigris (S3-compatible) in prod. `fly storage create`
  # provisions the bucket and sets AWS_* / BUCKET_NAME / AWS_ENDPOINT_URL_S3.
  config :hamaca, Hamaca.Attachments, storage: Hamaca.Attachments.Storage.S3

  config :hamaca, Hamaca.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  config :hamaca, HamacaWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: Enum.map([host | extra_hosts], &"//#{&1}"),
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  config :hamaca, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :hamaca, HamacaWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :hamaca, HamacaWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
