defmodule HamacaWeb.OAuthHTML do
  @moduledoc """
  The OAuth consent screen and its error page (`HamacaWeb.OAuthController`, RE519). The
  consent bullets come from `Hamaca.Connections.capabilities/1` and are never typed here: they
  render through the shared `HamacaWeb.ConnectionComponents.claude_capabilities/1` (RE521),
  which also provides the `client_label/1` and `cannot_parts/1` helpers the templates call.
  """
  use HamacaWeb, :html

  import HamacaWeb.ConnectionComponents

  embed_templates "oauth_html/*"

  @doc ~s(The sign-in provider as people say it: "google" → "Google".)
  @spec provider_label(String.t() | nil) :: String.t()
  def provider_label("google"), do: "Google"
  def provider_label("apple"), do: "Apple"
  def provider_label(provider) when is_binary(provider), do: String.capitalize(provider)
  def provider_label(_provider), do: ""
end
