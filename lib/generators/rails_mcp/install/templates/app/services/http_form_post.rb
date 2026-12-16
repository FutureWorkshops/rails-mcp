# Form POST with short timeouts, for the OAuth code exchange and token
# refresh. Net::HTTP.post_form uses Ruby's 60s defaults; token refresh runs
# inside a row lock, so a slow token endpoint would hold the lock, the
# transaction and a pool connection for each waiting caller. Other calls to
# the provider (userinfo) use the same timeouts.
module HttpFormPost
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10

  module_function

  def call(uri, params)
    uri = URI(uri)
    request = Net::HTTP::Post.new(uri)
    request.set_form_data(params)
    Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https",
                    open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
      http.request(request)
    end
  end
end
