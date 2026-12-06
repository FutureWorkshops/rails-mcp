require "rails_helper"

RSpec.describe "Recording SSO sign-ins", type: :request do
  let(:headers) { { "HTTP_USER_AGENT" => "Mozilla/5.0 (test)", "REMOTE_ADDR" => "203.0.113.7" } }

  def primed_state
    get "/test_sso/connect"
    Rack::Utils.parse_query(URI.parse(response.location).query).fetch("state")
  end

  def stub_identity(email: "jo@example.com")
    allow_any_instance_of(TestSsoController).to receive(:exchange_code).and_return(access_token: "at")
    allow_any_instance_of(TestSsoController).to receive(:fetch_userinfo).and_return(
      "sub" => "s-1", "email" => email, "name" => "Jo",
      "accounts" => [ { "id" => "100", "name" => "Acme", "role" => "member" } ]
    )
  end

  def callback(params)
    get "/test_sso/callback", params: params, headers: headers
  end

  def row
    RailsMcp::LoginActivity.sole
  end

  it "records a successful sign-in with the user, never the address" do
    stub_identity
    callback(code: "c", state: primed_state)

    user = RailsMcp::User.find_by!(identity_id: "s-1")
    expect(row).to have_attributes(success: true, failure_reason: nil, user_id: user.id, strategy: "sso",
                                   identity_digest: RailsMcp::LoginActivity.digest("jo@example.com"),
                                   context: "test_sso#callback", ip: "203.0.113.7", user_agent: "Mozilla/5.0 (test)")
    expect(row.attributes.values.map(&:to_s).join).not_to include("jo@example.com")
    expect(flash[:notice]).to eq("Signed in as jo@example.com.")
  end

  it "records an invalid state" do
    stub_identity
    primed_state
    callback(code: "c", state: "forged")

    expect(row).to have_attributes(success: false, failure_reason: "invalid_state", user_id: nil, identity_digest: nil)
    expect(flash[:alert]).to eq("Invalid SSO state. Please try again.")
  end

  it "records the identity provider's refusal, but not its error text" do
    callback(state: primed_state, error: "access_denied")

    expect(row).to have_attributes(success: false, failure_reason: "provider_error", user_id: nil, identity_digest: nil)
    expect(row.attributes.values.map(&:to_s).join).not_to include("access_denied")
    expect(flash[:alert]).to eq("Sign-in failed. Please try again.")
  end

  it "records somebody the identity provider says has left, with the user" do
    stub_identity
    RailsMcp.config.identity_status = ->(_u) { RailsMcp::IdentityStanding.new(:inactive) }

    callback(code: "c", state: primed_state)

    expect(row).to have_attributes(success: false, failure_reason: "inactive",
                                   user_id: RailsMcp::User.find_by!(identity_id: "s-1").id,
                                   identity_digest: RailsMcp::LoginActivity.digest("jo@example.com"))
    expect(flash[:alert]).to eq("Your account no longer gives you access to Dummy.")
  end

  it "records a failed token exchange, with no identity" do
    allow_any_instance_of(TestSsoController).to receive(:exchange_code).and_raise(RuntimeError, "Token exchange failed: HTTP 500")

    callback(code: "c", state: primed_state)

    expect(row).to have_attributes(success: false, failure_reason: "callback_error", user_id: nil, identity_digest: nil)
    expect(flash[:alert]).to eq("Sign-in failed. Please try again.")
  end

  it "records a failed upsert with the address from userinfo" do
    stub_identity(email: "not an email")

    callback(code: "c", state: primed_state)

    expect(row).to have_attributes(success: false, failure_reason: "callback_error", user_id: nil,
                                   identity_digest: RailsMcp::LoginActivity.digest("not an email"))
  end

  it "never puts the failure reason in a log line" do
    logged = []
    allow(Rails.logger).to receive(:warn) { |msg = nil, &block| logged << (msg || block&.call).to_s }
    allow(Rails.logger).to receive(:error) { |msg = nil, &block| logged << (msg || block&.call).to_s }
    allow_any_instance_of(TestSsoController).to receive(:exchange_code).and_raise(RuntimeError, "boom")

    callback(code: "c", state: primed_state)

    expect(row.failure_reason).to eq("callback_error")
    expect(logged.join).not_to include("callback_error")
  end

  it "doesn't record when switched off" do
    RailsMcp.configure { |c| c.record_login_activity = false }
    stub_identity

    callback(code: "c", state: primed_state)

    expect(session[:user_id]).to be_present
    expect(RailsMcp::LoginActivity.count).to eq(0)
  end

  it "never stops a sign-in when recording fails, and logs only the class" do
    stub_identity
    allow(RailsMcp::LoginActivity).to receive(:record!).and_raise(ActiveRecord::StatementInvalid, "db down: secret detail")
    expect(Rails.error).to receive(:report).with(an_instance_of(ActiveRecord::StatementInvalid),
                                                 hash_including(handled: true))
    logged = []
    allow(Rails.logger).to receive(:warn) { |msg = nil, &block| logged << (msg || block&.call).to_s }

    callback(code: "c", state: primed_state)

    expect(session[:user_id]).to eq(RailsMcp::User.find_by!(identity_id: "s-1").id)
    expect(response).to redirect_to("/connections")
    expect(logged.join).to include("ActiveRecord::StatementInvalid")
    expect(logged.join).not_to include("secret detail")
  end

  it "never changes a failed sign-in's response when recording fails" do
    allow(RailsMcp::LoginActivity).to receive(:record!).and_raise(ActiveRecord::StatementInvalid, "db down")
    allow(Rails.error).to receive(:report)

    callback(state: primed_state, error: "access_denied")

    expect(response).to redirect_to("/")
    expect(flash[:alert]).to eq("Sign-in failed. Please try again.")
  end
end
