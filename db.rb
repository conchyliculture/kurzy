module KurzyDB
  require 'sequel'
  require_relative 'utils'

  unless Object.const_defined?(:DB)
    case ENV['RACK_ENV']
    when 'unittest'
      # Make a DB in memory when testing
      DB = Sequel.sqlite
    else
      DB = Sequel.sqlite 'db/kurzy.sqlite'
    end
  end
  unless DB.table_exists?(:kurzy)
    DB.create_table :kurzy do
      primary_key :id
      String  :short, unique: true, empty: false
      String  :url, unique: false, empty: false
      Integer :counter, default: 0
      DateTime	:timestamp, default: Sequel::CURRENT_TIMESTAMP
      # Last redirect through this link (UTC); NULL until first visited.
      # Existing databases need: ALTER TABLE kurzy ADD COLUMN last_seen timestamp;
      DateTime :last_seen
    end
  end

  class Error < StandardError
  end

  class KURL < Sequel::Model(:kurzy)
  end

  # How many random short urls to try before giving up on generating one.
  GENERATE_ATTEMPTS = 5

  # Stores url under short and returns the short url. With no short given,
  # a random one is generated (retrying if it is already taken).
  def self.add(url:, short: nil)
    raise KurzyDB::Error, 'I need an url' if url.to_s.empty?
    return add_generated(url) if short.nil?
    raise KurzyDB::Error, 'The short url cannot be empty' if short.empty?

    begin
      KURL.insert(url: url, short: short)
    rescue Sequel::UniqueConstraintViolation
      raise KurzyDB::Error, "The short url #{short} already exists"
    end
    short
  end

  def self.add_generated(url)
    GENERATE_ATTEMPTS.times do
      short = KurzyUtils.gen_hash
      begin
        KURL.insert(url: url, short: short)
        return short
      rescue Sequel::UniqueConstraintViolation
        next
      end
    end
    raise KurzyDB::Error, 'Could not generate a free short url, please try again'
  end

  def self.delete(short:)
    row = KURL.where(short: short).first
    if row
      row.delete
      row.to_hash
    else
      raise KurzyDB::Error, "The short url #{short} doesn't exist"
    end
  end

  def self.get_url(short:)
    res = KURL.where(short: short).first
    return nil unless res

    # Increment in SQL: writing back a value read earlier would lose counts
    # when two visits happen at the same time.
    KURL.where(id: res[:id]).update(counter: Sequel[:counter] + 1, last_seen: Sequel::CURRENT_TIMESTAMP)
    res[:url]
  end

  def self.list
    # Newest first; id breaks ties between links added in the same second.
    rows = KURL.order(Sequel.desc(:timestamp), Sequel.desc(:id)).all
    rows.map(&:to_hash)
  end

  def self.truncate
    KURL.truncate
  end
end
