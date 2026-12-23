# Building a new MCP server on the `rails_mcp` engine

The engine ships a Rails generator (`rails_mcp:install`) that scaffolds the entire host. After running it, your remaining work is:

1. Fill in the upstream OAuth URLs and scopes (4 lines).
2. Set `API_BASE` for the API client (1 line).
3. Add credentials.
4. Write your MCP tools.
5. Heroku deploy.

That's it. The generator handles routes, controllers, models, the API client skeleton, the tool base class, all the security initializers (rate limiting, CSP, HSTS, DNS rebinding, and Sentry error reporting that stays off until `SENTRY_DSN` is set), the views, the Procfile, and patches `application.rb` + `production.rb`.

> **Copy-paste prompt for Claude Code**
>
> Read `BUILDING_A_HOST.md` in the rails_mcp engine (github.com/FutureWorkshops/rails-mcp), then build an MCP server for **`<service name>`** in this directory.
>
> - API base URL: `<…>`
> - OAuth provider documentation: `<…>`
> - Tools to expose: `<comma-separated list of operations>`
>
> Run `bin/rails generate rails_mcp:install <Provider>` first, then walk through the "What you still have to do" section.
>
> Before you start, ask me for the OAuth `client_id` / `client_secret`, the production `APP_HOST`, and confirmation of the tool list.

## Quick start: one command

```sh
rails new <provider>-mcp-rails -d=postgresql --skip-jbuilder \
  -m https://raw.githubusercontent.com/FutureWorkshops/rails-mcp/main/templates/new_host.rb
```

The application template (`templates/new_host.rb`) does the Gemfile pin and the generator run described below. It asks for the provider name, defaulting to the app name without `-mcp-rails`, and finishes by printing the Claude Code prompt above with the provider filled in. Set `PROVIDER=XeroPayroll` to skip the question, or `RAILS_MCP_TAG=vX.Y.Z` to pin a release other than the latest.

The generated app includes a `CLAUDE.md`, so every Claude Code session in it starts with the engine's conventions: where tools live, kebab-case verb-first tool names, pinning by tag, and the security code it must not weaken.

## Prerequisites

- Ruby `4.0.8` (`.ruby-version` in the engine repo).
- PostgreSQL.
- Heroku CLI (`heroku login`).
- A fresh Rails 8 app: `rails new <provider>-mcp-rails -d=postgresql --skip-jbuilder`.
- The `rails_mcp` engine as a git gem pinned to a release tag (see the engine README, **Versioning**). Never `branch: "main"`: a host tracking a branch picks up whatever was last merged on its next `bundle update`.

## One-line install

```sh
# In your fresh Rails app's Gemfile, pinned to the latest release tag
# (https://github.com/FutureWorkshops/rails-mcp/releases):
gem "rails_mcp", git: "https://github.com/FutureWorkshops/rails-mcp.git", tag: "v2.1.0"

bundle install
bin/rails generate rails_mcp:install Gmail
```

The argument is your provider's name. `Gmail`, `gmail`, `github_api`, `XeroPayroll` are all accepted — the generator normalises to `CamelCase` for class names and `snake_case` for file paths.

## What the generator creates

