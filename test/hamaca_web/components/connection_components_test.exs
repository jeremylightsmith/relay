defmodule HamacaWeb.ConnectionComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Connections
  alias HamacaWeb.ConnectionComponents

  @can_seven_boards [
    "Read all 7 of your boards: cards, comments and who has the baton. Boards you join later are included too.",
    "Add cards after asking you which board and stage",
    "Comment on cards",
    "Approve or reject cards that are waiting on your review. Claude shows you the card and asks before it rejects.",
    "Answer a card's questions and hand the baton back to the agent",
    "Move cards between stages, after asking you. Never while an agent is working the card."
  ]

  defp capabilities(attrs) do
    (&ConnectionComponents.claude_capabilities/1)
    |> render_component(attrs)
    |> LazyHTML.from_fragment()
  end

  defp classes(doc, selector) do
    [class] = doc |> LazyHTML.query(selector) |> LazyHTML.attribute("class")
    String.split(class)
  end

  defp squish(text), do: text |> String.split() |> Enum.join(" ")

  defp texts(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.map(&(&1 |> LazyHTML.text() |> squish()))

  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()

  describe "claude_capabilities/1 — :consent (default)" do
    # RE529 task 4, scenario 8
    test "1. the consent list: six can bullets with their icons, and no can't box" do
      doc = capabilities(id: "consent", capabilities: Connections.capabilities(7))

      assert classes(doc, "#consent-capabilities") == ~w(mt-2 space-y-2.5 text-sm)
      assert count(doc, "#consent-capabilities li.claude-can") == 6
      assert texts(doc, "#consent-capabilities li.claude-can") == @can_seven_boards

      assert doc |> LazyHTML.query("#consent-capabilities li.claude-can") |> LazyHTML.attribute("class") |> Enum.uniq() ==
               ["claude-can flex items-start gap-2.5"]

      # RE520: each bullet's icon, chosen here in the web layer so Tailwind (which scans only
      # lib/hamaca_web) generates the hero-* class — a domain-typed class renders blank.
      icons = LazyHTML.query(doc, "#consent-capabilities li.claude-can > span[class*=hero-]")

      assert icons |> LazyHTML.attribute("class") |> Enum.map(&(&1 |> String.split() |> hd())) ==
               [
                 "hero-eye",
                 "hero-plus-circle",
                 "hero-chat-bubble-left",
                 "hero-check-badge",
                 "hero-question-mark-circle",
                 "hero-arrows-right-left"
               ]

      assert icons |> LazyHTML.attribute("class") |> Enum.map(&(&1 |> String.split() |> tl())) |> Enum.uniq() ==
               [~w(size-4 mt-0.5 shrink-0 text-base-content/65)]

      assert count(doc, "#consent-cannot") == 0
    end
  end

  describe "claude_capabilities/1 — :list" do
    # RE529 task 4, scenario 8
    test "2. the Connections list: six check-circle bullets and no cannot item" do
      doc = capabilities(id: "connections", capabilities: Connections.capabilities(7), variant: :list)

      assert classes(doc, "#connections-capabilities") == ~w(mt-3 space-y-2 text-sm)
      assert count(doc, "#connections-capabilities li.claude-can") == 6
      assert count(doc, "#connections-capabilities li.claude-can .hero-check-circle.text-success") == 6
      assert count(doc, "#connections-capabilities > li") == 6
      assert texts(doc, "#connections-capabilities li.claude-can") == @can_seven_boards
      assert count(doc, "#connections-cannot") == 0
    end
  end

  describe "claude_capabilities/1 — every can item renders" do
    test "3. two hand-built bullets render in order in both variants" do
      caps = %{
        can: [%{key: :read, title: "A", detail: " one"}, %{key: :comment, title: "B", detail: " two"}],
        recorded: "R"
      }

      for variant <- [:consent, :list] do
        doc = capabilities(id: "x", capabilities: caps, variant: variant)

        assert count(doc, "#x-capabilities li.claude-can") == 2
        assert texts(doc, "#x-capabilities li.claude-can") == ["A one", "B two"]
      end
    end
  end

  describe "client_label/1" do
    test "4. the client's name, or \"An application\" when blank, nil or not a string" do
      assert ConnectionComponents.client_label("claude.ai") == "claude.ai"
      assert ConnectionComponents.client_label("   ") == "An application"
      assert ConnectionComponents.client_label(nil) == "An application"
      assert ConnectionComponents.client_label(42) == "An application"
    end
  end
end
