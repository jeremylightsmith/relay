defmodule Schemas.BoardBlock do
  @moduledoc """
  A board owner's block of one person on one board (RE523): someone who posted through the public
  board and is not a member. A blocked person can't post or vote on that board, and their ideas
  leave its public board — derived at read time, so no card row changes and Unblock restores
  everything. At most one row per `(board_id, user_id)` (`board_blocks_board_user`).

  Nothing is cast: `Hamaca.Moderation.block/3` sets every field on the struct. `source_card` is
  the card the owner blocked from; it becomes `nil` if that card is deleted, and `blocked_by`
  becomes `nil` if the owner's account is.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "board_blocks" do
    belongs_to :board, Schemas.Board
    belongs_to :user, Schemas.User
    belongs_to :blocked_by, Schemas.User
    belongs_to :source_card, Schemas.Card

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
