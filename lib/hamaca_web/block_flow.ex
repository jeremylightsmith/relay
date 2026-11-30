defmodule HamacaWeb.BlockFlow do
  @moduledoc """
  The board owner's Block confirmation (RE523), shared by `HamacaWeb.PublicBoardLive` (an idea's ⋯)
  and the card drawer in `HamacaWeb.BoardLive`. Both LiveViews handle the same events
  (`"confirm_block"`, `"cancel_block"`, `"block_poster"`) and render `block_confirm_modal/1` from
  the one assign this module owns:

    * `block_target` — `%{card_id, name}` while the confirmation is open, else `nil`

  The caller authorizes the card (the viewer owns the board and the card's poster is blockable)
  before `open/2`; `Hamaca.Moderation.block/3` re-checks on confirm.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Phoenix.LiveView.Socket
  alias Schemas.User

  @type target :: %{card_id: integer(), name: String.t()}

  @doc "Assigns the flow's initial state: no confirmation open."
  @spec init(Socket.t()) :: Socket.t()
  def init(%Socket{} = socket), do: close(socket)

  @doc "Opens the confirmation for an already-authorized card and its poster's name."
  @spec open(Socket.t(), target()) :: Socket.t()
  def open(%Socket{} = socket, %{card_id: card_id, name: name} = target) when is_integer(card_id) and is_binary(name) do
    assign(socket, :block_target, target)
  end

  @doc "Closes the confirmation."
  @spec close(Socket.t()) :: Socket.t()
  def close(%Socket{} = socket), do: assign(socket, :block_target, nil)

  @doc """
  How a poster is named — the ONE rule for the Block item, the confirmation title, "Also block",
  the owner's "posted by" line and the drawer line: the name, or the email when the name is nil
  or blank. Takes any user-shaped map, since the drawer also renders plain maps (Storybook).
  """
  @spec poster_name(User.t() | %{name: String.t() | nil, email: String.t()}) :: String.t()
  def poster_name(%{name: name, email: email}) do
    if is_binary(name) and String.trim(name) != "", do: name, else: email
  end
end
