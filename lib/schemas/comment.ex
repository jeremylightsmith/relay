defmodule Schemas.Comment do
  @moduledoc """
  A comment on a card, authored by an actor: a user (`actor_type: :user`
  + `user_id`) or the single Hamaca AI agent (`actor_type: :agent`, no
  `user_id` — renders as "Hamaca AI"). Only `body` is user input;
  `card_id`, `actor_type`, `user_id`, and `kind` are set programmatically,
  never cast from input.

  RE427 — a note may carry up to `max_images/0` images (`has_many :images`, ordered by the
  attachment's `position`); a note with images may have a blank body.

  RE428 — `origin` (one of `origins/0`, or nil) and `origin_question` record where an image
  note came from: an answer to question N (`:answer` + `origin_question: N`) or a rejection
  (`:rejection`, no question). Both are programmatic, never cast.

  RE358 — `:steer` is a note a human wrote to steer an in-flight agent node. `guidance_kinds/0`
  names the kinds a **user** comment may carry and still reach the agent as live guidance.
  `delivered_execution_id` is a steer's receipt: the node execution whose agent job was claimed
  carrying it (set by `Hamaca.Runs` at claim time, first delivery wins). Only a `:steer` comment
  ever has it set; programmatic, never cast.

  RE510 — `hidden_at` / `hidden_reason` hide the comment for everyone once it is moderated;
  programmatic (`Hamaca.Moderation`), never cast.

  RE520 — `via` (one of `Schemas.Activity.vias/0`, or nil) marks a comment a user posted through
  Claude (the MCP server); nil for a direct one. Set from the actor by `Hamaca.Activity`, never
  cast.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @max_images 6
  @origins [:answer, :rejection]
  @guidance_kinds [:comment, :changes_requested, :steer]

  schema "comments" do
    field :actor_type, Ecto.Enum, values: [:user, :agent]
    field :body, :string
    field :kind, Ecto.Enum, values: [:comment, :question, :changes_requested, :steer], default: :comment
    field :origin, Ecto.Enum, values: @origins
    field :origin_question, :integer
    # RE510 — hidden for everyone (one of Schemas.ContentReport.hidden_reasons/0). Never cast —
    # written only by Hamaca.Moderation.
    field :hidden_at, :utc_datetime
    field :hidden_reason, Ecto.Enum, values: Schemas.ContentReport.hidden_reasons()
    # RE520 — nil for a direct comment. Never cast — set from the actor by Hamaca.Activity.
    field :via, Ecto.Enum, values: Schemas.Activity.vias()

    belongs_to :card, Schemas.Card
    belongs_to :user, Schemas.User
    belongs_to :delivered_execution, Schemas.NodeExecution

    has_many :images, Schemas.Attachment, foreign_key: :comment_id, preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end

  @doc "The most images one note may carry (RE427)."
  @spec max_images() :: pos_integer()
  def max_images, do: @max_images

  @doc "Where an image note may come from (RE428): an answer to a question, or a rejection."
  @spec origins() :: [:answer | :rejection]
  def origins, do: @origins

  @doc """
  The kinds a **user** comment may carry and still count as live guidance for the agent working
  the card (RE358): plain comments, rejection notes and steers — never a `:question`. This is
  the guidance filter's one definition; `Hamaca.Runs.guidance_for/2` reads it.
  """
  @spec guidance_kinds() :: [:comment | :changes_requested | :steer]
  def guidance_kinds, do: @guidance_kinds

  @doc """
  Validates a comment whose actor fields are already set on the struct;
  only `:body` is cast from input. `image_count` (RE427) is how many images the note
  carries: with at least one the body may be blank, and more than `max_images/0` is an
  error on `:images`.
  """
  def changeset(comment, attrs, image_count \\ 0) do
    comment
    |> cast(attrs, [:body])
    |> validate_required(required_fields(image_count))
    |> validate_image_count(image_count)
    |> default_blank_body(image_count)
    |> validate_actor_user()
    |> validate_origin_question()
    |> foreign_key_constraint(:card_id)
    |> foreign_key_constraint(:user_id)
  end

  defp required_fields(0), do: [:card_id, :actor_type, :body]
  defp required_fields(_image_count), do: [:card_id, :actor_type]

  defp validate_image_count(changeset, image_count) when image_count > @max_images,
    do: add_error(changeset, :images, "can carry at most #{@max_images} images")

  defp validate_image_count(changeset, _image_count), do: changeset

  # An image-only note has no text, but `comments.body` is NOT NULL: store it as "".
  defp default_blank_body(changeset, 0), do: changeset

  defp default_blank_body(changeset, _image_count) do
    if get_field(changeset, :body), do: changeset, else: put_change(changeset, :body, "")
  end

  # Only an answer note names its question (1-based); every other note names none.
  defp validate_origin_question(changeset) do
    case {get_field(changeset, :origin), get_field(changeset, :origin_question)} do
      {:answer, question} when is_integer(question) and question >= 1 -> changeset
      {:answer, _question} -> add_error(changeset, :origin_question, "must be a question number of 1 or more")
      {_origin, nil} -> changeset
      {_origin, _question} -> add_error(changeset, :origin_question, "must be empty unless the note is from an answer")
    end
  end

  defp validate_actor_user(changeset) do
    case {get_field(changeset, :actor_type), get_field(changeset, :user_id)} do
      {:user, nil} -> add_error(changeset, :user_id, "can't be blank")
      {:agent, user_id} when not is_nil(user_id) -> add_error(changeset, :user_id, "must be empty for the AI agent")
      _other -> changeset
    end
  end
end
