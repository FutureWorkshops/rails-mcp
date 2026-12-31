---
name: security-sweep
description: >
  Security sweep of the rails_mcp engine and every MCP server (host app) in a
  GitHub account that uses it as an engine. Finds the hosts, audits each repo
  (dependencies and advisories, brakeman, the host security responsibilities
  in the engine README, engine pin and drift from the generator, CI and GitHub
  security settings) and each live deployment (script/security-check, platform
  config), then writes a findings report with a prioritised plan and
  recommendations and STOPS for approval. Only after approval does it upgrade
  all dependencies and fix findings, on branches with pull requests, engine
  first. Invoke via /security-sweep <github-owner>, or on "security sweep",
  "check all the MCP servers for security issues", "audit the engine and its
  hosts", "upgrade dependencies across the MCP servers".
argument-hint: "<github-owner> [--scheduled] [domain=app ...]"
compatibility: "Requires: git, gh (authenticated, with read access to the owner's repos), Ruby and Bundler, Python 3.9+ and curl for script/security-check, a local Postgres for running specs. Optional: the Heroku CLI (or the host platform's CLI) for deployment checks, gitleaks or trufflehog for secret scanning."
---

Run a security sweep across the `rails_mcp` engine (this repo) and every host
app in one GitHub account that uses it. This is an authorised review of
systems the user owns or maintains.

The sweep has two halves with a hard gate between them:

1. **Audit and plan** (Phases 0 to 3): read-only. Change no code, config,
   data or platform settings. Never push, never open a PR.
2. **Upgrade and fix** (Phases 4 and 5): only after the user approves the
   plan, and only the parts they approve.

Never print secret values anywhere: not in chat, the report, commits or PR
bodies. Show only names, prefixes and whether something is set.

Some commands print secret values as a side effect, and their output lands in
the session transcript whatever happens next. Never run them, and never let a
subagent run them:
- `heroku releases:info` (it lists the release's config vars with values;
  use `heroku releases` and `heroku releases:output` instead);
- `heroku config` without `--json | jq 'keys'`, and `heroku config:get`;
- `heroku run env`, `heroku run printenv`, or anything else that dumps the
  environment;
- `bin/rails credentials:show` or `credentials:edit`;
- `git log -p`, `git show` or `git diff` in a host repo without
  `--no-textconv --no-ext-diff`: Rails apps set a `rails_credentials`
  textconv that decrypts credentials files into the diff whenever the key
  is present (two audits on 2026-12-30 triggered it by accident);
- `heroku pg:credentials:url` and `heroku pg:psql` with a query that
  returns a secret column.
If a value is printed anyway, say so at once, name the secret (never the
value), and put its rotation at the top of the plan.

## Arguments

- `$1`: the GitHub owner (user or organisation) whose repos to sweep. If it's
  missing, ask for it. You may offer the owner of this repo's `origin` remote
  as a suggestion, but never assume it.
- Any further arguments of the form `domain=app` are live deployments to
  check (the same format as `script/security-check`). If none are given,
  Phase 0 works them out and confirms them with the user.
- `--scheduled`: an unattended run (see below).

## Scheduled runs

With `--scheduled` nobody is watching, so the sweep must never wait for an
answer:
- Ask no questions. Where a phase says to confirm or ask, decide as follows
  and note the decision in the report's Scope section.
- Deployments: use the `domain=app` arguments; without them, reuse the
  deployment list from the newest earlier report. A host with neither is
  audited without live checks.
- Always pass `--skip-throttles`.
- Never clone into the user's directories: a host with no local checkout is
  cloned into the scratchpad instead, and removed at the end.
- Run Phases 0 to 3, write the report, then also write `SUMMARY.txt` next to
  it: three lines at most (counts by severity, what's new or reopened since
  the last sweep, the report's full path). Stop there. Never start Phase 4.
- Make no change outside the scratchpad and the report folder: no pushes,
  PRs, issues, comments, platform config or GitHub settings.
- If a step fails (a tool missing, an expired login), record it under Scope
  as skipped with the reason and carry on.

## Phase 0: Scope

1. **The engine.** `ENGINE_DIR=$(git rev-parse --show-toplevel)`. Get the
   engine's own GitHub name with `gh repo view --json nameWithOwner` (it may
   live in a different account from `$OWNER`), its version from
   `lib/rails_mcp/version.rb`, and its latest release with
   `gh release list -R <engine> --limit 5`.

