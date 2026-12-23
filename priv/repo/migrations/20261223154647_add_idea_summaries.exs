defmodule Hamaca.Repo.Migrations.AddIdeaSummaries do
  use Ecto.Migration

  # RE533 — the daily email summary of new public-board ideas.
  #
  # `board_members.idea_summary_email` is each member's own switch for that email, on by default
  # (the default covers existing rows). Written only through Hamaca.Boards.set_idea_summary_email/3.
  #
  # One `idea_summaries` row per summary sent: the row is inserted (`on_conflict: :nothing`) before
  # the email goes out, and the unique index on (board, user, summary_date) is what guarantees each
  # member gets at most one summary per board per day.
  def change do
    alter table(:board_members) do
      add :idea_summary_email, :boolean, null: false, default: true
    end

    create table(:idea_summaries) do
      add :board_id, references(:boards, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :summary_date, :date, null: false
      add :idea_count, :integer, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:idea_summaries, [:board_id, :user_id, :summary_date],
             name: :idea_summaries_once
           )
  end
end
