defmodule Storybook.Components.CoreComponents.CardDrawer do
  @moduledoc false
  use PhoenixStorybook.Story, :component

  def function, do: &HamacaWeb.CoreComponents.card_drawer/1
  def render_source, do: :function

  # The drawer overlays its whole viewport (fixed-position daisyUI
  # drawer-side), so each variation renders inside its own iframe.
  def container, do: {:iframe, style: "height: 720px;"}

  def variations do
    [
      %Variation{
        id: :viewing,
        attributes: %{
          id: "story-drawer-1",
          ref: "RLY-7",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :live,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => 61}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :notes_with_origin_tags,
        description:
          "RE428 — image notes carry where they came from: FROM ANSWER · Q2 and FROM REJECTION after " <>
            "the time; an ordinary note has no tag.",
        attributes: %{
          id: "story-drawer-origin-tags",
          ref: "RLY-7",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :live,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: origin_conversation(),
          note_count: length(origin_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :comment_report_and_moderation,
        description:
          "RE510 — another member's comment gets ⋯ → Report comment; a comment you reported collapses " <>
            "for you with Show anyway; one hidden by moderation (or by a suspended author) shows only " <>
            "\"Hidden by Hamaca moderation.\"",
        attributes: %{
          id: "story-drawer-moderation",
          ref: "RLY-7",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :live,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: moderation_conversation(),
          note_count: length(moderation_conversation()),
          reported_comment_ids: MapSet.new([22]),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :public_poster_owner_menu,
        description:
          "RE523 — a card posted from the public board names its poster under the title; the board " <>
            "owner's ⋯ beside it offers Hide from public board, Report this idea and Block <name>.",
        attributes: %{
          id: "story-drawer-public-poster",
          ref: "RLY-7",
          board_slug: "storybook-board",
          card: public_poster_card(),
          stage_name: "Backlog",
          stage_owner: :human,
          active_owner: :human,
          current_user_id: 1,
          board_owner?: true,
          poster_blockable?: true,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Dark mode for the widget"}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: [],
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :blocked_poster,
        description:
          "RE523 — after the owner blocks the poster, the line and the Requested by rail read ⊘ " <>
            "Blocked user; the title and description are untouched.",
        attributes: %{
          id: "story-drawer-blocked-poster",
          ref: "RLY-7",
          board_slug: "storybook-board",
          card: public_poster_card(),
          stage_name: "Backlog",
          stage_owner: :human,
          active_owner: :human,
          current_user_id: 1,
          board_owner?: true,
          blocked_poster_ids: MapSet.new([9]),
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Dark mode for the widget"}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: [],
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :stage_menu_open,
        attributes: %{
          id: "story-drawer-stage-menu",
          ref: "RLY-281",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :live,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => 61}, as: :card),
          # RE281 — the header's Move-to popover, open, with the current stage marked.
          stage_menu_open: true,
          stage_filter: "",
          stages: story_stages_with_sublane(),
          stage_marks: %{4 => :all},
          conversation: story_conversation(),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :overflow_open,
        attributes: %{
          id: "story-drawer-overflow",
          ref: "RLY-281",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :live,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => 61}, as: :card),
          # RE281 — the ⋯ menu, open. Archive is the only item: no Duplicate, no Copy link.
          overflow_open: true,
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: story_conversation(),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :agent_stale,
        attributes: %{
          id: "story-drawer-stale",
          ref: "RLY-11",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :stale,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Deploy the search reindex job"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => nil}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: [],
          note_count: 0,
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :agent_stopped_retry,
        attributes: %{
          id: "story-drawer-stopped",
          ref: "RLY-12",
          board_slug: "storybook-board",
          card: story_card(),
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          health: :stopped,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Generate the API client"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => nil}, as: :card),
          stages: story_stages(),
          stage_marks: %{4 => :all},
          conversation: [],
          note_count: 0,
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :editing_description,
        attributes: %{
          id: "story-drawer-2",
          ref: "RLY-8",
          board_slug: "storybook-board",
          card: %{story_card() | description: nil, tag: nil, status: :ready, progress: nil, owners: []},
          stage_name: "Spec",
          stage_owner: :human,
          active_owner: nil,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Wire the drawer"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "ready", "progress" => nil}, as: :card),
          editing_description: true,
          description_form: Phoenix.Component.to_form(%{"description" => ""}, as: :card),
          conversation: [],
          note_count: 0,
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :needs_input,
        attributes: %{
          id: "story-drawer-3",
          ref: "RLY-9",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :needs_input,
              progress: nil,
              blocked_since: DateTime.add(DateTime.utc_now(), -3, :hour)
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "needs_input", "progress" => nil}, as: :card),
          question:
            "Before I can spec this I need a few decisions — reply like `1. … 2. …`:\n\n" <>
              "1. Should exports use the billing timezone or the viewer's local timezone?\n" <>
              "2. Do we include archived cards in the export, or only the active board?\n" <>
              "3. What formats do we ship first — CSV only, or CSV **and** JSON?\n" <>
              "4. Should a scheduled export email a link, or attach the file directly?",
          answer_form: Phoenix.Component.to_form(%{"body" => ""}, as: :answer),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :needs_input_stepper,
        attributes: %{
          id: "story-drawer-stepper",
          ref: "RLY-73",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :needs_input,
              progress: nil,
              blocked_since: DateTime.add(DateTime.utc_now(), -2, :hour)
          },
          stage_name: "Spec",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "needs_input", "progress" => nil}, as: :card),
          answer_form: Phoenix.Component.to_form(%{"body" => ""}, as: :answer),
          # Sentence-length options on purpose: a real agent asks in prose, not in
          # one-word labels, and daisyUI's .btn clipped those until it was told to
          # wrap. Keep at least one long option here so that regression stays visible.
          answer_questions: [
            %{
              "prompt" => "Which timezone should exports use?",
              "options" => [
                "The billing timezone — consistent with what lands on the invoice, " <>
                  "but surprising for a viewer reading the export from another country",
                "Viewer's local timezone"
              ],
              "allow_text" => true
            },
            %{"prompt" => "Any constraint on export file size?", "options" => [], "allow_text" => true},
            %{
              "prompt" => "**Anything else** this ask should cover?",
              "options" => [],
              "allow_text" => true
            }
          ],
          answer_step: 0,
          answer_values: %{},
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :in_review_gated,
        attributes: %{
          id: "story-drawer-4",
          ref: "RLY-10",
          board_slug: "storybook-board",
          card: %{story_card() | status: :in_review, progress: nil},
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 2,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          review_gate: %{
            approve_label: "Approve → Deploy",
            can_approve: true,
            approve_blocked_reason: nil,
            reject_target_name: "Code",
            can_reject: true
          },
          reject_form: Phoenix.Component.to_form(%{"note" => ""}, as: :reject),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :in_review_request_changes,
        attributes: %{
          id: "story-drawer-5",
          ref: "RLY-11",
          board_slug: "storybook-board",
          card: %{story_card() | status: :in_review, progress: nil},
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 2,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          review_gate: %{
            approve_label: "Approve → Deploy",
            can_approve: true,
            approve_blocked_reason: nil,
            reject_target_name: "Code",
            can_reject: true
          },
          reject_open: true,
          reject_form: Phoenix.Component.to_form(%{"note" => ""}, as: :reject),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :in_review_embedded,
        description:
          "RLY-87 — hosted in the native shell: the panel and hint stay, the web buttons and the close ✕ are gone (the native action bar owns the decision).",
        attributes: %{
          id: "story-drawer-embed",
          ref: "RLY-12",
          board_slug: "storybook-board",
          card: %{story_card() | status: :in_review, progress: nil},
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 2,
          embed: true,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          review_gate: %{
            approve_label: "Approve → Deploy",
            can_approve: true,
            approve_blocked_reason: nil,
            reject_target_name: "Code",
            can_reject: true
          },
          reject_form: Phoenix.Component.to_form(%{"note" => ""}, as: :reject),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :embedded_native_nav,
        description:
          "RE400 — the native card host with `nav=next`: the ‹ › chevrons call the shell's relayCardNav bridge (no server patch, no arrow keys); ‹ is disabled, there being no previous card.",
        attributes: %{
          id: "story-drawer-embed-nav",
          ref: "RLY-12",
          board_slug: "storybook-board",
          card: %{story_card() | status: :in_review, progress: nil},
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 2,
          embed: true,
          card_nav_enabled: true,
          native_nav: %{prev?: false, next?: true},
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          review_gate: %{
            approve_label: "Approve → Deploy",
            can_approve: true,
            approve_blocked_reason: nil,
            reject_target_name: "Code",
            can_reject: true
          },
          reject_form: Phoenix.Component.to_form(%{"note" => ""}, as: :reject),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :with_branch_and_plan,
        attributes: %{
          id: "story-drawer-6",
          ref: "RLY-12",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | branch: "rly-12-wire-the-runner-end-to-end-so-an-agent-can-pull-a-card-and-hand-it-back",
              acceptance_criteria:
                "### 1. The drawer shows all three long fields\n1. Open the card\n2. Expect: Description, Acceptance Criteria, Spec, Plan — in that order\n\n### 2. Acceptance criteria carry the teal accent\n1. Look at the section header\n2. Expect: a teal bar, distinct from Spec's blue and Plan's violet",
              spec:
                "## Goal\n\nWire the runner end-to-end so an agent can pull a card, work it, and hand it back.\n\n## Acceptance\n\n- `PATCH /api/cards/:ref` accepts `branch` + `plan`\n- The drawer shows collapsed **Spec** and **Plan** blocks immediately before Activity",
              plan:
                "## Task 1 — Schema + API\n\n- [x] migration: add branch + plan\n- [x] cast in Card.changeset/2\n- [ ] PATCH /api/cards/:ref accepts both\n\n## Task 2 — Drawer\n\n- [ ] collapsed Plan section\n- [ ] branch chip in the rail",
              pr_url: "https://github.com/acme/relay/pull/42"
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Draft the onboarding spec"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => 61}, as: :card),
          expanded_spec: false,
          expanded_plan: false,
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :rejection_banner,
        attributes: %{
          id: "story-drawer-7",
          ref: "RLY-13",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :ready,
              progress: nil,
              rejection: %Schemas.CardRejection{
                note: "Handle the empty-list case before hand-off.",
                from_stage_id: 5,
                from_stage_name: "Review",
                to_stage_id: 4,
                to_stage_name: "Code",
                rejected_by: "Jeremy",
                rejected_at: ~U[2026-07-08 12:00:00Z]
              }
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Wire the runner"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "ready", "progress" => nil}, as: :card),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :sub_tasks_and_result,
        description:
          "RE316 / RE401 — AI Result leads the body, collapsed by default: Screenshots lead the box, then the full summary and Show more (changes hidden).",
        attributes: %{
          id: "story-drawer-9",
          ref: "RLY-18",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :in_review,
              progress: nil,
              sub_tasks: [
                %{id: 1, title: "Add the sub_tasks table + schema", done: true, position: 0},
                %{id: 2, title: "Wire the PATCH sub_tasks API", done: true, position: 1},
                %{id: 3, title: "Render the drawer panels", done: false, position: 2}
              ],
              ai_result: story_ai_result()
          },
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "AI result & sub-tasks"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :ai_result_expanded,
        description:
          "RE316 / RE401 — AI Result after Show more: Screenshots, summary, then the labelled Changes, with Show less.",
        attributes: %{
          id: "story-drawer-ai-result-expanded",
          ref: "RLY-18",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :in_review,
              progress: nil,
              ai_result: story_ai_result()
          },
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "AI result & sub-tasks"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          expanded_ai_result: true,
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :ai_result_screens_only,
        description:
          "RE401 — AI Result with a summary and screenshots but no changes: the Screenshots lead the box and there is no Show more.",
        attributes: %{
          id: "story-drawer-ai-result-screens-only",
          ref: "RLY-18",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :in_review,
              progress: nil,
              ai_result: Map.delete(story_ai_result(), "changes")
          },
          stage_name: "Review",
          stage_owner: :human,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "AI result & sub-tasks"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "in_review", "progress" => nil}, as: :card),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :sub_tasks,
        attributes: %{
          id: "story-drawer-sub-tasks",
          ref: "RLY-60",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :working,
              progress: nil,
              sub_tasks: [
                %{id: 1, title: "Inline the SUB-TASKS header row", done: true, position: 0},
                %{id: 2, title: "Box each sub-task row", done: true, position: 1},
                %{id: 3, title: "Make the whole row the toggle target", done: false, position: 2}
              ]
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Sub-tasks drawer"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => nil}, as: :card),
          conversation: story_conversation(),
          note_count: length(story_conversation()),
          activity: story_activity(),
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :working_strip,
        attributes: %{
          id: "story-drawer-working",
          ref: "RLY-20",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | status: :working,
              progress: nil,
              sub_tasks: [
                %{id: 1, title: "Add the sub_tasks table + schema", done: true, position: 0},
                %{id: 2, title: "Wire the PATCH sub_tasks API", done: true, position: 1},
                %{id: 3, title: "Render the drawer panels", done: true, position: 2},
                %{id: 4, title: "Wire the runner hand-off", done: false, position: 3},
                %{id: 5, title: "Docs", done: false, position: 4}
              ]
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Wire the runner"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "working", "progress" => 61}, as: :card),
          conversation: [],
          note_count: 0,
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :terminal_done,
        attributes: %{
          id: "story-drawer-done",
          ref: "RLY-21",
          board_slug: "storybook-board",
          card: %{story_card() | status: :ready, progress: nil},
          done: true,
          stage_name: "Done",
          stage_owner: :human,
          active_owner: :human,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Ship the landing page"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "ready", "progress" => nil}, as: :card),
          conversation: [],
          note_count: 0,
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      },
      %Variation{
        id: :body_loading,
        attributes: %{
          id: "story-drawer-loading",
          ref: "RLY-68",
          board_slug: "storybook-board",
          card: %{
            story_card()
            | description: nil,
              acceptance_criteria: nil,
              spec: nil,
              plan: nil,
              ai_result: nil,
              status: :needs_input,
              blocked_since: ~U[2026-07-12 09:00:00Z]
          },
          stage_name: "Code",
          stage_owner: :ai,
          active_owner: :ai,
          current_user_id: 1,
          close_patch: "/storybook/core_components/card_drawer",
          title_form: Phoenix.Component.to_form(%{"title" => "Optimistic drawer"}, as: :card),
          status_form: Phoenix.Component.to_form(%{"status" => "needs_input", "progress" => nil}, as: :card),
          body_loading: true,
          question: nil,
          answer_form: Phoenix.Component.to_form(%{"body" => ""}, as: :answer),
          conversation: [],
          note_count: 0,
          activity: [],
          comment_form: Phoenix.Component.to_form(%{"body" => ""}, as: :comment)
        }
      }
    ]
  end

  # RE502 — the Move-to menu's rows, in HamacaWeb.StagePickerComponents.stage_rows/2's shape.
  defp story_stages do
    [
      %{id: 3, kind: :row, label: "Plan", display_name: "Plan", depth: 0, owner: :human},
      %{id: 4, kind: :row, label: "Code", display_name: "Code", depth: 0, owner: :ai},
      %{id: 7, kind: :row, label: "Done", display_name: "Done", depth: 0, owner: :human}
    ]
  end

  defp story_stages_with_sublane do
    [
      %{id: 1, kind: :row, label: "Backlog", display_name: "Backlog", depth: 0, owner: :human},
      %{id: 2, kind: :row, label: "Spec", display_name: "Spec", depth: 0, owner: :ai},
      %{id: 3, kind: :row, label: "Plan", display_name: "Plan", depth: 0, owner: :human},
      %{id: 4, kind: :row, label: "Code", display_name: "Code", depth: 0, owner: :ai},
      %{id: 5, kind: :row, label: "Review", display_name: "Code · Review", depth: 1, owner: nil},
      %{id: 7, kind: :row, label: "Done", display_name: "Done", depth: 0, owner: :human}
    ]
  end

  defp story_ai_result do
    %{
      "summary" => "Added the **SUB-TASKS** and **AI RESULT** drawer panels and wired the toggle event.",
      "changes" => [
        "Created sub_tasks table + schema",
        "Added PATCH /api/cards/:ref/sub-tasks/:id",
        "Rendered the drawer panels"
      ],
      "screens" => [%{"url" => nil, "caption" => "Drawer — sub-tasks complete"}]
    }
  end

  defp story_conversation do
    ada = %Schemas.User{id: 1, name: "Ada Lovelace", email: "ada@example.com"}

    [
      {"timeline-comment-1",
       %Schemas.Comment{
         id: 1,
         actor_type: :user,
         user: ada,
         body: "Kicking this off — spec draft attached.",
         inserted_at: ~U[2026-07-02 10:15:00Z]
       }},
      {"timeline-comment-2",
       %Schemas.Comment{
         id: 2,
         actor_type: :agent,
         user: nil,
         body: "Implemented the drawer — ready for review.",
         inserted_at: ~U[2026-07-06 15:30:00Z]
       }},
      {"timeline-comment-3",
       %Schemas.Comment{
         id: 3,
         actor_type: :agent,
         user: nil,
         kind: :question,
         body: "Should the export include archived cards?",
         inserted_at: ~U[2026-07-06 16:05:00Z]
       }}
    ]
  end

  # RE510 — another member's reportable note, one the viewer (user 1) reported, and one hidden by
  # moderation.
  defp moderation_conversation do
    morgan = %Schemas.User{id: 2, name: "Morgan Keys", email: "morgan@example.com"}

    note = fn id, body, extra ->
      {"timeline-comment-#{id}",
       struct!(
         %Schemas.Comment{
           id: id,
           actor_type: :user,
           user_id: 2,
           user: morgan,
           body: body,
           inserted_at: ~U[2026-07-06 15:30:00Z]
         },
         extra
       )}
    end

    [
      note.(21, "Agreed, let's pick this up after the theme tokens land.", []),
      note.(22, "This whole board is a joke, honestly.", []),
      note.(23, "Never rendered: hidden by moderation.", hidden_at: ~U[2026-07-06 16:00:00Z], hidden_reason: :admin)
    ]
  end

  # RE428 — two image notes with their origin, then a plain note.
  defp origin_conversation do
    ada = %Schemas.User{id: 1, name: "Ada Lovelace", email: "ada@example.com"}
    image = fn id, name -> %Schemas.Attachment{id: id, filename: name} end

    [
      {"timeline-comment-11",
       %Schemas.Comment{
         id: 11,
         actor_type: :user,
         user: ada,
         body: "",
         origin: :answer,
         origin_question: 2,
         images: [image.("story-answer-shot", "billing-page.png")],
         inserted_at: ~U[2026-07-06 16:20:00Z]
       }},
      {"timeline-comment-12",
       %Schemas.Comment{
         id: 12,
         actor_type: :user,
         user: ada,
         body: "",
         origin: :rejection,
         images: [image.("story-reject-shot", "empty-mobile.png")],
         inserted_at: ~U[2026-07-07 09:10:00Z]
       }},
      {"timeline-comment-13",
       %Schemas.Comment{
         id: 13,
         actor_type: :user,
         user: ada,
         body: "Plain note — no origin tag.",
         inserted_at: ~U[2026-07-07 09:12:00Z]
       }}
    ]
  end

  defp story_activity do
    ada = %Schemas.User{id: 1, name: "Ada Lovelace", email: "ada@example.com"}

    [
      {"timeline-activity-2",
       %Schemas.Activity{
         id: 2,
         type: :moved,
         meta: %{"from_stage" => "Spec", "to_stage" => "Code"},
         actor_type: :agent,
         user: nil,
         inserted_at: ~U[2026-07-03 11:00:00Z]
       }},
      {"timeline-activity-1",
       %Schemas.Activity{
         id: 1,
         type: :created,
         meta: %{},
         actor_type: :user,
         user: ada,
         inserted_at: ~U[2026-07-01 09:00:00Z]
       }}
    ]
  end

  defp public_poster_card do
    Map.merge(story_card(), %{
      title: "Dark mode for the widget",
      description: "Our site is dark",
      tag: nil,
      status: :ready,
      progress: nil,
      owners: [],
      posted_by_user_id: 9,
      created_by_user_id: 9,
      created_by_user: %{name: "Dana V.", email: "dana@example.com", avatar_url: nil}
    })
  end

  defp story_card do
    %{
      title: "Draft the onboarding spec",
      description: "Cover the Google sign-in flow.\n\nList open questions for review.",
      acceptance_criteria: nil,
      spec: nil,
      tag: "spec",
      status: :working,
      progress: 61,
      blocked_since: nil,
      branch: nil,
      plan: nil,
      pr_url: nil,
      rejection: nil,
      sub_tasks: [],
      ai_result: nil,
      owners: [
        %{id: 2, actor_type: :agent, user_id: nil, user: nil}
      ],
      inserted_at: ~U[2026-07-01 09:00:00Z],
      updated_at: ~U[2026-07-06 15:30:00Z]
    }
  end
end
