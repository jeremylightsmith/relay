defmodule Schemas.IdeaSummary do
  @moduledoc """
  One daily idea-summary email sent to a board member (RE533), recorded before it is sent.

  The unique index `idea_summaries_once` on `(board_id, user_id, summary_date)` is what makes each
  member get at most one summary per board per day: `Hamaca.IdeaSummaries.notify_due/1` inserts the
  row with `on_conflict: :nothing` and only sends when that insert created it. `idea_count` is how
  many ideas the email listed.

  `board_id` and `user_id` are set programmatically on the struct, never cast from input.
  """

  use Ecto.Schema

  schema "idea_summaries" do
    field :summary_date, :date
    field :idea_count, :integer

    belongs_to :board, Schemas.Board
    belongs_to :user, Schemas.User

    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}
end
