# WebHTV Agent Contract

This file applies to the whole repository. Keep work correct, narrow, reversible, and fast. A nested `AGENTS.md` may add path-specific rules but may not weaken the safety, scope, or rollback rules here.

## 1. Start with a bounded lane

Before the first edit, state one completion sentence, the allowed paths, protected pre-existing dirty paths, the current local time and timezone, a realistic total-duration estimate with expected finish time, and the cheapest decisive verification. For multi-phase work, give a short estimate for each phase. Treat these estimates as execution targets rather than guard gates; when the estimate is reached or slips materially, stop optional work, state the cause, and continue with the narrowest completion path or a materially different shortest route. Do not let a stale estimate justify repeated checks, open-ended research, or an unfinished handoff. Use the smallest applicable lane:

Estimate elapsed wall-clock time for the current Codex agent in this workspace, not the time a human engineer or team would need. Base the estimate on the actual repository state, available tools, warm caches, ABI/build scope, device availability, and unavoidable network/build/user wait; split those phases when they materially differ and give the expected local finish time. Do not quote person-days or staffing estimates unless the user explicitly asks for them.

### Governance-maintenance fast path

When the task only edits `AGENTS.md`, `.codex/skills/**`, `.codex/scripts/**`, or their review document:

- Diagnose from the user's observed failure and the current diff only. Do not search the web, reread general best-practice sources, forward-test, create a temporary repository, or expand the methodology unless the user explicitly asks or one concrete unresolved fact blocks the edit.
- Select one root cause, apply one bounded patch, then run exactly one combined validation pass covering only changed artifacts. If it passes, stop immediately and hand off; do not perform reassurance checks.
- Do not update the same rule in every layer by default. Put the decision rule in `AGENTS.md`, domain-only detail in the Skill, and deterministic behavior in the script. Update another layer only when its behavior would otherwise contradict the fix.
- The repository task guard is not required for maintenance of the guard itself or its instruction files. Preserve unrelated dirty files and do not commit/tag unless the user explicitly requests it or this maintenance is already an isolated task-owned change.
- Maximum normal tool sequence: one inspection call, one patch call, one combined validation call. A fourth call requires a failed validation or a concrete blocker, and the reason must be stated before running it.

- A small bug is `quick-fix` by default. Do not promote it to architecture, broad research, or native work merely because more investigation is possible.
- Lane names describe risk and workflow only. They do not impose elapsed-time, changed-file, cycle-count, checkpoint, or replan gates.
- Optimize for shortest elapsed time by removing redundant exploration, repeated commands, speculative scope, and low-value validation. Never gain speed by dropping required behavior, risk-driven verification, rollback, or the requested completion target.
- Under a user-stated time constraint, never repeat a successful or otherwise conclusive check, and never expand research after the available evidence can decide the approved implementation. A retry requires a relevant edit or an inconclusive result; broader research requires one named unresolved fact that can materially change the decision.
- When the user states a time budget or deadline, treat it as the execution target for the current turn and reserve roughly the final quarter for verification, documentation, commit, tag, and handoff. Choose one shortest evidence-backed route, run each expensive build/test at most once unless a relevant edit or an inconclusive result requires a retry, and stop optional research or cleanup before the budget is exhausted. Keep all code, lock, artifact, and task-document changes for one approved unit in one guard session and one commit when possible; only make a second documentation-only closure commit when an unavoidable post-commit ID/tag must be recorded, with no extra build or research pass. This routing rule never lowers correctness, rollback, or completion requirements.
- Classify command failures before asking for approval: a repository file-mode or invocation error is fixed by using the correct in-scope invocation once (for example `bash ./gradlew`), while sandbox/network/permission errors are the cases that warrant an escalation request. Do not spend a second attempt or approval round on the wrong failure class.
- Do not widen declared behavior or paths without explicit user approval. Split genuinely large work into independently useful units while preserving the original completion target.
- Except for the governance-maintenance fast path above, run `bash .codex/scripts/task_guard.sh start --id <task-id> --mode <lane> --scope <path>...` before code edits. `check` is an optional read-only safety audit; it is not required after each cycle, and `finish` performs the final safety check itself.
- A timeout may bound one potentially hung command; it must not bound the task. Diagnose the timeout and continue with a safer, narrower, or resumable command.

## 2. Scope is closed by default

