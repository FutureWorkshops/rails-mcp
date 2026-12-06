require "openssl"

module RailsMcp
  # One attempt to sign in through the identity provider, recorded by
  # OauthClientController#callback whether it worked or not, so there is a
  # record of who signed in to this host, from where, and what went wrong.
  #
  # The email address is never stored, only a keyed digest of it
  # (identity_digest), so a row can be matched to an address you already have
  # but can't be read back. A known user is on the row by id. failure_reason
  # is a short machine reason for operators; it never reaches the person
  # signing in or a log line.
  #
  # Kept for RETENTION (90 days): RailsMcp::UsageReportJob, run daily by
  # `bin/rails rails_mcp:daily`, deletes older rows.
  class LoginActivity < ApplicationRecord
    self.table_name = "mcp_login_activities"

    RETENTION = 90.days
    USER_AGENT_LIMIT = 500
    STRATEGY = "sso".freeze
    FAILURE_REASONS = %w[invalid_state provider_error inactive callback_error].freeze

    belongs_to :user, class_name: "RailsMcp::User", optional: true

    validates :strategy, presence: true
    validates :success, inclusion: { in: [ true, false ] }
    validates :failure_reason, inclusion: { in: FAILURE_REASONS }, allow_nil: true

    # Writes one row. Raises on failure: callers that must not be stopped by
    # it (the sign-in) rescue and report.
    def self.record!(success:, request:, context:, failure_reason: nil, email: nil, user: nil)
      create!(
        strategy:        STRATEGY,
        success:         success,
        failure_reason:  failure_reason,
        identity_digest: digest(email),
        user:            user,
        context:         context,
        ip:              request.remote_ip,
        user_agent:      request.user_agent.to_s.first(USER_AGENT_LIMIT).presence
      )
    end

    # HMAC-SHA256 of the lower-cased address, keyed from the host's
    # secret_key_base, so the digest of an address can't be computed without
    # the host's secrets. nil for no address.
    def self.digest(email)
      normalised = email.to_s.strip.downcase
      return nil if normalised.empty?

      OpenSSL::HMAC.hexdigest("SHA256", digest_key, normalised)
    end

    def self.digest_key
      Rails.application.key_generator.generate_key("login_activities", 32)
    end

    # Rows for an address, newest first: `LoginActivity.for_email("jo@x.com")`.
    def self.for_email(email)
      where(identity_digest: digest(email)).order(created_at: :desc)
    end

    def self.purge!(now: Time.current)
      where(created_at: ...(now - RETENTION)).in_batches(of: 5_000).delete_all
    end
  end
end
