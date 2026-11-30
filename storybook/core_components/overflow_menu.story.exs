defmodule Storybook.Components.CoreComponents.OverflowMenu do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.CoreComponents.overflow_menu/1
  def render_source, do: :function

  # The ⋯ menu on a public-board idea (RE510, card mockup "Public board — ⋯ Report…", state 1).
  # Focus the button to open it.
  def variations do
    [
      %Variation{
        id: :report_idea,
        description: "A public idea's ⋯ menu with its one Report item",
        attributes: %{id: "story-overflow-menu"},
        slots: [
          """
          <li><button type="button" role="menuitem" class="gap-2"><span aria-hidden="true">⚑</span>Report this idea</button></li>
          """
        ]
      },
      %Variation{
        id: :owner_idea,
        description: "The board owner's ⋯ on a stranger's idea (RE523, state 5): Hide, Report, Block",
        attributes: %{id: "story-overflow-menu-owner"},
        slots: [
          """
          <li><button type="button" role="menuitem" class="gap-2"><span aria-hidden="true">◌</span>Hide from public board</button></li>
          <li><button type="button" role="menuitem" class="gap-2"><span aria-hidden="true">⚑</span>Report this idea</button></li>
          <li class="mt-1 border-t border-base-300 pt-1"><button type="button" role="menuitem" class="gap-2 text-warning"><span aria-hidden="true">⊘</span>Block Dana V.</button></li>
          """
        ]
      }
    ]
  end
end
