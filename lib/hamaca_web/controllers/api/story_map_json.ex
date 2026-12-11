defmodule HamacaWeb.Api.StoryMapJSON do
  @moduledoc """
  JSON for the `/api/story-map*` and `/api/cards/:ref/story-map` routes (RE526). Every key set
  here is pinned in `test/fixtures/runner_contract.json` under `"story_map"`, because
  `./hamaca map` reads them.

    * activity — `id, name, position, steps` (`steps` in position order)
    * step — `id, name, position, activity_id`
    * release — `id, name, position`
    * card — `ref, title, stage, status, activity_id, step_id, release_id, position, mapped`:
      `stage` is the stage's display name, `position` its `story_map_position`, and `mapped`
      whether it has an activity (is on the map rather than in the tray).
  """

  alias Schemas.Card

  def show(%{activities: activities, steps: steps, releases: releases, cards: cards} = assigns) do
    steps_by_activity = Enum.group_by(steps, & &1.story_activity_id)

    %{
      data: %{
        activities: Enum.map(activities, &activity_data(&1, Map.get(steps_by_activity, &1.id, []))),
        releases: Enum.map(releases, &release_data/1),
        cards: Enum.map(cards, &card_data(&1, assigns.board, assigns.stage_names)),
        unmapped_count: assigns.unmapped_count
      }
    }
  end

  def activity(%{activity: activity, steps: steps}), do: %{data: activity_data(activity, steps)}
  def step(%{step: step}), do: %{data: step_data(step)}
  def release(%{release: release}), do: %{data: release_data(release)}
  def card(%{card: card, board: board, stage_names: stage_names}), do: %{data: card_data(card, board, stage_names)}

  defp activity_data(activity, steps) do
    %{id: activity.id, name: activity.name, position: activity.position, steps: Enum.map(steps, &step_data/1)}
  end

  defp step_data(step), do: %{id: step.id, name: step.name, position: step.position, activity_id: step.story_activity_id}

  defp release_data(release), do: %{id: release.id, name: release.name, position: release.position}

  defp card_data(card, board, stage_names) do
    %{
      ref: Card.ref(board, card),
      title: card.title,
      stage: Map.get(stage_names, card.stage_id),
      status: to_string(card.status),
      activity_id: card.story_activity_id,
      step_id: card.story_step_id,
      release_id: card.release_id,
      position: card.story_map_position,
      mapped: not is_nil(card.story_activity_id)
    }
  end
end
