# frozen_string_literal: true

# Self-tests of GameLineFeed (test/test_harness.rb): the spec helpers that
# deliver a game line the way lich-5 hands it on and answer DRC.bput the way
# lich-5 picks its reply. Script specs lean on these to decide what a Flag or
# a bput sees, so each rule below is pinned against the lich-5 behaviour it
# models (DRParser.match_line and check_events in drparser.rb, the parse
# before the downstream hooks in games.rb, DRC.bput's reply pick in
# common.rb).
RSpec.describe GameLineFeed do
  include GameLineFeed

  # Qizhan skinning a moradu, raw from Evro's log 2026-12-11 (09:00 UTC): the
  # player and the corpse are object links, the corpse in single bold.
  qizhan_knife_line = '<a exist="-10609750" noun="Qizhan">Qizhan</a> kneels down briefly and draws a knife.  ' \
                      '<a exist="-10609750" noun="Qizhan">She</a> proceeds to make a long, thin cut across the ' \
                      '<pushBold/><a exist="44308409" noun="moradu">moradu</a><popBold/>\'s corpse.'

  describe '#deliver' do
    it 'matches a Flag against the line with its object links removed and their text kept' do
      Flags.add('corpse-cut', %r{cut across the <pushBold/>moradu<popBold/>'s corpse})

      deliver(qizhan_knife_line)

      expect(Flags['corpse-cut'][0]).to eq("cut across the <pushBold/>moradu<popBold/>'s corpse")
    end

    it 'does not match a Flag that only fits the raw link markup' do
      Flags.add('raw-link', /exist="44308409"/)

      deliver(qizhan_knife_line)

      expect(Flags['raw-link']).to be(false)
    end

    # The doubled bold the Saga-identity stream sends around a linked person
    # (Seamstress Zasele in a room's "You also see", log 6300:24).
    it 'collapses doubled bold to one before a Flag sees the line' do
      Flags.add('zasele', %r{, <pushBold/>Seamstress Zasele<popBold/>, a sturdy shack})

      deliver(ReplayGame.log('6300:24').text)

      expect(Flags['zasele'][0]).to eq(', <pushBold/>Seamstress Zasele<popBold/>, a sturdy shack')
    end

    # Cithrin's target pattern on a moth, log 2026-12-11 17:10:42: the
    # creature is a link inside single bold.
    it 'keeps every tag other than links, so a Flag can still anchor on single bold' do
      Flags.add('pattern-start', %r{around <pushBold/>a void-black umbral moth<popBold/>\.\z})

      deliver('You begin to weave mana lines into a target pattern around ' \
              '<pushBold/>a <a exist="45813252" noun="moth">void-black umbral moth</a><popBold/>.')

      expect(Flags['pattern-start'][0]).to eq('around <pushBold/>a void-black umbral moth<popBold/>.')
    end

    it 'hands the DownstreamHooks the line as sent, links and all' do
      seen = []
      DownstreamHook.add('feed-spec-watch', proc { |line| seen << line and line })

      deliver(qizhan_knife_line)

      expect(seen).to eq([qizhan_knife_line])
    end

    it 'sets the Flags before any hook runs, as lich-5 parses a line before its hooks' do
      Flags.add('corpse-cut', /cut across the/)
      flag_seen_by_hook = nil
      DownstreamHook.add('feed-spec-watch', proc { |line| (flag_seen_by_hook = Flags['corpse-cut']) and line })

      deliver(qizhan_knife_line)

      expect(flag_seen_by_hook).to be_a(MatchData)
    end

    it 'still sets the Flags when a hook drops the line' do
      Flags.add('corpse-cut', /cut across the/)
      DownstreamHook.add('feed-spec-squelch', proc { |_line| nil })

      deliver(qizhan_knife_line)

      expect(Flags['corpse-cut']).to be_a(MatchData)
    end

    it "records only the first of a Flag's patterns that matches (26:6742)" do
      Flags.add('elixir-done', /final touches/, /Applying/)

      deliver(ReplayGame.log('26:6742').text)

      expect(Flags['elixir-done'][0]).to eq('final touches')
    end

    it 'sets every Flag the line matches, not just the first' do
      Flags.add('knife', /draws a knife/)
      Flags.add('corpse-cut', /cut across the/)

      deliver(qizhan_knife_line)

      expect([Flags['knife'][0], Flags['corpse-cut'][0]]).to eq(['draws a knife', 'cut across the'])
    end

    it 'lets a later matching line replace the earlier match, as lich-5 keeps the latest' do
      Flags.add('corpse-cut', /cut across the <pushBold\/>(\w+)/)

      deliver(qizhan_knife_line)
      deliver(qizhan_knife_line.gsub('moradu', 'gargoyle'))

      expect(Flags['corpse-cut'][1]).to eq('gargoyle')
    end

    it 'leaves a Flag false when the line matches none of its patterns' do
      Flags.add('elixir-done', /final touches/)

      deliver(qizhan_knife_line)

      expect(Flags['elixir-done']).to be(false)
    end

    it 'returns nil, so no caller builds on what it returns' do
      expect(deliver(qizhan_knife_line)).to be_nil
    end
  end

  describe 'ReplayGame.match_line' do
    it 'returns a line with no link and no doubled bold as the very same object, as lich-5 does' do
      legacy = "Qizhan proceeds to make a long, thin cut across the <pushBold/>moradu<popBold/>'s corpse."

      expect(ReplayGame.match_line(legacy)).to equal(legacy)
    end
  end

  describe '#game_reply' do
    it 'answers with the first line any pattern matches, even over a pattern listed earlier' do
      expect(game_reply(["You put your coffer in your traveler's pack.", 'Roundtime: 2 sec.'], ['Roundtime', /coffer/]))
        .to eq('coffer')
    end

    it 'tries the patterns in their listed order within one line' do
      expect(game_reply(['Roundtime: 2 sec.'], [/sec/, 'Roundtime'])).to eq('sec')
    end

    it 'matches a String pattern without regard to case, as lich-5 makes it /pattern/i' do
      expect(game_reply(["You put your coffer in your traveler's pack."], ['you put your'])).to eq('You put your')
    end

    it 'keeps a Regexp pattern case-sensitive' do
      expect(game_reply(["You put your coffer in your traveler's pack."], [/you put your/])).to eq('')
    end

    it 'reads patterns from nested lists, as bput takes several pattern arrays' do
      expect(game_reply(['Roundtime: 2 sec.'], [['nothing here'], ['Roundtime']])).to eq('Roundtime')
    end

    # The line is the options Hash's own text, so only a Hash taken as a
    # pattern could match it.
    it 'drops a leading options Hash, as bput shifts it off before the patterns' do
      options = { 'timeout' => 15 }

      expect(game_reply([options.to_s], [options])).to eq('')
    end

    # bput shifts only its first argument when it is a Hash; a later one is
    # flattened in with the patterns and made /#{hash}/i like a String.
    it 'makes a Hash that is not first a pattern, as bput does' do
      options = { 'timeout' => 15 }

      expect(game_reply([options.to_s], ['Roundtime', options])).to eq(options.to_s)
    end

    it "answers '' when no line matches, as bput does on a timeout" do
      expect(game_reply(["You put your coffer in your traveler's pack."], ['Roundtime'])).to eq('')
    end

    it "answers '' when the game sends nothing" do
      expect(game_reply([], ['Roundtime'])).to eq('')
    end
  end

  describe '#bput_replying' do
    it 'records each command and answers it from the same lines' do
      sent = bput_replying('...the orb is not yet fully prepared.', 'Roundtime: 1 sec.')

      replies = [DRC.bput('rub my Kuniyo orb', 'Roundtime', 'not yet fully prepared'), DRC.bput('look', 'nothing')]

      expect(replies).to eq(['not yet fully prepared', ''])
      expect(sent).to eq(['rub my Kuniyo orb', 'look'])
    end

    it 'does not deliver the reply lines to the Flags' do
      Flags.add('orb-rubbed', /not yet fully prepared/)
      bput_replying('...the orb is not yet fully prepared.')

      DRC.bput('rub my Kuniyo orb', 'not yet fully prepared')

      expect(Flags['orb-rubbed']).to be(false)
    end
  end
end