- Modify only the declared paths and behavior needed for the completion sentence. No unrelated refactor, cleanup, formatting sweep, dependency upgrade, generated-file churn, or speculative abstraction.
- A failing unrelated test, warning, or nearby defect is not part of the task. Report it; do not fix it unless it blocks the requested result and the user approves the expansion.
- Preserve every file dirty before task start. Never include an initially dirty path in task scope or a task commit unless the user explicitly assigns that work and it has been isolated safely.
- If the proposed fix crosses a new module, changes public behavior/API, or changes dependency or binary ownership, narrow it to the smallest useful unit. Ask the user only when that unit expands the authorized behavior or paths.

## 3. Search and diagnosis must earn their cost

- For a bug, follow: reproduce or establish evidence -> inspect the exact path and callers -> form one falsifiable cause -> make the smallest fix -> run one targeted verification.
- Search locally first with exact symbols/errors. Internet, upstream history, papers, broad issue searches, and whole-repository archaeology are escalation steps, not defaults for `quick-fix`.
- Expand search only when the current evidence cannot decide the next action. Use at most two query reformulations for a quick fix and three for one material upstream question; prefer primary code/docs/issues over repetitive posts.
- Capture a command's full output once and filter/read that saved result. Do not rerun the same test or build with different output filters.
- Run each final syntax/lint/test check once. Repeat it only after a relevant edit or when the first result is inconclusive; never re-check an unchanged successful result for reassurance.
- After two failed attempts with the same hypothesis, discard it and choose a materially different path. Repetition without new evidence is prohibited; task completion remains required.

### Reference-first development (user-supplied working repositories)

When the user supplies a repository that implements the requested capability or fixes the reported defect, treat that repository as the primary technical reference, not optional background. This is a targeted exception to local-first search for the supplied reference; all scope, authorization, mandatory design-research, licensing, rollback and risk-based verification rules remain in force.

- Inspect the current relevant upstream revision, its actual source, dependencies, relevant commits/tests, and the complete feature call/data flow from entry point to observable output. Pin the evidence to a full commit ID where available. A README, search snippet, isolated function, or advertised feature is not sufficient evidence of working behavior. Distinguish upstream claims, source inspection and independently verified behavior.
- Trace the equivalent WebHTV path and compare concrete symbols, contracts, inputs/outputs, runtime assumptions and failure evidence. Identify the first material divergence and its root cause before editing. Check whether the current project already has an equivalent or partial implementation.
- Prefer, in order: direct reuse; faithful port of the necessary complete core logic; interface/runtime adaptation; a narrowly justified hybrid; independent reimplementation only when the preceding approaches are unsuitable. Combine porting and adaptation when necessary. Explain any rejected viable reference approach with concrete technical, licensing or compatibility evidence. A different implementation language alone is not a reason to reject a port.
- Check license compatibility, attribution/provenance, dependencies, platform/runtime support, security and maintenance cost before reuse. Do not introduce external services, new runtimes, dependencies or native/App changes beyond the approved scope. Use supported interfaces and respect authorization and content-access restrictions.
- For shared source integrations, preserve a single compatible Python or JavaScript source across iOS and Android wherever required; do not assume the Android host App can be changed. Preserve existing working features and player behavior, and do not split implementations by platform without a demonstrated need and approval.
- Fix the underlying failure rather than repeatedly guessing endpoints/parameters, accumulating speculative fallbacks, suppressing errors, silently downgrading quality, reducing episode coverage or removing working features. A legitimate fallback must be explicit, bounded and must not be reported as meeting a higher acceptance target. After two failed attempts with the same hypothesis, use the existing diagnosis rule to change course based on evidence.
- Define observable acceptance criteria before implementation. For playback/source changes, verify the affected end-to-end flow (catalog/search/detail where affected, episode coverage, requested versus actual quality, playback start and sustained decoding, seeking, and AVPlayer/MPV and Android compatibility where required). Include focused regression checks for existing affected behavior. Select representative scenarios proportional to risk; do not rerun conclusive checks without a relevant change. Compile success, syntax checks, a resolved URL, API success or HTTP 200/206 alone are not proof of playback.
- Record completion as distinct evidence levels: L1 source analysis; L2 implementation; L3 compilation/targeted unit checks; L4 integration/regression checks; L5 observable acceptance on the required runtime(s). Mark each applicable gate passed, failed, not applicable (with reason), or unverified. Do not equate a lower level with full functional repair. Where device access or another external prerequisite is unavailable, complete all in-scope checks possible, report the precise blocker and remaining acceptance scenario, and never invent device results.
- Resolve in-scope failures proactively and rerun only the affected verification after a relevant fix. Stop speculative repetition, preserve safe rollback, and report concrete blockers rather than shifting avoidable debugging to the user. Do not announce full completion while an applicable acceptance gate is failed or unverified. User-confirmed behavior can satisfy its corresponding acceptance scenario under the existing explicit-closure rule.
- For material requirements or upstream stages subject to the mandatory design-research gate, integrate this reference comparison, selected reuse strategy, acceptance evidence and rollback into the existing task document. Do not create duplicate plans or weaken required approval gates. Record the reference revision and evidence in the final handoff for smaller fixes as well.

