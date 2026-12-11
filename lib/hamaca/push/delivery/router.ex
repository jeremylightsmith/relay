defmodule Hamaca.Push.Delivery.Router do
  @moduledoc """
  Production's single delivery adapter (RE528): routes each device to its platform's
  transport. `:ios` goes to `Hamaca.Push.Delivery.APNS`, `:android` to
  `Hamaca.Push.Delivery.FCM`. A platform whose credentials are absent (`config.apns` or
  `config.fcm` is `[]`) goes to `Hamaca.Push.Delivery.Log` instead, so a prod boot missing one
  provider's secrets still delivers to the other and never crashes.

  The payload is already shaped for the device's platform by `Hamaca.Push`; the router only
  picks the transport.
  """

  @behaviour Hamaca.Push.Delivery

  alias Hamaca.Push
  alias Hamaca.Push.Delivery.APNS
  alias Hamaca.Push.Delivery.FCM
  alias Hamaca.Push.Delivery.Log
  alias Schemas.DeviceToken

  @impl Hamaca.Push.Delivery
  def deliver(%DeviceToken{} = device, payload), do: deliver(device, payload, Push.config())

  @doc """
  Delivers `payload` to `device` through its platform's transport, using the credentials in
  `config` (a `Hamaca.Push.config/0` map — passed in, never read here, per ADR 0009 rule 1).
  """
  @spec deliver(DeviceToken.t(), map(), map()) :: :ok | {:error, term()}
  def deliver(%DeviceToken{platform: :ios, token: token}, payload, %{apns: [_ | _] = apns}),
    do: APNS.deliver(token, payload, apns)

  def deliver(%DeviceToken{platform: :android, token: token}, payload, %{fcm: [_ | _] = fcm}),
    do: FCM.deliver(token, payload, fcm)

  def deliver(%DeviceToken{} = device, payload, _config), do: Log.deliver(device, payload)
end
