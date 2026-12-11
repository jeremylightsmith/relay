defmodule Hamaca.Push do
  @moduledoc """
  Push notifications (RLY-81, brief §06): the reason Hamaca is on the phone.

  Owns registered devices (`Schemas.DeviceToken`), the recipient fan-out, the
  per-platform payloads, and the delivery adapter seam (`Hamaca.Push.Delivery`). A member who
  muted a board (RE406, `Membership.muted`) gets no alert push for it but still gets the
  browser broadcast.

  **Payloads are built per device, by platform (RE528).** The adapter is handed the whole
  `%Schemas.DeviceToken{}` and a payload already shaped for it: the APNs payload for `:ios`,
  an FCM HTTP v1 `%{"message" => …}` body for `:android` (every `data` value a string, the
  shade icon/tint/channel from `android_notification/0`). Badge-only pushes go to `:ios`
  devices only — Android has no app-icon badge to keep fresh — and that filter lives here, not
  in an adapter.

  **`Push` does not count the app-icon badge.** Every entry point that builds an APNs
  payload takes a required `badge_fun: (User.t() -> non_neg_integer())` option and stamps
  `badge_fun.(recipient)` as `aps.badge`, per recipient, after commit. `Hamaca.Cards` passes
  `&Hamaca.Cards.needs_you_badge_count/1`, the one badge definition (RE496). A missing
  `badge_fun` raises `KeyError` in the caller's process, before dispatch, so it is never
  swallowed. `badge_changed/2` sends the silent, badge-only push that keeps the number fresh
  when it drops.

  **Depends on `Hamaca.Members`/`Hamaca.Repo`, never on `Hamaca.Cards`** — `Cards`
  calls `Push` from `set_status/3`, so a back-dependency would be a boundary
  cycle.
  """

  use Boundary, deps: [Hamaca.Members, Hamaca.Repo, Schemas]

  import Ecto.Query

  alias Hamaca.Members
  alias Hamaca.Repo
  alias Schemas.Board
  alias Schemas.Card
  alias Schemas.DeviceToken
  alias Schemas.Membership
  alias Schemas.User

  require Logger

  # The alert sound, by filename. It must ship in the iOS app bundle (the Runner
  # target's Copy Bundle Resources); otherwise iOS plays the default sound.
  @sound "keys_jingle.caf"

  @doc "The notification sound file every push names (bundled in the iOS app)."
  def sound, do: @sound

  @doc "The web-playable copy of the same sound, served by `Plug.Static` (RE399)."
  def web_sound_path, do: "/sounds/keys_jingle.mp3"

  @notification_statuses Card.awaiting_human_statuses()

  @doc """
  The push-worthy card statuses: entering one of these notifies the board's humans (the device push
  and the browser). This *is*
  `Schemas.Card.awaiting_human_statuses/0` — the push policy reuses the awaiting-human set — and
  the web layer's toast templates iterate over it.
  """
  def notification_statuses, do: @notification_statuses

  @android_notification %{"icon" => "ic_stat_hamaca", "color" => "#1A6EFF", "channel_id" => "needs_you"}

  @doc """
  The `android.notification` block of every FCM alert (RE528): the white `ic_stat_hamaca`
  shade icon, tinted brand blue, posted on the `needs_you` channel. The one server spelling of
  these literals; the Android app declares the matching drawable, color and channel.
  """
  def android_notification, do: @android_notification

  @pubsub Hamaca.PubSub

  @doc """
  The per-user browser-notification topic (RE399): every push-worthy event is broadcast
  here as `{:browser_notification, message/2}` to each recipient, device token or not.
  The only place the topic string is spelled.
  """
  def user_topic(user_id) when is_integer(user_id), do: "user:#{user_id}:notify"

  @doc "Subscribes the calling process to `user`'s browser-notification topic."
  def subscribe_user(%User{id: user_id}), do: subscribe_user(user_id)
  def subscribe_user(user_id) when is_integer(user_id), do: Phoenix.PubSub.subscribe(@pubsub, user_topic(user_id))

  @doc """
  Registers `token` as a push device for `user`, upserting on the token: a
  device that re-registers (including after an account switch) re-points to
  `user` and re-stamps `last_registered_at` rather than duplicating.
  """
  def register_device(user, token, platform \\ :ios)

  def register_device(%User{} = user, token, platform) when is_binary(token) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    %DeviceToken{user_id: user.id}
    |> DeviceToken.changeset(%{token: token, platform: platform, last_registered_at: now})
    |> Repo.insert(
      conflict_target: :token,
      on_conflict: [set: [user_id: user.id, platform: platform, last_registered_at: now, updated_at: now]]
    )
  end

  @doc """
  Removes `user`'s registration of `token` (sign-out cleanup). Idempotent, and
  scoped to `user` so one account can never unregister another's device.
  """
  def unregister_device(%User{id: user_id}, token) when is_binary(token) do
    Repo.delete_all(from d in DeviceToken, where: d.user_id == ^user_id and d.token == ^token)
    :ok
  end

  @doc """
  Deletes `token`'s registration regardless of owner. For delivery adapters
  pruning a device Apple reported as gone (410 Unregistered / 400
  BadDeviceToken), where there is no user in hand. Idempotent.
  """
  def delete_device_token(token) when is_binary(token) do
    Repo.delete_all(from d in DeviceToken, where: d.token == ^token)
    :ok
  end

  @doc """
  The push configuration, read once here at the boundary (ADR 0009 rule 1): `Application` env is
  what `config/*.exs` and `config/runtime.exs` set at boot, and nothing mutates it at runtime. A
  caller that needs different config passes it explicitly rather than writing it back into the
  application environment.
  """
  def config do
    env = Application.get_env(:hamaca, __MODULE__, [])

    %{
      adapter: Keyword.get(env, :adapter, Hamaca.Push.Delivery.Log),
      async: Keyword.get(env, :async, true),
      task_supervisor: Keyword.get(env, :task_supervisor, Hamaca.Push.TaskSupervisor),
      apns: Keyword.get(env, :apns, []),
      fcm: Keyword.get(env, :fcm, [])
    }
  end

  @doc """
  The push trigger: `card` just **entered** `from_status → card.status`, performed
  by `actor`. Notifies every resolved human member of the card's board except the
  actor, one push per registered device, each stamped with `badge_fun.(recipient)` as the
  badge.

  `opts[:badge_fun]` is **required** in every clause, the non-push-status one included: it is
  fetched in the caller's process before dispatch, so a missing one raises `KeyError` here
  rather than being logged and swallowed by the dispatched task.

  A member who muted the board (RE406, `Membership.muted`) still gets the browser
  broadcast but no device push (APNs or FCM) for it.

  **Fire-and-forget.** Always returns `:ok` immediately and never raises into the
  caller: the recipient query and the network call run under
  `Hamaca.Push.TaskSupervisor` (inline when `config :hamaca, Hamaca.Push, async: false`,
  as in `:test`), and any error is logged and swallowed. A push failure can never
  fail the status change that triggered it — the same contract as
  `Hamaca.Events.broadcast/2`.

  `from_status` is part of the contract but unused: the *edge* guard (only fire
  when `card.status` actually changed) lives at the call site
  (`Hamaca.Cards.set_status/3`), which is the only place that sees it. Which
  statuses are push-worthy is decided here, by this clause's guard over
  `notification_statuses/0` — the one place that list lives, so `Cards` never has to know it.

  **Never dispatches from inside an open transaction** (`dispatch/1`): an
  uncommitted write is invisible to a `Task` on another DB connection (the
  `async: true` production path gives the wrong badge), and a delivered push
  is irrevocable — unlike a rolled-back write, it cannot be taken back if the
  transaction never commits. A caller inside a transaction (`Cards.move_card/4`
  snapping status via `snap_status/3`) must re-invoke this — or, more simply,
  call `Cards.maybe_notify/3` again — once its transaction returns `{:ok, _}`.

  `opts[:config]` overrides the resolved `config/0` — used by tests to inject a broken adapter or
  an unreachable task supervisor without mutating application env (ADR 0009 rule 1).
  """
  def card_status_changed(%Card{status: status} = card, _from_status, actor, opts)
      when status in @notification_statuses do
    badge_fun = Keyword.fetch!(opts, :badge_fun)
    config = Keyword.get_lazy(opts, :config, &config/0)
    dispatch(config, fn -> notify(card, actor, badge_fun, config) end)
    :ok
  end

  def card_status_changed(%Card{}, _from_status, _actor, opts) do
    _badge_fun = Keyword.fetch!(opts, :badge_fun)
    :ok
  end

  @doc """
  The silent, badge-only push (RE496): delivers `%{"aps" => %{"badge" => badge_fun.(user)}}`
  to every **iOS** device of every user `target` resolves to — Android devices are skipped
  (RE528). No alert, no sound, no deep-link
  keys, and mute does not suppress it: the number must stay right even for a muted board.
  Nothing is broadcast on the browser-notification topic.

  `target` is a `%User{}`, a list of users (de-duplicated by id), or a `%Board{}` (every
  resolved human member, invites skipped). Users without device tokens are skipped.

  `opts[:badge_fun]` is required and fetched in the caller's process (a missing one raises
  `KeyError`); `opts[:config]` overrides `config/0`. Same contract as `card_status_changed/4`:
  never dispatches inside an open transaction, fire-and-forget, always `:ok`. Call it through
  `Hamaca.Cards.badge_changed/1`, which supplies the badge definition.
  """
  @spec badge_changed(User.t() | [User.t()] | Board.t(), keyword()) :: :ok
  def badge_changed(target, opts) do
    badge_fun = Keyword.fetch!(opts, :badge_fun)
    config = Keyword.get_lazy(opts, :config, &config/0)
    dispatch(config, fn -> deliver_badges(target, badge_fun, config) end)
  end

  defp deliver_badges(target, badge_fun, config) do
    for %User{} = user <- badge_users(target) do
      case devices(user, platform: :ios) do
        [] ->
          :ok

        devices ->
          payload = %{"aps" => %{"badge" => badge_fun.(user)}}
          Enum.each(devices, &config.adapter.deliver(&1, payload))
      end
    end
  end

  defp badge_users(%User{} = user), do: [user]
  defp badge_users(users) when is_list(users), do: Enum.uniq_by(users, & &1.id)
  defp badge_users(%Board{} = board), do: board |> recipients(nil) |> Enum.map(& &1.user)

  # The whole dispatch decision — including the `start_child` call itself — runs
  # under `safely/1`. `start_child` is a `GenServer.call` to the named
  # supervisor: if that process is ever unavailable (crashed and mid-restart, a
  # rename drifted out of sync with `Hamaca.Application`) it *exits* rather than
  # returning an error tuple, and an unprotected exit here would propagate
  # straight into the caller of `set_status/3`.
  defp dispatch(config, fun) do
    if Repo.in_transaction?() do
      :ok
    else
      safely(fn -> dispatch_now(config, fun) end)
      :ok
    end
  end

  defp dispatch_now(%{async: true} = config, fun) do
    Task.Supervisor.start_child(config.task_supervisor, fn -> safely(fun) end)
  end

  defp dispatch_now(%{async: false}, fun), do: fun.()

  defp safely(fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.error("[push] dispatch failed: #{Exception.format(:error, error, __STACKTRACE__)}")
      :ok
  catch
    kind, reason ->
      Logger.error("[push] dispatch #{kind}: #{inspect(reason)}")
      :ok
  end

  # One message per event (one `id`, shared by every recipient and both channels): the
  # browser broadcast goes to every recipient; the device push only to those with device
  # tokens who have not muted this board (RE406, `Membership.muted`).
  defp notify(%Card{} = card, actor, badge_fun, config) do
    board = Repo.get!(Board, card.board_id)
    message = message(card, board)

    for %Membership{user: user} = membership <- recipients(board, actor) do
      Phoenix.PubSub.broadcast(@pubsub, user_topic(user.id), {:browser_notification, message})
      if !membership.muted, do: deliver_alert(user, message, badge_fun, config)
    end

    :ok
  end

  defp deliver_alert(%User{} = user, message, badge_fun, config) do
    case devices(user) do
      [] ->
        :ok

      devices ->
        badge = badge_fun.(user)
        Enum.each(devices, &config.adapter.deliver(&1, payload(&1, message, badge)))
    end
  end

  @doc """
  The notification for `card` (status `:needs_input` / `:in_review`) on `board` — the one
  copy both channels carry: the browser broadcast verbatim, and the device push via the
  per-platform payload (APNs for iOS, FCM for Android).
  `id` is unique per call, so build it once per event and share it across recipients
  (the client's multi-tab de-dup key).
  """
  def message(%Card{} = card, %Board{} = board) do
    {title, kind} = copy(card.status)
    ref = Card.ref(board, card)

    %{
      id: "#{ref}:#{kind}:#{System.unique_integer([:positive])}",
      kind: kind,
      title: title,
      body: "#{ref}: #{card.title}",
      card_ref: ref,
      board_slug: board.slug,
      board_name: board.name,
      card_title: card.title
    }
  end

  # Every resolved human member of the board, minus the acting user. Ownership is
  # provenance (and is often the AI), so there is no per-card human assignee to
  # narrow to — the board's Members roster is the recipient set (ADR 0005, matching
  # F4's board-level "needs you"). `:agent` excludes nobody.
  #
  # Returns the **memberships** (with `:user` preloaded), one per user, so `notify/3`
  # can read `muted` off the row. Muted members are deliberately kept: they still get
  # the browser broadcast — only the device push is skipped (RE406). `board_members` has no unique
  # `(board_id, user_id)` index, so de-dup on `user_id`; `Boards.set_muted/3` writes
  # every row a user has on the board, so whichever row survives carries the same flag.
  defp recipients(%Board{} = board, actor) do
    actor_user_id =
      case actor do
        {:user, id} -> id
        # RE529 — a user acting through Claude is still that user: never push them their own action.
        {:user, id, _opts} -> id
        _other -> nil
      end

    board
    |> Members.list_members()
    |> Enum.reject(&(Membership.invited?(&1) or &1.user_id == actor_user_id))
    |> Enum.uniq_by(& &1.user_id)
  end

  defp devices(%User{id: user_id}, filters \\ []) do
    Repo.all(from d in DeviceToken, where: d.user_id == ^user_id, where: ^filters)
  end

  # The APNs payload (RLY-81 spec §5). `card_ref` + `board_slug` are the deep-link
  # keys the app routes on: the web opens a card at /board/:slug?card=:ref.
  defp payload(%DeviceToken{platform: :ios}, message, badge) do
    %{
      "aps" => %{
        "alert" => %{"title" => message.title, "body" => message.body},
        "badge" => badge,
        "sound" => @sound
      },
      "card_ref" => message.card_ref,
      "board_slug" => message.board_slug,
      "kind" => message.kind
    }
  end

  # The FCM HTTP v1 message (RE528). Android has no badge, so `badge` is unused; the
  # deep-link keys ride in `data`, where FCM requires every value to be a string.
  defp payload(%DeviceToken{platform: :android, token: token}, message, _badge) do
    %{
      "message" => %{
        "token" => token,
        "notification" => %{"title" => message.title, "body" => message.body},
        "data" => %{
          "card_ref" => message.card_ref,
          "board_slug" => message.board_slug,
          "kind" => message.kind
        },
        "android" => %{"priority" => "HIGH", "notification" => @android_notification}
      }
    }
  end

  # V1 copy, kept in one place so it is trivial to tune.
  defp copy(:needs_input), do: {"Question from the AI", "needs_input"}
  defp copy(:in_review), do: {"Ready for your review", "in_review"}
end
