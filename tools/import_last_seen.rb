#!/usr/bin/env ruby
# One-shot import of "last seen" times for Kurzy short links from nginx
# access logs (combined format, plain or gzipped).
#
# Every "GET /<short>" answered with a redirect (301 or 302) counts as a visit.
# For each short that exists in the database, last_seen is set to the newest
# visit found, and only ever moved forward: re-running the script, or feeding
# it older logs, never makes a date go back. The click counter is untouched.
#
#   ruby tools/import_last_seen.rb [--db PATH] [--dry-run] LOG [LOG...]
#   ruby tools/import_last_seen.rb /var/log/nginx/access*   (plain and .gz mixed)
#   (use - to read a log from stdin)

require 'optparse'
require 'sqlite3'
require 'stringio'
require 'time'
require 'uri'
require 'zlib'

module ImportLastSeen
  # Up to the status code is all we need; the rest of the line is ignored.
  LINE = %r{\A\S+ \S+ \S+ \[(?<time>[^\]]+)\] "(?<method>[A-Z]+) (?<target>/\S*)(?: [^"]*)?" (?<status>\d{3}) }
  REDIRECT_STATUSES = %w[301 302].freeze
  GZIP_MAGIC = "\x1f\x8b".b.freeze
  URI_PARSER = URI::RFC2396_Parser.new

  Stats = Struct.new(:files, :skipped, :lines, :unparsable, :visits, keyword_init: true)

  module_function

  # Returns [short, "YYYY-MM-DD HH:MM:SS" UTC] for a redirect visit, else nil.
  def parse_line(line, stats)
    match = LINE.match(line)
    unless match
      stats.unparsable += 1 unless line.strip.empty?
      return nil
    end
    return nil unless match[:method] == 'GET' && REDIRECT_STATUSES.include?(match[:status])

    short = URI_PARSER.unescape(match[:target].split('?', 2).first.delete_prefix('/'))
    short = short.dup.force_encoding(Encoding::UTF_8)
    return nil if short.empty? || !short.valid_encoding?

    time = Time.strptime(match[:time], '%d/%b/%Y:%H:%M:%S %z').utc
    [short, time.strftime('%Y-%m-%d %H:%M:%S')]
  rescue ArgumentError
    stats.unparsable += 1
    nil
  end

  # Yields each line of a plain or gzipped (possibly multi-member) stream.
  def each_line(io, &block)
    head = io.read(2) || ''.b
    rest = StringIO.new(head + io.read.to_s)
    return rest.each_line(&block) unless head == GZIP_MAGIC

    until rest.eof?
      gz = Zlib::GzipReader.new(rest)
      gz.each_line(&block)
      unused = gz.unused
      gz.finish
      rest.pos -= unused.bytesize if unused
    end
  end

  # Newest visit per short across all logs: { short => time }.
  def latest_visits(paths, stats)
    latest = {}
    paths.each do |path|
      reader = ->(io) { each_line(io) { |line| record(line, latest, stats) } }
      path == '-' ? reader.call($stdin.binmode) : File.open(path, 'rb', &reader)
      stats.files += 1
    rescue SystemCallError, Zlib::Error => e
      # A glob like access* can match unreadable, directory or truncated files:
      # report and carry on with the others. Visits read before a gzip error
      # in that file are still kept.
      warn "Skipping #{path}: #{e.message}"
      stats.skipped += 1
    end
    latest
  end

  def record(line, latest, stats)
    stats.lines += 1
    short, time = parse_line(line, stats)
    return unless short

    stats.visits += 1
    latest[short] = time if latest[short].nil? || time > latest[short]
  end

  def check_schema!(db)
    columns = db.execute('PRAGMA table_info(kurzy)').map { |row| row[1] }
    abort 'No kurzy table in this database (wrong --db?)' if columns.empty?
    return if columns.include?('last_seen')

    abort "The kurzy table has no last_seen column. Add it first:\n  " \
          'ALTER TABLE kurzy ADD COLUMN last_seen timestamp;'
  end

  # Applies the visits; returns [found_in_db, updated].
  def apply(db, latest, dry_run:)
    found = 0
    updated = 0
    db.transaction do
      latest.each do |short, time|
        row = db.get_first_row('SELECT last_seen FROM kurzy WHERE short = ?', [short])
        next unless row

        found += 1
        next unless row[0].nil? || row[0] < time

        updated += 1
        puts "#{short}: #{row[0] || 'never'} -> #{time}" if dry_run
        next if dry_run

        db.execute('UPDATE kurzy SET last_seen = ? WHERE short = ? AND (last_seen IS NULL OR last_seen < ?)',
                   [time, short, time])
      end
    end
    [found, updated]
  end

  def main(argv)
    options = { db: File.expand_path('../db/kurzy.sqlite', __dir__), dry_run: false }
    parser = OptionParser.new do |opts|
      opts.banner = 'Usage: import_last_seen.rb [--db PATH] [--dry-run] LOG [LOG...]'
      opts.on('--db PATH', "SQLite database (default: #{options[:db]})") { |v| options[:db] = v }
      opts.on('-n', '--dry-run', 'Show what would change, write nothing') { options[:dry_run] = true }
    end
    paths = parser.parse(argv)
    abort parser.banner if paths.empty?
    abort "Database not found: #{options[:db]}" unless File.exist?(options[:db])

    db = SQLite3::Database.new(options[:db])
    check_schema!(db)

    stats = Stats.new(files: 0, skipped: 0, lines: 0, unparsable: 0, visits: 0)
    latest = latest_visits(paths, stats)
    found, updated = apply(db, latest, dry_run: options[:dry_run])

    verb = options[:dry_run] ? 'would update' : 'updated'
    puts "#{stats.files} file(s) read#{", #{stats.skipped} skipped" if stats.skipped.positive?}, #{stats.lines} lines (#{stats.unparsable} unparsable), " \
         "#{stats.visits} redirect visits to #{latest.size} path(s); " \
         "#{found} are short links, #{verb} #{updated}."
  end
end

ImportLastSeen.main(ARGV) if $PROGRAM_NAME == __FILE__
