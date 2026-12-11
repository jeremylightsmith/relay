defmodule Schemas.DeviceToken do
  @moduledoc """
  One registered push device (RLY-81). `token` is the provider's device token —
  the APNs device token (a hex string) for `:ios`, the FCM registration token
  for `:android` (RE528). It is **unique across the table**, because it
  identifies a device + app install rather than a user — registration upserts on
  it so a device that re-registers after an account switch re-points to the new
  user instead of duplicating.

  `platform` is one of `platforms/0`, the one list of push platforms; input is
  cast through `cast_platform/1`, where a missing platform means `:ios` (iOS
  builds that predate Android send none). `Hamaca.Push` builds each device's
  payload by its platform. `user_id` is set programmatically, never cast from
  input.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @platforms [:ios, :android]

  @doc "The push platforms a device can register for — the one copy of this list."
  @spec platforms() :: [:ios | :android]
  def platforms, do: @platforms

  @doc """
  Casts a request's `platform` to one of `platforms/0`. `nil` is `{:ok, :ios}` (old iOS builds
  send no platform); a supported wire name or atom is `{:ok, atom}`; anything else is `:error`.
  """
  @spec cast_platform(nil | String.t() | atom()) :: {:ok, :ios | :android} | :error
  def cast_platform(nil), do: {:ok, :ios}
  def cast_platform(platform) when platform in @platforms, do: {:ok, platform}

  def cast_platform(platform) when is_binary(platform) do
    case Enum.find(@platforms, &(Atom.to_string(&1) == platform)) do
      nil -> :error
      atom -> {:ok, atom}
    end
  end

  def cast_platform(_platform), do: :error

  schema "device_tokens" do
    field :token, :string
    field :platform, Ecto.Enum, values: @platforms, default: :ios
    field :last_registered_at, :utc_datetime

    belongs_to :user, Schemas.User

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for a programmatically-built device token: `:token`, `:platform`
  and `:last_registered_at` are cast; `user_id` must already be set on the
  struct.
  """
  def changeset(device_token, attrs) do
    device_token
    |> cast(attrs, [:token, :platform, :last_registered_at])
    |> validate_required([:token, :platform, :last_registered_at])
    |> validate_length(:token, min: 1, max: 200)
    |> unique_constraint(:token)
    |> foreign_key_constraint(:user_id)
  end
end
