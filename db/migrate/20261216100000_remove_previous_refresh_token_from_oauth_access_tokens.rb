# Doorkeeper revokes a refresh token on use when oauth_access_tokens has a
# previous_refresh_token column ("revoke on use"): the old refresh token
# stays valid until the new access token is first used, so a stolen refresh
# token used before the victim's next call starts a second token chain that
# reuse detection never sees. Without the column Doorkeeper revokes the old
# refresh token as part of the refresh, under a row lock
# (Doorkeeper::OAuth::RefreshTokenRequest#before_successful_response).
#
# Rows still waiting for that first use name a refresh token that would stay
# valid forever once the column is gone. Those refresh tokens are revoked
# first, as Doorkeeper would have done, so every chain has exactly one live
# refresh token afterwards. The table is locked for the few milliseconds this
# takes, so a dyno still running the previous engine can't add a waiting row
# between the revocation and the drop. If the lock can't be had within 10
# seconds the migration fails and changes nothing (on Heroku the release phase
# fails and the previous release keeps running), so it can be retried.
#
# Values written before HashExistingOauthTokens may still be plain text while
# refresh_token holds the SHA-256 digest, so both forms are matched.
#
# `down` adds the column back (empty) and puts Doorkeeper back into revoke on
# use; the revocations stay.
class RemovePreviousRefreshTokenFromOauthAccessTokens < ActiveRecord::Migration[8.1]
  HASHED = /\A[0-9a-f]{64}\z/

  def up
    return unless column_exists?(:oauth_access_tokens, :previous_refresh_token)

    if postgresql?
      execute("SET LOCAL lock_timeout = '10s'")
      execute("LOCK TABLE oauth_access_tokens IN ACCESS EXCLUSIVE MODE")
    end
    revoke_waiting_refresh_tokens
    remove_column :oauth_access_tokens, :previous_refresh_token
  end

  def down
    return if column_exists?(:oauth_access_tokens, :previous_refresh_token)

    add_column :oauth_access_tokens, :previous_refresh_token, :string, null: false, default: ""
  end

  private

  def revoke_waiting_refresh_tokens
    previous = select_values(<<~SQL)
      SELECT DISTINCT previous_refresh_token FROM oauth_access_tokens WHERE previous_refresh_token <> ''
    SQL
    candidates = previous.flat_map { |value| value.match?(HASHED) ? [ value ] : [ value, Digest::SHA256.hexdigest(value) ] }.uniq

    revoked = candidates.each_slice(500).sum do |slice|
      exec_update(ActiveRecord::Base.sanitize_sql_array([
        "UPDATE oauth_access_tokens SET revoked_at = ? WHERE revoked_at IS NULL AND refresh_token IN (?)",
        Time.current, slice
      ]))
    end
    say "revoked #{revoked} refresh token(s) still waiting for their replacement's first use"
  end

  def postgresql?
    connection.adapter_name.match?(/postg/i)
  end
end
