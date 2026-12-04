require 'securerandom'

# Authentication helpers.
module KurzyAuth
  class MissingPasswordError < StandardError
  end

  def self.check_password_present!(password)
    return if password.is_a?(String) && !password.empty?

    raise MissingPasswordError, 'Please set admin_password in the config file'
  end

  def self.monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # Counts failed logins per client key (IP) inside a sliding window.
  class LoginThrottle
    def initialize(max_attempts: 5, window: 15 * 60)
      @max_attempts = max_attempts
      @window = window
      @failures = {}
      @mutex = Mutex.new
    end

    def blocked?(key)
      @mutex.synchronize do
        prune
        @failures.fetch(key, []).size >= @max_attempts
      end
    end

    def record_failure(key)
      @mutex.synchronize do
        prune
        (@failures[key] ||= []) << KurzyAuth.monotonic_now
      end
    end

    def reset(key = nil)
      @mutex.synchronize { key ? @failures.delete(key) : @failures.clear }
    end

    private

    def prune
      now = KurzyAuth.monotonic_now
      @failures.delete_if do |_, stamps|
        stamps.reject! { |t| now - t > @window }
        stamps.empty?
      end
    end
  end

  # Server-side registry of logged-in admin tokens, so logout really revokes
  # access even if an old session cookie is replayed. Expiry is sliding.
  class AdminSessions
    def initialize(ttl:)
      @ttl = ttl
      @tokens = {}
      @mutex = Mutex.new
    end

    def create
      token = SecureRandom.hex(32)
      @mutex.synchronize do
        prune
        @tokens[token] = KurzyAuth.monotonic_now + @ttl
      end
      token
    end

    def valid?(token)
      return false unless token.is_a?(String)

      @mutex.synchronize do
        prune
        return false unless @tokens.key?(token)

        @tokens[token] = KurzyAuth.monotonic_now + @ttl
        true
      end
    end

    def revoke(token)
      @mutex.synchronize { @tokens.delete(token) }
    end

    private

    def prune
      now = KurzyAuth.monotonic_now
      @tokens.delete_if { |_, expires_at| expires_at <= now }
    end
  end
end
