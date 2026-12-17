# frozen_string_literal: true

require 'sqlite3'
require 'tmpdir'
require 'ostruct'
require 'fileutils'
require 'yaml'

# Test suite for status-monitor.lic
#
# Covers MessageStore, MessageFilter, AlertHandler,
# and Monitor orchestration. Aggressively tests edge cases, boundary
# conditions, and error paths.

# echo, fput, checkname and pause all come from the shared harness
# (test/test_harness.rb, mixed in at the top level by spec_helper's
# `include Harness`). Do NOT redefine them here -- a top-level def wins for the
# whole process and clobbers every other spec's harness seams. checkname already
# returns 'Testchar' and pause is already a no-op. echo output is captured in the
# harness's displayed_messages; fput is asserted via per-example spies.

# UserVars (unset keys read back nil; MessageFilter#clean nil-guards npcs) and
# the fake Lich::DragonRealms::SlackBot both come from the shared harness. Do
# NOT reopen harness modules here: a reopened module changes every spec that
# loads after this file.

# Extract the StatusMonitor module from the .lic file (lines 22-561).
# Skip the top-level Lich runtime code (status_tags, parse_args, etc).
monitor_path = File.join(File.dirname(__FILE__), '..', 'status-monitor.lic')
monitor_lines = File.readlines(monitor_path)

module_start = monitor_lines.index { |l| l =~ /^module StatusMonitor$/ }
raise "Could not find 'module StatusMonitor' in status-monitor.lic" unless module_start

module_end = nil
(module_start + 1...monitor_lines.size).each do |i|
  if monitor_lines[i] =~ /^end\s*$/
    module_end = i
    break
  end
end
raise 'Could not find matching end for module StatusMonitor' unless module_end

module_source = monitor_lines[module_start..module_end].join
eval(module_source, TOPLEVEL_BINDING, monitor_path, module_start + 1)

# ---------------------------------------------------------------------------
# MessageStore -- SQLite persistence, migration, lifecycle
# ---------------------------------------------------------------------------
RSpec.describe StatusMonitor::MessageStore do
  let(:tmpdir) { Dir.mktmpdir('status-monitor-test') }
  let(:db_path) { File.join(tmpdir, 'seen_messages.db') }
  let(:store) { described_class.new(db_path) }

  before do
    @original_dir = Dir.pwd
    Dir.chdir(tmpdir)
  end

  after do
    Dir.chdir(@original_dir)
    FileUtils.rm_rf(tmpdir)
  end

  describe '#in_corpus? and #record' do
    it 'is false for a never-seen line' do
      expect(store.in_corpus?('hello world')).to be false
    end

    it 'becomes true after record, written through immediately (visible to a fresh handle)' do
      store.record('shared line')
      expect(store.in_corpus?('shared line')).to be true
      # A separate connection (another character's process) sees it at once.
      other = described_class.new(db_path)
      expect(other.in_corpus?('shared line')).to be true
    end

    it 'treats nil/empty/whitespace as known (never novel) and never records them' do
      expect(store.in_corpus?(nil)).to be true
      expect(store.in_corpus?('')).to be true
      expect(store.in_corpus?('   ')).to be true
      store.record('')
      store.record('   ')
      expect(store.count).to eq(0)
    end

    it 'is case-sensitive' do
      store.record('Hello')
      expect(store.in_corpus?('Hello')).to be true
      expect(store.in_corpus?('hello')).to be false
    end
  end

  # Lich hands scripts binary (ASCII-8BIT) game lines; logs are imported as
  # UTF-8 TEXT. The sqlite3 gem binds binary strings as BLOBs, and a BLOB never
  # equals TEXT, so without normalization the two corpora never matched.
  describe 'encoding (binary live lines vs imported UTF-8 TEXT)' do
    snowflakes = 'You feel your coralite yiamura cool and sense that a frosty observer manifested as a series of swirling snowflakes has imparted some new knowledge it observed to the device.'

    def import_text_row(path, line)
      db = SQLite3::Database.new(path)
      db.execute("INSERT INTO seen_messages (line_text, source) VALUES (?, 'import')", [line.encode('UTF-8')])
      db.close
    end

    def row_types(path)
      db = SQLite3::Database.new(path)
      db.execute('SELECT typeof(line_text), typeof(source) FROM seen_messages').tap { db.close }
    end

    it 'finds an imported TEXT line when the live line arrives binary-encoded' do
      store # create the schema
      import_text_row(db_path, snowflakes)
      fresh = described_class.new(db_path) # no in-process cache
      expect(fresh.in_corpus?(snowflakes.b)).to be true
    end

    it 'stores a binary-encoded live line as TEXT (and its source tag as TEXT)' do
      store.record(snowflakes.b, 'learn:Testchar:2026-10-22T04:00:00Z'.b)
      expect(row_types(db_path)).to eq([%w[text text]])
    end

    it 'does not store a second row for a line already imported as TEXT' do
      store
      import_text_row(db_path, snowflakes)
      described_class.new(db_path).record(snowflakes.b)
      expect(store.count).to eq(1)
    end

    it 'matches non-ASCII text across encodings' do
      line = "The bard sings of Tr#{0xE9.chr(Encoding::UTF_8)}maine and the #{0xE6.chr(Encoding::UTF_8)}ther."
      store
      import_text_row(db_path, line)
      expect(described_class.new(db_path).in_corpus?(line.b)).to be true
    end

    it 'matches a line with invalid UTF-8 bytes the same way the importer stores it (scrubbed)' do
      raw = "a broken #{0xFF.chr} byte line".b
      store
      import_text_row(db_path, raw.dup.force_encoding('UTF-8').scrub)
      expect(described_class.new(db_path).in_corpus?(raw)).to be true
    end
  end

  describe '#shutdown' do
    it 'persists records and closes the database' do
      store.record('persist me')
      store.shutdown
      db = SQLite3::Database.new(db_path)
      expect(db.get_first_value('SELECT COUNT(*) FROM seen_messages').to_i).to eq(1)
      db.close
    end

    it 'raises on subsequent operations after close' do
      store.shutdown
      expect { store.count }.to raise_error(StandardError)
    end

    it 'survives double shutdown (before_dying can fire twice)' do
      store.shutdown
      expect { store.shutdown }.not_to raise_error
    end
  end

  describe '#count' do
    it 'returns 0 for a fresh database' do
      expect(store.count).to eq(0)
    end

    it 'reflects recorded entries immediately (no flush step)' do
      5.times { |i| store.record("line_#{i}") }
      expect(store.count).to eq(5)
    end
  end

  describe 'legacy migration (installation-wide merge)' do
    it 'merges legacy per-character .dat entries into the shared corpus' do
      File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({ 'alice line' => true }, f) }
      File.open('seen_messages_Bob.dat', 'wb') { |f| Marshal.dump({ 'bob line' => true }, f) }
      expect(store.count).to eq(2)
      expect(store.in_corpus?('alice line')).to be true
      expect(store.in_corpus?('bob line')).to be true
    end

    it 'merges legacy per-character .db entries into the shared corpus' do
      legacy = SQLite3::Database.new('seen_messages_Alice.db')
      legacy.execute('CREATE TABLE seen_messages (line_text TEXT PRIMARY KEY, first_seen_at DATETIME, source TEXT)')
      legacy.execute("INSERT INTO seen_messages (line_text, source) VALUES ('legacy db line', 'live')")
      legacy.close
      expect(store.count).to eq(1)
      expect(store.in_corpus?('legacy db line')).to be true
    end

    it 'renames migrated legacy files to .migrated and does not re-migrate' do
      File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({ 'x' => true }, f) }
      described_class.new(db_path)
      expect(File.exist?('seen_messages_Alice.dat.migrated')).to be true
      expect(File.exist?('seen_messages_Alice.dat')).to be false
    end

    it 'renames a legacy .dat backup if present' do
      File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({}, f) }
      FileUtils.mkdir_p('backup')
      File.open('backup/seen_messages_Alice.bak', 'wb') { |f| Marshal.dump({}, f) }
      described_class.new(db_path)
      expect(File.exist?('backup/seen_messages_Alice.bak.migrated')).to be true
    end

    it 'does not treat the shared db itself as a legacy per-character db' do
      # db_path basename is seen_messages.db; the *_ glob must not match it.
      store.record('keep me')
      expect { described_class.new(db_path) }.not_to raise_error
      expect(File.exist?("#{db_path}.migrated")).to be false
    end

    it 'survives a corrupt legacy .dat without crashing, and still migrates the rest' do
      File.write('seen_messages_Bad.dat', 'corrupted garbage')
      File.open('seen_messages_Good.dat', 'wb') { |f| Marshal.dump({ 'good' => true }, f) }
      s = nil
      expect { s = described_class.new(db_path) }.not_to raise_error
      expect(s.in_corpus?('good')).to be true
    end

    # The old monitor restored an unreadable .dat from its backup copy, so an
    # upgrade must merge that backup instead of skipping the corpus.
    describe 'unreadable legacy .dat with a backup' do
      before { FileUtils.mkdir_p('backup') }

      def write_backup(data)
        File.open('backup/seen_messages_Alice.bak', 'wb') { |f| Marshal.dump(data, f) }
      end

      it 'merges the backup when the primary is corrupt' do
        File.write('seen_messages_Alice.dat', 'corrupted garbage')
        write_backup({ 'backup line' => true, '  indented backup line' => true })
        expect(store.in_corpus?('backup line')).to be true
        expect(store.in_corpus?('indented backup line')).to be true
      end

      it 'keeps the corrupt primary as .corrupt and retires the backup as .migrated' do
        File.write('seen_messages_Alice.dat', 'corrupted garbage')
        write_backup({ 'backup line' => true })
        store
        expect(File.exist?('seen_messages_Alice.dat.corrupt')).to be true
        expect(File.exist?('seen_messages_Alice.dat')).to be false
        expect(File.exist?('backup/seen_messages_Alice.bak.migrated')).to be true
      end

      it 'treats a primary that is not a Hash as unreadable' do
        File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump(%w[not a hash], f) }
        write_backup({ 'backup line' => true })
        expect(store.in_corpus?('backup line')).to be true
      end

      it 'leaves both files in place, merging nothing, when the backup is corrupt too' do
        File.write('seen_messages_Alice.dat', 'corrupted garbage')
        File.write('backup/seen_messages_Alice.bak', 'also garbage')
        expect(store.count).to eq(0)
        expect(File.exist?('seen_messages_Alice.dat')).to be true
        expect(File.exist?('backup/seen_messages_Alice.bak')).to be true
      end

      it 'leaves both files in place when the merge of the backup fails' do
        File.write('seen_messages_Alice.dat', 'corrupted garbage')
        write_backup({ 'backup line' => true })
        allow_any_instance_of(SQLite3::Database).to receive(:transaction).and_raise(SQLite3::IOException, 'disk I/O error')
        expect { store }.not_to raise_error
        expect(File.exist?('seen_messages_Alice.dat')).to be true
        expect(File.exist?('backup/seen_messages_Alice.bak')).to be true
      end

      it 'does not read the backup when the primary is readable' do
        File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({ 'primary line' => true }, f) }
        write_backup({ 'stale backup line' => true })
        expect(store.in_corpus?('primary line')).to be true
        expect(store.in_corpus?('stale backup line')).to be false
      end
    end

    # The old monitor keyed lines unstripped; the live path strips before every
    # lookup, so an unstripped migrated key would never match.
    it 'strips legacy .dat keys so indented lines match the stripped live lookup' do
      keys = { '  Delphine: Healthy.' => true, ' Turtle ( roisaen) ' => true, '   ' => true, 'already clean' => true }
      File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump(keys, f) }
      expect(store.count).to eq(3)
      expect(store.in_corpus?('Delphine: Healthy.')).to be true
      expect(store.in_corpus?('Turtle ( roisaen)')).to be true
      expect(store.in_corpus?('already clean')).to be true
    end

    it 'strips legacy .db rows, keeping their source tag' do
      legacy = SQLite3::Database.new('seen_messages_Alice.db')
      legacy.execute('CREATE TABLE seen_messages (line_text TEXT PRIMARY KEY, first_seen_at DATETIME, source TEXT)')
      legacy.execute("INSERT INTO seen_messages (line_text, source) VALUES ('  indented db line', 'import'), ('  ', 'live')")
      legacy.close
      expect(store.count).to eq(1)
      expect(store.in_corpus?('indented db line')).to be true
      db = SQLite3::Database.new(db_path)
      expect(db.get_first_value('SELECT source FROM seen_messages')).to eq('import')
      db.close
    end

    [SQLite3::FullException, SQLite3::BusyException].each do |error|
      it "leaves a legacy file in place to retry next start when the merge raises #{error}" do
        File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({ 'alice line' => true }, f) }
        allow_any_instance_of(SQLite3::Database).to receive(:transaction).and_raise(error, 'merge failed')
        expect { described_class.new(db_path) }.not_to raise_error
        expect(File.exist?('seen_messages_Alice.dat')).to be true
        expect(File.exist?('seen_messages_Alice.dat.migrated')).to be false
        expect(displayed_messages.any? { |m| m.include?('could not merge seen_messages_Alice.dat') }).to be true
      end
    end

    it 'counts each merged entry once when the merge is retried after contention' do
      File.open('seen_messages_Alice.dat', 'wb') { |f| Marshal.dump({ 'one' => true, 'two' => true }, f) }
      # Contention on the second INSERT rolls the first back, then the merge retries.
      inserts = 0
      allow_any_instance_of(SQLite3::Database).to receive(:execute).and_wrap_original do |original, sql, *args|
        if sql.start_with?('INSERT')
          inserts += 1
          raise SQLite3::BusyException, 'database is locked' if inserts == 2
        end

        original.call(sql, *args)
      end
      expect(store.count).to eq(2)
      expect(displayed_messages.any? { |m| m.include?('merged 2 entries') }).to be true
    end

    it 'does nothing when no legacy files are present' do
      expect(store.count).to eq(0)
      expect(displayed_messages.none? { |m| m.include?('merged') }).to be true
    end
  end

  # Any SQLite error is logged and ridden out, never raised into process.
  describe 'DB errors' do
    let(:db) { store.instance_variable_get(:@db) }

    it 'fails open (novel) when a lookup hits a non-contention error' do
      allow(db).to receive(:get_first_value).and_raise(SQLite3::CorruptException, 'database disk image is malformed')
      result = nil
      expect { result = store.in_corpus?('some line') }.not_to raise_error
      expect(result).to be false
    end

    [SQLite3::FullException, SQLite3::ReadOnlyException, SQLite3::IOException].each do |error|
      it "does not raise from record on #{error}" do
        allow(db).to receive(:execute).and_raise(error, 'write failed')
        expect { store.record('some line') }.not_to raise_error
      end
    end

    it 'rides out transient contention and returns the real answer' do
      store.record('known line')
      fresh = described_class.new(db_path) # no in-process cache
      fresh_db = fresh.instance_variable_get(:@db)
      calls = 0
      allow(fresh_db).to receive(:get_first_value).and_wrap_original do |original, *args|
        calls += 1
        raise SQLite3::BusyException, 'database is locked' if calls <= 2

        original.call(*args)
      end
      expect(fresh.in_corpus?('known line')).to be true
      expect(calls).to eq(3)
    end

    it 'gives up after BUSY_RETRIES and fails open without raising' do
      allow(db).to receive(:get_first_value).and_raise(SQLite3::BusyException, 'database is locked')
      expect(store.in_corpus?('some line')).to be false
      expect(db).to have_received(:get_first_value).exactly(described_class::BUSY_RETRIES + 1).times
    end

    it 'echoes a persistent error at most once per DB_ERROR_ECHO_SECONDS' do
      allow(db).to receive(:get_first_value).and_raise(SQLite3::IOException, 'disk I/O error')
      start = Time.now
      allow(Time).to receive(:now).and_return(start)
      3.times { |i| store.in_corpus?("line #{i}") }
      allow(Time).to receive(:now).and_return(start + described_class::DB_ERROR_ECHO_SECONDS + 1)
      store.in_corpus?('later line')
      expect(displayed_messages.count { |m| m.include?('corpus error (SQLite3::IOException') }).to eq(2)
    end
  end

  describe 'schema creation' do
    it 'creates seen_messages table with correct columns' do
      store
      db = SQLite3::Database.new(db_path)
      columns = db.table_info('seen_messages').map { |c| c['name'] }
      expect(columns).to contain_exactly('line_text', 'first_seen_at', 'source')
      db.close
    end

    it 'uses WAL journal mode' do
      store
      db = SQLite3::Database.new(db_path)
      expect(db.get_first_value('PRAGMA journal_mode')).to eq('wal')
      db.close
    end

    it 'sets a busy_timeout so a concurrent writer waits instead of erroring' do
      expect(store.instance_variable_get(:@db).get_first_value('PRAGMA busy_timeout')).to eq(5000)
    end

    it 'creates the parent directory for the db path if missing' do
      nested = File.join(tmpdir, 'status-monitor', 'seen_messages.db')
      expect { described_class.new(nested) }.not_to raise_error
      expect(File.exist?(nested)).to be true
    end
  end
