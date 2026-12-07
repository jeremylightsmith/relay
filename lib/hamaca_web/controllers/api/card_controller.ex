defmodule HamacaWeb.Api.CardController do
  use HamacaWeb, :controller

  alias Hamaca.Activity
  alias Hamaca.Attachments
  alias Hamaca.Boards
  alias Hamaca.Cards
  alias Hamaca.Runs
  alias HamacaWeb.Api.Params

  action_fallback HamacaWeb.Api.FallbackController

  def index(conn, params) do
    board = conn.assigns.current_board
    stages = Boards.list_stages(board)
    render(conn, :index, board: board, stages: stages, cards: index_cards(board, stages, params))
  end

  def create(conn, params) do
    board = conn.assigns.current_board

    with {:ok, stage} <- resolve_create_stage(board, params["stage"]),
         :ok <- check_spawned_from(params),
         :ok <- check_dependencies(board, params),
         {:ok, card} <- Cards.create_card(stage, params, :agent),
         {:ok, card} <- update_dependencies(board, card, params) do
      conn
      |> put_status(:created)
      |> render(:show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    end
  end

  def show(conn, %{"ref" => ref}) do
    board = conn.assigns.current_board

    case Cards.get_card_by_ref(board, ref) do
      %Schemas.Card{} = card ->
        render(conn, :show,
          board: board,
          card: card,
          stages: Boards.list_stages(board),
          timeline: Activity.list_timeline(card)
        )

      nil ->
        {:error, :not_found}
    end
  end

  def update(conn, %{"ref" => ref} = params) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, owners} <- owner_actors(params),
         :ok <- check_owners(card, owners),
         # RE458 — the FIRST write, so a run_active (409) or bad name (422) leaves the rest of
         # the PATCH unapplied.
         {:ok, card} <- update_target(card, params),
         {:ok, card} <- update_fields(card, params),
         {:ok, card} <- update_status(card, params),
         {:ok, card} <- update_owners(card, owners),
         {:ok, card} <- update_ai_result(card, params),
         {:ok, card} <- update_mockups(card, params),
         {:ok, card} <- update_sub_tasks(card, params),
         {:ok, card} <- update_dependencies(board, card, params) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      :error -> {:error, :invalid_request}
      # RE93 — this clause used to be named `{:error, changeset}`; it now also carries
      # {:unknown_refs, _} / {:dependency_cycle, _} through to the FallbackController, so the
      # name says `reason`.
      {:error, reason} -> {:error, reason}
    end
  end

  # RE499 — append to the card's mockups (same entry shape as PATCH's "mockups") without
  # re-sending the list; the duplicate and locking rules live in Hamaca.Cards.append_mockups/2.
  def append_mockups(conn, %{"ref" => ref} = params) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, mockups} <- mockups_param(params),
         {:ok, card} <- Cards.append_mockups(card, mockups) do
      render_card(conn, board, card)
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  # RE499 — unlist one mockup by its attachment id; the attachment itself stays in storage.
  def remove_mockup(conn, %{"ref" => ref, "attachment_id" => attachment_id}) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- Cards.remove_mockup(card, attachment_id) do
      render_card(conn, board, card)
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp mockups_param(%{"mockups" => mockups}) when is_list(mockups), do: {:ok, mockups}
  defp mockups_param(_params), do: {:error, :invalid_request}

  defp render_card(conn, board, card) do
    render(conn, :show,
      board: board,
      card: card,
      stages: Boards.list_stages(board),
      timeline: Activity.list_timeline(card)
    )
  end

  defp update_fields(card, params) do
    case Map.take(params, [
           "title",
           "description",
           "acceptance_criteria",
           "spec",
           "tag",
           "branch",
           "plan",
           "pr_url"
         ]) do
      empty when map_size(empty) == 0 -> {:ok, card}
      fields -> Cards.update_card(card, fields)
    end
  end

  # RE458 — a string sets the override, null or "" clears it (inherit the board default), the
  # key absent leaves it untouched, anything else is an invalid request. A bad name is wrapped
  # as {:invalid, changeset} so it answers 422, not the bare-changeset clause's 400.
  defp update_target(card, %{"target_branch" => target}) when is_binary(target) or is_nil(target) do
    case Cards.set_target_branch(card, target, :agent) do
      {:error, %Ecto.Changeset{} = changeset} -> {:error, {:invalid, changeset}}
      result -> result
    end
  end

  defp update_target(_card, %{"target_branch" => _}), do: :error
  defp update_target(card, _params), do: {:ok, card}

  # RE458 — "spawned_from" names a card ref; Hamaca.Cards.create_card/3 resolves it and refuses
  # an unknown one. A non-string never reaches it.
  defp check_spawned_from(%{"spawned_from" => ref}) when not is_binary(ref), do: {:error, :invalid_request}
  defp check_spawned_from(_params), do: :ok

  defp update_ai_result(card, %{"ai_result" => ai_result}) when is_map(ai_result) do
    Cards.update_ai_result(card, ai_result)
  end

  defp update_ai_result(_card, %{"ai_result" => _}), do: :error
  defp update_ai_result(card, _params), do: {:ok, card}

  defp update_sub_tasks(card, %{"sub_tasks" => sub_tasks}) when is_list(sub_tasks) do
    Cards.set_sub_tasks(card, sub_tasks)
  end

  defp update_sub_tasks(_card, %{"sub_tasks" => _}), do: :error
  defp update_sub_tasks(card, _params), do: {:ok, card}

  # RE370 — a FULL REPLACE, like "sub_tasks": a list sets it ([] clears), null clears, the key
  # absent leaves it untouched, anything else is an invalid request. The url rule lives in
  # Hamaca.Cards.set_mockups/2.
  defp update_mockups(card, %{"mockups" => mockups}) when is_list(mockups), do: Cards.set_mockups(card, mockups)
  defp update_mockups(card, %{"mockups" => nil}), do: Cards.set_mockups(card, [])
  defp update_mockups(_card, %{"mockups" => _}), do: :error
  defp update_mockups(card, _params), do: {:ok, card}

  # RE93 — a FULL REPLACE of the blocker set, mirroring "sub_tasks": [] clears it, the key absent
  # leaves it untouched, anything else is an invalid request. Ref resolution, the all-or-nothing
  # unknown-ref rule and the cycle check all live in Hamaca.Cards.set_dependencies/4.
  defp update_dependencies(board, card, params) do
    case depends_on_refs(params) do
      {:ok, refs} -> Cards.set_dependencies(board, card, refs, :agent)
      :absent -> {:ok, card}
      {:error, reason} -> {:error, reason}
    end
  end

  # RE93 — create/2's pre-flight: the card is committed before its blockers are applied and the
  # web layer cannot open a transaction around the pair (boundary), so the one refusal a create
  # can hit is checked first. `./hamaca create --depends-on RE99` naming a card the agent has not
  # written yet must not leave a blocker-less card behind for the retry to duplicate. A brand new
  # card has no dependents, so it cannot close a cycle — unknown refs are the whole risk.
  defp check_dependencies(board, params) do
    case depends_on_refs(params) do
      {:ok, refs} -> refuse_unknown(Cards.unknown_refs(board, refs))
      :absent -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp refuse_unknown([]), do: :ok
  defp refuse_unknown(unknown), do: {:error, {:unknown_refs, unknown}}

  # The ONE reading of a `"depends_on"` payload, shared by the pre-flight and the write.
  defp depends_on_refs(%{"depends_on" => refs}) when is_list(refs) do
    if Enum.all?(refs, &is_binary/1), do: {:ok, refs}, else: {:error, :invalid_request}
  end

  defp depends_on_refs(%{"depends_on" => _}), do: {:error, :invalid_request}
  defp depends_on_refs(_params), do: :absent

  defp update_status(card, %{"status" => status}) do
    Cards.set_status_snapped(card, %{"status" => status}, :agent)
  end

  defp update_status(card, _params), do: {:ok, card}

  # RE344 — the ONE reading of an "owners" payload. It is parsed BEFORE any write, so the
  # pre-flight and the write see the same list and a refused list leaves the PATCH unapplied.
  # A non-list "owners" is ignored, as it always was.
  defp owner_actors(%{"owners" => owners}) when is_list(owners) do
    owners
    |> Enum.map(&parse_actor/1)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, actor}, {:ok, acc} -> {:cont, {:ok, [actor | acc]}}
      :error, _acc -> {:halt, :error}
    end)
    |> case do
      {:ok, actors} -> {:ok, Enum.reverse(actors)}
      :error -> :error
    end
  end

  defp owner_actors(_params), do: {:ok, :absent}

  # The rule itself is Hamaca.Cards' (check_owners/2 == what set_owners/3 enforces); this only
  # makes the refusal atomic, mirroring create/2's check_dependencies pre-flight.
  defp check_owners(_card, :absent), do: :ok
  defp check_owners(card, actors), do: Cards.check_owners(card, actors)

  defp update_owners(card, :absent), do: {:ok, card}
  defp update_owners(card, actors), do: Cards.set_owners(card, actors, :agent)

  defp parse_actor("agent"), do: {:ok, :agent}

  defp parse_actor("user:" <> id) do
    case Integer.parse(id) do
      {int, ""} -> {:ok, {:user, int}}
      _ -> :error
    end
  end

  defp parse_actor(_), do: :error

  def move(conn, %{"ref" => ref} = params) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         %Schemas.Stage{} = stage <- move_stage(board, card, params["stage"]),
         {:ok, index} <- move_index(board, card, stage, params),
         {:ok, card} <- Cards.move_card(card, stage, index, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      {:error, changeset} -> {:error, changeset}
      :error -> {:error, :invalid_request}
    end
  end

  # RE318 — the live-run guard lives HERE, at the API layer, and deliberately NOT in
  # Cards.archive_card/2: the recorded decision covers API callers only, and the board's Archive
  # button (which calls the domain function directly) must keep archiving a card with a live run
  # exactly as it shipped. Idempotency is the domain's: re-archiving re-stamps `archived_at` and
  # logs nothing new.
  def archive(conn, %{"ref" => ref}) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         :ok <- refuse_active_run(card),
         {:ok, card} <- Cards.archive_card(card, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  # RE318 — no guard: restoring a card cannot strand anything. Unarchiving an active card is the
  # domain's no-op.
  def unarchive(conn, %{"ref" => ref}) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- Cards.unarchive_card(card, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
    end
  end

  # Runs.active_run/1 reads Schemas.Run.active_statuses/0 — the one definition of "active" — so
  # no status list is copied here.
  defp refuse_active_run(card) do
    case Runs.active_run(card) do
      nil -> :ok
      %Schemas.Run{} -> {:error, :active_run}
    end
  end

  def toggle_sub_task(conn, %{"ref" => ref, "id" => id, "done" => done}) when is_boolean(done) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, sub_task_id} <- Params.parse_int_id(id),
         {:ok, card} <- Cards.set_sub_task_done(card, sub_task_id, done) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      :error -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def toggle_sub_task(_conn, _params), do: {:error, :invalid_request}

  def comments(conn, %{"ref" => ref, "body" => body}) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, comment} <- Activity.add_comment(card, %{actor: :agent, body: body}) do
      conn |> put_status(:created) |> render(:comment, comment: comment)
    else
      nil -> {:error, :not_found}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def comments(_conn, %{"ref" => _ref}), do: {:error, :invalid_request}

  def attachments(conn, %{"ref" => ref, "content_type" => content_type, "data_base64" => data_base64} = params) do
    board = conn.assigns.current_board
    filename = Map.get(params, "filename", "attachment")

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, bytes} <- decode_base64(data_base64),
         {:ok, attachment} <-
           Attachments.create_attachment(card, %{
             filename: filename,
             content_type: content_type,
             bytes: bytes
           }) do
      conn |> put_status(:created) |> render(:attachment, attachment: attachment)
    else
      nil -> {:error, :not_found}
      :error -> {:error, :invalid_request}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def attachments(_conn, %{"ref" => _ref}), do: {:error, :invalid_request}

  defp decode_base64(data) when is_binary(data) do
    case Base.decode64(data) do
      {:ok, bytes} -> {:ok, bytes}
      :error -> :error
    end
  end

  defp decode_base64(_data), do: :error

  def needs_input(conn, %{"ref" => ref, "questions" => questions}) when is_list(questions) do
    board = conn.assigns.current_board

    with true <- valid_questions?(questions),
         %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- Cards.request_input(card, questions, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      false -> {:error, :invalid_request}
      nil -> {:error, :not_found}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def needs_input(conn, %{"ref" => ref, "question" => question}) when is_binary(question) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- Cards.request_input(card, question, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def needs_input(_conn, %{"ref" => _ref}), do: {:error, :invalid_request}

  def approve(conn, %{"ref" => ref}) do
    board = conn.assigns.current_board

    with %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- approve_card(card, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def reject(conn, %{"ref" => ref} = params) do
    board = conn.assigns.current_board

    with {:ok, note} <- reject_note(params),
         %Schemas.Card{} = card <- Cards.get_card_by_ref(board, ref),
         {:ok, card} <- Cards.reject(card, note, :agent) do
      render(conn, :show,
        board: board,
        card: card,
        stages: Boards.list_stages(board),
        timeline: Activity.list_timeline(card)
      )
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  # The note is required for rejects (spec: 422 when missing).
  # RE492 — `card` is out of scope in a `with`'s `else`, so the refusal is tagged with its sentence
  # here, before the generic `{:error, reason}` passthrough could hand a bare atom to the fallback.
  defp approve_card(card, actor) do
    case Cards.approve(card, actor) do
      {:error, :no_next_stage} -> {:error, {:no_next_stage, Cards.no_next_stage_message(card)}}
      result -> result
    end
  end

  defp reject_note(%{"note" => note}) when is_binary(note) and note != "", do: {:ok, note}
  defp reject_note(_params), do: {:error, :missing_note}

  # No stage given -> the board's first stage in position order (Backlog on
  # the default board). An explicit id that doesn't resolve is a 404 (get_stage
  # returns nil for uncastable or unknown ids).
  defp resolve_create_stage(board, nil) do
    case Boards.list_stages(board) do
      [stage | _] -> {:ok, stage}
      [] -> {:error, :invalid_request}
    end
  end

  defp resolve_create_stage(board, stage_id) do
    case get_stage(board, stage_id) do
      %Schemas.Stage{} = stage -> {:ok, stage}
      nil -> {:error, :not_found}
    end
  end

  # A stage id that doesn't cast to an integer can't match any stage; treat it
  # as not-found rather than letting Ecto raise a CastError.
  defp get_stage(board, stage_id) when is_integer(stage_id), do: Boards.get_stage(board, stage_id)

  defp get_stage(board, stage_id) when is_binary(stage_id) do
    case Integer.parse(stage_id) do
      {int, ""} -> Boards.get_stage(board, int)
      _ -> nil
    end
  end

  defp get_stage(_board, _stage_id), do: nil

  # 1-based `position` from the API maps to move_card's 0-based index; a
  # missing position appends (move_card clamps a large index to the end).
  # RE530 — no `stage` means "stay where you are": a reorder within the card's current stage.
  defp move_stage(board, card, nil), do: Boards.get_stage(board, card.stage_id)
  defp move_stage(board, _card, stage_id), do: get_stage(board, stage_id)

  # RE530 — at most one of `position` (1-based), `before` / `after` (a card ref); none is the
  # bottom. The index is relative to the already-resolved target `stage`.
  defp move_index(board, card, stage, params) do
    case placements(params) do
      [] -> {:ok, Cards.append_index()}
      [{:position, position}] -> position_index(position)
      [{side, anchor_ref}] -> anchor_index(board, card, stage, side, anchor_ref)
      _many -> {:error, {:invalid_request, "send at most one of position, before or after"}}
    end
  end

  defp placements(params) do
    for {key, placement} <- [{"position", :position}, {"before", :before}, {"after", :after}],
        not is_nil(params[key]),
        do: {placement, params[key]}
  end

  defp position_index(position) when is_integer(position), do: {:ok, position - 1}

  defp position_index(position) when is_binary(position) do
    case Integer.parse(position) do
      {int, ""} -> {:ok, int - 1}
      _ -> :error
    end
  end

  defp position_index(_position), do: :error

  defp anchor_index(_board, _card, _stage, _side, anchor_ref) when not is_binary(anchor_ref),
    do: {:error, {:invalid_request, "before and after take a card ref"}}

  defp anchor_index(board, card, stage, side, anchor_ref) do
    with {:ok, anchor} <- fetch_anchor_card(board, card, anchor_ref) do
      case Cards.anchor_index(card, stage, anchor, side) do
        {:ok, index} -> {:ok, index}
        {:error, :anchor_not_in_stage} -> {:error, {:anchor_not_in_stage, anchor_misplaced(board, anchor, stage)}}
      end
    end
  end

  # Self-anchoring is judged by the resolved card, not the raw ref: two spellings of one ref
  # resolve to the same card.
  defp fetch_anchor_card(board, card, anchor_ref) do
    case Cards.get_card_by_ref(board, anchor_ref) do
      nil ->
        {:error, :not_found}

      %Schemas.Card{id: id} when id == card.id ->
        {:error, {:invalid_request, "a card can't be placed before or after itself"}}

      anchor ->
        {:ok, anchor}
    end
  end

  defp anchor_misplaced(board, anchor, target_stage) do
    %{
      anchor: Cards.ref(board, anchor),
      anchor_stage: Boards.stage_display_name(Boards.get_stage(board, anchor.stage_id)),
      target_stage: Boards.stage_display_name(target_stage)
    }
  end

  # RE198 — `?q=` switches the index into search mode. `Cards.search/3` is the ONE definition
  # of what matches; nothing is re-implemented here. `include_done` is deliberately ignored in
  # search mode: a search that hides finished work is the gap this card closed. **No `q` at all
  # is the untouched listing** — backward compatibility for every existing client is a hard
  # requirement, so that branch must stay byte-for-byte what it was.
  defp index_cards(board, stages, params) do
    case params["q"] do
      nil -> list_index_cards(board, stages, params)
      query -> Cards.search(board, query, archived: archived?(params), limit: search_limit(params))
    end
  end

  # RLY-67: the card index drops the top-level Done column unless ?include_done is set.
  defp list_index_cards(board, stages, params) do
    if include_done?(params) do
      Cards.list_cards(board)
    else
      Cards.list_cards(board, exclude_stage_ids: Boards.top_level_done_stage_ids(stages))
    end
  end

  defp include_done?(params), do: params["include_done"] in ["1", "true", true]
  defp archived?(params), do: params["archived"] in ["1", "true", true]

  # An unparsable or non-positive `limit` means "no limit" rather than a 400: the parameter is
  # a convenience cap, and refusing a card listing over it would be a worse answer than all of
  # it.
  defp search_limit(params), do: positive_integer(params["limit"])

  defp positive_integer(n) when is_integer(n) and n > 0, do: n

  defp positive_integer(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp positive_integer(_other), do: nil

  # RLY-71 — light shape check on a structured needs-input payload. A valid payload is a non-empty
  # list of maps, each with a non-blank string prompt, string options (if given), a boolean
  # allow_text (if given), and at least one way to answer (options, or free text).
  defp valid_questions?(questions) do
    questions != [] and Enum.all?(questions, &valid_question?/1)
  end

  defp valid_question?(%{"prompt" => prompt} = question) when is_binary(prompt) do
    options = Map.get(question, "options")
    allow_text = Map.get(question, "allow_text")

    String.trim(prompt) != "" and valid_options?(options) and valid_allow_text?(allow_text) and
      answerable?(options, allow_text)
  end

  defp valid_question?(_question), do: false

  defp valid_options?(nil), do: true
  defp valid_options?(options) when is_list(options), do: Enum.all?(options, &is_binary/1)
  defp valid_options?(_options), do: false

  defp valid_allow_text?(nil), do: true
  defp valid_allow_text?(allow_text), do: is_boolean(allow_text)

  # A question with text disabled must have at least one option to pick.
  defp answerable?(options, false), do: is_list(options) and options != []
  defp answerable?(_options, _allow_text), do: true
end
