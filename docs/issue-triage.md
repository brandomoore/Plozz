# Automated issue triage

The [workflow](../.github/workflows/issue-triage.md) owns assessment criteria,
label meanings, evidence and write limits. Treat public reports as untrusted
input. `min-integrity: none` lets the workflow read new contributors' reports;
it grants no trust or extra write access. Keep threat detection mandatory.

## Activate or change the workflow

1. Enable Actions. Store a fine-grained token only in the `COPILOT_GITHUB_TOKEN`
   Actions secret. Its owner needs Copilot access and **Account permissions →
   Copilot Requests → Read**.
2. Edit the workflow Markdown. Compile with the pinned extension and commit
   `issue-triage.lock.yml` alongside it. Don't edit the lock or run `gh aw init`.

   ```sh
   gh extension install github/gh-aw --pin v1.0.1
   gh aw compile issue-triage
   ```

3. On `main`, manually run **Issue triage** with publication off. Repeat
   after model, permission, trigger or output changes. Check both jobs use
   the configured model at high effort, inspect previews and check actual
   account usage. Desktop entitlement doesn't establish Actions access.
   Keep the inline detector and its explicit same-model retry list: the
   external detector drops effort and detection doesn't inherit fallback policy.
4. Set `PLOZZ_TRIAGE_PUBLISH=true` to allow writes from `main` and
   `PLOZZ_TRIAGE_ENABLED=true` for automatic runs. These are independent:
   disabling automatic runs alone doesn't make manual dispatch a preview.

For a bulk formatting preview run `python3 tools/format-triage-comments.py`.
Add `--apply` only to collapse automation details on workflow-owned comments.

## Reading assessments

Accept only `github-actions[bot]` comments marked `issue-triage`. Validate
the **Structured data** JSON against the workflow's supported schemas and
the issue number. Render strings as text, never HTML. Show the checked
revision and age. Missing, malformed or conflicting records mean **Not
assessed**. New substantive evidence means **Awaiting reassessment** until
checked. A single run can cover at most 20 issues.

Severity is reported impact, not confidence or commitment. No label doesn't
mean normal. One maintainer `severity override:` wins over automatic severity;
flag conflicting overrides. **Automatic** removes the override, not the
assessment. Use live issue state and [delivery receipts](discord-bridge.md#delivery-gated-issue-resolution)
for closure and shipment, never triage labels.
