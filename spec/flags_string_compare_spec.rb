# frozen_string_literal: true

require 'tempfile'

# A fired Flags[key] holds the MatchData that DRParser.check_events got from the
# flag's regex, not a String. MatchData#== only equals another MatchData, so a
# comparison such as
#
#   Flags['bad-search'] == 'is foiled by the daylight'
#
# is false on every line the game sends, and the branch it guards never runs.
# The specs never caught it because they set flags to plain Strings. astrology
# shipped this until #7791. Read the matched text with
# Flags[key] && Flags[key][0] (or a capture group, Flags[key] && Flags[key][1])
# and compare that. The guard matters: Flags.add and Flags.reset set the value
# to false, and false[0] (or false&.[](0)) raises NoMethodError until the flag
# fires.
#
# This spec scans every script for the comparison forms that are always false on
# a fired flag: == / != / === against a string literal on either side, eql? /
# equal? called on the flag with a string literal, and a bare `case Flags[key]`
# (String#=== and Regexp#=== both return false for a MatchData, so no String or
# Regexp `when` branch can match).
#
# It is a line lint aimed at that shape, not a complete check. It misses
# comparisons against a String constant or variable, `.include?(Flags[key])`,
# `case(Flags[key])`, %q() literals, keys nested two brackets deep, and
# comparisons split across lines; it would flag the pattern inside a trailing
# comment or a string.
module FlagsStringCompareScan
  FLAG = /\bFlags\[(?:[^\[\]]|\[[^\[\]]*\])+\]/
  STRING_LITERAL = /['"]/
  # The flag value itself (no [0], .to_s, &. or other call after it).
  RAW_FLAG = /#{FLAG}(?!\s*(?:\[|\.|&\.))/

  PATTERNS = [
    /#{FLAG}\s*(?:===?|!=)\s*#{STRING_LITERAL}/,
    /#{STRING_LITERAL}\s*(?:===?|!=)\s*#{RAW_FLAG}/,
    /\bcase\s+#{RAW_FLAG}/,
    /#{FLAG}\.(?:eql\?|equal\?)\(?\s*#{STRING_LITERAL}/
  ].freeze

  module_function

  def offending_line?(line)
    return false if line.lstrip.start_with?('#')

    PATTERNS.any? { |pattern| pattern.match?(line) }
  end

  # @param files [Array<String>] paths to scan
  # @return [Array<String>] "path:line: code" for each offending line
  def offenses(files)
    files.flat_map do |file|
      File.foreach(file).with_index(1).filter_map do |line, number|
        "#{file}:#{number}: #{line.strip}" if offending_line?(line)
      end
    end
  end
end

RSpec.describe 'Flags compared to a String' do
  describe 'the line matcher' do
    # The real astrology line from before #7791, plus every other form.
    always_false = [
      "if Flags['bad-search'] == 'is foiled by the daylight'",
      'elsif Flags["bad-search"] != "turns up fruitless"',
      "  return if Flags[flag_key] == 'done'",
      "if Flags[keys[0]] == 'done'",
      "if Lich::DragonRealms::Flags['x'] === 'done'",
      "if 'done' == Flags['x']",
      'unless "done" != Flags[key]',
      "case Flags['resource-level']",
      "  case Flags['locate-fail'] # what failed?",
      "Flags['x'].eql?('done')",
      "Flags['x'].equal? 'done'"
    ]

    # Lines the matcher must not flag. Not all are safe to copy: the unguarded
    # Flags['x'][0] and Flags['x']&.[](0) forms raise while the flag is false.
    works = [
      "case Flags['resource-level'][0]",
      "bad_search = Flags['bad-search'] && Flags['bad-search'][0]",
      "if Flags['x'][0] == 'done'",
      "if Flags['x'][1] == 'daylight'",
      "if 'done' == Flags['x'][0]",
      "if Flags['x'].to_s == 'done'",
      "if Flags['x']&.[](0) == 'done'",
      "if 'done' == Flags['x'].to_s",
      "if Flags['x'] == false",
      "if Flags['x'] != nil",
      "if Flags['x']",
      "Flags['x'] = 'done'",
      "Flags.add('x', 'is foiled by the (daylight|darkness)')",
      "# Flags['x'] == 'done' never matches, so read Flags['x'][0]",
      "    # case Flags['x']"
    ]

    always_false.each do |line|
      it "flags #{line.strip}" do
        expect(FlagsStringCompareScan.offending_line?(line)).to be(true)
      end
    end

    works.each do |line|
      it "allows #{line.strip}" do
        expect(FlagsStringCompareScan.offending_line?(line)).to be(false)
      end
    end

    it 'reports the file and line number of each offense' do
      Tempfile.create(['flags_probe', '.lic']) do |file|
        file.write("Flags.add('x', 'done')\nif Flags['x'] == 'done'\n  fput 'look'\nend\n")
        file.flush
        expect(FlagsStringCompareScan.offenses([file.path]))
          .to eq(["#{file.path}:2: if Flags['x'] == 'done'"])
      end
    end
  end

  it 'no script compares a fired flag to a String' do
    files = Dir.glob('**/*.lic').reject { |path| path.start_with?('spec/') }
    expect(files.size).to be > 100, "Expected to scan the repo's scripts, found only #{files.size}"

    offenses = FlagsStringCompareScan.offenses(files)
    message = 'A fired Flags[key] is a MatchData, so these comparisons are always false. ' \
              'Compare Flags[key] && Flags[key][0] (the matched text, false until the flag fires) ' \
              "instead:\n#{offenses.join("\n")}"
    expect(offenses).to eq([]), message
  end
end