end

# ---------------------------------------------------------------------------
# AlertHandler -- alert responses
# ---------------------------------------------------------------------------
RSpec.describe StatusMonitor::AlertHandler do
  # handle sends via the harness fput on the handler instance. Capture it
  # per-example rather than redefining the shared fput seam. echo output
  # (beeps, the alert line) lands in the harness displayed_messages.
  let(:fput_commands) { [] }
  before do
    allow_any_instance_of(described_class).to receive(:fput) { |_receiver, cmd| fput_commands << cmd }
  end

  def make_alert_settings(respond: false, quit: false, slack: nil)
    OpenStruct.new(
      status_monitor_respond: respond,
      quit_on_status_warning: quit,
      slack_username: slack
    )
  end

  it 'beeps three times on any handled line (notify)' do
    described_class.new(make_alert_settings).handle('suspicious line', strong: false)
    expect(displayed_messages.count { |m| m == "\a" }).to eq(3)
  end

  context 'notify-only (novel line, not a GM check)' do
    it 'does not type commands, canned responses, or exit' do
      handler = described_class.new(make_alert_settings(respond: true, quit: true))
      handler.handle('you see JUMP here', strong: false)
      expect(fput_commands).to be_empty
    end
  end

  context 'strong signal (GM check)' do
    it 'never types a command found in the line' do
      described_class.new(make_alert_settings).handle('you see JUMP here', strong: true)
      expect(fput_commands).to be_empty
    end

    it 'sends a canned response when status_monitor_respond is true' do
      described_class.new(make_alert_settings(respond: true)).handle('suspicious line', strong: true)
      expect(fput_commands.any? { |cmd| ["'Hmmm?", "'Yes", "'Ok?"].include?(cmd) }).to be true
    end

    it 'does not respond when status_monitor_respond is false' do
      described_class.new(make_alert_settings(respond: false)).handle('a plain line', strong: true)
      expect(fput_commands.none? { |cmd| ["'Hmmm?", "'Yes", "'Ok?"].include?(cmd) }).to be true
    end

    it 'sends exit when quit_on_status_warning is true' do
      described_class.new(make_alert_settings(quit: true)).handle('suspicious line', strong: true)
      expect(fput_commands).to include('exit')
    end

    it 'does not send exit when quit_on_status_warning is false' do
      described_class.new(make_alert_settings(quit: false)).handle('a plain line', strong: true)
      expect(fput_commands).not_to include('exit')
    end
  end

  describe 'Slack delivery' do
    before do
      Lich::DragonRealms::SlackBot.instances.clear
      Lich::DragonRealms::SlackBot.next_initialized = nil
    end

    it 'notifies Slack even on a notify-only (non-strong) line' do
      handler = described_class.new(make_alert_settings(slack: 'someuser'))
      handler.handle('a novel line', strong: false)
      expect(Lich::DragonRealms::SlackBot.instances.last.dm_calls.last).to eq(['someuser', 'a novel line'])
    end

    it 'queues the auto-quit before the (possibly blocking) Slack send' do
      events = []
      allow_any_instance_of(described_class).to receive(:fput) { |_receiver, cmd| events << [:fput, cmd] }
      allow_any_instance_of(Lich::DragonRealms::SlackBot).to receive(:direct_message) do |_receiver, _user, message|
        events << [:slack, message]
        { 'ok' => true }
      end
      handler = described_class.new(make_alert_settings(quit: true, slack: 'someuser'))
      handler.handle('a plain line', strong: true)
      exit_at = events.index([:fput, 'exit'])
      slack_at = events.index { |kind, _| kind == :slack }
      expect(exit_at).not_to be_nil
      expect(slack_at).not_to be_nil
      expect(exit_at).to be < slack_at
    end

    it 'delivers the alert even when the bot reports it is not initialized' do
      # Regression: gating on initialized? here would suppress delivery forever
      # after a failed first connect. direct_message reconnects on its own.
      Lich::DragonRealms::SlackBot.next_initialized = false
      handler = described_class.new(make_alert_settings(slack: 'someuser'))
      handler.handle('a novel line', strong: false)
      bot = Lich::DragonRealms::SlackBot.instances.last
      expect(bot).not_to be_nil
      expect(bot.dm_calls.last).to eq(['someuser', 'a novel line'])
    end

    it 'does not construct a SlackBot when no username is configured' do
      described_class.new(make_alert_settings(slack: nil)).handle('a plain line', strong: false)
      expect(Lich::DragonRealms::SlackBot.instances).to be_empty
    end

    it 'does not construct a SlackBot at initialize time (lazy, avoids blocking startup)' do
      described_class.new(make_alert_settings(slack: 'someuser'))
      expect(Lich::DragonRealms::SlackBot.instances).to be_empty
    end

    it 'constructs the SlackBot only once across multiple alerts' do
      handler = described_class.new(make_alert_settings(slack: 'someuser'))
      handler.handle('first', strong: false)
      handler.handle('second', strong: false)
      expect(Lich::DragonRealms::SlackBot.instances.size).to eq(1)
      expect(Lich::DragonRealms::SlackBot.instances.first.dm_calls.size).to eq(2)
    end
  end
