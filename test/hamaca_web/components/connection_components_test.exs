defmodule HamacaWeb.ConnectionComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Hamaca.Connections
  alias HamacaWeb.ConnectionComponents

  @can_seven [
    "Read all 7 of your boards: cards, comments and who has the baton. Boards you join later are included too.",
    "Add cards after asking you which board and stage",
    "Comment on cards"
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

  defp text(doc, selector), do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> squish()

  defp texts(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.map(&(&1 |> LazyHTML.text() |> squish()))

  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()

  describe "claude_capabilities/1 — :consent (default)" do
    test "1. the consent list, its three can bullets, and the cannot box after the list" do
      doc = capabilities(id: "consent", capabilities: Connections.capabilities(7))

      assert classes(doc, "#consent-capabilities") == ~w(mt-2 space-y-2.5 text-sm)
      assert count(doc, "#consent-capabilities li.claude-can") == 3
      assert texts(doc, "#consent-capabilities li.claude-can") == @can_seven
      # RE520: each bullet's icon, chosen here in the web layer so Tailwind (which scans only
      # lib/hamaca_web) generates the hero-* class — a domain-typed class renders blank.
      assert doc
             |> LazyHTML.query("#consent-capabilities li.claude-can > span[class*=hero-]")
             |> LazyHTML.attribute("class")
             |> Enum.map(&(&1 |> String.split() |> hd())) ==
               ["hero-eye", "hero-plus-circle", "hero-chat-bubble-left"]

      assert count(doc, "div#consent-cannot") == 1
      assert count(doc, "#consent-capabilities #consent-cannot") == 0

      assert classes(doc, "#consent-cannot") ==
               ~w(mt-3 flex items-start gap-2.5 rounded-box border border-base-300 p-3 text-xs text-base-content/65)

      assert text(doc, "#consent-cannot .font-medium") == "can't"
    end
  end

  describe "claude_capabilities/1 — :list" do
    test "2. the Connections list: check-circle bullets and a plain cannot item last" do
      doc = capabilities(id: "connections", capabilities: Connections.capabilities(7), variant: :list)

      assert classes(doc, "#connections-capabilities") == ~w(mt-3 space-y-2 text-sm)
      assert count(doc, "#connections-capabilities li.claude-can") == 3
      assert count(doc, "#connections-capabilities li.claude-can .hero-check-circle.text-success") == 3
      assert texts(doc, "#connections-capabilities li.claude-can") == @can_seven

      assert count(doc, "#connections-capabilities li#connections-cannot") == 1
      assert classes(doc, "#connections-cannot") == ~w(flex items-start gap-2 text-base-content/65)
      assert count(doc, "#connections-cannot .hero-no-symbol") == 1

      assert text(doc, "#connections-cannot") ==
               "Claude can't approve, reject, answer questions or move cards. Those stay with you in Hamaca."

      assert count(doc, "#connections-cannot .font-medium") == 0

      assert doc |> LazyHTML.query("#connections-capabilities > li") |> Enum.at(-1) |> LazyHTML.attribute("id") == [
               "connections-cannot"
             ]
    end
  end

  describe "claude_capabilities/1 — every can item renders" do
    test "3. two hand-built bullets render in order in both variants" do
      caps = %{
        can: [%{key: :read, title: "A", detail: " one"}, %{key: :comment, title: "B", detail: " two"}],
        cannot: "Claude can't X."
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

  describe "cannot_parts/1" do
    test "5. splits around the first \"can't\", or returns the whole sentence" do
      assert ConnectionComponents.cannot_parts("Claude can't approve.") == {"Claude ", "can't", " approve."}
      assert ConnectionComponents.cannot_parts("No contraction here") == {"No contraction here", nil, ""}
    end
  end
end
