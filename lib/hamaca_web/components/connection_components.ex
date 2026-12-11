defmodule HamacaWeb.ConnectionComponents do
  @moduledoc """
  RE521 — what a Claude connection can do, shared by the OAuth consent screen
  (`HamacaWeb.OAuthHTML`) and the Connections page.

    * `claude_capabilities/1` — the can bullets from `Hamaca.Connections.capabilities/2`,
      rendered as the consent screen's list (`:consent`) or the Connections page's "What Claude
      can do" list (`:list`). No copy is typed here. (RE529 dropped the can't sentence: a
      connection can now approve, reject, answer and move.)
    * `client_label/1` — the small helper both screens use.
  """
  use HamacaWeb, :html

  attr :id, :string,
    required: true,
    doc: ~s(the id prefix: the list is "<id>-capabilities")

  attr :capabilities, :map,
    required: true,
    doc: "`Hamaca.Connections.capabilities/2`'s map — its `can` renders here"

  attr :variant, :atom,
    values: [:consent, :list],
    default: :consent,
    doc: "`:consent` for the consent screen, `:list` for the Connections page"

  def claude_capabilities(%{variant: :consent} = assigns) do
    ~H"""
    <ul id={"#{@id}-capabilities"} class="mt-2 space-y-2.5 text-sm">
      <li :for={item <- @capabilities.can} class="claude-can flex items-start gap-2.5">
        <.icon name={capability_icon(item.key)} class="size-4 mt-0.5 shrink-0 text-base-content/65" />
        <span><span class="font-medium">{item.title}</span>{item.detail}</span>
      </li>
    </ul>
    """
  end

  def claude_capabilities(%{variant: :list} = assigns) do
    ~H"""
    <ul id={"#{@id}-capabilities"} class="mt-3 space-y-2 text-sm">
      <li :for={item <- @capabilities.can} class="claude-can flex items-start gap-2">
        <.icon name="hero-check-circle" class="size-4 mt-0.5 shrink-0 text-success" />
        <span><span class="font-medium">{item.title}</span>{item.detail}</span>
      </li>
    </ul>
    """
  end

  # Each can bullet's consent icon, by the domain's capability key. The hero-* literals must live
  # under lib/hamaca_web: Tailwind's heroicons plugin only generates the classes it finds there.
  defp capability_icon(:read), do: "hero-eye"
  defp capability_icon(:add_cards), do: "hero-plus-circle"
  defp capability_icon(:comment), do: "hero-chat-bubble-left"
  defp capability_icon(:approve_reject), do: "hero-check-badge"
  defp capability_icon(:answer), do: "hero-question-mark-circle"
  defp capability_icon(:move), do: "hero-arrows-right-left"

  @doc "The client's self-declared name, or a neutral stand-in when it gave none."
  @spec client_label(String.t() | nil) :: String.t()
  def client_label(name) when is_binary(name) do
    if String.trim(name) == "", do: "An application", else: name
  end

  def client_label(_name), do: "An application"
end
