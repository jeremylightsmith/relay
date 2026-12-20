defmodule Hamaca.DemoAccountTest do
  @moduledoc "RE511: the App Review demo account — its credentials, claims and board reset."
  # Not async: `reset!/1` seeds an example copy (see `Hamaca.ExamplesTest`).
  use Hamaca.DataCase, async: false

  import Ecto.Query

  alias Hamaca.Cards
  alias Hamaca.DemoAccount
  alias Hamaca.Repo
  alias Schemas.Board
  alias Schemas.User

  describe "credentials/0 and credentials/1" do
    # Scenario 8
    test "is nil when nothing is configured (the test env)" do
      assert DemoAccount.credentials() == nil
    end

    test "an explicit :demo_login wins and returns both values as configured" do
      assert DemoAccount.credentials(%{demo_login: [email: "review@example.com", password: "correct-horse"]}) ==
               {"review@example.com", "correct-horse"}
    end

    test "any other map falls back to the app env" do
      assert DemoAccount.credentials(%{}) == nil
    end

    # Scenario 9
    test "is nil when the login is nil, or either value is blank or missing" do
      for demo_login <- [nil, [email: "  ", password: "x"], [email: "a@b.c", password: ""], [email: "a@b.c"]] do
        assert DemoAccount.credentials(%{demo_login: demo_login}) == nil, inspect(demo_login)
      end
    end
  end

  describe "valid_credentials?/3" do
    @configured {"Review@Example.com", "correct-horse"}

    # Scenario 10
    test "matches the email after normalizing both sides" do
      assert DemoAccount.valid_credentials?(" review@example.COM ", "correct-horse", @configured)
    end

    test "compares the password exactly" do
      refute DemoAccount.valid_credentials?("review@example.com", "Correct-horse", @configured)
      refute DemoAccount.valid_credentials?("review@example.com", "correct-horse ", @configured)
    end

    test "rejects another email" do
      refute DemoAccount.valid_credentials?("other@example.com", "correct-horse", @configured)
    end
  end

  # Scenario 11
  test "claims/1 builds the demo provider claims from the normalized email" do
    assert DemoAccount.claims(" Review@Example.com ") == %{
             provider: "demo",
             provider_uid: "demo:review@example.com",
             email: "review@example.com",
             name: "App Review"
           }
  end

  test "demo_template/0 is the bare-minimum template" do
    assert DemoAccount.demo_template() == "bare-minimum"
  end

  describe "reset!/1" do
    # Scenario 12
    test "creates the synthetic demo user and its Streaks board" do
      assert %{user: user, board: board} = DemoAccount.reset!("review@example.com")

      assert user.provider == User.demo_provider()
      assert user.provider_uid == "demo:review@example.com"
      assert User.synthetic?(user)
      assert user.name == "App Review"
      assert board.owner_id == user.id
    end

    test "a second run reuses the user and leaves one Streaks board" do
      %{user: %{id: user_id}} = DemoAccount.reset!("review@example.com")

      assert %{user: %{id: ^user_id}} = DemoAccount.reset!("review@example.com")
      assert Repo.aggregate(from(u in User, where: u.email == "review@example.com"), :count) == 1

      streaks = from(b in Board, where: b.owner_id == ^user_id and b.name == "Streaks (bare-minimum)")
      assert Repo.aggregate(streaks, :count) == 1
    end

    # Scenario 12a
    test "fills the demo user's Needs-you feed with ST11's question and ST9's review" do
      %{user: user} = DemoAccount.reset!("review@example.com")

      rows = Cards.needs_you_feed(user)
      refs = Enum.map(rows, & &1.card.ref_number)

      assert 11 in refs
      assert 9 in refs
      assert Enum.find(rows, &(&1.card.ref_number == 11)).question == "Should weeks start on Sunday or Monday?"
    end
  end
end
