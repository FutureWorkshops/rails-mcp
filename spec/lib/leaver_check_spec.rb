require "rails_helper"

RSpec.describe RailsMcp::LeaverCheck do
  let(:account) { RailsMcp::Account.create!(name: "Acme", groundwork_account_id: "100") }
  let(:client_app) { Doorkeeper::Application.create!(name: "Claude", redirect_uri: "https://claude.ai/cb", scopes: "read", confidential: false) }
  let!(:leaver) { account.users.create!(email: "leaver@example.com", name: "Lee Ver", identity_id: "gw-1") }
  let!(:stayer) { account.users.create!(email: "stayer@example.com", name: "Stay Er", identity_id: "gw-2") }
  let!(:unsure) { account.users.create!(email: "unsure@example.com", name: "Un Sure", identity_id: "gw-3") }
  let(:answers) { { "gw-1" => :inactive, "gw-2" => :active, "gw-3" => :unknown } }
  let(:hooked) { [] }

  before do
    RailsMcp.configure do |c|
      c.identity_status = ->(user) { answers.fetch(user.identity_id) }
      c.on_user_deactivated = ->(user) { hooked << user.id }
    end
  end

  def token_for(user)
    Doorkeeper::AccessToken.create!(application: client_app, resource_owner_id: user.id, scopes: "read", expires_in: 3600)
  end

  def connect(user)
    user.connections.create!(type: "RailsMcp::Connection", external_id: "x-#{user.id}", name: "x@example.com",
                             access_token: "a", refresh_token: "r", token_active: true)
  end

  it "removes a leaver: tokens revoked, hook run, connections deleted, email and name replaced" do
    token = token_for(leaver)
    connect(leaver)

    expect(described_class.run).to eq(active: 1, removed: 1, unknown: 1, held: 0)

    expect(token.reload).to be_revoked
    expect(hooked).to eq([ leaver.id ])
    expect(leaver.connections.reload).to be_empty
    leaver.reload
    expect(leaver.email).to eq("user-#{leaver.id}@removed.invalid")
    expect(leaver.name).to be_nil
    expect(leaver.identity_id).to eq("gw-1")
  end

  it "leaves active users and users the identity provider couldn't confirm untouched" do
    tokens = [ token_for(stayer), token_for(unsure) ]
    connect(stayer)
    connect(unsure)

    described_class.run

    expect(tokens.map { |t| t.reload.revoked? }).to eq([ false, false ])
    expect([ stayer, unsure ].map { |u| u.connections.reload.count }).to eq([ 1, 1 ])
    expect([ stayer.reload.email, unsure.reload.email ]).to eq([ "stayer@example.com", "unsure@example.com" ])
  end

  it "reports one warning a run when some users couldn't be confirmed" do
    answers["gw-1"] = :unknown
    expect(Rails.error).to receive(:report)
      .with(an_instance_of(RailsMcp::IdentityUnavailable), hash_including(handled: true, severity: :warning)).once

    expect(described_class.run).to eq(active: 1, removed: 0, unknown: 2, held: 0)
  end

  it "doesn't ask about users already removed" do
    described_class.run
    asked = []
    RailsMcp.configure { |c| c.identity_status = ->(user) { asked << user.identity_id; :active } }

    described_class.run

    expect(asked).to contain_exactly("gw-2", "gw-3")
  end

  it "applies a demotion to an active user, as a refresh would" do
    stayer.update!(role: "admin")
    answers["gw-2"] = RailsMcp::IdentityStanding.new(:active, accounts: [ { "id" => "100", "name" => "Acme", "role" => "member" } ])

    described_class.run

    expect(stayer.reload.role).to eq("member")
  end

  it "asks about at most leaver_check_limit users, oldest first" do
    asked = []
    RailsMcp.configure do |c|
      c.identity_status = ->(user) { asked << user.identity_id; :active }
      c.leaver_check_limit = 2
    end

    described_class.run

    expect(asked).to eq(%w[gw-1 gw-2])
  end

  it "removes nobody and reports when a run finds more leavers than leaver_check_max_removals" do
    answers.transform_values! { :inactive }
    RailsMcp.configure { |c| c.leaver_check_max_removals = 2 }
    token = token_for(stayer)
    expect(Rails.error).to receive(:report).with(an_instance_of(described_class::TooManyLeavers), hash_including(handled: true))

    expect(described_class.run).to eq(active: 0, removed: 0, unknown: 0, held: 3)

    expect(token.reload).not_to be_revoked
    expect(RailsMcp::User.where("email LIKE ?", "%@removed.invalid")).to be_empty
  end

  it "does nothing without an identity_status hook" do
    RailsMcp.configure { |c| c.identity_status = nil }

    expect(described_class.run).to eq(:skipped)
  end

  it "does nothing when switched off" do
    RailsMcp.configure { |c| c.check_leavers_daily = false }
    token = token_for(leaver)

    expect(described_class.run).to eq(:skipped)
    expect(token.reload).not_to be_revoked
  end

  it "keeps the row and identity id, so sign-in (which matches on identity_id) finds the same user again" do
    described_class.run

    expect(RailsMcp::User.find_by(identity_id: "gw-1")).to eq(leaver)
    expect(RailsMcp::User.count).to eq(3)
  end
end
