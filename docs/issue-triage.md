# Automated issue triage

The **Issue triage** GitHub Actions workflow maintains evidence-backed
assessments of existing reports. It does not fix code, accept feature requests,
or close issues. GitHub issues remain the source of truth; these records can
also feed a public website board without creating another backlog.
The [Discord roadmap](discord-bridge.md#discord-roadmap) is a separate deterministic
view: its Planned/In progress stages are maintainer-owned, and delivery stages
require verified Apple availability. Triage labels never select those stages.

## What the status means

| Label | Meaning |
| --- | --- |
| `triage: needs evidence` | Specific missing information blocks investigation. |
| `triage: investigate` | There is an actionable report or code-supported hypothesis. |
| `triage: verify` | A specific relevant change needs affected-user confirmation. |
| `triage: backlog` | A feature request, not a commitment or delivery date. |
| `awaiting release` | Owned by the existing [delivery watcher](discord-bridge.md#delivery-gated-issue-resolution), not this agent. |

Each issue gets at most one current workflow-owned assessment comment, updated
in place. It records the reported app build, the evidence, and one next action.
Machine-readable records sit inside a collapsed **Automation details** section.
This section is **public**. New assessments include a hypothesis, a suggested
change or diagnostic, and a focused regression check. These are starting points
for a developer, not an instruction to implement or evidence of a passing test.
After safe outputs succeed, a deterministic formatting job adds only the
disclosure wrapper; it preserves the assessment, JSON and provenance exactly.
It never modifies human comments or other bots' records. To preview a bulk
presentation update, run `python3 tools/format-triage-comments.py`; add `--apply`
to update the workflow-owned comments in place.
Unknown builds stay unknown. Static code inspection is not reproduction, and a
merge is not delivery. New reports after a shipped fix remain actionable.

## Running and activation

This uses [GitHub Agentic Workflows](https://github.github.com/gh-aw/), not the
separate private-repository-only Copilot cloud automations product. Execution
runs on GitHub-hosted runners and does not require the maintainer's computer.

1. Enable GitHub Actions and configure the repository Actions secret
   `COPILOT_GITHUB_TOKEN` with a fine-grained personal access token. Its user
   needs a Copilot entitlement and **Account permissions > Copilot Requests >
   Read**. Never put the token in source, a workflow input, an issue, or a log.
2. Land `issue-triage.md` and its generated `issue-triage.lock.yml` on the default
   branch. Run **Issue triage** manually. With publication disabled, safe
   outputs appear only as previews in the Actions run; no labels/comments are
   changed.
3. Verify that both the assessment and threat-detection jobs actually resolve
   `plozz-astra` to GPT-6.3 Astra or newer at high effort, and inspect authentication, output quality
   and billed usage. Availability here is not guaranteed by desktop access.
   The primary job disables model fallback and token steering.
4. Set repository variable `PLOZZ_TRIAGE_PUBLISH=true` to permit label/comment
   updates from main. Set `PLOZZ_TRIAGE_ENABLED=true` to enable automatic
   triggers. Leave either unset to retain its corresponding safety gate.

Automatic triggers are pushes to main, new/edited/reopened issues, issue
replies, published releases, and a daily catch-up. The Discord bridge explicitly
dispatches a batch of changed open issue numbers because writes by the workflow
token do not trigger issue events. These are priority hints, not trusted input.
The catch-up still covers missed writes. Runs queue and process at most 20 assessments, with
oldest/unassessed reports reserved space. Initial backfill can therefore take
multiple runs. This is eventual refresh, not an instantaneous completeness
guarantee.

GitHub reads are restricted to `brandomoore/Plozz` with `min-integrity: none`,
so reports and replies from new community members are included. The default
public-repository `approved` integrity filter silently omits some of them.
This explicitly broadens readable input, not write authority or trust:
all report content remains untrusted, and output safety review stays required.

Only the four `triage:` labels, three automatic `severity:` labels and the workflow's own assessment comments can
be changed. Source, release state, issue state, assignments, milestones and
existing human labels (including severity overrides) are outside its write capabilities. A separate
threat-detection job must succeed before safe outputs are applied; detection
and workflow failures remain in Actions rather than creating more bug issues.

Both jobs resolve the workflow-local alias against the live Copilot catalog
on every run. It selects the highest numeric version matching `copilot/gpt-*-astra`,
not the general-purpose `auto` router. The analysis policy excludes known
pre-6.3 Astra IDs. A renamed flagship family requires a reviewed alias change;
an unavailable model, missing pricing or failed detection must not be treated
as a completed assessment.

The v1.0.1 compiler's external detector does not forward reasoning arguments,
so this workflow uses its supported inline detector. That path preserves
high effort. Detection does not inherit the primary sandbox's model policy;
its retry list requires a concrete model, so only `gpt-6.3-astra` is permitted
for retries, and delegation is disabled. The detector can still emit budget
notices; those are not permission to change models.

Actions execution and Copilot inference have separate billing rules. Verify
the account's model entitlement and usage; do not assume an unlimited desktop
model entitlement transfers to Actions.

The initial hosted previews found `mai-code-2-flash` in the credential's model
catalog, first without pricing and then rejected by the upstream service:
`no model endpoints available given user constraints`. Listing a model is not
proof that the credential can use it. No custom pricing estimate is retained.
Inference uses the token owner's Copilot entitlement. Consult that account's
billing for actual consumption rather than treating workflow estimates as an
invoice.

## Durable evidence and website consumption

The generated comment footer includes the workflow identity and a link to the
evidence run. The comment's **Structured data** JSON is the durable record.
Consumers must require the `github-actions[bot]` author and `issue-triage`
workflow marker, validate supported schema versions and matching issue number, and
treat all strings as untrusted text. Render text safely, never as raw HTML.

Records include `checked_sha`, `checked_at`, reported and last-reported app
builds, `last_report_at`, `status`, `assessment`, relevant source paths, public
evidence URLs and `next_action`. Version 2 uses arrays of individual strings for paths and
URLs. Version 3 adds `severity` and an evidence-backed `severity_reason`.
New version 3 records also include `hypothesis`, `proposed_change` and
`regression_check`; older records without these fields remain readable.
Version 1 used newline-separated strings; valid legacy records remain
readable, but malformed JSON must be reassessed, not guessed or repaired by
parsing fragments. Multiple escaped-newline-separated URLs can be misread by
the v1.0.1 publication sanitizer, so new records must retain the version 2 array format.
A new issue with no record is **Not assessed**, not implicitly confirmed or
fixed. Show assessment age and the inspected source revision. New substantive
replies or relevant code changes mean **Awaiting reassessment** until checked;
never relabel an old assessment as current just because the board refreshed.

The website board itself is a separate consumer in `brandomoore/plozz-website`;
this workflow does not deploy that site or grant cross-repository access.
Use live GitHub issue state and the delivery watcher's receipts for closure
and released-build information, not an AI inference.

## Severity and maintainer overrides

Severity describes reported user impact independently of assessment confidence
and roadmap commitment. The agent reads the full discussion, affected
configuration and practical workarounds, not just titles or keywords.

| Automatic label | Meaning |
| --- | --- |
| `severity: blocking` | A core task cannot be completed; no practical workaround is described. |
| `severity: major` | A core task is seriously impaired by slowness, failures or a substantial workaround. |
| `severity: normal` | Assessed impact does not meet those levels, including ordinary feature requests. |
| No severity label | Impact is not yet assessed or cannot be established. |

The website shows Blocking/Major badges and sorts these ahead of other active
items. Unmarked cards are not necessarily assessed as low impact. Delivery
stages remain governed by verified availability, never severity.

The maintainer can set `severity override: blocking`, `severity override: major`
or `severity override: normal` from the website card menu or GitHub.
Only one override should be present. It always wins over automatic labels.
Choosing **Automatic** removes the override; it does not erase the agent's
latest assessment. Triage has no write permission for override labels and
continues updating its own assessment even while an override exists.
Conflicting labels are surfaced as invalid data rather than guessed.

Legacy records without version-3 severity are reassessed through the existing
20-issue rotation; initial prioritization therefore fills in over multiple
successful runs. A failed or incomplete run is not a completed backfill.

## Editing the workflow

The Markdown file is the source of truth. Use the pinned authoring compiler:

```sh
gh extension install github/gh-aw --pin v1.0.1
gh aw compile issue-triage
```

Commit the Markdown and compiled lock file together. Do not hand-edit the
lock file or run `gh aw init` merely to update this workflow; repository-wide
agent configuration is unnecessary. After changing models, permissions,
triggers or outputs, run a publication-disabled preview before enabling
automatic writes again.
