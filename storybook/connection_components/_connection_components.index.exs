defmodule Storybook.ConnectionComponents do
  @moduledoc false
  use PhoenixStorybook.Index

  def folder_open?, do: true

  def entry("claude_capabilities"), do: [icon: {:fa, "list-check", :thin}]
end
