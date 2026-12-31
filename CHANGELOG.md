# Changelog

All notable changes to the `rails_mcp` engine. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the engine uses [Semantic Versioning](https://semver.org): see README, **Versioning**. Hosts pin a release tag (`tag: "vX.Y.Z"`), never `branch: "main"`.

## [Unreleased]

### Security
- Development dependencies: nokogiri 1.20.0 (GHSA-gqcm-cgjr-rj43, GHSA-6hw9-9f4r-6qjx, GHSA-m2m9-x8hc-cr69) and rdoc 8.2.0 (GHSA-f2h7-gh53-jh39, GHSA-r7hm-9qmr-qfh4), plus patch and minor updates. These change only the engine's own lockfile, so hosts aren't affected: each host updates nokogiri in its own lockfile (2026-12-30 security sweep, SS-1).

### Changed
- The `/security-sweep` skill forbids `git log -p`, `git show` and `git diff` in host repos without `--no-textconv --no-ext-diff`, because the `rails_credentials` textconv decrypts credentials into the output when the key is present (SS-11).

## [2.1.0] - 2026-12-23

Backward compatible: hosts upgrade by bumping the tag, and nothing in their config has to change. The daily job does more from the first run after the upgrade, so read **Changed**. Fixes SS-2, SS-13 and SS-14 from the 2026-12-22 security sweep.

### Security
- **Daily leaver check (SS-2).** Until now the engine only noticed someone had left Groundwork when they next refreshed a token, opened a consent screen or signed in, so a leaver who never came back kept their name, email address and encrypted provider tokens here indefinitely. That contradicts the FW privacy policies, which keep them only while the Groundwork account is active. `RailsMcp::UsageReportJob` (`bin/rails rails_mcp:daily`) now asks the identity provider about every user not yet removed (`RailsMcp::LeaverCheck`), and for each leaver revokes every token, runs `on_user_deactivated`, deletes their connections and replaces their email address and name (`user-<id>@removed.invalid`, no name). The row and its Groundwork id stay, so tool-call and sign-in records keep their user and a returning person is matched on sign-in. Users the identity provider can't confirm are left alone, with one warning a run. If a run finds more leavers than `leaver_check_max_removals` (10), it removes none and reports `RailsMcp::LeaverCheck::TooManyLeavers`, so an identity provider that wrongly says everyone has gone can't wipe a host.
- **Sentry template keeps only safe headers (SS-13).** The generated `config/initializers/sentry.rb` used to drop only `Authorization` and `Cookie`, so `Referer` (with the OAuth authorize query string: client id, redirect URI, state) and `Origin` reached Sentry, though the privacy pages say requests go "without their query string". It now keeps only `Accept`, `Content-Length`, `Content-Type`, `Host`, `User-Agent` and `X-Request-Id`. The generated spec checks `Referer` and `Origin` are gone.

### Added
- Configuration: `check_leavers_daily` (default true), `leaver_check_limit` (1,000 users a run), `leaver_check_max_removals` (10).
- `script/security-check --max-body DOMAIN=MB` for a host that raises `mcp_max_body_bytes` (SS-14). The body test sends 10% over that cap, so xero (6 MB) no longer fails it on every run.

### Changed
- `rails_mcp:daily` now runs the leaver check between the usage report and the purges. A failed check is reported through `Rails.error` and the purges still run. It sends one request a user to Groundwork's `POST /oauth/user_status` each day.
- The `/security-sweep` skill lists the commands that print secret values (`heroku releases:info`, plain `heroku config`, `heroku config:get`, `heroku run env`, credentials commands) and forbids them, for itself and its subagents. The 2026-12-22 sweep printed one host's database URL and master key with `heroku releases:info`. It also passes `--max-body` for hosts with a larger cap.

### Upgrading
Nothing is required.
- Bump the tag. The first daily run after deploying asks Groundwork about every user and removes those who have left. To see who that would be first, run `bin/rails runner 'p RailsMcp::LeaverCheck.not_removed.map { |u| [u.id, RailsMcp::IdentityCheck.standing_for(u)&.status] }'` in a one-off dyno, which only reads.
- Copy `config/initializers/sentry.rb` and the changed example in `spec/initializers/sentry_spec.rb` from `lib/generators/rails_mcp/install/templates/` (the `headers` list and the `request.headers` line).
- A host whose `on_user_deactivated` deletes more than `user.connections` keeps doing so; the check calls it before deleting connections.

## [2.0.2] - 2026-12-18

Backward compatible: nothing in the engine changes, and hosts upgrade by bumping the tag.

### Security
- The generated `config/initializers/sentry.rb` replaces email addresses with `[email]` in messages, exception messages, the request URL, extra data and contexts, including inside nested hashes and arrays. Provider APIs put addresses in their error messages ("no mailbox for jo@example.com"), and the FW privacy policies promise Sentry receives at most an internal user or account number. Until now only `Basic`/`Bearer` credentials and filtered parameter keys were redacted, so an address in an error message reached Sentry.
- The generated `spec/initializers/sentry_spec.rb` has a new example that fails if the initializer stops doing this.

### Upgrading
Nothing is required, but every host should pick this up. Copy the `email` pattern, the new `redact` lambda and the `request.url` line from `lib/generators/rails_mcp/install/templates/config/initializers/sentry.rb`, wrap the `extra` and `contexts` filters in `redact.(...)` as the template does, and copy the new example from `spec/initializers/sentry_spec.rb`.

## [2.0.1] - 2026-12-18

Backward compatible: nothing in the engine changes, and hosts upgrade by bumping the tag. The generator's Sentry initializer becomes the standard every FW host now uses.

### Changed
- The generated `config/initializers/sentry.rb` sends errors only and nothing else, which is what the FW privacy policies promise: no performance tracing (spans), profiling, logs, metrics or session tracking, with `before_send_transaction`, `before_send_log` and `before_send_metric` hooks that drop any that get switched on by mistake. It also stops recording breadcrumbs (Active Support breadcrumbs carried SQL and cache keys, and the sign-in throttle keys hold IP addresses), stops collecting stack frame local variables, and redacts `Basic`/`Bearer` credentials and filtered parameters from messages, exception messages, extra data and contexts.
- The generator writes `spec/initializers/sentry_spec.rb`, which fails `bin/ci` if the initializer loosens.
- README (**Error monitoring**, host-only row 10) and BUILDING_A_HOST.md section 7 describe the standard.
- The `/security-sweep` skill checks each host's Sentry initializer, spec and config vars against the standard.

### Upgrading
Nothing is required. To match the standard, copy `config/initializers/sentry.rb` and `spec/initializers/sentry_spec.rb` from `lib/generators/rails_mcp/install/templates/`, keep any host-specific excluded exceptions or scrubbing, and remove `stackprof` from the Gemfile if it was only there for Sentry profiling.

## [2.0.0] - 2026-12-16

Major: one engine migration, which the release phase (`release: bin/rails db:migrate`) applies on deploy, and a refresh token used a second time is now refused where 1.6.0 could accept it. Read **Upgrading** before bumping the tag.

### Security
- A refresh token now works once (SS-9 from the 2026-12-16 security sweep). Up to 1.6.0 the engine created an `oauth_access_tokens.previous_refresh_token` column, which puts Doorkeeper in revoke-on-use mode: after a refresh the old refresh token stayed valid until the new access token was first used. Someone who stole a refresh token and used it before the victim's next call got a second token chain of their own, and the reuse was never detected. Without the column Doorkeeper revokes the old refresh token as part of the refresh, under a row lock, so two refreshes with the same token can't both succeed.
- Reuse detection now works without that window. Presenting a refresh token that has already been used is refused with `invalid_grant` and revokes every token the user holds for that client, including the chain the first use started. The loser of two refreshes that arrive at the same moment with one token is treated the same way (Doorkeeper's `InvalidGrantReuse`), since the engine can't tell which caller holds a stolen copy and leaving the winner's chain alive would let a thief who wins the race keep it. The user's tokens for other clients are left alone.

### Changed
- New engine migration `RemovePreviousRefreshTokenFromOauthAccessTokens` (`20261216100000`) drops `oauth_access_tokens.previous_refresh_token`. First it revokes the refresh tokens still waiting for their replacement's first use (matching values stored before tokens were hashed too), so no connection is left with two live refresh tokens. It locks the table while it does this, which takes milliseconds, so a dyno still running the previous engine can't add a waiting row in between; if it can't get the lock within 10 seconds it fails and changes nothing. `down` adds the column back, empty.
- README, **Standing at the identity provider**: the note about the reuse detection window is replaced by a description of one-time refresh tokens and what clients see. New row in **Already in the engine**.

### Upgrading

1. Bump the tag to `v2.0.0` and run `bundle update rails_mcp`. Don't copy the migration into the host: engine migrations run from the gem (README, **Migrations**). Run `bin/rails db:migrate` locally and commit the `db/schema.rb` change (`previous_refresh_token` disappears from `oauth_access_tokens`). Don't run `rails generate doorkeeper:previous_refresh_token`, which would put Doorkeeper back into revoke-on-use mode.
2. Deploy. The release phase runs the migration. Expect a short burst of errors in error monitoring (`ActiveModel::MissingAttributeError` or `PG::UndefinedColumn` on `previous_refresh_token`): from the moment the migration commits until the dynos restart onto 2.0.0, dynos still running the previous engine answer authenticated MCP requests and token requests with 500. Nothing is lost: a refresh that fails this way changes nothing and the client can retry with the same refresh token. The burst lasts as long as the restart, longer with Heroku preboot, so deploy at a quiet time.
3. What clients notice:
   - A connection that had refreshed but not made a call since loses its old refresh token to the migration. The client holds the new one, so nothing changes for it. Only a client that never received the new token (the refresh response was lost) has to reconnect.
   - From now on a refresh token can be used once. A client that retries a refresh with the same token after a network error or timeout, or sends two refreshes with one token at once, is refused with `invalid_grant`, all of that user's tokens for that client are revoked, and the user has to reconnect. Before 2.0.0 that retry succeeded. MCP clients answer `invalid_grant` by asking the user to reconnect, and generated hosts issue access tokens for 8 hours, so this should be rare.
   - Nothing else changes: normal refreshes, idle expiry and the standing check at the identity provider work as before.

## [1.6.0] - 2026-12-16

Backward compatible: hosts upgrade by bumping the tag. No migrations.

Fixes from the 2026-12-16 security sweep of the engine and its hosts.

### Security
- The rate limits can no longer be sidestepped by how a request is spelt. Every throttle in `RailsMcp::RackAttackDefaults` now matches the path with repeated and trailing slashes removed, so `/mcp/`, `//mcp`, `/oauth/register/` and `/groundwork/callback/` count against the same limits as the canonical paths. Rack::Attack already normalises the path inside a Rails app, so the FW hosts were covered in practice; the engine no longer depends on it. A `sso_callback_path:` given with a trailing slash now matches too.
- The per-token limit on `POST /mcp` reads the bearer token whatever the case of the scheme (`bearer`, `BEARER`), as Doorkeeper does. Before, a token sent as `bearer <token>` was authenticated but not counted against its 120 a minute, only against the per-IP limit. The key is still a SHA-256 digest of the token.
- The client's IP address can no longer be chosen with the `Forwarded` header. Rack reads `Forwarded` before `X-Forwarded-For`, and Heroku's router isn't known to strip a `Forwarded` header the client sends, so a client could pick the address the per-IP throttles and the sign-in history saw, and the scheme and host Rack reported. The engine now sets `Rack::Request.forwarded_priority = [:x_forwarded]` at boot. A host behind a proxy that writes `Forwarded` itself can set `config.trust_forwarded_header = true` to keep Rack's default.
- A 404 from Groundwork's user status endpoint no longer deletes a user's connections unless it is Groundwork's own answer. Any 404 counted as "this user has left", so a wrong `groundwork.base_url`, a renamed route or Heroku's "no such app" page during a domain move would have revoked every user's tokens and deleted their provider connections on their next refresh, consent or sign-in, which can't be undone. A 404 now counts as inactive only when its body is a JSON object with `"active": false`; any other 404 is unknown (reason "HTTP 404 without Groundwork answer"), which fails closed and deletes nothing.

### Fixed
- `POST /mcp` with a notification whose `method` isn't a string (`{"jsonrpc":"2.0","method":123}`) answered 500 and failed the whole batch. Such a notification is now ignored, and a request with a non-string or missing `method` gets JSON-RPC Invalid Request (-32600).
- Generator: the provider OAuth controller and client service made their token exchange, token refresh and userinfo calls with Net::HTTP's 60 second defaults, and the refresh holds the connection's row lock. Every call now has a 5 second open and 10 second read timeout, through a generated `app/services/http_form_post.rb` like the one the FW hosts already use.
- Generator: the provider OAuth controller put the exception message and the provider's `error` parameter in the flash. Both now show a fixed message, and the log line carries the exception class only.
- Generator: with `--skip-kamal`, Rails 8.1 writes `config.assume_ssl = true` uncommented, which turns `force_ssl` into a no-op behind Heroku's router. The generator now comments it out.
- `script/security-check` could pass a host missing some of the controls the README promises. "Token in query string refused" now needs exactly 400 and "1.1 MB body refused" exactly 413 (both accepted 401 before), and the HSTS check also needs `includeSubDomains` and `preload`. The throttle checks alternate each path with and without a trailing slash, with no extra requests.

### Added
- Generator: `gem "sentry-rails"` and `config/initializers/sentry.rb`, which does nothing without `SENTRY_DSN` and, with it, sends no default PII and drops request bodies, cookies, query strings and the `Authorization` and `Cookie` headers from every event. BUILDING_A_HOST.md said the generator wired up exception reporting, but nothing was generated. Existing hosts can copy the initializer from `lib/generators/rails_mcp/install/templates/config/initializers/sentry.rb`.
- `config.trust_forwarded_header` (default `false`), see Security.
- `script/security-check` checks that `POST /mcp/` and a lower-case `bearer` scheme with a fake token are refused with 401. Its header and the README say why PKCE is checked from the metadata only.
- README, **Standing at the identity provider**: refresh-token reuse detection has a window. In Doorkeeper's revoke-on-use mode the old refresh token stays valid until the new access token is first used, so a stolen refresh token used before the victim's next call is never detected. A later release will close it.

### Upgrading

Nothing is required. Two things to know:

- **Groundwork users deleted before Groundwork answers its 404 with JSON.** Until Groundwork's `/oauth/user_status` answers a 404 with `{"sub": "...", "active": false}`, a user deleted from Groundwork is blocked rather than cleaned up: their refresh gets 503 `temporarily_unavailable` (fail closed) and the consent screen asks them to try again, but their tokens and provider connections stay until Groundwork ships the change or someone runs `bin/rails rails_mcp:revoke_user[email]`. Users who are still in Groundwork but inactive (a member of nothing) answer 200 with `"active": false` and are cleaned up as before.
- **Error monitoring.** New hosts get the Sentry initializer from the generator. Existing hosts that have no reporter, or one without this scrubbing, should copy it and set `SENTRY_DSN`.

## [1.5.1] - 2026-12-07

Backward compatible: hosts upgrade by bumping the tag. No migrations.

### Added
- `script/security-check`, which tests deployed hosts from the outside: transport, host authorization, OAuth metadata and endpoints, the MCP endpoint, headers and cookies, exposed files, and the registration and SSO callback throttles. It exits 1 if any check fails. See README, **Checking a live host**.

### Security
- The engine removes `Rack::Runtime` from the host's middleware, so responses no longer carry an `X-Runtime` header. The header told anyone how long each request took, which helps timing attacks on sign-in and token checks, and no client needs it.

## [1.5.0] - 2026-12-06

Backward compatible: hosts upgrade by bumping the tag. One new migration, which the release phase (`release: bin/rails db:migrate`) applies on deploy.

### Added
- Sign-in history. `RailsMcp::OauthClientController#callback` records every sign-in attempt in a new `mcp_login_activities` table (`RailsMcp::LoginActivity`): success, or `invalid_state`, `provider_error`, `inactive` or `callback_error`; a keyed HMAC-SHA256 digest of the email address from userinfo, never the address; the user when known; the IP address; the user agent cut to 500 characters. Modelled on Groundwork's sign-in history (FutureWorkshops/Groundwork#91), without the `authtrail` gem. Nothing the person signing in sees has changed, and the failure reason never reaches a response or a log line. A failed write is reported through `Rails.error` and never stops a sign-in. See README, **Sign-in history**.
- `config.record_login_activity` (default `true`) switches the recording off.
- `RailsMcp::LoginActivity.for_email(address)` finds an address's rows, newest first.
- `RailsMcp::RackAttackDefaults.apply!` throttles `GET /groundwork/callback` to 30 a minute per IP (`sso_callback_per_ip`), since every hit writes a row even with no valid state. Over the limit gets 429 and nothing is recorded. A host routing its callback elsewhere passes `sso_callback_path:`; the FW hosts all use `/groundwork/callback`.

### Changed
- `bin/rails rails_mcp:daily` (through `RailsMcp::UsageReportJob`) also deletes sign-in history older than 90 days. It still exits non-zero when the usage report fails.

### Upgrading

- **Privacy terms first.** Hosts now keep sign-in IP addresses and user agents for 90 days. Make sure the terms that describe what hosts keep say so before deploying, or set `c.record_login_activity = false` in `config/initializers/rails_mcp.rb`.
- **Check the daily Heroku Scheduler job** (`heroku addons:open scheduler -a <app>`) runs `bin/rails rails_mcp:daily`. Without it sign-in history is never deleted. `"$(bundle show rails_mcp)/script/heroku-schedule-daily" <app>` adds one.
- A host that overrides `callback` in its SSO controller without calling `super` records nothing.

## [1.4.0] - 2026-11-17

Backward compatible: hosts upgrade by bumping the tag. Hosts with an error reporter (Sentry) will start receiving tool failures they weren't seeing before.

### Fixed
- Tool failures now reach the host's error reporter. A tool that raised answered with `isError: true` and HTTP 200, so nothing was reported and the failure only reached the logs: in xero-mcp-rails a tool failed on every call for a week without an alert. Any failure `tool_error_handler` doesn't map (returns nil for) is now sent to `Rails.error.report` with `handled: false` and the tool's name. Arguments and results are never sent. `ArgumentError` is still only logged, since tools use it for the caller's bad input.
- `tool_error_handler` is called once per failure. It was called twice, so a handler that reports errors itself (as xero-mcp-rails does for Xero API errors) reported each one twice.

### Added
- `config.report_tool_errors` (default `true`) switches the new reporting off.

### Upgrading

The exception's message is reported. If a tool's exceptions can carry sensitive data in their message (an API error that echoes a response body, for example), map them in `tool_error_handler`, reporting a scrubbed stand-in yourself if you want them in Sentry; mapped errors aren't reported by the engine.

## [1.3.0] - 2026-11-07

Backward compatible: hosts upgrade by bumping the tag, with no other changes.

### Added
- Grok's MCP connector can register and connect with no configuration. Its callback, `https://grok.com/connectors-oauth-exchange-code/`, joins Claude's two in `RailsMcp::RedirectUris::CONNECTOR_CALLBACKS`, matched exactly (scheme, host, port and path, trailing slash included); nothing else on grok.com is allowed. The consent screen shows it as a known client. A host that set `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS=grok.com` for Grok can remove it, which stops allowing the rest of grok.com.

### Changed
- `FIRST_PARTY_CALLBACKS` and `first_party_callback?` are renamed `CONNECTOR_CALLBACKS` and `connector_callback?`, since the list is no longer only Claude's. The old names still work.

## [1.2.2] - 2026-11-07

Backward compatible. Fixes how the 1.2.0 usage report gets scheduled on Heroku.

### Upgrading

`config/recurring.yml` only runs where Solid Queue does, and the FW hosts on Heroku run no worker, so on 1.2.0 the report was recorded but never sent. Each host needs a daily Heroku Scheduler job. Six of the seven FW hosts were given one on 7 Nov 2026 (gcal-mcp-rails is in another Heroku account) running `bin/rails runner "RailsMcp::UsageReportJob.perform_now"`, which keeps working. After bumping to v1.2.2, you can switch the job's command to `bin/rails rails_mcp:daily` in the Scheduler dashboard (`heroku addons:open scheduler -a <app>`).

### Added
- `bin/rails rails_mcp:daily`, the engine's daily housekeeping for Heroku Scheduler. It runs `RailsMcp::UsageReportJob` and exits non-zero when the report fails, so Scheduler's logs show it. Later daily work joins this task, so the Scheduler job never has to change.
- `script/heroku-schedule-daily <app> [--dry-run]` adds the Scheduler add-on if it's missing, then a daily 02:30 UTC job running `rails_mcp:daily`. It is safe to re-run. From a host: `"$(bundle show rails_mcp)/script/heroku-schedule-daily" <app>`.
- `RailsMcp::UsageReportJob#perform` returns `:sent`, `:failed` or `:skipped`.

### Changed
- README (**Usage analytics**, **Deployment checklist**), BUILDING_A_HOST.md (**Schedule the daily housekeeping**), the generator's next steps, the `recurring.yml` entry and the host `CLAUDE.md` template now cover Heroku Scheduler.
## [1.2.1] - 2026-11-07

Generator only: the engine itself is unchanged. Existing hosts can keep their views, or copy the new ones from `app/views` and `public` under `lib/generators/rails_mcp/install/templates`.

### Changed
- `rails_mcp:install` generates the Groundwork UI and branding used by xero-mcp-rails instead of the older Future Workshops styling: Groundwork design tokens and fonts in `shared/_cowork_tokens`, a "Groundwork" wordmark lockup with the product name (`shared/_lockup`, replacing `shared/_fw_logo`), a header and footer, centred sign-in and consent cards, and "Setup" as the connections nav label and page title.
- The generator replaces the `rails new` favicons with the Groundwork ones (`icon.svg`, `icon.png`, `groundwork-icon-32.png`, `groundwork-apple-touch-icon.png`).
- The generated Claude Desktop steps say "Customise → Custom Connectors", matching the current app.

## [1.2.0] - 2026-11-07

### Upgrading

Bump the tag and add two things:

- In `config/initializers/rails_mcp.rb`: `c.usage_reporter = -> { GroundworkOauthController.report_usage }`.
- Under `production:` in `config/recurring.yml`: `rails_mcp_usage_report: { class: RailsMcp::UsageReportJob, schedule: every day at 2:30am }`.

The `mcp_tool_calls` migration runs from the gem. Without these two additions, calls are still recorded locally and purged, but never sent.

### Added
- **Usage analytics.** Every tool call is recorded in `mcp_tool_calls` (`RailsMcp::ToolCall`): user, account, tool, outcome, duration and client, never arguments or results. `RailsMcp::UsageReportJob` sends daily counts to Groundwork's `POST /oauth/mcp_usage` (`OauthClientController.report_usage`, `RailsMcp::UsageReport`) and purges rows past `config.tool_call_retention` (90 days). Also adds `config.record_tool_calls`, `config.usage_reporter` and the rake tasks `rails_mcp:usage` and `rails_mcp:push_usage`. The generator wires the reporter and schedules the job.

## [1.1.1] - 2026-11-07

Fixes to `rails_mcp:install` and `templates/new_host.rb` found building trading212-mcp-rails. The engine itself is unchanged; existing hosts need no change.

### Fixed
- The generator scaffolded sign-in through "Cowork Hub" at `https://hub.cowork.com`. It now generates `GroundworkOauthController`, `/groundwork/connect` and `/groundwork/callback`, and `AppConfig.groundwork_*` reading a `groundwork:` credentials block that defaults to `https://groundwork.fws.io`, matching the deployed hosts.
- `Mcp::<Provider>ApiError` was defined inside `app/mcp/<provider>_tool.rb`, so Zeitwerk couldn't load it when the tool error handler named it first. It now has its own file, `app/mcp/<provider>_api_error.rb`.
- Running the generator a second time added `doorkeeper`, `faraday`, `faraday-retry` and the `rspec-rails`/`webmock` group to the Gemfile again.
- Production pointed at separate cache, queue and cable databases that Heroku doesn't provide. The generator now sets production to `DATABASE_URL`, removes the extra databases from `production.rb`, `cache.yml` and `cable.yml`, and adds the Solid Cache, Queue and Cable tables as migrations.
- `rspec-rails` and `webmock` were added but RSpec was never set up. The generator now writes `.rspec` and the spec helpers (WebMock on, `spec/support` loaded), adds RSpec to `bin/ci` and a Postgres test job to GitHub Actions, and gives the test environment fixed encryption keys so CI runs without the master key.
- The Rack::Attack patch opened the `Application` class body with a blank line, failing rubocop on a new host.
- `AppConfig` raised `NoMethodError` at boot when the provider's credentials block was missing; it now uses `credentials.dig`.
- Heroku built new hosts with its default Ruby: the template now adds `ruby file: ".ruby-version"` to the Gemfile.

### Added
- The generator adds Active Record encryption keys to the host's credentials when the master key is present.
- `BUILDING_A_HOST.md` covers Groundwork client registration and hosts whose provider uses API keys instead of OAuth.

## [1.1.0] - 2026-11-07

Backward compatible: hosts upgrade by bumping the tag, with no other changes.

### Added
- `templates/new_host.rb`, a `rails new -m` application template that creates a host, pins the engine to the latest release tag and runs `rails_mcp:install`. It refuses to create a host inside another Ruby project, where `rails` can run in that project's bundle and every install step fails.
- `rails_mcp:install` writes a `CLAUDE.md` into the host with the engine's conventions for Claude Code: where tools live, tool naming, pinning by tag, and the generated security code not to weaken.

### Changed
- Development Ruby moved to 4.0.8 (`.ruby-version`). The gem still requires Ruby 3.2 or later, so hosts need no change.

### Security
- The engine's development lockfile moves to Rails 8.1.4.1, loofah 2.25.3, nokogiri 1.19.7 and rails-html-sanitizer 1.7.2 for advisories published in November 2026, one rated Critical (Active Storage). Hosts resolve their own versions: run `bundle update rails loofah nokogiri rails-html-sanitizer --conservative` and check `bundle exec bundler-audit check` passes.

## [1.0.0] - 2026-10-25

The security release from the October 2026 engine audit (findings ENG-01 to ENG-10). Major because registrations, authorizations and refreshes that 0.2.0 accepted are now refused (see Upgrading).

### Upgrading from 0.2.0

1. **Gemfile:** pin the tag, `gem "rails_mcp", git: "https://github.com/FutureWorkshops/rails-mcp.git", tag: "v1.0.0"`, and run `bundle update rails_mcp`.
2. **`config/initializers/doorkeeper.rb`:** replace the `resource_owner_authenticator do ... end` block with `resource_owner_authenticator { RailsMcp::Authentication.resource_owner(self) }`, add `access_token_methods :from_bearer_authorization`, and change `force_ssl_in_redirect_uri { Rails.env.production? }` to `force_ssl_in_redirect_uri { |uri| RailsMcp::RedirectUris.force_ssl?(uri) }`. The engine enforces the session lifetime and the `/mcp` query-token refusal even without these lines; they make the rest of Doorkeeper match.
3. **Other connectors:** self-registered clients may now only redirect to Claude's callbacks, loopback, or an allowed https host. Before deploying, list the redirect hosts of your public OAuth applications (`Doorkeeper::Application.where(confidential: false).pluck(:name, :redirect_uri)`). For each one that must keep working, add its host to `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS` (or `c.allowed_redirect_hosts`). **basecamp-mcp-rails** has a "Grok" client at `https://grok.com` (9 live tokens in October 2026): set `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS=grok.com` if it should keep connecting. Its existing tokens keep refreshing either way; only new authorizations are refused.
4. **`config/initializers/rails_mcp.rb`:** add `c.on_user_deactivated = ->(user) { user.connections.destroy_all }` so a leaver's stored upstream tokens are deleted. Keep `c.identity_status = ->(user) { GroundworkOauthController.identity_status(user) }` as it is: it now returns memberships and roles when Groundwork sends them.
5. **`config/environments/production.rb`:** remove `config.assume_ssl = true`. Behind Heroku's router it makes `force_ssl` a no-op, so the app serves plain http. Keep `force_ssl`, HSTS and the `/up` redirect exclusion.
6. **Groundwork:** demotions and removals from one organisation take effect only once Groundwork's `/oauth/user_status` answers `include=memberships` (FutureWorkshops/Groundwork#44). Until then the engine keeps 0.2.0's active/inactive behaviour.
7. **Expect** everyone to sign in once more after the deploy: browser sessions from 0.2.0 carry no sign-in time and count as expired.

### Security
- **ENG-01:** dynamic client registration only accepts Claude's two connector callbacks (exact match), plain-http loopback on any port, and https hosts in `config.allowed_redirect_hosts` (default: the comma-separated `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS` environment variable). Anything else is `invalid_redirect_uri`. `/oauth/authorize` checks a public client's redirect URI again, so clients registered under the old rule are stopped, and answers with its own page rather than redirecting to the refused URI.
- **ENG-02:** a user's role and mirrored account are re-read from Groundwork on every refresh, at the consent screen and at sign-in. A demotion takes effect on the next refresh; someone removed from the account they were mirrored into moves to their home account (or the first one they still belong to); someone left with no membership is revoked.
- **ENG-03:** the leaver check also runs at `/oauth/authorize` and SSO sign-in, and the engine's browser session has an absolute lifetime (`config.session_lifetime`, default 12 hours), so an old cookie can't mint fresh tokens.
- **ENG-04:** the identity check fails closed. A refresh Groundwork can't answer for gets 503 `temporarily_unavailable` (the refresh token stays valid for a retry) and the consent screen asks the person to try again; both log a warning and report `RailsMcp::IdentityUnavailable` through `Rails.error`. A 404 from `user_status` (no record of the user authorising this app) counts as inactive.
- **ENG-05:** `POST /mcp` never parses the JSON body into params, so nothing is parsed before the bearer token is checked, and bodies over `config.mcp_max_body_bytes` (default 1 MB) get 413.
- **ENG-07:** an access token in the `/mcp` query string is refused with 400, and the generated Doorkeeper config accepts tokens only from the `Authorization` header.
- **ENG-08:** registration answers 400 (not 500) for a body that isn't a JSON object, and caps redirect URIs at 5 of up to 2,048 characters. The consent screen no longer treats `https://localhost` as a known client.
- **ENG-09:** every call to the identity provider has a 3 second open and 5 second read timeout, and sign-in failures show a fixed sentence instead of the IdP's error parameter or an exception message (the detail is logged).
- **ENG-10:** `config.on_user_deactivated` is called with the user when a leaver is detected, after their tokens are revoked, so hosts can delete stored upstream credentials. A failing hook is reported and never stops the revocation.
- Generator: the production patch no longer writes `config.assume_ssl = true`, which turned `force_ssl` into a no-op on Heroku.

### Added
- `RailsMcp::RedirectUris`, `RailsMcp::IdentityStanding`, `RailsMcp::IdentityCheck`.
- `RailsMcp::Authentication.resource_owner(controller)` for Doorkeeper's authenticator, and `.start_session`.
- Configuration: `allowed_redirect_hosts`, `session_lifetime`, `on_user_deactivated`, `mcp_max_body_bytes`.
- `OauthClientController.http_open_timeout` / `.http_read_timeout` (3 and 5 seconds) for subclasses to override.
- This changelog, and a Versioning section in the README.

### Changed
- `OauthClientController.identity_status` returns a `RailsMcp::IdentityStanding` (which compares equal to `:active`, `:inactive` or `:unknown`), or nil when no `user_status_url` is set. Hosts may still return bare symbols from their own `identity_status` hooks.
- Plain-http loopback redirect URIs are accepted at registration in production too (Claude Code), with the matching `force_ssl_in_redirect_uri` rule.
- Install generator, README and BUILDING_A_HOST pin the engine by tag.

## [0.2.0] - 2026-10-24

Tagged after the fact at `c52c3d3`, the commit the FW MCP hosts ran in October 2026, so hosts can pin a tag. `RailsMcp::VERSION` still read `0.1.0` at that commit.

### Added
- Cowork Hub (Groundwork) SSO in the engine and the install generator (`RailsMcp::OauthClientController`).
- SSO mirrors the IdP account role onto `RailsMcp::User#role`, and the user's home account (userinfo `home_account_id`), falling back to `current_account_id`, then the first account.
- Refresh token policy: idle expiry (`refresh_token_idle_days`, default 30), a leaver check against Groundwork `POST /oauth/user_status` on every refresh (`identity_status`), and refresh token reuse detection.
- `rails rails_mcp:revoke_user[email]` for manual offboarding.
- Per-user tool sets: `c.tools` may be a proc taking the MCP user.
- GitHub Actions CI (bundler-audit and the spec suite) and a weekly run.

### Changed
- Stored OAuth tokens are hashed (`hash_token_secrets`, no plain-text fallback); migration `HashExistingOauthTokens` converts existing rows.
- PKCE required (`force_pkce`, S256 only) in the generated Doorkeeper config.
- The consent screen shows where the code will be sent and flags unverified redirect hosts (`trusted_redirect_hosts`).
- Generated CSP uses a per-request nonce; the production host allowlist no longer includes `*.herokuapp.com`.
- `accounts.cowork_account_id` renamed to `groundwork_account_id`.
- Ruby pinned to 4.0.6.

### Removed
- Workspace onboarding, `/team`, invitations and the invite mailer (accounts and membership come from Groundwork); the invitations table is dropped. `OnboardingGate` and the `mailer_from` / `suggested_account_name` writers remain as deprecated no-ops.
- The baked-in Slack exception notifier (Sentry recommended instead).

### Security
- The OAuth state check requires a present, matching value (constant time), closing login CSRF on the SSO callback.
- JSON-RPC batches capped at 20; malformed entries get JSON-RPC errors instead of 500s; unexpected tool errors return generic text.
- `format: false` on `/mcp` and `/oauth/register` so the throttles can't be bypassed with `.json`; the per-token throttle keys on a digest of the bearer.
- Tool `arguments` filtered from logs for every host.

## [0.1.0] - 2026-05-25

First tagged version: the MCP JSON-RPC dispatcher at `POST /mcp`, the Doorkeeper OAuth provider with RFC 7591 dynamic client registration, RFC 8414 and RFC 9728 discovery documents, the `Account` / `User` / `Connection` identity model, `RailsMcp::BaseTool` and `Registry`, `RackAttackDefaults`, and the `rails_mcp:install` generator.

[1.5.1]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.5.0...v1.5.1
[1.5.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.2.2...v1.3.0
[1.2.2]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v0.2.0...v1.0.0
[0.2.0]: https://github.com/FutureWorkshops/rails-mcp/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/FutureWorkshops/rails-mcp/releases/tag/v0.1.0
