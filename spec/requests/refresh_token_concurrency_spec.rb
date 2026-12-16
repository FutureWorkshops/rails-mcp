require "rails_helper"

# Real threads racing to refresh with one refresh token. No wrapping
# transaction: each thread needs its own connection and has to see the
# others' commits, so the rows are cleaned up by hand.
RSpec.describe "Concurrent refreshes with one refresh token (SS-9)" do
  self.use_transactional_tests = false

  let!(:account) { RailsMcp::Account.create!(name: "Race") }
  let!(:user) { account.users.create!(email: "race@example.com", identity_id: "gw-race") }
  let!(:client_app) { Doorkeeper::Application.create!(name: "Claude", redirect_uri: "https://claude.ai/cb", scopes: "read write", confidential: false) }

  after do
    Doorkeeper::AccessToken.where(application_id: client_app.id).delete_all
    client_app.delete
    user.delete
    account.delete
  end

  it "issues one new token, and the losers' attempts revoke it as reuse" do
    plaintext = Doorkeeper::AccessToken.create!(application: client_app, resource_owner_id: user.id, scopes: "read write",
                                                expires_in: 3600, use_refresh_token: true).plaintext_refresh_token
    credentials = Doorkeeper::OAuth::Client::Credentials.new(client_app.uid, nil)
    racers = 4
    barrier = Concurrent::CyclicBarrier.new(racers)

    results = Array.new(racers) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          request = Doorkeeper::OAuth::RefreshTokenRequest.new(Doorkeeper.config, Doorkeeper::AccessToken.by_refresh_token(plaintext), credentials)
          barrier.wait(5) # every racer has loaded the still-live token
          request.authorize.is_a?(Doorkeeper::OAuth::TokenResponse) ? :refreshed : :refused
        rescue Doorkeeper::Errors::InvalidGrantReuse
          :reuse
        end
      end
    end.map(&:value)

    expect(results.tally).to eq(refreshed: 1, reuse: racers - 1)
    tokens = Doorkeeper::AccessToken.where(application_id: client_app.id)
    expect(tokens.count).to eq(2)
    expect(tokens.where(revoked_at: nil)).to be_empty
  end
end