2. **Find the hosts.** A host is any non-archived repo in `$OWNER` whose
   `Gemfile` declares the `rails_mcp` gem. Use two methods and merge the
   results, because code search only indexes default branches and can lag:
   ```sh
   gh search code rails_mcp --owner "$OWNER" --filename Gemfile \
     --json repository --jq '.[].repository.nameWithOwner' | sort -u
   gh repo list "$OWNER" --limit 1000 --no-archived --language Ruby \
     --json nameWithOwner --jq '.[].nameWithOwner'
   # for each repo from the second list:
   gh api "repos/$REPO/contents/Gemfile" --jq .content | base64 -d | grep -n rails_mcp
   ```
   Exclude the engine repo itself. Also report repos that mention
   `rails_mcp` but are archived, or pin it by `branch:` or `path:`, since
   those are findings in their own right.

3. **Local checkouts.** Look for each host next to the engine
   (`$(dirname "$ENGINE_DIR")/<repo name>`) and in any directory the user
   names. For each:
   - missing: list it and ask before cloning (`gh repo clone` into the
     engine's parent directory);
   - present: `git fetch`. If the working tree is clean and on the default
     branch, `git pull --ff-only`. Otherwise don't touch the user's work:
     audit a temporary worktree of `origin/<default branch>` in the
     scratchpad, and remove it at the end.
   Record each repo's default branch and audited commit SHA.

4. **Deployments.** For each host, work out where it runs. Look at
   `app.json`, `Procfile`, git remotes, the README and `CLAUDE.md`, and the
   platform CLI if it's installed (for Heroku: `heroku apps --all`,
   `heroku domains -a <app>`). Build the `domain=app` list and confirm it
   with the user, along with one question: may the live check run the
   throttle checks? They write rows and throttle the user's IP (see the
   engine README, **Checking a live host**). Default to `--skip-throttles`.

5. **Earlier sweeps.** Read the newest `tmp/security-sweep/*/REPORT.md` in
   `ENGINE_DIR`, if one exists. Every item it left open must be re-verified
   and reported as still open, fixed or changed, not rediscovered as new.

Show the user the scope (engine version and latest tag, each host with its
pinned engine tag, local path and deployment) before going on.

## Phase 1: Audit the engine

Work in `ENGINE_DIR`. Read `README.md` (especially **Security
responsibilities of the host**), `BUILDING_A_HOST.md` and `CHANGELOG.md`
first: they are the security contract every host relies on.

- **Dependencies.** `bundle install`, then
  `bundle exec bundler-audit check --update` and `bundle outdated`. Every
  host inherits this dependency tree, so an advisory here is an advisory in
  every host. Check the gemspec constraints (`rails`, `doorkeeper`,
  `rack-attack`, `required_ruby_version`) against current releases, and
  `.ruby-version` and the Rails line against their end-of-life dates
  (`https://endoflife.date/api/ruby.json`, `.../rails.json`).
- **Code review.** Trace real code paths, not comments. Cover at least:
  dynamic client registration and redirect URI rules
  (`lib/rails_mcp/redirect_uris.rb`, the clients controller); the authorize
  flow, PKCE and consent; refresh token policy and identity checks
  (`lib/rails_mcp/refresh_token_policy.rb`, `identity_check.rb`); the MCP
  controller (auth before body parsing, body cap, query-string tokens, batch
  handling, per-tool scope checks); the `Authentication` concern (session
  lifetime, `return_to` and open redirects, fixation); the SSO callback and
  login activity (no failure reasons or email addresses leaking); log
  parameter filtering; Rack::Attack defaults; error reporting (no tool
  arguments or tokens reaching the reporter); SQL built by interpolation and
  any `html_safe`/`raw` in views.
- **Generator templates.** The templates in
  `lib/generators/rails_mcp/install/templates/` and `templates/new_host.rb`
  become each new host's security baseline. Check they implement every row
  of the README's host-only table, and that `RAILS_MCP_TAG` in
  `templates/new_host.rb` matches the latest release.
- **Tests and CI.** `bundle exec rspec` (see README, **Running the engine
  specs**). Check `.github/workflows/`: bundler-audit runs, the weekly run
  exists, and the latest runs passed (`gh run list --limit 10`). Note
  actions pinned by tag rather than SHA.
- **GitHub settings.** Open Dependabot, code scanning and secret scanning
  alerts (`gh api repos/<engine>/dependabot/alerts?state=open`, and the same
  for `code-scanning/alerts` and `secret-scanning/alerts`; a 403 or 404
  means the feature is off, which is itself a finding), and default branch
  protection (`gh api repos/<engine>/branches/<branch>/protection`).