end

# ---------------------------------------------------------------------------
# MessageFilter -- line cleaning and similarity scrub
# ---------------------------------------------------------------------------
RSpec.describe StatusMonitor::MessageFilter do
  let(:filter) { described_class.new([]) }

  describe '#similarity_scrub' do
    it 'removes numbers from the line' do
      expect(filter.similarity_scrub('you have 42 gold')).to eq('you have  gold')
    end

    it 'removes currency words (case-insensitive)' do
      expect(filter.similarity_scrub('you paid 10 Kronars')).to eq('you paid  ')
    end

    it 'removes all three currency types' do
      %w[kronars lirums dokoras].each do |currency|
        result = filter.similarity_scrub("5 #{currency}")
        expect(result.strip).to be_empty
      end
    end

    it 'does not mutate the original string' do
      original = 'you have 42 gold'
      original_copy = original.dup
      filter.similarity_scrub(original)
      expect(original).to eq(original_copy)
    end

    it 'handles string with no scrub targets' do
      expect(filter.similarity_scrub('hello world')).to eq('hello world')
    end

    it 'handles empty string' do
      expect(filter.similarity_scrub('')).to eq('')
    end
  end

  describe '#filtered?' do
    it 'returns true for nil' do
      expect(filter.filtered?(nil)).to be true
    end

    it 'returns true for empty string' do
      expect(filter.filtered?('')).to be true
    end

    it 'returns false when no patterns match' do
      expect(filter.filtered?('hello world')).to be false
    end

    it 'returns true when a pattern matches' do
      f = described_class.new([/secret/])
      expect(f.filtered?('this is secret')).to be true
    end

    it 'handles multiple patterns' do
      f = described_class.new([/alpha/, /beta/])
      expect(f.filtered?('the beta test')).to be true
      expect(f.filtered?('the gamma test')).to be false
    end
  end

  describe '#clean' do
    it 'strips XML tags from lines' do
      result = filter.clean(+"<b>bold text</b> and more")
      expect(result).to eq('bold text and more')
    end

    it 'keeps leading indentation, which whitespace-anchored filters depend on' do
      result = filter.clean(+'<style id=""/>  You also see a <a exist="1" noun="bar">huge bronze bar</a>.')
      expect(result).to eq('  You also see a huge bronze bar.')
    end

    it 'does not mutate its argument' do
      original = +"<b>bold text</b> and more"
      before = original.dup
      filter.clean(original)
      expect(original).to eq(before)
    end

    it 'does not raise on a frozen input line' do
      expect { filter.clean("<b>frozen</b> line".freeze) }.not_to raise_error
    end

    it 'returns nil for empty lines' do
      expect(filter.clean(+'')).to be_nil
    end

    it 'returns nil for nil lines' do
      expect(filter.clean(nil)).to be_nil
    end

    it 'returns nil for lines matching non_useful_tags' do
      expect(filter.clean(+"<preset id='roomDesc'>A room</preset>")).to be_nil
    end

    it 'filters content within a filtered stream (percWindow)' do
      filter.clean(+'<pushStream id="percWindow"/>')
      expect(filter.clean(+'spell data here')).to be_nil
      expect(filter.clean(+'more spell data')).to be_nil
    end

    it 'unblocks after popStream' do
      filter.clean(+'<pushStream id="percWindow"/>')
      filter.clean(+'<popStream/>')
      result = filter.clean(+'normal line after perc')
      expect(result).not_to be_nil
    end

    it 'filters content within all filtered streams' do
      %w[assess ooc atmospherics thoughts talk death group logons shopWindow].each do |stream|
        f = described_class.new([])
        f.clean(+"<pushStream id=\"#{stream}\"/>")
        expect(f.clean(+'content inside stream')).to be_nil, "Expected #{stream} stream content to be filtered"
        f.clean(+'<popStream/>')
        expect(f.clean(+'content after stream')).not_to be_nil, "Expected content after #{stream} popStream to pass"
      end
    end

    it 'passes content within non-filtered streams (e.g., room)' do
      filter.clean(+'<pushStream id="room"/>')
      result = filter.clean(+'room content should pass')
      expect(result).not_to be_nil
      filter.clean(+'<popStream/>')
    end

    it 'filters lines containing room player names' do
      filter.clean(+"'room players'>Also here: Warrior Bob.</component>")
      result = filter.clean(+'Bob waves at you')
      expect(result).to be_nil
    end

    it 'treats a line naming a named NPC from UserVars.npcs as a creature line' do
      UserVars.npcs = ['Grubbnash']
      expect(filter.creature_line?('Grubbnash the orc snarls at you')).to be true
    end

    it 'does not raise when UserVars.npcs is nil' do
      allow(UserVars).to receive(:npcs).and_return(nil)
      expect { filter.clean(+'a plain line') }.not_to raise_error
    end

    it 'resets room players on new room entry' do
      filter.clean(+"'room players'>Also here: Warrior Alice.</component>")
      filter.clean(+"'room players'>Also here: Warrior Charlie.</component>")
      result = filter.clean(+'Alice walks in')
      expect(result).not_to be_nil
    end
  end

  describe 'room players parsing (legacy and Saga-identity streams)' do
    let(:legacy_players_line) do
      "<component id='room players'>Also here: Monster Aldric, Brenna who is sitting, " \
        'Corwin (invisible) and Druid Delphine.</component>'
    end

    let(:saga_players_line) do
      "<component id='room players'>Also here: Monster <a exist=\"-10514490\" noun=\"Aldric\">Aldric</a>, " \
        '<a exist="-10514491" noun="Brenna">Brenna</a> who is sitting, ' \
        '<a exist="-10514492" noun="Corwin">Corwin</a> (invisible) and ' \
        'Druid <a exist="-10614301" noun="Delphine">Delphine</a>.</component>'
    end

    it 'parses names from the legacy players line' do
      filter.clean(legacy_players_line)
      expect(filter.instance_variable_get(:@room_players)).to eq(%w[Aldric Brenna Corwin Delphine])
    end

    it 'parses names from the Saga players line, where each name is a link' do
      filter.clean(saga_players_line)
      expect(filter.instance_variable_get(:@room_players)).to eq(%w[Aldric Brenna Corwin Delphine])
    end

    it 'skips an entry that does not end in a name instead of storing nil' do
      filter.clean(+"<component id='room players'>Also here: Aldric and <b>?</b>.</component>")
      expect(filter.instance_variable_get(:@room_players)).to eq(%w[Aldric])
    end

    it 'drops a line that mentions a player from a Saga players line' do
      filter.clean(saga_players_line)
      expect(filter.clean(+'Delphine waves.')).to be_nil
    end

    it 'keeps processing lines after a players line with an unparseable entry' do
      filter.clean(+"<component id='room players'>Also here: <b>?</b>.</component>")
      expect(filter.clean(+'A cold wind blows.')).to eq('A cold wind blows.')
    end

    # Real component shape (names changed): a description containing " and "
    # used to glue the following players into one entry, so only the last name
    # survived and the others' lines leaked into alerts.
    describe 'descriptions that contain list separators' do
      let(:crowded_line) do
        "<component id='room players'>Also here: Poho Ur'Shorasa <a exist=\"-1\" noun=\"Bovar\">Bovar</a> " \
          'who is trailed by a ghostly flag displaying a dragon skull and crossbones, ' \
          'Sweet Talker <a exist="-2" noun="Allwyn">Allwyn</a> whose steps leave a trail of glitter, ' \
          'Bacon Bandit <a exist="-3" noun="Malva">Malva</a> and Forest Wizard <a exist="-4" noun="Urien">Urien</a>.</component>'
      end

      it 'takes every name from the links' do
        filter.clean(+crowded_line)
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Bovar Allwyn Malva Urien])
      end

      it 'drops lines from each of those players' do
        filter.clean(+crowded_line)
        %w[Bovar Allwyn Malva Urien].each do |name|
          expect(filter.clean(+"#{name} gets some wide rat-pelt leather straps from inside a backpack.")).to be_nil
        end
      end

      it 'keeps every linked name when the last description holds a comma and an " and "' do
        filter.clean(+"<component id='room players'>Also here: <a exist=\"-2\" noun=\"Allwyn\">Allwyn</a> and " \
                     '<a exist="-1" noun="Bovar">Bovar</a> who is carrying a lantern, a rope and a pick.</component>')
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Allwyn Bovar])
      end

      it 'splits an unlinked list on ", " and " and ", keeping a description\'s own " and ", and strips "whose" descriptions' do
        filter.clean(+"<component id='room players'>Also here: Bovar who is trailed by a flag with a skull and crossbones, " \
                     'Allwyn whose steps leave glitter, Malva and Druid Urien.</component>')
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Bovar Allwyn Malva Urien])
      end

      # Unlinked shapes from the real Saga lists with the links removed. The
      # last player's description holds " and ", which used to be taken as the
      # list separator: the player before was lost and a description word
      # became a name.
      it 'keeps every unlinked name when the last description holds " and "' do
        filter.clean(+"<component id='room players'>Also here: Vizier Edric and Monster Aldric who is trailed by a " \
                     'ghostly flag displaying a dragon skull and crossbones.</component>')
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Edric Aldric])
        expect(filter.clean(+'Edric rummages through his pack for something.')).to be_nil
      end

      it 'keeps every unlinked name when the last description lists items with " and "' do
        filter.clean(+"<component id='room players'>Also here: Alice and Bob who is carrying a lantern and a pick.</component>")
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Alice Bob])
      end

      it 'splits an unlinked list before "the body of" and "a stunned"' do
        filter.clean(+"<component id='room players'>Also here: Chronicler Coogs and the body of Ceravanto (prone), " \
                     'Fiery Fury Warfare and a stunned Grand Inquisitor Drathyk.</component>')
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Coogs Ceravanto Warfare Drathyk])
      end

      it 'keeps the last named player of an overflowing unlinked list, and no "people"' do
        filter.clean(+"<component id='room players'>Also here: Monster Gorkus, Dervish Holdigor and some other people.</component>")
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Gorkus Holdigor])
      end

      it 'strips an unlinked description that starts with "is"' do
        filter.clean(+"<component id='room players'>Also here: Stray Stelling is surrounded by swirling flames " \
                     'and Archaic Warrior Brachius.</component>')
        expect(filter.instance_variable_get(:@room_players)).to eq(%w[Stelling Brachius])
      end
    end

    it 'matches player names as whole words' do
      filter.clean(+"<component id='room players'>Also here: Ed.</component>")
      expect(filter.clean(+'Ed waves.')).to be_nil
      expect(filter.clean(+'Edges of frost creep across the window.')).not_to be_nil
    end

    it 'matches online player names as whole words' do
      UserVars.players_online = %w[Testchar Mo]
      expect(filter.clean(+'Mo waves.')).to be_nil
      expect(filter.clean(+'Moonlight spills across the floor.')).not_to be_nil
    end

    it 'treats the Saga room block as non-useful' do
      line = '<resource picture="0"/><room><name>[Bosque Deriel, Burial Ground] (230007)</name>' \
             '<description>A quiet place.</description></room>'
      expect(filter.clean(line)).to be_nil
    end
  end

  # A GameMaster check can quote the nouns around you, including the creature
  # you are fighting ("pouch.  bundle.  moth.  If you are alert to this, please
  # bow twice at once."), so a creature noun only filters a line where it names
  # a creature.
  describe '#creature_line?' do
    before { UserVars.npcs = %w[moth moth] }

    [
      'A void-black umbral moth lunges at you.  You evade, ducking in the nick of time.',
      'The void-black moth closes to pole weapon range on you!',
      "Your shadowed markings lands a good hit to a void-black umbral moth's abdomen!",
      'You lob a steel light spear at a void-black umbral moth.',
      'You carefully fit a void-black moth antenna into your bundle.'
    ].each do |line|
      it "filters the creature line #{line[0, 40].inspect}" do
        expect(filter.creature_line?(line)).to be true
      end
    end

    it 'does not filter a bare mention of the creature noun' do
      expect(filter.creature_line?('pouch.  bundle.  moth.  If you are alert to this, please bow twice at once.  pouch.  bundle.  moth.')).to be false
    end

    it 'does not match the noun inside another word' do
      expect(filter.creature_line?('The mothball smell lingers.')).to be false
    end

    it 'filters nothing when there are no creatures' do
      UserVars.npcs = []
      expect(filter.creature_line?('A void-black umbral moth lunges at you.')).to be false
    end

    it 'follows the creature list as it changes' do
      expect(filter.creature_line?('A goblin snarls.')).to be false
      UserVars.npcs = %w[goblin]
      expect(filter.creature_line?('A goblin snarls.')).to be true
    end
  end

  # The game sends a whole ESP thought as one line, opening and closing the
  # stream on that line (the shape real logs and the safe-room fixtures carry).
  describe 'stream tags on the same line' do
    let(:esp) { '<pushStream id="thoughts"/>[General][Harsh] "Hello there"<popStream/>' }
    let(:check) { 'This is a test of your conscious awareness.' }

    it 'drops a thought that opens and closes its stream on one line' do
      expect(filter.clean(+esp)).to be_nil
    end

    it 'keeps monitoring ordinary and check lines after a same-line thought' do
      filter.clean(+esp)
      expect(filter.clean(+'A cold wind blows.')).to eq('A cold wind blows.')
      expect(filter.clean(+check)).to eq(check)
    end

    it 'never passes check wording quoted inside a thought' do
      expect(filter.clean(+%(<pushStream id="thoughts"/>[General][Mallory] "#{check}"<popStream/>))).to be_nil
    end

    it 'drops the tail of a thought that closes its stream on a later line' do
      filter.clean(+'<pushStream id="thoughts"/>[General][Mallory] "first part')
      expect(filter.clean(+%(and #{check}"<popStream/>))).to be_nil
      expect(filter.clean(+'A cold wind blows.')).to eq('A cold wind blows.')
    end

    it 'keeps game text that follows the closing tag on the same line' do
      filter.clean(+'<pushStream id="percWindow"/>')
      expect(filter.clean(+'<popStream/>A cold wind blows.')).to eq('A cold wind blows.')
    end

    it 'keeps game text that precedes an opening tag on the same line' do
      expect(filter.clean(+'A cold wind blows.<pushStream id="thoughts"/>[General][Mallory] "hi"<popStream/>')).to eq('A cold wind blows.')
    end

    it 'stays in a filtered stream that a line opens and does not close' do
      filter.clean(+'A cold wind blows.<pushStream id="percWindow"/>')
      expect(filter.clean(+'spell data here')).to be_nil
    end

    it 'passes the content of a non-filtered stream opened and closed on one line' do
      expect(filter.clean(+'<pushStream id="inv"/>a leather backpack<popStream/>')).to eq('a leather backpack')
    end

    it 'does not mutate a line that carries stream tags' do
      line = +esp
      filter.clean(line)
      expect(line).to eq(esp)
    end
  end

  describe 'adversarial scenarios' do
    it 'does not trigger stream state from pushStream substring in normal text' do
      filter.clean(+'Someone says, "check pushStream id="percWindow" this out"')
      result = filter.clean(+'This important line should be visible')
      expect(result).not_to be_nil
    end
  end
end

# ---------------------------------------------------------------------------
# Monitor -- orchestration and process ordering
# ---------------------------------------------------------------------------
RSpec.describe StatusMonitor::Monitor do
  let(:tmpdir) { Dir.mktmpdir('status-monitor-test') }
  let(:settings) do
    OpenStruct.new(
      status_monitor_respond: false,
      quit_on_status_warning: false,
      status_monitor_grace_seconds: 0, # disable warm-up grace so alert behavior is testable
      slack_username: nil
    )
  end
  # Injected shared corpus, scoped to the test's tmpdir (never the real DATA_DIR).
  let(:store) { StatusMonitor::MessageStore.new(File.join(tmpdir, 'corpus.db')) }
  # Capture strong-signal auto-actions (canned responses / exit)
  # without redefining the shared fput seam.
  let(:fput_commands) { [] }

  def build_monitor(learn_minutes: nil)
    described_class.new(settings, store, learn_minutes: learn_minutes)
  end

  before do
    @original_dir = Dir.pwd
    Dir.chdir(tmpdir)
    # Monitor#load_filter_strings calls the harness get_data('filters'), which
    # returns $test_data[:filters] (reset before each example by reset_data).
    $test_data.filters = OpenStruct.new('filter_strings' => [])
    allow_any_instance_of(StatusMonitor::AlertHandler).to receive(:fput) { |_r, cmd| fput_commands << cmd }
  end

  after do
    Dir.chdir(@original_dir)
    FileUtils.rm_rf(tmpdir)
  end

  it 'runs with no filters when the filter data never loads (degrades, does not raise)' do
    $test_data.filters = nil
    monitor = nil
    expect { monitor = build_monitor }.not_to raise_error
    expect(monitor.process(+'a wholly ordinary novel line')).to be true
  end

  it 'keeps processing (fails open) when the corpus raises a non-contention error' do
    db = store.instance_variable_get(:@db)
    allow(db).to receive(:get_first_value).and_raise(SQLite3::CorruptException, 'database disk image is malformed')
    allow(db).to receive(:execute).and_raise(SQLite3::CorruptException, 'database disk image is malformed')
    monitor = build_monitor
    expect(monitor.process(+'a novel line on a broken corpus')).to be true
  end

  describe 'novelty gating (novel-alone)' do
    it 'alerts on a novel line' do
      monitor = build_monitor
      expect(monitor.process(+'A mysterious voice whispers to you')).to be true
      expect(monitor.spam_line).not_to be_nil
    end

    it 'stays silent on a line already persisted in the corpus' do
      store.record('previously imported line')
      monitor = build_monitor
      expect(monitor.process(+'previously imported line')).to be false
      expect(monitor.spam_line).to be_nil
    end
  end

  describe 'alert once, then known' do
    it 'alerts on the first sight of a novel line and records it' do
      monitor = build_monitor
      expect(monitor.process(+'a brand new benign remark')).to be true
      expect(store.in_corpus?('a brand new benign remark')).to be true
    end

    it 'alerts with the full line, numbers and currency intact, but records the scrubbed key' do
      line = 'The metal appears to be composed of: 67.00% agonite, and 33.00% oravir.'
      monitor = build_monitor
      expect(monitor.process(+line)).to be true
      expect(monitor.spam_line).to eq(line)
      expect(store.in_corpus?('The metal appears to be composed of: .% agonite, and .% oravir.')).to be true
      expect(store.in_corpus?(line)).to be false
    end

    it 'keeps currency words in the alerted line' do
      line = 'The clerk hands you 42 kronars.'
      monitor = build_monitor
      expect(monitor.process(+line)).to be true
      expect(monitor.spam_line).to eq(line)
    end

    it 'stays silent on a variant that differs only in numbers once one has alerted' do
      monitor = build_monitor
      expect(monitor.process(+'The metal appears to be composed of: 67.00% agonite, and 33.00% oravir.')).to be true
      expect(monitor.process(+'The metal appears to be composed of: 12.50% agonite, and 87.50% oravir.')).to be false
    end

    it 'stays silent on the second sight of a line it alerted on' do
      monitor = build_monitor
      expect(monitor.process(+'a brand new benign remark')).to be true
      expect(monitor.process(+'a brand new benign remark')).to be false
    end

    it 'goes quiet for every character once any character has alerted on it (shared corpus)' do
      build_monitor.process(+'a line first seen on one character')
      other_character = build_monitor
      expect(other_character.process(+'a line first seen on one character')).to be false
    end

    it 'treats an own-name line like any other line (alert once)' do
      # checkname is 'Testchar' in the harness.
      monitor = build_monitor
      expect(monitor.process(+'The clerk says, "Testchar, your balance is low."')).to be true
      expect(monitor.process(+'The clerk says, "Testchar, your balance is low."')).to be false
    end
  end

  describe 'commands in game output are never typed' do
    it 'alerts on "---Active RPA---" once without typing rpa, then goes quiet (no rpag feedback loop)' do
      monitor = build_monitor
      expect(monitor.process(+'   ---Active RPA---')).to be true
      expect(monitor.process(+'   ---Active RPA---')).to be false
      expect(fput_commands).to be_empty
    end

    it 'does not type open for the autoloot "when OPENed" notice' do
      build_monitor.process(+'You will automatically loot treasure chests when OPENed. (requires AutoLoot to be enabled)')
      expect(fput_commands).to be_empty
    end

    it 'does not type an obfuscated command either' do
      build_monitor.process(+'a voice says you should J_U_M_P now')
      expect(fput_commands).to be_empty
    end
  end

  describe 'GM checks (CHECK_PATTERNS)' do
    # Verbatim from a failed check (DR-Gnarta, 2026-10-22).
    squirrel_lines = [
      'A fuzzy brown squirrel scurries into the room and looks at you with curious eyes before it runs off.  You hear a child nearby yelling, "Where is my pet squirrel it, it has run away to bother people.  Say go away to shoo him away!"',
      'A large burly squirrel scurries into the room and runs over your foot before it runs off.  You hear a child nearby yelling, "Crazy squirrel, stop bothering people!  Say go away to shoo him away!"',
      'A giant scruffy squirrel scurries into the room and stomps on your feet before it runs off.  You hear a child nearby yelling, "Stupid squirrel, stop bothering people!  Say go away and shake fist to shoo him away!"',
      'A massive red squirrel scurries into the room and stomps on your feet before it runs off.  You hear a child nearby yelling, "That squirrel is very annoying.  It would be a very good idea to shoo it away.  Say go away to get him to leave, before he gets even more annoying."',
      'The child voice sounds like a very sad GameMaster. "I\'m sorry, but have failed this test of your conscious awareness and must now take a little nap.',
      '[Scripting Violation Limbo]',
      'SEND[Sarhanna] ***THIS IS FOR YOUR SCROLLBACK*** You were moved here because you were unresponsive.',
      '[You can use RESPOND {MESSAGE} to reply!]'
    ]

    squirrel_lines.each do |line|
      it "alerts on every recurrence of: #{line[0, 50]}" do
        monitor = build_monitor
        3.times { expect(monitor.process(+line)).to be true }
        expect(store.in_corpus?(line.strip)).to be false
      end
    end

    it 'alerts even when the line is already in the corpus (e.g. merged from a legacy file)' do
      store.record(squirrel_lines.first)
      expect(build_monitor.process(+squirrel_lines.first)).to be true
    end

    it 'alerts during the start-up grace period, and does not record it' do
      settings.status_monitor_grace_seconds = 300
      expect(build_monitor.process(+squirrel_lines.first)).to be true
      expect(store.in_corpus?(squirrel_lines.first)).to be false
    end

    it 'alerts in learn mode, and does not record it' do
      expect(build_monitor(learn_minutes: 30).process(+squirrel_lines.first)).to be true
      expect(store.in_corpus?(squirrel_lines.first)).to be false
    end

    it 'alerts past the rate cap' do
      monitor = build_monitor
      StatusMonitor::Monitor::ALERT_RATE_MAX.times { |i| monitor.process(+"distinct novel remark item #{('a'..'z').to_a[i]}") }
      expect(monitor.process(+'yet another distinct novel line over the cap')).to be false
      expect(monitor.process(+squirrel_lines.first)).to be true
    end

    it 'alerts even when a configured filter would hide the line' do
      $test_data.filters = OpenStruct.new('filter_strings' => ['squirrel'])
      expect(build_monitor.process(+squirrel_lines.first)).to be true
    end

    it 'matches the check on the tag-stripped line' do
      expect(build_monitor.process(+'<pushBold/>[Scripting Violation Limbo]<popBold/>')).to be true
    end

    it 'is the strong signal: canned response and auto-quit fire when configured' do
      settings.status_monitor_respond = true
      settings.quit_on_status_warning = true
      build_monitor.process(+squirrel_lines.first)
      expect(fput_commands).to include('exit')
      expect(fput_commands.any? { |cmd| ["'Hmmm?", "'Yes", "'Ok?"].include?(cmd) }).to be true
    end

    # The game's echo of this character's own speech. Forms from a Saga capture
    # (the same lines spec/hunting_buddy_spec.rb uses) and the indexed logs.
    describe 'this character\'s own speech' do
      before do
        settings.status_monitor_respond = true
        settings.quit_on_status_warning = true
      end

      [
        'You say, "Is a GameMaster around?"',
        'You politely say, "Hello, GameMaster."',
        'You ask, "Did a GameMaster just move me?"',
        'You exclaim, "A GameMaster!"',
        'You whisper to Bob, "I think that was a GameMaster."',
        '  You say, "Is a GameMaster around?"',
        '>You say, "Is a GameMaster around?"',
        %(<prompt time="1792040467">&gt;</prompt>You say, "Is a GameMaster around?"),
        %(<prompt time="1792040467">&gt;</prompt><preset id='speech'>You politely say</preset>, "Hello, GameMaster."),
        %(<preset id='speech'>You say, "Is a GameMaster around?"</preset>)
      ].each do |echo|
        it "is not a check and sends nothing: #{echo}" do
          expect(build_monitor.process(+echo)).to be false
          expect(fput_commands).to be_empty
        end
      end

      it 'does not hide a check that shares the line after the speech' do
        expect(build_monitor.process(+'You say, "hi."  SEND[Sarhanna] "Please respond."')).to be true
        expect(fput_commands).to include('exit')
      end

      it 'still alerts on the squirrel check, which quotes a child yelling' do
        expect(build_monitor.process(+squirrel_lines.first)).to be true
        expect(fput_commands).to include('exit')
      end
    end

    describe 'the "Gamemasters have been alerted" error notice' do
      notice = 'You sense a ripple in the life energy around you.  Some sort of error has occurred and the Gamemasters have been alerted.'

      before do
        settings.status_monitor_respond = true
        settings.quit_on_status_warning = true
      end

      it 'alerts on every recurrence and is never recorded' do
        monitor = build_monitor
        2.times { expect(monitor.process(+notice)).to be true }
        expect(store.in_corpus?(notice)).to be false
      end

      it 'is a weak alert: no canned response and no auto-quit' do
        build_monitor.process(+notice)
        expect(fput_commands).to be_empty
      end

      it 'is throttled by the rate cap, and counts toward it' do
        monitor = build_monitor
        cap = StatusMonitor::Monitor::ALERT_RATE_MAX
        cap.times { expect(monitor.process(+notice)).to be true }
        expect(monitor.process(+notice)).to be false
        expect(monitor.process(+'a plain novel line after a notice burst')).to be false
        expect(store.in_corpus?(notice)).to be false
      end

      it 'alerts again once the cap window clears' do
        start = Time.now
        allow(Time).to receive(:now).and_return(start)
        monitor = build_monitor
        StatusMonitor::Monitor::ALERT_RATE_MAX.times { monitor.process(+notice) }
        expect(monitor.process(+notice)).to be false
        allow(Time).to receive(:now).and_return(start + StatusMonitor::Monitor::ALERT_RATE_WINDOW + 1)
        expect(monitor.process(+notice)).to be true
      end

      it 'does not hold back a strong check once the cap is reached' do
        monitor = build_monitor
        StatusMonitor::Monitor::ALERT_RATE_MAX.times { monitor.process(+notice) }
        expect(monitor.process(+squirrel_lines.first)).to be true
      end
    end

    it 'keeps detecting checks after a same-line ESP thought' do
      monitor = build_monitor
      expect(monitor.process(+'<pushStream id="thoughts"/>[General][Harsh] "Hello there"<popStream/>')).to be false
      expect(monitor.process(+squirrel_lines.first)).to be true
    end

    it 'does not alert on check wording quoted inside an ESP thought' do
      settings.quit_on_status_warning = true
      thought = %(<pushStream id="thoughts"/>[General][Mallory] "#{squirrel_lines.first}"<popStream/>)
      expect(build_monitor.process(+thought)).to be false
      expect(fput_commands).to be_empty
    end

    it 'still auto-quits on a GameMaster line that is not the error notice' do
      settings.quit_on_status_warning = true
      build_monitor.process(+'Also here: GameMaster Avaari and Trauma Prodigy Yonack.')
      expect(fput_commands).to include('exit')
    end

    # The shared log: a GameMaster quoting the character's nouns, including the
    # creature it was fighting, five times a second.
    describe 'while fighting the creature a check names' do
      let(:check_line) { 'pouch.  bundle.  moth.  If you are alert to this, please bow twice at once.  pouch.  bundle.  moth.' }

      before { UserVars.npcs = %w[moth] }

      it 'alerts on the novel check line instead of filtering it as a creature line' do
        monitor = build_monitor
        expect(monitor.process(+check_line)).to be true
        expect(store.in_corpus?(check_line)).to be true
      end

      it 'still drops the creature lines themselves, unrecorded' do
        line = 'A void-black umbral moth lunges at you.  You evade, ducking in the nick of time.'
        expect(build_monitor.process(+line)).to be false
        expect(store.in_corpus?(line)).to be false
      end

      it 'alerts on a check pattern that names a creature in the room' do
        settings.quit_on_status_warning = true
        UserVars.npcs = %w[squirrel]
        expect(build_monitor.process(+'A squirrel scurries into the room and chitters at you before it runs off.')).to be true
        expect(fput_commands).to eq(['exit'])
      end
    end

    # Live, the room's players arrive in the room players component, which the
    # filter drops as UI markup; the GameMaster has to be detected there.
    describe 'a GameMaster in the room players component' do
      let(:gm_component) { "<component id='room players'>Also here: GameMaster Avaari and Trauma Prodigy Yonack.</component>" }
      let(:saga_gm_component) do
        "<component id='room players'>Also here: GameMaster <a exist=\"-1\" noun=\"Avaari\">Avaari</a>.</component>"
      end
      let(:no_gm_component) { "<component id='room players'>Also here: Trauma Prodigy Yonack.</component>" }

      before { settings.quit_on_status_warning = true }

      it 'alerts as a strong check' do
        expect(build_monitor.process(+gm_component)).to be true
        expect(fput_commands).to eq(['exit'])
      end

      it 'alerts on the Saga form, where the name is a link' do
        expect(build_monitor.process(+saga_gm_component)).to be true
        expect(fput_commands).to eq(['exit'])
      end

      it 'alerts once while the GameMaster stays, not on every room update' do
        monitor = build_monitor
        3.times { monitor.process(+gm_component) }
        expect(fput_commands).to eq(['exit'])
      end

      it 'does not alert again on the bare "Also here:" line that follows the component' do
        monitor = build_monitor
        monitor.process(+gm_component)
        expect(monitor.process(+'Also here: GameMaster Avaari and Trauma Prodigy Yonack.')).to be false
        expect(fput_commands).to eq(['exit'])
      end

      it 'alerts again when the GameMaster leaves and comes back' do
        monitor = build_monitor
        monitor.process(+gm_component)
        monitor.process(+no_gm_component)
        monitor.process(+gm_component)
        expect(fput_commands).to eq(%w[exit exit])
      end

      # An empty room sends the component with no "Also here:" text (the form in
      # samples/customwindows.txt, and Lich's own DRParser RoomPlayersEmpty).
      it 'does not alert again on the bare "Also here:" line when the GameMaster is alone' do
        monitor = build_monitor
        monitor.process(+saga_gm_component)
        expect(monitor.process(+'Also here: GameMaster Avaari.')).to be false
        expect(fput_commands).to eq(['exit'])
      end

      # Room updates often send the bare line behind <crtrStatus/> tags (more
      # than half of the bare "Also here:" lines in the 2026-11-21 logs).
      # Alone with the GameMaster, so no other player's name filters the line.
      it 'does not alert again on the bare "Also here:" line behind leading tags' do
        monitor = build_monitor
        monitor.process(+saga_gm_component)
        expect(monitor.process(+'<crtrStatus exist="76029" disengaged="1"/>Also here: GameMaster Avaari.')).to be false
        expect(monitor.process(+'<crtrStatus exist="76029" disengaged="1"/><crtrStatus exist="76030" disengaged="1" sitting="1"/>' \
                                'Also here: GameMaster Avaari.')).to be false
        expect(fput_commands).to eq(['exit'])
      end

      it 'alerts on an unlinked list whose GameMaster follows a description holding " and "' do
        expect(build_monitor.process(+"<component id='room players'>Also here: Brenna who is coated in grime and " \
                                     'surrounded by a swirling cloud of filth and GameMaster Avaari.</component>')).to be true
        expect(fput_commands).to eq(['exit'])
      end

      it 'does not filter what a GameMaster in the room does' do
        monitor = build_monitor
        monitor.process(+gm_component)
        expect(monitor.process(+'Avaari looks at you expectantly.')).to be true
      end

      it 'alerts again when the GameMaster comes back after the room empties' do
        monitor = build_monitor
        monitor.process(+gm_component)
        monitor.process(+%(<compass><dir value="out"/></compass><component id='room players'></component>))
        monitor.process(+gm_component)
        expect(fput_commands).to eq(%w[exit exit])
      end

      it 'alerts during the start-up grace period' do
        settings.status_monitor_grace_seconds = 300
        expect(build_monitor.process(+gm_component)).to be true
      end

      it 'alerts past the rate cap' do
        monitor = build_monitor
        StatusMonitor::Monitor::ALERT_RATE_MAX.times { |i| monitor.process(+"novel line number #{'x' * (i + 1)}") }
        expect(monitor.process(+gm_component)).to be true
      end

      it 'does not alert on a room with no GameMaster' do
        expect(build_monitor.process(+no_gm_component)).to be false
        expect(fput_commands).to be_empty
      end

      it 'ignores GameMaster wording in a player description or parenthetical' do
        monitor = build_monitor
        expect(monitor.process(+"<component id='room players'>Also here: Brenna who is trailed by a flag " \
                                'reading GameMaster and Corwin (GameMaster).</component>')).to be false
        expect(fput_commands).to be_empty
      end
    end

    it 'does not auto-act on a plain novel line, even with those settings on' do
      settings.status_monitor_respond = true
      settings.quit_on_status_warning = true
      build_monitor.process(+'an entirely new but harmless observation')
      expect(fput_commands).to be_empty
    end

    it 'does not treat ambient squirrel room text as a check' do
      monitor = build_monitor
      line = 'A fluffy-tailed grey squirrel dashes across the path, closely followed by another.'
      expect(monitor.process(+line)).to be true
      expect(monitor.process(+line)).to be false
    end
  end

  describe 'warm-up suppression (learn / grace) and the rate cap' do
    it 'learns silently with no alert in learn mode' do
      monitor = build_monitor(learn_minutes: 30)
      expect(monitor.process(+'a novel line during learn mode')).to be false
      expect(store.in_corpus?(+'a novel line during learn mode')).to be true
    end

    it 'suppresses alerts during the start-up grace period, still learning' do
      settings.status_monitor_grace_seconds = 300
      monitor = build_monitor
      expect(monitor.process(+'a novel line during grace')).to be false
      expect(store.in_corpus?(+'a novel line during grace')).to be true
    end

    it 'alerts again once the grace period has elapsed' do
      settings.status_monitor_grace_seconds = 60
      start = Time.now
      allow(Time).to receive(:now).and_return(start)
      monitor = build_monitor
      allow(Time).to receive(:now).and_return(start + 61)
      expect(monitor.process(+'a novel line after grace')).to be true
    end

    it 'drops lines past the cap WITHOUT recording them' do
      monitor = build_monitor
      cap = StatusMonitor::Monitor::ALERT_RATE_MAX
      cap.times { |i| expect(monitor.process(+"distinct novel remark item #{('a'..'z').to_a[i]}")).to be true }
      over = 'yet another distinct novel line over the cap'
      expect(monitor.process(+over)).to be false
      expect(store.in_corpus?(over)).to be false
    end

    it 'alerts on a dropped line once the cap window clears' do
      start = Time.now
      allow(Time).to receive(:now).and_return(start)
      monitor = build_monitor
      StatusMonitor::Monitor::ALERT_RATE_MAX.times { |i| monitor.process(+"distinct novel remark item #{('a'..'z').to_a[i]}") }
      over = 'yet another distinct novel line over the cap'
      expect(monitor.process(+over)).to be false
      allow(Time).to receive(:now).and_return(start + StatusMonitor::Monitor::ALERT_RATE_WINDOW + 1)
      expect(monitor.process(+over)).to be true
    end

    it 'does not count GM-check alerts toward the cap' do
      monitor = build_monitor
      20.times { monitor.process(+'[Scripting Violation Limbo]') }
      expect(monitor.process(+'a plain novel line after many checks')).to be true
    end
  end

  describe 'learn mode (explicit, expiring)' do
    let(:start) { Time.local(2026, 10, 22, 16, 30, 0) }
    let(:db) { SQLite3::Database.new(File.join(tmpdir, 'corpus.db')) }

    before do
      allow(Time).to receive(:now).and_return(start)
      Lich::DragonRealms::SlackBot.instances.clear
      settings.slack_username = 'someuser'
    end

    after { db.close }

    def slack_messages
      Lich::DragonRealms::SlackBot.instances.flat_map { |bot| bot.dm_calls.map(&:last) }
    end

    def source_of(line)
      db.get_first_value('SELECT source FROM seen_messages WHERE line_text = ?', [line])
    end

    it 'is off unless requested: a plain start alerts on novel lines (grace disabled in these specs)' do
      expect(build_monitor.process(+'a novel line with no learn argument')).to be true
    end

    it 'announces the session, its end time and that GM checks still alert, on Slack too' do
      build_monitor(learn_minutes: 30)
      expect(slack_messages.last).to include('LEARN MODE for 30 min (until 17:00)', 'GM checks still alert')
    end

    it 'prints the exact undo statement for the session' do
      monitor = build_monitor(learn_minutes: 30)
      expect(displayed_messages.last).to eq("status-monitor: to undo this session: DELETE FROM seen_messages WHERE source = '#{monitor.learn_source}'")
    end

    it 'tags lines it learns with a per-session source naming the character and start time' do
      monitor = build_monitor(learn_minutes: 30)
      monitor.process(+'a line learned in this session')
      expect(monitor.learn_source).to eq("learn:Testchar:#{start.utc.strftime('%Y-%m-%dT%H:%M:%SZ')}")
      expect(source_of('a line learned in this session')).to eq(monitor.learn_source)
    end

    it 'the undo statement removes exactly what the session learned' do
      store.record('a line known before the session')
      monitor = build_monitor(learn_minutes: 30)
      monitor.process(+'a line learned in this session')
      db.execute('DELETE FROM seen_messages WHERE source = ?', [monitor.learn_source])
      expect(source_of('a line learned in this session')).to be_nil
      expect(source_of('a line known before the session')).to eq('live')
    end

    # The undo is advertised for running monitors: no process may keep a
    # deleted line suppressed from memory.
    it 'alerts again on an undone line in the monitor that learned it' do
      monitor = build_monitor(learn_minutes: 30)
      monitor.process(+'a line learned in this session')
      allow(Time).to receive(:now).and_return(start + (31 * 60))
      monitor.process(+'a line already known') # ends the learn window
      db.execute('DELETE FROM seen_messages WHERE source = ?', [monitor.learn_source])
      expect(monitor.process(+'a line learned in this session')).to be true
    end

    it 'alerts again on an undone line in another running monitor that had seen it' do
      learner = build_monitor(learn_minutes: 30)
      learner.process(+'a line learned in this session')
      other_store = StatusMonitor::MessageStore.new(File.join(tmpdir, 'corpus.db'))
      other = described_class.new(settings, other_store)
      expect(other.process(+'a line learned in this session')).to be false
      db.execute('DELETE FROM seen_messages WHERE source = ?', [learner.learn_source])
      expect(other.process(+'a line learned in this session')).to be true
    ensure
      other_store&.shutdown
    end

    it 'still learns right up to the last second of the window' do
      monitor = build_monitor(learn_minutes: 30)
      allow(Time).to receive(:now).and_return(start + (30 * 60) - 1)
      expect(monitor.process(+'a line just before expiry')).to be false
    end

    it 'expires on its own and alerts on the next novel line' do
      monitor = build_monitor(learn_minutes: 30)
      allow(Time).to receive(:now).and_return(start + (30 * 60))
      expect(monitor.process(+'a novel line after learn mode')).to be true
    end

    it 'announces the end on Slack as soon as any line arrives, even a known one' do
      store.record('a line already known')
      monitor = build_monitor(learn_minutes: 30)
      allow(Time).to receive(:now).and_return(start + (31 * 60))
      monitor.process(+'a line already known')
      expect(slack_messages.last).to eq('status-monitor: learn mode ended -- alerting on new lines again.')
    end

    it 'announces the end only once' do
      monitor = build_monitor(learn_minutes: 30)
      allow(Time).to receive(:now).and_return(start + (31 * 60))
      3.times { monitor.process(+'a line already known') }
      expect(slack_messages.count { |m| m.include?('learn mode ended') }).to eq(1)
    end

    it 'reminds every 10 minutes while learning' do
      monitor = build_monitor(learn_minutes: 30)
      [599, 600, 900, 1200].each do |offset|
        allow(Time).to receive(:now).and_return(start + offset)
        monitor.process(+'a line already known')
      end
      reminders = displayed_messages.grep(/LEARN MODE until 17:00 -- not alerting/)
      expect(reminders.size).to eq(2) # at 600s and 1200s, not at 599s or 900s
    end

    it 'honours a custom length' do
      monitor = build_monitor(learn_minutes: 90)
      allow(Time).to receive(:now).and_return(start + (89 * 60))
      expect(monitor.process(+'still learning at 89 minutes')).to be false
      allow(Time).to receive(:now).and_return(start + (90 * 60))
      expect(monitor.process(+'alerting at 90 minutes')).to be true
    end

    it 'never records a GM check line while learning' do
      monitor = build_monitor(learn_minutes: 30)
      monitor.process(+'[Scripting Violation Limbo]')
      expect(source_of('[Scripting Violation Limbo]')).to be_nil
    end

    it 'keeps the start-up grace period quiet: no Slack notices at start or end' do
      settings.status_monitor_grace_seconds = 60
      monitor = build_monitor
      allow(Time).to receive(:now).and_return(start + 61)
      monitor.process(+'a line after grace')
      expect(slack_messages.grep(/LEARN MODE|learn mode ended/)).to be_empty
    end

    it 'tags lines learned during the grace period with the session source too' do
      settings.status_monitor_grace_seconds = 60
      monitor = build_monitor
      monitor.process(+'a line learned during grace')
      expect(source_of('a line learned during grace')).to eq(monitor.learn_source)
    end

    it 'records alerted lines as live, not as learned' do
      monitor = build_monitor
      monitor.process(+'an alerted novel line')
      expect(source_of('an alerted novel line')).to eq('live')
    end
  end

  describe 'the learn argument' do
    # The arg definitions are top-level script code, so read the literal back.
    let(:learn_regex) do
      definition = File.readlines(File.join(File.dirname(__FILE__), '..', 'status-monitor.lic')).grep(/name: 'learn'/).first
      source, flags = definition.match(%r{regex: /(.*?)/(\w*),}).captures
      Regexp.new(source, flags.include?('i') ? Regexp::IGNORECASE : nil)
    end

    it 'accepts learn and learn=N' do
      expect(%w[learn LEARN learn=90 learn=5]).to all(match(learn_regex))
    end

    it 'rejects learn=0, negative, non-numeric and partial words (Lich then shows usage)' do
      %w[learn=0 learn=-5 learn=abc learning relearn learn= learn=05].each do |arg|
        expect(arg).not_to match(learn_regex)
      end
    end
  end

  describe 'lines that never reach the corpus gate' do
    it 'returns false for nil lines' do
      expect(build_monitor.process(nil)).to be false
    end

    it 'returns false for empty lines' do
      expect(build_monitor.process('')).to be false
    end

    it 'returns false for lines that scrub to whitespace' do
      expect(build_monitor.process(+'42 kronars')).to be false
    end

    it 'returns false for lines matching a filter pattern' do
      $test_data.filters = OpenStruct.new('filter_strings' => ['gold coins'])
      expect(build_monitor.process(+'you see gold coins on the ground')).to be false
    end

    context 'with the shipped base-filters.yaml' do
      before do
        shipped = YAML.load_file(File.join(File.dirname(__FILE__), '..', 'data', 'base-filters.yaml'))
        $test_data.filters = OpenStruct.new('filter_strings' => shipped['filter_strings'])
      end

      # These shipped patterns anchor on the indent (^\s+..., ^  some ), so the
      # filters must see the line before any whitespace is stripped.
      [
        '     Inner Magic:   312 45% scrutinizing  (5/34)          Arcana:   210 12% fascinated    (8/34)',
        '  some ebon kidskin ice skates with watered steel blades',
        '  a steel wide shovel'
      ].each do |line|
        it "filters the indented line #{line.strip[0, 30].inspect}, and does not record it" do
          expect(build_monitor.process(+line)).to be false
          expect(store.in_corpus?(line.strip)).to be false
        end
      end
    end

    it 'filters indented room text with a pattern that allows the indent' do
      $test_data.filters = OpenStruct.new('filter_strings' => ['^\\s*You also see (?:an?|some|[Tt]he) '])
      line = '<style id=""/>  You also see a <a exist="1" noun="bar">huge bronze bar</a>.'
      expect(build_monitor.process(+line)).to be false
      expect(store.in_corpus?('You also see a huge bronze bar.')).to be false
    end
  end

  it 'consume_spam_line clears the spam line' do
    monitor = build_monitor
    monitor.instance_variable_set(:@spam_line, 'test spam')
    expect(monitor.consume_spam_line).to eq('test spam')
    expect(monitor.spam_line).to be_nil
  end
end

# ---------------------------------------------------------------------------
# Window -- which window is shown, the native WebUI window, the GTK window and
# the loop that drives either from the script's thread. dr-scripts CI has no
# lich-5 WebUI code, so Lich::API / Lich::WebUI are per-example stub_consts,
# and the render goes to a builder fake that, like Lich's TreeBuilder, runs
# nested blocks with the builder as self.
# ---------------------------------------------------------------------------

# Fakes of the lich-5 WebUI pieces the status window uses, kept in one module
# so no top-level method or class leaks into other specs.
module StatusMonitorWebUIFakes
  # Records the page a render describes, as a tree of [type, props, children].
  class Builder
    attr_reader :tree, :facilities

    def initialize
      @tree = []
      @stack = [@tree]
      @facilities = {}
    end

    def presentation(value)
      @facilities[:presentation] = value
    end

    %i[stack scroll log text].each do |type|
      define_method(type) do |**props, &block|
        node = [type, props, []]
        @stack.last << node
        if block
          @stack << node[2]
          instance_exec(&block)
          @stack.pop
        end
        node
      end
    end

    # @return [Array] the first node of the given type, depth first
    def find(type, nodes = @tree)
      nodes.each do |node|
        return node if node[0] == type

        found = find(type, node[2])
        return found if found
      end
      nil
    end
  end

  # A fake author API recording every call, in order.
  def self.api(calls, open_result: true, contract: '2.54.0')
    Module.new do
      define_singleton_method(:webui_contract_version) { contract }
      define_singleton_method(:webui_page) do |**options, &block|
        page = Struct.new(:options, :block, :window_geometry).new(options, block, nil)
        calls << [:webui_page, page]
        page
      end
      define_singleton_method(:webui_refresh) do |page|
        builder = StatusMonitorWebUIFakes::Builder.new
        page.block.call(builder)
        calls << [:webui_refresh, builder]
        1
      end
      define_singleton_method(:webui_start) { calls << [:webui_start] }
      define_singleton_method(:webui_open) do |page:|
        calls << [:webui_open, page]
        open_result
      end
    end
  end

  # A fake Lich::WebUI: the presentation switch and close.
  def self.webui(calls, enabled: true)
    Module.new do
      define_singleton_method(:presentation_enabled?) { enabled }
      define_singleton_method(:close) { |page| calls << [:close, page] }
    end
  end
end

RSpec.describe 'StatusMonitor.window_kind' do
  let(:calls) { [] }

  it 'runs without a window on nowindow, even when a window is available' do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
    expect(StatusMonitor.window_kind(nowindow: true, gtk: true)).to eq(:headless)
  end

  it 'prefers the native WebUI window when GTK is also loaded (on WebUI builds Gtk is the compatibility layer)' do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
    expect(StatusMonitor.window_kind(nowindow: false, gtk: true)).to eq(:webui)
  end

  it 'keeps GTK on Lich 5.26.0, whose Lich::API has no WebUI methods' do
    stub_const('Lich::API', Module.new)
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
    expect(StatusMonitor.window_kind(nowindow: false, gtk: true)).to eq(:gtk)
  end

  it 'keeps GTK when Lich has no Lich::API at all' do
    hide_const('Lich::API')
    expect(StatusMonitor.window_kind(nowindow: false, gtk: true)).to eq(:gtk)
  end

  it 'keeps GTK on a WebUI contract of another major version' do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls, contract: '3.0.0'))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
    expect(StatusMonitor.window_kind(nowindow: false, gtk: true)).to eq(:gtk)
  end

  it 'does not use WebUI with presentation off (--no-gui), and runs without a window when GTK is not loaded either' do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls, enabled: false))
    expect(StatusMonitor.window_kind(nowindow: false, gtk: false)).to eq(:headless)
  end

  it 'runs without a window when there is neither WebUI nor GTK (HAVE_GTK false or undefined)' do
    hide_const('Lich::API')
    expect(StatusMonitor.window_kind(nowindow: false, gtk: nil)).to eq(:headless)
  end

  it 'treats a WebUI check that raises as no WebUI' do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', Module.new { def self.presentation_enabled? = raise('not configured') })
    expect(StatusMonitor.window_kind(nowindow: false, gtk: true)).to eq(:gtk)
  end
