defmodule HamacaWeb.StoryMapHeaderRowsHookTest do
  @moduledoc """
  RE527 — `--story-map-h1` crosses the Elixir/JS boundary: `HamacaWeb.StoryMapComponents` pins
  the step row at `top:var(--story-map-h1, 56px)`, and the `StoryMapHeaderRows` hook writes the
  measured activity-row height into it. The browser tests prove the behaviour; this pins the
  shared name and the hook's lifecycle at the source, so a rename on either side breaks CI.
  """
  use ExUnit.Case, async: true

  @hook Path.expand("../../assets/js/hooks/story_map_header_rows.js", __DIR__)

  test "the hook measures the grid's first row track into --story-map-h1" do
    src = File.read!(@hook)

    assert src =~ ~s("--story-map-h1")
    assert src =~ "ResizeObserver"
    assert src =~ "gridTemplateRows"
    assert src =~ ~s("story-map-grid")
    assert src =~ "updated()"
    assert src =~ "destroyed()"
  end

  test "the hook is registered in the bundle" do
    app = File.read!(Path.expand("../../assets/js/app.js", __DIR__))

    assert app =~ ~s(import StoryMapHeaderRows from "./hooks/story_map_header_rows")
    assert app =~ "StoryMapHeaderRows,"
  end
end