- **Secrets in the repo.** Run `gitleaks detect` or `trufflehog git` if
  installed. Otherwise check `git ls-files` for key and credential files and
  grep tracked files for token-shaped strings.

## Phase 2: Audit each host

With more than two hosts, audit them in parallel: one subagent per host,
launched in a single message. Give each one this brief, filled in, and tell
it the audit is strictly read-only, that it must never print secret values,
and the commands it must never run (the list above, copied into the
brief):

> Audit the rails_mcp host app at `<path>` (`<owner/repo>`, commit
> `<sha>`), deployed as `<domain>=<app>`. The engine is at `<ENGINE_DIR>`;
> its README section "Security responsibilities of the host" and
> `lib/generators/rails_mcp/install/templates/` are the baseline. Report
> each finding with severity, file:line or command evidence, and a
> one-line fix, covering the checklist below. Change nothing.

The checklist, for each host:

- **Engine pin.** Gemfile and `Gemfile.lock`: pinned by `tag:` (a `branch:`
  pin or no ref is a finding), which tag, how far behind the latest release,
  and every CHANGELOG "Upgrading" step between the two that the host hasn't
  done yet.
- **Dependencies.** `bundle install`, `bundle exec bundler-audit check
  --update`, `bundle outdated`, `bin/importmap audit` if importmap is used,
  `npm audit` if there's a `package.json`. Ruby and Rails against
  end-of-life dates, and against what the engine supports.
- **Static analysis.** `bundle exec brakeman --no-pager -q`, and `bin/ci` if
  present (note anything failing, and whether `bin/ci` actually runs specs,
  rubocop, brakeman and bundler-audit, as README row 14 requires).
- **Host-only responsibilities.** Verify every row of the README's host-only
  table (rows 1 to 14, including 8a) with file:line evidence: Faraday
  timeouts, `reset_session` before sign-in, `ENV.fetch("APP_HOST")`, the
  CSP, `config.hosts`, HSTS preload, `force_ssl` without `assume_ssl`,
  Doorkeeper `force_ssl_in_redirect_uri` and `access_token_methods`,
  Rack::Attack with `RailsMcp::RackAttackDefaults.apply!`, error monitoring
  with scrubbing, OAuth `state` validation, `with_lock` around token
  refresh, credentials keys not in git, and `bin/ci`.
- **Generator drift.** Diff the host's security files against the current
  generator templates (`config/initializers/doorkeeper.rb`,
  `rack_attack.rb`, `content_security_policy.rb`, `rails_mcp.rb`,
  `config/environments/production.rb`, the OAuth controllers, the client
  service). Report only drift that weakens security or that the host is
  missing from a newer template.
- **Error monitoring standard.** `config/initializers/sentry.rb` and
  `spec/initializers/sentry_spec.rb` match the generator templates apart
  from host-specific excluded exceptions and extra scrubbing: errors only
  (no tracing, profiling, logs, metrics, sessions or breadcrumbs), no
  default PII or local variables, request data scrubbed. Any loosening is a
  finding unless the privacy policy covering the host (Groundwork's, or the
  host's own page) says Sentry receives that data. On the platform, check
  that `SENTRY_DSN` is set and that no `SENTRY_TRACES_SAMPLE_RATE` or
  `SENTRY_PROFILES_SAMPLE_RATE` config var is left over.
- **Host rules.** The rules in the generated `CLAUDE.md`: no override of
  `callback` in the SSO controller without `super`, no tokens in logs, errors
  or tool output, redirect hosts added through
  `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS` and not by loosening code, no
  monkey-patches of engine classes.
- **Tools.** Each tool's name prefix matches what it does (a write tool
  named like a read gets read scope), tools only reach the connection of the
  signed-in user, and responses don't return tokens or more data than the
  model needs.
- **Tests, CI and GitHub settings.** As for the engine: specs pass, CI and a
  weekly run exist and are green, open Dependabot, code scanning and secret
  scanning alerts, branch protection, secrets in the repo.
- **Deployment (read-only).** For Heroku: `heroku apps:info`, the stack and
  whether it's supported, `heroku config -a <app> --json | jq 'keys'`
  (names only) against the README's deployment checklist (`APP_HOST`,
  `RAILS_MASTER_KEY`, error reporter DSN), `heroku addons` (database plan
  and version, the scheduler for `bin/rails rails_mcp:daily`), and
  `heroku ps`. For another platform, the equivalent. Also note whether a
  merge to the default branch deploys automatically: it decides how the
  upgrade PRs must be handled.

## Phase 3: Live checks, report and plan

