require "rails_helper"
require Rails.root.join("../../db/migrate/20261216100000_remove_previous_refresh_token_from_oauth_access_tokens").to_s

RSpec.describe RemovePreviousRefreshTokenFromOauthAccessTokens do
  let(:app) { Doorkeeper::Application.create!(name: "C", redirect_uri: "https://claude.ai/cb", scopes: "read", confidential: false) }
  let(:connection) { ActiveRecord::Base.connection }

  # Runs inside the example's transaction, so the schema changes roll back.
  # Only raw SQL touches the table while the column is back, and the caches
  # are cleared afterwards, so nothing keeps the temporary column's shape.
  after do
    connection.schema_cache.clear_data_source_cache!("oauth_access_tokens")
    Doorkeeper::AccessToken.reset_column_information
  end

  def issue
    Doorkeeper::AccessToken.create!(application: app, resource_owner_id: 1, scopes: "read", expires_in: 3600, use_refresh_token: true)
  end

  def migrate(direction)
    ActiveRecord::Migration.suppress_messages { described_class.new.public_send(direction) }
  end

  def set_previous(token, value)
    connection.execute(ActiveRecord::Base.sanitize_sql_array([ "UPDATE oauth_access_tokens SET previous_refresh_token = ? WHERE id = ?", value, token.id ]))
  end

  def revoked?(token)
    connection.select_value("SELECT revoked_at FROM oauth_access_tokens WHERE id = #{token.id.to_i}").present?
  end

  it "revokes refresh tokens still waiting for their replacement's first use before dropping the column" do
    waiting, replacement = issue, issue
    legacy, legacy_replacement = issue, issue
    legacy.update_columns(refresh_token: Digest::SHA256.hexdigest("plain-refresh"))
    unrelated = issue

    migrate(:down)
    expect(connection.column_exists?(:oauth_access_tokens, :previous_refresh_token)).to be(true)
    set_previous(replacement, waiting.refresh_token)       # hashed, as Doorkeeper writes it today
    set_previous(legacy_replacement, "plain-refresh")      # written before tokens were hashed

    migrate(:up)

    expect(connection.column_exists?(:oauth_access_tokens, :previous_refresh_token)).to be(false)
    expect(revoked?(waiting)).to be(true)
    expect(revoked?(legacy)).to be(true)
    expect([ replacement, legacy_replacement, unrelated ].map { |t| revoked?(t) }).to all(be(false))
  end

  it "does nothing when the column is already gone" do
    expect { migrate(:up) }.not_to raise_error
  end
end
