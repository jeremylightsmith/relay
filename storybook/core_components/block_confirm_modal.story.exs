defmodule Storybook.Components.CoreComponents.BlockConfirmModal do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.CoreComponents.block_confirm_modal/1
  def render_source, do: :function

  # The board owner's Block confirmation (RE523, card mockup "Card drawer — comment Report, owner
  # Block, Blocked user attribution", state 3), shared by the public board and the card drawer.
  def variations do
    [
      %Variation{
        id: :default,
        description: "Blocking a public-board poster from the board",
        attributes: %{name: "Dana V.", board_name: "Acme Roadmap"}
      },
      %Variation{
        id: :email_named,
        description: "A poster with no name is named by their email",
        attributes: %{name: "qx_9921@example.com", board_name: "Acme Roadmap"}
      }
    ]
  end
end