end

RSpec.describe StatusMonitor::WindowSettings do
  it 'loads the GTK defaults when nothing is saved' do
    expect(described_class.load({})).to eq([[], 300, 100])
  end

  it 'saves an on-screen position and sizes above 100, as the GTK window did' do
    saved = {}
    described_class.save(saved, [20, 30], 480, 340)
    expect(saved).to eq('window_position' => [20, 30], 'window_width' => 480, 'window_height' => 340)
  end

  it 'keeps the old values for a negative position, sizes of 100 or less, and missing values' do
    saved = { 'window_width' => 480 }
    described_class.save(saved, [-5, 10], 100, 99)
    described_class.save(saved, nil, nil, nil)
    expect(saved).to eq('window_width' => 480)
  end
end

RSpec.describe StatusMonitor::WebUIWindow do
  let(:calls) { [] }
  let(:settings) { {} }
  let(:owner) { Object.new }
  let(:window) { described_class.new(owner, 'Testchar Status', settings) }

  before do
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
  end

  def page
    calls.find { |name, _| name == :webui_page }&.last
  end

  def last_render
    calls.reverse.find { |name, _| name == :webui_refresh }&.last
  end

  def render_now
    builder = StatusMonitorWebUIFakes::Builder.new
    window.render(builder)
    builder
  end

  describe '#open' do
    it 'registers, renders, starts and opens, in that order, owned by the script' do
      expect(window.open).to be(true)
      expect(calls.map(&:first)).to eq(%i[webui_page webui_refresh webui_start webui_open])
      expect(page.options).to include(owner: owner, id: 'status-monitor', title: 'Testchar Status')
      expect(calls.last.last).to be(page)
    end

    it 'opens a bare window that fills its viewport, at the GTK default size' do
      window.open
      expect(page.options[:props]).to eq(bare: true, density: :compact, viewport: true, size: [300, 100])
    end

    it 'opens at the size and position saved in the character settings' do
      settings.merge!('window_width' => 480, 'window_height' => 340, 'window_position' => [20, 30])
      window.open
      expect(page.options[:props]).to include(size: [480, 340], position: [20, 30])
    end

    it 'falls back to the default size for saved values the WebUI would refuse' do
      settings.merge!('window_width' => 70_000, 'window_height' => '340', 'window_position' => [1])
      window.open
      expect(page.options[:props][:size]).to eq([300, 100])
      expect(page.options[:props]).not_to have_key(:position)
    end

    it 'binds only close, leaving the window geometry to Lich (no configure handler)' do
      window.open
      expect(page.options[:on].keys).to eq([:close])
    end

    it 'returns false and closes the page when no window opens' do
      stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls, open_result: false))
      expect(window.open).to be(false)
      expect(calls.last).to eq([:close, page])
    end

    it 'returns false, reports the error and closes the page when opening raises' do
      allow(Lich::API).to receive(:webui_start).and_raise(RuntimeError, 'listener down')
      expect(window.open).to be(false)
      expect(calls.last).to eq([:close, page])
      expect(displayed_messages.last).to include('failed to open (RuntimeError)')
      expect(displayed_messages.last).not_to include('listener down')
    end
  end

  describe '#render' do
    it 'stacks the lines above the health bar, keeps the window on top, and follows new lines' do
      window.append("new:'a line'")
      builder = render_now
      expect(builder.facilities).to eq(presentation: { always_on_top: true })
      root = builder.tree.first
      expect(root[0..1]).to eq([:stack, { key: 'window', gap: 0 }])
      expect(root[2].map(&:first)).to eq(%i[scroll text])
      scroll = root[2].first
      expect(scroll[1]).to eq(key: 'messages-scroll', fill: true)
      expect(scroll[2].first).to eq([:log, { key: 'messages', lines: ["new:'a line'"], max_lines: 1000, follow: true, wrap: :none }, []])
    end

    it 'shows an empty, uncoloured health bar until health is known, as GTK did' do
      expect(render_now.find(:text)[1]).to eq(key: 'health', align: :center, emphasis: :strong, padding_y: 4, content: '')
    end

    {
      100 => :GREEN, 75 => :GREEN, 74 => :RED, 60 => :RED, 40 => :RED, 0 => :RED
    }.each do |hp, colour|
      it "colours #{hp}% health #{colour.downcase}, bold and centred" do
        window.health = hp
        bar = render_now.find(:text)[1]
        expect(bar).to include(content: "#{hp}%", background: described_class.const_get(colour), align: :center, emphasis: :strong)
      end
    end

    it 'uses the GTK colours (CSS green and red)' do
      expect(described_class::GREEN).to eq(r: 0, g: 128, b: 0, a: 1.0)
      expect(described_class::RED).to eq(r: 255, g: 0, b: 0, a: 1.0)
    end

    it 'shows an empty log with no lines yet' do
      expect(render_now.find(:log)[1][:lines]).to eq([])
    end
  end

  describe '#append' do
    it 'keeps at most MAX_LINES lines, dropping the oldest' do
      (described_class::MAX_LINES + 3).times { |i| window.append("line #{i}") }
      lines = render_now.find(:log)[1][:lines]
      expect(lines.size).to eq(described_class::MAX_LINES)
      expect(lines.first).to eq('line 3')
    end

    it 'drops the oldest lines past MAX_TOTAL_CHARS, keeping updates inside the message limit' do
      200.times { |i| window.append(i.to_s.ljust(described_class::MAX_LINE_CHARS, 'x')) }
      lines = render_now.find(:log)[1][:lines]
      expect(lines.sum(&:length)).to be <= described_class::MAX_TOTAL_CHARS
      expect(lines.last).to start_with('199')
    end

    it 'cuts a line to the WebUI line limit' do
      window.append('y' * (described_class::MAX_LINE_CHARS + 10))
      expect(render_now.find(:log)[1][:lines].first.length).to eq(described_class::MAX_LINE_CHARS)
    end

    it 'shows a binary game line with non-ASCII bytes as valid UTF-8 (the WebUI refuses other byte strings)' do
      # "new:'cafe-acute <invalid byte>'" as the game delivers it: binary bytes.
      window.append("new:'caf".b + [0xC3, 0xA9, 0x20, 0xFF].pack('C*') + "'".b)
      line = render_now.find(:log)[1][:lines].first
      expect(line.encoding).to eq(Encoding::UTF_8)
      expect(line).to be_valid_encoding
      expect(line).to eq("new:'caf#{[0xE9].pack('U')} #{[0xFFFD].pack('U')}'")
    end

    it 'shows control characters as spaces' do
      window.append("bell\a and\ttab")
      expect(render_now.find(:log)[1][:lines].first).to eq('bell  and tab')
    end

    it 'refreshes an open window on each line and health change' do
      window.open
      refreshes = calls.count { |name, _| name == :webui_refresh }
      window.append('a line')
      window.health = 50
      expect(calls.count { |name, _| name == :webui_refresh }).to eq(refreshes + 2)
      expect(last_render.find(:text)[1][:content]).to eq('50%')
    end

    it 'reports a failed update once and keeps going' do
      window.open
      allow(Lich::API).to receive(:webui_refresh).and_raise(RuntimeError, 'render refused')
      expect { 3.times { window.append('a line') } }.not_to raise_error
      expect(displayed_messages.grep(/could not be updated/).size).to eq(1)
    end
  end

  describe 'the close callback' do
    it 'only records the close, from a WebUI thread: no echo, settings write or refresh' do
      window.open
      before = calls.size
      Thread.new { page.options[:on][:close].call(Object.new) }.join
      expect(window.closed?).to be(true)
      expect(calls.size).to eq(before)
      expect(settings).to be_empty
      expect(displayed_messages).to be_empty
    end

    it 'stops refreshing once the window is closed' do
      window.open
      page.options[:on][:close].call(Object.new)
      before = calls.size
      window.append('late line')
      window.health = 50
      expect(calls.size).to eq(before)
    end
  end

  describe '#close' do
    it 'closes the page through Lich, which saves the geometry itself' do
      window.open
      window.close
      expect(calls.last).to eq([:close, page])
    end

    it 'writes no character settings, even when Lich measured the window' do
      settings['window_width'] = 480
      window.open
      page.window_geometry = { width: 510, height: 300, position: [70, 80] }
      window.close
      expect(settings).to eq('window_width' => 480)
    end

    it 'runs once, however often it is called (ensure and before_dying both call it)' do
      window.open
      2.times { window.close }
      expect(calls.count { |name, _| name == :close }).to eq(1)
    end

    it 'does nothing when the window was never opened' do
      expect { window.close }.not_to raise_error
      expect(calls).to be_empty
    end
  end
