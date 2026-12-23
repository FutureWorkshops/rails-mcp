module RailsMcp
  # The daily check that catches people who have left. Without it the engine
  # only learns someone has gone when they next refresh a token, open a consent
  # screen or sign in, so a leaver who never comes back keeps their name, email
  # address and stored provider credentials here indefinitely. The privacy
  # policies say those are kept while the Groundwork account is active.
  #
  # Each day RailsMcp::UsageReportJob asks the identity provider about every
  # user not yet removed (oldest first, up to config.leaver_check_limit) and:
  #
  # - :active: brings the role and mirrored account up to date, as a refresh
  #   would (IdentityCheck.reconcile!).
  # - :inactive: revokes every token, runs the host's on_user_deactivated hook,
  #   deletes the user's connections, and replaces the email address and name
  #   with placeholders. The row and its identity_id stay, so tool-call and
  #   sign-in records keep their user, and a person who comes back is matched
  #   on sign-in and gets their details back.
  # - :unknown: changes nothing (the IdP couldn't be asked; tomorrow's run
  #   tries again). One warning a run is reported, not one per user.
  #
  # A brake: when one run finds more leavers than
  # config.leaver_check_max_removals, it removes none of them and reports
  # LeaverCheck::TooManyLeavers instead, because an identity provider that
  # wrongly says everyone has gone would otherwise wipe every connection.
  # Someone checks, then runs the job again with a higher limit.
  #
  # Does nothing without an identity_status hook, or with
  # config.check_leavers_daily = false.
  module LeaverCheck
    REMOVED_EMAIL_DOMAIN = "removed.invalid".freeze

    class TooManyLeavers < StandardError; end

    module_function

    # Returns a Hash of counts (:active, :removed, :unknown, :held), or
    # :skipped. :held counts leavers not removed because of the brake.
    def run(limit: RailsMcp.config.leaver_check_limit, max_removals: RailsMcp.config.leaver_check_max_removals)
      return :skipped unless RailsMcp.config.identity_status && RailsMcp.config.check_leavers_daily

      counts  = { active: 0, removed: 0, unknown: 0, held: 0 }
      leavers = []
      not_removed.order(:id).limit(limit).each do |user|
        outcome, standing = RailsMcp::IdentityCheck.check(user)
        case outcome
        when :active   then counts[:active] += 1
        when :inactive then leavers << [ user, standing&.reason.presence || "inactive" ]
        else counts[:unknown] += 1
        end
      end

      if leavers.size > max_removals
        counts[:held] = leavers.size
        report_held(leavers.size, max_removals)
      else
        leavers.each { |user, reason| remove!(user, reason: reason) }
        counts[:removed] = leavers.size
      end

      report_unknown(counts[:unknown]) if counts[:unknown].positive?
      Rails.logger.info("[rails_mcp] leaver check: #{counts.map { |k, v| "#{v} #{k}" }.join(", ")}")
      counts
    end

    def not_removed
      RailsMcp::User.where.not("email LIKE ?", "%@#{REMOVED_EMAIL_DOMAIN}")
    end

    def removed?(user)
      user.email.to_s.end_with?("@#{REMOVED_EMAIL_DOMAIN}")
    end

    def remove!(user, reason:)
      RailsMcp::IdentityCheck.deactivate!(user, reason: "daily check: #{reason}")
      user.connections.destroy_all
      # update_columns: the placeholder must land even if another validation
      # on the row (an email the IdP has since changed) would fail.
      user.update_columns(email: "user-#{user.id}@#{REMOVED_EMAIL_DOMAIN}", name: nil, updated_at: Time.current)
    end

    def report_unknown(count)
      Rails.logger.warn("[rails_mcp] leaver check: the identity provider could not confirm #{count} user(s)")
      Rails.error.report(
        RailsMcp::IdentityUnavailable.new("daily leaver check: identity provider could not confirm #{count} user(s)"),
        handled: true, severity: :warning, context: { rails_mcp: "leaver check" }
      )
    end

    def report_held(found, max_removals)
      message = "daily leaver check found #{found} leavers, more than leaver_check_max_removals (#{max_removals}): " \
                "removed none. Check the identity provider, then raise the limit for one run if they really have left."
      Rails.logger.error("[rails_mcp] #{message}")
      Rails.error.report(TooManyLeavers.new(message), handled: true, context: { rails_mcp: "leaver check" })
    end

    private_class_method :report_unknown, :report_held
  end
end
