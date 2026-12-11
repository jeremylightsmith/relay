defmodule Hamaca.Push.AndroidResourcesTest do
  # Pins the server's FCM `android.notification` block (Push.android_notification/0) to the
  # resources the Android app actually ships (RE528): a literal the app doesn't declare makes
  # Android fall back to a default icon/colour or drop the channel silently.
  use ExUnit.Case, async: true

  alias Hamaca.Push

  @android "flutter/android/app/src/main"
  @res Path.join(@android, "res")
  @densities [mdpi: 24, hdpi: 36, xhdpi: 48, xxhdpi: 72, xxxhdpi: 96]
  # PNG colour type 6 = truecolour with alpha.
  @rgba 6

  describe "ic_stat_hamaca drawables" do
    for {density, size} <- @densities do
      test "drawable-#{density} is a #{size}px RGBA PNG" do
        path =
          Path.join([@res, "drawable-#{unquote(density)}", "#{Push.android_notification()["icon"]}.png"])

        assert File.exists?(path), "missing #{path}"

        <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _len::32, "IHDR", width::32, height::32, _depth::8, color_type::8,
          _rest::binary>> = File.read!(path)

        assert {width, height} == {unquote(size), unquote(size)}
        assert color_type == @rgba
      end
    end
  end

  describe "notification wiring" do
    setup do
      %{
        manifest: File.read!(Path.join(@android, "AndroidManifest.xml")),
        notification: Push.android_notification()
      }
    end

    test "the manifest makes ic_stat_hamaca the FCM default icon", %{manifest: manifest, notification: n} do
      assert meta_data(manifest, "com.google.firebase.messaging.default_notification_icon") ==
               {"android:resource", "@drawable/#{n["icon"]}"}
    end

    test "the manifest makes hamaca_blue the FCM default colour", %{manifest: manifest} do
      assert meta_data(manifest, "com.google.firebase.messaging.default_notification_color") ==
               {"android:resource", "@color/hamaca_blue"}
    end

    test "the manifest's default channel is the server's channel", %{manifest: manifest, notification: n} do
      assert meta_data(manifest, "com.google.firebase.messaging.default_notification_channel_id") ==
               {"android:value", n["channel_id"]}
    end

    test "the manifest declares POST_NOTIFICATIONS", %{manifest: manifest} do
      assert manifest =~ ~s(<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>)
    end

    test "hamaca_blue is the server's notification colour", %{notification: n} do
      colors = File.read!(Path.join([@res, "values", "colors.xml"]))

      assert [_, hex] = Regex.run(~r|<color name="hamaca_blue">\s*(#[0-9A-Fa-f]{6})\s*</color>|, colors)
      assert String.upcase(hex) == String.upcase(n["color"])
    end

    test "PushNotifications.kt spells the server's channel id", %{notification: n} do
      kotlin = File.read!(Path.join([@android, "kotlin/app/hamaca/hamaca/PushNotifications.kt"]))

      assert kotlin =~ ~s(CHANNEL_ID = "#{n["channel_id"]}")
    end
  end

  # The value attribute of the `<meta-data android:name="name" …/>` element, as
  # `{attribute, value}`, or nil when there is no such element.
  defp meta_data(manifest, name) do
    with [element] <- Regex.run(~r|<meta-data\s[^>]*android:name="#{Regex.escape(name)}"[^>]*/>|s, manifest),
         [_, attr, value] <- Regex.run(~r/(android:(?:resource|value))="([^"]*)"/, element) do
      {attr, value}
    end
  end
end