end

RSpec.describe StatusMonitor::WindowLoop do
  # A window double recording what the loop hands it.
  let(:window) do
    Class.new do
      attr_reader :events

      def initialize
        @events = []
        @closed = false
      end

      def health=(hp)
        @events << [:health, hp]
      end

      def append(text)
        @events << [:append, text]
      end

      def close!
        @closed = true
      end

      def closed?
        @closed
      end
    end.new
  end
  let(:monitor) { instance_double(StatusMonitor::Monitor, last_clean_line: 'clean', last_player_line: 'players') }

  # Feeds the given lines, then closes the window from another thread, the
  # way the WebUI close callback does. Fails, rather than hangs, if the loop
  # keeps reading after the close.
  def source_for(lines, closer: window)
    queue = lines.dup
    reads_after_close = 0
    Object.new.tap do |source|
      source.define_singleton_method(:gets?) do
        if queue.empty?
          raise 'the loop kept running after the window closed' if (reads_after_close += 1) > 1

          Thread.new { closer.close! }.join
        end
        queue.shift
      end
    end
  end

  it 'hands health changes and alerted lines to the window, and returns once it is closed' do
    allow(monitor).to receive(:process) { |line| line == 'alert me' }
    allow(monitor).to receive(:consume_spam_line).and_return(nil, 'alert me', nil)
    loop_runner = described_class.new(monitor, window)
    allow(loop_runner).to receive(:health).and_return(90, 90, 90, 60, 60)
    loop_runner.run(source_for(['quiet', 'alert me']))
    expect(window.events).to eq([[:health, 90], [:append, "new:'alert me'"], [:health, 60]])
  end

  it 'writes the debug log for alerted lines in debug mode' do
    logged = []
    allow(monitor).to receive(:process) { |line| line == 'alert me' }
    allow(monitor).to receive(:consume_spam_line).and_return(nil)
    loop_runner = described_class.new(monitor, window, debug_log: ->(*args) { logged << args })
    loop_runner.run(source_for(['alert me']))
    expect(logged).to eq([['alert me', 'clean', 'players']])
  end

  it 'filters, learns and alerts on the thread that runs it' do
    threads = []
    allow(monitor).to receive(:process) { threads << Thread.current && false }
    allow(monitor).to receive(:consume_spam_line).and_return(nil)
    described_class.new(monitor, window).run(source_for(%w[one two]))
    expect(threads.uniq).to eq([Thread.current])
  end

  it 'runs a WebUI window to its close: the close callback ends the loop' do
    calls = []
    stub_const('Lich::API', StatusMonitorWebUIFakes.api(calls))
    stub_const('Lich::WebUI', StatusMonitorWebUIFakes.webui(calls))
    webui = StatusMonitor::WebUIWindow.new(Object.new, 'Testchar Status', {})
    webui.open
    close_callback = calls.first.last.options[:on][:close]
    closer = Object.new.tap { |c| c.define_singleton_method(:close!) { close_callback.call(Object.new) } }
    allow(monitor).to receive(:process).and_return(false)
    allow(monitor).to receive(:consume_spam_line).and_return(nil)
    expect { described_class.new(monitor, webui).run(source_for(['a line'], closer: closer)) }.not_to raise_error
    expect(webui.closed?).to be(true)
  end
