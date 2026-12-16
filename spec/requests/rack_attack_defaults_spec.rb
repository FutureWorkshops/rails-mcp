require "rails_helper"

RSpec.describe "Rack::Attack defaults", type: :request do
  before do
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    Rack::Attack.reset!
    Rack::Attack.throttles.clear
    RailsMcp::RackAttackDefaults.apply!(
      register_per_ip:        { limit: 2, period: 60 },
      mcp_per_token:          { limit: 2, period: 60 },
      mcp_per_ip:             { limit: 100, period: 60 },
      sso_callback_per_ip:    { limit: 2, period: 60 },
      sso_callback_path:      "/test_sso/callback"
    )
  end

  after do
    Rack::Attack.throttles.clear
  end

  # Rack::Attack normalises PATH_INFO itself in a Rails app, but the
  # throttles must not depend on that: an app mounted under a SCRIPT_NAME,
  # or a future Rack::Attack, would let /mcp/ past an exact match.
  describe "path matching" do
    def discriminator(name, path, method: "POST", **env)
      req = Rack::Attack::Request.new(Rack::MockRequest.env_for("http://x#{path}", method: method, "REMOTE_ADDR" => "1.2.3.4", **env))
      Rack::Attack.throttles[name].block.call(req)
    end

    it "normalises repeated and trailing slashes in every throttle" do
      %w[/oauth/register/ //oauth/register /x/oauth/register/].each do |path|
        expect(discriminator("rails_mcp/oauth/register by ip", path)).to eq("1.2.3.4"), path
      end
      %w[/mcp/ //mcp /mcp//].each do |path|
        expect(discriminator("rails_mcp/mcp by ip", path)).to eq("1.2.3.4"), path
        expect(discriminator("rails_mcp/mcp by token", path, "HTTP_AUTHORIZATION" => "Bearer t")).to be_present, path
      end
      %w[/test_sso/callback/ //test_sso//callback].each do |path|
        expect(discriminator("rails_mcp/sso callback by ip", path, method: "GET")).to eq("1.2.3.4"), path
      end
    end

    it "still ignores other paths, and the root" do
      expect(discriminator("rails_mcp/mcp by ip", "/")).to be_nil
      expect(discriminator("rails_mcp/mcp by ip", "/mcpx")).to be_nil
      expect(discriminator("rails_mcp/oauth/register by ip", "/oauth/registered")).to be_nil
      expect(discriminator("rails_mcp/sso callback by ip", "/", method: "GET")).to be_nil
    end
  end

  describe "POST /oauth/register" do
    it "throttles after the configured limit" do
      2.times do |i|
        post "/oauth/register",
          params: { redirect_uris: [ "http://127.0.0.1:#{4000 + i}/cb" ] }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.2.3.4" }
        expect(response).to have_http_status(:created)
      end

      post "/oauth/register",
        params: { redirect_uris: [ "http://127.0.0.1:5000/cb" ] }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.2.3.4" }
      expect(response).to have_http_status(:too_many_requests)
    end

    it "isolates throttle buckets per IP" do
      2.times do |i|
        post "/oauth/register",
          params: { redirect_uris: [ "http://127.0.0.1:#{4000 + i}/cb" ] }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.1.1.1" }
        expect(response).to have_http_status(:created)
      end

      post "/oauth/register",
        params: { redirect_uris: [ "http://127.0.0.1:5001/cb" ] }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "9.9.9.9" }
      expect(response).to have_http_status(:created)
    end

    # Rails routes /oauth/register/ and //oauth/register to the same action,
    # so each spelling has to count against the same bucket.
    it "counts other spellings of the path against the same limit" do
      %w[/oauth/register/ //oauth//register].each_with_index do |path, i|
        post path,
          params: { redirect_uris: [ "http://127.0.0.1:#{4000 + i}/cb" ] }.to_json,
          headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.2.3.4" }
        expect(response).to have_http_status(:created)
      end

      post "/oauth/register/",
        params: { redirect_uris: [ "http://127.0.0.1:5000/cb" ] }.to_json,
        headers: { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.2.3.4" }
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "POST /mcp throttling by bearer token" do
    let(:user) do
      account = RailsMcp::Account.create!(name: "Acme")
      account.users.create!(email: "u@example.com", identity_id: "id-1")
    end

    let(:token) do
      app = Doorkeeper::Application.create!(name: "T", redirect_uri: "https://example.com/cb", scopes: "read write", confidential: false)
      Doorkeeper::AccessToken.create!(application_id: app.id, resource_owner_id: user.id, scopes: "read write", expires_in: 3600, use_refresh_token: false)
    end

    it "throttles to the per-token limit" do
      body = { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json
      headers = { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token.plaintext_token}" }

      2.times { post "/mcp", params: body, headers: headers }
      post "/mcp", params: body, headers: headers
      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts /mcp/ and //mcp against the same per-token limit" do
      body = { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json
      headers = { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token.plaintext_token}" }

      post "/mcp/", params: body, headers: headers
      expect(response).to have_http_status(:ok)
      post "//mcp", params: body, headers: headers
      expect(response).to have_http_status(:ok)
      post "/mcp/", params: body, headers: headers
      expect(response).to have_http_status(:too_many_requests)
    end

    # Doorkeeper accepts the scheme in any case, so the throttle must too.
    it "keys a lower-case bearer header on the same token" do
      body = { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json

      post "/mcp", params: body, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token.plaintext_token}" }
      post "/mcp", params: body, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "bearer #{token.plaintext_token}" }
      expect(response).to have_http_status(:ok)
      post "/mcp", params: body, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "BEARER  #{token.plaintext_token}" }
      expect(response).to have_http_status(:too_many_requests)
    end

    it "keys on a digest of the token, never the token itself" do
      req = Rack::Attack::Request.new(Rack::MockRequest.env_for("/mcp/", method: "POST", "HTTP_AUTHORIZATION" => "bearer abc"))
      key = Rack::Attack.throttles["rails_mcp/mcp by token"].block.call(req)

      expect(key).to eq(Digest::SHA256.hexdigest("abc"))
    end
  end

  describe "POST /mcp throttling by IP" do
    before do
      Rack::Attack.throttles.clear
      RailsMcp::RackAttackDefaults.apply!(mcp_per_token: { limit: 0, period: 60 }, mcp_per_ip: { limit: 2, period: 60 })
    end

    it "counts /mcp/ against the same per-IP limit" do
      body = { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json
      headers = { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => "1.2.3.4" }

      post "/mcp", params: body, headers: headers
      post "/mcp/", params: body, headers: headers
      expect(response).to have_http_status(:unauthorized)
      post "//mcp/", params: body, headers: headers
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "GET the SSO callback" do
    def hit(ip)
      get "/test_sso/callback", params: { state: "forged" }, headers: { "REMOTE_ADDR" => ip }
    end

    it "throttles per IP, before anything is recorded" do
      2.times { hit("1.2.3.4") }
      expect(RailsMcp::LoginActivity.count).to eq(2)

      hit("1.2.3.4")
      expect(response).to have_http_status(:too_many_requests)
      expect(RailsMcp::LoginActivity.count).to eq(2)

      hit("9.9.9.9")
      expect(response).to have_http_status(:redirect)
    end

    it "counts /callback/ and //callback against the same limit" do
      get "/test_sso/callback/", params: { state: "forged" }, headers: { "REMOTE_ADDR" => "1.2.3.4" }
      get "//test_sso//callback", params: { state: "forged" }, headers: { "REMOTE_ADDR" => "1.2.3.4" }
      expect(RailsMcp::LoginActivity.count).to eq(2)

      get "/test_sso/callback/", params: { state: "forged" }, headers: { "REMOTE_ADDR" => "1.2.3.4" }
      expect(response).to have_http_status(:too_many_requests)
      expect(RailsMcp::LoginActivity.count).to eq(2)
    end

    it "matches a configured path given with a trailing slash" do
      Rack::Attack.throttles.clear
      RailsMcp::RackAttackDefaults.apply!(sso_callback_per_ip: { limit: 1, period: 60 }, sso_callback_path: "/test_sso/callback/")

      hit("1.2.3.4")
      hit("1.2.3.4")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "targets /groundwork/callback by default" do
      expect(RailsMcp::RackAttackDefaults::SSO_CALLBACK_PATH).to eq("/groundwork/callback")
    end
  end
end