| Layer | Files |
|---|---|
| Routes | `config/routes.rb` (mount engine + `use_doorkeeper` outside the engine namespace + identity-provider routes) |
| Controllers | `application_controller.rb` (includes engine concerns), `sessions_controller.rb`, `connections_controller.rb`, `tools_controller.rb`, `<provider>_oauth_controller.rb`, `groundwork_oauth_controller.rb` (sign-in) |
| Models | `app/models/<provider>_connection.rb` (STI subclass of `RailsMcp::Connection`) |
| Services | `app/services/<provider>_client_service.rb` (Faraday with timeouts + token refresh under `with_lock` + permanent-error handling + `ReconnectRequired` exception), `app/services/http_form_post.rb` (form POST with 5s open and 10s read timeouts, for the token exchange and refresh) |
| MCP | `app/mcp/<provider>_tool.rb` (host tool base), `app/mcp/<provider>_api_error.rb`, `app/mcp/registry.rb` (empty `ALL_TOOLS`), `app/mcp/tools/.keep` |
| Initializers | `rails_mcp.rb`, `doorkeeper.rb`, `rack_attack.rb`, `content_security_policy.rb`, `app_config.rb`, `zeitwerk.rb` (maps `app/mcp/*` → `Mcp::` namespace), `sentry.rb` (does nothing without `SENTRY_DSN`; errors only, no tracing, profiling, logs or breadcrumbs; scrubs request data, cookies, query strings and the `Authorization` and `Cookie` headers) |
| Views | `layouts/application.html.erb`, `shared/_cowork_tokens.html.erb` (Groundwork design tokens), `_lockup.html.erb`, `_flash.html.erb`, `sessions/new`, `connections/index`, `tools/index`, `doorkeeper/authorizations/new` |
| Patches | `config/application.rb` (Rack::Attack middleware), `config/environments/production.rb` (`force_ssl`, with any uncommented `config.assume_ssl = true` commented out; HSTS, `config.hosts`, mailer host) |
| Database | production on the single Heroku `DATABASE_URL`: `database.yml`, `cache.yml`, `cable.yml` and `production.rb` lose the separate cache/queue/cable databases, and the Solid Cache, Queue and Cable tables become migrations in `db/migrate/` |
| Specs | `.rspec`, `spec/spec_helper.rb`, `spec/rails_helper.rb` (WebMock, `spec/support`, time helpers), an RSpec step in `config/ci.rb`, a Postgres `test` job in `.github/workflows/ci.yml`, and test-only encryption keys in `config/environments/test.rb` so CI needs no master key |
| Credentials | Active Record encryption keys, added to the host's credentials when the master key is present |
| Procfile | `release: bin/rails db:migrate`, `web: bin/rails server -p ${PORT}` |
| Claude Code | `CLAUDE.md`: layout, commands, tool conventions and the security rules for this host |
| Gemfile | adds `doorkeeper`, `faraday`, `faraday-retry`, `sentry-rails`, `rspec-rails`, `webmock` |

Everything in there comes from a battle-tested basecamp-mcp-rails template. You do not need to edit any of these files except where a `# TODO` marker is present.

---

## What you still have to do

The generator drops `# TODO` markers in three files. Search the project for `TODO` after running it.

### 1. OAuth URLs + scopes — `app/controllers/<provider>_oauth_controller.rb`

Open the file and replace the constants near the top:

```ruby
AUTHORIZE_URL = "https://TODO/authorize"
TOKEN_URL     = "https://TODO/token"
USERINFO_URL  = "https://TODO/userinfo"
SCOPES        = "TODO"
```

