defmodule Storybook.Components.CoreComponents.NoteViaTag do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.CoreComponents.note_via_tag/1
  def render_source, do: :function

  # RE520 — a note or activity entry a user made through Claude, after the <time> in the Notes
  # author row and after the phrase in an Activity row. A direct action (via nil) renders no tag.
  # RE529 — inside the grey `moved` pill it sits on `surface: :base_100`, a white chip.
  def variations do
    [
      %Variation{
        id: :via_claude,
        description: "A comment or card the user added by asking Claude — still theirs, so grey, never violet.",
        attributes: %{id: "note-via-tag-story-claude", via: :claude}
      },
      %Variation{
        id: :on_move_pill,
        description: "Inside the grey moved pill (moved Code → Backlog [VIA CLAUDE] · just now) — on base-100.",
        attributes: %{id: "note-via-tag-story-move-pill", via: :claude, surface: :base_100}
      }
    ]
  end
end
