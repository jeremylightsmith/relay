defmodule Storybook.ConnectionComponents.ClaudeCapabilities do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.ConnectionComponents.claude_capabilities/1
  def render_source, do: :function

  # RE521: what a Claude connection can and can't do, from `Hamaca.Connections.capabilities/1`.
  def variations do
    [
      %Variation{
        id: :consent,
        description: "The OAuth consent screen — can bullets, then the can't box",
        attributes: %{id: "story-consent", capabilities: Hamaca.Connections.capabilities(7)}
      },
      %Variation{
        id: :list,
        description: ~s(The Connections page's "What Claude can do" list — the can't sentence last),
        attributes: %{id: "story-list", capabilities: Hamaca.Connections.capabilities(3), variant: :list}
      }
    ]
  end
end