Quick reference (verify against the provider's own docs):

| Provider | Authorize / Token / Userinfo |
|---|---|
| Google (Gmail, Drive, Calendar, …) | `https://accounts.google.com/o/oauth2/v2/auth` · `https://oauth2.googleapis.com/token` · `https://openidconnect.googleapis.com/v1/userinfo` |
| GitHub | `https://github.com/login/oauth/authorize` · `https://github.com/login/oauth/access_token` · `https://api.github.com/user` |
| Microsoft Graph | `https://login.microsoftonline.com/<tenant>/oauth2/v2.0/authorize` · `…/token` · `https://graph.microsoft.com/v1.0/me` |
| Xero | `https://login.xero.com/identity/connect/authorize` · `https://identity.xero.com/connect/token` · `https://api.xero.com/connections` |

Also adjust `identity_id` / `identity_email` / `identity_name` and the `upsert_connection` helper at the bottom of the file to match the shape of your provider's userinfo response (Google has `sub`, GitHub has `id`, Microsoft has `id`, …).

### 2. API base URL — `app/services/<provider>_client_service.rb`

```ruby
API_BASE  = "https://TODO.example.com"   # → e.g. "https://gmail.googleapis.com/gmail/v1"
TOKEN_URL = "https://TODO/token"          # same value as in the OAuth controller
```

If your provider returns different "permanent error" codes on refresh, update `PERMANENT_REFRESH_ERRORS` too. (Google = `invalid_grant`, GitHub = `bad_refresh_token`, Xero = `invalid_grant`/`unauthorized_client`.)

### 3. Credentials

```sh
bin/rails credentials:edit
```

Add a `<provider>:` block keyed by the provider's underscored name (matches what `app_config.rb` reads):

```yaml
<provider>:
  client_id:     "..."
  client_secret: "..."
  redirect_uri:  "http://localhost:3000/<provider>/callback"
  contact_email: "your-team@example.com"     # included in API User-Agent
```

Production overrides the redirect URI to `https://$APP_HOST/<provider>/callback` automatically.

Sign-in goes through Groundwork. Register an OAuth client for the host in Groundwork with the redirect URI `https://$APP_HOST/groundwork/callback`, then add it:

```yaml
groundwork:
  client_id:     "..."
  client_secret: "..."
  # base_url defaults to https://groundwork.fws.io
```

#### Providers without OAuth

Some APIs authenticate with a key the user pastes in rather than an OAuth grant (Unleashed: API ID + key; Trading 212: API key + secret). For those, delete `<provider>_oauth_controller.rb` and its routes, and add a small controller and form on the connections page that verifies the key against the API, then stores it encrypted (`encrypts :api_key`) on the `<Provider>Connection`, using columns you add to `connections`. Build the client from the stored key instead of refreshing a token. `trading212-mcp-rails` (per-user keys) and `unleashed-mcp-rails` (per-account keys with roles) are worked examples.

### 4. Tools

Write each tool as a separate file under `app/mcp/tools/`, inheriting from the host tool base class (`Mcp::<Provider>Tool`). Then add it to `Mcp::Registry::ALL_TOOLS`.

**Name tools in kebab-case, verb-first: `list-threads`, `get-thread`, `create-card`, `update-todo`, `delete-message`.** This is the engine's native convention — `RailsMcp::BaseTool` auto-derives each tool's MCP annotation hints (read-only / idempotent / destructive) from the leading verb, so a correctly-named tool needs no annotation boilerplate. The mapping is in [Appendix A](#appendix-a--tool-naming--annotation-cheat-sheet). If you name tools any other way (e.g. snake_case `threads_list`), the prefix match fails and **every tool is treated as a destructive write** unless you override `self.annotations` in your host base class — don't, unless you have a deliberate reason.

```ruby
# app/mcp/tools/list_threads_tool.rb
module Mcp::Tools
  class ListThreadsTool < Mcp::GmailTool
    def self.tool_name   = "list-threads"
    def self.description = "List Gmail threads in the inbox."
    def self.input_schema
      {
        type: "object",
        properties: {
          query: { type: "string", description: "Gmail search query (e.g. 'is:unread')" },
          page:  { type: "integer", description: "1-indexed page" }
        }
      }
    end

    def call(query: "in:inbox", page: 1, **)
      conn = client
      data = get_json(conn, "users/me/threads", q: query, pageToken: page)
      format_result(data)
    end
  end
end
```

```ruby
# app/mcp/registry.rb
ALL_TOOLS = [
  Tools::ListThreadsTool,
  Tools::GetThreadTool,
  # …
].freeze
```

The tool name's prefix auto-derives the MCP annotation hints (see [Appendix A](#appendix-a--tool-naming--annotation-cheat-sheet)).

### 5. (Optional) Provider-specific Connection columns

If your provider returns metadata worth surfacing on the dashboard (Xero has `tenant_type`; Basecamp has `product`/`href`/`app_href`), add columns to the engine's shared `connections` table:

```sh
bin/rails g migration AddGmailColumnsToConnections workspace_url:string
```

Adjust `upsert_connection` in the OAuth controller to persist them and update the connections view if you want them rendered.

### 6. Run it

```sh
bin/rails db:create db:migrate
bin/rails server
```

Visit `http://localhost:3000`, sign in via Groundwork, connect the provider account, see your connection listed. From Claude Desktop, add a connector at `http://localhost:3000/mcp` and confirm `tools/list` returns your tools.

### 7. Error monitoring

The generator adds `gem "sentry-rails"` and writes `config/initializers/sentry.rb`. It does nothing until `SENTRY_DSN` is set, so development and test stay quiet. When it is set:

- it sends errors only: no performance tracing (spans), profiling, logs, metrics or session tracking, and `before_send_transaction`, `before_send_log` and `before_send_metric` drop any that get switched on by mistake;
- `send_default_pii` is off, so no user identity, IP address or IP-carrying headers, and stack frames carry no local variables;
- `before_send` drops the request body, cookies and query string, and the `Authorization` and `Cookie` headers, from every event, since MCP requests carry bearer tokens and tool arguments and OAuth callbacks carry codes, and it redacts `Basic`/`Bearer` credentials and filtered parameters (`config.filter_parameters`) from messages, exception messages, extra data and contexts;
- it replaces email addresses with `[email]` in messages, exception messages, the request URL, extra data and contexts, since provider APIs put them in error messages and the privacy policy promises at most an internal user or account number;
- there are no breadcrumbs: outbound HTTP ones would carry provider responses, and Active Support ones carry SQL and cache keys (the sign-in throttle keys hold IP addresses).

The generated `spec/initializers/sentry_spec.rb` checks all of this, so `bin/ci` fails if the initializer loosens. The privacy policy that covers the host (Groundwork's, or the host's own page) promises Sentry receives error reports and nothing else: change it in the same commit as anything that loosens the initializer.

sentry-rails subscribes to `Rails.error`, so the tool failures the engine reports reach Sentry with no other wiring. Create a Sentry project for the host and set `SENTRY_DSN` on Heroku (see Heroku deploy below). Without it, tool failures reach no one. Keep the scrubbing and the spec if you change the initializer.

---

## Heroku deploy

```sh
heroku create <provider>-mcp-rails
heroku addons:create heroku-postgresql:essential-0
heroku config:set RAILS_MASTER_KEY=$(cat config/master.key)
heroku config:set APP_HOST=<provider>-mcp-rails.herokuapp.com
heroku config:set SOLID_QUEUE_IN_PUMA=true
heroku config:set SENTRY_DSN=https://...@...ingest.sentry.io/...   # the Sentry initializer does nothing without it

git push heroku main
```

`APP_HOST` is required — `production.rb` calls `ENV.fetch("APP_HOST")` and boot fails loudly without it. The Procfile's `release` phase runs the engine + host migrations on every deploy.

### Schedule the daily housekeeping

The engine records every tool call and every sign-in attempt (README, **Usage analytics** and **Sign-in history**). `bin/rails rails_mcp:daily` sends the daily tool-call counts to Groundwork (`/analytics/mcp`), removes people who have left Groundwork (their tokens, connections, email address and name; README, **Daily leaver check**), and deletes tool calls and sign-in history older than 90 days. Without it nothing is ever deleted, and the terms promise 90 days. Run it from Heroku Scheduler, because `config/recurring.yml` only runs where Solid Queue does:

```sh
"$(bundle show rails_mcp)/script/heroku-schedule-daily" <provider>-mcp-rails --dry-run
"$(bundle show rails_mcp)/script/heroku-schedule-daily" <provider>-mcp-rails
```

That adds the `scheduler:standard` add-on if needed and a daily job at 02:30 UTC. By hand instead: `heroku addons:create scheduler:standard`, then `heroku addons:open scheduler` and add `bin/rails rails_mcp:daily`, every day at 2:30 AM UTC.

Check it once the host has served a tool call: `heroku run -a <provider>-mcp-rails -- bin/rails rails_mcp:daily` prints "Usage report sent.", and the host appears on Groundwork's `/analytics/mcp`. A 401 there means the Groundwork client id or secret in the host's credentials is wrong.

Register the production redirect URI with the upstream provider's app console: `https://<APP_HOST>/<provider>/callback`.

### Smoke test the deploy

```sh
curl -s -o /dev/null -w "%{http_code}\n" https://<APP_HOST>/up
# → 200

curl -s https://<APP_HOST>/.well-known/oauth-authorization-server | jq .issuer
# → "https://<APP_HOST>"

curl -i -X POST https://<APP_HOST>/mcp -d '{}' -H 'Content-Type: application/json'
# → 401, WWW-Authenticate: Bearer resource_metadata="https://<APP_HOST>/.well-known/oauth-protected-resource"
```

Then sign in via the browser and reconnect from Claude Desktop at `https://<APP_HOST>/mcp`. The OAuth dance should complete and `tools/list` should return your tool count.

---

## Verification checklist

After each phase, confirm:

| Phase | What to confirm |
|---|---|
| Install | `bin/rails routes` shows `/oauth/token` → `doorkeeper/tokens#create` (not `rails_mcp/doorkeeper/...`). Engine migrations applied via `bin/rails db:migrate:status`. |
| OAuth | `GET /<provider>/connect` redirects to the provider's authorize URL with `state` set. |
| Client | From a Rails console: `<Provider>ClientService.for_connection(user.connections.first)` returns a Faraday connection (no exception). |
| Tools | `RailsMcp.config.tool_classes.size` matches your tool count; `tools/list` over MCP returns them. |
| Deploy | All three smoke checks above pass against the deployed Heroku app, and the app has a daily Heroku Scheduler job running `bin/rails rails_mcp:daily`. |

After every code change, `bin/ci` must pass — rspec + rubocop + brakeman + bundler-audit + importmap audit — before commit.

---

## Reference: host security responsibilities

The engine ships defenses for: OAuth scopes per tool, dynamic-client-registration URI validation, RFC 9728 `WWW-Authenticate`, OAuth log redaction. The generator wires in: Faraday timeouts, short timeouts on the provider OAuth calls, a scrubbing Sentry initializer, `reset_session` at sign-in, `APP_HOST`-backed mailer host, CSP, DNS rebinding (`config.hosts`), HSTS preload, `force_ssl` (deliberately without `assume_ssl`, which would make it a no-op behind Heroku's router), Doorkeeper's header-only tokens, the engine's session lifetime, the leaver hook (`on_user_deactivated`), and Rack::Attack throttles.

What you still own: identity-provider OAuth state validation (already in the generated controller — just don't delete it), token refresh locking (`with_lock` — already in the client service), credentials-key hygiene (`config/master.key` + `config/credentials/*.key` must be `.gitignore`d — Rails generators do this by default), running `bin/ci` before each commit.

See the engine `README.md` → **Security responsibilities of the host** for the full table.

---

## Appendix A — Tool naming → annotation cheat sheet

`RailsMcp::BaseTool` auto-derives MCP annotations from the tool name prefix:

| Prefix | Annotation set | Example |
|---|---|---|
| `list-`, `get-`, `search` | `readOnlyHint: true`, `idempotentHint: true` | `list-threads`, `get-thread`, `search-messages` |
| `delete-`, `trash-`, `archive-` | `destructiveHint: true` | `delete-thread`, `trash-message`, `archive-thread` |
| `update-`, `complete-`, `uncomplete-`, `approve-`, `revert-`, `archive-`, `restore-` | `idempotentHint: true` | `update-label`, `approve-timesheet` |

Pick a name from a prefix; the engine sets the annotation hint that the MCP client uses to decide whether the call is safe to retry / commits side-effects.

**Use kebab-case verb-first names** so this works automatically. A name that doesn't start with one of the prefixes above gets `readOnlyHint: false` + `destructiveHint: false` + `idempotentHint: false` — i.e. it's treated as a non-idempotent write, and the engine's per-tool OAuth scope check will demand the `write` scope. If you must use a different convention (basecamp-mcp-rails mirrors its `basecamp-cli-mcp` sibling with snake_case `domain_action` names), override `self.annotations` in your host `Mcp::<Provider>Tool` base class to map your scheme onto the same hints. That's a deliberate, documented deviation — not the default path.

---

## Appendix B — Common pitfalls

- **Tracking the engine by branch** (`branch: "main"`, or a bare `git:` with no ref) → an unreviewed engine change reaches production on the next `bundle update`. Pin `tag: "vX.Y.Z"` and upgrade by reading the CHANGELOG and bumping the tag.
- **`config.assume_ssl = true` behind Heroku** → Rails believes every request is https, so `force_ssl` never redirects and the app answers plain http. Rails 8.1 writes it uncommented when Kamal is skipped; the generator comments it out. Remove it from older hosts.
- **Allowing another connector** → self-registered OAuth clients may only redirect to the known connectors' exact callbacks (Claude's and Grok's), loopback, and https hosts in `OAUTH_DCR_ALLOWED_REDIRECT_HOSTS`. Claude and Grok need no configuration. For any other connector, add its callback host there rather than loosening anything in code.

- **`use_doorkeeper` inside the engine mount** → every `POST /oauth/token` 500s with `uninitialized constant RailsMcp::Doorkeeper`. The generator places it at the host's top-level routes block; don't move it into the engine mount.
- **Missing `reset_session` in the OAuth callback** → session fixation across the privilege boundary. The generated callback has it; don't delete it.
- **Faraday without timeouts** → a hung upstream pins a Puma worker until Heroku H12 fires at 30s. The generated client service has `OPEN_TIMEOUT`/`READ_TIMEOUT`/`WRITE_TIMEOUT`; don't remove them.
- **Mailer host left at `localhost`** → `production.rb` is patched to `ENV.fetch("APP_HOST")`; without `APP_HOST` set on Heroku, boot fails loudly. Set the env var before the first deploy.
- **Narrowing CSP `form-action` to `:self`** → the generated CSP has `policy.form_action :self, :https` because approving or denying on the consent screen submits a form that redirects to the MCP client's https callback. Drop `:https` and the browser blocks that redirect, so no client can finish connecting.
- **Solid Cache / Queue / Cable** on a single `DATABASE_URL` → the generator moves them onto the primary database and adds their tables as migrations. If you install them yourself on an older host, convert `db/*_schema.rb` into migrations under `db/migrate/` so they land in the primary DB on `release`, and remove `config.solid_queue.connects_to` and the `database:`/`connects_to:` lines from `cache.yml`/`cable.yml`.
- **Heroku building with the wrong Ruby** → Heroku reads the Ruby version from `Gemfile.lock`, which only records one when the Gemfile has a `ruby` line. The template adds `ruby file: ".ruby-version"`; add it to older hosts.
- **Re-running the generator on an existing project** offers Thor's standard overwrite prompts. Always review the diff (`git diff`) before accepting overwrites of files you've customised — particularly the OAuth controller and registry.
- **Deleting `config/initializers/zeitwerk.rb`** → every request that resolves the tool list 500s with `uninitialized constant Mcp`. The host's `app/mcp/*` files use the `Mcp::` namespace but live in a `app/<root>/*` autoload root by default; the generated initializer remaps the directory so Zeitwerk loads `Mcp::Registry` from `app/mcp/registry.rb` correctly. Keep it.
