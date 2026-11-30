defmodule Hamaca.Repo.Migrations.CreateBoardBlocks do
  @moduledoc """
  RE523 — a board owner's block of a person who posted through the public board. A person is
  blocked on a board at most once (`board_blocks_board_user`). Deleting the blocked account drops
  its blocks; deleting the owner who blocked, or the card it was blocked from, keeps the block.
  """

  use Ecto.Migration

  def change do
    create table(:board_blocks) do
      add :board_id, references(:boards, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :blocked_by_id, references(:users, on_delete: :nilify_all)
      add :source_card_id, references(:cards, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:board_blocks, [:board_id, :user_id], name: :board_blocks_board_user)
    create index(:board_blocks, [:user_id])
  end
end
