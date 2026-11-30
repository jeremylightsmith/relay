defmodule HamacaWeb.BlockFlowTest do
  use ExUnit.Case, async: true

  alias HamacaWeb.BlockFlow
  alias Phoenix.LiveView.Socket
  alias Schemas.User

  defp socket, do: %Socket{assigns: %{__changed__: %{}}}

  describe "init/1, open/2, close/1" do
    test "the target starts nil, opens to the given map and closes back to nil" do
      socket = BlockFlow.init(socket())
      assert socket.assigns.block_target == nil

      opened = BlockFlow.open(socket, %{card_id: 3, name: "Dana V."})
      assert opened.assigns.block_target == %{card_id: 3, name: "Dana V."}

      assert BlockFlow.close(opened).assigns.block_target == nil
    end
  end

  describe "poster_name/1" do
    test "is the name when set" do
      assert BlockFlow.poster_name(%User{name: "Dana V.", email: "dana@example.com"}) == "Dana V."
    end

    test "falls back to the email when the name is nil or blank" do
      assert BlockFlow.poster_name(%User{name: nil, email: "qx_9921@example.com"}) == "qx_9921@example.com"
      assert BlockFlow.poster_name(%User{name: "  ", email: "qx_9921@example.com"}) == "qx_9921@example.com"
    end
  end
end
