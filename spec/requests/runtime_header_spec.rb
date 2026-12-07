require "rails_helper"

RSpec.describe "X-Runtime header", type: :request do
  it "is not in the host's middleware stack" do
    expect(Rails.application.middleware.map(&:klass)).not_to include(Rack::Runtime)
  end

  it "is not sent" do
    get "/.well-known/oauth-authorization-server"

    expect(response).to have_http_status(:ok)
    expect(response.headers).not_to have_key("x-runtime")
  end
end
