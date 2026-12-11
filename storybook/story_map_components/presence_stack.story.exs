defmodule Storybook.StoryMapComponents.PresenceStack do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.StoryMapComponents.presence_stack/1
  def render_source, do: :function

  @dana %{actor: :human, user_id: 1, name: "Dana Kim", email: "dana.kim@acme.co", avatar_url: nil}
  @mara %{actor: :human, user_id: 2, name: "Mara Lopez", email: "mara@acme.co", avatar_url: nil}
  @jules %{actor: :human, user_id: 3, name: "Jules Reyes", email: "jules@acme.co", avatar_url: nil}
  @sam %{actor: :human, user_id: 4, name: "Sam Okafor", email: "sam@acme.co", avatar_url: nil}
  @claude %{actor: :ai, key: "ai:7", label: "Dana Kim's terminal"}
  @rin %{actor: :human, user_id: 5, name: "Rin Tanaka", email: "rin@acme.co", avatar_url: nil}

  defp crowd do
    [@dana, @mara, @jules, @sam, @rin] ++
      for i <- 6..8, do: %{actor: :human, user_id: i, name: "Person #{i}", email: "p#{i}@acme.co", avatar_url: nil}
  end

  def variations do
    [
      %Variation{
        id: :solo,
        description: "Alone on the map: renders nothing — your own avatar is noise.",
        attributes: %{people: [@dana], current_user_id: 1}
      },
      %Variation{
        id: :two_people,
        description: "You first, then the roster order.",
        attributes: %{people: [@dana, @mara], current_user_id: 1}
      },
      %Variation{
        id: :you_and_claude,
        description: "RE526: a terminal working the map — the violet Claude face, after the humans.",
        attributes: %{people: [@claude, @dana], current_user_id: 1}
      },
      %Variation{
        id: :five_people,
        description: "The cap: five faces, no chip.",
        attributes: %{people: [@dana, @mara, @jules, @sam, @rin], current_user_id: 1}
      },
      %Variation{
        id: :overflow,
        description: "Eight present: five faces and a +3 chip.",
        attributes: %{people: crowd(), current_user_id: 1}
      }
    ]
  end
end
