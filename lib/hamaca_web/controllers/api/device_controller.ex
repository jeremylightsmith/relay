defmodule HamacaWeb.Api.DeviceController do
  @moduledoc """
  Device registration for push (RLY-81). Called natively by the Flutter shell
  (not through the embedded webview) under the `/api/all` scope, authenticated
  by the F2 native session cookie.

  `POST` takes `{"token": String, "platform"?: "ios" | "android"}` (RE528). The
  platform is cast through `Schemas.DeviceToken.cast_platform/1`: a missing one
  means `"ios"` (iOS builds that predate Android send none), and an unsupported
  one is a 422 `{"error": "unsupported platform"}`. A missing or blank token is
  a 400.
  """

  use HamacaWeb, :controller

  alias Hamaca.Push
  alias Schemas.DeviceToken

  def create(conn, %{"token" => token} = params) when is_binary(token) do
    with {:ok, platform} <- DeviceToken.cast_platform(params["platform"]),
         {:ok, _device} <- Push.register_device(conn.assigns.current_scope.user, token, platform) do
      conn |> put_status(:created) |> json(%{ok: true})
    else
      :error ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: "unsupported platform"})

      {:error, %Ecto.Changeset{}} ->
        conn |> put_status(:bad_request) |> json(%{error: "invalid device token"})
    end
  end

  def create(conn, _params) do
    conn |> put_status(:bad_request) |> json(%{error: "token is required"})
  end

  def delete(conn, %{"token" => token}) do
    :ok = Push.unregister_device(conn.assigns.current_scope.user, token)
    send_resp(conn, :no_content, "")
  end
end
