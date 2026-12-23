# Sentry error reporting: the rails_mcp standard (the engine's generator
# template). Hosts generated before 2.1.0 should copy this file.
#
# Initialised only when SENTRY_DSN is set, so development, test and an app
# without a Sentry project stay quiet. sentry-rails subscribes to Rails.error,
# so the tool failures the engine reports (with the tool's name, never its
# arguments or result) and anything this app reports reach Sentry.
#
# What Sentry receives must match the privacy policy that covers this host
# (Groundwork's for FW connectors, or the host's own privacy page): an
# error report when something goes wrong, and nothing else:
#
#   - errors only: no performance tracing (spans), profiling, logs, metrics
#     or session tracking. The before_send_* hooks drop any of them that get
#     switched on by mistake.
#   - no default PII: no user identity, IP address or IP-carrying headers.
#   - before_send drops request bodies, cookies and query strings, keeps
#     only the request headers in `headers` below (so no Authorization,
#     Cookie, or Referer, which carries the previous page's query string),
#     and redacts credentials and filtered parameters
#     (config.filter_parameters) from messages, exception messages, extra
#     data and contexts.
#   - no email addresses: provider APIs put them in error messages ("no
#     mailbox for jo@example.com"), so before_send replaces any it finds in
#     messages, exception messages, the request URL, extra data and contexts
#     with [email]. The policy promises at most an internal user or account
#     number.
#   - no breadcrumbs: outbound HTTP breadcrumbs would carry provider
#     data, and Active Support ones carry SQL and cache keys (the sign-in
#     throttle keys hold IP addresses).
#   - no local variables in stack frames: they can hold tokens and content.
#
# Change that policy in the same commit as anything that loosens this.
if ENV["SENTRY_DSN"].present?
  Sentry.init do |config|
    config.dsn         = ENV["SENTRY_DSN"]
    config.environment = Rails.env
    config.release     = ENV["HEROKU_SLUG_COMMIT"].presence

    config.send_default_pii = false
    config.data_collection.stack_frame_variables = false
    config.breadcrumbs_logger = []
    config.before_breadcrumb  = ->(_breadcrumb, _hint) { nil }

    # Errors only.
    config.traces_sample_rate      = nil
    config.profiles_sample_rate    = nil
    config.auto_session_tracking   = false
    config.enabled_patches        -= [ :logger ]
    config.before_send_transaction = ->(_event, _hint) { nil }
    config.before_send_log         = ->(_log) { nil }
    config.before_send_metric      = ->(_metric) { nil }

    parameter_filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    credential       = %r{\b(Basic|Bearer)\s+[A-Za-z0-9+/=._~-]+}i
    email            = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/
    headers          = %w[accept content-length content-type host user-agent x-request-id].freeze
    redact           = lambda do |value|
      case value
      when String then value.gsub(credential, '\1 [Filtered]').gsub(email, "[email]")
      when Hash   then value.transform_values { |v| redact.(v) }
      when Array  then value.map { |v| redact.(v) }
      else value
      end
    end

    config.before_send = lambda do |event, _hint|
      if (request = event.request)
        request.data         = nil
        request.cookies      = nil
        request.query_string = nil
        request.headers      = (request.headers || {}).select { |key, _| headers.include?(key.to_s.downcase) }
        request.url          = redact.(request.url)
      end
      event.message  = redact.(event.message)
      event.extra    = redact.(parameter_filter.filter(event.extra))    if event.extra.is_a?(Hash)
      event.contexts = redact.(parameter_filter.filter(event.contexts)) if event.contexts.is_a?(Hash)
      if event.respond_to?(:exception)
        event.exception&.values&.each { |exception| exception.value = redact.(exception.value) }
      end
      event
    end

    # Scanners probe /.env, /wp-login.php and the like; don't let that noise
    # drown the issue feed.
    config.excluded_exceptions += %w[
      ActionController::RoutingError
      ActionController::UnknownFormat
      ActionController::UrlGenerationError
    ]
  end
end
