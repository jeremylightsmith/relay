defmodule Hamaca.Push.Delivery do
  @moduledoc """
  The push-delivery seam (RLY-81). Adapters turn a `{%Schemas.DeviceToken{}, payload}`
  pair into an actual notification. `Hamaca.Push` builds the payload for the device's
  `platform` (RE528) — APNs-shaped for `:ios`, an FCM HTTP v1 `%{"message" => …}` body for
  `:android` — so an adapter is a dumb transport that never reshapes it. Chosen by
  `config :hamaca, Hamaca.Push, adapter: <module>`:

    * `Hamaca.Push.Delivery.Log`  — dev default; logs, no network.
    * `Hamaca.Push.Delivery.Test` — test default; messages the caller.
    * `Hamaca.Push.Delivery.Router` — prod; routes each device by platform: `:ios` to
      `APNS`, `:android` to `FCM`, and a platform without credentials to `Log`.
    * `Hamaca.Push.Delivery.APNS` — a real token-based APNs send (iOS), behind the Router.
    * `Hamaca.Push.Delivery.FCM`  — a real FCM HTTP v1 send (Android), behind the Router.

  Delivery is fire-and-forget from the caller's perspective: `Hamaca.Push`
  ignores the return value beyond logging, so an adapter error can never fail
  the status change that triggered it.
  """

  @callback deliver(device :: Schemas.DeviceToken.t(), payload :: map()) :: :ok | {:error, term()}
end
