# Phase 9.1 — application specification and orchestration foundation

The Super execution panel now contains a separate "مصنع من الفكرة · خطة المشروع"
expansion. It can take the last user chat message as the idea (never sends it
automatically), choose a trusted server and request a bounded local-model plan.
It shows requirements, observable acceptance criteria and necessary clarification
questions. A user can revise the plan, review it and approve the specification
only. The server creates a deterministic graph (spec -> design -> implement
-> verify -> publish -> build -> retrieve). Approval marks only the
specification accepted, with design ready; all actual execution remains
disabled in 9.1. Pause, resume, cancel, and restore previously submitted plans
are explicit. Later phases must install the verified execution steps, and
must not interpret spec approval as approval to write or publish.

- Set COLAB_AGENT_ACCESS=write and COLAB_REVIEW_PROJECT to the exact project ID
  in the private, authenticated server. Planning can run before a new project
  has a Git repository (all review root/branch/commit fields empty). Existing
  configured repository pins remain mandatory if any pin fields are set.
- SQLite plan records are scoped to the authenticated server/project/pin.
  Configure the existing private persistent COLAB_STATE_DIR if runtime restart
  recovery is required. Never share it or add it to Git.
- Local verified llama/Ollama is required for generation. The model returns
  a strictly validated JSON schema, no executable calls. A single planning
  request is active; maximum four clarifications/revisions, 64 saved plans
  per scope, 15-minute approval bound to exact revision and epoch. Failure
  and unavailable model are explicit. After a restart, planning is
  interrupted; an old approval cannot authorize a new epoch. No blind retry.
- No external provider, project build, cloud request, Git write or shell
  is triggered by the plan. Review source/acceptance before later execution.
- Real authenticated loopback checks exercise the Flutter SessionApi, Python
  endpoint, SQLite and loss of the first acknowledgement; simulated model
  response is separately labelled. Tests also cover a real local server
  without a model, cancellation/races, scope/epoch/revision, malformed
  model outputs, secret-shaped inputs, expired approval and approval-only UI.
- The live managed GPU and mobile-device tests are still separate. An
  optional actual CPU inference experiment uses official verified local
  weights and a loopback-only runner outside production source.

The new backend contract requires a corresponding launcher revision. This
stage's native notebook links target immutable GitHub snapshot
49184615ec23aa84318e1274811830ffdd9f5647 (tree identical to local source
snapshot 773186f). The existing exact-revision test was rebased to the
new pinned literal only; its validation rules were not loosened.
