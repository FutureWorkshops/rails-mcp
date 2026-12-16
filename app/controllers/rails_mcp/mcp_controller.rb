module RailsMcp
  class McpController < ApplicationController
    skip_before_action :verify_authenticity_token, raise: false
    # Cheap refusals first: an oversized body, or a token in the query string.
    before_action :refuse_oversized_body
    before_action :refuse_token_outside_header
    # Require either read or write at the OAuth provider level; the per-tool
    # check inside handle_tool_call decides which of the two is actually needed.
    before_action -> { doorkeeper_authorize! :read, :write }
    before_action :require_existing_user

    PROTOCOL_VERSION = "2024-11-05"

    # Rack::Attack counts HTTP requests, so an unbounded JSON-RPC batch would
    # turn one throttled request into any number of upstream API calls.
    MAX_BATCH_SIZE = 20

    # Rails never parses the JSON body into params here (ENG-05). Left to
    # itself it did so for the "Parameters:" log line, before the bearer
    # token was checked, so an unauthenticated POST of any size cost memory
    # in proportion. The body is parsed by #handle alone, which only runs
    # once the token and the size limit have passed. Clearing the request
    # parameters also means a token in a form body is never seen.
    def process_action(*)
      request.request_parameters = {}
      super
    end

    def handle
      raw = request.raw_post
      return render_too_large if raw.bytesize > RailsMcp.config.mcp_max_body_bytes

      body = JSON.parse(raw)

      if body.is_a?(Array)
        return render(json: json_error(nil, -32600, "Invalid Request: empty batch"), status: :bad_request) if body.empty?

        if body.size > MAX_BATCH_SIZE
          return render json: json_error(nil, -32600, "Batch too large (max #{MAX_BATCH_SIZE} messages)"),
                        status: :bad_request
        end

        results = body.filter_map { |msg| dispatch_message(msg) }
        render json: results
      else
        result = dispatch_message(body)
        result ? render(json: result) : head(:no_content)
      end
    rescue JSON::ParserError
      render json: json_error(nil, -32700, "Parse error"), status: :bad_request
    end

    # RFC 9728: WWW-Authenticate points to /.well-known/oauth-protected-resource.
    def doorkeeper_unauthorized_render_options(error: nil)
      metadata_url = RailsMcp::Engine.routes.url_helpers
                       .oauth_protected_resource_metadata_url(
                         host: request.host, port: request.port, protocol: request.protocol
                       )
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{metadata_url}")
      { json: json_error(nil, -32001, error&.description || "Unauthorized") }
    end

    private

    def refuse_oversized_body
      render_too_large if request.content_length.to_i > RailsMcp.config.mcp_max_body_bytes
    end

    def render_too_large
      render json: json_error(nil, -32600, "Request too large (max #{RailsMcp.config.mcp_max_body_bytes} bytes)"),
             status: :content_too_large
    end

    # Doorkeeper accepts `?access_token=` and `?bearer_token=` unless the host
    # narrows access_token_methods. A token in a URL ends up in router and
    # proxy logs, so it is refused here whatever the host's config (ENG-07).
    def refuse_token_outside_header
      return unless (request.query_parameters.keys & %w[access_token bearer_token]).any?

      render json: json_error(nil, -32001, "Send the access token in the Authorization header, not the URL"),
             status: :bad_request
    end

    def require_existing_user
      return if mcp_user

      render json: json_error(nil, -32001, "Authorizing user no longer exists"),
             status: :unauthorized
    end


    def mcp_user
      @mcp_user ||= RailsMcp::User.find_by(id: doorkeeper_token.resource_owner_id)
    end

    def dispatch_message(msg)
      return json_error(nil, -32600, "Invalid Request") unless msg.is_a?(Hash)

      id     = msg["id"]
      method = msg["method"]
      params = msg["params"] || {}
      return json_error(id, -32602, "Invalid params: expected an object") unless params.is_a?(Hash)

      # JSON-RPC requires a string method. A notification gets no answer, so
      # one with a non-string method is dropped. A request, or a message
      # with no method at all, gets Invalid Request.
      unless method.is_a?(String)
        return nil if id.nil? && !method.nil?

        return json_error(id, -32600, "Invalid Request: method must be a string")
      end

      return nil if id.nil? && method.start_with?("notifications/")

      case method
      when "initialize"                then handle_initialize(id)
      when "tools/list"                then handle_tools_list(id)
      when "tools/call"                then handle_tool_call(id, params)
      when "notifications/initialized" then nil
      else json_error(id, -32601, "Method not found: #{method}")
      end
    end

    def handle_initialize(id)
      json_success(id, {
        protocolVersion: PROTOCOL_VERSION,
        capabilities: { tools: {} },
        serverInfo: {
          name: RailsMcp.config.server_name,
          version: RailsMcp.config.server_version
        }
      })
    end

    def handle_tools_list(id)
      json_success(id, { tools: RailsMcp.config.tool_classes(mcp_user).map(&:tool_definition) })
    end

    # Every call to a known tool is recorded (RailsMcp::ToolCall) in the
    # `ensure`, whatever happened: ok, error, or denied for want of a scope.
    # An unknown tool name is not, since the name is whatever the client sent.
    def handle_tool_call(id, params)
      tool_class = RailsMcp.config.tool_classes(mcp_user).find { |t| t.tool_name == params["name"] }
      return json_error(id, -32601, "Unknown tool: #{params['name']}") unless tool_class

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      outcome = "error"

      unless authorized_for_tool?(tool_class)
        outcome = "denied"
        return json_success(id, {
          content: [ { type: "text", text: insufficient_scope_message(tool_class) } ],
          isError: true
        })
      end

      raw_arguments = params["arguments"] || {}
      return json_error(id, -32602, "Invalid params: arguments must be an object") unless raw_arguments.is_a?(Hash)

      arguments = raw_arguments.symbolize_keys
      if (unknown = unknown_arguments(tool_class, arguments)).any?
        message = unknown_argument_message(tool_class, unknown)
        return json_success(id, { content: [ { type: "text", text: message } ], isError: true })
      end

      result = tool_class.new(current_user: mcp_user).call(**arguments)
      outcome = "ok"
      json_success(id, { content: [ { type: "text", text: result.to_s } ], isError: false })
    rescue StandardError => e
      failure = e
      # Called once: a handler may report the error itself, and calling it
      # twice reported every handled error twice.
      host_text = host_error_text(e, tool_class)
      report_unexpected_error(e, tool_class) unless host_text
      json_success(id, { content: [ { type: "text", text: host_text || default_error_text(e) } ], isError: true })
    ensure
      record_tool_call(tool_class, outcome, failure, started) if started
    end

    # Usage analytics must never fail the call it describes, so a write that
    # fails is reported and dropped.
    def record_tool_call(tool_class, outcome, failure, started)
      return unless RailsMcp.config.record_tool_calls

      RailsMcp::ToolCall.create!(
        user_id:     mcp_user.id,
        account_id:  mcp_user.account_id,
        tool_name:   tool_class.tool_name,
        read_only:   tool_class.annotations[:readOnlyHint] == true,
        outcome:     outcome,
        error_class: failure&.class&.name,
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round,
        client_name: doorkeeper_token.application&.name.to_s.first(100).presence
      )
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: { rails_mcp: "tool call not recorded" })
    end

    # Read-only tools require the `read` scope; everything else (create/update/
    # delete/post/etc.) requires `write`. We use the tool's annotation rather
    # than asking each tool to declare its scope explicitly, so the contract
    # stays in lockstep with the `readOnlyHint` advertised to the LLM.
    def authorized_for_tool?(tool_class)
      required = required_scope_for(tool_class)
      Array(doorkeeper_token.scopes).map(&:to_s).include?(required.to_s)
    end

    def required_scope_for(tool_class)
      tool_class.annotations[:readOnlyHint] ? :read : :write
    end

    def insufficient_scope_message(tool_class)
      "Insufficient OAuth scope for tool #{tool_class.tool_name}: requires '#{required_scope_for(tool_class)}'."
    end

    # ArgumentError is how tools report bad input ("Invalid id", "confirm:
    # true required"), so its message is meant for the caller. Anything else
    # is an internal failure whose message can expose implementation details.
    def default_error_text(error)
      error.is_a?(ArgumentError) ? "Error: #{error.message}" : "Error: the tool failed unexpectedly."
    end

    # A failure the host's handler didn't recognise. The call still answers
    # with isError and HTTP 200, so no error reporter would otherwise see it
    # and tool bugs only reached the logs. ArgumentError is the caller's bad
    # input, not a bug, so it is logged but not reported. Only the exception
    # and the tool's name are sent, never the arguments or the result.
    def report_unexpected_error(error, tool_class)
      Rails.logger.error("MCP tool call failed: #{error.class}: #{error.message}\n#{error.backtrace&.first(5)&.join("\n")}")
      return if error.is_a?(ArgumentError) || !RailsMcp.config.report_tool_errors

      Rails.error.report(error, handled: false, context: { rails_mcp: "tool call failed", tool: tool_class.tool_name })
    end

    def host_error_text(error, tool_class)
      handler = RailsMcp.config.tool_error_handler
      return nil unless handler

      handler.call(error, tool_class: tool_class, current_user: mcp_user)
    end

    def unknown_arguments(tool_class, arguments)
      allowed = (tool_class.input_schema[:properties] || {}).keys.map(&:to_sym)
      arguments.keys - allowed
    end

    def unknown_argument_message(tool_class, unknown)
      allowed = (tool_class.input_schema[:properties] || {}).keys
      "Unknown argument(s) for #{tool_class.tool_name}: #{unknown.join(', ')}. " \
        "Accepted arguments: #{allowed.join(', ')}."
    end

    def json_success(id, result) = { jsonrpc: "2.0", id: id, result: result }
    def json_error(id, code, message) = { jsonrpc: "2.0", id: id, error: { code: code, message: message } }
  end
end
