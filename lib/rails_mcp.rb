require "rails_mcp/version"
require "rails_mcp/configuration"
require "rails_mcp/oauth_state"
require "rails_mcp/redirect_uris"
require "rails_mcp/client_trust"
require "rails_mcp/identity_standing"
require "rails_mcp/identity_check"
require "rails_mcp/leaver_check"
require "rails_mcp/usage_report"
require "rails_mcp/engine"
require "rails_mcp/rack_attack_defaults"

module RailsMcp
  class << self
    def configure
      yield config
    end

    def config
      @config ||= Configuration.new
    end

    def reset_config!
      @config = Configuration.new
    end
  end
end
