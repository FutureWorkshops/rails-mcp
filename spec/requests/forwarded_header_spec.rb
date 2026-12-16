require "rails_helper"

# Rack reads the RFC 7239 Forwarded header before X-Forwarded-For. Heroku's
# router sets X-Forwarded-For and isn't known to strip a client's Forwarded
# header, so a client could pick the IP address every per-IP throttle and
# the sign-in history see. The engine makes Rack read X-Forwarded-For only.
RSpec.describe "Client IP behind a proxy", type: :request do
  # 10.0.0.1 is a private address, which Rack and Rails trust as a proxy.
  let(:spoofed) { { "REMOTE_ADDR" => "10.0.0.1", "HTTP_FORWARDED" => "for=1.2.3.4", "HTTP_X_FORWARDED_FOR" => "198.51.100.9" } }

  it "resolves to the X-Forwarded-For address, not the Forwarded one" do
    expect(Rack::Request.new(spoofed).ip).to eq("198.51.100.9")
    expect(ActionDispatch::Request.new(spoofed.merge("action_dispatch.remote_ip" => nil)).remote_ip).to eq("198.51.100.9")
  end

  it "ignores Forwarded's proto and host as well" do
    env = Rack::MockRequest.env_for("http://app.example/up", "HTTP_FORWARDED" => "proto=https;host=evil.example")

    expect(Rack::Request.new(env)).to have_attributes(scheme: "http", host: "app.example")
  end

  it "records the X-Forwarded-For address in the sign-in history" do
    get "/test_sso/callback", params: { state: "forged" }, headers: spoofed

    expect(RailsMcp::LoginActivity.sole.ip).to eq("198.51.100.9")
  end

  describe "the config switch" do
    around do |example|
      original = Rack::Request.forwarded_priority
      example.run
    ensure
      Rack::Request.forwarded_priority = original
      RailsMcp.config.trust_forwarded_header = false
    end

    it "is off by default" do
      expect(RailsMcp.config.trust_forwarded_header).to be(false)
    end

    it "leaves Rack's order alone when a host trusts the Forwarded header" do
      Rack::Request.forwarded_priority = %i[forwarded x_forwarded]
      RailsMcp.config.trust_forwarded_header = true
      RailsMcp::Engine.restrict_forwarded_headers!

      expect(Rack::Request.forwarded_priority).to eq(%i[forwarded x_forwarded])
    end

    it "reads X-Forwarded-* only when it is off" do
      Rack::Request.forwarded_priority = %i[forwarded x_forwarded]
      RailsMcp::Engine.restrict_forwarded_headers!

      expect(Rack::Request.forwarded_priority).to eq(%i[x_forwarded])
    end
  end
end
