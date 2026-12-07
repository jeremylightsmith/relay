defmodule Hamaca.Repo.Migrations.AddViaToCommentsAndActivities do
  use Ecto.Migration

  # RE520 — the channel a user's action came through: "claude" when written via the MCP
  # server, null for a direct action (every existing row, the web composer, /api/all, the
  # board-key API, the agent). The closed set is Schemas.Activity.vias/0; both columns are
  # written only by Hamaca.Activity from the actor, never cast from input.
  def change do
    alter table(:comments) do
      add :via, :string
    end

    alter table(:activities) do
      add :via, :string
    end
  end
end
