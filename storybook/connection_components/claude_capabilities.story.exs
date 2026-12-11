defmodule Storybook.ConnectionComponents.ClaudeCapabilities do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.ConnectionComponents.claude_capabilities/1
  def render_source, do: :function

  # RE521: what a Claude connection can do, from `Hamaca.Connections.capabilities/2` — RE529 added
  # approve/reject, answer and move and dropped the can't box.
  def variations do
    [
      %Variation{
        id: :consent,
        description: "The OAuth consent screen — the six can bullets, each with its icon",
        attributes: %{id: "story-consent", capabilities: Hamaca.Connections.capabilities(7)}
      },
      %Variation{
        id: :list,
        description: ~s(The Connections page's "What Claude can do" list — six check-circle bullets),
        attributes: %{id: "story-list", capabilities: Hamaca.Connections.capabilities(3, :connections), variant: :list}
      }
    ]
  end
end
