#!/usr/bin/ruby
require 'json'
require 'logger'
require 'stringio'
require 'tmpdir'
require 'test/unit'
require 'rack/test'

ENV['RACK_ENV'] = 'unittest'
ENV['CONFIG_FILE'] = File.join(__dir__, 'config.test.json')
require_relative '../kurzy'

class KurzyPublicInserts < Kurzy
  # A Kurzy class where new URL additions are open to the public
  set :private_inserts, false
  set :adminpwd, Digest::SHA512.hexdigest('terriblepassword')
end

class KurzyPrivateInserts < Kurzy
  # A Kurzy class where new URL additions are restricted to logged in
  set :adminpwd, Digest::SHA512.hexdigest('terriblepassword')
  set :private_inserts, true
end

class TestKurzy < Test::Unit::TestCase
  def teardown
    Kurzy.settings.login_throttle.reset
  end
end

class TestGeneric < TestKurzy
  # Tests that are the same for whether the insertion is public or not

  def test_index
    browser = Rack::Test::Session.new(Rack::MockSession.new(Kurzy))
    browser.get '/'
    assert browser.last_response.ok?
    assert browser.last_response.body.include?('title>Kurzy')
  end

  def test_get_short_fail
    browser = Rack::Test::Session.new(Rack::MockSession.new(Kurzy))
    browser.get '/fail'
    assert browser.last_response.ok?
    assert browser.last_response.body.include?('title>Kurzy')
    # Private inserts and not logged in: no add form on the "not found" page either
    refute browser.last_response.body.include?('id="addform"')
    assert browser.last_response.body.include?('Please log in')

    public_browser = Rack::Test::Session.new(KurzyPublicInserts)
    public_browser.get '/fail'
    assert public_browser.last_response.ok?
    assert public_browser.last_response.body.include?('value="fail"')

    browser.get '/fail', { 'format' => 'json' }
    assert_equal browser.last_response.status, 400
    assert_equal JSON.parse(browser.last_response.body), { 'msg' => "No such short url: 'fail'", 'success' => false }
  end

  def test_gen_hash
    chars = KurzyUtils::SHORT_CHARS.join
    assert_match(/\A[#{Regexp.escape(chars)}]{10}\z/, KurzyUtils.gen_hash(10))
    assert_equal 8, KurzyUtils.gen_hash.length
    # Characters may repeat now (sampling with replacement)
    assert(100.times.any? { KurzyUtils.gen_hash(30).chars.uniq.size < 30 })
  end

  def test_url_filter
    url = "';!-\"<>=&{()}"
    assert { KurzyUtils.remove_bad_urlchar(url) == ';!-=&()' }

    url = 'https://www.pute.ninja.lol/qloueskgjb_  /amohaazih&mlnk?jzda=z=A&5u#<MBDG~~F<'
    assert_raise URI::InvalidURIError do
      KurzyUtils.url_filter(url)
    end

    url = 'https://www.pute.ninja.lol/qloueskgjb_/amohaazihmlnk?jzda=zA&5=u#MBDGF'
    assert { KurzyUtils.url_filter(url) == url }

    short = "<script>alert('LOL')"
    assert { KurzyUtils.short_filter(short) == 'scriptalert(lol)' }
  end

  def test_url_filter_rejects_non_http_schemes
    ['javascript://example.com/%0aalert(1)', 'JavaScript://x/%0aalert(1)', 'data:text/html,x',
     'ftp://example.com/', 'foo/bar', '', 'http:///nohost'].each do |url|
      assert_raise(KurzyUtils::UnsupportedURL, url) { KurzyUtils.url_filter(url) }
    end
    assert_equal 'http://example.com/', KurzyUtils.url_filter('HTTP://example.com/')
  end

  def test_password_required
    assert_raise(KurzyAuth::MissingPasswordError) { KurzyAuth.check_password_present!(nil) }
    assert_raise(KurzyAuth::MissingPasswordError) { KurzyAuth.check_password_present!('') }
    assert_nothing_raised { KurzyAuth.check_password_present!('toto') }
  end

  def test_security_headers
    browser = Rack::Test::Session.new(KurzyPublicInserts)
    ['/', '/doesnotexist', '/doesnotexist?format=json'].each do |path|
      browser.get path
      csp = browser.last_response['Content-Security-Policy']
      assert_not_nil csp, path
      assert_includes csp, "script-src 'self'"
      assert_includes csp, "frame-ancestors 'none'"
      refute_includes csp, 'unsafe-inline'
      assert_equal 'DENY', browser.last_response['X-Frame-Options']
      assert_equal '0', browser.last_response['X-XSS-Protection']
    end
  end

  def private_inserts_for(config)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'config.json')
      File.write(path, JSON.generate(config))
      env = { 'RACK_ENV' => 'unittest', 'CONFIG_FILE' => path }
      code = "require '#{File.expand_path('../kurzy', __dir__)}'; print Kurzy.settings.private_inserts"
      IO.popen(env, [RbConfig.ruby, '-e', code], err: File::NULL, &:read)
    end
  end

  def test_private_inserts_defaults_to_true
    assert_equal 'true', private_inserts_for('admin_password' => 'x')
    assert_equal 'false', private_inserts_for('admin_password' => 'x', 'private_inserts' => false)
  end

  def test_list_newest_first
    KurzyDB.truncate
    KurzyDB::KURL.insert(short: 'old', url: 'https://example.com/1', timestamp: Sequel.lit("datetime('now', '-1 hour')"))
    KurzyDB::KURL.insert(short: 'new', url: 'https://example.com/2')
    KurzyDB::KURL.insert(short: 'oldest', url: 'https://example.com/3', timestamp: Sequel.lit("datetime('now', '-2 hours')"))
    assert_equal %w[new old oldest], KurzyDB.list.map { |r| r[:short] }
  ensure
    KurzyDB.truncate
  end

  def test_counter_incremented_in_sql
    KurzyDB.add(url: 'https://example.com/c', short: 'count1')
    log = StringIO.new
    logger = Logger.new(log)
    KurzyDB::DB.loggers << logger
    3.times { assert_equal 'https://example.com/c', KurzyDB.get_url(short: 'count1') }
    # The database does the +1, so concurrent visits cannot overwrite each other
    assert_match(/SET [`"]counter[`"] = \([`"]counter[`"] \+ 1\)/, log.string)
    assert_equal 3, KurzyDB::KURL.where(short: 'count1').get(:counter)
  ensure
    KurzyDB::DB.loggers.delete(logger)
    KurzyDB.truncate
  end

  def test_visit_records_last_seen
    KurzyDB.add(url: 'https://example.com/seen', short: 'seen1')
    assert_nil KurzyDB::KURL.where(short: 'seen1').get(:last_seen)
    KurzyDB.get_url(short: 'seen1')
    last_seen = KurzyDB::KURL.where(short: 'seen1').get(:last_seen)
    refute_nil last_seen
    assert_in_delta Time.now.to_f, last_seen.to_time.to_f, 60
    assert(KurzyDB.list.any? { |row| row[:short] == 'seen1' && row.key?(:last_seen) })
  ensure
    KurzyDB.truncate
  end

  def test_config_file_env
    # config.json does not exist in the repo: booting proves CONFIG_FILE is honoured
    assert_equal ENV.fetch('CONFIG_FILE'), File.join(__dir__, 'config.test.json')
    assert_equal 'example.org', Kurzy.settings.sessions[:domain]
  end
end

class TestClassPubAdd < TestKurzy
  def getbrowser
    Rack::Test::Session.new(KurzyPublicInserts)
    #browser = Rack::Test::Session.new(Rack::MockSession.new(KurzyPublicInserts))
  end

  def test_add_no_login
    browser = getbrowser
    url = 'https://twitter.com'
    rand6 = KurzyUtils.gen_hash

    browser.post '/a/add', { 'url' => url, 'shorturl' => rand6 }
    assert browser.last_response.ok?
    response = JSON.parse(browser.last_response.body)
    assert response['success']
    assert_equal response['url'], url
    assert_equal response['short'], rand6

    browser.get "/#{rand6}"
    # Temporary redirect that browsers must not cache
    assert_equal 302, browser.last_response.status
    assert_includes browser.last_response['Cache-Control'], 'no-store'
    assert_equal browser.last_response.body, ''
    assert_equal browser.last_response['Location'], url
  end

  def test_add_twice_json
    browser = getbrowser
    rand6 = KurzyUtils.gen_hash
    browser.post '/a/add', { 'url' => 'https://twitter.com', 'shorturl' => rand6 }
    browser.post '/a/add', { 'url' => 'https://twitter.com', 'shorturl' => rand6 }
    assert browser.last_response.bad_request?
    assert_equal JSON.parse(browser.last_response.body), { 'msg' => "The short url #{rand6} already exists", 'success' => false }
  end

  def test_add_no_short
    browser = getbrowser
    url = 'https://twitter.com'
    browser.post '/a/add', { 'url' => url }
    assert browser.last_response.ok?
    response = JSON.parse(browser.last_response.body)
    assert response['success']
    assert_equal response['url'], url
    assert_match(/\A.{8}\z/, response['short'])
  end

  def test_add_bad_url
    browser = getbrowser
    url = 'https://www.pute.ninja.lol/qloueskgjb_  /amohaazih&mlnk?jzda=z=A&5u#<MBDG~~F<'
    browser.post '/a/add', { 'url' => url }
    assert_equal browser.last_response.status, 400
    assert_equal JSON.parse(browser.last_response.body), { 'msg' => 'Bad URI', 'success' => false }
  end

  def test_add_evil_url
    browser = getbrowser
    url = "https://www.pute.ninja.lol/<script>alert('lol')</script>"
    browser.post '/a/add', { 'url' => url }
    assert_equal browser.last_response.status, 400
    assert_equal JSON.parse(browser.last_response.body), { 'msg' => 'Bad URI', 'success' => false }
  end

  def test_add_javascript_url
    browser = getbrowser
    browser.post '/a/add', { 'url' => 'javascript://example.com/%0aalert(1)' }
    assert_equal 400, browser.last_response.status
    assert_equal({ 'msg' => 'Only http and https URLs are allowed', 'success' => false },
                 JSON.parse(browser.last_response.body))
  end

  def test_add_does_not_leak_internal_errors
    original = KurzyUtils.method(:url_filter)
    KurzyUtils.define_singleton_method(:url_filter) { |_url| raise 'internal detail /srv/secret' }
    browser = getbrowser
    browser.post '/a/add', { 'url' => 'https://example.com' }
    assert_equal 400, browser.last_response.status
    assert_equal({ 'msg' => 'Bad URI', 'success' => false }, JSON.parse(browser.last_response.body))
  ensure
    KurzyUtils.define_singleton_method(:url_filter, original)
  end

  def test_add_too_long_short
    browser = getbrowser
    before = KurzyDB.list.size
    browser.post '/a/add', { 'url' => 'https://example.com', 'shorturl' => 'a' * 21 }
    assert_equal 400, browser.last_response.status
    assert_equal 'The short url is too long (20 characters max)', JSON.parse(browser.last_response.body)['msg']
    assert_equal before, KurzyDB.list.size, 'nothing must be stored'
  end

  def test_add_short_without_allowed_chars
    browser = getbrowser
    before = KurzyDB.list.size
    browser.post '/a/add', { 'url' => 'https://example.com', 'shorturl' => '<>' }
    assert_equal 400, browser.last_response.status
    assert_equal 'The short url contains no allowed characters', JSON.parse(browser.last_response.body)['msg']
    assert_equal before, KurzyDB.list.size, 'nothing must be stored'
  end

  # Makes KurzyUtils.gen_hash return the given values in order (the last one
  # repeats), restoring the real method afterwards.
  def with_generated_shorts(*values)
    original = KurzyUtils.method(:gen_hash)
    queue = values.dup
    KurzyUtils.define_singleton_method(:gen_hash) { |*| queue.size > 1 ? queue.shift : queue.first }
    yield
  ensure
    KurzyUtils.define_singleton_method(:gen_hash, original)
  end

  def test_generated_short_retries_on_collision
    KurzyDB.add(url: 'https://example.com/taken', short: 'taken1')
    browser = getbrowser
    with_generated_shorts('taken1', 'free01') do
      browser.post '/a/add', { 'url' => 'https://example.com/new' }
    end
    assert browser.last_response.ok?
    assert_equal 'free01', JSON.parse(browser.last_response.body)['short']
  ensure
    KurzyDB.truncate
  end

  def test_generated_short_gives_up_cleanly
    KurzyDB.add(url: 'https://example.com/taken', short: 'taken1')
    browser = getbrowser
    with_generated_shorts('taken1') do
      browser.post '/a/add', { 'url' => 'https://example.com/new' }
    end
    assert_equal 400, browser.last_response.status
    assert_equal 'Could not generate a free short url, please try again', JSON.parse(browser.last_response.body)['msg']
  ensure
    KurzyDB.truncate
  end

  def test_delete
    b = getbrowser
    url = 'https://twitter.com'
    rand6 = KurzyUtils.gen_hash(6)

    b.post '/a/add', { 'url' => url, 'shorturl' => rand6 }
    assert b.last_response.ok?
    b.get "/#{rand6}"
    assert b.last_response.redirect?
    assert_equal b.last_response.body, ''
    assert_equal b.last_response['Location'], url

    b.post "/d/#{rand6}"
    assert_equal b.last_response.status, 400
    assert_equal JSON.parse(b.last_response.body), { 'msg' => 'You are not allowed to perform this action', 'success' => false }

    b.post '/l/login', { 'password' => 'terriblepassword' }
    assert b.last_response.ok?

    # GET must not delete anything any more
    b.get "/d/#{rand6}"
    b.get "/#{rand6}"
    assert b.last_response.redirect?

    b.post "/d/#{rand6}"
    assert b.last_response.ok?
    assert JSON.parse(b.last_response.body)['success']
    assert_equal JSON.parse(b.last_response.body)['short'], rand6
    b.get "/#{rand6}"
    assert b.last_response.ok?
    assert b.last_response.body.include?("value=\"#{rand6}\"")
  end

  def test_list_fail
    browser = getbrowser
    rands = 0.upto(2).to_a.map { |_i| KurzyUtils.gen_hash }
    rands.each_with_index do |_r, i|
      url = "https://twitter.com/#{rands[i]}"
      browser.post '/a/add', { 'url' => url, 'shorturl' => rands[i] }
      assert browser.last_response.ok?
      response = JSON.parse(browser.last_response.body)
      assert response['success']
      assert_equal response['url'], url
      assert_equal response['short'], rands[i]
    end
    browser.get '/l/list'
    assert browser.last_response.bad_request?

    KurzyDB.truncate
  end

  def test_login
    browser = getbrowser
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert browser.last_response.ok?
    resp = JSON.parse(browser.last_response.body)
    assert_equal resp['msg'], 'Successfully logged in'
    assert resp['success']
  end

  def test_bad_login
    browser = getbrowser
    browser.post '/l/login', { 'password' => 'anotherterriblepassword' }
    assert browser.last_response.bad_request?
    resp = JSON.parse(browser.last_response.body)
    assert_equal resp['msg'], 'Bad password.'
    assert_false resp['success']
  end

  def test_login_throttle
    browser = getbrowser
    5.times do
      browser.post '/l/login', { 'password' => 'wrong' }
      assert browser.last_response.bad_request?
    end
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert_equal 429, browser.last_response.status
    assert_false JSON.parse(browser.last_response.body)['success']
  end

  def test_logged_in_state_on_not_found_page
    browser = getbrowser
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    browser.get '/doesnotexist'
    assert browser.last_response.body.include?('title>Kurzy - logged')
    assert browser.last_response.body.include?('id="logout"')
  end

  def test_login_without_password
    browser = getbrowser
    browser.post '/l/login'
    assert browser.last_response.bad_request?
    assert_equal 'Bad password.', JSON.parse(browser.last_response.body)['msg']
  end

  def test_logout_requires_post_and_revokes_session
    browser = getbrowser
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert browser.last_response.ok?

    old_cookie = "rack.session=#{Rack::Utils.escape(browser.cookie_jar['rack.session'])}"
    # Sanity check: replaying the cookie works while the session is live
    live = getbrowser
    live.get '/l/list', {}, 'HTTP_COOKIE' => old_cookie
    assert live.last_response.ok?

    browser.get '/l/logout'
    browser.get '/l/list'
    assert browser.last_response.ok?, 'GET logout must not log out'

    browser.post '/l/logout'
    assert browser.last_response.ok?
    browser.get '/l/list'
    assert browser.last_response.bad_request?

    # Replaying the pre-logout cookie must not restore the admin session
    replay = getbrowser
    replay.get '/l/list', {}, 'HTTP_COOKIE' => old_cookie
    assert replay.last_response.bad_request?
  end

  def test_forged_session_is_not_logged_in
    browser = getbrowser
    browser.get '/l/list', {}, 'rack.session' => { 'logged' => true, 'admin_token' => 'forged' }
    assert browser.last_response.bad_request?
  end

  def test_login_renews_session
    browser = getbrowser
    browser.get '/'
    before = browser.cookie_jar['rack.session']
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert browser.last_response.ok?
    after = browser.cookie_jar['rack.session']
    refute_nil after
    refute_equal before, after
  end

  def test_list_logged
    browser = getbrowser
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert browser.last_response.ok?

    rands = 0.upto(2).map { |_i| KurzyUtils.gen_hash }
    rands.each_with_index do |_r, i|
      url = "https://twitter.com/#{rands[i]}"
      browser.post '/a/add', { 'url' => url, 'shorturl' => rands[i] }
      assert browser.last_response.ok?
      response = JSON.parse(browser.last_response.body)
      assert response['success']
      assert_equal response['url'], url
      assert_equal response['short'], rands[i]
    end
    browser.get '/l/list'
    assert browser.last_response.ok?
    response = JSON.parse(browser.last_response.body)['list']
    KurzyDB.truncate
    assert_equal response.size, 3
    assert_equal rands.reverse, response.map { |i| i['short'] }
  end
end

class TestClassePrivAdd < TestKurzy
  def test_add_no_login
    browser = Rack::Test::Session.new(Rack::MockSession.new(KurzyPrivateInserts))
    url = 'https://twitter.com'
    rand6 = KurzyUtils.gen_hash
    browser.post '/a/add', { 'url' => url, 'shorturl' => rand6 }
    assert browser.last_response.bad_request?
    KurzyDB.truncate
  end
end

class KurzySecureCookie < KurzyPublicInserts
  set :sessions, secure: true
end

class TestSecureCookie < TestKurzy
  def test_login_refused_over_plain_http
    browser = Rack::Test::Session.new(KurzySecureCookie)
    browser.post '/l/login', { 'password' => 'terriblepassword' }
    assert browser.last_response.bad_request?
    assert_match(/requires HTTPS/, JSON.parse(browser.last_response.body)['msg'])
    assert_nil browser.last_response['Set-Cookie']
  end

  def test_login_over_proxied_https
    browser = Rack::Test::Session.new(KurzySecureCookie)
    browser.post '/l/login', { 'password' => 'terriblepassword' }, 'HTTP_X_FORWARDED_PROTO' => 'https'
    assert browser.last_response.ok?
    assert_match(/rack\.session=.*secure/i, browser.last_response['Set-Cookie'])
  end
end
