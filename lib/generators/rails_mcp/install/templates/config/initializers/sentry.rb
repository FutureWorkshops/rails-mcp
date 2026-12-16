# Sentry error reporting, initialised only when SENTRY_DSN is set, so
# development, test and a host without a Sentry project stay quiet.
# sentry-rails subscribes to Rails.error, so the tool failures the engine
# reports (and anything the host reports) reach Sentry.
if ENV["SENTRY_DSN"].present?
  Sentry.init do |config|
    config.dsn = ENV["SENTRY_DSN"]
    config.environment = Rails.env
    config.release = ENV["HEROKU_SLUG_COMMIT"].presence

    # No :http_logger: breadcrumbs of outbound provider requests would carry
    # user content into error reports.
    config.breadcrumbs_logger = [ :active_support_logger ]

    # Requests to /mcp carry the user's bearer token and tool arguments, OAuth
    # callbacks carry codes in the query string, and session cookies are
    # replayable. Keep them out of Sentry: no default PII, and scrub what the
    # SDK still sends.
    config.send_default_pii = false
    config.before_send = lambda do |event, _hint|
      if (request = event.request)
        request.data         = nil
        request.cookies      = nil
        request.query_string = nil
        request.headers      = (request.headers || {}).reject { |key, _| key.to_s.match?(/authorization|cookie/i) }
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