1. **Live check.** Run `script/security-check` from `ENGINE_DIR` against
   every confirmed deployment in one call, with `--skip-throttles` unless the
   user agreed otherwise in Phase 0. Pass `--max-body domain=MB` for each
   host whose `mcp_max_body_bytes` isn't the 1 MB default (xero sets 6 MB).
   Every FAIL is a finding; list warnings too.

2. **Report.** Write `tmp/security-sweep/<YYYY-MM-DD>/REPORT.md` in
   `ENGINE_DIR` (`tmp/` is gitignored, so the report never gets committed).
   Save raw tool output (bundler-audit, brakeman, security-check) alongside
   it. The report has:
   - **Scope:** every repo with its audited SHA and engine tag, every
     deployment, what was skipped and why.
   - **Summary:** one table, one row per repo: open findings by severity,
     engine tag and lag, Ruby and Rails versions, CI status.
   - **Since the last sweep:** each previously open item, now fixed, still
     open or changed.
   - **Findings:** numbered `SS-1`, `SS-2`, and so on, most severe first.
     Each has severity (Critical, High, Medium, Low, Info), the repo or
     repos, evidence (file:line, command and output excerpt), impact in one
     or two sentences, and the fix. A finding in the engine that affects
     every host is one finding, not one per host.
   - **Dependencies:** per repo, each gem with an advisory or a major version
     behind: current, latest, advisory IDs, and whether the upgrade is a
     patch, minor or major.
   - **Recommendations:** improvements that aren't defects (CI hardening,
     enabling scanning features, process changes), each with its effort and
     benefit.
   - **Plan:** the ordered upgrade and fix plan. The engine always goes first,
     because hosts can only pick up engine changes through a new release
     tag. For each step: repo, branch name, what changes, how it's verified,
     the expected engine version bump (patch, minor or major per the
     README's **Versioning** rules), and whether merging deploys. Major
     upgrades (a Rails or Doorkeeper major, a Ruby minor, a platform stack)
     are separate steps from routine updates, so each can be approved on its
     own.

3. **Stop.** Give the user a short summary in chat: counts by severity, the
   top findings, the plan's steps and the report's full path. Then ask which
   plan steps to carry out (AskUserQuestion, multi-select). Do nothing more
   until they answer.

## Phase 4: Upgrade and fix (approved steps only)

General rules:
- One branch and one pull request per repo per approved step, from an
  up-to-date default branch. Never commit to the default branch directly.
- Never merge a PR, push a tag, publish a release, deploy, or change
  platform config or data without the user's explicit go-ahead for that
  action. If merging deploys, say so at the top of the PR body.
- Every commit passes the repo's checks first: `bin/ci` in hosts,
  `bundle exec rspec` and `bundle exec bundler-audit check --update` in the
  engine. If a check fails and the fix isn't obvious, stop and report rather
  than weakening the check.
- Don't weaken a security control to make an upgrade pass.

**Engine first.**
1. Routine updates: `bundle update`, then specs and bundler-audit. Widening a
   gemspec constraint (for example a new Rails major) changes what every
   host may run: do it only as an approved step of its own.
2. Fix the approved engine findings, each with a spec that fails without
   the fix.
3. Prepare the release as the README's **Versioning** section describes:
   bump `lib/rails_mcp/version.rb` and `RAILS_MCP_TAG` in
   `templates/new_host.rb`, and move the CHANGELOG's Unreleased entries
   under the new version. A change hosts must act on is a major release with
   an "Upgrading" checklist.
4. Open the PR. After the user merges it, ask before tagging the merge
   commit and creating the GitHub release; the hosts can't move until the
   tag exists.

**Then each host.**
1. Bump the `rails_mcp` tag in the Gemfile and follow every CHANGELOG
   "Upgrading" step between the old and new tags.
2. `bundle update` for everything else, and `bin/importmap` or npm updates
   where relevant.
3. Fix the approved host findings.
4. `bin/ci`, then open the PR. Its body lists the findings fixed, the
   dependency changes, any Upgrading steps done, anything the user must do
   by hand (platform config, scheduler jobs, privacy terms) and whether
   merging deploys.

If the user wants host updates before an engine release, do them as host-only
steps now and the engine bump as a follow-up step later.

## Phase 5: Verify

After the user has merged and deployed:
- re-run `script/security-check` against the same deployments;
- re-run bundler-audit on each default branch;
- update `REPORT.md` with each finding's status, and list what's still open
  with the reason (not approved, blocked, waiting on a deploy).

End with a short summary in chat: what was fixed, what's still open, and the
report's full path.