## 4. Verification is risk-based and minimal

- Start with the cheapest deterministic check that can falsify the change: focused unit test, compilation target, static check, or one representative device scenario.
- One conclusive pass is enough unless the change concerns flakiness, concurrency, performance variance, native lifecycle, ABI, or device-specific behavior.
- Do not run full Gradle matrices, all ABIs, native rebuilds, broad device suites, fuzzing, or unrelated tests unless the changed contract requires them or the user requests them.
- Do not weaken a failing gate. Classify the failure as regression, environment, or stale expectation. Expand work only if fixing it is within the declared scope.
- Quality floor: do not trade away existing behavior, correctness, security, compatibility, material performance, or task completion merely to meet the clock. Time pressure removes redundant work; it never authorizes an unverified shortcut.

### Ponytail review (required when available)

- "Optional" means availability-dependent, not discretionary (repository owner, 2026-10-01). If the current agent/runtime exposes Ponytail (for example the `ponytail:ponytail-review` skill), run it on the final diff of every code change before reporting that change as ready, apply its findings that fit the approved scope or record them for the user, and record the result in the task document. A pre-implementation Ponytail pass is still optional.
- If Ponytail is unavailable, skip it and continue with the task. Its absence must not block functional edits, verification, commits, builds, packaging, or an otherwise authorized release.
- Never claim Ponytail ran when it did not, and never record an available Ponytail as skipped. Record `Ponytail: unavailable / skipped` only when the environment lacks it.
- This rule does not relax the task guard, mandatory design-research gate where applicable, risk-based verification, scope/rollback rules, or the user's separate authorization requirements for push/tag/package/publish.

## 5. Context recovery

- Create a durable checkpoint only when a task is genuinely likely to cross a session/compaction boundary, before a risky long-running operation, or when changing functional stage/repository. Never require it because of elapsed minutes, cycle count, or changed-file count.
- A checkpoint records objective, lane/scope, branch/HEAD, protected dirty paths, completed evidence, files changed, verification/result, unresolved risk, rollback anchor, and exactly one next action.
- For long-lived work, update the relevant tracked document with `apply_patch`; the task guard does not own or force progress checkpoints.
- For a task expected to survive session/compaction, create one task-owned `docs/<task-id>-<slug>.md`. Keep a short top or tail `Recovery anchor` containing the objective and acceptance criteria, plan status, current files/symbols, completed actions and results, unverified worktree edits, unresolved risks, and exactly one next action.
- Update the recovery anchor when material state changes or immediately before a likely compaction/long-running operation. The conversation plan is transient; the task document is the durable execution state.
- After compaction or resumption, recover in this order: workspace and Git evidence (`git status`, branch/HEAD, scoped diff) -> the latest recovery anchor/task document -> the compaction summary -> older conversation plan. Reconcile discrepancies and preserve existing unverified changes.
- Once recovery is reconciled, execute the documented single next action. Do not restart planning, repeat completed repository-wide searches, reread completed code paths, or discard partial edits unless the workspace or task document proves they are invalid. Never reconstruct exact hashes or decisions from memory.

## 6. The atomic commit is part of code completion

