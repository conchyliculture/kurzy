require 'digest'
require 'slim'
require 'json'
require 'rack/utils'
require 'securerandom'
require 'sinatra/base'

require_relative 'auth'
require_relative 'db'
require_relative 'utils'

def load_config(config_path)
  unless File.exist?(config_path)
    raise KurzyError, "Please copy config.json.template into #{config_path} and edit it to your needs"
  end

  JSON.parse(File.read(config_path))
end

class Kurzy < Sinatra::Base
  configure do
    local_dir = __dir__
    config = load_config(ENV['CONFIG_FILE'] || File.join(local_dir, 'config.json'))

    set :bind, config['bind'] || '0.0.0.0'
    set :port, config['port'] || 4567
    set :server, config['server'] || :puma

    session_ttl = config['cookie_expire_after'] || (2 * 60)
    enable :sessions
    set :sessions, expire_after: session_ttl,
                   domain: config['domain'],
                   same_site: :strict,
                   httponly: true,
                   secure: config.fetch('secure_cookie', production?)
    set :session_secret, SecureRandom.hex(64)

    KurzyAuth.check_password_present!(config['admin_password'])
    set :adminpwd, Digest::SHA512.hexdigest(config['admin_password'])
    set :private_inserts, config.fetch('private_inserts', true)

    set :admin_sessions, KurzyAuth::AdminSessions.new(ttl: session_ttl)
    set :login_throttle, KurzyAuth::LoginThrottle.new(
      max_attempts: config['login_max_attempts'] || 5,
      window: config['login_window'] || (15 * 60)
    )
  end

  helpers do
    def logged_in?
      settings.admin_sessions.valid?(session[:admin_token])
    end
  end

  # Only our own files may run or load; no inline scripts or styles, no
  # framing. Pico's icons are inline SVG data: URLs, hence img-src data:.
  CONTENT_SECURITY_POLICY = [
    "default-src 'self'",
    "script-src 'self'",
    "style-src 'self'",
    "img-src 'self' data:",
    "connect-src 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
    "base-uri 'none'",
    "object-src 'none'"
  ].join('; ').freeze

  after do
    headers['Content-Security-Policy'] = CONTENT_SECURITY_POLICY
    # Matches frame-ancestors 'none' for browsers that ignore CSP.
    headers['X-Frame-Options'] = 'DENY'
    # The legacy XSS auditor is obsolete and can itself be abused; turn it off.
    headers['X-XSS-Protection'] = '0'
  end

  def truncate
    KurzyDB.truncate
  end

  def nay(msg, code = 400)
    status code
    { msg: msg, success: false }
  end

  def yay(msg)
    status 200
    { msg: msg, success: true }
  end

  def add(url:, short: '')
    unless url
      return nay('I need an url')
    end

    if short.to_s == ''
      short = nil # KurzyDB generates one
    else
      return nay('The short url is too long (20 characters max)') if short.length > 20

      short = KurzyUtils.short_filter(short)
      return nay('The short url contains no allowed characters') if short.empty?
    end

    begin
      url = KurzyUtils.url_filter(url)
    rescue KurzyUtils::UnsupportedURL => e
      return nay(e.message)
    rescue StandardError => e
      logger.info("Rejected URL: #{e.class}: #{e.message}")
      return nay('Bad URI')
    end

    begin
      { success: true, url: url, short: KurzyDB.add(short: short, url: url) }
    rescue KurzyDB::Error => e
      nay(e.message)
    end
  end

  def delete(short:)
    unless logged_in?
      return nay('You are not allowed to perform this action (delete)')
    end

    begin
      res = KurzyDB.delete(short: short)
      res[:success] = true
      res
    rescue KurzyDB::Error => e
      nay(e.message)
    end
  end

  def get(short:)
    res = { success: false }
    url = KurzyDB.get_url(short: short)
    if url
      res[:url] = url
      res[:success] = true
    else
      res = nay("No such short url: '#{short}'")
    end
    res
  end

  def get_list
    unless logged_in?
      # Just do nothing
      return { success: true, list: [] }
    end

    res = {}
    res[:list] = KurzyDB.list
    res[:success] = true
    res
  end

  post '/a/add' do
    if !logged_in? && settings.private_inserts
      return nay('You are not allowed to perform this action (add)').to_json
    end

    kurl = params['url']
    kurl_custom = params['shorturl']
    @res = add(url: kurl, short: kurl_custom)

    content_type 'application/json'
    status 400 unless @res[:success]
    return @res.to_json
  end

  get '/l/list' do
    if !logged_in? && !settings.private_inserts
      return nay('You are not allowed to perform this action (list)').to_json
    end

    @liste = get_list
    content_type 'application/json'
    return @liste.to_json
  end

  post '/d/*' do |shortened_url|
    unless logged_in?
      return nay('You are not allowed to perform this action').to_json
    end

    @deleted = delete(short: shortened_url)
    content_type 'application/json'
    unless @deleted[:success]
      status 400
    end
    @deleted.to_json
  end

  post '/l/login' do
    content_type 'application/json'
    # Rack silently drops a secure session cookie on non-HTTPS requests, which
    # would make the login "succeed" without the browser ever being logged in.
    if settings.sessions[:secure] && !request.ssl?
      logger.warn('Login refused: secure_cookie is on but the request is not HTTPS ' \
                  '(serve over HTTPS, have the proxy send X-Forwarded-Proto, or set secure_cookie to false)')
      return nay('Login requires HTTPS on this server (see secure_cookie in the config).').to_json
    end

    client = request.ip
    if settings.login_throttle.blocked?(client)
      return nay('Too many failed login attempts, try again later.', 429).to_json
    end

    pwd = params[:password].to_s
    if !pwd.empty? && Rack::Utils.secure_compare(Digest::SHA512.hexdigest(pwd), settings.adminpwd)
      settings.login_throttle.reset(client)
      settings.admin_sessions.revoke(session[:admin_token])
      # New session id on privilege change, to prevent session fixation.
      request.session_options[:renew] = true
      session.clear
      session[:admin_token] = settings.admin_sessions.create
      yay('Successfully logged in').to_json
    else
      settings.login_throttle.record_failure(client)
      nay('Bad password.').to_json
    end
  end

  post '/l/logout' do
    content_type 'application/json'
    return nay('Not logged in').to_json unless logged_in?

    settings.admin_sessions.revoke(session[:admin_token])
    session.clear
    yay('Successfully logged out').to_json
  end

  def main_page(short: nil)
    @logged = logged_in?
    @private_inserts = settings.private_inserts
    @short = short
    slim :main
  end

  get '/*' do |shortened_url|
    format = params[:format]
    return main_page if shortened_url == ''

    res = get(short: shortened_url)

    if format == 'json'
      content_type 'application/json'
      return res.to_json
    elsif res[:success]
      expires 0, :no_store, :must_revalidate
      # 302, not 301: browsers cache permanent redirects, which would hide
      # later deletions and skip the click counter.
      redirect to(res[:url]), 302
    else
      status 200
      main_page(short: shortened_url)
    end
  end

  if app_file == $0
    run!
  end
end
