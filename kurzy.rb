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

    enable :sessions
    set :sessions, expire_after: config['cookie_expire_after'] || 2 * 60
    set :sessions, domain: config['domain']
    set :sessions, same_site: :strict
    set :session_secret, SecureRandom.hex(64)
    set :session_store, Rack::Session::Pool

    KurzyAuth.check_password_present!(config['admin_password'])
    set :adminpwd, Digest::SHA512.hexdigest(config['admin_password'])
    set :private_inserts, config['private_inserts'] || false

    set :login_throttle, KurzyAuth::LoginThrottle.new(
      max_attempts: config['login_max_attempts'] || 5,
      window: config['login_window'] || (15 * 60)
    )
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
      short = KurzyUtils.gen_hash
    else
      short = KurzyUtils.short_filter(short)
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
    unless session[:logged]
      return nay('You are not allowed to perform this action (delete)').to_json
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

  def get_list(max: nil)
    unless session[:logged]
      # Just do nothing
      return { success: true, list: [] }
    end

    res = {}
    res[:list] = KurzyDB.list(max: max)
    res[:success] = true
    res
  end

  post '/a/add' do
    if (not session[:logged]) and settings.private_inserts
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
    if not session[:logged] and not settings.private_inserts
      return nay('You are not allowed to perform this action (list)').to_json
    end

    @liste = get_list
    content_type 'application/json'
    return @liste.to_json
  end

  post '/d/*' do |shortened_url|
    unless session[:logged]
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
    client = request.ip
    if settings.login_throttle.blocked?(client)
      return nay('Too many failed login attempts, try again later.', 429).to_json
    end

    pwd = params[:password].to_s
    if !pwd.empty? && Rack::Utils.secure_compare(Digest::SHA512.hexdigest(pwd), settings.adminpwd)
      settings.login_throttle.reset(client)
      session[:logged] = true
      yay('Successfully logged in').to_json
    else
      settings.login_throttle.record_failure(client)
      session[:logged] = false
      nay('Bad password.').to_json
    end
  end

  post '/l/logout' do
    content_type 'application/json'
    if session['logged']
      session['logged'] = false
      return yay('Successfully logged out').to_json
    else
      return nay('Not logged in').to_json
    end
  end

  get '/*' do |shortened_url|
    format = params[:format]
    if shortened_url == ''
      @logged = session[:logged]
      @private_inserts = settings.private_inserts
      return slim :main
    end

    res = get(short: shortened_url)

    if format == 'json'
      content_type 'application/json'
      return res.to_json
    elsif res[:success]
      expires 0, :no_store, :must_revalidate
      redirect to(res[:url]), 301
    else
      status 200
      @short = shortened_url
      slim :main
    end
  end

  if app_file == $0
    run!
  end
end
