require "rails_helper"
require "open3"

# script/security-check probes live hosts, so these specs cover what runs
# without one: usage, target parsing, the exit status, and the checks
# themselves against a fake host (the script's `request` replaced).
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

  it "parses a host's body cap, and refuses one that isn't DOMAIN=MB" do
    out, err, status = python(<<~PY)
      print(s.parse_max_body('Xero-MCP.fws.io=6'), s.parse_max_body('x.test=4.5MB'))
      for bad in ['xero-mcp.fws.io', '=6', 'x.test=0', 'x.test=lots']:
          try:
              s.parse_max_body(bad)
              print('accepted', bad)
          except s.argparse.ArgumentTypeError:
              pass
    PY

    expect(status).to be_success, err
    expect(out.strip).to eq("('xero-mcp.fws.io', 6.0) ('x.test', 4.5)")
  end

  it "spots leaked stack traces" do
    out, err, status = python("print(s.leaks(b'NoMethodError in /app/vendor/bundle'), s.leaks(b'{\"error\":\"invalid_grant\"}'))")

    expect(status).to be_success, err
    expect(out.strip).to eq("['/app/vendor', 'NoMethodError'] []")
  end

  # A fake host: `good` answers as an engine host should; otherwise it has
  # the gaps the checks must catch (401 instead of 400 and 413, HSTS without
  # includeSubDomains and preload, throttles that only match the exact path).
  def fake_host_results(good:, cap_mb: 1, max_body: nil)
    python(<<~PY)
      import argparse, collections, json
      good = #{good ? 'True' : 'False'}
      hits = collections.Counter()

      def fake(host, method, path, body=None, headers=None, scheme="https", timeout=20):
          headers = headers or {}
          bare = path.split("?")[0]
          if bare == "/up":
              hsts = "max-age=63072000; includeSubDomains; preload" if good else "max-age=63072000"
              return 200, {"strict-transport-security": hsts}, [], b""
          if bare.rstrip("/") == "/mcp" and method == "POST":
              if "access_token=" in path:
                  return (400 if good else 401), {}, [], b""
              if isinstance(body, bytes) and len(body) > #{cap_mb} * 1024 * 1024:
                  return (413 if good else 401), {}, [], b""
              return 401, {"www-authenticate": 'Bearer resource_metadata="https://h.test/.well-known/oauth-protected-resource"'}, [], b""
          if bare.rstrip("/") in ("/oauth/register", "/groundwork/callback"):
              counted = bare.rstrip("/") if good else bare
              hits[counted] += 1
              limit = 5 if "register" in bare else 30
              if hits[counted] > limit:
                  return 429, {}, [], b""
              return (400 if "register" in bare else 302), {}, [], b""
          return 404, {}, [], b""

      s.request = fake
      s.shutil.which = lambda name: None
      opts = argparse.Namespace(skip_throttles=False, callback_path="/groundwork/callback"#{", max_body={'h.test': #{max_body}}" if max_body})
      print(json.dumps({r["check"]: r["status"] for r in s.check_host("h.test", None, opts)}))
    PY
  end

  it "fails a host that answers 401 where 400 and 413 are due, has weak HSTS, or throttles one spelling only" do
    out, err, status = fake_host_results(good: false)
    expect(status).to be_success, err
    results = JSON.parse(out)

    expect(results).to include(
      "token in query string refused with 400" => "FAIL",
      "1.1 MB body refused with 413" => "FAIL",
      "HSTS includeSubDomains and preload" => "FAIL",
      "registration throttle (5/15 min, either spelling)" => "FAIL",
      "SSO callback throttle (30/min, either spelling)" => "FAIL"
    )
  end

  it "sends 10% over a raised body cap, so a host with a larger cap can pass" do
    out, err, status = fake_host_results(good: true, cap_mb: 6)
    expect(status).to be_success, err
    expect(JSON.parse(out)).to include("1.1 MB body refused with 413" => "FAIL")

    out, err, status = fake_host_results(good: true, cap_mb: 6, max_body: 6)
    expect(status).to be_success, err
    expect(JSON.parse(out)).to include("6.6 MB body refused with 413" => "ok")
  end

  it "passes those checks, and the trailing-slash and lower-case bearer probes, on a host that gets them right" do
    out, err, status = fake_host_results(good: true)
    expect(status).to be_success, err
    results = JSON.parse(out)

    expect(results).to include(
      "token in query string refused with 400" => "ok",
      "1.1 MB body refused with 413" => "ok",
      "HSTS at least a year" => "ok",
      "HSTS includeSubDomains and preload" => "ok",
      "POST /mcp/ without a token 401" => "ok",
      "lower-case bearer with a fake token 401" => "ok",
      "registration throttle (5/15 min, either spelling)" => "ok",
      "SSO callback throttle (30/min, either spelling)" => "ok"
    )
  end

  it "documents that PKCE is checked from the metadata only, with no client registered" do
    out, _err, _status = python("print(s.__doc__)")
    expect(out).to include("PKCE is checked from the metadata only")
  end

  it "exits 1 when checks fail" do
    out, _err, status = Open3.capture3("python3", script, "--skip-throttles", "127.0.0.1:1")

    expect(status.exitstatus).to eq(1)
    expect(out).to match(/1 host\(s\), \d+ checks, [1-9]\d* failed/)
  end
end
