require "rails_helper"
require "open3"

# script/security-check probes live hosts, so these specs only cover what
# runs without one: usage, target parsing and the exit status.
RSpec.describe "script/security-check" do
  let(:script) { RailsMcp::Engine.root.join("script/security-check").to_s }

  before { skip "python3 not installed" unless system("command -v python3 >/dev/null 2>&1") }

  def python(code)
    loader = <<~PY
      import importlib.machinery, importlib.util
      l = importlib.machinery.SourceFileLoader("security_check", #{script.inspect})
      s = importlib.util.module_from_spec(importlib.util.spec_from_loader("security_check", l))
      l.exec_module(s)
    PY
    Open3.capture3({ "PYTHONDONTWRITEBYTECODE" => "1" }, "python3", "-c", loader + code)
  end

  it "prints usage" do
    out, _err, status = Open3.capture3("python3", script, "--help")

    expect(status).to be_success
    expect(out).to include("DOMAIN[=HEROKU_APP]", "--skip-throttles")
  end

  it "parses a domain with or without a Heroku app" do
    out, err, status = python("print(s.parse_target('Gmail-MCP.fws.io=gmail-mcp-rails'), s.parse_target('xero-mcp.fws.io'))")

    expect(status).to be_success, err
    expect(out.strip).to eq("('gmail-mcp.fws.io', 'gmail-mcp-rails') ('xero-mcp.fws.io', None)")
  end

  it "spots leaked stack traces" do
    out, err, status = python("print(s.leaks(b'NoMethodError in /app/vendor/bundle'), s.leaks(b'{\"error\":\"invalid_grant\"}'))")

    expect(status).to be_success, err
    expect(out.strip).to eq("['/app/vendor', 'NoMethodError'] []")
  end

  it "exits 1 when checks fail" do
    out, _err, status = Open3.capture3("python3", script, "--skip-throttles", "127.0.0.1:1")

    expect(status.exitstatus).to eq(1)
    expect(out).to match(/1 host\(s\), \d+ checks, [1-9]\d* failed/)
  end
end
