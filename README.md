# rails_mcp

In-repo Rails engine that ships the shared scaffolding behind Future Workshops' Model Context Protocol (MCP) servers. The host app supplies the identity provider (Basecamp Launchpad, Xero, …), the API client, and the concrete tools; the engine supplies everything else.

This README is aimed at engineers wiring the engine into a new host app. The single most important section is **[Security responsibilities of the host](#security-responsibilities-of-the-host)** — the engine ships defaults for OAuth scopes, dynamic client registration, rate limits and so on, but several controls have to live in the host because they're environment- or identity-provider-specific.

## Building a new host

If you're bootstrapping a brand-new MCP server on top of this engine (Gmail, GitHub, Microsoft Graph, …), the quickest start is the application template, which creates the app, pins the engine to the latest release tag and runs the install generator in one step:

```sh
rails new gmail-mcp-rails -d=postgresql --skip-jbuilder \
  -m https://raw.githubusercontent.com/FutureWorkshops/rails-mcp/main/templates/new_host.rb
```

To add the engine to an app you've already created, use the install generator directly:

```sh
# In a fresh Rails app, after adding the engine to the Gemfile pinned to a
# release tag (see Versioning):
#   gem "rails_mcp", git: "https://github.com/FutureWorkshops/rails-mcp.git", tag: "v2.1.0"
bundle install
bin/rails generate rails_mcp:install <Provider>
```

The generator writes routes, controllers, models, the API client skeleton, the host tool base class, every security initializer, the views, the Procfile and a `CLAUDE.md` for Claude Code, and patches `application.rb` + `production.rb`. After it runs you fill in 4 `# TODO` markers (OAuth URLs + scopes + API base), add credentials, write your tools, and deploy.

The full walkthrough lives at [`BUILDING_A_HOST.md`](BUILDING_A_HOST.md). This README describes the engine's API surface and the security boundary; the build guide describes how to use the generator and what's left to do afterwards.

## What's in the engine

- **MCP JSON-RPC dispatcher** at `POST /mcp` (initialize, tools/list, tools/call, batched arrays, notifications).
- **OAuth provider** via Doorkeeper, plus RFC 7591 dynamic client registration at `POST /oauth/register`.
- **RFC 8414 + RFC 9728 discovery documents** under `/.well-known/...`.
- **Identity model**: `RailsMcp::Account` (mirrored from the identity provider, preferring the user's home account), `User`, `Connection` (STI parent for host-specific concrete subclasses). There is no workspace setup, team management or invitation flow: accounts and membership come from Groundwork.
- **Authentication** controller concern and the `RailsMcp::OauthClientController` SSO base class, which records every sign-in attempt (`RailsMcp::LoginActivity`).
- **`RailsMcp::BaseTool`** framework for host-specific MCP tools, with `RailsMcp::Registry` for discovery. Name tools **kebab-case, verb-first** (`list-todos`, `create-card`, `update-todo`) — the base class derives each tool's read-only / idempotent / destructive annotation from the leading verb, so correctly-named tools need no annotation code.
- **Defaults helpers**: `RailsMcp::RackAttackDefaults.apply!`.

## Versioning

The engine follows [Semantic Versioning](https://semver.org). Every release is a git tag (`vX.Y.Z`) with a GitHub release and an entry in [`CHANGELOG.md`](CHANGELOG.md), and `RailsMcp::VERSION` matches the tag.

- **Major** (`2.0.0`): a change a host must act on when upgrading (an initializer or config change, a migration with a manual step, a removed API), or one that refuses something the previous release accepted (a client registration, a sign-in, a token). The CHANGELOG entry carries an "Upgrading" checklist.
- **Minor** (`1.1.0`): backward-compatible features. A host can upgrade without changing anything.
- **Patch** (`1.0.1`): backward-compatible fixes only.

Hosts pin the engine **by tag**, never by branch:

```ruby
# Gemfile
gem "rails_mcp", git: "https://github.com/FutureWorkshops/rails-mcp.git", tag: "v2.1.0"
```

`branch: "main"` (or no ref at all) means whatever was last merged reaches production on the host's next `bundle update`, unreviewed by the host and with no record of which engine a deploy ran. A tag makes each engine upgrade a deliberate, reviewable Gemfile change in the host. To upgrade, read the CHANGELOG entries between your tag and the new one, follow any "Upgrading" steps, bump the tag and run `bundle update rails_mcp`.

Releasing: merge the release PR (it bumps `lib/rails_mcp/version.rb` and `RAILS_MCP_TAG` in `templates/new_host.rb`, and moves the CHANGELOG's Unreleased entries under the new version), then tag the merge commit `git tag -a vX.Y.Z -m "rails_mcp vX.Y.Z"`, push the tag, and create the GitHub release from the CHANGELOG entry.

## Mounting the engine

```ruby
# Gemfile (pin to a release tag, see Versioning)
gem "rails_mcp", git: "https://github.com/FutureWorkshops/rails-mcp.git", tag: "v2.1.0"

# config/routes.rb
mount RailsMcp::Engine => "/"
use_doorkeeper   # /oauth/authorize, /oauth/token, /oauth/revoke, /oauth/introspect
                 # MUST live in the host's routes — see "Why use_doorkeeper isn't
                 # inside the engine" below.

# config/initializers/rails_mcp.rb
RailsMcp.configure do |c|
  c.server_name    = "basecamp-mcp-rails"
  c.server_version = "0.1.0"
  c.display_name   = "Basecamp MCP"
  c.resource_name  = "Basecamp MCP Server"
  c.scopes         = %w[read write]
  c.tools          = -> { Mcp::Registry::ALL_TOOLS }    # or ->(user) { … } for per-user tool sets
  c.sign_in_path   = ->(_request) { "/basecamp/connect" }
  c.tool_error_handler = ->(error, **) { … }   # optional
end
```

See `basecamp-mcp-rails`' `config/initializers/rails_mcp.rb` for a working reference configuration.

### Migrations

**Do not run `rails_mcp:install:migrations`.** The engine appends its own `db/migrate` to the host's migration paths (see `append_migrations` in `lib/rails_mcp/engine.rb`), so engine migrations run straight from the gem:

```sh
bin/rails db:migrate
```

That's all a host needs, for first install and for every later engine bump. Copying the migrations into the host's `db/migrate` would duplicate them (they'd run once from the gem and again from the copy) and the host would then own files it has to keep in sync by hand. The host's `db/migrate` should contain only host-specific migrations (e.g. provider columns on `connections`); engine tables like `accounts` / `users` / `invitations` show up in `db/schema.rb` without ever being copied.

On deploy, the generated `Procfile`'s `release: bin/rails db:migrate` applies any new engine migrations automatically, so bumping the `rails_mcp` gem and pushing is enough; no manual migration step.

### Which OAuth clients may connect

Dynamic client registration (`POST /oauth/register`) needs no authentication, so where a self-registered client may have its authorization codes sent is restricted (`RailsMcp::RedirectUris`, the same rules as Groundwork's `Oauth::RedirectUris`):

- The callbacks of the MCP connectors the engine knows (`RedirectUris::CONNECTOR_CALLBACKS`), matched exactly (scheme, host, port and path, trailing slash included): Claude's `https://claude.ai/api/mcp/auth_callback` and `https://claude.com/api/mcp/auth_callback`, and Grok's `https://grok.com/connectors-oauth-exchange-code/`. Nothing else on those hosts is allowed.
- Loopback over plain http on any port (`http://127.0.0.1`, `http://localhost`, `http://[::1]`), where Claude Code and other native clients listen. Allowed in production too.
- Any https URL (port 443) on a host listed in `config.allowed_redirect_hosts`, which defaults to the comma-separated `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS` environment variable. The operator vouches for the whole host, so this is never a default.

Anything else is refused at registration with `invalid_redirect_uri`, and checked again at `/oauth/authorize` (`RailsMcp::OauthBaseController`) for every public client, so a client registered before the rule, or a host removed from the list, is stopped at once. That check answers with its own page and never redirects to the refused URI. Confidential (operator-created) clients are not held to the list. Registration also refuses a body that isn't a JSON object, more than 5 redirect URIs, or one longer than 2,048 characters.

Claude and Grok need no configuration. To allow a connector the engine doesn't know, add its callback host:

```sh
heroku config:set -a <app> OAUTH_DCR_ALLOWED_REDIRECT_HOSTS=connector.example
```

or `c.allowed_redirect_hosts = %w[connector.example]` in `config/initializers/rails_mcp.rb` (which replaces the environment variable rather than adding to it). That allows every https URL on the host, so for a connector everyone uses, prefer adding its exact callback to `CONNECTOR_CALLBACKS` in an engine release. If a host set `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS=grok.com` for Grok, it can remove it from 1.3.0.

### Standing at the identity provider (leavers, demotions, sessions)

The engine asks the identity provider about a user, through `config.identity_status`, whenever access is gained or renewed:

- on every **refresh** grant (`RailsMcp::RefreshTokenPolicy`),
- at the **consent screen**, `GET` and `POST /oauth/authorize` (`RailsMcp::OauthBaseController`),
- at **SSO sign-in** (`RailsMcp::OauthClientController#callback`).

Set it to `->(user) { GroundworkOauthController.identity_status(user) }`. That calls Groundwork `POST /oauth/user_status` with the app's client credentials, asking for the user's memberships (`include=memberships`), and returns a `RailsMcp::IdentityStanding`. What happens with the answer (`RailsMcp::IdentityCheck`):

| Groundwork says | Engine does |
|---|---|
| Active, and sends memberships | Updates the local role and mirrored account. A demotion takes effect on that refresh. Someone removed from the account they are mirrored into moves to their home account (or the first one they still belong to), with that account's role. |
| Active, no memberships (a Groundwork from before October 2026) | Nothing more: today's behaviour. |
| Inactive (deleted, a member of nothing, or 404 with Groundwork's own JSON answer, `{"sub": "...", "active": false}`: no record of the user authorising this app) | Refuses, revokes every token and grant the user holds, signs them out, and calls `config.on_user_deactivated`. |
| No usable answer (timeout, 401, 5xx, or a 404 without Groundwork's JSON answer, such as an empty or HTML body) | Fails closed: the refresh gets 503 `temporarily_unavailable` with the refresh token left intact, so the client can retry; the consent screen says to try again in a few minutes. Logged as a warning and reported through `Rails.error` (`RailsMcp::IdentityUnavailable`). At sign-in alone it is let through, since the person has just authenticated at the IdP. |

`config.on_user_deactivated = ->(user) { user.connections.destroy_all }` deletes the leaver's stored upstream tokens (Google, Xero, Basecamp and so on). At sign-in, refresh and consent the engine leaves that to the hook; the daily leaver check (below) also deletes the user's connections itself. Revoke at the provider too in the hook if the provider supports it. A failing hook is reported and never stops the revocation.

A 404 only counts as a leaver when its body is Groundwork's JSON answer with `"active": false`. Any other 404 (a wrong `groundwork.base_url`, a renamed route, Heroku's "no such app" page during a domain move) fails closed like a timeout, so a misconfiguration never revokes everyone's tokens or deletes their connections. Until Groundwork answers its 404 with that JSON, a user deleted from Groundwork is refused (503 on refresh) rather than cleaned up; `bin/rails rails_mcp:revoke_user[email]` cleans up by hand.

Hosts that return a bare `:active` / `:inactive` / `:unknown` from their own `identity_status` still work; an `IdentityStanding` compares equal to its status symbol.

**Daily leaver check (since 2.1.0).** The checks above only catch a leaver who comes back. Someone who leaves and never opens Claude again would keep their name, email address and stored provider tokens here indefinitely, which the privacy policies rule out. So the daily housekeeping (`bin/rails rails_mcp:daily`, see **Usage analytics**) also asks the identity provider about every user not yet removed, up to `config.leaver_check_limit` (1,000) a run, oldest first (`RailsMcp::LeaverCheck`):

| Answer | What happens |
|---|---|
| Active | Role and account brought up to date, as on refresh. |
| Inactive | Every token revoked, `on_user_deactivated` run, the user's connections deleted, and their email address and name replaced (`user-<id>@removed.invalid`, no name). The row and its Groundwork id stay, so tool-call and sign-in records keep their user, and a person who comes back is matched on sign-in and gets their details back. |
| Unknown | Nothing changes, and tomorrow's run asks again. One `RailsMcp::IdentityUnavailable` warning a run is reported, not one per user. |

A brake stops a misbehaving identity provider from wiping a host: if one run finds more leavers than `config.leaver_check_max_removals` (10), it removes none and reports `RailsMcp::LeaverCheck::TooManyLeavers`. Check Groundwork, then run the job once with a higher limit if they really have gone. `config.check_leavers_daily = false` switches the check off; it does nothing without `identity_status`.

**Session lifetime.** The browser session the engine signs people in with lasts at most `config.session_lifetime` (default 12 hours; nil disables), measured from SSO sign-in. After that, or for a cookie from before 1.0 with no sign-in stamp, the session is reset and the person signs in through the IdP again. This is what stops a leaver's old cookie minting fresh tokens at `/oauth/authorize`. In the host's Doorkeeper initializer, `resource_owner_authenticator { RailsMcp::Authentication.resource_owner(self) }` resolves the user the same way (the base controller enforces the lifetime even for hosts that haven't switched).

**Refresh tokens.** Unused for `config.refresh_token_idle_days` (default 30; nil disables) they are refused.

Each refresh token works once. A refresh revokes the refresh token it was given and issues a new one in the same step, under a row lock on the old token, so two refreshes with the same token can never both succeed. Presenting a refresh token that has already been used is treated as theft: the refresh is refused with `invalid_grant` and every token that user holds for that client is revoked, including the chain the first use started, so whoever holds a stolen copy and whoever holds the real one both have to reconnect. The same happens to the loser when two refreshes with one token arrive at the same moment, since the engine can't tell which caller is the thief. The user's tokens for other clients are left alone.

This is Doorkeeper's behaviour when `oauth_access_tokens` has no `previous_refresh_token` column. Up to 1.6.0 the engine created that column, which put Doorkeeper in revoke-on-use mode: the old refresh token stayed valid until the new access token was first used, so a refresh token stolen and used before the victim's next call started a second chain that was never detected. 2.0.0 drops the column (engine migration `RemovePreviousRefreshTokenFromOauthAccessTokens`, which first revokes the refresh tokens still waiting for that first use). Don't add it back with `rails generate doorkeeper:previous_refresh_token`.

What clients see: a client that loses the response to a refresh (a timeout or dropped connection after the server has answered) and retries with the same refresh token is refused and signed out, and the user reconnects. MCP clients answer `invalid_grant` by asking the user to reconnect. Generated hosts issue access tokens for 8 hours, so refreshes, and lost refresh responses, are infrequent.

Manual offboarding: `bin/rails rails_mcp:revoke_user[email]` revokes the user's tokens and deletes their provider connections.

### Usage analytics

Every `tools/call` for a known tool is recorded in `mcp_tool_calls` (`RailsMcp::ToolCall`):

- the user and their mirrored account;
- the tool, and whether it is read-only;
- the outcome: `ok`, `error` (with the exception class) or `denied` (missing scope);
- how long it took;
- the OAuth client's name.

**Never the arguments or the result.** Unknown tool names aren't recorded, since they are whatever the client sent. A failed write is reported through `Rails.error` and never fails the call. `config.record_tool_calls = false` switches recording off.

`RailsMcp::UsageReportJob` runs daily. It does three things:

- Sends Groundwork the counts for today and the three days before. These go to `POST /oauth/mcp_usage` with the client's credentials, the same as the standing check, through `config.usage_reporter = -> { GroundworkOauthController.report_usage }`.
- Removes users who have left the identity provider (since 2.1.0; see **Daily leaver check**).
- Deletes rows older than `config.tool_call_retention` (90 days).

People go as their Groundwork id and organisations as the mirrored Groundwork account id, never email. Groundwork replaces the days a report covers, so a resend never double counts and a missed run is caught up the next day. The figures appear on Groundwork's `/analytics/mcp`.

`bin/rails rails_mcp:usage[7]` prints this host's counts. `bin/rails rails_mcp:push_usage` sends the report now.

**Scheduling it.** Heroku hosts usually run no Solid Queue worker (no worker dyno, `SOLID_QUEUE_IN_PUMA` unset), and then nothing in `config/recurring.yml` ever runs. Use Heroku Scheduler, daily, with `bin/rails rails_mcp:daily`:

```sh
"$(bundle show rails_mcp)/script/heroku-schedule-daily" <app> --dry-run
"$(bundle show rails_mcp)/script/heroku-schedule-daily" <app>
```

The script adds the Scheduler add-on if it's missing and a job at 02:30 UTC on a Basic dyno, and leaves an app that already has one alone. `rails_mcp:daily` is the engine's daily housekeeping, so later daily work joins it without the Scheduler job changing; it exits non-zero when the report fails. Hosts running Solid Queue get the same from the `recurring.yml` entry the generator writes. Without either, calls are recorded and purged locally but never reach Groundwork, and its `/analytics/mcp` shows the host as not reporting.

### Sign-in history

Every SSO sign-in attempt, successful or not, is recorded in `mcp_login_activities` (`RailsMcp::LoginActivity`) by `RailsMcp::OauthClientController#callback`, so each host keeps its own record of who signed in and from where. One row per attempt:

| Column | What it holds |
|---|---|
| `success` | Whether the person was signed in. |
| `failure_reason` | For a failure: `invalid_state` (missing or forged SSO state), `provider_error` (the identity provider sent `error`), `inactive` (the standing check says they have left) or `callback_error` (the token exchange, userinfo or the user upsert failed). |
| `identity_digest` | HMAC-SHA256 of the lower-cased email address from userinfo, keyed from the host's `secret_key_base`. Never the address itself. Empty when the attempt failed before userinfo. |
| `user_id` | The local user, when known. Rows are deleted with the user. |
| `strategy`, `context` | `sso`, and the controller and action (`groundwork_oauth#callback`). |
| `ip`, `user_agent` | The whole IP address, and the user agent cut to 500 characters. No referrer, no location. |
| `created_at` | When. |

`failure_reason` is for operators: it never reaches the person signing in or a log line, and nothing the person sees has changed. A failed write is reported through `Rails.error`, logged by exception class only, and never stops the sign-in. `config.record_login_activity = false` switches recording off. The callback answers before checking anything, so `RailsMcp::RackAttackDefaults.apply!` throttles it to 30 requests a minute per IP, which bounds what an unauthenticated client can write; a throttled request is refused with 429 and not recorded.

Rows older than 90 days are deleted by the daily housekeeping (`bin/rails rails_mcp:daily`, through `RailsMcp::UsageReportJob`), so a host without the Heroku Scheduler job keeps them indefinitely.

There is no admin page. Read it from a console:

```ruby
RailsMcp::LoginActivity.for_email("jo@example.com").limit(20)   # one address, newest first
RailsMcp::LoginActivity.where(success: false, created_at: 1.day.ago..).group(:failure_reason, :ip).count
```

Groundwork records every attempt at the identity provider as well. What a host adds is its own callback outcomes and the IP address that completed the sign-in. Since 1.5.0 the hosts keep IP addresses, so the terms that describe what hosts keep must say so.

### The MCP endpoint

`POST /mcp` never lets Rails parse the JSON body into params: the body is parsed only after the bearer token is checked, so an unauthenticated request costs nothing in proportion to its size. Bodies over `config.mcp_max_body_bytes` (default 1 MB) get 413 before anything else. An access token in the query string (`?access_token=`, `?bearer_token=`) is refused with 400, whatever the host's `access_token_methods`; send it in the `Authorization` header.

## Security responsibilities of the host

The engine handles the protocol-level security; the host owns the runtime environment. Both layers have to be wired up correctly or the deployed app has gaps.

### Already in the engine — no host action required

| Item | What the engine does | Where |
|---|---|---|
| Dynamic client registration validation | Redirect URIs must be Claude's callbacks, http loopback or an allowed https host; userinfo and fragments refused; at most 5 URIs of 2,048 chars; non-object bodies get 400. Caps `client_name` at 100 chars. | `app/controllers/rails_mcp/oauth/clients_controller.rb`, `lib/rails_mcp/redirect_uris.rb` |
| Authorize-time checks | Re-checks a public client's redirect URI, and the user's standing at the IdP, before Doorkeeper's consent screen. | `app/controllers/rails_mcp/oauth_base_controller.rb` |
| Standing on refresh | Role and account re-mirrored, leavers revoked, fail closed when the IdP can't answer. | `lib/rails_mcp/refresh_token_policy.rb`, `lib/rails_mcp/identity_check.rb` |
| Daily leaver check | Every user's standing checked daily; leavers' tokens revoked, connections deleted and email and name replaced, with a brake on mass removal. | `lib/rails_mcp/leaver_check.rb`, `app/jobs/rails_mcp/usage_report_job.rb` |
| One-time refresh tokens | A refresh revokes the old refresh token under a row lock; a second use, or the loser of two at once, is refused and revokes the user's tokens for that client. See **Refresh tokens**. | `lib/rails_mcp/refresh_token_policy.rb`, `db/migrate/20261216100000_remove_previous_refresh_token_from_oauth_access_tokens.rb` |
| Session lifetime | Engine browser sessions expire after `session_lifetime` (12 hours). | `app/controllers/concerns/rails_mcp/authentication.rb` |
| MCP body and token handling | Body not parsed before auth, 1 MB cap, no tokens in the query string. | `app/controllers/rails_mcp/mcp_controller.rb` |
| OAuth scope enforcement per tool | Read-only tools (`readOnlyHint: true`) require `:read`; everything else requires `:write`. Before-action accepts either; per-tool check refines. | `app/controllers/rails_mcp/mcp_controller.rb` |
| Doorkeeper authorize CSRF / PKCE | Doorkeeper config in the host's initializer pins `pkce_code_challenge_methods %w[S256]`; engine ships the matching base controller. | host `config/initializers/doorkeeper.rb` + `app/controllers/rails_mcp/oauth_base_controller.rb` |
| HEAD/GET verb confusion | `Authentication` concern stashes `session[:return_to]` on both verbs. | `app/controllers/concerns/rails_mcp/authentication.rb` |
| Sign-in history | Every SSO sign-in attempt, with its outcome, a keyed digest of the email address (never the address), the user when known, the IP address and user agent. Kept 90 days. See **Sign-in history**. | `app/models/rails_mcp/login_activity.rb`, `app/controllers/rails_mcp/oauth_client_controller.rb` |
| Client IP from `X-Forwarded-For` only | Rack is set to ignore the `Forwarded` header (`Rack::Request.forwarded_priority = [:x_forwarded]`), which Heroku's router isn't known to strip from a client's request, so a client can't choose the IP address the throttles and sign-in history see, or the scheme and host Rack reports. A host behind a proxy that writes `Forwarded` itself sets `config.trust_forwarded_header = true`. | `lib/rails_mcp/engine.rb` |
| No `X-Runtime` header | `Rack::Runtime` is removed from the host's middleware, so responses don't reveal how long each request took. | `lib/rails_mcp/engine.rb` |
| OAuth key log redaction | `:access_token`, `:refresh_token`, `:client_secret`, `:authorization`, `:bearer`, `:code` are auto-appended to `config.filter_parameters` at boot. | `lib/rails_mcp/engine.rb` (`OAUTH_FILTER_PARAMETERS`) |

### Opt-in helpers — host calls them, engine provides them

**Rate limiting (Rack::Attack):** the engine bundles `rack-attack` and ships sensible throttles for the routes it owns; the host adds the middleware and opts in.

```ruby
# config/application.rb
require "rack/attack"
config.middleware.use Rack::Attack

# config/initializers/rack_attack.rb
Rack::Attack.cache.store = Rails.cache
RailsMcp::RackAttackDefaults.apply!
Rack::Attack.safelist("allow /up") { |req| req.path == "/up" }
```

Defaults (override by passing kwargs to `apply!`):
- `POST /oauth/register` — 5 per 15 min per IP
- `POST /mcp` — 120/min per token + 300/min per IP (fallback)
- `GET /groundwork/callback` (the SSO callback, which records a sign-in on every hit) — 30/min per IP. A host that routes its callback elsewhere passes `sso_callback_path: "/other/callback"`.

Every throttle matches the path with repeated and trailing slashes removed, since Rails routes `/mcp/` and `//mcp` to the same action as `/mcp`. The per-token key is a SHA-256 digest of the bearer token, read whatever the case of the `Bearer` scheme, as Doorkeeper does.

**Error monitoring:** the engine itself doesn't ship an error reporter, but since 1.6.0 the install generator adds `gem "sentry-rails"` and writes `config/initializers/sentry.rb`. It does nothing until `SENTRY_DSN` is set. When it is, it sends errors only (no performance tracing, profiling, logs, metrics, session tracking or breadcrumbs), no default PII and no local variables, drops request bodies, cookies and query strings from every event, keeps only the `Accept`, `Content-Length`, `Content-Type`, `Host`, `User-Agent` and `X-Request-Id` request headers (since 2.1.0; before it only `Authorization` and `Cookie` were dropped, so `Referer` carried the previous page's query string), redacts credentials and filtered parameters from messages, extra data and contexts, and (since 2.0.2) replaces email addresses there and in the request URL with `[email]`. That matches what the FW privacy policies promise Sentry receives, so change the policy in the same commit as anything that loosens it. Since 2.0.1 the generator also writes `spec/initializers/sentry_spec.rb`, which holds the initializer to this. Older hosts should copy both from `lib/generators/rails_mcp/install/templates/`. Whatever reporter a host uses, scrub bearer tokens and other secrets so request data and breadcrumbs don't leak credentials.

Tool failures reach the reporter through `Rails.error`: a tool that raises still answers the client with `isError: true` and HTTP 200, so the engine reports any failure that `tool_error_handler` doesn't map (returns nil for), with the tool's name and never its arguments or result. `ArgumentError`, which tools use for the caller's bad input, is only logged. Errors the handler maps aren't reported by the engine, so a handler that wants one in Sentry reports it itself, which is also how to keep a sensitive exception message out: report a scrubbed stand-in. `config.report_tool_errors = false` turns the engine's reporting off.

### Host-only — the engine can't do these for you

These are environment- or identity-provider-specific, so they have to live in the host. Skipping any of them creates a real production gap. The list below is what `basecamp-mcp-rails` does; copy each pattern when you stand up a new host.

| # | What the host must do | Where |
|---|---|---|
| 1 | **Faraday timeouts on the upstream API client.** Without `open_timeout` / `read_timeout` / `write_timeout` a hung upstream pins a Puma worker until the platform request timeout fires. | host `app/services/<provider>_client_service.rb` |
| 2 | **`reset_session` at the unauth → auth boundary.** Call `reset_session` immediately before `session[:user_id] = user.id` in the identity-provider OAuth callback. Defeats session fixation. | host `app/controllers/<provider>_oauth_controller.rb#callback` |
| 3 | **Mailer host from `ENV.fetch("APP_HOST")`.** Use `ENV.fetch` (not `ENV[]`) so a misconfigured prod fails boot rather than silently sending invite links to `example.com`. | host `config/environments/production.rb` |
| 4 | **Content Security Policy.** Enable `config.content_security_policy`. At minimum: `default-src :self :https`, `object-src :none`, `frame-ancestors :none`, `base_uri :self`, `form-action` including the identity provider's authorize endpoint. Add nonce on `script-src` if you use inline scripts. | host `config/initializers/content_security_policy.rb` |
| 5 | **DNS rebinding protection.** Set `config.hosts = [ENV.fetch("APP_HOST"), …]`; exclude `/up` via `config.host_authorization`. | host `config/environments/production.rb` |
| 6 | **HSTS preload.** `config.ssl_options = { hsts: { expires: 2.years, subdomains: true, preload: true }, redirect: { exclude: ->(r) { r.path == "/up" } } }`. | host `config/environments/production.rb` |
| 7 | **Force SSL, without `assume_ssl`.** `config.force_ssl = true`. Do **not** set `config.assume_ssl = true` behind Heroku's router: it tells Rails every request arrived over https, so `force_ssl` never redirects and the app serves plain http. The router's `X-Forwarded-Proto` already tells Rails the truth. | host `config/environments/production.rb` |
| 8 | **Doorkeeper `force_ssl_in_redirect_uri`.** `{ \|uri\| RailsMcp::RedirectUris.force_ssl?(uri) }`: https in production except loopback, where Claude Code listens. If you ever introduce a staging environment with `RAILS_ENV` != `production`, switch to an explicit rule so staging doesn't accept plain-`http://` redirect URIs. | host `config/initializers/doorkeeper.rb` |
| 8a | **Doorkeeper `access_token_methods :from_bearer_authorization`**, so no Doorkeeper-protected endpoint accepts a token in the URL. | host `config/initializers/doorkeeper.rb` |
| 9 | **Rate limit middleware** (Rack::Attack) — see *Opt-in helpers* above. | host `config/application.rb` + initializer |
| 10 | **Error monitoring.** Set `SENTRY_DSN`: the generator adds `gem "sentry-rails"` and an errors-only, scrubbing `config/initializers/sentry.rb` (with `spec/initializers/sentry_spec.rb`) that does nothing without it. Hosts generated before 2.1.0 copy both from the generator templates. The engine ships no reporter. | host `Gemfile` + initializer, `SENTRY_DSN` |
| 11 | **Identity-provider OAuth state validation.** Generate `SecureRandom.hex(16)` (or larger) into `session[:<provider>_oauth_state]` on `/connect`, compare on callback (and `session.delete` the key — single use). | host `app/controllers/<provider>_oauth_controller.rb` |
| 12 | **Token refresh locking on the host's connection model.** Wrap the refresh attempt in `connection.with_lock` so concurrent MCP requests don't both hit the identity provider's token endpoint. | host `app/services/<provider>_client_service.rb` |
| 13 | **Production credentials key not in git.** `config/master.key` and `config/credentials/production.key` must be `.gitignore`d. Active Record encryption keys live in the credentials file, not committed. | host `.gitignore` + `config/credentials/` |
| 14 | **Run `bin/ci` before every commit.** Rubocop + brakeman + bundler-audit + importmap audit are the engine's contract to catch regressions; the host's CI script must run them all. | host `bin/ci` (or equivalent) |

### Checking a live host

`script/security-check` tests deployed hosts from the outside, in parallel. It checks:
- the https redirect, TLS, and HSTS for at least a year with `includeSubDomains` and `preload` (host row 6)
- that the herokuapp.com address refuses with 403
- the OAuth metadata, the authorize, token and revoke endpoints, and that only PKCE S256 and the code flow are offered
- that `/mcp` answers 401 without a valid token (also at `/mcp/` and with a lower-case `bearer` scheme), 400 for a token in the query string and 413 for a body over the host's cap (1 MB unless `--max-body domain=MB` gives another, as for xero's 6 MB)
- CORS, security headers and cookie flags
- that debug routes and files such as `.env` and `master.key` aren't exposed
- the registration and SSO callback throttles, alternating each path with and without a trailing slash, so a throttle that only matches one spelling fails

PKCE is checked from the metadata only: the authorize endpoint asks for sign-in before it looks at the code challenge, so a probe without a session can't show plain PKCE is refused, even with a registered client. The script registers no client.

Give each host as `domain=heroku-app`:

```sh
"$(bundle show rails_mcp)/script/security-check" gmail-mcp.fws.io=gmail-mcp-rails xero-mcp.fws.io=xero-mcp-rails-eu
```

The checks only read, except the two throttle checks:
- **Registration throttle:** sends up to 6 registrations, which are refused and write nothing. Registration from your IP is then throttled for 15 minutes.
- **SSO callback throttle:** sends up to 31 callback hits. Each one records an `invalid_state` sign-in row from your IP, which the 90-day purge removes.

`--skip-throttles` leaves the throttle checks out. The script exits 1 if any check fails, while warnings, such as Rails' `X-Runtime` header, don't fail the run. It needs Python 3, `curl` for the TLS check and the Heroku CLI for the herokuapp.com check.

### Sweeping the engine and every host

For a full review, run the `security-sweep` Claude Code skill from this repo (`.claude/skills/security-sweep/`): `/security-sweep <github-owner>`. It finds every repo in that GitHub account whose Gemfile uses `rails_mcp`. It audits the engine and each host: dependencies and advisories, brakeman, the host-only table above, the engine pin, drift from the generator, CI and GitHub security settings, and the deployment. It also runs `script/security-check` against the live hosts. Then it writes a report with findings, recommendations and a plan to `tmp/security-sweep/<date>/REPORT.md` and stops. Only the steps you approve are carried out: dependency upgrades and fixes on branches with pull requests, engine first. It never merges, tags, releases or deploys without asking.

### Deployment checklist

Required environment variables for a host using this engine on Heroku:

- `RAILS_MASTER_KEY` — Rails secret manager
- `APP_HOST` — public hostname (required by mailer + DNS rebinding protection; the host's `production.rb` calls `ENV.fetch("APP_HOST")` and will fail boot if missing)
- `DATABASE_URL` — provided by the Heroku Postgres add-on
- `SOLID_QUEUE_IN_PUMA=true` — run jobs inside the web dyno (or split out a worker dyno)
- **Heroku Scheduler** running `bin/rails rails_mcp:daily` daily (`script/heroku-schedule-daily <app>`). Needed unless Solid Queue runs, since `config/recurring.yml` does nothing without a worker. Without it the usage report is never sent, leavers are never removed, and tool calls and sign-in history are never purged. See **Usage analytics** and **Sign-in history**.
- `SENTRY_DSN`: the generated Sentry initializer does nothing until it is set, so tool failures reach no one without it
- **After the first deploy**, run `script/security-check <domain>=<app>` (see **Checking a live host**).

## Why `use_doorkeeper` isn't inside the engine

The engine declares `isolate_namespace RailsMcp`, which makes Rails resolve every controller mentioned in `RailsMcp::Engine.routes.draw` under the `RailsMcp::` namespace. Doorkeeper's controllers are top-level (`Doorkeeper::TokensController`, `Doorkeeper::AuthorizationsController`, …); if `use_doorkeeper` runs inside the engine's routes block, Rails tries to look them up as `RailsMcp::Doorkeeper::TokensController` and every `POST /oauth/token` 500s with `uninitialized constant RailsMcp::Doorkeeper`.

The fix is to declare `use_doorkeeper` at the **host's top level** (not inside `RailsMcp::Engine.routes.draw`). The engine still owns:

- `POST /oauth/register` (RFC 7591 dynamic client registration — our own controller, lives under the engine namespace correctly)
- `/.well-known/oauth-authorization-server` (its payload references the Doorkeeper URLs via `main_app.oauth_token_url(...)` etc.)

When `xero-mcp-rails` (or any future host) adopts the engine, it must add `use_doorkeeper` to its `config/routes.rb` next to the `mount` line.

## Running the engine specs

The engine has its own RSpec suite with a minimal Rails dummy app under `spec/dummy`.

```sh
cd spec/dummy && bin/rails db:create db:migrate RAILS_ENV=test && cd ../..
bundle exec rspec
```

GitHub Actions runs these specs and `bundler-audit` on every push to main and pull request (`.github/workflows/ci.yml`), and again every Friday night (`weekly-ci.yml`). Host apps' CI doesn't run them, so run them locally whenever you change engine code.
