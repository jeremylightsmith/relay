defmodule Storybook.Components.CoreComponents.NoteViaTag do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.CoreComponents.note_via_tag/1
  def render_source, do: :function

  # RE520 — a note or activity entry a user made through Claude, after the <time> in the Notes
  # author row and after the phrase in an Activity row. A direct action (via nil) renders no tag.
  def variations do
    [
      %Variation{
        id: :via_claude,
        description: "A comment or card the user added by asking Claude — still theirs, so grey, never violet.",
        attributes: %{id: "note-via-tag-story-claude", via: :claude}
      }
    ]
  end
end
