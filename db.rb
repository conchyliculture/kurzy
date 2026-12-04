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
    end
  end

  class Error < StandardError
  end

  class KURL < Sequel::Model(:kurzy)
  end

  def self.add(url:, short: '')
    return unless url

    s = short || ''

    begin
      KURL.insert(url: url, short: s)
    rescue Sequel::UniqueConstraintViolation
      if s == short
        raise KurzyDB::Error, "The short url #{short} already exists"
      else
        s = KurzyUtils.gen_hash
        KurzyDB.insert(url: url, short: s)
      end
    end
    s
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
    if res
      KURL.where(id: res[:id]).update(counter: res[:counter] + 1)
      return res[:url]
    end
    nil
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
