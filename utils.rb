require 'securerandom'
require 'uri'

class KurzyError < StandardError
end

module KurzyUtils
  SHORT_CHARS = [*'a'..'h', 'j', 'k', *'m'..'z', *'0'..'9', '-', '_'].freeze
  ALLOWED_SCHEMES = %w[http https].freeze

  # Raised for URLs we refuse; its message is safe to show to users.
  class UnsupportedURL < KurzyError
  end

  def self.gen_hash(length = 8)
    Array.new(length) { SHORT_CHARS[SecureRandom.random_number(SHORT_CHARS.size)] }.join
  end

  def self.remove_bad_urlchar(str)
    str ||= ''
    str.gsub(/[^-A-Za-z0-9+&@#\/%?=~_|!:,.;()]/, '')
  end

  def self.r(str)
    KurzyUtils.remove_bad_urlchar(str)
  end

  def self.url_filter(url)
    u = URI.parse(url.to_s)
    scheme = u.scheme.to_s.downcase
    raise UnsupportedURL, 'Only http and https URLs are allowed' unless ALLOWED_SCHEMES.include?(scheme)

    host = r(u.host)
    raise UnsupportedURL, 'The URL needs a host' if host.empty?

    clean_url = "#{scheme}://#{host}"
    clean_url += [80, 443, nil].include?(u.port) ? '' : ":#{u.port}"
    clean_url += r(u.path)
    clean_url += "?#{r(u.query)}" if u.query
    clean_url += "##{r(u.fragment)}" if u.fragment
    clean_url
  end

  def self.remove_bad_shortchar(str)
    str.gsub(/[^-A-Za-z0-9+\/%=~_|!:,.()]/, '')
  end

  def self.short_filter(short)
    return nil unless short
    return nil if short.length > 20

    KurzyUtils.remove_bad_urlchar(short).downcase
  end
end
