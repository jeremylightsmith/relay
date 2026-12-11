defmodule Schemas.DeviceTokenTest do
  use Hamaca.DataCase, async: true

  alias Schemas.DeviceToken

  describe "platforms/0" do
    test "is the one list of push platforms" do
      assert DeviceToken.platforms() == [:ios, :android]
    end
  end

  describe "cast_platform/1" do
    test "defaults a missing platform to :ios (old iOS builds send none)" do
      assert DeviceToken.cast_platform(nil) == {:ok, :ios}
    end

    test "casts the supported wire names" do
      assert DeviceToken.cast_platform("ios") == {:ok, :ios}
      assert DeviceToken.cast_platform("android") == {:ok, :android}
    end

    test "accepts the platform atoms" do
      assert DeviceToken.cast_platform(:android) == {:ok, :android}
    end

    test "rejects an unsupported or blank platform" do
      assert DeviceToken.cast_platform("windows") == :error
      assert DeviceToken.cast_platform("") == :error
    end
  end
end