- One task guard session equals one atomic logical change. If a task needs another logical commit, finish this unit and start a new guard session.
- A code change is not complete until its targeted verification is recorded and its task-owned files are committed atomically. **Recovery tags are opt-in since 2026-09-16 by the repository owner's decision** (「以後commit不用tag」); do not create one unless the user asks for it in the current task.
- **Explicit closure fast path:** when the user confirms the tested behavior is acceptable (for example, “没问题”, “通过”, or equivalent) and asks to commit or create a tag, that confirmation closes optional verification for the approved scenario. Stop immediately; do not capture more logs or screenshots, run adjacent-media/device cases, start another build/test, inspect upstream, perform reassurance checks, or broaden documentation before closing.
- After an explicit closure request, the next tool call must perform the closure unless one concrete unknown safety fact makes that impossible. The normal sequence is at most: one minimal patch to the existing task document only when required to record already-known results, then one `task_guard.sh finish` call that commits, then report the commit. Do not run a separate guard `check` or status/diff review, because `finish` already enforces scope. If the user did ask for a tag and the verified change is already committed, create it immediately without reopening documentation.
- Treat this as a latency-critical execution target: normally complete the requested local commit within 60 seconds and start the committing command in the first possible tool round trip. A direct command failure or genuine safety blocker is the only reason to exceed this target; report and fix only that direct cause. User confirmation never authorizes skipping an actually failed required gate, but a missing optional or neighboring test is not a blocker after the user accepts the observed behavior.
- When the same message also authorizes a push, push only what that message names — a branch authorization is not tag authorization — after local closure. Do not fetch, compare, or revalidate first unless the push itself reports a conflict or rejection.
- Finish with `bash .codex/scripts/task_guard.sh finish --verified <evidence> --commit-message <message> --no-tag`. The script must stage only task-owned paths; never hand-stage unrelated dirty work. **Pass `--no-tag` by default** and omit it only when the user asked for a recovery tag for this task.
- When a tag *was* requested, omit `--no-tag` and the script creates `recovery/<task-id>/<timestamp>` itself with one local, non-interactive `git tag -a` and signing disabled. Do not insert builds, tests, searches, network calls, repeated diff reviews, or redundant tag checks between commit and tag. Treat a successful tag command as sufficient; if it fails, capture the error once, fix its direct cause, and retry only after the command materially changes.
- If verification fails, scope overlaps pre-existing dirty work, or a safe atomic commit cannot be formed, do not commit. Record durable state when needed and report the exact blocker.
- Assessment-only work does not authorize production edits. A tag, when one is requested, points only to a committed, verified state. Never push commits/tags, move a published tag, rewrite history, or publish artifacts without explicit authorization.

## 7. Best-practice design research

The mandatory design-research gate below applies repository-wide to every material new feature, optimization, architecture, compatibility, security, dependency, or cross-module requirement, as well as every upstream merge candidate. Use the relevant domain Skill when one exists. Simple text/configuration changes and narrowly localized fixes with an already established design are exempt unless the user explicitly requests research.

## 8. Upstream and player dependency work

For FFmpeg, media/Media3/nextlib, Exo, mpv, mpv-android, libplacebo, JNI, native binaries, locks, patches, or binary packaging, read and follow `.codex/skills/upstream-integration-governor/SKILL.md` and only the references it marks for the current lane.

`.codex/skills/upstream-integration-governor/` is the runtime canonical copy for this repository. `webhome-devkit/skills/upstream-integration-governor/` is a reference/distribution mirror for other developers and is not an additional instruction authority or loading path. Whenever the canonical Skill changes, update the mirror in the same governance-maintenance task and validate that the mirrored files are byte-identical; never let the two copies evolve independently.

### New-session routing for the upstream merge plan

- The user does not need to paste a bootstrap prompt. Treat short requests such as `下一个任务`, `继续上游播放器依赖合并计划`, `梳理新的上游更新`, or equivalent wording as sufficient invocation of the upstream Skill. The expected branch for this repository plan is `fongmi-sync`; inspect the actual branch/HEAD and preserve every pre-existing dirty path before any mutation.
- Unless the newest user message explicitly approves implementation, the first response is assessment-only and read-only. Fully read `README.md`, this file, the active `docs/upstream-player-dependency-merge-assessment-*.md`, and only the task documents directly related to the candidate. Use the assessment ledger, Git history, and current code to choose the next genuinely unfinished and unimplemented task in the order `Exo -> MPV -> common`.
- Before proposing work, determine whether another commit already implemented it, partially covered it, superseded it, or made it irrelevant. Recommend `忽略` directly when it is already covered or has no current product value; do not relabel it as new implementation work.
- Explain the user-visible playback capability in ordinary language. Include all related repositories and full 40-character commit IDs, cross-repository relationships, benefits, disadvantages and risks, effects on existing behavior, compatibility, performance and package size, best-practice status, required WebHTV adaptation, a clear `实施`/`暂缓`/`忽略` recommendation, and the smallest staged implementation and verification plan.
- Use this first-response shape and then stop for explicit approval: `任务编号和名称`, `所属分类`, `要实现的实际能力`, `当前项目已有实现`, `涉及仓库及完整 commit ID`, `收益`, `缺点与风险`, `与现有功能的关系`, `建议`, `最小实施步骤`, `预计需要的验证`. Do not modify code, locks, patches, artifacts, or runtime behavior during this selection response.
- A later explicit `开始实施` authorizes only the unambiguous currently recommended task. Treat all existing behavior, compatibility and material performance as acceptance contracts: the implementation must not knowingly cause direct or indirect regressions or reduce current performance. Adapt or reject the upstream design when needed, use the narrowest risk-proportionate verification, and do not claim completion while a material regression risk remains unresolved.

