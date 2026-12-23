module RailsMcp
  # Configuration is intentionally a plain object with lazy defaults: hosts can set
  # any subset of values; unset ones derive from `server_name` at read time.
  class Configuration
    attr_writer :server_name, :server_version, :display_name, :resource_name,
                :scopes, :scope_descriptions, :tools, :tool_error_handler,
                :mailer_from, :suggested_account_name, :sign_in_path,
                :trusted_redirect_hosts, :refresh_token_idle_days, :identity_status,
                :allowed_redirect_hosts, :session_lifetime, :on_user_deactivated,
                :mcp_max_body_bytes, :record_tool_calls, :usage_reporter, :tool_call_retention,
                :report_tool_errors, :record_login_activity, :trust_forwarded_header,
                :check_leavers_daily, :leaver_check_limit, :leaver_check_max_removals

    # Whether Rack may take the client's address, scheme and host from the
    # RFC 7239 Forwarded header. Off by default: Heroku's router sets
    # X-Forwarded-For and X-Forwarded-Proto but isn't known to strip a
    # Forwarded header the client sent, and Rack reads Forwarded first, so a
    # client could choose the IP address the per-IP throttles and the
    # sign-in history see. Off, the engine sets Rack::Request.forwarded_priority to
    # [:x_forwarded] at boot. Only a host behind a proxy that writes
    # Forwarded itself should set this to true.
    def trust_forwarded_header
      defined?(@trust_forwarded_header) ? @trust_forwarded_header : false
    end

    # Record every SSO sign-in attempt, successful or not
    # (RailsMcp::LoginActivity): the outcome, a keyed digest of the email
    # address (never the address), the user when known, IP address and user
    # agent. Kept 90 days. Switching it off stops new rows; the daily purge
    # still clears old ones.
    def record_login_activity
      defined?(@record_login_activity) ? @record_login_activity : true
    end

    # Report tool failures that tool_error_handler doesn't map (and that
    # aren't ArgumentError) through Rails.error, so they reach the host's
    # error reporter. The exception's message is sent, so a tool whose
    # exceptions carry sensitive data should map them in the handler.
    def report_tool_errors
      defined?(@report_tool_errors) ? @report_tool_errors : true
    end

    # Record every MCP tool call (RailsMcp::ToolCall): who, which tool, the
    # outcome and how long it took, never arguments or results.
    def record_tool_calls
      defined?(@record_tool_calls) ? @record_tool_calls : true
    end

    # Called with no arguments by RailsMcp::UsageReportJob to send the daily
    # tool-call counts to Groundwork. Hosts point it at their SSO controller:
    #   c.usage_reporter = -> { GroundworkOauthController.report_usage }
    # nil keeps the counts on this host only.
    def usage_reporter
      @usage_reporter
    end

    # How long RailsMcp::ToolCall rows are kept.
    def tool_call_retention
      @tool_call_retention || 90.days
    end

    # Whether the daily job (RailsMcp::UsageReportJob, `rails_mcp:daily`) asks
    # the identity provider about every user and removes those who have left
    # (RailsMcp::LeaverCheck). On by default; needs identity_status.
    def check_leavers_daily
      defined?(@check_leavers_daily) ? @check_leavers_daily : true
    end

    # The most users the daily leaver check asks about in one run, oldest
    # first. Each is one request to the identity provider.
    def leaver_check_limit
      @leaver_check_limit || 1_000
    end

    # The most leavers one daily run will remove. Finding more removes none
    # and reports RailsMcp::LeaverCheck::TooManyLeavers, in case the identity
    # provider is wrongly saying everyone has gone.
    def leaver_check_max_removals
      @leaver_check_max_removals || 10
    end

    def server_name
      @server_name || Rails.application.class.module_parent_name.underscore
    end

    def server_version
      @server_version || "0.1.0"
    end

    def display_name
      @display_name || server_name.titleize
    end

    def resource_name
      @resource_name || "#{display_name} Server"
    end

    def scopes
      @scopes || %w[read write]
    end

    def scope_descriptions
      @scope_descriptions || {}
    end

    def tools
      @tools || -> { RailsMcp::Registry.all_tools }
    end

    # `tools` may be a list, a zero-arity proc (same tools for everyone), or a
    # proc taking the MCP user, so a host can expose a different tool set per
    # user. The MCP controller resolves both tools/list and tools/call through
    # this, so a tool left out for a user is neither listed nor callable.
    def tool_classes(user = nil)
      list =
        if !tools.respond_to?(:call) then tools
        elsif tools.arity.zero?      then tools.call
        else                              tools.call(user)
        end
      Array(list)
    end

    def tool_error_handler
      @tool_error_handler
    end

    # Deprecated no-ops: `mailer_from` and `suggested_account_name` only fed
    # the removed invitation mailer and onboarding page. The writers stay so
    # existing host initializers don't break.

    def sign_in_path
      @sign_in_path || ->(_request) { "/sign_in" }
    end

    # Refresh tokens unused for this many days are refused (nil disables).
    def refresh_token_idle_days
      defined?(@refresh_token_idle_days) ? @refresh_token_idle_days : 30
    end

    # ->(user) { RailsMcp::IdentityStanding | :active | :inactive | :unknown },
    # asked on every refresh, at the consent screen and at SSO sign-in.
    # Hosts point it at their SSO controller:
    #   c.identity_status = ->(user) { GroundworkOauthController.identity_status(user) }
    # :unknown fails closed (the refresh or authorization is refused, and
    # reported). nil disables the check.
    def identity_status
      @identity_status
    end

    # Called with the RailsMcp::User once the identity provider says they
    # have left (deleted, or a member of nothing), after their MCP tokens are
    # revoked. Hosts use it to delete stored upstream credentials:
    #   c.on_user_deactivated = ->(user) { user.connections.destroy_all }
    def on_user_deactivated
      @on_user_deactivated
    end

    # Hosts a self-registered OAuth client may send codes to over https, on
    # top of Claude's own callbacks and loopback (see RailsMcp::RedirectUris).
    # Defaults to the comma-separated OAUTH_DCR_ALLOWED_REDIRECT_HOSTS
    # environment variable, read on each check.
    def allowed_redirect_hosts
      list = @allowed_redirect_hosts.nil? ? ENV.fetch(RedirectUris::ENV_KEY, "").split(",") : Array(@allowed_redirect_hosts)
      list.map { |host| host.to_s.strip.downcase }.reject(&:empty?)
    end

    # Absolute lifetime of the browser session the engine signs people in
    # with. Past it the session is reset and the person signs in through the
    # identity provider again, which is what stops a leaver's old cookie
    # minting fresh MCP tokens. nil disables (not recommended).
    def session_lifetime
      defined?(@session_lifetime) ? @session_lifetime : 12.hours
    end

    # Largest POST /mcp body accepted, in bytes; bigger is refused with 413
    # before anything is parsed.
    def mcp_max_body_bytes
      @mcp_max_body_bytes || 1.megabyte
    end

    # Redirect hosts the consent screen treats as known MCP clients (https
    # only, subdomains match). Claude's own callbacks and plain-http loopback
    # are always treated as known; anything else is shown as unverified.
    def trusted_redirect_hosts
      @trusted_redirect_hosts || %w[claude.ai claude.com]
    end
  end
end
