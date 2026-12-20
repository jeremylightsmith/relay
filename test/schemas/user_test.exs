defmodule Schemas.UserTest do
  use ExUnit.Case, async: true

  alias Schemas.User

  describe "synthetic accounts (RE475)" do
    test "synthetic_providers/0 is the one list of dev, seed and demo providers" do
      assert User.synthetic_providers() == ["dev", "seed", "demo"]
    end

    test "demo_provider/0 is the App Review demo account's provider (RE511)" do
      assert User.demo_provider() == "demo"
      assert User.synthetic?(%User{provider: "demo"})
    end

    test "synthetic?/1 is true only for a synthetic provider" do
      assert User.synthetic?(%User{provider: "dev"})
      refute User.synthetic?(%User{provider: "google"})
      refute User.synthetic?(%User{provider: nil})
    end
  end
end