- Assessment and implementation are separate authorities. Enumerate every in-scope upstream commit with a full 40-character ID and a disposition; never implement an unapproved stage.
- Group related cross-repository behavior into independently reversible `Exo`, `MPV`, or `common` stages. Preserve the decision/implementation order `Exo -> MPV`.
- Continue the active assessment from `docs/upstream-player-dependency-merge-assessment-2026-08-20.md`; do not redo completed analysis unless source heads or material evidence changed.
- Resolve every actionable stage to the stable task ID recorded in the assessment index before creating or updating task documentation. Use the existing families `E*`/`E*-*` for Exo, `E-SP*` for Exo performance, `P*`/`P*-*` for MPV, and `C*`/`C*-*` for common work. Never renumber, recycle, or replace an assigned ID with a generic sequence.
- One started upstream task has exactly one durable file named `docs/<TASK-ID>-<slug>.md`. That file owns the task's best-practice research, local-code review, decision, implementation history, repeated fixes, verification, commits/tags, rollback, current status, and next action. Append later work to it; do not create parallel `plan`, `assessment`, `implementation`, `fix`, or dated follow-up files for the same task.
- The assessment document is the sole exception: it remains the cross-task index and exhaustive upstream commit ledger. It links each active task to its unique document but does not replace that document's implementation record.

### Mandatory design-research gate

Before changing code, locks, build scripts, patches, artifacts, or runtime behavior for any upstream candidate or material new requirement, complete a decision-ready best-practice review. A material requirement includes a new user-facing capability or a change to architecture, performance, playback behavior, startup/seek, decoder or renderer selection, network/proxy handling, compatibility, native/binary packaging, public API, security, data ownership, or a cross-module contract.

- Before implementation, create or update the task's unique `docs/<TASK-ID>-<slug>.md` and link it from the assessment index. Its best-practice section is the durable plan; do not create a second `plans/` document or treat a chat response as the record.
- Search every applicable evidence class: exact upstream source/commits/tests; official specifications and platform/project documentation; upstream PRs, issues, reverts, and maintainer discussions; mature related-project code and tests; and relevant papers, technical posts, blogs, benchmarks, or field reports. If a class is genuinely inapplicable, record the reason in the plan rather than silently skipping it.
- Read the actual sources, not search-result snippets. Record URL or repository path, revision/commit, access date, evidence grade, the supported claim, WebHTV applicability, caveats, and the decision impact. Use the configured proxy when network access is needed; if required research cannot be obtained, mark the stage incomplete and do not claim a best-practice conclusion.
- Review the current WebHTV implementation and call/data flow at concrete file and symbol locations. Identify existing equivalent or partial behavior, local safeguards, consumers, build reachability, and any later local fixes before selecting a design.
- The plan must compare at least `no change`, the unmodified upstream approach, and a narrow WebHTV-adapted approach (plus other credible alternatives when relevant). Explicitly decide whether to optimize, correct, supplement, or reject the upstream proposal for this project, and explain the tradeoffs for correctness, compatibility, performance, quality, lifecycle, ABI, security, provenance, maintenance, validation, rollout, and rollback.
- Do not implement until the plan contains a recommendation, acceptance criteria, and rollback path and the user explicitly approves the proposed stage. Keep research bounded to one decision-shaped question at a time: stop when additional sources no longer could change the design or decision, and record the unresolved gate instead of browsing aimlessly.

## 9. Enforcement boundary

`AGENTS.md` is an instruction layer, not a security boundary. The task guard only enforces declared paths, protected initial dirty files, branch/HEAD stability, atomic task commits, and recovery tags when invoked. It does not enforce elapsed time, cycle counts, changed-file limits, checkpoints, replans, or state archives. Git hooks are not the primary mechanism because ordinary clones do not reliably enable tracked hooks and client hooks can be bypassed. CI remains the correct place for organization-wide mandatory checks.
