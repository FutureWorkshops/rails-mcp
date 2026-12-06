require "rails_helper"

RSpec.describe RailsMcp::LoginActivity do
  let(:request) do
    ActionDispatch::TestRequest.create(
      "REMOTE_ADDR" => "203.0.113.7",
      "HTTP_USER_AGENT" => "Mozilla/5.0"
    )
  end

  def make_user
    RailsMcp::Account.create!(name: "Acme").users.create!(email: "jo@example.com", identity_id: "42")
  end

  def record(**options)
    described_class.record!(success: true, request: request, context: "test_sso#callback", **options)
  end

  describe ".digest" do
    it "is a keyed HMAC-SHA256 of the lower-cased address" do
      key = Rails.application.key_generator.generate_key("login_activities", 32)
      expect(described_class.digest("Jo@Example.com ")).to eq(OpenSSL::HMAC.hexdigest("SHA256", key, "jo@example.com"))
    end

    it "is not a plain hash of the address" do
      expect(described_class.digest("jo@example.com")).not_to eq(Digest::SHA256.hexdigest("jo@example.com"))
    end

    it "is nil for no address" do
      expect(described_class.digest(nil)).to be_nil
      expect(described_class.digest(" ")).to be_nil
    end
  end

  describe ".record!" do
    it "stores the digest, never the address" do
      row = record(email: "jo@example.com")

      expect(row).to have_attributes(strategy: "sso", success: true, failure_reason: nil, context: "test_sso#callback",
                                     ip: "203.0.113.7", user_agent: "Mozilla/5.0",
                                     identity_digest: described_class.digest("jo@example.com"))
      expect(row.attributes.values.map(&:to_s).join).not_to include("jo@example.com")
    end

    it "keeps the user by id" do
      user = make_user
      expect(record(user: user).user_id).to eq(user.id)
    end

    it "truncates the user agent to 500 characters" do
      request.user_agent = "x" * 2_000
      expect(record.user_agent.length).to eq(500)
    end

    it "stores no user agent when none is sent" do
      request.user_agent = nil
      expect(record.user_agent).to be_nil
    end

    it "accepts only the known failure reasons" do
      expect { record(success: false, failure_reason: "anything") }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe ".for_email" do
    it "finds an address's rows, newest first" do
      older = record(email: "jo@example.com", success: false, failure_reason: "inactive")
      older.update_columns(created_at: 1.day.ago)
      newer = record(email: "JO@example.com")
      record(email: "someone@example.com")

      expect(described_class.for_email("jo@example.com")).to eq([ newer, older ])
    end
  end

  describe ".purge!" do
    it "deletes rows older than 90 days" do
      old = record
      old.update_columns(created_at: 91.days.ago)
      kept = record
      kept.update_columns(created_at: 89.days.ago)

      described_class.purge!

      expect(described_class.pluck(:id)).to eq([ kept.id ])
    end
  end

  it "is deleted with its user" do
    user = make_user
    record(user: user)

    expect { user.destroy! }.to change(described_class, :count).by(-1)
  end
end