end

RSpec.describe StatusMonitor::GtkWindow do
  # Just enough GTK for the health bar, the message view and close: Gtk.queue
  # runs its block at once, as the GTK main loop later would.
  let(:entry) do
    Class.new do
      attr_reader :background, :text

      def override_background_color(_state, colour)
        @background = colour
      end

      def text=(value)
        @text = value
      end
    end.new
  end
  let(:destroyed) { [] }
  let(:settings) { {} }
  let(:window) { described_class.new('Testchar Status', settings) }

  before do
    stub_const('Gtk', Module.new { def self.queue = yield })
    stub_const('Gdk::RGBA', Module.new { def self.parse(name) = "rgba:#{name}" })
    window.instance_variable_set(:@healthbar_et, entry)
  end

  it 'colours the health bar green at 75% and up, red below, as before' do
    window.health = 75
    expect([entry.background, entry.text]).to eq(['rgba:green', '75%'])
    window.health = 74
    expect([entry.background, entry.text]).to eq(['rgba:red', '74%'])
  end

  it 'saves the geometry captured when the user closed the window, and destroys it once' do
    log = destroyed
    gtk_window = Object.new.tap { |w| w.define_singleton_method(:destroy) { log << :destroy } }
    window.instance_variable_set(:@window, gtk_window)
    window.instance_variable_set(:@save_window_position, [20, 30])
    window.instance_variable_set(:@save_window_width, 480)
    window.instance_variable_set(:@save_window_height, 340)
    2.times { window.close }
    expect(settings).to eq('window_position' => [20, 30], 'window_width' => 480, 'window_height' => 340)
    expect(destroyed).to eq([:destroy])
  end

  it 'saves nothing and does not fail when killed before the window was built' do
    expect { window.close }.not_to raise_error
    expect(settings).to be_empty
  end
end
