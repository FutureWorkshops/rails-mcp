require "rails_helper"

class GreetTool < RailsMcp::BaseTool
  def self.tool_name = "list-greetings"
  def self.description = "Returns a greeting"
  def self.input_schema = { type: "object", properties: { name: { type: "string" } } }

  def call(name: "world")
    "Hello, #{name}!"
  end
end

class ExplodingTool < RailsMcp::BaseTool
  class CustomError < StandardError; end
  def self.tool_name = "explode"
  def self.description = ""
  def self.input_schema = { type: "object", properties: {} }
  def call(**)
    raise CustomError, "kaboom"
  end
end

RSpec.describe "MCP JSON-RPC dispatcher", type: :request do
  before do
    RailsMcp.configure do |c|
      c.server_name = "test-mcp"
      c.server_version = "9.9.9"
    end
    RailsMcp::Registry.register(GreetTool)
    RailsMcp::Registry.register(ExplodingTool)
  end

  describe "without an access token" do
    it "responds with -32001 and RFC 9728 WWW-Authenticate" do
      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json,
                   headers: { "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body["error"]["code"]).to eq(-32001)
      expect(response.headers["WWW-Authenticate"]).to include("resource_metadata=")
      expect(response.headers["WWW-Authenticate"]).to include("/.well-known/oauth-protected-resource")
    end
  end

  context "with a valid access token" do
    let(:user)  { make_user }
    let(:token) { issue_access_token_for(user) }

    it "initialize returns configured serverInfo" do
      mcp_call({ jsonrpc: "2.0", id: 1, method: "initialize" }, token: token)
      result = response.parsed_body["result"]
      expect(result["protocolVersion"]).to eq("2024-11-05")
      expect(result["serverInfo"]).to eq("name" => "test-mcp", "version" => "9.9.9")
    end

    it "tools/list returns registered tools with annotations" do
      mcp_call({ jsonrpc: "2.0", id: 2, method: "tools/list" }, token: token)
      tools = response.parsed_body["result"]["tools"]
      expect(tools.map { |t| t["name"] }).to contain_exactly("list-greetings", "explode")
      greet = tools.find { |t| t["name"] == "list-greetings" }
      expect(greet["annotations"]["readOnlyHint"]).to be true
    end

    it "tools/call invokes the tool and returns its text result" do
      mcp_call({ jsonrpc: "2.0", id: 3, method: "tools/call",
                 params: { name: "list-greetings", arguments: { name: "Matt" } } }, token: token)
      content = response.parsed_body["result"]["content"].first
      expect(content["text"]).to eq("Hello, Matt!")
      expect(response.parsed_body["result"]["isError"]).to be false
    end

    it "tools/call with an unknown argument returns isError + hint" do
      mcp_call({ jsonrpc: "2.0", id: 4, method: "tools/call",
                 params: { name: "list-greetings", arguments: { bogus: 1 } } }, token: token)
      result = response.parsed_body["result"]
      expect(result["isError"]).to be true
      expect(result["content"].first["text"]).to include("Unknown argument")
    end

    it "tools/call for an unknown tool returns -32601" do
      mcp_call({ jsonrpc: "2.0", id: 5, method: "tools/call",
                 params: { name: "nope" } }, token: token)
      expect(response.parsed_body["error"]["code"]).to eq(-32601)
    end

    it "calls tool_error_handler when set" do
      RailsMcp.config.tool_error_handler = ->(error, **) {
        "Handled: #{error.class.name}: #{error.message}" if error.is_a?(ExplodingTool::CustomError)
      }
      mcp_call({ jsonrpc: "2.0", id: 6, method: "tools/call",
                 params: { name: "explode" } }, token: token)
      content = response.parsed_body["result"]["content"].first
      expect(content["text"]).to start_with("Handled: ExplodingTool::CustomError: kaboom")
      expect(response.parsed_body["result"]["isError"]).to be true
    end

    it "falls through to default error text when no handler matches" do
      mcp_call({ jsonrpc: "2.0", id: 7, method: "tools/call",
                 params: { name: "explode" } }, token: token)
      content = response.parsed_body["result"]["content"].first
      expect(content["text"]).to eq("Error: the tool failed unexpectedly.")
    end

    describe "error reporting" do
      def explode
        mcp_call({ jsonrpc: "2.0", id: 8, method: "tools/call", params: { name: "explode" } }, token: token)
      end

      before { allow(Rails.error).to receive(:report) }

      it "reports an unhandled tool failure through Rails.error with the tool name" do
        explode

        expect(Rails.error).to have_received(:report).once.with(
          an_instance_of(ExplodingTool::CustomError),
          handled: false, context: { rails_mcp: "tool call failed", tool: "explode" }
        )
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]["isError"]).to be true
      end

      it "doesn't report an error the host handler mapped, and calls the handler once" do
        calls = 0
        RailsMcp.config.tool_error_handler = ->(_error, **) { calls += 1; "handled" }

        explode

        expect(calls).to eq(1)
        expect(Rails.error).not_to have_received(:report)
      end

      it "doesn't report ArgumentError, which is the caller's bad input" do
        allow_any_instance_of(ExplodingTool).to receive(:call).and_raise(ArgumentError, "bad date")

        explode

        expect(Rails.error).not_to have_received(:report)
        expect(response.parsed_body["result"]["content"].first["text"]).to eq("Error: bad date")
      end

      it "doesn't report when report_tool_errors is off" do
        RailsMcp.config.report_tool_errors = false

        explode

        expect(Rails.error).not_to have_received(:report)
      end
    end

    it "dispatches a batched JSON-RPC array" do
      mcp_call([
        { jsonrpc: "2.0", id: 10, method: "initialize" },
        { jsonrpc: "2.0", id: 11, method: "tools/list" }
      ], token: token)
      results = response.parsed_body
      expect(results.size).to eq(2)
      expect(results.map { |r| r["id"] }).to eq([ 10, 11 ])
    end

    it "rejects batches larger than MAX_BATCH_SIZE" do
      batch = Array.new(RailsMcp::McpController::MAX_BATCH_SIZE + 1) { |i| { jsonrpc: "2.0", id: i, method: "tools/list" } }
      mcp_call(batch, token: token)
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body.dig("error", "message")).to match(/Batch too large/)
    end

    it "swallows notifications (no id, notifications/* method) with 204" do
      mcp_call({ jsonrpc: "2.0", method: "notifications/initialized" }, token: token)
      expect(response).to have_http_status(:no_content)
    end
  end

  describe "accounts" do
    let(:user) { make_user }
    let(:token) { issue_access_token_for(user) }

    it "doesn't require any workspace setup before tool calls" do
      mcp_call({ jsonrpc: "2.0", id: 1, method: "initialize" }, token: token)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["result"]).to include("protocolVersion")
    end
  end

  describe "scope enforcement" do
    before do
      RailsMcp::Registry.register(GreetTool)
      RailsMcp::Registry.register(ExplodingTool)
    end

    let(:user) { make_user }

    # GreetTool's name starts with `list-` so its readOnlyHint is true; ExplodingTool
    # has no read-only prefix so it requires the `write` scope.
    let(:read_only_token)  { issue_access_token_for(user, scopes: "read") }
    let(:write_only_token) { issue_access_token_for(user, scopes: "write") }

    it "allows a read-only token to call a read-only tool" do
      mcp_call({ jsonrpc: "2.0", id: 100, method: "tools/call",
                 params: { name: "list-greetings", arguments: {} } }, token: read_only_token)
      expect(response.parsed_body["result"]["isError"]).to be false
    end

    it "denies a read-only token from calling a write tool" do
      mcp_call({ jsonrpc: "2.0", id: 101, method: "tools/call",
                 params: { name: "explode" } }, token: read_only_token)
      result = response.parsed_body["result"]
      expect(result["isError"]).to be true
      expect(result["content"].first["text"]).to include("Insufficient OAuth scope")
      expect(result["content"].first["text"]).to include("requires 'write'")
    end

    it "allows a write-only token to reach a write tool (scope check passes; tool itself can still fail)" do
      RailsMcp.config.tool_error_handler = ->(error, **) { "handled" }
      mcp_call({ jsonrpc: "2.0", id: 102, method: "tools/call",
                 params: { name: "explode" } }, token: write_only_token)
      expect(response.parsed_body["result"]["content"].first["text"]).to eq("handled")
    end

    it "denies a write-only token from calling a read-only tool" do
      mcp_call({ jsonrpc: "2.0", id: 103, method: "tools/call",
                 params: { name: "list-greetings" } }, token: write_only_token)
      result = response.parsed_body["result"]
      expect(result["isError"]).to be true
      expect(result["content"].first["text"]).to include("requires 'read'")
    end
  end

  describe "token storage" do
    let(:user) { make_user }

    it "stores only a hash of new access tokens and still authenticates them" do
      token = issue_access_token_for(user)
      expect(token.reload.token).not_to eq(token.plaintext_token)

      mcp_call({ jsonrpc: "2.0", id: 1, method: "initialize" }, token: token)
      expect(response).to have_http_status(:ok)
    end

    it "rejects a stored hash presented as the bearer token" do
      token = issue_access_token_for(user)
      stored = token.reload.token

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json,
                   headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{stored}" }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "hardening" do
    let(:user) { make_user }
    let(:token) { issue_access_token_for(user) }

    it "has no /mcp.json route around the /mcp throttle" do
      post "/mcp.json", params: { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json,
                        headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token.plaintext_token}" }
      expect(response).to have_http_status(:not_found)
    end

    it "answers malformed batch entries with Invalid Request instead of a 500" do
      mcp_call([ 5, "x" ], token: token)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |r| r.dig("error", "code") }).to eq([ -32600, -32600 ])
    end

    it "ignores a notification whose method isn't a string, instead of a 500" do
      [ 123, [ "notifications/x" ], { "a" => 1 }, true ].each do |method|
        mcp_call({ jsonrpc: "2.0", method: method }, token: token)
        expect(response).to have_http_status(:no_content), method.inspect
      end
    end

    it "answers a request whose method isn't a string with Invalid Request" do
      [ 123, [ "tools/list" ], { "a" => 1 }, nil ].each do |method|
        mcp_call({ jsonrpc: "2.0", id: 7, method: method }, token: token)
        expect(response).to have_http_status(:ok), method.inspect
        expect(response.parsed_body).to include("id" => 7)
        expect(response.parsed_body.dig("error", "code")).to eq(-32600), method.inspect
      end
    end

    it "keeps the rest of a batch when one entry has a non-string method" do
      mcp_call([ { jsonrpc: "2.0", method: 123 }, { jsonrpc: "2.0", id: 1, method: "tools/list" } ], token: token)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |r| r["id"] }).to eq([ 1 ])
    end

    it "rejects an empty batch" do
      mcp_call([], token: token)
      expect(response).to have_http_status(:bad_request)
    end

    it "resolves a per-user tools proc for both tools/list and tools/call" do
      RailsMcp.configure { |c| c.tools = ->(u) { u.email == "u@example.com" ? [ GreetTool ] : [] } }

      mcp_call({ jsonrpc: "2.0", id: 1, method: "tools/list" }, token: token)
      expect(response.parsed_body["result"]["tools"].map { |t| t["name"] }).to eq([ "list-greetings" ])

      other = issue_access_token_for(make_user(email: "other@example.com", identity_id: "id-2"))
      mcp_call({ jsonrpc: "2.0", id: 2, method: "tools/list" }, token: other)
      expect(response.parsed_body["result"]["tools"]).to eq([])

      mcp_call({ jsonrpc: "2.0", id: 3, method: "tools/call",
                 params: { name: "list-greetings", arguments: {} } }, token: other)
      expect(response.parsed_body.dig("error", "code")).to eq(-32601)
    end

    it "still accepts a zero-arity tools proc" do
      RailsMcp.configure { |c| c.tools = -> { [ GreetTool ] } }

      mcp_call({ jsonrpc: "2.0", id: 1, method: "tools/list" }, token: token)
      expect(response.parsed_body["result"]["tools"].map { |t| t["name"] }).to eq([ "list-greetings" ])
    end

    it "rejects non-object params and arguments without leaking internals" do
      mcp_call({ jsonrpc: "2.0", id: 1, method: "tools/call", params: [ 1 ] }, token: token)
      expect(response.parsed_body.dig("error", "code")).to eq(-32602)

      mcp_call({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "list-greetings", arguments: [ 1 ] } }, token: token)
      expect(response.parsed_body.dig("error", "code")).to eq(-32602)
      expect(response.body).not_to include("symbolize_keys")
    end
  end

  describe "endpoint hardening (ENG-05, ENG-07)" do
    let(:user) { make_user }
    let(:token) { issue_access_token_for(user) }

    it "refuses an access token in the query string, even a valid one" do
      post "/mcp?access_token=#{token.plaintext_token}",
           params: { jsonrpc: "2.0", id: 1, method: "initialize" }.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body.dig("error", "message")).to include("Authorization header")
    end

    it "does not take a token from a form body either" do
      post "/mcp", params: { access_token: token.plaintext_token }
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses a body over the limit with 413 before authenticating" do
      RailsMcp.config.mcp_max_body_bytes = 1_000
      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "initialize", pad: "x" * 2_000 }.to_json,
                   headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:content_too_large)
    end

    it "accepts a body under the limit" do
      RailsMcp.config.mcp_max_body_bytes = 1_000
      mcp_call({ jsonrpc: "2.0", id: 1, method: "initialize" }, token: token)
      expect(response).to have_http_status(:ok)
    end

    it "never parses the JSON body of an unauthenticated request into params" do
      seen = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") do |*, payload|
        seen = payload[:params] if payload[:controller] == "RailsMcp::McpController"
      end

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "initialize", big: Array.new(1_000) { |i| { i => i } } }.to_json,
                   headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:unauthorized)
      expect(seen.keys).not_to include("jsonrpc", "big")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end
  end
end
