defmodule Hamaca.Push.Delivery.Log do
  @moduledoc """
  Dev/default delivery adapter: logs the notification instead of sending it, so
  the whole trigger→recipient→dispatch pipeline is exercisable without Apple
  credentials. Platform-agnostic: logs `[push] → <platform> <masked token> <payload>`.
  """

  @behaviour Hamaca.Push.Delivery

  alias Schemas.DeviceToken

  require Logger

  @impl Hamaca.Push.Delivery
  def deliver(%DeviceToken{token: token, platform: platform}, payload) do
    Logger.info("[push] → #{platform} #{mask(token)} #{inspect(payload)}")
    :ok
  end

  defp mask(token) when byte_size(token) > 8, do: String.slice(token, 0, 8) <> "…"
  defp mask(token), do: token
end
