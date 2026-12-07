defmodule HamacaWeb.ConnectionComponents do
  @moduledoc """
  RE521 — what a Claude connection can and can't do, shared by the OAuth consent screen
  (`HamacaWeb.OAuthHTML`) and the Connections page.

    * `claude_capabilities/1` — the can bullets and the can't sentence from
      `Hamaca.Connections.capabilities/1`, rendered as the consent screen's list (`:consent`)
      or the Connections page's "What Claude can do" list (`:list`). No copy is typed here.
    * `client_label/1` and `cannot_parts/1` — the two small helpers both screens use.
  """
  use HamacaWeb, :html

  attr :id, :string,
    required: true,
    doc: ~s(the id prefix: the list is "<id>-capabilities", the can't element "<id>-cannot")

  attr :capabilities, :map,
    required: true,
    doc: "`Hamaca.Connections.capabilities/1`'s map — its `can` and `cannot` render here"

  attr :variant, :atom,
    values: [:consent, :list],
    default: :consent,
    doc: "`:consent` for the consent screen, `:list` for the Connections page"

  def claude_capabilities(%{variant: :consent} = assigns) do
    assigns = assign(assigns, :cannot_parts, cannot_parts(assigns.capabilities.cannot))

    ~H"""
    <ul id={"#{@id}-capabilities"} class="mt-2 space-y-2.5 text-sm">
      <li :for={item <- @capabilities.can} class="claude-can flex items-start gap-2.5">
        <.icon name={capability_icon(item.key)} class="size-4 mt-0.5 shrink-0 text-base-content/65" />
        <span><span class="font-medium">{item.title}</span>{item.detail}</span>
      </li>
    </ul>
    <% {before, emphasis, rest} = @cannot_parts %>
    <div
      id={"#{@id}-cannot"}
      class="mt-3 flex items-start gap-2.5 rounded-box border border-base-300 p-3 text-xs text-base-content/65"
    >
      <.icon name="hero-no-symbol" class="size-4 shrink-0" />
      <span>
        {before}<span :if={emphasis} class="font-medium text-base-content">{emphasis}</span>{rest}
      </span>
    </div>
    """
  end

  def claude_capabilities(%{variant: :list} = assigns) do
    ~H"""
    <ul id={"#{@id}-capabilities"} class="mt-3 space-y-2 text-sm">
      <li :for={item <- @capabilities.can} class="claude-can flex items-start gap-2">
        <.icon name="hero-check-circle" class="size-4 mt-0.5 shrink-0 text-success" />
        <span><span class="font-medium">{item.title}</span>{item.detail}</span>
      </li>
      <li id={"#{@id}-cannot"} class="flex items-start gap-2 text-base-content/65">
        <.icon name="hero-no-symbol" class="size-4 mt-0.5 shrink-0" />
        <span>{@capabilities.cannot}</span>
      </li>
    </ul>
    """
  end

  # Each can bullet's consent icon, by the domain's capability key. The hero-* literals must live
  # under lib/hamaca_web: Tailwind's heroicons plugin only generates the classes it finds there.
  defp capability_icon(:read), do: "hero-eye"
  defp capability_icon(:add_cards), do: "hero-plus-circle"
  defp capability_icon(:comment), do: "hero-chat-bubble-left"

  @doc "The client's self-declared name, or a neutral stand-in when it gave none."
  @spec client_label(String.t() | nil) :: String.t()
  def client_label(name) when is_binary(name) do
    if String.trim(name) == "", do: "An application", else: name
  end

  def client_label(_name), do: "An application"

  @doc "Splits the `cannot` sentence around its first \"can't\", so the template can emphasise it."
  @spec cannot_parts(String.t()) :: {String.t(), String.t() | nil, String.t()}
  def cannot_parts(sentence) do
    case String.split(sentence, "can't", parts: 2) do
      [before, rest] -> {before, "can't", rest}
      [whole] -> {whole, nil, ""}
    end
  end
end
