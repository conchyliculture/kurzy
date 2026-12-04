class KurzyError < StandardError
end

module KurzyUtils
  def self.gen_hash(length = 6)
    [*'a'..'h', 'j', 'k', *'m'..'z', *'0'..'9', '-', '_'].sample(length).join
  end

  def self.remove_bad_urlchar(str)
    str ||= ''
    str.gsub(/[^-A-Za-z0-9+&@#\/%?=~_|!:,.;()]/, '')
  end

  def self.r(str)
    KurzyUtils.remove_bad_urlchar(str)
  end

  def self.url_filter(url)
    r('')
    u = URI.parse(url)
    clean_url = u.scheme + '://' + r(u.host)
    clean_url += [80, 443, nil].include?(u.port) ? '' : ":#{u.port}"
    clean_url += r(u.path)
    clean_url += "?#{r(u.query)}" if u.query
    clean_url += ('#' + r(u.fragment)) if u.fragment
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
