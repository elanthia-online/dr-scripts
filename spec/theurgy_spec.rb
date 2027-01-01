# frozen_string_literal: true

require 'ostruct'
require 'timeout'
require 'yaml'

load_lic_class('theurgy.lic', 'TheurgyActions')
load_lic_class('theurgy.lic', 'Theurgy')

RSpec.describe TheurgyActions do
  # Other players' speech, whispers and ESP reach the same matchers as game
  # output; these check theurgy only acts on the game's own lines.
  describe 'game lines vs. player text' do
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@communes, [{ name: 'eluned' }, { name: 'tamsine' }, { name: 'truffenyi' }, { name: 'kertigen' }])
        a.instance_variable_set(:@data, { 'altar' => { 'id' => 1 }, 'bath' => { 'id' => 2 } })
        a.instance_variable_set(:@theurgy_supply_container, 'bag')
        a.instance_variable_set(:@water_holder, 'chalice')
        a.instance_variable_set(:@flint_lighter, 'flint')
      end
    end

    # Raw server forms, as Flags see them (lich-5 DRParser.check_events).
    def raw_player_lines(text)
      [%(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
       %(<preset id='speech'>Mallory says</preset>, "#{text}"),
       %(<preset id='speech'>Mallory whispers</preset>, "#{text}")]
    end

    # Stripped forms, as bput and waitfor see them.
    def player_lines(text)
      [%([General][Mallory] "#{text}"), %(Mallory says, "#{text}"), %(Mallory whispers, "#{text}")]
    end

    # Server lines reach Flags, and DRC.bput picks its reply, as lich-5
    # does them (GameLineFeed#deliver strips object links first, R-48).
    include GameLineFeed

    describe 'commune cooldown flags' do
      before do
        Theurgy.register_flags
      end

      def ready
        { commune: actions.send(:can_commune?) }.merge(
          actions.instance_variable_get(:@communes).to_h { |c| [c[:name], actions.commune_ready?(c)] }
        )
      end

      all_ready = { commune: true, 'eluned' => true, 'tamsine' => true, 'truffenyi' => true, 'kertigen' => true }
      cooldown_lines = {
        'You will not be able to open another divine conduit yet.'                            => { commune: false },
        'You stop as you realize that you have attempted a commune too recently in the past.' => { commune: false },
        'You grind some dirt in your fist, allowing the particles to slowly trickle out.'     => { commune: false, 'eluned' => false },
        'The waters of Eluned are still in your thoughts.'                                    => { 'eluned' => false },
        'You feel warmth spread throughout your body.'                                        => { commune: false, 'tamsine' => false },
        'You have been recently enlightened by Tamsine.'                                      => { 'tamsine' => false },
        'The power of Truffenyi has answered your prayer.'                                    => { commune: false, 'truffenyi' => false },
        "You are still captivated by Truffenyi's favor."                                      => { 'truffenyi' => false },
        'The thick smell of ozone fills your nostrils.'                                       => { commune: false, 'kertigen' => false },
        "The sounds of Kertigen's forge still ring in your ears."                             => { 'kertigen' => false }
      }

      cooldown_lines.each do |line, changes|
        it "puts communes on cooldown on the game line '#{line[0, 40]}...'" do
          deliver(line)
          expect(ready).to eq(all_ready.merge(changes))
        end

        it "still matches '#{line[0, 40]}...' after a leading tag" do
          deliver("<pushBold/>#{line}")
          expect(ready).to eq(all_ready.merge(changes))
        end

        it "ignores '#{line[0, 40]}...' in other players' ESP, speech and whispers" do
          raw_player_lines(line).each { |l| deliver(l) }
          expect(ready).to eq(all_ready)
        end
      end

      it 'clears the shared cooldown on the game line saying communes are ready again' do
        deliver('You will not be able to open another divine conduit yet.')
        deliver('You feel fully prepared to seek assistance from the Immortals once again.')
        expect(ready[:commune]).to be(true)
      end

      it "keeps the shared cooldown when a player repeats the 'fully prepared' line" do
        deliver('You will not be able to open another divine conduit yet.')
        raw_player_lines('You feel fully prepared to seek assistance from the Immortals once again.').each { |l| deliver(l) }
        expect(ready[:commune]).to be(false)
      end
    end

    describe "Glythtide's Gift offering for Truffenyi" do
      let(:heard) { [] }

      before do
        DRSpells._set_known_spells({ "Glythtide's Gift" => true })
        allow(DRCI).to receive(:inside?).and_return(false)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(actions).to receive(:pause)
        allow(DRCA).to receive(:cast_spell) { heard.each { |l| deliver(l) } }
        allow(DRC).to receive(:bput).and_return('The power of Truffenyi has answered your prayer')
        allow(DRC).to receive(:right_hand).and_return('goblet of blackberry stout')
      end

      chuckle = 'You hear a distant but hearty chuckle as a goblet of blackberry stout appears in your right hand!'

      it 'communes and drops the conjured drink named in the game line' do
        heard << chuckle
        expect(actions.commune_truffenyi).to be(false)
        expect(DRC).to have_received(:bput).with('commune truffenyi', any_args)
        expect(DRC).to have_received(:bput).with('drop stout', any_args)
      end

      it 'still reads the drink after a leading tag' do
        heard << "<pushBold/>#{chuckle}"
        actions.commune_truffenyi
        expect(DRC).to have_received(:bput).with('drop stout', any_args)
      end

      # R-28: the drink's last word is not always its noun. Player log,
      # 2023-11-29 19:20:43: "You hear a distant but hearty chuckle as a pint
      # of Grek's ale appears in your right hand!"; Truffenyi did not answer,
      # theurgy sent `drop ale` and the game said "What do you want to
      # drop?" (19:20:44), so the drink stayed in hand. The hand the line
      # names holds it, by id.
      context "when the drink's last word is not its noun" do
        before do
          allow(DRC).to receive(:right_hand).and_call_original
          allow(DRC).to receive(:bput).and_return('')
          allow(actions).to receive(:say)
        end

        it 'drops the drink by the id of the hand the game line names' do
          heard << "You hear a distant but hearty chuckle as a pint of Grek's ale appears in your right hand!"
          $right_hand = "pint of Grek's ale"
          $hand_ids = { "pint of Grek's ale" => '91001' }

          actions.commune_truffenyi

          expect(DRC).to have_received(:bput).with('drop #91001', any_args)
          expect(DRC).not_to have_received(:bput).with('drop ale', any_args)
        end

        it 'drops from the left hand when the game line names the left hand' do
          heard << "You hear a distant but hearty chuckle as a pint of Grek's ale appears in your left hand!"
          $right_hand = 'steel sword'
          $hand_ids = { 'steel sword' => '91002' }
          $left_hand = "pint of Grek's ale"
          $hand_item_ids = { left: ["pint of Grek's ale", '91003'] }

          actions.commune_truffenyi

          expect(DRC).to have_received(:bput).with('drop #91003', any_args)
          expect(DRC).not_to have_received(:bput).with('drop #91002', any_args)
        end

        # With no id, the noun GameObj shows for the hand wins over the
        # name's last word ('pint' stands in for the game's noun here).
        it 'drops the drink by the noun the hand shows when it shows no id' do
          heard << "You hear a distant but hearty chuckle as a pint of Grek's ale appears in your right hand!"
          $right_hand = "pint of Grek's ale"
          $hand_nouns = { "pint of Grek's ale" => 'pint' }

          actions.commune_truffenyi

          expect(DRC).to have_received(:bput).with('drop pint', any_args)
          expect(DRC).not_to have_received(:bput).with('drop ale', any_args)
        end

        # R-28's failure: player log, 2023-11-29, `drop ale` got
        # "What do you want to drop?" and the drink stayed in hand, unsaid.
        it 'says the drink is still in hand when the game refuses the drop' do
          heard << "You hear a distant but hearty chuckle as a pint of Grek's ale appears in your right hand!"
          $right_hand = "pint of Grek's ale"
          allow(DRC).to receive(:bput).with(/^drop /, any_args).and_return('What do you want to drop?')

          actions.commune_truffenyi

          expect(actions).to have_received(:say).with("couldn't drop a pint of Grek's ale; it is still in your right hand.")
        end

        it 'says nothing of the drink when the game drops it' do
          heard << "You hear a distant but hearty chuckle as a tankard of Gor'Tog bloodgrog appears in your left hand!"
          $right_hand = 'steel sword'
          $left_hand = "tankard of Gor'Tog bloodgrog"
          allow(DRC).to receive(:bput).with(/^drop /, any_args).and_return('You drop')

          actions.commune_truffenyi

          expect(DRC).to have_received(:bput).with('drop bloodgrog', any_args)
          expect(actions).not_to have_received(:say).with(/couldn't drop/)
        end
      end

      # With no id for the hand, the drink's noun comes from its name the way
      # lich-5 DRC.get_noun takes it. Player log, 2023-11-29
      # "...as a tankard of Gor'Tog bloodgrog appears in your right hand!";
      # `drop bloodgrog` got "You drop a tankard of Gor'Tog bloodgrog."
      # (19:22:09).
      it 'drops the drink by the noun of its name when the hand shows no id' do
        allow(DRC).to receive(:bput).and_return('')
        allow(actions).to receive(:say)
        heard << "You hear a distant but hearty chuckle as a tankard of Gor'Tog bloodgrog appears in your right hand!"

        actions.commune_truffenyi

        expect(DRC).to have_received(:bput).with('drop bloodgrog', any_args)
      end

      it 'does not commune when the game says both hands are full' do
        heard << 'Both your hands are full!'
        expect(actions.commune_truffenyi).to be(false)
        expect(DRC).not_to have_received(:bput).with('commune truffenyi', any_args)
      end

      # R-25: the drink flag was deleted only after a cast that returned.
      it 'deletes the drink flag when the cast raises' do
        allow(DRCA).to receive(:cast_spell).and_raise(RuntimeError, 'cast broke')

        expect { actions.commune_truffenyi }.to raise_error(RuntimeError, 'cast broke')

        expect(Flags.matchers).not_to have_key('theurgy-gg-drink')
      end

      it "does not take a drink named in other players' ESP, speech or whispers" do
        heard.concat(raw_player_lines('You hear a distant but hearty chuckle as a sword appears in your right hand!'))
        expect(actions.commune_truffenyi).to be(false)
        expect(DRC).not_to have_received(:bput).with('commune truffenyi', any_args)
        expect(DRC).not_to have_received(:bput).with('drop sword', any_args)
      end
    end

    # lich-5 matchtimeout joins its strings into /x/i and returns the first
    # line that matches. Here each wait gets player lines carrying the text
    # first, then the game line; the wait must end on the game line.
    describe 'waits for ritual messages' do
      let(:waited) { [] }

      before do
        allow(actions).to receive(:safe_walk_to).and_return(true)
        allow(actions).to receive(:pause)
      end

      it 'waits, with time limits, for the game line on the stairway, the sigil study and the relief' do
        allow(actions).to receive(:move).and_return(true)
        allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('You grasp hold of the silver candlestick and pull it back')
        allow(DRC).to receive(:bput).with('study wall', any_args).and_return('Turning your attention to the sigils')
        feed = {}
        ['Four beautifully detailed figures', 'as your understanding of the sigils gradually slips away.',
         'A low relief has been carefully carved'].each do |text|
          feed[text] = player_lines(text) + ["#{text} (game line)"]
        end
        limits = []
        allow(actions).to receive(:matchtimeout) do |seconds, *strings|
          limits << seconds
          regex = /#{strings.flatten.join('|')}/i
          waited << feed.values.flatten.find { |line| line =~ regex }
          waited.last
        end
        expect(actions.study_wall).to be(true)
        expect(waited).to eq(['Four beautifully detailed figures (game line)',
                              'as your understanding of the sigils gradually slips away. (game line)',
                              'A low relief has been carefully carved (game line)'])
        expect(limits).to eq([120, 300, 120])
      end

      # lich-5 matchtimeout: the same /x/i as waitfor, but it gives up
      # (false) after the seconds given. Where no log holds the line, the
      # game line here is the matched text, marked as such.
      def bounded_wait_through(text, game_line = "#{text} (game line)", seconds: TheurgyActions::RITUAL_LINE_TIMEOUT)
        feed = player_lines(text) + [game_line]
        allow(actions).to receive(:matchtimeout) do |limit, *strings|
          expect(limit).to eq(seconds)
          regex = /#{strings.flatten.join('|')}/i
          waited << feed.find { |line| line =~ regex }
          waited.last
        end
      end

      it 'waits, with a time limit, for the game line when a bead detaches' do
        allow(actions).to receive(:get_prayer_chain?).and_return(true)
        allow(actions).to receive(:count_prayer_beads).and_return(3)
        allow(actions).to receive(:replace_prayer_chain)
        allow(DRC).to receive(:bput).with('meditate my prayer chain', any_args).and_return('You clutch')
        bounded_wait_through('suddenly detaches from your prayer bead chain')
        expect(actions.meditate_bead).to be(true)
        expect(waited).to eq(['suddenly detaches from your prayer bead chain (game line)'])
      end

      it 'waits, with a time limit, for the game line after the bath' do
        allow(actions).to receive(:get_supply).and_return('#80001')
        allow(DRC).to receive(:bput).with(/^rub my/, any_args).and_return('You rub the ')
        bounded_wait_through('You wake up once more, blinking dazedly.', 'You wake up once more, blinking dazedly.', seconds: 300)
        actions.bathe
        expect(waited).to eq(['You wake up once more, blinking dazedly.'])
      end

      it 'waits, with a time limit, for the game line when cleaning the altar' do
        allow(actions).to receive(:holy_water?).and_return(true)
        # Player log, 2022-03-20, verbatim.
        allow(DRC).to receive(:bput).with('clean altar with holy water', any_args)
                                    .and_return('You begin to wash a black obsidian altar with your holy water.')
        bounded_wait_through('You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.',
                             'You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.',
                             seconds: 90)
        actions.clean_altar
        expect(waited).to eq(['You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.'])
      end

      it 'waits, with a time limit, for the game line when invoking the parchment' do
        allow(DRCI).to receive(:inside?).and_return(true)
        bounded_wait_through('You conclude')
        actions.embarass_myself
        expect(waited).to eq(['You conclude (game line)'])
      end
    end

    describe 'item replies' do
      def sent
        Array.new(sent_messages.size) { sent_messages.pop }
      end

      # Each command gets a player line first, then the game's reply.
      def replies(map)
        allow(DRC).to receive(:bput) do |command, *patterns|
          player, game = map.fetch(command)
          game_reply([player, game].compact, patterns)
        end
      end

      it 'keeps the prayer chain the game handed over when a player says "What were you referring to?"' do
        replies('get prayer chain' => ['Mallory says, "What were you referring to?"', 'You get a prayer chain from inside your bag.'])
        expect(actions.get_prayer_chain?).to be(true)
        expect(sent).not_to include('remove my prayer chain')
      end

      it 'removes the worn chain on the game reply' do
        replies('get prayer chain' => [nil, 'The prayer chain is already in your inventory.'])
        expect(actions.get_prayer_chain?).to be(true)
        expect(sent).to include('remove my prayer chain')
      end

      it "does not remove the chain when a player whispers 'already in your inventory'" do
        replies('get prayer chain' => ['Mallory whispers, "it is already in your inventory"', 'You get a prayer chain from inside your bag.'])
        actions.get_prayer_chain?
        expect(sent).not_to include('remove my prayer chain')
      end

      it 'does not pray with a badge it did not get when a player thinks "You get"' do
        replies('remove pilgrim badge' => [nil, 'Remove what?'],
                'get my pilgrim badge' => ['[General][Mallory] "You get used to it."', 'What were you referring to?'])
        expect(actions.pray_badge).to be(false)
        expect(sent).not_to include('pray pilgrim badge')
      end

      it 'prays with the badge the game handed over' do
        replies('remove pilgrim badge' => [nil, 'Remove what?'],
                'get my pilgrim badge' => [nil, 'You get a pilgrim badge from inside your bag.'])
        allow(actions).to receive(:waitrt?)
        expect(actions.pray_badge).to be(true)
        expect(sent).to include('pray pilgrim badge')
      end

      it 'ends the incense waits on the game replies, not on player speech' do
        allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
        allow(actions).to receive(:pause)
        allow(DRCI).to receive(:exists?).and_return(false)
        seen = {}
        allow(DRC).to receive(:bput) do |command, *patterns|
          seen[command] = patterns
          # The lighter got by name counts by the hand (flint_lighter is
          # "flint" here).
          if command == 'get my flint'
            $right_hand = 'black flint'
            $hand_ids = { 'black flint' => '80006' }
            $hand_nouns = { 'black flint' => 'flint' }
          end
          command.start_with?('light') ? 'You strike a piece of black flint against a steel pasabas, causing a shower of sparks over the burnt incense which smolders, then bursts into flames.' : 'You get'
        end
        actions.incense
        # The pick-up off the ground goes through DRCI.get_item?, which
        # checks the hand, not the reply.
        game = { 'get my flint'               => 'You get a piece of black flint from inside your bag.',
                 'lower my incense to ground' => 'You lower some incense to the ground.' }
        game.each do |command, reply|
          expect(game_reply([reply], seen.fetch(command))).not_to eq(''), command
          player_lines('you get the idea, you lower it and you put it back').each do |line|
            expect(game_reply([line], seen.fetch(command))).to eq(''), "#{command}: #{line}"
          end
        end
      end
    end

    # R-26: the remaining replies theurgy waits on with DRC.bput only end the
    # wait on the game's own line. Each game line is verbatim from the logs
    # and each starts the line wherever it is logged, unless noted.
    # Another player saying, thinking or whispering the same words must not
    # end the wait.
    describe 'more replies anchored to the game line' do
      # DRC.bput answers each command once with its lines, picked as lich-5
      # picks the reply, and keeps the patterns each command was sent with
      # (bput's options Hash dropped).
      def record_patterns(lines_for)
        left = lines_for.dup
        seen = {}
        allow(DRC).to receive(:bput) do |command, *patterns|
          seen[command] = patterns.grep_v(Hash)
          game_reply(Array(left.delete(command)), seen[command])
        end
        seen
      end

      # The game line ends the wait with +text+; the same line in another
      # player's ESP, speech or whisper does not.
      def expect_game_line_only(patterns, game_line, text)
        expect(game_reply([game_line], patterns)).to eq(text)
        player_lines(game_line).each { |line| expect(game_reply([line], patterns)).to eq(''), line }
      end

      before do
        allow(actions).to receive(:pause)
        allow(actions).to receive(:waitrt?)
        allow(actions).to receive(:say)
        allow(actions).to receive(:walked_to?).and_return(true)
        allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
        allow(DRC).to receive(:fix_standing)
      end

      # FAVOR: player log, 2025-12-08 (in the game logs, every such
      # line is at the start); also a 2023 player log.
      it "reads the last favor off the game's line, not a player's" do
        actions.instance_variable_set(:@immortal_to_aspect, { 'Kuniyo' => 'ox', 'Meraud' => 'raven' })
        seen = record_patterns('favor' => ['Mallory says, "Your most recent favor was granted by Meraud."',
                                           'Your most recent favor was granted by Kuniyo.'])

        expect(actions.last_favor_aspect).to eq('ox')

        expect_game_line_only(seen['favor'], 'You are not currently favored by the gods!', 'You are not currently favored')
      end

      # REMOVE/WEAR PILGRIM BADGE: 2022-01-04 mat run 21:44:36 and 21:44:46;
      # "Remove what?" 2026-12-29 14:54:07; "You are already wearing that."
      # (game logs from the run days, all at the start).
      it 'removes and wears the badge on the game lines only' do
        seen = record_patterns('remove pilgrim badge' => "You take off a pilgrim's badge.",
                               'wear pilgrim badge'   => "You put on a pilgrim's badge.")

        expect(actions.pray_badge).to be(true)

        expect_game_line_only(seen['remove pilgrim badge'], "You take off a pilgrim's badge.", 'You take off')
        expect_game_line_only(seen['remove pilgrim badge'], 'Remove what?', 'Remove what')
        expect_game_line_only(seen['wear pilgrim badge'], "You put on a pilgrim's badge.", 'You put on a')
        expect_game_line_only(seen['wear pilgrim badge'], 'You are already wearing that.', 'You are already')
      end

      # COMMUNE answers: Eluned (player log, 2023-11-29) and Tamsine the
      # 2022-01-04 mat run 21:46:14; Truffenyi in a player log, 2025-12-08;
      # Kertigen in the run days' logs.
      {
        eluned: ['You grind some dirt in your fist',
                 'You grind some dirt in your fist, allowing the particles to slowly trickle out over your chalice.  ' \
                 'The grains seem to melt into water, which pours into your chalice.'],
        tamsine: ['You feel warmth spread throughout your body',
                  'You feel warmth spread throughout your body, making the very ends of your hair tingle.  ' \
                  'A vibrant blue nimbus encloses you before fading away.'],
        truffenyi: ['The power of Truffenyi has answered your prayer', 'The power of Truffenyi has answered your prayer.'],
        kertigen: ['The thick smell of ozone fills your nostrils',
                   'The thick smell of ozone fills your nostrils as the air around you crackles and pops for a moment.']
      }.each do |name, (answer, game_line)|
        it "counts #{name.to_s.capitalize}'s answer only on the game line" do
          seen = record_patterns("commune #{name}" => [player_lines(game_line).first, game_line])

          expect(actions.communed?(name, answer)).to be(true)

          expect_game_line_only(seen["commune #{name}"], game_line, answer)
        end
      end

      # DROP DIRT: 2022-01-04 mat run 21:46:11. "But you aren't holding
      # that." (game logs, 2023, all at the start; an ESP line in the
      # same year quotes it).
      it 'drops the leftover dirt on the game lines only' do
        allow(DRC).to receive(:forage?).and_return(true)
        allow(actions).to receive(:communed?).and_return(true)
        $left_hand = 'dirt'
        seen = record_patterns('drop dirt' => 'You drop some dirt.')
        actions.instance_variable_set(:@data, { 'dirt_foraging' => { 'id' => 3 } })
        actions.instance_variable_set(:@water_holder, nil)

        actions.commune_eluned

        expect_game_line_only(seen['drop dirt'], 'You drop some dirt.', 'You drop some')
        expect_game_line_only(seen['drop dirt'], "But you aren't holding that.", "But you aren't holding")
        expect_game_line_only(seen['drop dirt'], 'What were you referring to?', 'What were you referring')
      end

      # DROP <drink>: player log, 2023-11-29, and, for a drop the
      # game refuses, 19:20:44 ("What do you want to drop?"), which no
      # pattern matched before, so the bput waited out its timeout.
      it 'drops the drink on the game lines only, and stops waiting when the game refuses the drop' do
        DRSpells._set_known_spells({ "Glythtide's Gift" => true })
        allow(DRCI).to receive(:inside?).and_return(false)
        allow(actions).to receive(:with_research_paused) do
          "You hear a distant but hearty chuckle as a tankard of Gor'Tog bloodgrog appears in your right hand!"
            .match(/hearty chuckle as (?<drink>.+?) appears in your (?<hand>right|left) hand!/)
        end
        allow(actions).to receive(:communed?).and_return(false)
        allow(DRCI).to receive(:stow_hands)
        $right_hand = "tankard of Gor'Tog bloodgrog"
        seen = record_patterns({})

        actions.commune_truffenyi

        expect_game_line_only(seen['drop bloodgrog'], "You drop a tankard of Gor'Tog bloodgrog.", 'You drop')
        expect_game_line_only(seen['drop bloodgrog'], 'What do you want to drop?', 'What do you want to drop?')
        expect_game_line_only(seen['drop bloodgrog'], 'What were you referring to?', 'What were you referring')
        expect_game_line_only(seen['drop bloodgrog'], "But you aren't holding that.", "But you aren't holding")
      end

      # COMBINE: "You must be holding both substances to combine them.  For
      # more information, see HELP VERB COMBINE." (logged); "You
      # combine the stacks of lumber together." (player log, 2022-01-04;
      # every logged "You combine" game line starts the line,
      # none for incense).
      it "reads COMBINE's replies only off the game line" do
        allow(actions).to receive(:fetch_stack).and_return('#80001')
        allow(actions).to receive(:hands_full?).and_return(true)
        allow(actions).to receive(:put_back).and_return(true)
        seen = record_patterns({})

        actions.stow_bought({ name: 'incense', stackable: true }, '#80002')

        expect_game_line_only(seen['combine incense with incense'],
                              'You must be holding both substances to combine them.  For more information, see HELP VERB COMBINE.',
                              'You must be holding both substances to combine them.')
        expect_game_line_only(seen['combine incense with incense'], 'You combine the stacks of lumber together.', 'You combine')
      end

      # FILL: "You fill your chalice with some water." and "There is no more
      # room in the chalice for some water." (game logs, 2023, all
      # at the start).
      it 'fills the water holder on the game lines only' do
        actions.instance_variable_set(:@data, { 'holy_water' => { 'id' => 4, 'noun' => 'basin' } })
        allow(actions).to receive(:water_holder_set?).and_return(true)
        allow(actions).to receive(:get_water_holder).and_return('#80003')
        allow(actions).to receive(:put_water_holder)
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRCI).to receive(:stow_hands)
        seen = record_patterns({})

        actions.refill_holy_water

        command = 'fill chalice with water from basin'
        expect_game_line_only(seen[command], 'You fill your chalice with some water.', 'You fill')
        expect_game_line_only(seen[command], 'There is no more room in the chalice for some water.', 'There is no more room')
      end

      # ORDER 10 / GET WINE ON BAR: 2022-01-04 mat run 21:46:01-02.
      it 'buys the Shard wine on the game lines only' do
        seen = record_patterns({})

        actions.buy_wine_shard

        expect_game_line_only(seen['order 10'], 'The publican places a flute of silver wine on the bar.  You pay him 35 dokoras for it.',
                              'The publican places a flute')
        expect_game_line_only(seen['get wine on bar'], 'You get a flute of silver wine from atop a bar.', 'You get a flute')
        expect_game_line_only(seen['get wine on bar'], 'What were you referring to?', 'What were you referring')
      end

      # READ PLACARD: "The placard reads..." (game logs, 2023, all at the
      # start).
      it 'reads the parchment placard on the game line only' do
        seen = record_patterns({})

        actions.buy_parchment

        expect_game_line_only(seen['read placard'], 'The placard reads...', 'The placard reads')
      end

      # PULL CANDLE / STUDY WALL: the logged runs; research
      # in progress: "Are you sure you want to do that?  You'll interrupt
      # your research!" (the phrase follows other text, so only a
      # quote before it is refused).
      it 'pulls the candle and studies the wall on the game lines only' do
        allow(actions).to receive(:moved?).and_return(true)
        allow(actions).to receive(:arrived?).and_return(true)
        allow(actions).to receive(:game_line_within_timeout).and_return(true)
        allow(actions).to receive(:move)
        allow(actions).to receive(:echo)
        seen = record_patterns('pull candle' => 'You grasp hold of the silver candlestick and pull it back, and hear a faint *click* nearby.')

        actions.study_wall

        expect_game_line_only(seen['pull candle'], 'You grasp hold of the silver candlestick and pull it back, and hear a faint *click* nearby.',
                              'You grasp hold of the silver candlestick and pull it back')
        expect_game_line_only(seen['study wall'], 'Turning your attention to the sigils etched into the surface of the wall, ' \
                                                  'you meditate on their curves and form without attempting to force the meaning from them.',
                              'Turning your attention to the sigils')
        expect_game_line_only(seen['study wall'], "Are you sure you want to do that?  You'll interrupt your research!", 'interrupt your research')
      end

      # MEDITATE at the refectory: the logged runs.
      it 'meditates at the refectory on the game line only' do
        seen = record_patterns({})

        actions.refectory

        expect_game_line_only(seen['meditate'], 'You bow your head and contemplate your day, the hours before you and those behind, ' \
                                                'and ready yourself for what lies ahead.',
                              'You bow your head and contemplate')
      end

      # WEAR <chain>: "You are already wearing that." (player log, 2026-03-02
      # 19:45:33) and "Wear what?" (logged, all at the start).
      # No log holds WEAR's line for a prayer chain; "You attach" starts
      # every WEAR line logged, as here.
      it 'wears the prayer chain again on the game lines only' do
        actions.instance_variable_set(:@worn_chain, true)
        seen = record_patterns({})

        actions.replace_prayer_chain

        expect_game_line_only(seen['wear prayer chain'], 'You are already wearing that.', 'You are already wearing that')
        expect_game_line_only(seen['wear prayer chain'], 'Wear what?', 'Wear what?')
        expect_game_line_only(seen['wear prayer chain'], 'You attach a lumpy bundle to your belt.', 'You attach')
      end

      # CLEAN ALTAR: "You begin to wash a black obsidian altar with your holy
      # water." (player log, 2022-03-20), "You begin to wash a living wood
      # altar with your holy water." (most logged washes).
      it "reads CLEAN ALTAR's start line off the game line only" do
        allow(actions).to receive(:holy_water_ready?).and_return(true)
        allow(actions).to receive(:with_water_holder) { |_step, &block| block.call }
        allow(actions).to receive(:game_line_within_timeout).and_return(true)
        seen = record_patterns({})

        actions.clean_altar

        ['You begin to wash a black obsidian altar with your holy water.',
         'You begin to wash a living wood altar with your holy water.'].each do |line|
          expect_game_line_only(seen['clean altar with holy water'], line, line)
        end
        expect(game_reply(['Roundtime: 10 sec.'], seen['clean altar with holy water'])).to eq('')
      end

      # KNEEL / KISS at the altar: "You kneel down upon the ground."
      # (2026-12-29 14:54:32), "Subservient type, eh?  (You are already
      # kneeling.)" (player log, 2026-03-02), "You kneel." (sitting, player log,
      # 2026-12-09); "You bend forward to kiss"
      # starts every KISS line logged (all on a mat, as
      # a player log, 2023-11-29, here); at the altar the devotion
      # line has the same words and the social kiss is "You kiss a carved
      # wooden altar!" (player log, 2026-12-30, Shard altar 8178).
      it 'kneels and kisses at the altar on the game lines only' do
        actions.instance_variable_set(:@prayer_mat, nil)
        seen = record_patterns('kneel' => ['You kneel down upon the ground.'])

        actions.kiss_altar

        expect_game_line_only(seen['kneel'], 'You kneel down upon the ground.', 'You kneel down')
        expect_game_line_only(seen['kneel'], 'Subservient type, eh?  (You are already kneeling.)', 'Subservient type')
        expect_game_line_only(seen['kneel'], 'You kneel.', 'You kneel.')
        devotion = 'You bend forward to kiss a rainbow silk prayer tapestry appliqued with a dizzying ' \
                   'myriad of fabrics and colors, a gesture of your humble devotions to the gods.'
        expect_game_line_only(seen['kiss altar'], devotion, devotion)
        expect_game_line_only(seen['kiss altar'], 'You kiss a carved wooden altar!', 'You kiss a carved wooden altar!')
      end

      # DANCE: "Your dance reaches its conclusion flawlessly, ..." (2022-01-04
      # mat run), "Your dance reaches its conclusion at last, a flawless
      # performance to those on high." (player log, 2022-03-20),
      # "In YOUR condition?  You must be joking." (game logs, 2023), "You
      # begin to dance, ..." and "Your actions grow in intensity as you
      # dance, ..." (2022-01-04 mat run).
      {
        'Your dance reaches its conclusion flawlessly, finishing with a graceful flourish and a triumphant smile on your face.' => 'Your dance reaches its conclusion',
        'In YOUR condition?  You must be joking.'                                                                               => 'In YOUR condition'
      }.each do |game_line, text|
        it "ends the dance on '#{game_line[0, 40]}...' from the game only" do
          actions.instance_variable_set(:@prayer_mat, 'prayer mat')
          seen = record_patterns('dance prayer mat' => game_line)

          expect(actions.dance).to be(true)

          expect_game_line_only(seen['dance prayer mat'], game_line, text)
        end
      end

      it 'ends the dance on the flawless performance line, which follows other text' do
        game_line = 'Your dance reaches its conclusion at last, a flawless performance to those on high.'
        actions.instance_variable_set(:@prayer_mat, 'prayer mat')
        seen = record_patterns('dance prayer mat' => game_line)

        expect(actions.dance).to be(true)

        player_lines(game_line).each { |line| expect(game_reply([line], seen['dance prayer mat'])).to eq(''), line }
      end

      it 'dances on after the game says the dance goes on, not after a player says so' do
        actions.instance_variable_set(:@prayer_mat, 'prayer mat')
        seen = record_patterns('dance prayer mat' => [player_lines('Your dance reaches its conclusion').first,
                                                      'You begin to dance, your eyes shut tightly and your head thrown back...'])

        expect(actions.dance).to be(false)

        expect_game_line_only(seen['dance prayer mat'], 'Your actions grow in intensity as you dance, seeking to gain the attention of your deity.',
                              'Your actions grow')
        expect_game_line_only(seen['dance prayer mat'], 'You begin to dance, your eyes shut tightly and your head thrown back...',
                              'You begin to dance')
      end

      # GATHER SEED where seeds can't be gathered now: "This is not a good
      # time to do this." (player logs, 2023-11-29 and
      # 2025-12-08 15:33:10) and "This is not a good place for that."
      # (player log, 2022-03-20).
      it "takes GATHER's refusal only from the game line" do
        expect_game_line_only(described_class::GATHER_REPLIES, 'This is not a good time to do this.', 'This is not a good')
      end
    end
  end

  describe '#sirese_seed invasion check' do
    let(:ignored_npcs) { %w[cat leopard] }
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: ignored_npcs))
        a.instance_variable_set(:@data, { 'gather_sirese' => { 'id' => 1 }, 'plant_sirese' => { 'id' => 2 } })
        a.instance_variable_set(:@water_holder, 'chalice')
        a.instance_variable_set(:@theurgy_supply_container, 'bag')
      end
    end

    before do
      allow(actions).to receive(:holy_water?).and_return(true)
      allow(actions).to receive(:safe_walk_to).and_return(true)
      # Each command gets its line from the 2022-01-04 mat run (21:44:25-34);
      # bput gives the matched text.
      lines = { 'gather seed'              => 'You find a tiny sirese seed and carefully collect it.',
                'plant seed'               => 'You carefully dig a hole and cover your seed gently.',
                'sprinkle chalice on room' => 'You sprinkle some holy water over the spot where the seed is planted.' }
      allow(DRC).to receive(:bput) do |command, *patterns|
        line = lines.fetch(command, '')
        patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)&.[](0) || ''
      end
    end

    # An unexpected exit must fail the example, not end the whole run.
    def gathers_seed
      result = nil
      expect { result = actions.sirese_seed }.not_to raise_error
      expect(result).to be(true)
      expect(DRC).to have_received(:bput).with('gather seed', any_args)
    end

    def aborts_on_invasion
      expect { actions.sirese_seed }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:bput).with('gather seed', any_args)
    end

    it 'gathers in an empty room' do
      DRRoom.npcs = []
      gathers_seed
    end

    it 'gathers when two creatures share an ignored noun' do
      DRRoom.npcs = %w[cat cat]
      gathers_seed
    end

    it 'aborts when an unignored creature shares the room with duplicate ignored ones' do
      DRRoom.npcs = %w[cat cat moradu]
      aborts_on_invasion
    end

    # Which creatures a full-name entry names is DRRoom.unignored_npcs's rule
    # (lich-5, tested there); these stub it and check the check passes the
    # configured list through and acts on what comes back.
    context 'with a full-name ignore entry' do
      let(:ignored_npcs) { ['spectral white leopard'] }

      it 'gathers when DRRoom.unignored_npcs drops the only creature, the named pet' do
        DRRoom.npcs = ['leopard']
        allow(DRRoom).to receive(:unignored_npcs).and_return([])
        gathers_seed
        expect(DRRoom).to have_received(:unignored_npcs).with(['spectral white leopard'])
      end

      it 'aborts when DRRoom.unignored_npcs keeps a wild creature with the same noun' do
        DRRoom.npcs = %w[leopard leopard]
        allow(DRRoom).to receive(:unignored_npcs).with(['spectral white leopard']).and_return(['leopard'])
        aborts_on_invasion
      end
    end

    context 'when ignored_npcs is nil' do
      let(:ignored_npcs) { nil }

      it 'gathers in an empty room' do
        DRRoom.npcs = []
        gathers_seed
      end

      it 'aborts when any creature is present' do
        DRRoom.npcs = ['cat']
        aborts_on_invasion
      end
    end
  end

  # Each purchase pays as it is sent, so bput must send it once: with a
  # resend, a "...wait" or type-ahead line read in place of the reply would
  # buy and pay for a second one.
  describe 'paid purchases go out once' do
    let(:actions) { described_class.allocate }

    before do
      allow(DRC).to receive(:bput).and_return('')
      allow(actions).to receive(:fput)
      allow(actions).to receive(:pause)
    end

    {
      buy_taffelberries: 'order 14',
      buy_parchment: 'order 4 from monk',
      buy_wine_shard: 'order 10',
      buy_oil_hib: 'buy oil in chest'
    }.each do |method, command|
      it "#{method} sends '#{command}' with no_resend" do
        actions.send(method)
        expect(DRC).to have_received(:bput).with(command, hash_including('no_resend' => true), any_args).once
      end
    end

    # Player log, 2026-12-29 (log lines
    # of the run); the hand tag of the wine came before "You get a flute".
    # DRC.bput reads a String pattern as /pattern/i.
    it 'buy_wine_shard ends each wait on the replies the logs hold' do
      calls = []
      allow(DRC).to receive(:bput) do |*args|
        calls << args
        ''
      end

      actions.buy_wine_shard

      {
        'order 10'        => 'The publican places a flute of silver wine on the bar.  You pay him 35 Dokoras for it.',
        'get wine on bar' => 'You get a flute of silver wine from atop a bar.'
      }.each do |command, line|
        patterns = calls.find { |call| call.first == command }.drop(1).grep_v(Hash)
        expect(patterns).to include(satisfy { |pattern| line.match?(/#{pattern}/i) })
      end
    end

    it 'leaves the free commands around them resendable' do
      actions.buy_parchment
      expect(DRC).to have_received(:bput).with('read placard', '^The placard reads')
      expect(DRC).to have_received(:bput).with('unroll my parchment', 'You reverently unroll', 'I could not find', 'What were you referring to')
    end
  end

  # lich-5 DRCI.count_items_in_container rummages for the last word and then
  # counts " <item name>" followed by a non-word character, so the count name
  # must match the item's in-game description word for word. GET and PUT take
  # only one adjective, so they keep the short "golden parchment".
  describe 'counting the golden parchment' do
    let(:rummage_line) do
      'You rummage through a vruna oilcloth rugursora looking for something similar to "parchment" ' \
        'and see a pale golden prayer parchment.'
    end

    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new(tithe: false, theurgy_supply_levels: {}))
        # Crossing is the one town base-theurgy.yaml gives a parchment shop.
        a.instance_variable_set(:@hometown, 'Crossing')
        a.instance_variable_set(:@data, { 'parchment_shop' => { 'id' => 5735, 'price' => 6000, 'method' => 'buy_parchment' } })
        a.instance_variable_set(:@theurgy_supply_container, 'vruna rugursora')
      end
    end

    let(:parchment) do
      actions.all_rituals.find { |r| r[:method] == :embarass_myself }[:items].first
    end

    before do
      # Crossing plans study_wall from circle 30.
      DRStats.circle = 20
      allow(DRCI).to receive(:count_items_in_container) do |item, _container|
        rummage_line.scan(/ #{item}\W/).size
      end
    end

    it 'counts the pale golden prayer parchment already in the supply container' do
      expect(actions.count(parchment)).to eq(1)
    end

    it 'does not restock a parchment that is already on hand' do
      info = actions.collect_item_info([{ items: [parchment] }])
      expect(info[parchment[:name]]).to include(count: 1, restock: false)
    end

    it 'keeps one adjective in the name used for commands and supply settings' do
      expect(parchment[:name]).to eq('golden parchment')
    end

    it 'taps for, gets and puts away the parchment by its one-adjective name when the inventory feed does not answer' do
      allow(DRCI).to receive(:inside?).and_return(false)
      allow(DRCI).to receive(:inside?).with('golden parchment', 'vruna rugursora').and_return(true)
      allow(DRCI).to receive(:get_item?).and_return(true)
      allow(DRCI).to receive(:put_away_item?)
      allow(actions).to receive(:safe_walk_to).and_return(true)
      allow(actions).to receive(:fput)
      allow(actions).to receive(:matchtimeout).and_return('You conclude (game line)')
      actions.instance_variable_set(:@safe_room, 1)
      actions.embarass_myself
      expect(DRCI).to have_received(:get_item?).with('golden parchment', 'vruna rugursora')
      expect(DRCI).to have_received(:put_away_item?).with('golden parchment', 'vruna rugursora')
    end
  end

  # R-33 (Q-11): tithe.lic decides where and when to tithe (tithe_almsbox,
  # the town's almsbox, the cooldown), so theurgy plans the tithe step
  # whenever the tithe setting is on. Before, theurgy also wanted an almsbox
  # in the town data for its own idea of the hometown: 27 of the 30 towns in
  # the real base-town.yaml have none, so tithe_almsbox never tithed from
  # theurgy, and a Fang Cove hometown with no fang_cove_override_town never
  # planned it. tithe.lic reading fang_cove_override_town is layer 12's fix.
  describe 'planning the tithe ritual' do
    before do
      $test_data.town = YAML.unsafe_load_file(File.expand_path('../data/base-town.yaml', __dir__))
      DRStats.circle = 20
    end

    def planned_steps(settings, hometown)
      actions = described_class.allocate
      actions.instance_variable_set(:@settings, settings)
      actions.instance_variable_set(:@hometown, hometown)
      actions.instance_variable_set(:@data, {})
      actions.all_rituals.map { |r| r[:method] }
    end

    it 'plans tithe in Riverhaven, which has no almsbox in the town data' do
      settings = OpenStruct.new(tithe: true, hometown: 'Riverhaven')

      steps = planned_steps(settings, 'Riverhaven')

      expect(steps).to include(:tithe)
    end

    it 'plans tithe when tithe_almsbox names an almsbox the town data lacks' do
      settings = OpenStruct.new(tithe: true, tithe_almsbox: 8312, hometown: 'Riverhaven')

      steps = planned_steps(settings, 'Riverhaven')

      expect(steps).to include(:tithe)
    end

    it 'plans tithe for a Fang Cove hometown with no fang_cove_override_town, though Fang Cove has no almsbox' do
      settings = OpenStruct.new(tithe: true, hometown: 'Fang Cove')

      steps = planned_steps(settings, 'Fang Cove')

      expect(steps).to include(:tithe)
    end

    it 'plans tithe for a hometown the town data does not know, without reading the town data' do
      settings = OpenStruct.new(tithe: true, hometown: 'Nowhere')

      steps = planned_steps(settings, 'Nowhere')

      expect(steps).to include(:tithe)
      expect($data_called_with).not_to include('town')
    end

    it 'plans tithe first in Crossing, which has an almsbox' do
      settings = OpenStruct.new(tithe: true, hometown: 'Crossing')

      steps = planned_steps(settings, 'Crossing')

      expect(steps.first).to eq(:tithe)
    end

    it 'plans no tithe in Crossing when the tithe setting is off' do
      settings = OpenStruct.new(tithe: false, hometown: 'Crossing')

      steps = planned_steps(settings, 'Crossing')

      expect(steps).not_to include(:tithe)
    end

    it 'plans no tithe in Crossing when the tithe setting is unset' do
      settings = OpenStruct.new(hometown: 'Crossing')

      steps = planned_steps(settings, 'Crossing')

      expect(steps).not_to include(:tithe)
    end
  end

  # R-03: a step is dropped at startup only when one of its items is not on
  # hand (the startup count) and the hometown sells it nowhere. Before, the
  # check read :on_hand off the raw item hashes, where it has been nil since
  # 2017, so meditate_bead was dropped everywhere, embarass_myself outside
  # Crossing and Truffenyi without Glythtide's Gift outside Crossing, with
  # the item on hand and no message. Town data is the real base-theurgy.yaml.
  describe 'planning around missing items' do
    let(:settings) do
      OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", immortal_aspect: 'ox',
                     theurgy_blacklist: [], theurgy_whitelist: [], communes: [], theurgy_supply_levels: {}, tithe: false)
    end

    before do
      $test_data.theurgy = YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
      DRStats.circle = 20
      DRSpells._set_known_spells({ 'Bless' => true })
      allow(DRC).to receive(:message)
      allow(DRCI).to receive(:count_items).and_return(0)
      allow(DRCI).to receive(:count_items_in_container).and_return(0)
      allow(DRCI).to receive(:count_item_parts).and_return(0)
      allow(DRCI).to receive(:wearing?).and_return(false)
    end

    def planned_rituals(actions)
      actions.instance_variable_get(:@rituals).map { |r| r[:method] }
    end

    def planned_communes(actions)
      actions.instance_variable_get(:@communes).map { |c| c[:name] }
    end

    def incense_items(actions)
      actions.instance_variable_get(:@rituals).find { |r| r[:method] == :incense }[:items].map { |item| item[:name] }
    end

    # theurgy_lighter: the lighter replaces flint and the metal to strike it
    # on (player log, 2026-12-29: the lighter-lit incense taught
    # Theurgy 12/34 -> 18/34), so the incense ritual is planned, and its
    # supplies bought, without flint.
    it 'plans the incense ritual with incense alone when theurgy_lighter is set' do
      settings.theurgy_lighter = 'crocodile'

      actions = described_class.new(settings)

      expect(incense_items(actions)).to eq(%w[incense])
    end

    [nil, '', '  '].each do |blank|
      it "plans the incense ritual with incense and flint when theurgy_lighter is #{blank.inspect}" do
        settings.theurgy_lighter = blank

        actions = described_class.new(settings)

        expect(incense_items(actions)).to eq(%w[incense flint])
      end
    end

    # R-27: a blank theurgy_whitelist (YAML null) is no whitelist. Before,
    # `whitelist.empty?` on nil was nil in game (lich-5 nilclass.rb: nil
    # answers any method it lacks with nil), so the select ran, nil.include?
    # was nil for every ritual, and the plan kept none, silently: the run
    # only communed. These examples run under that NilClass behaviour, so
    # the parent shows the in-game symptom (no rituals), not a NoMethodError.
    describe 'a blank theurgy_whitelist or theurgy_blacklist' do
      shard_rituals = %i[pray_badge recite_prayer kiss_altar dance incense wine clean_anloral sirese_seed clean_altar]

      # lich-5 v5.27.0 lib/common/class_exts/nilclass.rb's method_missing,
      # for this example only.
      around do |example|
        with_lich_nil_patch { example.run }
      end

      it 'plans every ritual when theurgy_whitelist is left blank (YAML null)' do
        settings.water_holder = 'chalice'
        settings.theurgy_whitelist = nil

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to match_array(shard_rituals)
      end

      it 'plans every ritual when theurgy_whitelist is an empty string' do
        settings.water_holder = 'chalice'
        settings.theurgy_whitelist = ''

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to match_array(shard_rituals)
      end

      # Pins, not a fix: under Lich, nil.include? is nil, so the parent's
      # reject! dropped nothing either. Only outside Lich did it raise.
      it 'drops nothing when theurgy_blacklist is left blank (YAML null)' do
        settings.water_holder = 'chalice'
        settings.theurgy_blacklist = nil

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to match_array(shard_rituals)
      end

      it 'reads a whitelist given as one name, not a list, as a list of that name' do
        settings.theurgy_whitelist = 'pray_badge'

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to eq(%i[pray_badge])
      end
    end

    # A whitelist or blacklist written as one String of names: the parent
    # tested each ritual with String#include?, so every name in it counted.
    # Read as a list of that one String, it named nothing: the whitelist
    # kept no ritual and the blacklist dropped none.
    describe 'a theurgy_whitelist or theurgy_blacklist written as one string' do
      before { settings.water_holder = 'chalice' }

      ['pray_badge, sirese_seed', 'pray_badge sirese_seed', 'pray_badge,sirese_seed'].each do |whitelist|
        it "keeps both rituals for the whitelist #{whitelist.inspect}" do
          settings.theurgy_whitelist = whitelist

          actions = described_class.new(settings)

          expect(planned_rituals(actions)).to match_array(%i[pray_badge sirese_seed])
        end
      end

      it "drops both rituals for the blacklist 'wine, incense'" do
        settings.theurgy_blacklist = 'wine, incense'

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:wine, :incense)
        expect(planned_rituals(actions)).to include(:pray_badge, :dance)
      end
    end

    # A name that is no ritual (a typo) would keep, or drop, nothing for
    # it, silently. Each is said at startup.
    describe 'a ritual setting naming no ritual theurgy knows' do
      before { settings.water_holder = 'chalice' }

      it 'says the whitelist names an unknown ritual, and that it keeps none' do
        settings.theurgy_whitelist = %w[pray_badg]

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to eq([])
        expect(DRC).to have_received(:message).with(
          "Theurgy: theurgy_whitelist names pray_badg, which is no ritual theurgy knows; the rituals are #{described_class::RITUALS.join(', ')}."
        )
        expect(DRC).to have_received(:message).with(
          'Theurgy: theurgy_whitelist (pray_badg) keeps no ritual theurgy can do here, so no ritual runs.'
        )
      end

      it 'says the blacklist names an unknown ritual, and still drops the known one' do
        settings.theurgy_blacklist = %w[wine insense]

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:wine)
        expect(planned_rituals(actions)).to include(:incense)
        expect(DRC).to have_received(:message).with(
          "Theurgy: theurgy_blacklist names insense, which is no ritual theurgy knows; the rituals are #{described_class::RITUALS.join(', ')}."
        )
      end

      it 'says a whitelist of rituals not done here keeps none, without calling them unknown' do
        settings.theurgy_whitelist = %w[study_wall refectory]

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to eq([])
        expect(DRC).to have_received(:message)
          .with('Theurgy: theurgy_whitelist (study_wall, refectory) keeps no ritual theurgy can do here, so no ritual runs.')
        expect(DRC).not_to have_received(:message).with(/which is no ritual theurgy knows/)
      end

      it 'says nothing about rituals for a whitelist of known rituals done here' do
        settings.theurgy_whitelist = %w[pray_badge]

        described_class.new(settings)

        expect(DRC).not_to have_received(:message).with(/theurgy_whitelist|theurgy_blacklist/)
      end

      it 'knows every ritual all_rituals can plan' do
        source = File.read(File.expand_path('../theurgy.lic', __dir__))
        body = source[/^  def all_rituals\n(.*?)^  end\n/m, 1]

        expect(body.scan(/method: :(\w+)/).flatten.map(&:to_sym)).to match_array(described_class::RITUALS)
      end
    end

    it 'keeps meditate_bead when a prayer chain is carried, though no shop sells one' do
      allow(DRCI).to receive(:count_items).with('prayer chain').and_return(1)

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:meditate_bead)
    end

    it 'keeps meditate_bead when the inventory read shows a worn prayer chain' do
      worn = double('feed chain', id: '80011', long: 'a pale silver prayer bead chain', name: 'a pale silver prayer bead chain',
                                  noun: 'chain', relation: 'worn', parent_item: nil, container?: false, worn?: true, held?: false)
      snapshot = double('feed snapshot', all: [worn], worn: [worn])
      allow(snapshot).to receive(:[]) { |id| [worn].find { |item| item.id == id.to_s } }
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(snapshot)
      $worn_items = []

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:meditate_bead)
    end

    it 'drops meditate_bead and says why when no prayer chain is carried' do
      actions = described_class.new(settings)

      expect(planned_rituals(actions)).not_to include(:meditate_bead)
      expect(DRC).to have_received(:message).with(
        'Theurgy: skipping the meditate_bead ritual: you carry no prayer chain.'
      ).once
    end

    it 'keeps embarass_myself in Shard when the golden parchment is in the supply container' do
      allow(DRCI).to receive(:count_items_in_container).with('golden prayer parchment', "traveler's pack").and_return(1)

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:embarass_myself)
    end

    it 'drops embarass_myself in Shard and says why when there is no golden parchment' do
      actions = described_class.new(settings)

      expect(planned_rituals(actions)).not_to include(:embarass_myself)
      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the embarass_myself ritual: you have no golden parchment in your traveler's pack " \
        '(theurgy_supply_container), and base-theurgy.yaml names no golden parchment shop in Shard.'
      ).once
    end

    it 'keeps embarass_myself in Crossing with no parchment, as the parchment can be bought there' do
      settings.hometown = 'Crossing'

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:embarass_myself)
      expect(DRC).not_to have_received(:message).with(/embarass_myself/)
    end

    it 'keeps every ritual whose items can be bought, with no message, when none is on hand' do
      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:incense, :wine)
      expect(DRC).not_to have_received(:message).with(/skipping the (incense|wine) ritual/)
    end

    describe 'Truffenyi without Glythtide\'s Gift' do
      before do
        DRStats.circle = 61
        settings.communes = ['Truffenyi']
      end

      it 'keeps Truffenyi outside Crossing when taffelberries are in the supply container' do
        allow(DRCI).to receive(:count_items_in_container).with('taffelberries', "traveler's pack").and_return(2)

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:truffenyi])
      end

      it 'drops Truffenyi outside Crossing and says why when there are no taffelberries' do
        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([])
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Truffenyi commune: you have no taffelberries in your traveler's pack " \
          "(theurgy_supply_container), and base-theurgy.yaml names no taffelberries shop in Shard, and you don't know Glythtide's Gift."
        ).once
      end

      # The taffelberries only stand in for the spell: a caster needs none,
      # so Shard selling none drops nothing and nothing is bought.
      it "keeps Truffenyi outside Crossing, and counts no taffelberries, when Glythtide's Gift is known and none are on hand" do
        DRStats.circle = 70
        DRSpells._set_known_spells({ 'Bless' => true, "Glythtide's Gift" => true })

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:truffenyi])
        expect(actions.instance_variable_get(:@item_info)).not_to have_key('taffelberries')
        expect(DRC).not_to have_received(:message).with(/Truffenyi/)
      end
    end

    # Throne City's entry has no oil shop. The item gate runs first, so the
    # commune is named once, for its oil, with no TAP for holy oil.
    it 'drops Kertigen for its oil, sending no TAP for holy oil, when none is on hand and the town sells none' do
      settings.hometown = 'Throne City'
      settings.communes = ['Kertigen']
      DRSpells._set_known_spells({})
      allow(DRCI).to receive(:inside?).and_return(false)

      actions = described_class.new(settings)

      expect(planned_communes(actions)).to eq([])
      expect(DRCI).not_to have_received(:inside?)
      expect(DRC).to have_received(:message).with(/skipping the Kertigen commune/).once
      expect(DRC).to have_received(:message).with(
        "Theurgy: skipping the Kertigen commune: you have no oil in your traveler's pack " \
        '(theurgy_supply_container), and base-theurgy.yaml names no oil shop in Throne City.'
      )
    end

    # A hypothetical town (no real town sells incense but not flint): the
    # incense ritual is dropped for its flint, so its incense is not bought.
    it 'buys nothing for a ritual dropped for a missing item' do
      $test_data.theurgy['Testville'] = { 'altar' => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                          'holy_water' => { 'id' => 9, 'noun' => 'basin' } }
      settings.hometown = 'Testville'
      settings.immortal_aspect = nil
      DRSpells._set_known_spells({})
      allow(DRCT).to receive(:buy_item)
      allow(DRCM).to receive(:ensure_copper_on_hand)

      actions = described_class.new(settings)
      allow(actions).to receive(:holy_water?).and_return(true)
      actions.buy_supplies

      expect(planned_rituals(actions)).not_to include(:incense)
      expect(actions.instance_variable_get(:@item_info)).not_to have_key('incense')
      expect(DRCT).not_to have_received(:buy_item)
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
    end

    # No real step shares an item with another today; this guards the day
    # one does, as both the item and the spell gates drop supplies.
    it 'keeps the supplies a step still planned uses when another step that uses them is dropped' do
      actions = described_class.allocate
      actions.instance_variable_set(:@settings, settings)
      wine = { name: 'wine', shop: { 'id' => 4, 'price' => 10 } }
      actions.instance_variable_set(:@rituals, [{ method: :wine, items: [wine] }])
      actions.instance_variable_set(:@communes, [])
      actions.instance_variable_set(:@item_info, { 'wine' => { name: 'wine', count: 0, restock: true } })

      actions.drop_supplies_only_for([{ method: :hypothetical_pour, items: [wine] }])

      expect(actions.instance_variable_get(:@item_info)).to have_key('wine')
    end

    # R-13: 17 hometowns (e.g. Leth Deriel) have no entry in
    # base-theurgy.yaml. Before, @data was nil and the run planned silently
    # and, with no holy water, walked to a nil room.
    describe 'a hometown base-theurgy.yaml does not list' do
      before do
        settings.hometown = 'Leth Deriel'
        allow(DRCT).to receive(:walk_to)
      end

      it 'says the town has no theurgy data and plans only steps that need none' do
        settings.water_holder = 'chalice'
        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to eq(%i[pray_badge clean_anloral])
        expect(DRC).to have_received(:message).with(
          'Theurgy: base-theurgy.yaml has no theurgy data for Leth Deriel (hometown): ' \
          'skipping the steps that need its altar, shops, bath or holy water basin. ' \
          'Set theurgy_town to a town it lists to use that town for theurgy.'
        ).once
      end

      it 'names fang_cove_override_town when that setting chose the town' do
        settings.fang_cove_override_town = 'Hara\'jaal'

        described_class.new(settings)

        expect(DRC).to have_received(:message).with(
          "Theurgy: base-theurgy.yaml has no theurgy data for Hara'jaal (fang_cove_override_town): " \
          'skipping the steps that need its altar, shops, bath or holy water basin. ' \
          'Set theurgy_town to a town it lists to use that town for theurgy.'
        ).once
      end

      it 'names theurgy_town when that setting chose a town with no data, and suggests no other fix' do
        settings.theurgy_town = 'Leth Deriel'
        settings.fang_cove_override_town = 'Shard'

        described_class.new(settings)

        expect(DRC).to have_received(:message).with(
          'Theurgy: base-theurgy.yaml has no theurgy data for Leth Deriel (theurgy_town): ' \
          'skipping the steps that need its altar, shops, bath or holy water basin.'
        ).once
      end

      it 'uses theurgy_town before fang_cove_override_town and hometown' do
        settings.theurgy_town = 'Shard'
        settings.fang_cove_override_town = 'Leth Deriel'

        actions = described_class.new(settings)

        expect(actions.instance_variable_get(:@data)).to eq($test_data.theurgy['Shard'])
        expect(DRC).not_to have_received(:message).with(/no theurgy data/)
      end

      it 'does not walk to a holy water basin it has no room for, and says so' do
        settings.water_holder = 'chalice'
        actions = described_class.new(settings)
        allow(actions).to receive(:holy_water?).and_return(false)

        actions.buy_supplies

        expect(DRCT).not_to have_received(:walk_to)
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the steps that need holy water (clean_anloral): your chalice (water_holder) ' \
          'has no holy water, and base-theurgy.yaml names no holy water for Leth Deriel to refill it from.'
        )
      end

      it 'names an unset hometown as such, in the town line and in each skip line' do
        settings.hometown = nil
        settings.water_holder = 'chalice'

        actions = described_class.new(settings)
        allow(actions).to receive(:holy_water?).and_return(false)
        actions.buy_supplies

        expect(DRC).to have_received(:message).with(
          'Theurgy: base-theurgy.yaml has no theurgy data for an unset town (hometown): ' \
          'skipping the steps that need its altar, shops, bath or holy water basin. ' \
          'Set theurgy_town to a town it lists to use that town for theurgy.'
        ).once
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the embarass_myself ritual: you have no golden parchment in your traveler's pack " \
          '(theurgy_supply_container), and base-theurgy.yaml names no golden parchment shop in an unset town.'
        ).once
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the steps that need holy water (clean_anloral): your chalice (water_holder) ' \
          'has no holy water, and base-theurgy.yaml names no holy water for an unset town to refill it from.'
        )
      end
    end

    # water_holder is blank by default (profiles/base.yaml), and Aesry's
    # entry names no holy water: with no holder there is nothing to fill,
    # and the one holy water line is the skip at planning (R-07).
    it 'says nothing about refilling when no water_holder is set' do
      settings.hometown = 'Aesry'
      actions = described_class.new(settings)
      allow(actions).to receive(:buy_single_supply)
      allow(DRCM).to receive(:ensure_copper_on_hand)

      actions.buy_supplies

      expect(DRC).not_to have_received(:message).with(/refilling/)
      expect(DRC).to have_received(:message).with(/holy water/).once
    end

    # R-07: the holy water check (GET, TAP, PUT of the water_holder) ran
    # every run, whether or not a planned step used holy water; with no
    # water_holder the steps that need it failed silently each turn.
    describe 'holy water' do
      before do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRCT).to receive(:buy_item)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRC).to receive(:bput).and_return('')
        allow(DRCI).to receive(:inside?).and_return(false)
      end

      it 'skips the steps that need holy water, in one line, when water_holder is not set' do
        settings.communes = %w[Tamsine Eluned]

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:sirese_seed, :clean_altar, :clean_anloral)
        expect(planned_communes(actions)).to eq([:eluned])
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the steps that need holy water (sirese_seed, clean_altar, clean_anloral, Tamsine commune): ' \
          'water_holder is not set; set it to the container you carry holy water in.'
        ).once
      end

      it 'skips the steps that need holy water when water_holder is only spaces' do
        settings.water_holder = '   '

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:sirese_seed, :clean_altar, :clean_anloral)
        expect(DRC).to have_received(:message).with(/water_holder is not set/).once
      end

      it 'keeps the steps that need holy water when water_holder is set' do
        settings.water_holder = 'chalice'

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to include(:sirese_seed, :clean_altar, :clean_anloral)
        expect(DRC).not_to have_received(:message).with(/holy water/)
      end

      it 'does not check the water_holder when no planned step holds it' do
        settings.water_holder = 'chalice'
        settings.theurgy_whitelist = %w[pray_badge]
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(DRCI).not_to have_received(:get_item?).with('chalice', anything)
        expect(DRCI).not_to have_received(:inside?).with('holy water', anything)
      end

      it 'checks the water_holder and does not refill it when it holds holy water' do
        settings.water_holder = 'chalice'
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(DRCI).to have_received(:inside?).with('holy water', 'chalice')
        expect(DRCT).not_to have_received(:walk_to).with(8183)
      end

      it 'refills an empty water_holder at the town fountain' do
        settings.water_holder = 'chalice'
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(false)
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(DRCT).to have_received(:walk_to).with(8183)
        expect(DRC).to have_received(:bput).with('fill chalice with water from fountain', any_args)
      end

      it 'says why and neither taps nor refills when the water_holder cannot be got for the check' do
        settings.water_holder = 'chalice'
        allow(DRCI).to receive(:get_item?).with('chalice', anything).and_return(false)
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the holy water check: you have no chalice in your traveler's pack (theurgy_supply_container)."
        )
        expect(DRCI).not_to have_received(:inside?).with('holy water', anything)
        expect(DRCT).not_to have_received(:walk_to).with(8183)
      end

      it 'skips the steps that need holy water when the holder is empty and the town has none to refill it from' do
        settings.hometown = 'Aesry'
        settings.water_holder = 'chalice'
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(false)
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(planned_rituals(actions)).not_to include(:clean_altar, :clean_anloral)
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the steps that need holy water (clean_altar, clean_anloral): your chalice (water_holder) ' \
          'has no holy water, and base-theurgy.yaml names no holy water for Aesry to refill it from.'
        )
        expect(DRC).not_to have_received(:message).with(/refilling/)
      end

      # Eluned's commune makes the water itself, into the container held
      # with the dirt (Elanthipedia "Eluned's commune (1)": "You grind some
      # dirt in your fist, allowing the particles to slowly trickle out
      # over your oracle's amphora. The grains seem to melt into water,
      # which overflow from your amphora."). It needs the holder in hand,
      # not holy water in it, so an Eluned-only plan has no holy water to
      # check or refill.
      describe 'with Eluned the only planned step that holds the water_holder' do
        before do
          settings.water_holder = 'chalice'
          settings.theurgy_whitelist = %w[pray_badge]
          settings.communes = %w[Eluned]
        end

        it 'neither checks nor refills the empty holder, and says nothing about it, in a town with no holy water' do
          settings.hometown = 'Aesry'
          actions = described_class.new(settings)

          actions.buy_supplies

          expect(planned_communes(actions)).to eq([:eluned])
          expect(DRCI).not_to have_received(:get_item?)
          expect(DRCI).not_to have_received(:inside?).with('holy water', anything)
          expect(DRC).not_to have_received(:message).with(/refilling|holy water/)
        end

        it 'does not walk to the fountain to fill the holder in a town with holy water' do
          actions = described_class.new(settings)

          actions.buy_supplies

          expect(planned_communes(actions)).to eq([:eluned])
          expect(DRCI).not_to have_received(:inside?).with('holy water', anything)
          expect(DRCT).not_to have_received(:walk_to).with(8183)
          expect(DRC).not_to have_received(:bput).with('fill chalice with water from fountain', any_args)
        end

        it 'still checks the holder, and refills it, when a step that uses holy water is planned with Eluned' do
          settings.communes = %w[Eluned Tamsine]
          actions = described_class.new(settings)

          actions.buy_supplies

          expect(DRCI).to have_received(:inside?).with('holy water', 'chalice')
          expect(DRCT).to have_received(:walk_to).with(8183)
          expect(DRC).to have_received(:bput).with('fill chalice with water from fountain', any_args)
        end
      end

      it 'keeps the steps that need holy water in a town with none when the holder still holds some' do
        settings.hometown = 'Aesry'
        settings.water_holder = 'chalice'
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)
        actions = described_class.new(settings)

        actions.buy_supplies

        expect(planned_rituals(actions)).to include(:clean_altar, :clean_anloral)
        expect(DRC).not_to have_received(:message).with(/holy water/)
      end
    end

    # The incense ritual lights with flint at hand anywhere (at_hand?),
    # and gets it from the supply container only when there is none at hand.
    # Throne City sells incense and wine but no flint.
    describe 'flint in a town with no flint shop' do
      before do
        settings.hometown = 'Throne City'
        settings.theurgy_use_prayer_mat = true
        settings.prayer_mat = 'tapestry'
        settings.theurgy_prayer_mat_room = 1900
        allow(DRCI).to receive(:count_item_parts).with("incense in my traveler's pack").and_return(10)
      end

      it 'keeps the incense ritual when flint is carried outside the supply container' do
        allow(DRCI).to receive(:exists?).with('flint').and_return(true)

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to include(:incense)
        expect(DRC).not_to have_received(:message).with(/skipping the incense ritual/)
      end

      it 'drops the incense ritual and says where it looked when there is no flint anywhere' do
        allow(DRCI).to receive(:exists?).with('flint').and_return(false)

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:incense)
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the incense ritual: you have no flint at hand or in your traveler's pack " \
          '(theurgy_supply_container), and base-theurgy.yaml names no flint shop in Throne City.'
        ).once
      end

      it 'names both the incense and the flint in one line when neither is on hand' do
        allow(DRCI).to receive(:count_item_parts).with("incense in my traveler's pack").and_return(0)
        allow(DRCI).to receive(:exists?).with('flint').and_return(false)

        described_class.new(settings)

        expect(DRC).to have_received(:message).with(/skipping the incense ritual/).once
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the incense ritual: you have no incense in your traveler's pack " \
          '(theurgy_supply_container), and base-theurgy.yaml names no incense shop in Throne City; ' \
          "you have no flint at hand or in your traveler's pack " \
          '(theurgy_supply_container), and base-theurgy.yaml names no flint shop in Throne City.'
        )
      end
    end

    # R-35, Q-10 (user): theurgy_supply_levels restocks every item it names
    # that the hometown sells, whether or not a planned step uses it. Before,
    # only the items of the steps left after the blacklist, whitelist,
    # circle and town gates were counted, so blacklisting the wine ritual
    # stopped the wine stock profiles/base.yaml offers "for a prayermat in
    # combat". Shard's shops are the real base-theurgy.yaml's.
    describe 'theurgy_supply_levels' do
      def item_info(actions)
        actions.instance_variable_get(:@item_info)
      end

      it 'restocks the wine it names though the wine ritual is blacklisted' do
        settings.theurgy_blacklist = ['wine']
        settings.theurgy_supply_levels = { 'wine' => { 'min' => 2, 'target' => 3 } }

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:wine)
        expect(item_info(actions)['wine']).to include(
          count: 0, restock: true, target: 3,
          shop: { 'id' => 9753, 'price' => 35, 'needs_bless' => true, 'method' => 'buy_wine_shard' }
        )
      end

      it 'restocks the oil it names though no Kertigen commune is planned' do
        settings.communes = []
        settings.theurgy_supply_levels = { 'oil' => { 'min' => 1, 'target' => 10 } }

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([])
        expect(item_info(actions)['oil']).to include(stackable: true, parts: 5, count: 0, restock: true, target: 10)
      end

      # Shard sells herbs but has no bath, so no step uses them.
      it 'restocks an herb it names in a town with no bath' do
        settings.theurgy_supply_levels = { 'sage' => { 'min' => 1, 'target' => 2 } }

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:bathe)
        expect(item_info(actions)['sage']).to include(shop: { 'id' => 13_161, 'price' => 90 }, restock: true, target: 2)
      end

      it 'says it is not restocking an item the hometown sells nowhere' do
        settings.theurgy_supply_levels = { 'taffelberries' => { 'min' => 1, 'target' => 2 } }

        actions = described_class.new(settings)

        expect(item_info(actions)).not_to have_key('taffelberries')
        expect(DRC).to have_received(:message).with(
          'Theurgy: not restocking taffelberries (theurgy_supply_levels): base-theurgy.yaml names no taffelberries shop in Shard.'
        ).once
      end

      it "names theurgy's supplies when it names one theurgy doesn't buy" do
        settings.theurgy_supply_levels = { 'holy oil' => { 'min' => 1, 'target' => 2 } }

        actions = described_class.new(settings)

        expect(item_info(actions)).not_to have_key('holy oil')
        expect(DRC).to have_received(:message).with(
          'Theurgy: not restocking holy oil (theurgy_supply_levels): theurgy buys no supply by that name; ' \
          'its supplies are sage, lavender, incense, flint, wine, golden parchment, taffelberries and oil.'
        ).once
      end

      # profiles/base.yaml leaves the setting blank, which YAML reads as nil.
      # In Lich, NilClass#method_missing hid that; the plan no longer leans on it.
      it 'plans as with no supply levels when the setting is blank' do
        settings.theurgy_supply_levels = nil

        actions = described_class.new(settings)

        expect(item_info(actions)['wine']).to include(count: 0, restock: true, target: 1)
        expect(DRC).not_to have_received(:message).with(/ignoring theurgy_supply_levels/)
      end

      # A bare number ("wine: 3") is not a min and a target. It raised
      # TypeError before layer 06, then counted as unset with no word.
      it 'says once which entry it ignores, and the shape it wants, when an entry is not a min and a target' do
        settings.theurgy_supply_levels = { 'wine' => 3 }

        actions = described_class.new(settings)

        expect(item_info(actions)['wine']).to include(restock: true, target: 1)
        expect(DRC).to have_received(:message).with(
          "Theurgy: ignoring the wine entry of theurgy_supply_levels (3): it should look like {'min' => n, 'target' => n}; " \
          'wine counts as min 1, target 1.'
        ).once
      end

      # A quoted number ('3') compared with a count raised ArgumentError
      # while starting, and since layer 06 restocks every supply the setting
      # names, it did so for oil with no Kertigen planned too.
      it 'says which value it ignores, counts it as 1 and starts, when a min or target is quoted' do
        settings.theurgy_supply_levels = { 'oil' => { 'min' => '3', 'target' => '4' }, 'wine' => { 'min' => 2, 'target' => nil } }

        actions = nil
        expect { actions = described_class.new(settings) }.not_to raise_error

        expect(item_info(actions)['oil']).to include(restock: true, target: 1)
        expect(item_info(actions)['wine']).to include(restock: true, target: 1)
        expect(DRC).to have_received(:message).with(
          "Theurgy: ignoring the min of the oil entry of theurgy_supply_levels (\"3\"): it should be a whole number, written without quotes; oil counts as min 1."
        ).once
        expect(DRC).to have_received(:message).with(
          "Theurgy: ignoring the target of the oil entry of theurgy_supply_levels (\"4\"): it should be a whole number, written without quotes; oil counts as target 1."
        ).once
        expect(DRC).not_to have_received(:message).with(/the (min|target) of the wine entry/)
      end

      it 'says once that it ignores the whole setting, and the shape it wants, when it is not supplies by name' do
        settings.theurgy_supply_levels = ['wine']

        actions = described_class.new(settings)

        expect(item_info(actions)['wine']).to include(restock: true, target: 1)
        expect(DRC).to have_received(:message).with(
          'Theurgy: ignoring theurgy_supply_levels (["wine"]): it should name each supply with ' \
          "{'min' => n, 'target' => n}, e.g. wine: {'min' => 3, 'target' => 4}."
        ).once
      end
    end
  end

  # R-20: what a run plans from base-theurgy.yaml and the settings. Each
  # example names the town data it plans from.
  describe 'planning from the town data and the settings' do
    let(:settings) do
      OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", water_holder: 'chalice',
                     immortal_aspect: 'ox', theurgy_blacklist: [], theurgy_whitelist: [], communes: [],
                     theurgy_supply_levels: {}, tithe: false)
    end

    before do
      DRStats.circle = 20
      DRSpells._set_known_spells({ 'Bless' => true })
      allow(DRC).to receive(:message)
      allow(DRCI).to receive(:count_items).and_return(0)
      allow(DRCI).to receive(:count_items_in_container).and_return(0)
      allow(DRCI).to receive(:count_item_parts).and_return(0)
      allow(DRCI).to receive(:wearing?).and_return(false)
    end

    def planned_rituals(actions)
      actions.instance_variable_get(:@rituals).map { |r| r[:method] }
    end

    def planned_communes(actions)
      actions.instance_variable_get(:@communes).map { |c| c[:name] }
    end

    def supplies(actions)
      actions.instance_variable_get(:@item_info)
    end

    def real_theurgy_data
      YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
    end

    it 'plans no sirese_seed when the town names a gathering spot but no planting spot' do
      $test_data.theurgy = { 'Shard' => { 'gather_sirese' => { 'id' => 1 } }, 'immortal_to_aspect' => {} }

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).not_to include(:sirese_seed)
    end

    it 'plans no sirese_seed when the town names a planting spot but no gathering spot' do
      $test_data.theurgy = { 'Shard' => { 'plant_sirese' => { 'id' => 2 } }, 'immortal_to_aspect' => {} }

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).not_to include(:sirese_seed)
    end

    it 'plans sirese_seed when the town names both its gathering and its planting spot' do
      $test_data.theurgy = { 'Shard'              => { 'gather_sirese' => { 'id' => 1 }, 'plant_sirese' => { 'id' => 2 } },
                             'immortal_to_aspect' => {} }

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:sirese_seed)
    end

    it "counts and restocks the bath herbs base-theurgy.yaml names for the town (Ratha's chamomile and lavender)" do
      $test_data.theurgy = real_theurgy_data
      settings.hometown = 'Ratha'

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:bathe)
      expect(supplies(actions)['chamomile']).to include(shop: { 'id' => 13_108, 'price' => 80 }, restock: true)
      expect(supplies(actions)['lavender']).to include(shop: { 'id' => 13_108, 'price' => 80 }, restock: true)
    end

    it 'counts sage and lavender for the bath when the town names a bath but no herbs' do
      $test_data.theurgy = { 'Shard'              => { 'bath' => { 'id' => 5 }, 'herb_shop' => { 'id' => 6, 'price' => 50 } },
                             'immortal_to_aspect' => {} }

      actions = described_class.new(settings)

      expect(supplies(actions).keys).to include('sage', 'lavender')
      expect(supplies(actions)['sage']).to include(shop: { 'id' => 6, 'price' => 50 })
    end

    it 'plans the altar rituals, not the mat ones, when prayer_mat is set but theurgy_use_prayer_mat is off' do
      $test_data.theurgy = real_theurgy_data
      settings.prayer_mat = 'prayer tapestry'
      settings.theurgy_use_prayer_mat = false

      actions = described_class.new(settings)

      expect(planned_rituals(actions)).to include(:clean_altar, :recite_prayer)
      expect(DRC).not_to have_received(:message).with(/prayer mat/)
    end

    it 'plans no Truffenyi commune at circle 70 when the communes setting names only Tamsine' do
      $test_data.theurgy = real_theurgy_data
      DRStats.circle = 70
      DRSpells._set_known_spells({ 'Bless' => true, "Glythtide's Gift" => true })
      settings.communes = %w[Tamsine]

      actions = described_class.new(settings)

      expect(planned_communes(actions)).to eq([:tamsine])
    end

    # FAVOR's line: "Your most recent favor was granted by Urrem'tier."
    # (spec/theurgy_observability_spec.rb); base-theurgy.yaml gives
    # Urrem'tier the scorpion.
    it "looks at the anloral pin of the aspect base-theurgy.yaml's immortal_to_aspect gives the favor's god" do
      $test_data.theurgy = real_theurgy_data
      actions = described_class.new(settings)
      allow(DRC).to receive(:bput).and_return('')
      allow(DRC).to receive(:bput).with('favor', any_args).and_return("Your most recent favor was granted by Urrem'tier.")

      actions.clean_anloral

      expect(DRC).to have_received(:bput).with('look my scorpion pin', any_args)
    end
  end

  # meditate_bead and embarass_myself were dropped at startup from 2017
  # until layer 03 (R-03), and no log holds the replies they wait for (the
  # game logs were searched in full for MEDITATE MY PRAYER CHAIN, LOOK AT MY
  # CHAIN, INVOKE MY PARCHMENT and their expected lines). So every reply
  # they don't know, and every closing line that doesn't come, ends the
  # ritual with a message instead of hanging the run (R-05 for these two).
  describe 'revived rituals with unverified replies' do
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
        a.instance_variable_set(:@safe_room, 3)
        a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
      end
    end

    before do
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:fix_standing)
      allow(actions).to receive(:safe_walk_to).and_return(true)
      allow(actions).to receive(:fput)
      allow(actions).to receive(:waitrt?)
      allow(actions).to receive(:matchtimeout).and_return(false)
    end

    describe '#count_prayer_beads' do
      it 'counts no beads, without raising, when the chain has none' do
        allow(DRC).to receive(:bput).with('look at my chain', any_args).and_return('There are currently no beads on it.')

        expect(actions.count_prayer_beads).to eq(0)
      end

      it 'gives nil, without raising, when LOOK AT MY CHAIN gets neither known reply' do
        allow(DRC).to receive(:bput).with('look at my chain', any_args).and_return('')

        expect(actions.count_prayer_beads).to be_nil
      end
    end

    describe '#meditate_bead' do
      before do
        allow(actions).to receive(:get_prayer_chain?).and_return(true)
        allow(actions).to receive(:replace_prayer_chain)
      end

      it 'puts the chain back and says so when it has no beads, without walking' do
        allow(actions).to receive(:count_prayer_beads).and_return(0)

        expect(actions.meditate_bead).to be(false)

        expect(actions).to have_received(:replace_prayer_chain)
        expect(actions).not_to have_received(:safe_walk_to)
        expect(DRC).to have_received(:message).with('Theurgy: skipping the meditate_bead ritual: your prayer chain has no beads on it.')
      end

      it 'puts the chain back and says so when the look reply is unknown' do
        allow(actions).to receive(:count_prayer_beads).and_return(nil)

        expect(actions.meditate_bead).to be(false)

        expect(actions).to have_received(:replace_prayer_chain)
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the meditate_bead ritual: LOOK AT MY CHAIN got a reply theurgy doesn't know."
        )
      end

      describe 'at the altar' do
        before { allow(actions).to receive(:count_prayer_beads).and_return(3) }

        it 'kneels at the altar before it meditates on the chain' do
          sent = []
          allow(actions).to receive(:fput) { |command| sent << command }
          allow(DRC).to receive(:bput).with('meditate my prayer chain', any_args) { sent << 'meditate my prayer chain' and '' }

          actions.meditate_bead

          expect(sent).to eq(['kneel', 'meditate my prayer chain'])
        end

        it 'waits for no bead, stands and puts the chain back when MEDITATE gets a reply it does not know' do
          allow(DRC).to receive(:bput).with('meditate my prayer chain', any_args).and_return('')

          expect(actions.meditate_bead).to be(false)

          expect(actions).not_to have_received(:matchtimeout)
          expect(DRC).to have_received(:fix_standing)
          expect(actions).to have_received(:replace_prayer_chain)
          expect(DRC).to have_received(:message).with(
            "Theurgy: ending the meditate_bead ritual: MEDITATE MY PRAYER CHAIN got a reply theurgy doesn't know."
          )
        end

        it 'gives up after the time limit, stands and puts the chain back when no bead detaches' do
          allow(DRC).to receive(:bput).with('meditate my prayer chain', any_args).and_return('You clutch')

          expect(actions.meditate_bead).to be(false)

          expect(actions).to have_received(:matchtimeout)
            .with(TheurgyActions::RITUAL_LINE_TIMEOUT, '^[^"]*?suddenly detaches from your prayer bead chain')
          expect(DRC).to have_received(:fix_standing)
          expect(actions).to have_received(:replace_prayer_chain)
          expect(DRC).to have_received(:message).with(
            'Theurgy: ending the meditate_bead ritual: no bead detached from your prayer chain within 120 seconds.'
          )
        end
      end
    end

    describe '#embarass_myself' do
      before do
        allow(actions).to receive(:supply_ids).and_return(['80008'])
        allow(actions).to receive(:get_supply).and_return('#80008')
        allow(actions).to receive(:put_supply).and_return(true)
      end

      it 'gives up after the time limit, puts the parchment back and says so when the invoke does not conclude' do
        expect(actions.embarass_myself).to be(false)

        expect(actions).to have_received(:matchtimeout).with(TheurgyActions::RITUAL_LINE_TIMEOUT, '^[^"]*?You conclude')
        expect(actions).to have_received(:put_supply).with('#80008')
        expect(DRC).to have_received(:message).with(
          "Theurgy: ending the embarass_myself ritual: the parchment's invocation didn't conclude within 120 seconds."
        )
      end

      it 'puts the parchment back and says nothing when the invoke concludes' do
        allow(actions).to receive(:matchtimeout).and_return('You conclude (game line)')

        expect(actions.embarass_myself).to be(true)

        expect(actions).to have_received(:put_supply).with('#80008')
        expect(DRC).not_to have_received(:message)
      end
    end
  end

  # Theurgy only casts a spell the character knows (DRSpells.known_spells),
  # and says what it skipped. A character's 2026-12-29 14:54 run shows what
  # happened before: wine prepped Bless with
  # "You have no idea how to cast that spell." and poured anyway.
  describe 'known spells' do
    before do
      allow(DRC).to receive(:message)
    end

    describe 'planning' do
      let(:settings) do
        OpenStruct.new(hometown: 'Shard', theurgy_supply_container: 'pack', theurgy_blacklist: [],
                       theurgy_whitelist: [], communes: ['Kertigen'], theurgy_supply_levels: {}, tithe: false)
      end

      before do
        $test_data.theurgy = {
          # Shard's wine needs Bless (base-theurgy.yaml), as its oil does.
          'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                    'flint_shop' => { 'id' => 3, 'price' => 10 },
                                    'wine_shop'  => { 'id' => 4, 'price' => 10, 'needs_bless' => true },
                                    'oil_shop'   => { 'id' => 5, 'price' => 90, 'needs_bless' => true } },
          'immortal_to_aspect' => {}
        }
        DRStats.circle = 20
        # Every supply is on hand, so only the spell gate can drop a step.
        allow(DRCI).to receive(:count_items_in_container).and_return(1)
        allow(DRCI).to receive(:count_item_parts).and_return(5)
        allow(DRCI).to receive(:inside?).and_return(false)
      end

      def planned_rituals(actions)
        actions.instance_variable_get(:@rituals).map { |r| r[:method] }
      end

      def planned_communes(actions)
        actions.instance_variable_get(:@communes).map { |c| c[:name] }
      end

      it 'drops the wine ritual and says why when Bless is not a known spell' do
        DRSpells._set_known_spells({})

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).not_to include(:wine)
        expect(planned_rituals(actions)).to include(:kiss_altar, :incense)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the wine ritual: it needs Bless, which you don't know.")
      end

      # Crossing's wine shop (deep red wine) has no needs_bless in
      # base-theurgy.yaml: it pours as it is, so the ritual stays.
      it 'keeps the wine ritual without Bless where the wine shop sells wine that needs no blessing' do
        DRSpells._set_known_spells({})
        $test_data.theurgy['Shard']['wine_shop'].delete('needs_bless')

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to include(:wine)
        expect(DRC).not_to have_received(:message).with(/skipping the wine ritual/)
      end

      it 'keeps the wine ritual when Bless is a known spell' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions = described_class.new(settings)

        expect(planned_rituals(actions)).to include(:wine)
      end

      it 'drops Kertigen and says why when Bless is unknown and no holy oil is in the supply container' do
        DRSpells._set_known_spells({})
        allow(DRCI).to receive(:inside?).with('holy oil', 'pack').and_return(false)

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([])
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Kertigen commune: you have no holy oil in your pack (theurgy_supply_container), and you don't know Bless."
        )
      end

      it 'keeps Kertigen when Bless is unknown but holy oil is already in the supply container' do
        DRSpells._set_known_spells({})
        allow(DRCI).to receive(:inside?).with('holy oil', 'pack').and_return(true)

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:kertigen])
      end

      it 'keeps Kertigen without looking for holy oil when Bless is a known spell' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:kertigen])
        expect(DRCI).not_to have_received(:inside?).with('holy oil', anything)
      end

      it "marks Truffenyi's taffelberries as the stand-in for an unknown Glythtide's Gift" do
        DRSpells._set_known_spells({})
        DRStats.circle = 61
        settings.communes = ['Truffenyi']
        $test_data.theurgy['Shard']['taffelberry_shop'] = { 'id' => 6, 'price' => 10 }

        actions = described_class.new(settings)

        expect(actions.instance_variable_get(:@communes).first[:items])
          .to eq([{ name: 'taffelberries', shop: { 'id' => 6, 'price' => 10 }, without: "Glythtide's Gift" }])
      end

      # A step dropped for an unknown spell takes its supplies with it, so
      # theurgy never pays for oil it can't bless (base-theurgy.yaml's oil is
      # needs_bless at 22-1000 copper) or wine it won't pour. Items the
      # player names in theurgy_supply_levels are still stocked.
      describe 'supplies of dropped steps' do
        before do
          $test_data.theurgy['Shard']['oil_shop']['price'] = 1000
          allow(DRCI).to receive(:count_item_parts).with('oil in my pack').and_return(0)
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
          allow(DRCT).to receive(:walk_to).and_return(true)
          allow(DRCI).to receive(:get_item_safe).and_return(true)
          allow(DRCA).to receive(:cast_spell).and_return(true)
          allow(DRC).to receive(:bput).and_return('You combine')
          # As in the game, each purchase puts what was bought in hand (here
          # with a new id each time) and a PUT that works empties the hand.
          next_id = 90_001
          allow(DRCT).to receive(:buy_item) do |_room, name|
            $right_hand = "some #{name}"
            $hand_item_ids[:right] = [$right_hand, next_id.to_s]
            next_id += 1
          end
          allow(DRCI).to receive(:put_away_item?) do
            $right_hand = nil
            true
          end
        end

        def shop_ready(actions)
          allow(actions).to receive(:holy_water?).and_return(true)
          allow(actions).to receive(:complete_or_interrupt_research)
          allow(actions).to receive(:continue_research)
          actions
        end

        it 'buys no oil and draws no copper for it when Kertigen is dropped for unknown Bless' do
          DRSpells._set_known_spells({})

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(planned_communes(actions)).to eq([])
          expect(DRCM).not_to have_received(:ensure_copper_on_hand)
          expect(DRCT).not_to have_received(:buy_item).with(5, 'oil')
        end

        it 'buys no wine when the wine ritual is dropped for unknown Bless' do
          DRSpells._set_known_spells({})
          allow(DRCI).to receive(:count_items_in_container).with('wine', 'pack').and_return(0)

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCT).not_to have_received(:buy_item).with(4, 'wine')
        end

        it 'still buys oil the player names in theurgy_supply_levels, though Kertigen is dropped' do
          DRSpells._set_known_spells({})
          settings.theurgy_supply_levels = { 'oil' => { 'min' => 1, 'target' => 5 } }

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        end

        # buy_single_supply runs once per unit bought; the line is said once.
        it 'says once, not once per unit bought, that oil from theurgy_supply_levels is bought unblessed' do
          DRSpells._set_known_spells({})
          settings.theurgy_supply_levels = { 'oil' => { 'min' => 1, 'target' => 15 } }

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCT).to have_received(:buy_item).with(5, 'oil').exactly(3).times
          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).to have_received(:message).with("Theurgy: buying oil unblessed: it needs Bless, which you don't know.").once
        end

        # A minimum over the target (min 10, target 5) asks to restock with
        # nothing to buy, so there is nothing to say about Bless.
        it 'says nothing about Bless for a supply level that needs no purchase' do
          DRSpells._set_known_spells({})
          settings.theurgy_supply_levels = { 'oil' => { 'min' => 10, 'target' => 5 } }
          allow(DRCI).to receive(:count_item_parts).with('oil in my pack').and_return(5)

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCM).not_to have_received(:ensure_copper_on_hand)
          expect(DRC).not_to have_received(:message).with(/buying oil/)
        end

        it 'says nothing about buying unblessed when the copper cannot be got and nothing is bought' do
          DRSpells._set_known_spells({})
          settings.theurgy_supply_levels = { 'oil' => { 'min' => 1, 'target' => 5 } }
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCT).not_to have_received(:buy_item)
          expect(DRC).not_to have_received(:message).with(/unblessed/)
        end

        # Q-10 (user): without Bless, a needs_bless item is bought only when
        # theurgy_supply_levels asks for it. Here Kertigen stays planned on
        # holy oil a TAP finds, though the count finds no oil to restock from.
        it 'buys no needs_bless oil, and says why, when Bless is unknown and no supply level asks for it' do
          DRSpells._set_known_spells({})
          allow(DRCI).to receive(:inside?).with('holy oil', 'pack').and_return(true)

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(planned_communes(actions)).to eq([:kertigen])
          expect(DRCT).not_to have_received(:buy_item).with(5, 'oil')
          expect(DRC).to have_received(:message).with(
            "Theurgy: not buying oil: it needs Bless, which you don't know, and theurgy_supply_levels doesn't ask for it."
          ).once
          expect(DRC).not_to have_received(:message).with(/buying oil unblessed/)
        end

        it 'still buys oil for Kertigen when Bless is a known spell' do
          DRSpells._set_known_spells({ 'Bless' => true })

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCM).to have_received(:ensure_copper_on_hand).with(1300, settings, 'Shard')
          expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        end

        # theurgy_town lets theurgy use another town's shops while the
        # hometown (bank, debt, tannery) stays elsewhere, as favor_town does
        # for favor.lic; the copper is drawn at that town's bank.
        it "shops in theurgy_town, drawing copper at its bank, while the hometown stays elsewhere" do
          DRSpells._set_known_spells({ 'Bless' => true })
          settings.hometown = 'Leth Deriel'
          settings.theurgy_town = 'Shard'

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCM).to have_received(:ensure_copper_on_hand).with(1300, settings, 'Shard')
          expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        end
      end
    end

    describe '#wine' do
      # Shard's wine shop, as base-theurgy.yaml has it: its wine needs Bless.
      let(:town_data) { { 'wine_shop' => { 'id' => 9753, 'price' => 35, 'needs_bless' => true } } }
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@prayer_mat, 'prayer tapestry')
          a.instance_variable_set(:@data, town_data)
          a.instance_variable_set(:@hometown, 'Shard')
        end
      end

      before do
        allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('')
        # "You humbly kneel in the center of the prayer mat." (2022-01-04)
        allow(DRC).to receive(:bput).with('kneel prayer tapestry', any_args).and_return('You humbly kneel')
        # "You quietly pour some of the silver wine onto the prayer mat. ..." (2022-01-04)
        allow(DRC).to receive(:bput).with('pour wine on prayer tapestry', any_args).and_return('You quietly pour')
        allow(DRC).to receive(:fix_standing)
      end

      it 'does not prep Bless, pour or touch research, and says why, when Bless is not a known spell' do
        DRSpells._set_known_spells({ 'Minor Physical Protection' => true, "Glythtide's Gift" => true })
        # What lich-5 cast_spell returns after "You have no idea how to cast that spell."
        allow(DRCA).to receive(:cast_spell).and_return(nil)

        result = actions.wine

        expect(result).to be(false)
        expect(DRCA).not_to have_received(:cast_spell)
        expect(actions).not_to have_received(:complete_or_interrupt_research)
        expect(DRC).not_to have_received(:bput).with('pour wine on prayer tapestry', any_args)
        expect(DRCI).not_to have_received(:get_item?)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the wine ritual: it needs Bless, which you don't know.")
      end

      it 'blesses and pours the wine when Bless is a known spell' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(true)

        result = actions.wine

        expect(result).to be(true)
        expect(DRCA).to have_received(:cast_spell).with(hash_including('abbrev' => 'bless', 'cast' => 'cast my wine'), anything)
        expect(DRC).to have_received(:bput).with('pour wine on prayer tapestry', any_args)
      end

      # Unblessed wine on a prayer mat does nothing (59389b7c), and the pour
      # then waits 15 s on a reply it doesn't know.
      it 'does not pour, puts the wine away and returns false when a known Bless does not cast' do
        DRSpells._set_known_spells({ 'Bless' => true })
        # lich-5 cast_spell: nil when the prep fails, false when the cast does.
        allow(DRCA).to receive(:cast_spell).and_return(nil)

        result = actions.wine

        expect(result).to be(false)
        expect(DRC).not_to have_received(:bput).with('pour wine on prayer tapestry', any_args)
        expect(DRCI).to have_received(:put_away_item?).with('wine', "traveler's pack")
        expect(DRC).to have_received(:fix_standing).twice
        expect(DRC).to have_received(:message).with("Theurgy: Bless on the wine failed; not pouring it, it goes back in your traveler's pack.")
      end

      # Crossing's wine shop has no needs_bless (deep red wine, which pours
      # as it is): Bless is neither needed nor waited on.
      describe 'where the wine shop sells wine that needs no blessing' do
        let(:town_data) { { 'wine_shop' => { 'id' => 19_073, 'price' => 250, 'parts' => 5 } } }

        before { actions.instance_variable_set(:@hometown, 'Crossing') }

        it 'pours the wine without Bless when Bless is not a known spell' do
          DRSpells._set_known_spells({})
          allow(DRCA).to receive(:cast_spell)

          expect(actions.wine).to be(true)

          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).to have_received(:bput).with('pour wine on prayer tapestry', any_args)
          expect(DRC).not_to have_received(:message).with(/skipping the wine ritual/)
        end

        it 'still pours, and says so, when a known Bless does not cast' do
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCA).to receive(:cast_spell).and_return(nil)

          expect(actions.wine).to be(true)

          expect(DRC).to have_received(:bput).with('pour wine on prayer tapestry', any_args)
          expect(DRC).to have_received(:message).with(
            "Theurgy: Bless on the wine failed; pouring it anyway, as Crossing's wine shop sells wine that needs no blessing."
          )
        end

        it 'pours without Bless in a town with no wine shop, as before' do
          actions.instance_variable_set(:@data, {})
          DRSpells._set_known_spells({})

          expect(actions.wine).to be(true)

          expect(DRC).to have_received(:bput).with('pour wine on prayer tapestry', any_args)
        end
      end
    end

    describe '#buy_single_supply' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
        end
      end

      before do
        allow(DRCT).to receive(:buy_item)
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      # buy_into_hand blesses it once the hand shows it (#bless_bought).
      it 'buys the oil and casts nothing, even when its shop needs Bless and Bless is known' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions.buy_single_supply({ name: 'oil' }, { 'id' => 5, 'needs_bless' => true })

        expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        expect(DRCA).not_to have_received(:cast_spell)
      end

      it "buys by the shop's purchase method when it names one" do
        allow(actions).to receive(:buy_wine_shard)

        actions.buy_single_supply({ name: 'wine' }, { 'id' => 9753, 'method' => 'buy_wine_shard' })

        expect(actions).to have_received(:buy_wine_shard)
        expect(DRCT).not_to have_received(:buy_item)
      end
    end

    describe '#bless_bought' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
        end
      end
      let(:holy_oil_shop) { { 'id' => 5, 'needs_bless' => true } }

      before do
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      # buy_supplies says, once per item, that it is bought unblessed.
      it 'casts nothing, touches no research and says nothing when Bless is not a known spell' do
        DRSpells._set_known_spells({})

        actions.bless_bought({ name: 'oil' }, holy_oil_shop)

        expect(DRCA).not_to have_received(:cast_spell)
        expect(actions).not_to have_received(:complete_or_interrupt_research)
        expect(DRC).not_to have_received(:message)
      end

      it 'blesses the oil it bought, around research, when Bless is a known spell' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions.bless_bought({ name: 'oil' }, holy_oil_shop)

        expect(actions).to have_received(:complete_or_interrupt_research).ordered
        expect(DRCA).to have_received(:cast_spell).with(hash_including('abbrev' => 'bless', 'cast' => 'cast my oil'), anything).ordered
        expect(actions).to have_received(:continue_research).ordered
        expect(DRC).not_to have_received(:message)
      end

      it 'says the Bless failed when a known Bless does not cast on the bought oil' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(nil)

        actions.bless_bought({ name: 'oil' }, holy_oil_shop)

        expect(DRC).to have_received(:message).with('Theurgy: Bless on the oil you bought failed; it stays unblessed.')
      end

      it 'neither casts nor says anything for a shop item that needs no blessing' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions.bless_bought({ name: 'flint' }, { 'id' => 3 })

        expect(DRCA).not_to have_received(:cast_spell)
        expect(DRC).not_to have_received(:message)
      end
    end

    describe '#commune_kertigen' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, 'pack')
          a.instance_variable_set(:@communes, [])
        end
      end

      before do
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCI).to receive(:inside?).with('holy oil', 'pack').and_return(false)
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCA).to receive(:cast_spell)
      end

      it 'does not get oil or cast, and says why, when there is no holy oil and Bless is not a known spell' do
        DRSpells._set_known_spells({})

        result = actions.commune_kertigen

        expect(result).to be(false)
        expect(DRCI).to have_received(:inside?).with('holy oil', 'pack').twice
        expect(DRCI).not_to have_received(:get_item?)
        expect(DRCA).not_to have_received(:cast_spell)
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Kertigen commune: you have no holy oil in your pack (theurgy_supply_container), and you don't know Bless."
        )
      end

      it 'drops Kertigen for the run when it skips for unknown Bless, so the reason is said once' do
        DRSpells._set_known_spells({})
        actions.instance_variable_set(:@communes, [{ name: :kertigen }, { name: :tamsine }])

        actions.commune_kertigen

        expect(actions.instance_variable_get(:@communes)).to eq([{ name: :tamsine }])
      end

      # A TAP whose reply is lost reads as a miss; without Bless that miss
      # would drop Kertigen for the run.
      it 'taps again before dropping Kertigen, and uses the holy oil the second TAP finds' do
        DRSpells._set_known_spells({})
        allow(DRCI).to receive(:inside?).with('holy oil', 'pack').and_return(false, true)
        allow(DRC).to receive(:right_hand).and_return('holy oil')
        allow(DRC).to receive(:bput).and_return('The thick smell of ozone fills your nostrils')
        allow(DRC).to receive(:bput).with(/\Asprinkle oil on /, any_args).and_return('You sprinkle yourself')
        allow(DRCI).to receive(:put_away_item?)
        actions.instance_variable_set(:@communes, [{ name: :kertigen }])

        result = actions.commune_kertigen

        expect(result).to be(true)
        expect(DRCI).to have_received(:get_item?).with('holy oil', 'pack')
        expect(actions.instance_variable_get(:@communes)).to eq([{ name: :kertigen }])
        expect(DRC).not_to have_received(:message)
      end

      it 'says the Bless failed, stows and does not sprinkle or commune when a known Bless does not cast' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(false)
        allow(DRCI).to receive(:stow_hands).and_return(true)
        allow(DRC).to receive(:right_hand).and_return('oil')
        allow(DRC).to receive(:bput)

        result = actions.commune_kertigen

        expect(result).to be(false)
        expect(DRC).not_to have_received(:bput)
        expect(DRCI).to have_received(:stow_hands)
        expect(DRC).to have_received(:message).with('Theurgy: skipping the Kertigen commune: Bless on the oil failed; the oil is stowed.')
      end

      # OSXLich-Doug's #8645 review: the message said the oil was stowed
      # before the stow was tried, so a failed stow left it in hand unsaid.
      it 'says the oil could not be stowed when the Bless fails and so does the stow' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(false)
        allow(DRCI).to receive(:stow_hands).and_return(false)
        allow(DRC).to receive(:right_hand).and_return('oil')
        allow(DRC).to receive(:bput)

        expect(actions.commune_kertigen).to be(false)

        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Kertigen commune: Bless on the oil failed, and the oil couldn't be stowed; check your hands."
        )
        expect(DRC).not_to have_received(:message).with(/the oil is stowed/)
      end
    end

    # perform_commune rechecks each commune's items before calling it, so a
    # missing item is where most skips really happen.
    describe '#perform_next_commune' do
      let(:truffenyi) do
        { name: :truffenyi, method: :commune_truffenyi, items: [{ name: 'taffelberries', without: "Glythtide's Gift" }] }
      end
      let(:kertigen) { { name: :kertigen, method: :commune_kertigen, items: [{ name: 'oil', stackable: true }] } }
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, 'pack')
        end
      end

      before do
        DRSpells._set_known_spells({})
        allow(DRCI).to receive(:stow_hands)
        allow(DRCI).to receive(:count_items_in_container).with('taffelberries', 'pack').and_return(0)
        allow(DRCI).to receive(:count_item_parts).with('oil in my pack').and_return(0)
        allow(Flags).to receive(:[]).and_return(nil)
        allow(actions).to receive(:commune_truffenyi)
        allow(actions).to receive(:commune_kertigen)
      end

      it "says the taffelberries are gone and Glythtide's Gift is unknown, once, and drops Truffenyi for the run" do
        actions.instance_variable_set(:@communes, [truffenyi])

        2.times { expect(actions.perform_next_commune).to be(false) }

        expect(actions).not_to have_received(:commune_truffenyi)
        expect(actions.instance_variable_get(:@communes)).to eq([])
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Truffenyi commune: you have no taffelberries in your pack (theurgy_supply_container), and you don't know Glythtide's Gift."
        ).once
      end

      # count_item_parts adds nothing for a reply that times out, so one zero
      # is not proof the oil is gone.
      it 'counts again before dropping Kertigen, and communes when the second count finds oil' do
        allow(DRCI).to receive(:count_item_parts).with('oil in my pack').and_return(0, 5)
        allow(actions).to receive(:commune_kertigen).and_return(true)
        actions.instance_variable_set(:@communes, [kertigen])

        expect(actions.perform_next_commune).to be(true)

        expect(actions).to have_received(:commune_kertigen)
        expect(actions.instance_variable_get(:@communes)).to eq([kertigen])
        expect(DRC).not_to have_received(:message)
      end

      it 'says the oil is gone and drops Kertigen for the run, without trying the next commune twice' do
        actions.instance_variable_set(:@communes, [kertigen, truffenyi])

        actions.perform_next_commune

        expect(actions.instance_variable_get(:@communes)).to eq([])
        expect(DRC).to have_received(:message).with('Theurgy: skipping the Kertigen commune: you have no oil in your pack (theurgy_supply_container).').once
        expect(DRC).to have_received(:message).with(/skipping the Truffenyi commune/).once
      end
    end

    describe '#commune_truffenyi' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, 'pack')
          a.instance_variable_set(:@communes, [])
        end
      end

      before do
        allow(DRCI).to receive(:stow_hands)
        allow(DRCI).to receive(:inside?).with('taffelberries', 'pack').and_return(false)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(DRCA).to receive(:cast_spell)
      end

      it "does not cast, and says why, when there are no taffelberries and Glythtide's Gift is not a known spell" do
        DRSpells._set_known_spells({})

        result = actions.commune_truffenyi

        expect(result).to be(false)
        expect(DRCA).not_to have_received(:cast_spell)
        expect(actions).not_to have_received(:complete_or_interrupt_research)
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Truffenyi commune: you have no taffelberries in your pack (theurgy_supply_container), and you don't know Glythtide's Gift."
        )
      end

      it "drops Truffenyi for the run when there are no taffelberries and Glythtide's Gift is not a known spell" do
        DRSpells._set_known_spells({})
        actions.instance_variable_set(:@communes, [{ name: :tamsine }, { name: :truffenyi }])

        actions.commune_truffenyi

        expect(actions.instance_variable_get(:@communes)).to eq([{ name: :tamsine }])
        expect(DRCI).to have_received(:inside?).with('taffelberries', 'pack').twice
      end
    end
  end

  # Brief item 1: theurgy reads the inventory feed once, at startup
  # (Lich::Common::Inventory.refresh, a wait of seconds), counts its
  # supplies from that read and gets and puts them by id, as alchemy.lic
  # and forge.lic do. When the feed doesn't answer it finds them by name,
  # as before. Feed names are from a character's 2026-12-29 14:53 run ("In
  # the pack: ... a flute of silver wine some burnt incense ... a piece of
  # black flint") and the GG/badge/parchment lines quoted in the ledger.
  describe 'supplies from the startup inventory read' do
    # The worn traveler's pack, as GameObj.inv lists it.
    let(:worn_pack) { OpenStruct.new(id: '70001', noun: 'pack', name: "scuffed traveler's pack") }
    let(:pack) { feed_bag }

    before do
      $worn_items = [worn_pack]
      allow(DRC).to receive(:message)
      allow(DRCI).to receive(:stow_hands)
    end

    # A container as the feed lists it: worn and open unless an example
    # says otherwise.
    def feed_bag(id: '70001', long: "a scuffed traveler's pack", closed: false, locked: false, in_selector: nil)
      double("feed #{long}", id: id, long: long, name: long, noun: long.split.last, relation: 'worn', parent_item: nil,
                             container?: true, closed?: closed, opaque?: locked, in_selector: in_selector, worn?: true, held?: false)
    end

    # An item as the feed lists it: in +parent+, or worn (parent nil). The
    # noun is the long name's last word unless given.
    def feed_item(id, long, parent:, relation: 'in', noun: long.split.last)
      double("feed #{long}", id: id, long: long, name: long, noun: noun, relation: relation, parent_item: parent,
                             container?: false, closed?: false, opaque?: false, in_selector: nil,
                             worn?: relation == 'worn', held?: false)
    end

    # An item as the feed lists it in a hand. The noun is the long name's
    # last word unless given.
    def feed_held(id, long, noun: long.split.last)
      double("feed #{long}", id: id, long: long, name: long, noun: noun, relation: 'held', parent_item: nil,
                             container?: false, closed?: false, opaque?: false, in_selector: nil, worn?: false, held?: true)
    end

    # A container that is not worn: in +parent+, or lying in the room when
    # +parent+ is nil (lich-5's feed lists the room's ground loot too).
    def feed_box(id, long, parent: nil, closed: false)
      double("feed #{long}", id: id, long: long, name: long, noun: long.split.last, relation: parent ? 'in' : 'room',
                             parent_item: parent, container?: true, closed?: closed, opaque?: false, in_selector: nil,
                             worn?: false, held?: false)
    end

    # The commands sent with fput so far (the harness queues them).
    def fput_commands
      Array.new(sent_messages.size) { sent_messages.pop }
    end

    # The feed answers with these items; returns the snapshot.
    def feed_lists(*items)
      snapshot = double('feed snapshot', all: items, worn: items.select(&:worn?))
      allow(snapshot).to receive(:[]) { |id| items.find { |item| item.id == id.to_s } }
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(snapshot)
      snapshot
    end

    describe 'counting at startup' do
      let(:settings) do
        OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", theurgy_blacklist: [],
                       theurgy_whitelist: [], communes: [], theurgy_supply_levels: {}, tithe: false)
      end

      before do
        $test_data.theurgy = {
          'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                    'flint_shop' => { 'id' => 3, 'price' => 10 }, 'wine_shop' => { 'id' => 4, 'price' => 10 } },
          'immortal_to_aspect' => {}
        }
        DRStats.circle = 20
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCI).to receive(:count_item_parts).and_return(0)
        allow(DRCI).to receive(:count_items_in_container).and_return(0)
      end

      def item_info(actions)
        actions.instance_variable_get(:@item_info)
      end

      it 'reads the feed once and counts every supply from it, with no rummage or count by name' do
        feed_lists(pack,
                   feed_item('80001', 'some burnt incense', parent: pack),
                   feed_item('80002', 'a flute of silver wine', parent: pack),
                   feed_item('80003', 'a flute of silver wine', parent: pack),
                   feed_item('80004', 'a flute of silver wine', parent: pack),
                   feed_item('80005', 'a flute of silver wine', parent: pack),
                   feed_item('80006', 'a piece of black flint', parent: pack),
                   feed_item('80007', 'a piece of black flint', parent: pack),
                   feed_item('80008', 'a pale golden prayer parchment', parent: pack))
        # "There are seven parts left of the burnt incense." (log 13)
        allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)

        actions = described_class.new(settings)

        expect(Lich::Common::Inventory).to have_received(:refresh).once
        expect(item_info(actions)['incense']).to include(count: 7, on_hand: true, restock: false)
        expect(item_info(actions)['wine']).to include(count: 4, on_hand: true, restock: false)
        expect(item_info(actions)['flint']).to include(count: 2, on_hand: true, restock: false)
        expect(item_info(actions)['golden parchment']).to include(count: 1, on_hand: true, restock: false)
        expect(DRCI).not_to have_received(:count_items_in_container)
        expect(DRCI).not_to have_received(:count_item_parts).with(/in my/)
      end

      it 'adds up the parts of every incense stack in the supply container, each counted by its id' do
        feed_lists(pack, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80009', 'some incense', parent: pack))
        allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
        allow(DRCI).to receive(:count_item_parts).with('#80009').and_return(10)

        actions = described_class.new(settings)

        expect(item_info(actions)['incense'][:count]).to eq(17)
      end

      # Shopping takes the burnt stack's parts out of the count as the
      # startup count read them, with no second COUNT.
      it "takes only the burnt stack's parts out of the incense to buy against, as counted at startup" do
        feed_lists(pack, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80009', 'some incense', parent: pack))
        allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
        allow(DRCI).to receive(:count_item_parts).with('#80009').and_return(10)

        actions = described_class.new(settings)

        expect(actions.count_before_buying(item_info(actions)['incense'])).to eq(10)
        expect(DRCI).to have_received(:count_item_parts).with('#80001').once
      end

      it 'does not count wine kept in another container' do
        backpack = feed_bag(id: '70002', long: 'a black leather backpack')
        feed_lists(pack, backpack, feed_item('80002', 'a flute of silver wine', parent: backpack))

        actions = described_class.new(settings)

        expect(item_info(actions)['wine']).to include(count: 0, on_hand: false, restock: true)
      end

      it 'counts by name, as before, when the feed does not answer, and says so once' do
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
        allow(DRCI).to receive(:count_items_in_container).with('wine', "traveler's pack").and_return(4)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(4)
        expect(Lich::Common::Inventory).to have_received(:refresh).once
        expect(DRC).to have_received(:message)
          .with("Theurgy: the inventory feed didn't answer; looking for supplies by name instead.").once
      end

      it 'counts by name when the feed shows the supply container closed, and says so once' do
        feed_lists(feed_bag(closed: true))
        allow(DRCI).to receive(:count_items_in_container).with('wine', "traveler's pack").and_return(4)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(4)
        expect(DRC).to have_received(:message).with(
          "Theurgy: the inventory feed can't see into your traveler's pack (theurgy_supply_container): it is closed; " \
          'looking for supplies by name instead.'
        ).once
      end

      # A locked container lists no contents in the feed (lich-5's
      # Inventory::Item#opaque?), so an empty listing proves nothing.
      it 'counts by name when the feed shows the supply container locked, and says so' do
        feed_lists(feed_bag(locked: true))
        allow(DRCI).to receive(:count_items_in_container).with('wine', "traveler's pack").and_return(4)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(4)
        expect(DRC).to have_received(:message).with(
          "Theurgy: the inventory feed can't see into your traveler's pack (theurgy_supply_container): it is locked; " \
          'looking for supplies by name instead.'
        )
      end

      it 'counts by name, and says so, when the feed shows no worn supply container' do
        feed_lists(feed_item('80002', 'a flute of silver wine', parent: nil, relation: 'atfeet'))
        $worn_items = []
        allow(DRCI).to receive(:count_items_in_container).with('wine', "traveler's pack").and_return(2)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(2)
        expect(DRC).to have_received(:message).with(
          "Theurgy: the inventory feed shows no single worn traveler's pack (theurgy_supply_container); " \
          'looking for supplies by name instead.'
        )
      end

      # A get by id doesn't reach into an eddy (the feed gives it an
      # in_selector), so its contents are found by name.
      it 'counts by name when the supply container is reached another way, like an eddy' do
        settings.theurgy_supply_container = 'eddy'
        $worn_items = [OpenStruct.new(id: '70003', noun: 'eddy', name: 'eddy')]
        eddy = feed_bag(id: '70003', long: 'an eddy', in_selector: 'portal')
        feed_lists(eddy, feed_item('80002', 'a flute of silver wine', parent: eddy))
        allow(DRCI).to receive(:count_items_in_container).with('wine', 'eddy').and_return(3)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(3)
      end

      # lich-5 takes a basket for a trash can by its noun (DRCI.trash_storage),
      # so DRCI.carried_named lists nothing in it: the read would count every
      # supply 0 and shopping would buy what is already there. Its contents
      # are counted by name instead.
      it 'counts by name, and says why, when the supply container is one lich takes for a trash can (a basket)' do
        settings.theurgy_supply_container = 'wicker basket'
        $worn_items = [OpenStruct.new(id: '70004', noun: 'basket', name: 'wicker basket')]
        basket = feed_bag(id: '70004', long: 'a wicker basket')
        feed_lists(basket, feed_item('80002', 'a flute of silver wine', parent: basket))
        allow(DRCI).to receive(:count_items_in_container).with('wine', 'wicker basket').and_return(1)

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(1)
        expect(DRC).to have_received(:message).with(
          'Theurgy: Lich counts a basket as a trash can, so the inventory feed lists nothing in your wicker basket ' \
          '(theurgy_supply_container); looking for supplies by name instead.'
        ).once
      end

      # OSXLich-Doug's #8659 review: lich-5 5.28.0-beta.3 lists what is in
      # the crafting bag whatever its noun (DRCI.crafting_bag_id), so a
      # crafting basket used as the supply container is read like any bag.
      # The wrapped reachable_feed_item? stands in for that lich-5.
      it 'reads a crafting basket used as the supply container from the feed, with no trash-can warning, on a lich-5 that knows it' do
        settings.theurgy_supply_container = 'wicker basket'
        $worn_items = [OpenStruct.new(id: '70004', noun: 'basket', name: 'wicker basket')]
        basket = feed_bag(id: '70004', long: 'a wicker basket')
        feed_lists(basket, feed_item('80002', 'a flute of silver wine', parent: basket))
        allow(DRCI).to receive(:crafting_bag_id).and_return('70004')
        allow(DRCI).to(receive(:reachable_feed_item?).and_wrap_original { |original, item| item.parent_item&.id == '70004' || original.call(item) })

        actions = described_class.new(settings)

        expect(item_info(actions)['wine'][:count]).to eq(1)
        expect(DRCI).not_to have_received(:count_items_in_container)
        expect(DRC).not_to have_received(:message).with(/trash can/)
      end

      it 'still warns of a basket used as the supply container that is not the crafting bag' do
        settings.theurgy_supply_container = 'wicker basket'
        $worn_items = [OpenStruct.new(id: '70004', noun: 'basket', name: 'wicker basket')]
        basket = feed_bag(id: '70004', long: 'a wicker basket')
        feed_lists(basket)
        allow(DRCI).to receive(:crafting_bag_id).and_return('70099')

        described_class.new(settings)

        expect(DRC).to have_received(:message).with(/Lich counts a basket as a trash can/).once
      end

      it 'says the supply setting is not set, and counts by name, when it is blank' do
        settings.theurgy_supply_container = ''
        feed_lists(pack, feed_item('80002', 'a flute of silver wine', parent: pack))

        described_class.new(settings)

        expect(DRCI).to have_received(:count_items_in_container).with('wine', '')
        expect(DRC).to have_received(:message)
          .with('Theurgy: theurgy_supply_container is not set; looking for supplies by name instead.').once
      end

      # base-theurgy.yaml names no parts for any incense or oil shop today,
      # so incense comes in stacks of 10 parts.
      it 'counts incense in stacks of 10 parts when the shop data names none' do
        feed_lists(pack)

        actions = described_class.new(settings)

        expect(item_info(actions)['incense']).to include(stackable: true, parts: 10)
      end

      it 'counts a stackable supply in the parts its shop data names, over the default' do
        $test_data.theurgy['Shard']['incense_shop'] = { 'id' => 2, 'price' => 10, 'parts' => 5 }
        feed_lists(pack)

        actions = described_class.new(settings)

        expect(item_info(actions)['incense']).to include(stackable: true, parts: 5)
      end

      it 'restocks to the supply-level target when the feed count is under its minimum' do
        settings.theurgy_supply_levels = { 'wine' => { 'min' => 3, 'target' => 5 } }
        feed_lists(pack, feed_item('80002', 'a flute of silver wine', parent: pack), feed_item('80003', 'a flute of silver wine', parent: pack))

        actions = described_class.new(settings)

        expect(item_info(actions)['wine']).to include(count: 2, restock: true, target: 5, parts: 1)
      end
    end

    # R-37: count_items needs "inside your" in the TAP reply, so a worn chain
    # counted 0. Real chain: "a pale silver prayer bead chain (worn)" (run 853).
    describe 'a worn prayer chain' do
      let(:chain) { { name: 'prayer chain', any_container: true } }
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
        end
      end

      it 'counts as on hand from the feed' do
        actions.instance_variable_set(:@snapshot, feed_lists(pack, feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'worn')))

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 1, on_hand: true)
      end

      it 'does not count a worn chain that is not a prayer chain' do
        actions.instance_variable_set(:@snapshot, feed_lists(pack, feed_item('80016', 'a heavy steel chain', parent: nil, relation: 'worn')))

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 0, on_hand: false)
      end

      it 'does not count a prayer chain in an open container lying in the room' do
        crate = feed_box('70009', 'a wooden crate')
        actions.instance_variable_set(:@snapshot, feed_lists(pack, crate, feed_item('80011', 'a pale silver prayer bead chain', parent: crate)))

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 0, on_hand: false)
      end

      it 'counts a prayer chain two containers deep in the worn pack' do
        pouch = feed_box('70010', 'a small pouch', parent: pack)
        actions.instance_variable_set(:@snapshot, feed_lists(pack, pouch, feed_item('80011', 'a pale silver prayer bead chain', parent: pouch)))

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 1, on_hand: true)
      end

      # get_prayer_chain? gets a chain in a closed bag by name, so it counts.
      it 'counts a prayer chain in a closed worn bag, which only a get by name reaches' do
        closed = feed_bag(id: '70002', long: 'a black leather backpack', closed: true)
        actions.instance_variable_set(:@snapshot, feed_lists(pack, closed, feed_item('80011', 'a pale silver prayer bead chain', parent: closed)))

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 1, on_hand: true)
      end

      it 'counts as on hand by name when the feed does not answer' do
        allow(DRCI).to receive(:count_items).with('prayer chain').and_return(0)
        allow(DRCI).to receive(:wearing?).with('prayer chain').and_return(true)

        info = actions.collect_item_info([{ items: [chain] }])

        expect(info['prayer chain']).to include(count: 1, on_hand: true)
      end
    end

    describe 'getting and putting away by id' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@communes, [])
          a.instance_variable_set(:@data, { 'bath' => { 'id' => 2, 'path_out' => ['out'] } })
          a.instance_variable_set(:@safe_room, 3)
        end
      end

      before do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCI).to receive(:inside?).and_return(false)
        allow(DRC).to receive(:bput).and_return('')
        allow(DRC).to receive(:fix_standing)
        allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
        allow(actions).to receive(:safe_walk_to).and_return(true)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(actions).to receive(:pause)
        allow(actions).to receive(:waitrt?)
        allow(actions).to receive(:matchtimeout).and_return('You conclude (game line)')
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      def feed_shows(*items)
        actions.instance_variable_set(:@snapshot, feed_lists(pack, *items))
      end

      describe '#wine' do
        include GameLineFeed

        # The mat's POUR line (2022-01-04 mat run, 21:45:44). No log holds
        # the altar's own line for blessed wine (the character who captured the
        # altar's replies on 2026-12-30, has no Bless), so at the altar only
        # a refusal says the pour did not work.
        poured_line = 'You quietly pour some of the silver wine onto the prayer mat.  Amazingly, the liquid seems to be ' \
                      'absorbed by the mat.  A thin silvery mist rises from the mat and you inhale deeply of it.'
        # POUR's reply with unblessed wine at the altar, standing and
        # kneeling (player log, 2026-12-30, Shard altar 8178).
        unblessed_line = "You don't need to POUR that.  Just PUT that where you'd like it to go."

        # +command+ gets +line+ back as lich-5's bput reads it ('' when no
        # pattern matches it: the timeout).
        def replies(command, line)
          allow(DRC).to receive(:bput).with(command, any_args) { |_command, *patterns| game_reply([line], patterns) }
        end

        before do
          DRSpells._set_known_spells({ 'Bless' => true })
          # The bare KNEEL at the altar (player log, 2026-12-30, Shard
          # altar 8178).
          replies('kneel', 'You kneel down upon the ground.')
          replies('pour wine on altar', poured_line)
        end

        it 'kneels at the altar before it blesses and pours, as on the mat' do
          sent = []
          allow(DRC).to receive(:bput).with('kneel', any_args) do |command, *patterns|
            sent << command
            game_reply(['You kneel down upon the ground.'], patterns)
          end
          allow(DRCA).to receive(:cast_spell) { sent << :bless }
          allow(DRC).to receive(:bput).with('pour wine on altar', any_args) do |command, *patterns|
            sent << command
            game_reply([poured_line], patterns)
          end

          expect(actions.wine).to be(true)

          expect(sent).to eq(['kneel', :bless, 'pour wine on altar'])
        end

        it 'neither blesses nor pours, and puts the wine back, when the kneel at the altar does not work' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          replies('kneel', '')

          expect(actions.wine).to be(false)

          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).not_to have_received(:bput).with('pour wine on altar', any_args)
          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
          expect(DRC).to have_received(:message).with(
            'Theurgy: ending the wine ritual: kneeling at the altar did not work (no reply theurgy knows).'
          )
        end

        # The altar's line for blessed wine is unlogged: a pour that worked
        # must not be reported as failed.
        it 'counts the pour on the altar as done on no reply theurgy knows, with no message' do
          replies('pour wine on altar', '')

          expect(actions.wine).to be(true)

          expect(DRC).not_to have_received(:message).with(/wine ritual/)
        end

        it 'counts the pour on the altar as done on a reply that is no refusal' do
          replies('pour wine on altar', 'You pour some of the silver wine onto a carved wooden altar.')

          expect(actions.wine).to be(true)
        end

        it 'says the wine may not be blessed or the altar not a pour target, and puts it back by id, when POUR refuses it at the altar' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          replies('pour wine on altar', unblessed_line)

          expect(actions.wine).to be(false)

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
          expect(DRC).to have_received(:message).with(
            'Theurgy: ending the wine ritual: POUR refused the wine: it may not be blessed, or the altar is not something to pour on ' \
            "(the game said \"You don't need to POUR that.\")."
          )
        end

        # A refused pour leaves all the wine, so a PUT that fails is said
        # even when the hands no longer show it.
        it 'says the wine did not go back when POUR refused it and the PUT fails' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          replies('pour wine on altar', unblessed_line)
          allow(DRCI).to receive(:put_away_item?).and_return(false)

          expect(actions.wine).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your wine back in your traveler's pack (theurgy_supply_container) after the wine ritual; check your hands."
          )
        end

        # Player log, 2025-03-30: "Pour what?"
        it 'ends the wine ritual on a refusal of the pour on the altar' do
          allow(DRC).to receive(:bput).with('pour wine on altar', any_args).and_return('Pour what?')

          expect(actions.wine).to be(false)

          expect(DRC).to have_received(:message).with(
            'Theurgy: ending the wine ritual: pouring the wine on the altar did not work (the game said "Pour what?").'
          )
        end

        it 'gets the wine by its id and puts it back in the worn pack by id' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))

          expect(actions.wine).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80002')
          expect(DRCI).not_to have_received(:get_item?).with('wine', anything)
          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
        end

        # The read lists what is in the pack, and this run's purchases are
        # known by id, so a GET by name could only miss.
        it 'sends no GET by name when the id the feed gave is gone' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80002').and_return(false)

          expect(actions.wine).to be(false)

          expect(DRCI).not_to have_received(:get_item?).with('wine', anything)
        end

        it 'says what is missing, where it looked and which setting, and neither blesses nor pours' do
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.wine).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the wine ritual: you have no wine in your traveler's pack (theurgy_supply_container)."
          )
          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).not_to have_received(:bput).with(/^pour/, any_args)
        end

        it 'tries no get, keeps the id and says the hands are full when both hands hold something' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          $left_hand = 'steel broadsword'
          $right_hand = 'target shield'

          expect(actions.wine).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(actions.gone_ids).to be_empty
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the wine ritual: both your hands are full, so the wine can't be got."
          )
        end

        # lich-5's get reports only whether the item reached a hand, so a
        # failed get proves nothing until a TAP of the id misses too.
        it "says it couldn't get the wine, not that there is none, and keeps the id, when a TAP still finds it" do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          allow(DRCI).to receive(:get_item?).and_return(false)
          allow(DRCI).to receive(:exists?).with('#80002').and_return(true)

          expect(actions.wine).to be(false)

          expect(actions.gone_ids).to be_empty
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the wine ritual: couldn't get the wine from your traveler's pack (theurgy_supply_container)."
          )
        end

        it 'says there is no wine when every id the feed gave is gone and the get by name fails' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.wine).to be(false)

          expect(actions.gone_ids).to eq(['80002'])
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the wine ritual: you have no wine in your traveler's pack (theurgy_supply_container)."
          )
        end

        it 'says the supply container is closed, not that there is no wine, when the feed shows it closed' do
          actions.instance_variable_set(:@snapshot, feed_lists(feed_bag(closed: true)))
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.wine).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the wine ritual: couldn't get the wine from your traveler's pack (theurgy_supply_container): it is closed."
          )
        end
      end

      # The 2026-12-29 15:07 run was killed mid-wine and the flute stayed in
      # hand, until a hand-typed PUT took it to another bag (LEDGER, "Wine
      # flute in the duffel bag"). However the run ends, every supply theurgy
      # took into a hand and still holds goes back where it came from, by id
      # (Theurgy#clean_up calls put_taken_supplies_back).
      describe 'supplies still in hand when the run ends' do
        before { allow(DRCI).to receive(:wear_item?).and_return(true) }

        # The right hand holds +name+, with the game's +id+ and +noun+.
        def holds(name, id, noun: name.split.last)
          $right_hand = name
          $hand_ids = { name => id }
          $hand_nouns = { name => noun }
        end

        it 'puts the wine got by id back in the supply container by id, and says so' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          actions.get_supply('wine', 'the wine ritual')
          holds('flute of silver wine', '80002', noun: 'wine')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
          expect(DRC).to have_received(:message).with(
            "Theurgy: put your wine back in your traveler's pack (theurgy_supply_container): the run ended with it in hand."
          )
        end

        it 'puts a supply got by name back by the id the hand showed when it was got' do
          allow(DRCI).to receive(:get_item?).with('wine', '#70001') do
            holds('flute of silver wine', '80002', noun: 'wine')
            true
          end
          actions.get_supply('wine', 'the wine ritual', ids: [])

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
          expect(DRCI).not_to have_received(:put_away_item?).with('wine', anything)
        end

        it 'puts a supply got by name back by the id the hand shows at the end when it showed none at the get' do
          allow(DRCI).to receive(:get_item?).with('wine', '#70001') do
            $right_hand = 'flute of silver wine'
            true
          end
          actions.get_supply('wine', 'the wine ritual', ids: [])
          holds('flute of silver wine', '80002', noun: 'wine')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
        end

        it 'puts the burnt incense got by id back in the supply container by id' do
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          actions.get_incense
          holds('burnt incense', '80001')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
        end

        # The user (2026-12-30): a flint_lighter theurgy took out goes back in
        # theurgy_supply_container on any exit, with the other supplies, not
        # to wherever STOW puts it.
        it 'puts the flint_lighter got by id back in the supply container by id' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          feed_shows(feed_item('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", parent: pack, noun: 'pasabas'))
          actions.get_lighter
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80012', '#70001')
          expect(DRCI).not_to have_received(:put_away_item?).with('#80012')
        end

        it 'puts the theurgy_lighter back in the container it was got from, by id' do
          actions.instance_variable_set(:@theurgy_lighter, 'crocodile')
          belt_pouch = feed_bag(id: '70002', long: 'a leather belt pouch')
          feed_shows(belt_pouch, feed_item('80020', 'a small golden crocodile', parent: belt_pouch))
          actions.get_theurgy_lighter
          holds('small golden crocodile', '80020', noun: 'crocodile')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80020', '#70002')
          expect(DRC).to have_received(:message).with(
            'Theurgy: put your crocodile (theurgy_lighter) back in a leather belt pouch: the run ended with it in hand.'
          )
        end

        it 'puts a theurgy_lighter got by name from the supply container back there, and names it so' do
          actions.instance_variable_set(:@theurgy_lighter, 'crocodile')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRCI).to receive(:get_item?).with('crocodile', '#70001') do
            holds('small golden crocodile', '80020', noun: 'crocodile')
            true
          end
          actions.get_theurgy_lighter

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80020', '#70001')
          expect(DRC).to have_received(:message).with(
            "Theurgy: put your crocodile (theurgy_lighter) back in your traveler's pack (theurgy_supply_container): the run ended with it in hand."
          )
        end

        # OSXLich-Doug's #8629 review: `flint_lighter: my sword` and a
        # shortened noun ("swo") found nothing in the read, so no GET went,
        # while main sent `get my sword`. "my" is no word of the item's name
        # (match_name drops it); a shortened noun the read can't name is got
        # by name, as the game takes it; one only on the floor is never got.
        describe 'a flint_lighter written with "my" or a shortened noun' do
          let(:satchel) { feed_bag(id: '70003', long: 'a canvas satchel') }
          let(:sword) { feed_item('80030', 'a steel sword', parent: satchel) }

          it 'gets a flint_lighter "my sword" in an open worn satchel by id' do
            actions.instance_variable_set(:@flint_lighter, 'my sword')
            feed_shows(satchel, sword)

            expect(actions.get_lighter).to be(true)

            expect(DRCI).to have_received(:get_item?).with('#80030')
            expect(actions.supplies_taken.keys).to eq(['#80030'])
          end

          # #8670: the read names items by their whole noun, and a shortened
          # setting is left to no GET by name, which could take another item
          # whose noun starts the same way.
          it 'sends no GET for a flint_lighter "my swo" the read names nothing by, and says to give the whole noun' do
            actions.instance_variable_set(:@flint_lighter, 'my swo')
            feed_shows(satchel, sword)

            expect(actions.get_lighter).to be(false)

            expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
            expect(DRCI).not_to have_received(:get_item?)
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the incense ritual: you carry no my swo (flint_lighter, which must give the whole noun, e.g. sword, not swo).'
            )
          end

          it 'sends no GET for a theurgy_lighter "swo" the read names nothing by' do
            actions.instance_variable_set(:@theurgy_lighter, 'swo')
            feed_shows(satchel, sword)

            expect(actions.get_theurgy_lighter).to be_nil

            expect(DRCI).not_to have_received(:get_item?)
          end

          ['my sword', 'my swo'].each do |setting|
            it "sends no GET for a flint_lighter \"#{setting}\" when the only sword is on the floor" do
              actions.instance_variable_set(:@flint_lighter, setting)
              feed_shows(feed_item('80031', 'a steel sword', parent: nil, relation: 'room'))

              expect(actions.get_lighter).to be(false)

              expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
              expect(DRCI).not_to have_received(:get_item?)
              expect(DRC).to have_received(:message).with(/skipping the incense ritual: you carry no #{setting}/)
            end
          end

          it 'tries only the id of an item whose whole noun is "swo", and no GET by name, when the read names one' do
            actions.instance_variable_set(:@flint_lighter, 'swo')
            feed_shows(satchel, sword, feed_item('80032', 'a tiny swo', parent: satchel))
            allow(DRCI).to receive(:get_item?).and_return(false)
            allow(DRCI).to receive(:exists?).and_return(true)

            expect(actions.get_lighter).to be(false)

            expect(DRCI).to have_received(:get_item?).with('#80032')
            expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
          end
        end

        it 'leaves a lighter that was in hand before theurgy took it' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
          actions.get_lighter

          actions.put_taken_supplies_back

          expect(DRCI).not_to have_received(:put_away_item?)
        end

        it 'puts nothing away that theurgy did not take, nor a supply already back in the pack' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          actions.get_supply('wine', 'the wine ritual')
          holds('steel broadsword', '90001', noun: 'broadsword')

          actions.put_taken_supplies_back

          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).not_to have_received(:message)
        end

        it 'says to check the hands when the supply\'s PUT fails' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          actions.get_supply('wine', 'the wine ritual')
          holds('flute of silver wine', '80002', noun: 'wine')
          allow(DRCI).to receive(:put_away_item?).and_return(false)

          actions.put_taken_supplies_back

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your wine back in your traveler's pack (theurgy_supply_container) as the run ended; check your hands."
          )
        end

        it 'puts a supply back once when it was recorded by id and by name' do
          feed_shows(feed_item('80002', 'a flute of silver wine', parent: pack))
          actions.get_supply('wine', 'the wine ritual')
          allow(DRCI).to receive(:get_item?).with('wine', '#70001') do
            $right_hand = 'flute of silver wine'
            true
          end
          actions.get_supply('wine', 'the wine ritual', ids: [])
          holds('flute of silver wine', '80002', noun: 'wine')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001').once
        end

        # The meditate_bead ritual puts a carried chain in the supply
        # container after ({#replace_prayer_chain}), and wears a worn one
        # again; the end of the run does the same.
        it 'puts the prayer chain got by id back in the supply container, and says so' do
          feed_shows(feed_item('80030', 'a prayer bead chain', parent: pack))
          expect(actions.get_prayer_chain?).to be(true)
          holds('prayer bead chain', '80030', noun: 'chain')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80030', '#70001')
          expect(DRC).to have_received(:message).with(
            "Theurgy: put your prayer chain back in your traveler's pack (theurgy_supply_container): the run ended with it in hand."
          )
        end

        it 'wears again the worn prayer chain it removed, by id, and says so' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'worn'))
          expect(actions.get_prayer_chain?).to be(true)
          holds('pale silver prayer bead chain', '80011', noun: 'chain')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:wear_item?).with('#80011')
          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).to have_received(:message).with('Theurgy: wore your prayer chain again: the run ended with it in hand.')
        end

        it 'wears again a prayer chain GET found worn and removed by name' do
          allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('already in your inventory')
          allow(actions).to receive(:fput).and_call_original
          allow(actions).to receive(:fput).with('remove my prayer chain') { holds('prayer bead chain', '80011', noun: 'chain') }
          expect(actions.get_prayer_chain?).to be(true)

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:wear_item?).with('#80011')
        end

        # The chain removed by name is recorded by the id the hand shows
        # then, so another chain picked up later can't make the name mean
        # two items at the end.
        it 'wears again, by the id it had when removed, a prayer chain removed by name while the other hand holds another chain at the end' do
          allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('already in your inventory')
          allow(actions).to receive(:fput).and_call_original
          allow(actions).to receive(:fput).with('remove my prayer chain') { holds('prayer bead chain', '80011', noun: 'chain') }
          expect(actions.get_prayer_chain?).to be(true)
          $left_hand = 'iron chain'
          $hand_ids['iron chain'] = '80099'
          $hand_nouns['iron chain'] = 'chain'

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:wear_item?).with('#80011')
          expect(DRCI).not_to have_received(:wear_item?).with('#80099')
        end

        it 'says to check the hands when WEAR of a worn prayer chain fails' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'worn'))
          actions.get_prayer_chain?
          holds('pale silver prayer bead chain', '80011', noun: 'chain')
          allow(DRCI).to receive(:wear_item?).and_return(false)

          actions.put_taken_supplies_back

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't wear your prayer chain again as the run ended; check your hands."
          )
        end

        it 'puts the pilgrim badge got by id back in the supply container' do
          feed_shows(feed_item('80031', "a pilgrim's badge", parent: pack))
          expect(actions.get_badge).to eq('#80031')
          holds("pilgrim's badge", '80031', noun: 'badge')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80031', '#70001')
        end

        it 'puts the pilgrim badge got by name back by the id the hand showed' do
          allow(DRC).to receive(:bput).with('get my pilgrim badge', any_args) do
            holds("pilgrim's badge", '80031', noun: 'badge')
            'You get'
          end
          expect(actions.get_badge).to eq('pilgrim badge')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80031', '#70001')
        end

        it 'wears again the worn pilgrim badge a run killed mid-prayer took off' do
          allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args) do
            holds("pilgrim's badge", '80031', noun: 'badge')
            'You take off'
          end
          allow(actions).to receive(:fput).and_call_original
          allow(actions).to receive(:fput).with('pray pilgrim badge').and_raise(StandardError, 'killed')
          expect { actions.pray_badge }.to raise_error(StandardError, 'killed')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:wear_item?).with('#80031')
          expect(DRCI).not_to have_received(:put_away_item?)
        end

        # The ritual snuffs the incense unless it is proven unlit
        # ({#wave_and_put_away}); a run killed between LIGHT and SNUFF must
        # not PUT burning incense in the pack.
        it 'snuffs the incense before it puts it back' do
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          actions.get_incense
          holds('burnt incense', '80001')
          sent = []
          allow(actions).to receive(:fput) { |command| sent << command }
          allow(DRCI).to receive(:put_away_item?) do |ref, *|
            sent << "put #{ref}"
            true
          end

          actions.put_taken_supplies_back

          expect(sent).to eq(['snuff incense', 'put #80001'])
        end

        it 'says the snuff used the incense up when it is gone from the hands after the snuff' do
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          actions.get_incense
          holds('burnt incense', '80001')
          allow(actions).to receive(:fput).with('snuff incense') { $right_hand = nil }

          actions.put_taken_supplies_back

          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).to have_received(:message).with(
            'Theurgy: snuffed your burnt incense as the run ended, and the snuff used it up.'
          )
        end

        it 'says the incense lowered for the flint lighting is left on the ground when the run ends before the pick-up' do
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          actions.get_incense
          allow(DRC).to receive(:bput).with('lower my incense to ground', any_args) do
            $right_hand = nil
            'You lower'
          end
          allow(actions).to receive(:at_hand?).with('flint').and_return(false)
          allow(actions).to receive(:get_supply).with('flint', any_args).and_raise(StandardError, 'killed')
          expect { actions.light_with_flint_and_wave('#80001') }.to raise_error(StandardError, 'killed')

          actions.put_taken_supplies_back

          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).to have_received(:message).with(
            "Theurgy: left your burnt incense on the ground here: the run ended before it was picked up and put back in your traveler's pack (theurgy_supply_container); it may still be burning."
          )
        end

        it 'says nothing of the incense once it was picked up off the ground and put back' do
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          actions.get_incense
          allow(DRC).to receive(:bput).with('lower my incense to ground', any_args).and_return('You lower')
          allow(actions).to receive(:at_hand?).with('flint').and_return(false)
          allow(actions).to receive(:get_supply).with('flint', any_args).and_return(nil)
          actions.light_with_flint_and_wave('#80001')
          $right_hand = nil
          allow(DRC).to receive(:message)

          actions.put_taken_supplies_back

          expect(DRC).not_to have_received(:message).with(/on the ground/)
        end

        it 'does not put back a wine other than the one it got by name' do
          allow(DRCI).to receive(:get_item?).with('wine', '#70001') do
            holds('flute of silver wine', '80002', noun: 'wine')
            true
          end
          actions.get_supply('wine', 'the wine ritual', ids: [])
          holds('flute of silver wine', '80009', noun: 'wine')

          actions.put_taken_supplies_back

          expect(DRCI).not_to have_received(:put_away_item?)
        end
      end

      # R-30: the parchment had three names; a TAP for any parchment let the
      # ritual go on to a GET of "golden parchment" that could miss, then
      # wait for "You conclude" forever.
      describe '#embarass_myself' do
        it 'gets the golden parchment by id, with no TAP for any parchment' do
          feed_shows(feed_item('80008', 'a pale golden prayer parchment', parent: pack))

          actions.embarass_myself

          expect(DRCI).not_to have_received(:inside?)
          expect(DRCI).to have_received(:get_item?).with('#80008')
          expect(fput_commands).to include('invoke my parchment')
          expect(DRCI).to have_received(:put_away_item?).with('#80008', '#70001')
        end

        it 'says so and neither invokes nor waits when no golden parchment can be got' do
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.embarass_myself).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the embarass_myself ritual: you have no golden parchment in your traveler's pack (theurgy_supply_container)."
          )
          expect(fput_commands).not_to include('invoke my parchment')
          expect(actions).not_to have_received(:matchtimeout)
        end

        it 'does not walk to the safe room, and sends no TAP, when the feed lists no golden parchment' do
          feed_shows

          expect(actions.embarass_myself).to be(false)

          expect(DRCI).not_to have_received(:inside?)
          expect(actions).not_to have_received(:safe_walk_to)
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the embarass_myself ritual: you have no golden parchment in your traveler's pack (theurgy_supply_container)."
          )
        end

        it 'walks and gets by id a parchment bought after the read, with no TAP' do
          feed_shows
          actions.took_out('#80020', 'golden parchment')

          actions.embarass_myself

          expect(actions).to have_received(:safe_walk_to).with(3)
          expect(DRCI).not_to have_received(:inside?)
          expect(DRCI).to have_received(:get_item?).with('#80020')
          expect(fput_commands).to include('invoke my parchment')
        end
      end

      # R-39: GETs with no "my" or id let the game pick the object, possibly
      # off the floor.
      describe '#pray_badge' do
        before do
          allow(DRC).to receive(:bput).with('remove pilgrim badge', any_args).and_return('Remove what')
          allow(DRC).to receive(:bput).with('get my pilgrim badge', any_args).and_return('You get')
        end

        it "gets the pilgrim's badge by id when it isn't worn" do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: pack))

          expect(actions.pray_badge).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80010')
          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRCI).to have_received(:put_away_item?).with('#80010', '#70001')
        end

        it 'sends no bare GET, and says so, when the feed shows no badge carried' do
          feed_shows

          expect(actions.pray_badge).to be(false)

          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRC).not_to have_received(:bput).with(/\Aremove /, any_args)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the pray_badge ritual: you carry no pilgrim badge.')
        end

        # The read says whether a pilgrim badge is worn, so a REMOVE that can
        # only answer "Remove what?" is never sent (user, 2026-12-30: the
        # 15:48 live run sent `remove pilgrim badge` with none worn).
        it "sends no REMOVE when the feed shows the pilgrim's badge carried, not worn" do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: pack))

          expect(actions.pray_badge).to be(true)

          expect(fput_commands).to include('pray pilgrim badge')

          expect(DRC).not_to have_received(:bput).with(/\Aremove /, any_args)
          expect(DRCI).to have_received(:get_item?).with('#80010')
        end

        # Verbatim replies (base theurgy run logs): "You take off a pilgrim's
        # badge." and "You put on a pilgrim's badge.".
        it 'takes off, prays on and wears again the worn pilgrim badge by id' do
          feed_shows(feed_item('80031', "a pilgrim's badge", parent: nil, relation: 'worn', noun: 'badge'))
          allow(DRC).to receive(:bput).with('remove #80031', any_args).and_return('You take off')
          allow(DRC).to receive(:bput).with('wear #80031', any_args).and_return('You put on a')

          expect(actions.pray_badge).to be(true)

          expect(DRC).not_to have_received(:bput).with('remove pilgrim badge', any_args)
          # PRAY goes by name (the only form logged); the badge in hand is the one prayed on.
          expect(fput_commands).to include('pray pilgrim badge')
          expect(DRC).to have_received(:bput).with('wear #80031', any_args)
          expect(DRCI).not_to have_received(:get_item?)
        end

        # A kill while REMOVE waits for its reply left the badge in hand and
        # unworn: it was recorded only after the reply.
        it 'records the worn badge, to be worn again, before REMOVE by id is sent' do
          feed_shows(feed_item('80031', "a pilgrim's badge", parent: nil, relation: 'worn', noun: 'badge'))
          recorded = :unset
          allow(DRC).to receive(:bput).with('remove #80031', any_args) do
            recorded = actions.supplies_taken['#80031']&.dup
            'You take off'
          end
          allow(DRC).to receive(:bput).with('wear #80031', any_args).and_return('You put on a')

          actions.pray_badge

          expect(recorded).to eq(name: 'badge', label: 'pilgrim badge', put_in: :wear, snuff: false)
        end

        it 'records the carried badge before GET by id is sent, and a failed GET leaves no record' do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: pack), feed_item('80011', "a pilgrim's badge", parent: pack))
          recorded = {}
          allow(DRCI).to receive(:get_item?) do |ref, *|
            recorded[ref] = actions.supplies_taken[ref]&.dup
            ref == '#80011'
          end
          allow(DRCI).to receive(:exists?).with('#80010').and_return(true)

          actions.pray_badge

          expect(recorded['#80010']).to eq(name: 'badge', label: 'pilgrim badge', put_in: :supply, snuff: false)
          expect(actions.supplies_taken).not_to have_key('#80010')
          expect(actions.supplies_taken).to have_key('#80011')
        end

        # The player's own item, in hand before the GET, must not be put
        # away by the clean-up as if theurgy had taken it out.
        it 'records no id that was already in a hand before the GET' do
          allow(DRCI).to receive(:held_ids).and_return(['80010'])
          recorded = :unset
          allow(DRCI).to receive(:get_item?).with('#80010') do
            recorded = actions.supplies_taken.key?('#80010')
            true
          end

          actions.get_by_id(['80010']) { actions.taken_record('badge') }

          expect(recorded).to be(false)
        end

        it "doesn't pray, and says so, when the worn badge won't come off by id" do
          feed_shows(feed_item('80031', "a pilgrim's badge", parent: nil, relation: 'worn', noun: 'badge'))
          allow(DRC).to receive(:bput).with('remove #80031', any_args).and_return('')

          expect(actions.pray_badge).to be(false)

          expect(fput_commands).not_to include('pray pilgrim badge')
          expect(DRC).to have_received(:message).with(/\ATheurgy: not praying on your pilgrim badge: REMOVE #80031 got /)
        end

        it 'ignores a worn guild badge and gets the carried pilgrim badge by id' do
          feed_shows(feed_item('80030', 'a copper guild badge', parent: nil, relation: 'worn', noun: 'badge'),
                     feed_item('80010', "a pilgrim's badge", parent: pack))

          expect(actions.pray_badge).to be(true)

          expect(DRC).not_to have_received(:bput).with(/\Aremove /, any_args)
          expect(DRCI).to have_received(:get_item?).with('#80010')
        end

        it 'still gets the badge by name, as before, when the feed does not answer' do
          expect(actions.pray_badge).to be(true)

          expect(DRC).to have_received(:bput).with('get my pilgrim badge', any_args)
        end

        it 'gets the pilgrim badge, not the guild badge the feed lists before it' do
          backpack = feed_bag(id: '70002', long: 'a black leather backpack')
          feed_shows(backpack, feed_item('80030', 'a copper guild badge', parent: backpack), feed_item('80010', "a pilgrim's badge", parent: pack))

          expect(actions.pray_badge).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80010')
          expect(DRCI).not_to have_received(:get_item?).with('#80030')
          expect(DRCI).to have_received(:put_away_item?).with('#80010', '#70001')
        end

        it 'gets no other badge, moves none into the supply container and says so when no pilgrim badge is carried' do
          backpack = feed_bag(id: '70002', long: 'a black leather backpack')
          feed_shows(backpack, feed_item('80030', 'a copper guild badge', parent: backpack))

          expect(actions.pray_badge).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the pray_badge ritual: you carry no pilgrim badge.')
        end

        # R-39: a bare GET could pick the badge up off the floor.
        it 'sends no GET for a badge on the room floor' do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: nil, relation: 'atfeet'))

          expect(actions.pray_badge).to be(false)

          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRCI).not_to have_received(:get_item?)
        end

        it 'gets the badge by name, as before, when the feed shows it in a closed container' do
          closed = feed_bag(id: '70002', long: 'a black leather backpack', closed: true)
          feed_shows(closed, feed_item('80010', "a pilgrim's badge", parent: closed))

          expect(actions.pray_badge).to be(true)

          expect(DRC).to have_received(:bput).with('get my pilgrim badge', any_args)
        end

        # A bare 'get badge' here could hand over the guild badge.
        it 'asks for the pilgrim badge by name when it is in a closed bag and a guild badge is in reach' do
          backpack = feed_bag(id: '70002', long: 'a black leather backpack')
          sack = feed_bag(id: '70003', long: 'a canvas sack', closed: true)
          feed_shows(backpack, sack, feed_item('80030', 'a copper guild badge', parent: backpack),
                     feed_item('80010', "a pilgrim's badge", parent: sack))

          expect(actions.pray_badge).to be(true)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRC).to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRC).not_to have_received(:bput).with('get badge', any_args)
        end

        it 'sends no GET when the only badge out of reach is not a pilgrim badge' do
          sack = feed_bag(id: '70003', long: 'a canvas sack', closed: true)
          feed_shows(sack, feed_item('80030', 'a copper guild badge', parent: sack))

          expect(actions.pray_badge).to be(false)

          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the pray_badge ritual: you carry no pilgrim badge.')
        end

        it 'gets no pilgrim badge from an open container lying in the room' do
          crate = feed_box('70009', 'a wooden crate')
          feed_shows(crate, feed_item('80010', "a pilgrim's badge", parent: crate))

          expect(actions.pray_badge).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).not_to have_received(:bput).with('get my pilgrim badge', any_args)
        end

        it 'tries no get, keeps the id and says the hands are full when both hands hold something' do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: pack))
          $left_hand = 'steel broadsword'
          $right_hand = 'target shield'

          expect(actions.pray_badge).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(actions.gone_ids).to be_empty
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the pray_badge ritual: both your hands are full, so the pilgrim badge can't be got."
          )
        end

        it "says it couldn't get the pilgrim badge when its get fails but a TAP still finds it" do
          feed_shows(feed_item('80010', "a pilgrim's badge", parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80010').and_return(false)
          allow(DRCI).to receive(:exists?).with('#80010').and_return(true)

          expect(actions.pray_badge).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: skipping the pray_badge ritual: couldn't get your pilgrim badge.")
        end
      end

      describe '#get_prayer_chain?' do
        it 'removes the worn prayer chain by id and wears it again by id, with no bare GET' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'worn'))

          expect(actions.get_prayer_chain?).to be(true)
          actions.replace_prayer_chain

          expect(fput_commands).to include('remove #80011')
          expect(DRC).not_to have_received(:bput).with('get prayer chain', any_args)
          expect(DRC).to have_received(:bput).with('wear #80011', any_args)
        end

        it 'gets a prayer chain kept in a container by id' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: pack))

          expect(actions.get_prayer_chain?).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80011')
          expect(DRC).not_to have_received(:bput).with('get prayer chain', any_args)
        end

        it 'gets a prayer chain kept in a closed bag by name, as before' do
          closed = feed_bag(id: '70002', long: 'a black leather backpack', closed: true)
          feed_shows(closed, feed_item('80011', 'a pale silver prayer bead chain', parent: closed))
          allow(DRC).to receive(:bput).with('get prayer chain', any_args).and_return('You get')

          expect(actions.get_prayer_chain?).to be(true)

          expect(DRC).to have_received(:bput).with('get prayer chain', any_args)
        end

        it 'sends no GET for a prayer chain on the room floor, and says no chain is carried' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'atfeet'))

          expect(actions.get_prayer_chain?).to be(false)

          expect(DRC).not_to have_received(:bput).with('get prayer chain', any_args)
          expect(DRCI).not_to have_received(:get_item?)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the meditate_bead ritual: you carry no prayer chain.')
        end

        it "says it couldn't get the prayer chain when its get fails but a TAP still finds it" do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80011').and_return(false)
          allow(DRCI).to receive(:exists?).with('#80011').and_return(true)

          expect(actions.get_prayer_chain?).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: skipping the meditate_bead ritual: couldn't get your prayer chain.")
        end

        # lich-5's carried_named takes an item in any open container, even
        # one lying in the room.
        it 'gets no prayer chain from an open container lying in the room, and moves none into the supply container' do
          crate = feed_box('70009', 'a wooden crate')
          feed_shows(crate, feed_item('80011', 'a pale silver prayer bead chain', parent: crate))

          expect(actions.get_prayer_chain?).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRC).not_to have_received(:bput).with('get prayer chain', any_args)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the meditate_bead ritual: you carry no prayer chain.')
        end

        it 'gets by id a prayer chain two containers deep in the worn pack' do
          pouch = feed_box('70010', 'a small pouch', parent: pack)
          feed_shows(pouch, feed_item('80011', 'a pale silver prayer bead chain', parent: pouch))

          expect(actions.get_prayer_chain?).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80011')
        end

        it 'removes nothing and says so when both hands are full and the chain is worn' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: nil, relation: 'worn'))
          $left_hand = 'steel broadsword'
          $right_hand = 'target shield'

          expect(actions.get_prayer_chain?).to be(false)

          expect(fput_commands).not_to include('remove #80011')
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the meditate_bead ritual: both your hands are full, so the prayer chain can't be got."
          )
        end
      end

      describe '#incense' do
        # LIGHT's reply when the incense catches (2026-12-29 14:54:26).
        let(:lit_line) do
          "You strike a piece of black flint against a scarlet glaes pasabas inlaid with Eth'ral'khh symbols, " \
            'causing a shower of sparks over the burnt incense which smolders, then bursts into flames.'
        end

        before do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          allow(DRC).to receive(:bput).with('light my incense with flint', any_args).and_return(lit_line)
          # WAVE's line (2022-01-04 mat run, 21:45:35), the same at the altar
          # (the user, 2026-12-30); bput gives back the matched text.
          allow(DRC).to receive(:bput).with('wave incense at altar', any_args).and_return('You wave your burnt incense over ')
          # The lighter got by name counts by the hand, so the GET puts it
          # there (2022-01-04 mat run, 21:45:27).
          allow(DRC).to receive(:bput).with('get my pasabas', any_args) do
            holds_pasabas
            'You get'
          end
        end

        # The flint_lighter in the pack, as the feed lists it.
        def pasabas
          feed_item('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", parent: pack, noun: 'pasabas')
        end

        # The flint_lighter in the right hand.
        def holds_pasabas
          $right_hand = 'scarlet glaes pasabas'
          $hand_ids = { 'scarlet glaes pasabas' => '80012' }
          $hand_nouns = { 'scarlet glaes pasabas' => 'pasabas' }
        end

        it 'gets the lighter and the burnt incense by id, and finds the flint at hand without a TAP' do
          feed_shows(feed_item('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", parent: pack, noun: 'pasabas'),
                     feed_item('80001', 'some burnt incense', parent: pack),
                     feed_item('80006', 'a piece of black flint', parent: pack))

          expect(actions.incense).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80012')
          expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
          expect(DRCI).to have_received(:get_item?).with('#80001')
          expect(DRCI).not_to have_received(:inside?)
          expect(DRC).not_to have_received(:bput).with('lower my incense to ground', any_args)
          expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
        end

        # The ritual ended in STOW, so on a normal run the flint_lighter it
        # got went wherever STOW puts it, not back in the supply container.
        it 'puts the flint_lighter it got back in the supply container by id before it stows the hands' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80012') do
            holds_pasabas
            true
          end
          allow(DRCI).to receive(:put_away_item?).with('#80012', '#70001') do
            $right_hand = nil
            true
          end

          expect(actions.incense).to be(true)

          expect(DRCI).to have_received(:put_away_item?).with('#80012', '#70001').once.ordered
          expect(DRCI).to have_received(:stow_hands).ordered
          expect(DRCI).not_to have_received(:put_away_item?).with('#80012')
        end

        it 'leaves a flint_lighter that was already in hand to the stow, as before' do
          holds_pasabas
          feed_shows(feed_held('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", noun: 'pasabas'),
                     feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))

          expect(actions.incense).to be(true)

          expect(DRCI).not_to have_received(:put_away_item?).with('#80012', anything)
          expect(DRCI).to have_received(:stow_hands)
        end

        it 'says so when the flint_lighter it got cannot be put back in the supply container' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80012') do
            holds_pasabas
            true
          end
          allow(DRCI).to receive(:put_away_item?).with('#80012', '#70001').and_return(false)

          actions.incense

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your pasabas (flint_lighter) back in your traveler's pack (theurgy_supply_container); it goes wherever STOW puts it."
          )
        end

        # A kill while a GET by id waits for its reply left the item in
        # hand: it was recorded only after the reply.
        it 'records the lighter and the incense it gets by id before each GET is sent' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))
          recorded = {}
          allow(DRCI).to receive(:get_item?) do |ref, *|
            recorded[ref] = actions.supplies_taken[ref]&.dup
            true
          end

          actions.incense

          expect(recorded['#80012']).to eq(name: 'pasabas', label: 'pasabas (flint_lighter)', put_in: :supply, snuff: false)
          expect(recorded['#80001']).to eq(name: 'burnt incense', label: 'burnt incense', put_in: :supply, snuff: true)
        end

        it 'notes the incense as on the ground before LOWER is sent' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
          allow(DRCI).to receive(:exists?).with('flint').and_return(false)
          noted = :unset
          allow(DRC).to receive(:bput).with('lower my incense to ground', any_args) do
            noted = actions.incense_on_ground
            'You lower'
          end

          actions.incense

          expect(noted).to eq('#80001')
        end

        it 'picks the lowered incense up by id, puts it back and lights nothing when no flint can be got' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
          allow(DRCI).to receive(:exists?).with('flint').and_return(false)
          allow(DRCI).to receive(:get_item?).with('flint', '#70001').and_return(false)

          expect(actions.incense).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the incense ritual: you have no flint in your traveler's pack (theurgy_supply_container)."
          )
          # Got from the pack, then picked up off the ground.
          expect(DRCI).to have_received(:get_item?).with('#80001').twice
          expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
          expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
        end

        it 'tries a gone id once: the burnt stack whose get fails is not tried again for the fresh incense' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80009', 'some incense', parent: pack),
                     feed_item('80006', 'a piece of black flint', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80001').and_return(false)

          expect(actions.incense).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80001').once
          expect(DRCI).to have_received(:get_item?).with('#80009')
          expect(DRCI).to have_received(:put_away_item?).with('#80009', '#70001')
        end

        it 'says so, lights nothing and stows the lighter when no incense can be got' do
          holds_pasabas
          feed_shows(feed_held('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", noun: 'pasabas'))
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.incense).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the incense ritual: you have no incense in your traveler's pack (theurgy_supply_container)."
          )
          expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
          expect(DRCI).to have_received(:stow_hands)
        end

        # A kill with lit fresh incense in hand put it back unsnuffed: only
        # the burnt stack was recorded to be snuffed.
        it 'records fresh incense to be snuffed before it goes back however the run ends' do
          feed_shows(pasabas, feed_item('80009', 'some incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))

          actions.incense

          expect(actions.supplies_taken['#80009']).to include(snuff: true)
        end

        # Verbatim (player log, 2025-02-19 15:03:47): LIGHT on incense got
        # from the pack still burning. It burns, so it is waved.
        it 'waves incense LIGHT says is already lit' do
          feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))
          allow(DRC).to receive(:bput).with('light my incense with flint', any_args).and_return('But the fragrant incense is already lit.')

          expect(actions.incense).to be(true)

          expect(DRC).to have_received(:bput).with('light my incense with flint', any_args).once
          expect(DRC).to have_received(:bput).with('wave incense at altar', any_args)
          expect(DRC).not_to have_received(:message).with(/did not light/)
        end

        it 'gets the burnt stack before the fresh incense, whatever order the feed lists them in' do
          feed_shows(pasabas, feed_item('80009', 'some incense', parent: pack), feed_item('80001', 'some burnt incense', parent: pack),
                     feed_item('80006', 'a piece of black flint', parent: pack))

          expect(actions.incense).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80001')
          expect(DRCI).not_to have_received(:get_item?).with('#80009')
        end

        it 'gets a lighter kept in a closed bag by name, as before' do
          closed = feed_bag(id: '70002', long: 'a black leather backpack', closed: true)
          feed_shows(closed, feed_item('80012', 'a scarlet glaes pasabas', parent: closed, noun: 'pasabas'),
                     feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))

          actions.incense

          expect(DRC).to have_received(:bput).with('get my pasabas', any_args)
        end

        # #8670: the read names items by their whole noun. A carried item
        # whose noun only starts with the setting ("swordsman" for "sword")
        # used to send a GET by name, which could pick a sword up off the
        # floor, or the swordsman itself. With a read, the lighter is got by
        # id or not at all; a GET by name is left for no read, and goes out
        # as "get my ...".
        describe 'no GET by name when the read names no lighter (#8670)' do
          # A sword lying in the room: an unqualified GET would put it in hand.
          before do
            actions.instance_variable_set(:@flint_lighter, 'sword')
            allow(DRC).to receive(:bput).with('get sword', any_args) do
              $right_hand = 'steel sword'
              $hand_ids = { 'steel sword' => '90001' }
              $hand_nouns = { 'steel sword' => 'sword' }
              'You get a steel sword.'
            end
            allow(DRC).to receive(:bput).with('get my sword', any_args).and_return('What were you referring to?')
          end

          def incense_and_flint
            [feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack)]
          end

          it 'sends no GET for the lighter with a carried swordsman and a sword on the floor, and says to give the whole noun' do
            feed_shows(feed_item('80020', 'a plush blue-cloaked swordsman', parent: pack, noun: 'swordsman'), *incense_and_flint)

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:bput).with('get sword', any_args)
            expect(DRC).not_to have_received(:bput).with('get my sword', any_args)
            expect(DRCI).not_to have_received(:get_item?).with('#80020')
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the incense ritual: you carry no sword (flint_lighter, which must give the whole noun, e.g. sword, not swo).'
            )
          end

          it 'sends no GET at all without the swordsman, so the floor sword stays put' do
            feed_shows(*incense_and_flint)

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:bput).with('get my sword', any_args)
            expect(DRC).not_to have_received(:bput).with('get sword', any_args)
          end

          it 'still gets a carried sword by its id' do
            feed_shows(feed_item('80021', 'a steel sword', parent: pack, noun: 'sword'), *incense_and_flint)

            actions.incense

            expect(DRCI).to have_received(:get_item?).with('#80021')
            expect(DRC).not_to have_received(:bput).with('get my sword', any_args)
            expect(DRC).not_to have_received(:bput).with('get sword', any_args)
          end

          %w[swo my\ swo].each do |setting|
            it "sends no GET for the shortened name #{setting.inspect}, though a sword is carried" do
              actions.instance_variable_set(:@flint_lighter, setting)
              feed_shows(feed_item('80021', 'a steel sword', parent: pack, noun: 'sword'), *incense_and_flint)

              expect(actions.incense).to be(false)

              expect(DRC).not_to have_received(:bput).with('get my swo', any_args)
              expect(DRCI).not_to have_received(:get_item?).with('#80021')
            end
          end

          it 'with no read, gets "my sword" by name, never an unqualified GET' do
            actions.instance_variable_set(:@snapshot, nil)

            actions.incense

            expect(DRC).to have_received(:bput).with('get my sword', any_args)
            expect(DRC).not_to have_received(:bput).with('get sword', any_args)
          end
        end

        # R-06: with no lighter to strike the flint on, the ritual lit
        # nothing and still counted.
        it 'sends no GET for the lighter when the feed shows none carried, only one in a crate in the room, and skips the ritual' do
          crate = feed_box('70009', 'a wooden crate')
          feed_shows(crate, feed_item('80012', 'a scarlet glaes pasabas', parent: crate, noun: 'pasabas'),
                     feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack))

          expect(actions.incense).to be(false)

          expect(DRCI).not_to have_received(:get_item?).with('#80012')
          expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
          expect(DRC).to have_received(:message).with('Theurgy: skipping the incense ritual: you carry no pasabas (flint_lighter, which must give the whole noun, e.g. sword, not swo).')
          expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
        end

        # R-06: incense, flint and the lighter, each named once in the feed.
        describe 'a step that does not work' do
          def incense_and_flint
            [feed_item('80001', 'some burnt incense', parent: pack), feed_item('80006', 'a piece of black flint', parent: pack)]
          end

          # bput as lich-5 runs it: the line ends the wait only when one of
          # the patterns matches it, and bput gives the matched text;
          # otherwise the wait times out ("").
          def game_replies(command, line)
            allow(DRC).to receive(:bput).with(command, any_args) do |_command, *patterns|
              patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)&.[](0) || ''
            end
          end

          it 'skips the ritual and gets no incense when the lighter the feed lists cannot be got' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRCI).to receive(:get_item?).with('#80012').and_return(false)
            allow(DRCI).to receive(:exists?).with('#80012').and_return(true)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              "Theurgy: skipping the incense ritual: couldn't get your pasabas (flint_lighter) from a scuffed traveler's pack."
            )
            expect(DRCI).not_to have_received(:get_item?).with('#80001')
            expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'skips the ritual when the lighter got by name does not come to hand' do
            game_replies('get my pasabas', 'What were you referring to?')

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with('Theurgy: skipping the incense ritual: couldn\'t get your pasabas (flint_lighter) by name.')
            expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'sends no GET for the lighter, stows nothing, and says so, when both hands are full' do
            feed_shows(pasabas, *incense_and_flint)
            $left_hand = 'steel shield'
            $right_hand = 'broadsword'

            expect(actions.incense).to be(false)

            expect(DRCI).not_to have_received(:stow_hands)
            expect(DRCI).not_to have_received(:get_item?).with('#80012')
            expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
            expect(DRC).to have_received(:message).with(
              "Theurgy: skipping the incense ritual: both your hands are full, so your pasabas (flint_lighter) can't be got."
            )
          end

          it 'sends no GET by name for the lighter when both hands are full and the feed does not answer' do
            $left_hand = 'steel shield'
            $right_hand = 'broadsword'

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
          end

          it 'sends no GET for a lighter already in hand' do
            feed_shows(pasabas, *incense_and_flint)
            holds_pasabas

            expect(actions.incense).to be(true)

            expect(DRCI).not_to have_received(:get_item?).with('#80012')
            expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
          end

          it 'sends no bare GET and says so when flint_lighter is not set, and still lights' do
            actions.instance_variable_set(:@flint_lighter, nil)
            feed_shows(*incense_and_flint)

            expect(actions.incense).to be(true)

            expect(DRC).not_to have_received(:bput).with(/\Aget\s*\z/, any_args)
            expect(DRC).to have_received(:message).with(
              'Theurgy: flint_lighter is not set, so no lighter is got for the incense ritual: lighting it with what you hold.'
            )
            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'gives up after five tries that light nothing, puts the incense back and does not wave' do
            feed_shows(pasabas, *incense_and_flint)
            # Raises rather than spin when the loop has no bound (R-06).
            tries = 0
            allow(DRC).to receive(:bput).with('light my incense with flint', any_args) do
              tries += 1
              raise 'LIGHT sent 20 times: the lighting loop has no bound' if tries > 20

              'nothing happens'
            end
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(tries).to eq(5)
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: the incense did not light after 5 tries (the game said "nothing happens").'
            )
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
            expect(DRC).not_to have_received(:bput).with(/^wave/, any_args)
            expect(actions).not_to have_received(:fput).with(/^wave/)
            expect(actions).not_to have_received(:fput).with('snuff incense')
          end

          it 'counts a capitalised "Nothing happens" as a strike that lit nothing, and tries again' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('light my incense with flint', 'Nothing happens.')
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args).exactly(5).times
            expect(actions).not_to have_received(:fput).with('snuff incense')
          end

          # The LIGHT timed out: the incense may be burning, so it is
          # snuffed before it goes back, as before the reply was checked.
          it 'snuffs the incense, without waving, when LIGHT gets no reply theurgy knows' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('light my incense with flint', 'Some unrelated line.')
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(actions).to have_received(:fput).with('snuff incense').once
            expect(DRC).not_to have_received(:bput).with(/^wave/, any_args)
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
          end

          # DRCTH.wave_incense?'s list (lich-5 v5.27.0) has this refusal:
          # flint TAP finds but LIGHT can't use.
          it 'ends the ritual at once, without a snuff, when LIGHT gets "What were you referring to?"' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('light my incense with flint', 'What were you referring to?')
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args).once
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: the incense did not light (the game said "What were you referring to?").'
            )
            expect(actions).not_to have_received(:fput).with('snuff incense')
          end

          it 'ends the ritual without waving when the room is too dark to light the incense' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRC).to receive(:bput).with('light my incense with flint', any_args).and_return('much too dark in here to do that')
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args).once
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: the incense did not light (the game said "much too dark in here to do that").'
            )
            expect(actions).not_to have_received(:fput).with(/^wave/)
            expect(actions).not_to have_received(:fput).with('snuff incense')
          end

          it 'does not count a player saying "bursts into flames" as the incense lit' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('light my incense with flint', 'Mallory says, "It smolders, then bursts into flames."')

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: the incense did not light (no reply theurgy knows).'
            )
          end

          it 'puts the flint got for the lighting back and picks the incense up when the light fails' do
            feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
            flint_bought_with_no_id
            allow(DRC).to receive(:bput).with('light my incense with flint', any_args).and_return('much too dark in here to do that')

            expect(actions.incense).to be(false)

            expect(DRCI).to have_received(:put_away_item?).with('flint', '#70001')
            expect(DRCI).to have_received(:get_item?).with('#80001').twice
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
          end

          # Nothing was snuffed, so nothing burned away: a failed PUT with
          # the incense not in hand is not "used up".
          it 'says the incense is on the ground, and keeps its id, when it cannot be picked up after a failed light' do
            feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:exists?).with('flint').and_return(false)
            game_replies('light my incense with flint', 'It is much too dark in here to do that.')
            allow(DRCI).to receive(:get_item?).with('#80001').and_return(true, false)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              "Theurgy: left your incense on the ground here: it couldn't be picked up and put back in your traveler's pack " \
              '(theurgy_supply_container).'
            )
            expect(actions.gone_ids).not_to include('80001')
            expect(actions).not_to have_received(:fput).with('snuff incense')
          end

          it 'says the incense is on the ground when no flint can be got and the incense cannot be picked up' do
            feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:exists?).with('flint').and_return(false)
            allow(DRCI).to receive(:get_item?).with('flint', '#70001').and_return(false)
            allow(DRCI).to receive(:get_item?).with('#80001').and_return(true, false)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(/\ATheurgy: left your incense on the ground here/)
            expect(actions.gone_ids).not_to include('80001')
          end

          it 'names a failed PUT after a failed light, with the incense not in hand, and keeps its id' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRC).to receive(:bput).with('light my incense with flint', any_args).and_return('much too dark in here to do that')
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)
            allow(actions).to receive(:fput)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't put your incense back in your traveler's pack (theurgy_supply_container), and it is not in your hands."
            )
            expect(actions.gone_ids).not_to include('80001')
          end

          # Flint this run bought, with no id from the hand: the read lists
          # none, so only a get by name for the lighting finds it.
          def flint_bought_with_no_id
            actions.took_out('flint', 'flint')
          end

          # The flint got for the lighting: the incense is lowered to the
          # ground first, and its pick-up (the second GET by its id) fails.
          def incense_left_on_ground
            feed_shows(pasabas, feed_item('80001', 'some burnt incense', parent: pack))
            flint_bought_with_no_id
            allow(DRCI).to receive(:get_item?).with('#80001').and_return(true, false)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)
            allow(actions).to receive(:fput)
          end

          # At the altar any WAVE reply but a refusal counts, so a wave
          # with empty hands would count the ritual.
          it 'sends no WAVE and does not count the ritual when the lit incense cannot be picked up at the altar' do
            incense_left_on_ground

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:bput).with(/^wave/, any_args)
            expect(DRC).to have_received(:message).with(/\ATheurgy: left your incense on the ground here/)
          end

          # The snuff after a LIGHT with no reply theurgy knows does not make
          # incense left on the ground "used up".
          it 'says the incense is on the ground, and keeps its id, when it was snuffed and cannot be picked up' do
            incense_left_on_ground
            game_replies('light my incense with flint', 'Some unrelated line.')

            expect(actions.incense).to be(false)

            expect(actions).to have_received(:fput).with('snuff incense')
            expect(DRC).to have_received(:message).with(
              "Theurgy: left your incense on the ground here: it couldn't be picked up and put back in your traveler's pack " \
              '(theurgy_supply_container).'
            )
            expect(actions.gone_ids).not_to include('80001')
          end

          # A worn lighter, or one out of reach: GET's reply need not start
          # "You get", so the hand decides.
          it 'counts a lighter got by name that comes to hand whatever GET says' do
            allow(DRCI).to receive(:exists?).with('flint').and_return(true)
            allow(DRC).to receive(:bput).with('get my pasabas', any_args) do
              holds_pasabas
              ''
            end

            expect(actions.incense).to be(true)

            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
          end

          # lich-5 common-items.rb get_item_unsafe: "You get a startling
          # sensation" matches /^You get/.
          it 'does not count a lighter got by name that is not in hand after a GET reply starting "You get"' do
            game_replies('get my pasabas', 'You get a startling sensation as the arcane energy courses through you.')

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'stows the hands when the lighter cannot be got' do
            game_replies('get my pasabas', 'What were you referring to?')

            actions.incense

            expect(DRCI).to have_received(:stow_hands)
          end

          it 'leaves full hands alone when the lighter cannot be got for them' do
            $left_hand = 'steel shield'
            $right_hand = 'broadsword'

            actions.incense

            expect(DRCI).not_to have_received(:stow_hands)
          end

          it 'names the container the lighter could not be got from' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRCI).to receive(:get_item?).with('#80012').and_return(false)
            allow(DRCI).to receive(:exists?).with('#80012').and_return(true)

            actions.incense

            expect(DRC).to have_received(:message).with(
              "Theurgy: skipping the incense ritual: couldn't get your pasabas (flint_lighter) from a scuffed traveler's pack."
            )
          end

          it 'names both the container and the get by name when both were tried for the lighter' do
            feed_shows(pasabas)

            expect(actions.lighter_unget_reason(['80012'], true)).to eq(
              "couldn't get your pasabas (flint_lighter) from a scuffed traveler's pack, or by name."
            )
          end

          describe '#pick_up_incense' do
            it 'counts the incense picked up by its id only when it is in hand' do
              allow(DRCI).to receive(:get_item?).with('#80001').and_return(false)

              expect(actions.pick_up_incense('#80001')).to be(false)
            end

            it 'picks up incense got by name with a get by name' do
              actions.pick_up_incense('incense')

              expect(DRCI).to have_received(:get_item?).with('incense')
            end

            # OSXLich-Doug's #8650 review: the note was cleared before the
            # GET, so a run stopped while it waited left the incense on the
            # ground unsaid.
            it 'still notes the incense on the ground while the GET waits, and clears it once the GET answers' do
              actions.incense_on_ground = '#80001'
              noted_during_get = nil
              allow(DRCI).to receive(:get_item?).with('#80001') do
                noted_during_get = actions.incense_on_ground
                true
              end

              actions.pick_up_incense('#80001')

              expect(noted_during_get).to eq('#80001')
              expect(actions.incense_on_ground).to be_nil
            end

            it 'says the incense was left on the ground when the run is stopped while the GET waits' do
              actions.incense_on_ground = '#80001'
              allow(DRCI).to receive(:get_item?).with('#80001') { raise Interrupt }

              expect { actions.pick_up_incense('#80001') }.to raise_error(Interrupt)
              actions.say_incense_left_on_ground

              expect(DRC).to have_received(:message).with(/left your burnt incense on the ground here/)
            end
          end

          describe 'on the prayer mat' do
            before do
              actions.instance_variable_set(:@prayer_mat, 'prayer tapestry')
              feed_shows(pasabas, *incense_and_flint)
            end

            # 2026-12-29 14:54:29, with no mat laid out (log 275-276).
            it 'returns false and says so when the wave gets "I do not understand what you mean."' do
              game_replies('wave incense at prayer tapestry', 'I do not understand what you mean.')

              expect(actions.incense).to be(false)

              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the incense ritual: waving the incense at your prayer tapestry did not work ' \
                '(the game said "I do not understand what you mean.").'
              )
              expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
            end

            it 'counts the wave on its own line' do
              game_replies('wave incense at prayer tapestry',
                           'You wave your burnt incense over a woven dark green pine-needle prayer mat bound together by coarse ' \
                           'wolverine-hair yarn.  Wisps of smoke trail down onto the prayer mat, joining together to form a light ' \
                           'haze before fading out entirely.')

              expect(actions.incense).to be(true)
            end

            it 'does not count a wave with no reply theurgy knows' do
              expect(actions.incense).to be(false)

              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the incense ritual: waving the incense at your prayer tapestry did not work (no reply theurgy knows).'
              )
            end
          end

          # The user (2026-12-30): "incense waving is the same at a prayer mat
          # as at an altar." So at the altar, too, only the wave's own line
          # counts.
          it 'does not count a wave at the altar with no reply theurgy knows, and says so' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRC).to receive(:bput).with('wave incense at altar', any_args).and_return('')

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: waving the incense at the altar did not work (no reply theurgy knows).'
            )
          end

          # 2022-01-04 mat run, 21:45:35: the mat's line, which the user says
          # the altar gives too.
          it 'counts a wave at the altar on the same line as on the mat' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('wave incense at altar',
                         'You wave your burnt incense over a woven dark green pine-needle prayer mat bound together by coarse ' \
                         'wolverine-hair yarn.  Wisps of smoke trail down onto the prayer mat, joining together to form a light ' \
                         'haze before fading out entirely.')

            expect(actions.incense).to be(true)
          end

          it 'ends the ritual when the wave at the altar is refused' do
            feed_shows(pasabas, *incense_and_flint)
            game_replies('wave incense at altar', 'I do not understand what you mean.')

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: waving the incense at the altar did not work (the game said "I do not understand what you mean.").'
            )
          end

          # The last part burns out with the snuff (player log, 2026-12-29
          # ~17:22): the PUT then gets "What were you referring to?".
          it 'says nothing when the incense is used up and the PUT finds none' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)

            expect(actions.incense).to be(true)

            expect(DRC).not_to have_received(:message).with(/incense/)
            expect(actions.gone_ids).to include('80001')
          end

          it 'says so when the incense could not be put back and is still in hand' do
            feed_shows(pasabas, *incense_and_flint)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)
            $left_hand = 'burnt incense'
            $hand_ids = { 'burnt incense' => '80001' }
            $hand_nouns = { 'burnt incense' => 'incense' }

            expect(actions.incense).to be(true)

            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't put your incense back in your traveler's pack (theurgy_supply_container)."
            )
          end
        end

        it 'taps for burnt incense and gets it first, by name, when the feed does not answer' do
          allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(true)
          allow(DRCI).to receive(:exists?).with('flint').and_return(true)

          expect(actions.incense).to be(true)

          expect(DRCI).to have_received(:get_item?).with('burnt incense', '#70001')
          expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
          expect(DRCI).to have_received(:put_away_item?).with('incense', '#70001')
        end

        # theurgy_lighter: a lighter (Elanthipedia [[Item type is::Lighter]],
        # e.g. a crocodile) lights the incense in place of flint. Verbatim
        # game lines from the 2026-12-29 tests:
        describe 'with theurgy_lighter set' do
          include GameLineFeed

          # Player log, 2026-12-29.
          croc_lit_burnt = "You quickly flick the switch on the back of the crocodile, pointing it at some burnt incense as flames " \
                           "shoot out the creature's mouth, making the incense quickly catch fire."
          # Player log, 2026-12-29.
          croc_lit_fragrant = 'You quickly flick the switch on the back of the crocodile, pointing it at a stick of fragrant incense as ' \
                              "flames shoot out the creature's mouth, making the incense quickly catch fire."
          # Player log, 2026-12-29.
          already_burning = "That's already burning!"
          # Player log, 2026-12-29.
          not_holding = 'It might help if you were holding it.'
          # Another player lighting in the same room, as the room sees it
          # (a player log, 2026-12-29).
          other_player_lit = 'Mallory points his golden crocodile at some burnt incense and a flame shoots from the ' \
                             "creature's mouth, making the incense quickly catch fire."
          # Player log, 2026-12-29, the wave after the lighting.
          silk_mat_wave = 'You wave your burnt incense over a shadowy black silk prayer mat painted with the image of a brilliant ' \
                          'silver wolf.  Wisps of smoke trail down onto the prayer mat, joining together to form a light haze ' \
                          'before fading out entirely.'

          let(:point) { 'point my crocodile at my incense' }

          before do
            actions.instance_variable_set(:@theurgy_lighter, 'crocodile')
            allow(actions).to receive(:fput)
            allow(actions).to receive(:at_hand?).with('flint').and_return(true)
          end

          # The crocodile as the feed lists it ("a small golden crocodile,
          # which is in a scuffed traveler's pack", a player log).
          def crocodile(parent:, id: '80020')
            feed_item(id, 'a small golden crocodile', parent: parent)
          end

          def burnt_incense
            feed_item('80001', 'some burnt incense', parent: pack)
          end

          # POINT gets +line+ back as lich-5's bput reads it ('' when no
          # pattern matches it: the timeout).
          def point_replies(line)
            allow(DRC).to receive(:bput).with(point, any_args) { |_command, *patterns| game_reply([line], patterns) }
          end

          it 'lights the incense with the crocodile got by id from the pack, puts it back by id, and waves' do
            feed_shows(crocodile(parent: pack), burnt_incense)
            point_replies(croc_lit_burnt)

            expect(actions.incense).to be(true)

            expect(DRCI).to have_received(:get_item?).with('#80020')
            expect(DRC).to have_received(:bput).with(point, any_args)
            expect(DRCI).to have_received(:put_away_item?).with('#80020', '#70001')
            expect(DRC).to have_received(:bput).with('wave incense at altar', any_args)
            expect(actions).to have_received(:fput).with('snuff incense')
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
          end

          it 'neither gets the flint_lighter nor strikes flint when the crocodile lights the incense' do
            feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
            point_replies(croc_lit_burnt)

            actions.incense

            expect(DRCI).not_to have_received(:get_item?).with('#80012')
            expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
            expect(DRC).not_to have_received(:bput).with('lower my incense to ground', any_args)
          end

          {
            'the burnt incense catching'           => croc_lit_burnt,
            'a stick of fragrant incense catching' => croc_lit_fragrant,
            'incense already burning'              => already_burning
          }.each do |label, line|
            it "counts #{label} as lit and waves it on the mat" do
              actions.instance_variable_set(:@prayer_mat, 'prayer mat')
              feed_shows(crocodile(parent: pack), burnt_incense)
              point_replies(line)
              allow(DRC).to receive(:bput).with('wave incense at prayer mat', any_args) { |_c, *p| game_reply([silk_mat_wave], p) }

              expect(actions.incense).to be(true)

              expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
            end
          end

          [not_holding, 'What were you referring to?'].each do |refusal|
            it "says so and lights the incense with flint, without a snuff first, when POINT gets #{refusal.inspect}" do
              feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
              point_replies(refusal)

              expect(actions.incense).to be(true)

              expect(DRC).to have_received(:message).with(
                "Theurgy: trying flint for the incense instead: it did not light with your crocodile (theurgy_lighter) (the game said \"#{refusal}\")."
              )
              expect(DRCI).to have_received(:put_away_item?).with('#80020', '#70001')
              expect(DRCI).to have_received(:get_item?).with('#80012')
              expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
              expect(actions).to have_received(:fput).with('snuff incense').once
            end
          end

          # The burnt incense got by id, in the left hand.
          def holds_burnt_incense
            allow(DRCI).to receive(:get_item?).with('#80001') do
              $left_hand = 'burnt incense'
              $hand_ids = { 'burnt incense' => '80001' }
              $hand_nouns = { 'burnt incense' => 'incense' }
              true
            end
          end

          # Anchored on "You": the room line of another player's lighter
          # names the same "making the incense quickly catch fire".
          it "does not count another player's lighting in the room as lit: snuffs in case, then lights the incense still in hand with flint" do
            feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
            holds_burnt_incense
            point_replies(other_player_lit)

            expect(actions.incense).to be(true)

            expect(DRC).to have_received(:message).with(
              'Theurgy: trying flint for the incense instead: it did not light with your crocodile (theurgy_lighter) (no reply theurgy knows).'
            )
            expect(actions).to have_received(:fput).with('snuff incense').twice
            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'sends no GET for the crocodile when the feed shows none carried, and lights with flint' do
            feed_shows(pasabas, burnt_incense)

            expect(actions.incense).to be(true)

            expect(DRC).not_to have_received(:bput).with(point, any_args)
            expect(DRC).to have_received(:message).with(
              'Theurgy: trying flint for the incense instead: you carry no crocodile (theurgy_lighter, which must give the whole noun, e.g. sword, not swo).'
            )
            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
          end

          it 'names the container when the crocodile the feed lists cannot be got, and lights with flint' do
            feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
            allow(DRCI).to receive(:get_item?).with('#80020').and_return(false)
            allow(DRCI).to receive(:exists?).with('#80020').and_return(true)

            expect(actions.incense).to be(true)

            expect(DRC).not_to have_received(:bput).with(point, any_args)
            expect(DRC).to have_received(:message).with(
              "Theurgy: trying flint for the incense instead: couldn't get your crocodile (theurgy_lighter) from a scuffed traveler's pack."
            )
            expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
          end

          [%w[pouch pack], %w[pack pouch]].each do |order|
            it "gets the crocodile from the supply container before one carried elsewhere (feed lists the #{order.join(' one, then the ')} one)" do
              pouch = feed_bag(id: '70005', long: 'a leather pouch')
              crocodiles = { 'pouch' => crocodile(parent: pouch, id: '80021'), 'pack' => crocodile(parent: pack) }
              feed_shows(pouch, *crocodiles.values_at(*order), burnt_incense)
              point_replies(croc_lit_burnt)

              actions.incense

              expect(DRCI).to have_received(:get_item?).with('#80020')
              expect(DRCI).not_to have_received(:get_item?).with('#80021')
            end
          end

          it 'gets a crocodile carried in another container by id and puts it back there' do
            pouch = feed_bag(id: '70005', long: 'a leather pouch')
            feed_shows(pouch, crocodile(parent: pouch, id: '80021'), burnt_incense)
            point_replies(croc_lit_burnt)

            expect(actions.incense).to be(true)

            expect(DRCI).to have_received(:get_item?).with('#80021')
            expect(DRCI).to have_received(:put_away_item?).with('#80021', '#70005')
          end

          it 'gets no crocodile lying in an open crate in the room' do
            crate = feed_box('70009', 'a wooden crate')
            feed_shows(crate, crocodile(parent: crate), burnt_incense)

            actions.incense

            expect(DRCI).not_to have_received(:get_item?).with('#80020')
            expect(DRC).not_to have_received(:bput).with(point, any_args)
          end

          it 'sends no GET and puts nothing back for a crocodile already in hand' do
            feed_shows(burnt_incense, feed_held('80020', 'a small golden crocodile'))
            $right_hand = 'small golden crocodile'
            $hand_ids = { 'small golden crocodile' => '80020' }
            $hand_nouns = { 'small golden crocodile' => 'crocodile' }
            point_replies(croc_lit_burnt)

            expect(actions.incense).to be(true)

            expect(DRCI).not_to have_received(:get_item?).with('#80020')
            # Both forms: a PUT into a container, and the one-argument STOW.
            expect(DRCI).not_to have_received(:put_away_item?).with('#80020', anything)
            expect(DRCI).not_to have_received(:put_away_item?).with('#80020')
          end

          # With no read, the hands decide by name, and DRCI.held_id knows no
          # dot form: "golden.crocodile" matched no held crocodile.
          it 'knows a dot-form theurgy_lighter already in hand when the feed is silent' do
            actions.instance_variable_set(:@snapshot, nil)
            $right_hand = 'small golden crocodile'
            $hand_ids = { 'small golden crocodile' => '80020' }
            $hand_nouns = { 'small golden crocodile' => 'crocodile' }

            expect(actions.held_setting_id('golden.crocodile')).to eq('80020')
          end

          it 'says so and still waves when the crocodile cannot be put back' do
            feed_shows(crocodile(parent: pack), burnt_incense)
            point_replies(croc_lit_burnt)
            allow(DRCI).to receive(:put_away_item?).with('#80020', '#70001').and_return(false)

            expect(actions.incense).to be(true)

            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't put your crocodile (theurgy_lighter) back in a scuffed traveler's pack."
            )
          end

          context 'when the feed does not answer' do
            it 'gets the crocodile by name from the supply container and puts it back there' do
              point_replies(croc_lit_burnt)

              expect(actions.incense).to be(true)

              expect(DRCI).to have_received(:get_item?).with('crocodile', '#70001')
              expect(DRCI).to have_received(:put_away_item?).with('crocodile', '#70001')
            end

            it 'gets a crocodile kept elsewhere by name and stows it after' do
              allow(DRCI).to receive(:get_item?).with('crocodile', '#70001').and_return(false)
              point_replies(croc_lit_burnt)

              expect(actions.incense).to be(true)

              expect(DRCI).to have_received(:get_item?).with('crocodile')
              expect(DRCI).to have_received(:put_away_item?).with('crocodile')
            end

            it 'names the supply container when the crocodile got from it by name cannot be put back' do
              point_replies(croc_lit_burnt)
              allow(DRCI).to receive(:put_away_item?).with('crocodile', '#70001').and_return(false)

              expect(actions.incense).to be(true)

              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't put your crocodile (theurgy_lighter) back in your traveler's pack (theurgy_supply_container)."
              )
            end

            it 'says so when the crocodile got by name from elsewhere cannot be stowed' do
              allow(DRCI).to receive(:get_item?).with('crocodile', '#70001').and_return(false)
              allow(DRCI).to receive(:put_away_item?).with('crocodile').and_return(false)
              point_replies(croc_lit_burnt)

              expect(actions.incense).to be(true)

              expect(DRC).to have_received(:message).with("Theurgy: couldn't stow your crocodile (theurgy_lighter).")
            end

            it 'sends no GET by name for the crocodile with both hands full' do
              $right_hand = 'broadsword'
              allow(DRCI).to receive(:get_item?).with('incense', '#70001') do
                $left_hand = 'burnt incense'
                true
              end

              expect(actions.incense).to be(false)

              expect(DRCI).not_to have_received(:get_item?).with('crocodile', anything)
              expect(DRCI).not_to have_received(:get_item?).with('crocodile')
              expect(DRC).to have_received(:message).with(
                "Theurgy: trying flint for the incense instead: both your hands are full, so your crocodile (theurgy_lighter) can't be got."
              )
            end

            # Once lit, the "fragrant incense" is "burnt incense" (player log, 2026-12-29
            # 17:22): the stick got by name is named by its id in hand after.
            it 'puts the incense got by name back by the id in hand after the lighting' do
              allow(DRCI).to receive(:get_item?).with('incense', '#70001') do
                $left_hand = 'burnt incense'
                $hand_ids = { 'burnt incense' => '80009' }
                $hand_nouns = { 'burnt incense' => 'incense' }
                true
              end
              point_replies(croc_lit_fragrant)

              expect(actions.incense).to be(true)

              expect(DRCI).to have_received(:put_away_item?).with('#80009', '#70001')
            end
          end

          # The last part burns away with the snuff (player log, 2026-12-29:
          # the PUT got "What were you referring to?").
          it 'counts the put-away done, and says nothing, when the snuff used the incense up' do
            feed_shows(crocodile(parent: pack), burnt_incense)
            point_replies(croc_lit_burnt)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)

            expect(actions.incense).to be(true)

            expect(DRC).not_to have_received(:message)
            expect(actions.gone_ids).to include('80001')
          end

          # The snuff after a POINT reply theurgy doesn't know can burn the
          # last part away too: the stick is used up, so neither a put-back
          # alarm nor a flint lighting of incense that is gone.
          it 'counts incense the snuff after an unknown POINT reply used up as done, and lights no flint' do
            feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
            point_replies(other_player_lit)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).once
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the incense ritual: it did not light with your crocodile (theurgy_lighter) (no reply theurgy knows), and the snuff used the incense up.'
            )
            expect(DRCI).not_to have_received(:get_item?).with('#80012')
            expect(DRC).not_to have_received(:bput).with('light my incense with flint', any_args)
            expect(actions.gone_ids).to include('80001')
          end

          it 'says nothing false when the snuff used the incense up and no flint_lighter is carried' do
            feed_shows(crocodile(parent: pack), burnt_incense)
            point_replies(other_player_lit)
            allow(DRCI).to receive(:put_away_item?).with('#80001', '#70001').and_return(false)

            expect(actions.incense).to be(false)

            expect(DRC).not_to have_received(:message).with(/skipping|couldn't put your incense|did not light \(/)
            expect(actions.gone_ids).to include('80001')
          end

          it 'walks to the altar or prayer mat first, and gets nothing and points nothing when the walk fails' do
            feed_shows(crocodile(parent: pack), burnt_incense)
            allow(actions).to receive(:walk_to_altar_or_prayer_mat).with(:incense).and_return(false)

            expect(actions.incense).to be(false)

            expect(DRCI).not_to have_received(:get_item?)
            expect(DRC).not_to have_received(:bput).with(point, any_args)
          end

          it 'stows the hands and points nothing when there is no incense' do
            feed_shows(crocodile(parent: pack))
            allow(DRCI).to receive(:get_item?).with('incense', '#70001').and_return(false)
            allow(DRCI).to receive(:stow_hands)

            expect(actions.incense).to be(false)

            expect(DRCI).to have_received(:stow_hands)
            expect(DRC).not_to have_received(:bput).with(point, any_args)
          end

          it 'puts the incense back and stows the hands when neither the crocodile nor the flint_lighter is carried' do
            feed_shows(burnt_incense)
            allow(DRCI).to receive(:stow_hands)

            expect(actions.incense).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the incense ritual: you carry no pasabas (flint_lighter, which must give the whole noun, e.g. sword, not swo).'
            )
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
            expect(DRCI).to have_received(:stow_hands)
          end

          # A closed bag: the feed lists what is in it, but only a get by
          # name reaches it.
          it 'gets a crocodile the feed lists in a closed bag by name' do
            closed = feed_bag(id: '70002', long: 'a black leather backpack', closed: true)
            feed_shows(closed, crocodile(parent: closed), burnt_incense)
            point_replies(croc_lit_burnt)

            expect(actions.incense).to be(true)

            expect(DRCI).to have_received(:get_item?).with('crocodile', '#70001')
          end

          # supply_items: the parser takes one adjective; the read and the
          # hands match the setting by its last word, the noun.
          it 'points the crocodile by its noun when theurgy_lighter names it with adjectives' do
            actions.instance_variable_set(:@theurgy_lighter, 'small golden crocodile')
            feed_shows(crocodile(parent: pack), burnt_incense)
            point_replies(croc_lit_burnt)

            expect(actions.incense).to be(true)

            expect(DRCI).to have_received(:get_item?).with('#80020')
            expect(DRC).to have_received(:bput).with(point, any_args)
          end

          it 'gets no lighter of either kind with both hands full, puts the incense back and skips the ritual' do
            feed_shows(pasabas, crocodile(parent: pack), burnt_incense)
            $right_hand = 'broadsword'
            allow(DRCI).to receive(:get_item?).with('#80001') do
              $left_hand = 'burnt incense'
              true
            end

            expect(actions.incense).to be(false)

            expect(DRCI).not_to have_received(:get_item?).with('#80020')
            expect(DRCI).not_to have_received(:get_item?).with('#80012')
            expect(DRC).to have_received(:message).with(
              "Theurgy: trying flint for the incense instead: both your hands are full, so your crocodile (theurgy_lighter) can't be got."
            )
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
          end

          ['', '  ', nil].each do |blank|
            it "lights with flint as before, and sends no POINT, when theurgy_lighter is #{blank.inspect}" do
              actions.instance_variable_set(:@theurgy_lighter, blank)
              feed_shows(pasabas, crocodile(parent: pack), burnt_incense)

              expect(actions.incense).to be(true)

              expect(DRC).not_to have_received(:bput).with(/^point/, any_args)
              expect(DRCI).not_to have_received(:get_item?).with('#80020')
              expect(DRC).to have_received(:bput).with('light my incense with flint', any_args)
            end
          end
        end
      end

      describe '#commune_truffenyi' do
        it 'gets the taffelberries by id, and picks them up again by id after a refused commune' do
          DRSpells._set_known_spells({})
          feed_shows(feed_item('80013', 'some sugar-dipped taffelberries', parent: pack))
          allow(DRC).to receive(:bput).with('commune truffenyi', any_args).and_return('completed this commune too recently')
          allow(DRC).to receive(:right_hand).and_return('sugar-dipped taffelberries')

          expect(actions.commune_truffenyi).to be(false)

          expect(DRCI).not_to have_received(:inside?)
          expect(DRCI).to have_received(:get_item?).with('#80013')
          commands = fput_commands
          expect(commands).to include('get #80013')
          expect(commands).not_to include('get taffelberries')
          expect(DRCI).to have_received(:put_away_item?).with('#80013', '#70001')
        end

        it "says it couldn't get the taffelberries and skips the attempt when Glythtide's Gift is unknown" do
          DRSpells._set_known_spells({})
          feed_shows(feed_item('80013', 'some sugar-dipped taffelberries', parent: pack))
          allow(DRCI).to receive(:get_item?).and_return(false)
          allow(DRCI).to receive(:exists?).with('#80013').and_return(true)

          expect(actions.commune_truffenyi).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the Truffenyi commune: couldn't get the taffelberries from your traveler's pack (theurgy_supply_container)."
          )
          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).not_to have_received(:bput).with('commune truffenyi', any_args)
        end

        it "casts Glythtide's Gift on the same attempt when the taffelberries the feed lists can't be got" do
          DRSpells._set_known_spells({ "Glythtide's Gift" => true })
          feed_shows(feed_item('80013', 'some sugar-dipped taffelberries', parent: pack))
          allow(DRCI).to receive(:get_item?).and_return(false)
          allow(DRCI).to receive(:exists?).with('#80013').and_return(true)

          actions.commune_truffenyi

          expect(DRCA).to have_received(:cast_spell).with(hash_including('cast' => 'cast drink'), anything)
          expect(DRC).not_to have_received(:message).with(/taffelberries/)
        end
      end

      describe '#commune_kertigen' do
        before do
          allow(DRC).to receive(:right_hand).and_return('holy oil')
          allow(DRC).to receive(:bput).with(/\Asprinkle oil on /, any_args).and_return('You sprinkle yourself')
          allow(DRC).to receive(:bput).with('commune kertigen', any_args).and_return('The thick smell of ozone fills your nostrils')
        end

        it 'gets plain oil to bless by id, not by the name "some oil"' do
          DRSpells._set_known_spells({ 'Bless' => true })
          feed_shows(feed_item('80014', 'some oil', parent: pack))

          expect(actions.commune_kertigen).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80014')
          expect(DRCI).not_to have_received(:get_item?).with('some oil', anything)
          expect(DRCI).to have_received(:put_away_item?).with('#80014', '#70001')
        end

        it 'uses the holy oil the feed lists, with no TAP for it' do
          DRSpells._set_known_spells({})
          feed_shows(feed_item('80015', 'some holy oil', parent: pack))

          expect(actions.commune_kertigen).to be(true)

          expect(DRCI).not_to have_received(:inside?)
          expect(DRCI).to have_received(:get_item?).with('#80015')
          expect(DRCA).not_to have_received(:cast_spell)
        end

        it 'taps for holy oil in the worn pack by its id when the feed does not answer' do
          DRSpells._set_known_spells({})
          allow(DRCI).to receive(:inside?).with('holy oil', '#70001').and_return(true)

          expect(actions.commune_kertigen).to be(true)

          expect(DRCI).not_to have_received(:inside?).with('holy oil', "traveler's pack")
          expect(DRCI).to have_received(:get_item?).with('holy oil', '#70001')
        end

        it 'says so and casts nothing when no plain oil can be got' do
          DRSpells._set_known_spells({ 'Bless' => true })
          feed_shows
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.commune_kertigen).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the Kertigen commune: you have no oil in your traveler's pack (theurgy_supply_container)."
          )
          expect(DRCA).not_to have_received(:cast_spell)
        end

        it 'blesses plain oil on the same attempt when the holy oil the feed lists is gone and Bless is known' do
          DRSpells._set_known_spells({ 'Bless' => true })
          feed_shows(feed_item('80015', 'some holy oil', parent: pack), feed_item('80016', 'some oil', parent: pack))
          allow(DRCI).to receive(:get_item?).with('#80015').and_return(false)
          allow(DRCI).to receive(:get_item?).with('#80016').and_return(true)

          expect(actions.commune_kertigen).to be(true)

          expect(DRCA).to have_received(:cast_spell).with(hash_including('cast' => 'cast oil'), anything)
          expect(DRC).not_to have_received(:message).with(/holy oil/)
        end
      end

      describe '#bathe' do
        it 'says which herb is missing, walks back out and does not wait for the bath' do
          allow(DRCI).to receive(:get_item?).with('sage', '#70001').and_return(false)
          allow(actions).to receive(:move)

          expect(actions.bathe).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the bathe ritual: you have no sage in your traveler's pack (theurgy_supply_container)."
          )
          expect(actions).to have_received(:move).with('out')
          expect(actions).not_to have_received(:matchtimeout)
          expect(DRCI).to have_received(:stow_hands)
        end
      end

      # Shopping after the read adds stock the read doesn't list; the hand
      # gave each purchase's id, so the recheck before each commune needs
      # no count by name.
      describe '#perform_commune' do
        it 'communes with oil bought after the startup read, which the read does not list, with no COUNT' do
          feed_shows
          kertigen = { name: :kertigen, method: :commune_kertigen, items: [{ name: 'oil', stackable: true }] }
          actions.instance_variable_set(:@communes, [kertigen])
          actions.took_out('#90003', 'oil')
          allow(DRCI).to receive(:count_item_parts)
          allow(actions).to receive(:commune_kertigen).and_return(true)

          expect(actions.perform_commune(kertigen)).to be(true)

          expect(actions.instance_variable_get(:@communes)).to eq([kertigen])
          expect(DRCI).not_to have_received(:count_item_parts)
        end
      end

      describe 'the water holder' do
        it 'gets the water holder by the id the feed lists and puts it back by id' do
          actions.instance_variable_set(:@water_holder, 'chalice')
          actions.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
          allow(actions).to receive(:holy_water?).and_return(true)
          allow(DRC).to receive(:bput).with('clean altar with holy water', any_args)
                                      .and_return('You begin to wash a black obsidian altar with your holy water.')
          allow(actions).to receive(:matchtimeout)
            .and_return('You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.')
          feed_shows(feed_item('80040', 'a silver chalice', parent: pack))

          expect(actions.clean_altar).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80040')
          expect(DRCI).not_to have_received(:get_item?).with('chalice', anything)
          expect(DRCI).to have_received(:put_away_item?).with('#80040', '#70001')
        end

        it 'gets and puts the water holder by name when the feed does not answer' do
          actions.instance_variable_set(:@water_holder, 'chalice')

          actions.holy_water?('the clean_altar ritual')

          expect(DRCI).to have_received(:get_item?).with('chalice', '#70001')
          expect(DRCI).to have_received(:put_away_item?).with('chalice', '#70001')
        end

        describe 'the startup holy water check' do
          before do
            actions.instance_variable_set(:@water_holder, 'chalice')
            actions.instance_variable_set(:@item_info, {})
            actions.instance_variable_set(:@rituals, [{ method: :clean_altar, items: [] }, { method: :tithe, items: [] }])
            actions.instance_variable_set(:@communes, [{ name: :tamsine, method: :commune_tamsine, items: [] }])
            allow(DRCI).to receive(:get_item?).with('chalice', '#70001').and_return(false)
          end

          def planned_steps
            (actions.instance_variable_get(:@rituals) + actions.instance_variable_get(:@communes)).map { |s| s[:name] || s[:method] }
          end

          # The holder can't come back mid-run, so the steps that need it are
          # not retried (GET and a skip line each) before every ritual.
          it 'skips the steps that need holy water for the run when the read shows no holder and the get by name fails' do
            feed_shows

            actions.ensure_holy_water

            expect(planned_steps).to eq(%i[tithe])
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the steps that need holy water (clean_altar, Tamsine commune): ' \
              "you have no chalice in your traveler's pack (theurgy_supply_container)."
            )
          end

          it 'keeps the steps, getting nothing, when the read shows holy water in the holder' do
            chalice = feed_item('80040', 'a silver chalice', parent: pack)
            feed_shows(chalice, feed_item('80041', 'some holy water', parent: chalice))

            actions.ensure_holy_water

            expect(planned_steps).to eq(%i[clean_altar tithe tamsine])
            expect(DRCI).not_to have_received(:get_item?)
          end

          it 'keeps the steps when the feed does not answer' do
            actions.ensure_holy_water

            expect(planned_steps).to eq(%i[clean_altar tithe tamsine])
          end

          it 'keeps the steps when both hands are full, so no get was tried' do
            feed_shows
            $left_hand = 'steel shield'
            $right_hand = 'broadsword'

            actions.ensure_holy_water

            expect(planned_steps).to eq(%i[clean_altar tithe tamsine])
          end
        end

        # R-07: the holder's GET, its use and its PUT went unchecked in
        # every step that holds it.
        describe 'a step that holds it' do
          let(:chalice) { feed_item('80040', 'a cut crystal chalice wrapped with silver wire', parent: pack, noun: 'chalice') }

          before do
            actions.instance_variable_set(:@water_holder, 'chalice')
            actions.instance_variable_set(:@data, { 'altar' => { 'id' => 1 }, 'dirt_foraging' => { 'id' => 5 } })
            allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)
            allow(DRCI).to receive(:exists?).and_return(true)
            allow(actions).to receive(:checkname).and_return('Tester')
            feed_shows(chalice, feed_item('80041', 'some holy water', parent: chalice))
          end

          # bput as lich-5 runs it: the line ends the wait only when one of
          # the patterns matches it, and bput gives the matched text;
          # otherwise the wait times out ("").
          def game_replies(command, line)
            allow(DRC).to receive(:bput).with(command, any_args) do |_command, *patterns|
              patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)&.[](0) || ''
            end
          end

          def holder_cannot_be_got
            allow(DRCI).to receive(:get_item?).with('#80040').and_return(false)
            allow(DRCI).to receive(:get_item?).with('chalice', '#70001').and_return(false)
          end

          it 'skips clean_altar when the holder cannot be got' do
            holder_cannot_be_got

            expect(actions.clean_altar).to be(false)

            expect(DRC).to have_received(:message).with(
              "Theurgy: skipping the clean_altar ritual: couldn't get the chalice from your traveler's pack (theurgy_supply_container)."
            )
            expect(DRC).not_to have_received(:bput).with('clean altar with holy water', any_args)
          end

          it 'skips clean_altar, before walking, when the holder has no holy water' do
            feed_shows(chalice)

            expect(actions.clean_altar).to be(false)

            expect(DRC).to have_received(:message).with('Theurgy: skipping the clean_altar ritual: your chalice (water_holder) has no holy water.')
            expect(actions).not_to have_received(:safe_walk_to)
          end

          it 'skips clean_altar when the holder cannot be got again after the check, with no read' do
            actions.instance_variable_set(:@snapshot, nil)
            allow(DRCI).to receive(:get_item?).with('chalice', '#70001').and_return(true, false)

            expect(actions.clean_altar).to be(false)

            expect(DRC).not_to have_received(:bput).with('clean altar with holy water', any_args)
            expect(actions).not_to have_received(:matchtimeout)
          end

          it 'says so when the holder does not go back after clean_altar, and still counts the clean' do
            allow(DRCI).to receive(:put_away_item?).with('#80040', '#70001').and_return(false)
            # Player log, 2022-03-20, verbatim.
            game_replies('clean altar with holy water', 'You begin to wash a black obsidian altar with your holy water.')
            allow(actions).to receive(:matchtimeout)
              .and_return('You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.')

            expect(actions.clean_altar).to be(true)

            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't put your chalice (water_holder) back in your traveler's pack (theurgy_supply_container) after the clean_altar ritual."
            )
          end

          it 'skips clean_anloral, sending no CLEAN, when the holder cannot be got' do
            allow(actions).to receive(:last_favor_aspect).and_return('ox')
            allow(DRC).to receive(:bput).with('look my ox pin', any_args).and_return('A thin layer of dust')
            holder_cannot_be_got

            expect(actions.clean_anloral).to be(false)

            expect(DRC).to have_received(:message).with(
              "Theurgy: skipping the clean_anloral ritual: couldn't get the chalice from your traveler's pack (theurgy_supply_container)."
            )
            expect(DRC).not_to have_received(:bput).with('clean ox pin with holy water', any_args)
          end

          it 'does not count clean_anloral when the holder cannot be got again after the check, with no read' do
            actions.instance_variable_set(:@snapshot, nil)
            allow(actions).to receive(:last_favor_aspect).and_return('ox')
            allow(DRC).to receive(:bput).with('look my ox pin', any_args).and_return('A thin layer of dust')
            allow(DRCI).to receive(:get_item?).with('chalice', '#70001').and_return(true, false)

            expect(actions.clean_anloral).to be(false)

            expect(DRC).not_to have_received(:bput).with('clean ox pin with holy water', any_args)
          end

          # 2022-01-04 mat run, 21:46:13-14.
          it 'communes with Tamsine after the sprinkle on its own line' do
            game_replies('sprinkle chalice on Tester', 'You sprinkle yourself with some holy water.')
            game_replies('commune tamsine', 'You feel warmth spread throughout your body, making the very ends of your hair tingle.  ' \
                                            'A vibrant blue nimbus encloses you before fading away.')

            expect(actions.commune_tamsine).to be(true)

            expect(DRCI).to have_received(:put_away_item?).with('#80040', '#70001').once
          end

          it 'does not commune with Tamsine, and says why, when the sprinkle gets no reply theurgy knows' do
            expect(actions.commune_tamsine).to be(false)

            expect(DRC).not_to have_received(:bput).with('commune tamsine', any_args)
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the Tamsine commune: sprinkling holy water from your chalice did not work (no reply theurgy knows).'
            )
            expect(DRCI).to have_received(:put_away_item?).with('#80040', '#70001').once
          end

          it 'drops Tamsine for the run, with no TAP, when the read shows no holy water in the holder' do
            actions.instance_variable_set(:@communes, [{ name: :tamsine, method: :commune_tamsine, items: [] }])
            feed_shows(chalice)

            expect(actions.commune_tamsine).to be(false)

            expect(DRCI).not_to have_received(:inside?)
            expect(actions.instance_variable_get(:@communes)).to eq([])
            expect(DRC).to have_received(:message).with('Theurgy: skipping the Tamsine commune: your chalice (water_holder) has no holy water.').once
            expect(DRC).not_to have_received(:bput).with(/^sprinkle/, any_args)
          end

          it 'tries the holder once, and says so once, when it cannot be got for Tamsine' do
            holder_cannot_be_got

            expect(actions.commune_tamsine).to be(false)

            expect(DRCI).to have_received(:get_item?).with('#80040').once
            expect(DRC).to have_received(:message).with(/\ATheurgy: skipping the Tamsine commune: couldn't get the chalice/).once
            expect(DRC).not_to have_received(:bput).with(/^sprinkle/, any_args)
          end

          it 'keeps Tamsine when the second TAP finds the holy water the first missed, with no read' do
            actions.instance_variable_set(:@snapshot, nil)
            actions.instance_variable_set(:@communes, [{ name: :tamsine, method: :commune_tamsine, items: [] }])
            allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(false, true)
            game_replies('sprinkle chalice on Tester', 'You sprinkle yourself with some holy water.')

            actions.commune_tamsine

            expect(actions.instance_variable_get(:@communes).size).to eq(1)
            expect(DRC).to have_received(:bput).with('commune tamsine', any_args)
          end

          it 'sends no GET for the holder with Eluned when water_holder is not set' do
            actions.instance_variable_set(:@water_holder, nil)
            allow(DRC).to receive(:forage?).and_return(true)

            actions.commune_eluned

            expect(DRCI).not_to have_received(:get_item?)
            expect(DRCI).not_to have_received(:put_away_item?)
            expect(DRC).to have_received(:bput).with('commune eluned', any_args)
          end

          it 'communes with Eluned without the holder, and says so, when it cannot be got' do
            allow(DRC).to receive(:forage?).and_return(true)
            holder_cannot_be_got

            actions.commune_eluned

            expect(DRC).to have_received(:message).with(
              "Theurgy: communing with Eluned without your chalice (water_holder): couldn't get the chalice from your traveler's pack (theurgy_supply_container)."
            )
            expect(DRC).to have_received(:bput).with('commune eluned', any_args)
            expect(DRCI).not_to have_received(:put_away_item?)
          end

          # 2022-01-04 mat run, 21:44:34.
          it 'counts sirese_seed on the sprinkle over the planted seed' do
            actions.instance_variable_set(:@data, { 'gather_sirese' => { 'id' => 1 }, 'plant_sirese' => { 'id' => 2 } })
            actions.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: []))
            DRRoom.npcs = []
            game_replies('gather seed', 'You find a tiny sirese seed and carefully collect it.')
            game_replies('plant seed', 'You carefully dig a hole and cover your seed gently.')
            game_replies('sprinkle chalice on room', 'You sprinkle some holy water over the spot where the seed is planted.')

            expect(actions.sirese_seed).to be(true)
          end

          # R-32: the gather result was ignored: on a refusal or timeout
          # the ritual walked on, planted nothing, sprinkled holy water and
          # counted.
          describe 'sirese_seed gathering and planting' do
            before do
              actions.instance_variable_set(:@data, { 'gather_sirese' => { 'id' => 1 }, 'plant_sirese' => { 'id' => 2 } })
              actions.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: []))
              DRRoom.npcs = []
              game_replies('plant seed', 'You carefully dig a hole and cover your seed gently.')
              game_replies('sprinkle chalice on room', 'You sprinkle some holy water over the spot where the seed is planted.')
            end

            # gather_replies, with a bound: raises rather than spin when a
            # gather that is not "come up empty" sends GATHER again.
            def gather_replies(line)
              sends = 0
              allow(DRC).to receive(:bput).with('gather seed', any_args) do |_command, *patterns|
                sends += 1
                raise 'GATHER sent 20 times: the gather loop does not end on this reply' if sends > 20

                patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)&.[](0) || ''
              end
            end

            def ends_before_planting
              expect(actions.sirese_seed).to be(false)

              expect(DRC).to have_received(:bput).with('gather seed', any_args).once

              expect(actions).not_to have_received(:safe_walk_to).with(2)
              expect(DRC).not_to have_received(:bput).with('plant seed', any_args)
              expect(DRC).not_to have_received(:bput).with('sprinkle chalice on room', any_args)
            end

            # Player log, 2026-12-29 (Tamsine's Rest North Lawn, 2289).
            it 'ends the ritual, with no plant and no holy water, where there is nothing to gather' do
              gather_replies('There is nothing you can gather here.')

              ends_before_planting
              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the sirese_seed ritual: no seed was gathered (the game said "There is nothing you can gather here.").'
              )
            end

            it 'ends the ritual when the gather gets no reply theurgy knows' do
              gather_replies('You notice nothing unusual.')

              ends_before_planting
              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the sirese_seed ritual: no seed was gathered (no reply theurgy knows).'
              )
            end

            it 'does not count a player saying "You find a tiny" as a seed gathered' do
              gather_replies('Mallory says, "You find a tiny seed if you look hard enough."')

              ends_before_planting
            end

            # 2022-01-04 mat run, 21:43:59-21:44:25.
            it 'gathers again after coming up empty, then plants' do
              lines = ['You come up empty handed.', 'You come up empty handed.', 'You find a tiny sirese seed and carefully collect it.']
              allow(DRC).to receive(:bput).with('gather seed', any_args) { lines.shift[/\AYou (come up empty|find a tiny)/] }

              expect(actions.sirese_seed).to be(true)

              expect(DRC).to have_received(:bput).with('gather seed', any_args).exactly(3).times
              expect(DRC).to have_received(:bput).with('plant seed', any_args)
            end

            # The longest run of empty gathers logged before a seed is 27
            # (player log, 2026-12-28); GATHER stops at 60.
            it 'ends the ritual, with no plant and no holy water, after coming up empty 60 times in a row' do
              sends = 0
              allow(DRC).to receive(:bput).with('gather seed', any_args) do
                sends += 1
                raise 'GATHER sent 61 times: the gather loop has no cap' if sends > 60

                'You come up empty'
              end

              expect(actions.sirese_seed).to be(false)

              expect(sends).to eq(60)
              expect(actions).not_to have_received(:safe_walk_to).with(2)
              expect(DRC).not_to have_received(:bput).with('plant seed', any_args)
              expect(DRC).not_to have_received(:bput).with('sprinkle chalice on room', any_args)
              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the sirese_seed ritual: GATHER SEED came up empty 60 times in a row.'
              )
            end

            it 'plants a seed found on the 60th gather' do
              lines = Array.new(59, 'You come up empty') + ['You find a tiny']
              allow(DRC).to receive(:bput).with('gather seed', any_args) { lines.shift || raise('GATHER sent 61 times') }

              expect(actions.sirese_seed).to be(true)

              expect(DRC).to have_received(:bput).with('gather seed', any_args).exactly(60).times
              expect(DRC).to have_received(:bput).with('plant seed', any_args)
            end

            it 'does not count a player saying "You carefully dig a hole" as the seed planted' do
              game_replies('gather seed', 'You find a tiny sirese seed and carefully collect it.')
              game_replies('plant seed', 'Mallory says, "You carefully dig a hole and cover your seed gently."')

              expect(actions.sirese_seed).to be(false)

              expect(DRC).not_to have_received(:bput).with('sprinkle chalice on room', any_args)
            end

            it 'ends the ritual, with no holy water, when planting gets no reply theurgy knows' do
              game_replies('gather seed', 'You find a tiny sirese seed and carefully collect it.')
              game_replies('plant seed', 'You notice nothing unusual.')

              expect(actions.sirese_seed).to be(false)

              expect(DRC).to have_received(:message).with(
                'Theurgy: ending the sirese_seed ritual: planting the seed did not work (no reply theurgy knows).'
              )
              expect(DRC).not_to have_received(:bput).with('sprinkle chalice on room', any_args)
            end
          end

          it 'does not count sirese_seed, and says why, when the sprinkle gets no reply theurgy knows' do
            actions.instance_variable_set(:@data, { 'gather_sirese' => { 'id' => 1 }, 'plant_sirese' => { 'id' => 2 } })
            actions.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: []))
            DRRoom.npcs = []
            game_replies('gather seed', 'You find a tiny sirese seed and carefully collect it.')
            game_replies('plant seed', 'You carefully dig a hole and cover your seed gently.')

            expect(actions.sirese_seed).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the sirese_seed ritual: sprinkling holy water from your chalice did not work (no reply theurgy knows).'
            )
            expect(DRCI).to have_received(:put_away_item?).with('#80040', '#70001').once
          end
        end
      end

      describe 'naming feed items' do
        it 'drops a leading article from the name, as DRCI.carried_named does' do
          item = feed_item('80012', 'a scarlet glaes pasabas', parent: nil, relation: 'worn', noun: 'pasabas')

          expect(actions.feed_named?(item, 'a scarlet pasabas')).to be(true)
        end

        it "matches a noun that differs from the name's last word only by a trailing s" do
          item = feed_item('80010', "a pilgrim's badge", parent: nil, relation: 'worn')

          expect(actions.feed_named?(item, 'badges')).to be(true)
        end

        it 'leaves out of the carried ids those a get found gone' do
          feed_shows(feed_item('80011', 'a pale silver prayer bead chain', parent: pack))
          actions.gone_ids << '80011'

          expect(actions.carried_ids('prayer chain')).to eq([])
        end
      end

      describe '#buy_supplies' do
        # DRCT.walk_to's true: the shop was reached.
        before do
          allow(actions).to receive(:safe_walk_to).and_return(true)
        end

        it 'throws away the burnt incense stack the feed lists, got by its id, once the incense bought is put away' do
          incense_shop = { 'id' => 2, 'price' => 10 }
          actions.instance_variable_set(:@item_info, { 'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: 3, restock: true, target: 1 } })
          feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
          # The count is all the burnt stack: "There are three parts left of
          # the burnt incense."
          allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(3)
          allow(actions).to receive(:holy_water?).and_return(true)
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
          allow(DRCT).to receive(:buy_item) do
            $right_hand = 'some incense'
            $hand_item_ids[:right] = ['some incense', '90001']
          end
          allow(DRCI).to receive(:dispose_trash)

          actions.buy_supplies

          expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001').ordered
          expect(DRCI).to have_received(:get_item?).with('#80001').once.ordered
          expect(DRCI).to have_received(:dispose_trash).with('burnt incense').ordered
          # The burnt stack was the only one, so there is none left to
          # combine new incense with, and no GET by name for one (R-15).
          expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
        end

        it 'puts a bought wine away by the id it has in hand' do
          wine_shop = { 'id' => 4, 'price' => 10 }
          actions.instance_variable_set(:@item_info, { 'wine' => { name: 'wine', shop: wine_shop, parts: 1, count: 0, restock: true, target: 1 } })
          allow(actions).to receive(:holy_water?).and_return(true)
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
          allow(DRCT).to receive(:buy_item) do
            $right_hand = 'flute of silver wine'
            $hand_ids = { 'flute of silver wine' => '80020' }
            $hand_nouns = { 'flute of silver wine' => 'wine' }
          end

          actions.buy_supplies

          expect(DRCI).to have_received(:put_away_item?).with('#80020', '#70001')
        end

        describe 'stackable incense' do
          before do
            incense_shop = { 'id' => 2, 'price' => 10 }
            actions.instance_variable_set(:@item_info, { 'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: 0, restock: true, target: 10 } })
            allow(actions).to receive(:holy_water?).and_return(true)
            allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
            # The purchase puts the incense bought in hand, as in the game.
            allow(DRCT).to receive(:buy_item) do
              $right_hand = 'some incense'
              $hand_item_ids[:right] = ['some incense', '90001']
            end
            allow(DRCI).to receive(:dispose_trash)
          end

          it 'gets the incense stack the feed lists by its id to combine the bought incense with' do
            feed_shows(feed_item('80009', 'some incense', parent: pack))

            actions.buy_supplies

            expect(DRCI).to have_received(:get_item?).with('#80009')
            expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
          end

          it 'gets and throws away no burnt incense when the feed lists none' do
            feed_shows(feed_item('80009', 'some incense', parent: pack))

            actions.buy_supplies

            expect(DRCI).not_to have_received(:get_item?).with('burnt incense', anything)
            expect(DRCI).not_to have_received(:dispose_trash)
          end
        end

        # R-16: the copper drawn was one price per supply plus 300, though
        # the loop buys up to each supply-level target (wine target 4 asked
        # for 600 and spent 1200), and a false from ensure_copper_on_hand
        # was ignored. Prices are Shard's in base-theurgy.yaml.
        describe 'paying for supplies' do
          before do
            actions.instance_variable_set(:@hometown, 'Shard')
            allow(actions).to receive(:holy_water?).and_return(true)
            allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
            allow(DRCT).to receive(:buy_item)
            allow(DRCI).to receive(:dispose_trash)
          end

          it 'draws copper for every wine it will buy, not one per supply' do
            actions.instance_variable_set(:@item_info, {
              'wine' => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 0, restock: true, target: 4 }
            })

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(4 * 35 + 300, actions.instance_variable_get(:@settings), 'Shard')
          end

          it 'draws copper for every incense it will buy, ten parts to each' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: { 'id' => 13_161, 'price' => 45 }, stackable: true, parts: 10,
                             count: 0, restock: true, target: 25 }
            })

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(3 * 45 + 300, anything, 'Shard')
          end

          it 'adds up what every supply to restock costs' do
            actions.instance_variable_set(:@item_info, {
              'wine'    => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 1, restock: true, target: 3 },
              'incense' => { name: 'incense', shop: { 'id' => 13_161, 'price' => 45 }, stackable: true, parts: 10,
                             count: 0, restock: true, target: 10 }
            })

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(2 * 35 + 45 + 300, anything, 'Shard').once
          end

          # The burnt incense stack is thrown away before new incense is
          # bought, so its seven parts don't count against the target.
          it 'pays for incense as if the burnt stack it throws away were already gone' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: { 'id' => 13_161, 'price' => 45 }, stackable: true, parts: 10,
                             count: 7, restock: true, target: 15 }
            })
            feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
            # "There are seven parts left of the burnt incense." (log 13)
            allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(2 * 45 + 300, anything, 'Shard')
          end

          # Only the burnt stack's parts go: the good stack's 18 stay, so 12
          # parts short of 30 are two stacks of ten, not three.
          it 'pays for incense less only the burnt stack, when the feed lists a good stack too' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: { 'id' => 13_161, 'price' => 45 }, stackable: true, parts: 10,
                             count: 25, restock: true, target: 30 }
            })
            feed_shows(feed_item('80009', 'some incense', parent: pack), feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
            allow(DRCI).to receive(:count_item_parts).with('#80009').and_return(18)

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(2 * 45 + 300, anything, 'Shard')
          end

          # FEED_SILENT: with no read, the burnt stack may be any part of the
          # count, so incense is priced as if there were none.
          it 'pays for incense as if there were none when there is no read to show a burnt stack' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: { 'id' => 13_161, 'price' => 45 }, stackable: true, parts: 10,
                             count: 7, restock: true, target: 15 }
            })
            actions.instance_variable_set(:@snapshot, nil)
            allow(DRCI).to receive(:get_item?).with('burnt incense', anything).and_return(false)
            allow(DRCI).to receive(:get_item?).with('incense', anything).and_return(false)

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(2 * 45 + 300, anything, 'Shard')
          end

          it 'walks to no shop, buys nothing and says why when the copper cannot be got' do
            actions.instance_variable_set(:@item_info, {
              'wine' => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 0, restock: true, target: 4 }
            })
            allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

            actions.buy_supplies

            expect(actions).not_to have_received(:safe_walk_to)
            expect(DRCT).not_to have_received(:buy_item)
            expect(DRC).to have_received(:message).with(
              "Theurgy: not shopping: couldn't get 140 copper on hand in Shard to buy wine (140 copper); nothing bought."
            )
          end

          describe 'when the bank cannot cover every supply' do
            let(:dear_and_cheap) do
              {
                'wine'             => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 0, restock: true, target: 1 },
                'golden parchment' => { name: 'golden parchment', shop: { 'id' => 5735, 'price' => 6000 }, parts: 1, count: 0,
                                        restock: true, target: 1 },
                'flint'            => { name: 'flint', shop: { 'id' => 8265, 'price' => 150 }, parts: 1, count: 0, restock: true, target: 1 }
              }
            end

            before do
              $test_data.town = { 'Shard' => { 'deposit' => { 'id' => 1900 } } }
              allow(actions).to receive(:buy_supply)
            end

            # lich-5 5.27.0 DRCM.ensure_copper_on_hand: true when the copper
            # on hand covers it; else it withdraws the shortfall, largest
            # coins first, and stops at the first refusal, which for a
            # balance short of the shortfall is the first withdrawal.
            def bank_with(on_hand:, balance:)
              allow(DRCM).to receive(:wealth).with('Shard') { on_hand }
              allow(DRCM).to receive(:ensure_copper_on_hand) do |copper, *|
                short = copper - on_hand
                if short <= 0
                  true
                elsif short <= balance
                  balance -= short
                  on_hand += short
                  true
                else
                  false
                end
              end
            end

            # One dear supply stopped all shopping: the parchment at 6000
            # copper and 3000 in the bank bought nothing, every run, as the
            # refused withdrawal left no copper in hand.
            it 'leaves out the dearest supply, withdraws for the rest, and buys them when the copper is in the bank' do
              actions.instance_variable_set(:@item_info, dear_and_cheap)
              bank_with(on_hand: 0, balance: 3000)
              allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1900))

              actions.buy_supplies

              # In supplies_to_buy's order (by shop id), the dear one left out.
              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'flint')).ordered
              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'wine')).ordered
              expect(DRCM).to have_received(:ensure_copper_on_hand).with(185, anything, 'Shard')
              expect(actions).not_to have_received(:buy_supply).with(hash_including(name: 'golden parchment'))
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't get 6185 copper on hand in Shard for every supply; not buying golden parchment (6000 copper), buying the rest."
              )
            end

            it 'leaves out supplies, dearest first, until the bank pays for the rest' do
              actions.instance_variable_set(:@item_info, {
                'wine'  => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 0, restock: true, target: 1 },
                'flint' => { name: 'flint', shop: { 'id' => 8265, 'price' => 150 }, parts: 1, count: 0, restock: true, target: 2 }
              })
              bank_with(on_hand: 0, balance: 100)
              allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1900))

              actions.buy_supplies

              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'wine')).once
              expect(actions).not_to have_received(:buy_supply).with(hash_including(name: 'flint'))
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't get 335 copper on hand in Shard for every supply; not buying flint (300 copper), buying the rest."
              )
            end

            it 'buys nothing, and says so, when the bank refuses even the cheapest' do
              actions.instance_variable_set(:@item_info, dear_and_cheap)
              bank_with(on_hand: 0, balance: 10)
              allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1900))

              actions.buy_supplies

              # The total with and without the margin, then each smaller set.
              expect(DRCM).to have_received(:ensure_copper_on_hand).exactly(4).times
              expect(DRCM).not_to have_received(:wealth)
              expect(actions).not_to have_received(:buy_supply)
              expect(DRC).to have_received(:message).with(/\ATheurgy: not shopping: .*; nothing bought\.\z/)
            end

            # A walk that never reached the teller would only be repeated by
            # asking again, so the rest are fitted to the copper in hand.
            it 'asks the bank no more, and fits the rest to the copper in hand, when the teller was not reached' do
              actions.instance_variable_set(:@item_info, dear_and_cheap)
              bank_with(on_hand: 3000, balance: 0)
              allow(Room).to receive(:current).and_return(OpenStruct.new(id: 42))

              actions.buy_supplies

              expect(DRCM).to have_received(:ensure_copper_on_hand).twice
              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'flint'))
              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'wine'))
              expect(actions).not_to have_received(:buy_supply).with(hash_including(name: 'golden parchment'))
            end

            it 'counts the bankbot room as the bank when bankbot_enabled' do
              actions.instance_variable_set(:@item_info, dear_and_cheap)
              actions.instance_variable_get(:@settings).bankbot_enabled = true
              actions.instance_variable_get(:@settings).bankbot_room_id = 777
              bank_with(on_hand: 0, balance: 3000)
              allow(Room).to receive(:current).and_return(OpenStruct.new(id: 777))

              actions.buy_supplies

              expect(actions).to have_received(:buy_supply).with(hash_including(name: 'wine'))
            end
          end

          # The margin is asked for, not needed: 200 copper on hand and an
          # empty bank pay for a 45-copper wine, as DRCM.ensure_copper_on_hand
          # is true when what is on hand covers what it is asked for.
          describe 'with copper for the purchases but not the margin' do
            before do
              actions.instance_variable_set(:@item_info, {
                'wine' => { name: 'wine', shop: { 'id' => 9753, 'price' => 45 }, parts: 1, count: 0, restock: true, target: 1 }
              })
              allow(DRCM).to receive(:ensure_copper_on_hand) { |copper, *| copper <= 200 }
            end

            it 'still buys, asking for the margin first and then for the purchases alone' do
              actions.buy_supplies

              expect(DRCM).to have_received(:ensure_copper_on_hand).with(45 + 300, anything, 'Shard').ordered
              expect(DRCM).to have_received(:ensure_copper_on_hand).with(45, anything, 'Shard').ordered
              expect(DRCT).to have_received(:buy_item).with(9753, 'wine').once
            end

            it 'says the margin could not be got, so a shop asking more than its listed price may sell less' do
              actions.buy_supplies

              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't get the 300 copper margin on hand in Shard; shopping with the 45 copper " \
                "base-theurgy.yaml's prices add up to, so a shop asking more may sell less."
              )
              expect(DRC).not_to have_received(:message).with(/not shopping/)
            end
          end

          it 'asks for the copper once, and says nothing of the margin, when the margin can be got' do
            actions.instance_variable_set(:@item_info, {
              'wine' => { name: 'wine', shop: { 'id' => 9753, 'price' => 45 }, parts: 1, count: 0, restock: true, target: 1 }
            })

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).once
            expect(DRC).not_to have_received(:message).with(/margin/)
          end

          it 'leaves a supply whose purchase method is not allowed out of the copper, and names it and its shop' do
            actions.instance_variable_set(:@item_info, {
              'wine'  => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 0, restock: true, target: 1 },
              'flint' => { name: 'flint', shop: { 'id' => 9747, 'price' => 1000, 'method' => 'buy_flint_anywhere' },
                           parts: 1, count: 0, restock: true, target: 1 }
            })

            actions.buy_supplies

            expect(DRCM).to have_received(:ensure_copper_on_hand).with(35 + 300, anything, 'Shard')
            expect(DRC).to have_received(:message).with(
              "Theurgy: not buying flint: base-theurgy.yaml's flint shop in Shard (room 9747) names the purchase method " \
              "buy_flint_anywhere, which theurgy doesn't allow."
            )
          end

          # A minimum over the target (min 3, target 2) asks to restock with
          # nothing to buy.
          it 'draws no copper and walks nowhere when a supply to restock already meets its target' do
            actions.instance_variable_set(:@item_info, {
              'wine' => { name: 'wine', shop: { 'id' => 9753, 'price' => 35 }, parts: 1, count: 2, restock: true, target: 2 }
            })

            actions.buy_supplies

            expect(DRCM).not_to have_received(:ensure_copper_on_hand)
            expect(actions).not_to have_received(:safe_walk_to)
          end

          # Nothing is bought, so neither the purchase method nor Bless has
          # anything to say.
          it 'says nothing of the method or Bless for supplies to restock that already meet their target' do
            DRSpells._set_known_spells({})
            actions.instance_variable_set(:@item_info, {
              'oil'   => { name: 'oil', shop: { 'id' => 13_161, 'price' => 90, 'needs_bless' => true }, stackable: true, parts: 5,
                           count: 5, restock: true, target: 5 },
              'flint' => { name: 'flint', shop: { 'id' => 9747, 'price' => 1000, 'method' => 'buy_flint_anywhere' },
                           parts: 1, count: 1, restock: true, target: 1 }
            })

            actions.buy_supplies

            expect(DRCM).not_to have_received(:ensure_copper_on_hand)
            expect(DRC).not_to have_received(:message).with(/not buying/)
          end
        end

        # R-15: every result of the shopping loop was dropped: the purchase
        # (DRCT.buy_item or the shop's method), the GET of the stack to
        # combine with, the COMBINE and the PUT. A merchant who sold nothing
        # printed nothing, and the loop bought on. Each purchase is now judged
        # by what reached the hand, as a GET is (DRCI.id_into_hand), so no
        # merchant's words are relied on. Feed names are the 14:53 run's
        # ("a flute of silver wine", "some incense").
        describe 'checking each purchase' do
          let(:wine_shop) { { 'id' => 9753, 'price' => 35 } }
          let(:incense_shop) { { 'id' => 13_161, 'price' => 45 } }

          before do
            actions.instance_variable_set(:@hometown, 'Shard')
            allow(actions).to receive(:holy_water?).and_return(true)
            allow(actions).to receive(:safe_walk_to).and_return(true)
            allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
            allow(DRCI).to receive(:dispose_trash)
            allow(DRCI).to receive(:put_away_item?) { |ref, _container| let_go(ref) }
          end

          # An item comes into a hand, the right one first, as GameObj shows
          # it: its name, noun and id.
          def hold(name, id, noun)
            hand = $right_hand.nil? ? :right : :left
            hand == :right ? $right_hand = name : $left_hand = name
            $hand_item_ids[hand] = [name, id]
            $hand_nouns[name] = noun
          end

          # The hand holding "#<id>" (or an item of that noun) lets it go, as a
          # PUT that works does. Returns whether one did.
          def let_go(ref)
            %i[right left].each do |hand|
              name, id = $hand_item_ids[hand]
              next unless name && (ref == "##{id}" || ref == $hand_nouns[name])

              hand == :right ? $right_hand = nil : $left_hand = nil
              $hand_item_ids.delete(hand)
              return true
            end
            false
          end

          # Each purchase hands over a new item with the next id, there by
          # the time DRCT.buy_item returns. In the logs the hand tag comes
          # before the merchant's words, inside DRCI.id_into_hand's 1 s poll
          # after the fput "offer": a character on 2026-12-29 sent "offer 42"
          # at .029, and <left exist="137442867" noun="incense">fragrant
          # incense</left> came at .299, before "Sister Imadrail reverently
          # lifts a stick of fragrant incense from a shelf." at .371
          # (a player log, 2026-12-29).
          def merchant_sells(name, noun, first_id: 90_001)
            next_id = first_id
            allow(DRCT).to receive(:buy_item) do
              hold(name, next_id.to_s, noun)
              next_id += 1
            end
          end

          def wine_to_buy(target:)
            actions.instance_variable_set(:@item_info, {
              'wine' => { name: 'wine', shop: wine_shop, parts: 1, count: 0, restock: true, target: target }
            })
          end

          def incense_to_buy(count:, target:)
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: count, restock: true, target: target }
            })
          end

          # A run killed between the purchase and its PUT left the bought
          # wine in hand; the end of the run puts it in the supply container.
          it 'puts a bought wine still in hand in the supply container by id as the run ends' do
            merchant_sells('flute of silver wine', 'wine')
            actions.buy_into_hand({ name: 'wine' }, wine_shop)

            actions.put_taken_supplies_back

            expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
          end

          it 'puts each bought wine away by the id it came to hand with' do
            wine_to_buy(target: 2)
            merchant_sells('flute of silver wine', 'wine')

            actions.buy_supplies

            expect(DRCT).to have_received(:buy_item).with(9753, 'wine').twice
            expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
            expect(DRCI).to have_received(:put_away_item?).with('#90002', '#70001')
          end

          it 'buys no more of a supply, and says why, when a purchase puts none in hand' do
            wine_to_buy(target: 3)
            allow(DRCT).to receive(:buy_item)

            actions.buy_supplies

            expect(DRCT).to have_received(:buy_item).once
            expect(DRCI).not_to have_received(:put_away_item?)
            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't buy wine at its shop (room 9753) in Shard: no wine came to hand; not buying more wine."
            )
          end

          # A hand with no id (GameObj shows none) still shows the item's
          # name, so the purchase counts by name when the wine is new there.
          it 'puts a bought wine away by name when its hand shows no id' do
            wine_to_buy(target: 1)
            allow(DRCT).to receive(:buy_item) { $right_hand = 'flute of silver wine' }
            allow(DRCI).to receive(:in_hands?).with('wine') { !$right_hand.nil? }

            actions.buy_supplies

            expect(DRCI).to have_received(:put_away_item?).with('wine', '#70001')
            expect(DRC).not_to have_received(:message).with(/couldn't buy wine/)
          end

          it 'does not count a wine held before the purchase as bought when the hand shows no id' do
            wine_to_buy(target: 1)
            $right_hand = 'flute of silver wine'
            allow(DRCT).to receive(:buy_item)
            allow(DRCI).to receive(:in_hands?).with('wine').and_return(true)

            actions.buy_supplies

            expect(DRCI).not_to have_received(:put_away_item?)
            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't buy wine at its shop (room 9753) in Shard: no wine came to hand; not buying more wine."
            )
          end

          # A Bless cast on a purchase that put nothing in hand would hit
          # another oil held or in the container, and cut research for
          # nothing.
          describe 'blessing what was bought' do
            let(:oil_shop) { { 'id' => 13_161, 'price' => 90, 'needs_bless' => true } }

            before do
              DRSpells._set_known_spells({ 'Bless' => true })
              actions.instance_variable_set(:@item_info, {
                'oil' => { name: 'oil', shop: oil_shop, stackable: true, parts: 5, count: 0, restock: true, target: 5 }
              })
              allow(actions).to receive(:complete_or_interrupt_research)
              allow(actions).to receive(:continue_research)
              allow(DRCA).to receive(:cast_spell).and_return(true)
              feed_shows
            end

            it 'casts no Bless and leaves research alone when the purchase puts no oil in hand' do
              allow(DRCT).to receive(:buy_item)

              actions.buy_supplies

              expect(DRCA).not_to have_received(:cast_spell)
              expect(actions).not_to have_received(:complete_or_interrupt_research)
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't buy oil at its shop (room 13161) in Shard: no oil came to hand; not buying more oil."
              )
            end

            it 'blesses the oil once it is in hand, before putting it away' do
              merchant_sells('some oil', 'oil')

              actions.buy_supplies

              expect(DRCA).to have_received(:cast_spell).with(hash_including('cast' => 'cast my oil'), anything).once.ordered
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001').ordered
            end
          end

          it 'still buys the next supply after one whose purchase put none in hand' do
            actions.instance_variable_set(:@item_info, {
              'wine'    => { name: 'wine', shop: wine_shop, parts: 1, count: 0, restock: true, target: 1 },
              'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: 0, restock: true, target: 10 }
            })
            allow(DRCT).to receive(:buy_item).with(9753, 'wine')
            allow(DRCT).to receive(:buy_item).with(13_161, 'incense') { hold('some incense', '90001', 'incense') }
            feed_shows

            actions.buy_supplies

            expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
          end

          # supplies_to_buy walks the shops in room order, whatever order
          # the supplies were planned in.
          it 'walks to the shops in room order' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: 0, restock: true, target: 10 },
              'wine'    => { name: 'wine', shop: wine_shop, parts: 1, count: 0, restock: true, target: 1 }
            })
            allow(DRCT).to receive(:buy_item)
            feed_shows

            actions.buy_supplies

            expect(actions).to have_received(:safe_walk_to).with(9753).ordered
            expect(actions).to have_received(:safe_walk_to).with(13_161).ordered
          end

          it 'buys nothing at a shop it could not walk to, and says so' do
            wine_to_buy(target: 1)
            merchant_sells('flute of silver wine', 'wine')
            allow(actions).to receive(:safe_walk_to).with(9753).and_return(false)

            actions.buy_supplies

            expect(DRCT).not_to have_received(:buy_item)
            expect(DRC).to have_received(:message).with("Theurgy: not buying wine: couldn't walk to its shop (room 9753) in Shard.")
          end

          it 'buys nothing, and says why, with both hands full' do
            wine_to_buy(target: 1)
            merchant_sells('flute of silver wine', 'wine')
            $right_hand = 'steel light spear'
            $left_hand = 'some burnt incense'

            actions.buy_supplies

            expect(DRCT).not_to have_received(:buy_item)
            expect(DRC).to have_received(:message).with('Theurgy: not buying wine: both your hands are full.')
          end

          it 'buys no more wine, and says why, when a bought wine cannot be put away' do
            wine_to_buy(target: 2)
            merchant_sells('flute of silver wine', 'wine')
            allow(DRCI).to receive(:put_away_item?).and_return(false)

            actions.buy_supplies

            expect(DRCT).to have_received(:buy_item).once
            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't put the wine in your traveler's pack (theurgy_supply_container); not buying more wine."
            )
          end

          describe 'stacking incense' do
            before do
              merchant_sells('some incense', 'incense')
              allow(DRCI).to receive(:get_item?).with('#80009') { hold('some incense', '80009', 'incense') }
              allow(DRCI).to receive(:get_item?).with('#90001') { hold('some incense', '90001', 'incense') }
              # The stack combined into the bought incense leaves the left hand.
              # No log holds a COMBINE of two held incense stacks, so the
              # success reply is unseen; the hands decide either way.
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
                $left_hand = nil
                $hand_item_ids.delete(:left)
                'You combine'
              end
            end

            it 'combines the bought incense with the stack the feed lists, then gets that stack by the id it went back with' do
              incense_to_buy(count: 10, target: 30)
              feed_shows(feed_item('80009', 'some incense', parent: pack))

              actions.buy_supplies

              expect(DRCI).to have_received(:get_item?).with('#80009').once
              expect(DRCI).to have_received(:get_item?).with('#90001').once
              expect(DRC).to have_received(:bput).with('combine incense with incense', any_args).twice
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001').once
              expect(DRCI).to have_received(:put_away_item?).with('#90002', '#70001').once
            end

            # Which stack's id the merged stack keeps is the game's choice;
            # here it is the one from the container, so the bought id is gone.
            it 'puts the combined stack away, and gets it next, by the id the hand shows after the COMBINE' do
              incense_to_buy(count: 10, target: 30)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
                $left_hand = nil
                $hand_item_ids.delete(:left)
                $hand_item_ids[:right] = ['some incense', '80009']
                'You combine'
              end

              actions.buy_supplies

              expect(DRCI).to have_received(:put_away_item?).with('#80009', '#70001').twice
              expect(DRCI).not_to have_received(:put_away_item?).with('#90001', anything)
              expect(DRCI).to have_received(:get_item?).with('#80009').twice
            end

            it 'sends no GET and no COMBINE when there is no stack to combine with' do
              incense_to_buy(count: 0, target: 10)
              feed_shows

              actions.buy_supplies

              expect(DRCI).not_to have_received(:get_item?)
              expect(DRC).not_to have_received(:bput).with('combine incense with incense', any_args)
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
            end

            # A supply whose PUT failed stays in one hand; the purchase fills
            # the other, so the stack can't be got for the hands, not because
            # it is missing.
            it 'says both hands are full, gets no stack, and puts the bought incense away alone, when the purchase fills the last hand' do
              incense_to_buy(count: 10, target: 20)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              hold('flute of silver wine', '80020', 'wine')

              actions.buy_supplies

              expect(DRCI).not_to have_received(:get_item?).with('#80009')
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
              expect(DRC).to have_received(:message).with(
                'Theurgy: both your hands are full, so the incense in your traveler\'s pack (theurgy_supply_container) ' \
                "can't be got to combine with the incense you bought; it goes in as a stack of its own."
              )
              expect(DRC).not_to have_received(:message).with(/couldn't get the incense/)
            end

            it 'says so, and puts the bought incense away alone, when the stack to combine with cannot be got' do
              incense_to_buy(count: 10, target: 20)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              allow(DRCI).to receive(:get_item?).with('#80009').and_return(false)
              allow(DRCI).to receive(:get_item?).with('incense', '#70001').and_return(false)

              actions.buy_supplies

              expect(DRC).not_to have_received(:bput).with('combine incense with incense', any_args)
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't get the incense in your traveler's pack (theurgy_supply_container) to combine with " \
                'the incense you bought; it goes in as a stack of its own.'
              )
            end

            # The one COMBINE reply in the logs, every time theurgy has sent
            # it: "You must be holding both substances to combine them.  For
            # more information, see HELP VERB COMBINE." (player log,
            # 2026-12-29); bput
            # gives back the pattern it matched.
            it 'says so, and puts both away, when the combine leaves both in hand' do
              incense_to_buy(count: 10, target: 20)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args)
                                          .and_return('You must be holding both substances to combine them.')

              actions.buy_supplies

              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
              expect(DRCI).to have_received(:put_away_item?).with('#80009', '#70001')
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't combine the incense you bought with the incense from your traveler's pack " \
                '(theurgy_supply_container): after COMBINE (the game said "You must be holding both substances to combine them.") ' \
                'both are still in your hands, so both go back as stacks of their own.'
              )
            end

            # The refusal says one of the two stacks is not held (player log,
            # 2026-12-29 18:14:02, theurgy on main after `buy incense` and
            # `get my incense from my traveler's.pack`). Before, with one
            # hand free, the stack in hand went back as if combined, nothing
            # was said, and the buying went on.
            it 'says COMBINE was refused, puts back only the held stack, and buys no more, when one is not held' do
              incense_to_buy(count: 10, target: 30)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
                $left_hand = nil
                $hand_item_ids.delete(:left)
                'You must be holding both substances to combine them.'
              end
              allow(DRCI).to receive(:in_hands?).with('incense') { !$right_hand.nil? || !$left_hand.nil? }

              actions.buy_supplies

              expect(DRCT).to have_received(:buy_item).once
              expect(DRCI).to have_received(:put_away_item?).with('#90001', '#70001')
              expect(DRCI).not_to have_received(:put_away_item?).with('#80009', anything)
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't combine the incense you bought with the incense from your traveler's pack " \
                '(theurgy_supply_container): one of them is not in your hands ' \
                '(the game said "You must be holding both substances to combine them."); not buying more incense.'
              )
            end

            # With no incense left in either hand there is nothing to put
            # back: no PUT is sent, so put_back's own message about a failed
            # PUT doesn't follow the refusal's.
            it 'says COMBINE was refused, puts nothing back, and buys no more, when neither stack is held' do
              incense_to_buy(count: 10, target: 30)
              feed_shows(feed_item('80009', 'some incense', parent: pack))
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
                $right_hand = nil
                $left_hand = nil
                $hand_item_ids.clear
                'You must be holding both substances to combine them.'
              end
              allow(DRCI).to receive(:in_hands?).with('incense').and_return(false)

              actions.buy_supplies

              expect(DRCT).to have_received(:buy_item).once
              expect(DRCI).not_to have_received(:put_away_item?)
              expect(DRC).to have_received(:message).with(
                "Theurgy: couldn't combine the incense you bought with the incense from your traveler's pack " \
                '(theurgy_supply_container): one of them is not in your hands ' \
                '(the game said "You must be holding both substances to combine them."); not buying more incense.'
              )
              expect(DRC).not_to have_received(:message).with(/couldn't put the incense/)
            end
          end

          # The burnt stack's seven parts are thrown away; the good stack's
          # 18 stay, so two stacks of ten bring 25 to 38, over the 30 target.
          it 'throws away only the burnt stack, and buys up to the target from the good stack that stays' do
            incense_to_buy(count: 25, target: 30)
            feed_shows(feed_item('80009', 'some incense', parent: pack), feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
            allow(DRCI).to receive(:count_item_parts).with('#80009').and_return(18)
            merchant_sells('some incense', 'incense')
            allow(DRCI).to receive(:get_item?).with('#80001') { hold('some burnt incense', '80001', 'incense') }
            allow(DRCI).to receive(:get_item?).with('#80009') { hold('some incense', '80009', 'incense') }
            allow(DRCI).to receive(:get_item?).with('#90001') { hold('some incense', '90001', 'incense') }
            allow(DRCI).to receive(:dispose_trash) { let_go('#80001') }
            allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
              $left_hand = nil
              $hand_item_ids.delete(:left)
              'You combine'
            end

            actions.buy_supplies

            expect(DRCI).to have_received(:dispose_trash).with('burnt incense').once
            expect(DRCT).to have_received(:buy_item).with(13_161, 'incense').twice
            expect(actions.instance_variable_get(:@item_info)['incense'][:count]).to eq(38)
          end

          # The burnt stack's parts are measured before it goes: a COUNT by its
          # id after the disposal finds nothing ("I could not find", 0).
          it "takes the burnt stack's parts out of the count when nothing measured it before the disposal" do
            incense_to_buy(count: 25, target: 30)
            feed_shows(feed_item('80009', 'some incense', parent: pack), feed_item('80001', 'some burnt incense', parent: pack))
            gone = false
            allow(DRCI).to receive(:count_item_parts).with('#80001') { gone ? 0 : 7 }
            allow(DRCI).to receive(:get_item?).with('#80001') { hold('some burnt incense', '80001', 'incense') }
            allow(DRCI).to receive(:dispose_trash) do
              let_go('#80001')
              gone = true
            end

            actions.throw_away_burnt_incense(actions.instance_variable_get(:@item_info)['incense'])

            expect(actions.instance_variable_get(:@item_info)['incense'][:count]).to eq(18)
          end

          # FEED_SILENT: with no read, the stack is got by name only when the
          # startup count (by name) found some incense.
          describe 'with no read' do
            before do
              actions.instance_variable_set(:@snapshot, nil)
              merchant_sells('some incense', 'incense')
              allow(DRCI).to receive(:get_item?).with('burnt incense', anything).and_return(false)
              allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
                $left_hand = nil
                $hand_item_ids.delete(:left)
                'You combine'
              end
            end

            it 'sends no GET and no COMBINE when the count found no incense' do
              incense_to_buy(count: 0, target: 10)

              actions.buy_supplies

              expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
              expect(DRC).not_to have_received(:bput).with('combine incense with incense', any_args)
              expect(DRCI).to have_received(:put_away_item?).with('#90001', anything)
            end

            # Kept, the burnt stack is in the container, and a GET of
            # "incense" by name could take it and mix it in.
            it 'gets no stack by name, and says why, when the burnt incense could not be thrown away' do
              incense_to_buy(count: 5, target: 20)
              allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(true)
              allow(DRCI).to receive(:get_item?).with('burnt incense', anything) { $left_hand = 'some burnt incense' }
              allow(DRCI).to receive(:in_hands?).and_call_original
              allow(DRCI).to receive(:in_hands?).with('burnt incense') { !$left_hand.nil? }
              allow(DRCI).to receive(:put_away_item?).with('burnt incense', '#70001') { $left_hand = nil }
              allow(DRCI).to receive(:get_item?).with('incense', anything) { hold('some burnt incense', '80001', 'incense') }
              allow(DRCI).to receive(:get_item?).with('#90001') { hold('some incense', '90001', 'incense') }

              actions.buy_supplies

              # The first stack bought goes in alone; the second combines
              # with it, got by the id it went back with.
              expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
              expect(DRCI).to have_received(:get_item?).with('#90001').once
              expect(DRC).to have_received(:bput).with('combine incense with incense', any_args).once
              expect(DRC).to have_received(:message).with(
                "Theurgy: not combining the incense you bought: burnt incense may be in your traveler's pack " \
                '(theurgy_supply_container), and a GET of the incense by name could take it; it goes in as a stack of its own.'
              ).once
            end

            # OSXLich-Doug's #8651 review: seven burnt parts counted by name
            # (min 8, target 15); the GET by name gave the burnt stack an id
            # (#301), so the by-name reset was skipped and a COUNT of #301
            # after the disposal found nothing: one stack bought, 17 counted.
            # main and #8650 bought two.
            it 'counts nothing left and buys two stacks when the burnt stack got by name shows an id' do
              incense_to_buy(count: 7, target: 15)
              allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(true)
              allow(DRCI).to receive(:get_item?).with('burnt incense', anything) { hold('some burnt incense', '301', 'incense') }
              allow(DRCI).to receive(:dispose_trash) { let_go('#301') }
              allow(DRCI).to receive(:count_item_parts).with('#301').and_return(0)
              allow(DRCI).to receive(:get_item?).with('#90001') { hold('some incense', '90001', 'incense') }

              actions.buy_supplies

              expect(DRCT).to have_received(:buy_item).with(13_161, 'incense').twice
              expect(actions.instance_variable_get(:@item_info)['incense'][:count]).to eq(20)
            end

            it 'gets the stack by name and combines the bought incense with it when the count found some' do
              incense_to_buy(count: 5, target: 10)
              allow(DRCI).to receive(:get_item?).with('incense', anything) { hold('some incense', '80009', 'incense') }

              actions.buy_supplies

              expect(DRCI).to have_received(:get_item?).with('incense', anything).once
              expect(DRC).to have_received(:bput).with('combine incense with incense', any_args).once
            end
          end

          # A first stack put back with no id in hand is remembered by name, so
          # the next purchase gets it by name, never as "#incense".
          it 'gets the last stack by name when it went back with no id in hand' do
            incense_to_buy(count: 0, target: 20)
            feed_shows
            allow(DRCT).to receive(:buy_item) { $right_hand = 'some incense' }
            allow(DRCI).to receive(:in_hands?).with('incense') { !$right_hand.nil? || !$left_hand.nil? }
            allow(DRCI).to receive(:put_away_item?) do
              $right_hand = nil
              true
            end
            allow(DRCI).to receive(:get_item?).with('incense', '#70001') do
              $left_hand = 'some incense'
              true
            end
            allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
              $left_hand = nil
              'You combine'
            end

            actions.buy_supplies

            expect(DRCT).to have_received(:buy_item).twice
            expect(DRCI).to have_received(:get_item?).with('incense', '#70001').once
            expect(DRCI).not_to have_received(:get_item?).with('#incense')
            expect(DRC).to have_received(:bput).with('combine incense with incense', any_args).once
          end

          # Copper was drawn as if the burnt stack were gone (a minimum of 30
          # over a target of 15), and the burnt stack is thrown away only
          # after the first purchase is put away (#8663), so the purchases
          # match the copper: two stacks replace it. Kept, its parts still
          # count.
          it 'buys the stacks the copper was drawn for, and keeps the burnt stack it then cannot throw away' do
            actions.instance_variable_set(:@item_info, {
              'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: 25, restock: true, target: 15 }
            })
            feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(25)
            merchant_sells('some incense', 'incense')
            allow(DRCI).to receive(:get_item?).with('#80001') { hold('some burnt incense', '80001', 'incense') }
            allow(DRCI).to receive(:in_hands?).and_return(true)

            actions.buy_supplies

            expect(DRCT).to have_received(:buy_item).with(13_161, 'incense').twice
            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
            expect(actions.instance_variable_get(:@item_info)['incense'][:count]).to eq(45)
          end

          # The burnt stack is thrown away so new incense doesn't combine with
          # it. Seven parts left, as "There are seven parts left of the burnt
          # incense." (14:53 run, log 13).
          # Thrown away after the first stack bought is put away (#8663): the
          # second stack combines with the first, got by its id, never by name.
          it 'puts the burnt incense back, says so and counts its parts, when it cannot be thrown away' do
            incense_to_buy(count: 7, target: 15)
            feed_shows(feed_item('80001', 'some burnt incense', parent: pack))
            allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
            merchant_sells('some incense', 'incense')
            allow(DRCI).to receive(:get_item?).with('#80001') { hold('some burnt incense', '80001', 'incense') }
            allow(DRCI).to receive(:get_item?).with('#90001') { hold('some incense', '90001', 'incense') }
            allow(DRCI).to receive(:in_hands?).and_return(false)
            allow(DRCI).to receive(:in_hands?).with('#80001') { $hand_item_ids.values.any? { |_name, id| id == '80001' } }
            allow(DRCI).to receive(:get_item?).with('incense', '#70001').and_return(false)
            allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
              $left_hand = nil
              $hand_item_ids.delete(:left)
              'You combine'
            end

            actions.buy_supplies

            expect(DRCI).to have_received(:put_away_item?).with('#80001', '#70001')
            expect(DRCT).to have_received(:buy_item).twice
            expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
            expect(DRC).to have_received(:bput).with('combine incense with incense', any_args).once
            expect(actions.instance_variable_get(:@item_info)['incense'][:count]).to eq(27)
            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't throw away the burnt incense; it goes back in your traveler's pack (theurgy_supply_container)."
            )
          end
        end
      end
    end

    # R-01: a missing prayer mat was marked unrolled, and every mat ritual
    # then ran against nothing (2026-12-29 14:53: four 15 s timeouts, no
    # theurgy line). Q-02 (user): a missing mat skips the mat rituals for
    # the run with one message naming the mat, the container looked in and
    # the settings; no altar fallback, no exit. Replies verbatim from the
    # 2022-01-04 mat run and the 2026-12-29 14:53 run.
    describe 'the prayer mat' do
      let(:worn_silk_bag) { OpenStruct.new(id: '70005', noun: 'bag', name: 'watersilk bag') }
      let(:silk_bag) { feed_bag(id: '70005', long: 'a watersilk bag') }
      let(:mat_rituals) { %i[kiss_altar dance incense wine].map { |m| { method: m, items: [] } } }
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new(prayer_mat_container: 'watersilk bag', theurgy_supply_levels: {}))
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@prayer_mat, 'prayer tapestry')
          a.instance_variable_set(:@prayer_mat_container, 'watersilk bag')
          a.instance_variable_set(:@prayer_mat_room, 1900)
          a.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
          a.instance_variable_set(:@rituals, mat_rituals + [{ method: :clean_anloral, items: [] }])
          a.instance_variable_set(:@communes, [])
        end
      end

      before do
        $worn_items = [worn_pack, worn_silk_bag]
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCI).to receive(:exists?).and_return(false)
        allow(DRC).to receive(:bput).and_return('')
        # Ends a dance at its first DANCE.
        allow(DRC).to receive(:bput).with(/^dance/, any_args).and_return('Your dance reaches its conclusion')
        allow(DRC).to receive(:fix_standing)
      end

      def planned
        actions.instance_variable_get(:@rituals).map { |r| r[:method] }
      end

      def feed_shows(*items)
        actions.instance_variable_set(:@snapshot, feed_lists(pack, *items))
      end

      def mat_in_bag
        feed_item('80050', 'a midnight-blue nightsilk prayer tapestry with elegant black fringe', parent: silk_bag, noun: 'tapestry')
      end

      def unroll_reply(reply)
        allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args) do |_command, *patterns|
          patterns.find { |p| reply.match?(p.is_a?(Regexp) ? p : /#{p}/i) } ? reply[/\A[^.]*/] : ''
        end
      end

      describe 'laying it out' do
        it 'walks to the mat room, gets the mat by its id and marks it unrolled on the verified reply' do
          feed_shows(silk_bag, mat_in_bag)
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args)
                                      .and_return('You reverently lay your')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(1900)
          expect(DRCI).to have_received(:get_item?).with('#80050')
          expect(DRCI).not_to have_received(:get_item?).with('prayer tapestry', anything)
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(true)
          expect(DRC).not_to have_received(:message)
        end

        it 'reads the room from a Hash setting' do
          actions.instance_variable_set(:@prayer_mat_room, { 'id' => 2071 })
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('You reverently lay your')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(2071)
        end

        it 'reads a Hash setting whose id is a string of digits as that room' do
          actions.instance_variable_set(:@prayer_mat_room, { 'id' => '1900' })
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('You reverently lay your')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(1900)
        end

        it 'gets the mat by name from the mat container by its id when the feed does not answer' do
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('You reverently lay your')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(true)

          expect(DRCI).to have_received(:get_item?).with('prayer tapestry', '#70005')
        end

        it 'stows its hands before getting the mat' do
          feed_shows(silk_bag, mat_in_bag)
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('You reverently lay your')
          expect(DRCI).to receive(:stow_hands).ordered
          expect(DRCI).to receive(:get_item?).with('#80050').ordered.and_return(true)

          actions.walk_to_altar_or_prayer_mat(:dance)
        end

        it 'ends only this ritual, and gets nothing, when both hands are still full after stowing' do
          feed_shows(silk_bag, mat_in_bag)
          $right_hand = 'broadsword'
          $left_hand = 'target shield'

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(planned).to include(:kiss_altar, :incense, :wine)
          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the dance ritual: your hands are still full after stowing (broadsword, target shield), ' \
            "so your prayer tapestry can't be got out."
          )
        end

        it 'reaches the mat by the get by name when the setting shortens its noun ("prayer tap")' do
          actions.instance_variable_set(:@prayer_mat, 'prayer tap')
          feed_shows(silk_bag, mat_in_bag)
          allow(DRC).to receive(:bput).with('unroll prayer tap', any_args).and_return('You reverently lay your')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(true)

          expect(DRCI).to have_received(:get_item?).with('prayer tap', '#70005')
        end

        it 'matches only the verified unroll line: "You reverently lay your prayer mat at your feet, smoothing out its corners."' do
          seen = nil
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args) do |_command, *patterns|
            seen = patterns
            'You reverently lay your'
          end

          actions.walk_to_altar_or_prayer_mat(:dance)

          success = seen.first
          expect(success).to match('You reverently lay your prayer mat at your feet, smoothing out its corners.')
          expect(success).not_to match('Mallory says, "You reverently lay your mat down."')
          expect(seen.any? { |p| p.match?('What were you referring to?') }).to be(true)
        end

        it 'does not lay the mat out again once it is unrolled' do
          actions.instance_variable_set(:@mat_unrolled, true)

          expect(actions.walk_to_altar_or_prayer_mat(:incense)).to be(true)

          expect(DRCT).not_to have_received(:walk_to)
          expect(DRC).not_to have_received(:bput)
        end
      end

      describe 'when the mat is missing' do
        # 2026-12-29 14:54:08: "get my prayer tapestry from my watersilk
        # bag" -> "What were you referring to?"
        it 'skips the mat rituals for the run with one message when the get fails, and never unrolls' do
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.walk_to_altar_or_prayer_mat(:kiss_altar)).to be(false)

          expect(DRC).not_to have_received(:bput).with('unroll prayer tapestry', any_args)
          expect(actions.instance_variable_get(:@mat_unrolled)).to be_falsey
          expect(planned).to eq([:clean_anloral])
          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            "couldn't get your prayer tapestry from your watersilk bag (prayer_mat_container). " \
            'Check the prayer_mat and prayer_mat_container settings.'
          ).once
        end

        it 'says there is none when the feed lists the mat but its id is gone and the get by name fails' do
          feed_shows(silk_bag, mat_in_bag)
          allow(DRCI).to receive(:get_item?).and_return(false)

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'you have no prayer tapestry in your watersilk bag (prayer_mat_container). ' \
            'Check the prayer_mat and prayer_mat_container settings.'
          )
        end

        it 'names theurgy_supply_container and suggests prayer_mat_container when that is unset' do
          actions.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
          actions.instance_variable_set(:@prayer_mat_container, "traveler's pack")
          allow(DRCI).to receive(:get_item?).and_return(false)

          actions.walk_to_altar_or_prayer_mat(:wine)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            "couldn't get your prayer tapestry from your traveler's pack (theurgy_supply_container). " \
            'Check the prayer_mat setting, or set prayer_mat_container to the container the mat is in.'
          )
        end

        # 2026-12-29 14:54:09: "unroll prayer tapestry" -> "What were you
        # referring to?", then a 15 s wait, and the mat was marked unrolled.
        it 'skips the mat rituals, puts a held mat back and is not unrolled when the unroll is refused' do
          unroll_reply('What were you referring to?')
          $right_hand = 'prayer tapestry'
          $hand_ids = { 'prayer tapestry' => '80050' }

          expect(actions.walk_to_altar_or_prayer_mat(:incense)).to be(false)

          expect(actions.instance_variable_get(:@mat_unrolled)).to be_falsey
          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
          expect(planned).to eq([:clean_anloral])
          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'your prayer tapestry from your watersilk bag (prayer_mat_container) did not unroll ' \
            '(the game said "What were you referring to?"). Check the prayer_mat and prayer_mat_container settings.'
          )
        end

        # No hand holds the mat after UNROLL, and both ROLLs get no reply:
        # it may lie on the ground here, so it still counts as laid out and
        # no walk leaves it behind (safe_walk_to).
        it 'skips the mat rituals when the unroll gets no reply theurgy knows' do
          allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('')

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

          expect(actions.instance_variable_get(:@mat_unrolled)).to be(true)
          expect(DRC).to have_received(:message).with(/did not unroll \(no reply theurgy knows\)/)
        end

        # Player log, 2023-12-01: the script was paused while
        # UNROLL waited, "You reverently lay your prayer tapestry at your
        # feet, smoothing out its corners." came and was missed, and bput
        # timed out with the mat on the ground.
        describe 'with no reply theurgy knows' do
          before do
            feed_shows(silk_bag, mat_in_bag)
            allow(DRCI).to receive(:get_item?).with('#80050') do
              $right_hand = 'prayer tapestry'
              $hand_ids = { 'prayer tapestry' => '80050' }
              true
            end
          end

          def unroll_lays_it_down
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args) do
              $right_hand = nil
              ''
            end
          end

          def roll_picks_it_up
            allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do
              $right_hand = 'prayer tapestry'
              'You carefully gather up'
            end
          end

          it 'rolls a mat gone from the hand back up off the ground and puts it away, then skips the mat rituals' do
            unroll_lays_it_down
            roll_picks_it_up
            expect(DRCI).to receive(:stow_hands).ordered.twice
            expect(DRC).to receive(:bput).with('roll prayer tapestry', any_args).ordered

            expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
            expect(planned).to eq([:clean_anloral])
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
              'your prayer tapestry from your watersilk bag (prayer_mat_container) did not unroll (no reply theurgy knows). ' \
              'It had left your hand, so it was rolled back up and put away. Check the prayer_mat and prayer_mat_container settings.'
            )
          end

          it 'says the mat may still be on the ground when rolling it back up does not work either' do
            unroll_lays_it_down

            actions.walk_to_altar_or_prayer_mat(:dance)

            expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).twice
            expect(DRC).to have_received(:message).with(
              "Theurgy: couldn't roll up your prayer tapestry (no reply theurgy knows); it may still be on the ground here."
            )
            expect(DRC).to have_received(:message).with(/It had left your hand, and rolling it back up did not work\./)
          end

          it 'puts a mat still in hand back, rolls nothing, and no longer counts it as laid out' do
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('')

            actions.walk_to_altar_or_prayer_mat(:dance)

            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(DRC).not_to have_received(:bput).with('roll prayer tapestry', any_args)
            expect(actions.instance_variable_get(:@mat_unrolled)).to be_falsey
          end

          # DRCI.held_id('prayer tap') is nil: the noun in hand is
          # "tapestry". Only the id the get put in hand tells the mat is
          # still there, not on the ground.
          it 'puts back by id, and rolls nothing, a mat still in hand that the setting names by a shortened noun ("prayer tap")' do
            actions.instance_variable_set(:@prayer_mat, 'prayer tap')
            allow(DRCI).to receive(:get_item?).with('prayer tap', '#70005') do
              $right_hand = 'prayer tapestry'
              $hand_ids = { 'prayer tapestry' => '80050' }
              true
            end
            allow(DRC).to receive(:bput).with('unroll prayer tap', any_args).and_return('')

            expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

            expect(DRCI).to have_received(:get_item?).with('prayer tap', '#70005')
            expect(DRC).not_to have_received(:bput).with('roll prayer tap', any_args)
            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(DRC).to have_received(:message).with(/did not unroll \(no reply theurgy knows\)\. Check the prayer_mat/)
          end

          # STOW left a sword in the right hand; the get by name put the mat
          # in the left. The mat's id is the one new in hand after the get.
          it 'tracks the mat got by name by the id new in hand, not by one held before the get' do
            actions.instance_variable_set(:@snapshot, nil)
            $right_hand = 'steel broadsword'
            $hand_ids = { 'steel broadsword' => '90001' }
            allow(DRCI).to receive(:get_item?).with('prayer tapestry', '#70005') do
              $left_hand = 'prayer tapestry'
              $hand_ids = { 'steel broadsword' => '90001', 'prayer tapestry' => '80050' }
              true
            end
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('')

            actions.walk_to_altar_or_prayer_mat(:dance)

            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(DRCI).not_to have_received(:put_away_item?).with('#90001', anything)
          end

          it 'says the mat is still in hand when it does not go back in its container' do
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_return('')
            allow(DRCI).to receive(:put_away_item?).and_return(false)

            actions.walk_to_altar_or_prayer_mat(:dance)

            expect(DRC).to have_received(:message).with(
              /did not unroll \(no reply theurgy knows\)\. It is still in your hand: it did not go back in your watersilk bag \(prayer_mat_container\)\./
            )
          end
        end

        it 'rolls nothing after a refusal when the mat is not in hand' do
          unroll_reply('What were you referring to?')

          actions.walk_to_altar_or_prayer_mat(:dance)

          expect(DRC).not_to have_received(:bput).with('roll prayer tapestry', any_args)
          expect(DRCI).not_to have_received(:put_away_item?)
          expect(actions.instance_variable_get(:@mat_unrolled)).to be_falsey
        end

        # The game lays the mat out as UNROLL goes; a run stopped while
        # bput waits for the reply (a kill, or the missed reply of
        # 2023-12-01 in a player log) left @mat_unrolled false, and the
        # clean-up sent no ROLL.
        describe 'a run stopped while UNROLL waits for its reply' do
          let(:theurgy) { Theurgy.allocate.tap { |t| t.instance_variable_set(:@actions, actions) } }

          before do
            feed_shows(silk_bag, mat_in_bag)
            allow(DRCI).to receive(:get_item?).with('#80050') do
              $right_hand = 'prayer tapestry'
              $hand_ids = { 'prayer tapestry' => '80050' }
              true
            end
          end

          it 'leaves the mat counted as laid out, so the clean-up rolls it up off the ground and puts it away' do
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args) do
              $right_hand = nil
              raise Interrupt
            end
            allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do
              $right_hand = 'prayer tapestry'
              'You carefully gather up'
            end

            expect { actions.walk_to_altar_or_prayer_mat(:dance) }.to raise_error(Interrupt)
            theurgy.clean_up

            expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).once
            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
          end

          it 'puts a mat still in hand away by its id, with no ROLL' do
            allow(DRC).to receive(:bput).with('unroll prayer tapestry', any_args).and_raise(Interrupt)

            expect { actions.walk_to_altar_or_prayer_mat(:dance) }.to raise_error(Interrupt)
            theurgy.clean_up

            expect(DRC).not_to have_received(:bput).with('roll prayer tapestry', any_args)
            expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
            expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
          end
        end

        it 'lists only the mat rituals still planned, and the one running' do
          actions.instance_variable_set(:@rituals, [{ method: :wine, items: [] }, { method: :clean_anloral, items: [] }])
          allow(DRCI).to receive(:get_item?).and_return(false)

          actions.walk_to_altar_or_prayer_mat(:incense)

          expect(DRC).to have_received(:message).with(/\Atheurgy: skipping the prayer mat rituals \(incense, wine\) for this run/i)
        end

        it 'sends nothing and says nothing more for a later mat ritual' do
          allow(DRCI).to receive(:get_item?).and_return(false)
          actions.walk_to_altar_or_prayer_mat(:kiss_altar)

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

          expect(DRCT).to have_received(:walk_to).once
          expect(DRCI).to have_received(:get_item?).at_most(2).times
          expect(DRC).to have_received(:message).once
        end

        it 'does not fall back to the altar' do
          allow(DRCI).to receive(:get_item?).and_return(false)

          actions.walk_to_altar_or_prayer_mat(:kiss_altar)

          expect(DRCT).not_to have_received(:walk_to).with(1)
          expect(planned).not_to include(:clean_altar, :recite_prayer, :meditate_bead)
        end
      end

      describe 'theurgy_prayer_mat_room' do
        [nil, 'chapel', { 'room' => 1900 }, { 'id' => nil }].each do |setting|
          it "skips the mat rituals and unrolls nothing in the current room when it is #{setting.inspect}" do
            actions.instance_variable_set(:@prayer_mat_room, setting)

            expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

            expect(DRCT).not_to have_received(:walk_to)
            expect(DRCI).not_to have_received(:get_item?)
            expect(DRC).not_to have_received(:bput).with('unroll prayer tapestry', any_args)
            expect(planned).to eq([:clean_anloral])
            expect(DRC).to have_received(:message).with(
              /\ATheurgy: skipping the prayer mat rituals \(kiss_altar, dance, incense, wine\) for this run: theurgy_prayer_mat_room/
            ).once
          end
        end

        it 'says it is not set when it is nil' do
          actions.instance_variable_set(:@prayer_mat_room, nil)

          actions.walk_to_altar_or_prayer_mat(:dance)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'theurgy_prayer_mat_room, the room to lay out your prayer tapestry in, is not set. ' \
            'A valid setting looks like "theurgy_prayer_mat_room: 1900".'
          )
        end

        it 'ends the ritual with a message, and gets nothing, when the walk to the mat room fails' do
          allow(DRCT).to receive(:walk_to).with(1900).and_return(false)

          expect(actions.walk_to_altar_or_prayer_mat(:dance)).to be(false)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRC).not_to have_received(:bput).with('unroll prayer tapestry', any_args)
          expect(planned).to include(:incense, :wine)
          expect(DRC).to have_received(:message).with(
            "Theurgy: skipping the dance ritual: couldn't walk to room 1900 (theurgy_prayer_mat_room) to lay out your prayer tapestry."
          )
        end
      end

      describe 'the mat rituals' do
        before { allow(DRCI).to receive(:get_item?).with('prayer tapestry', '#70005').and_return(false) }

        it 'dance returns false and never dances' do
          expect(actions.dance).to be(false)

          expect(DRC).not_to have_received(:bput).with(/^dance/, any_args)
        end

        it 'incense returns false and gets no lighter or incense' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          allow(actions).to receive(:fput)

          expect(actions.incense).to be(false)

          expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
          expect(DRC).not_to have_received(:bput).with('get my pasabas', any_args)
          expect(actions).not_to have_received(:fput)
        end

        it 'wine returns false and neither gets the wine nor casts Bless' do
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCA).to receive(:cast_spell)

          expect(actions.wine).to be(false)

          expect(DRCI).not_to have_received(:get_item?).with('wine', anything)
          expect(DRCA).not_to have_received(:cast_spell)
        end

        it 'kiss_altar returns false and neither kneels nor kisses' do
          expect(actions.kiss_altar).to be(false)

          expect(DRC).not_to have_received(:bput).with(/^kneel|^kiss/, any_args)
        end
      end

      # R-29: kneel-on-mat was copied into kiss_altar and wine with the
      # unverified 'You humbly kneel' as its only pattern, so the no-mat
      # reply "You kneel down upon the ground." waited 15 s and the ritual
      # went on (2026-12-29 14:54:31-46). Replies verbatim from the
      # 2022-01-04 mat run and the 2026-12-29 run.
      describe 'kneeling on the mat' do
        include GameLineFeed

        before { actions.instance_variable_set(:@mat_unrolled, true) }

        def kneel_reply(reply)
          allow(DRC).to receive(:bput).with('kneel prayer tapestry', any_args).and_return(reply)
        end

        # KISS gets +line+ back as lich-5's bput reads it ('' when no
        # pattern matches it: the timeout).
        def kiss_reply(command, line)
          allow(DRC).to receive(:bput).with(command, any_args) { |_command, *patterns| game_reply([line], patterns) }
        end

        # KISS kneeling on the mat (player log, 2023-11-29).
        let(:mat_kiss_line) do
          'You bend forward to kiss a rainbow silk prayer tapestry appliqued with a dizzying myriad of fabrics and colors, ' \
            'a gesture of your humble devotions to the gods.'
        end

        it 'kneels on the mat and kisses it on the verified reply' do
          kneel_reply('You humbly kneel')
          kiss_reply('kiss prayer tapestry', mat_kiss_line)

          expect(actions.kiss_altar).to be(true)

          expect(DRC).to have_received(:bput).with('kiss prayer tapestry', any_args)
        end

        # No log holds this reply: the words come from combat-trainer
        # (d50584a2, 2018, "Handle kneeling in water with prayer mats"),
        # which counts it as kneeling for the same ritual.
        it 'counts "You kneel in the water" as kneeling and kisses the mat, without the 15 s wait' do
          seen = nil
          allow(DRC).to receive(:bput).with('kneel prayer tapestry', any_args) do |_command, *patterns|
            seen = patterns
            'You kneel in the water'
          end
          kiss_reply('kiss prayer tapestry', mat_kiss_line)

          expect(actions.kiss_altar).to be(true)

          expect(seen.any? { |p| p.match?('You kneel in the water') }).to be(true)
          expect(DRC).to have_received(:bput).with('kiss prayer tapestry', any_args)
        end

        it 'matches "You humbly kneel in the center of the prayer mat." as kneeling on the mat, and ends the wait on "You kneel down upon the ground." as a failure' do
          seen = nil
          allow(DRC).to receive(:bput).with('kneel prayer tapestry', any_args) do |_command, *patterns|
            seen = patterns
            'You humbly kneel'
          end

          actions.kiss_altar

          regexes = seen.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }
          expect(regexes.first).to match('You humbly kneel in the center of the prayer mat.')
          expect(regexes.first).not_to match('You kneel down upon the ground.')
          expect(regexes.drop(1).any? { |r| r.match?('You kneel down upon the ground.') }).to be(true)
          expect(regexes.first).not_to match('Mallory says, "You humbly kneel, I see."')
        end

        it 'does not kiss, stands and says why when the kneel lands on the ground' do
          kneel_reply('You kneel down upon the ground.')

          expect(actions.kiss_altar).to be(false)

          expect(DRC).not_to have_received(:bput).with('kiss prayer tapestry', any_args)
          expect(DRC).to have_received(:fix_standing).twice
          expect(DRC).to have_received(:message).with(
            'Theurgy: ending the kiss_altar ritual: kneeling on your prayer tapestry did not work ' \
            '(the game said "You kneel down upon the ground.").'
          )
        end

        it 'does not cast Bless or pour, and puts the wine back, when the kneel lands on the ground' do
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCA).to receive(:cast_spell).and_return(true)
          allow(actions).to receive(:complete_or_interrupt_research)
          kneel_reply('You kneel down upon the ground.')

          expect(actions.wine).to be(false)

          expect(DRCA).not_to have_received(:cast_spell)
          expect(DRC).not_to have_received(:bput).with('pour wine on prayer tapestry', any_args)
          expect(DRCI).to have_received(:put_away_item?).with('wine', '#70001')
          expect(DRC).to have_received(:message).with(/\ATheurgy: ending the wine ritual: kneeling on your prayer tapestry did not work/)
        end

        it 'ends the pour wait on "You don\'t need to POUR that.  Just PUT that where you\'d like it to go." (2026-12-29 14:54:48)' do
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCA).to receive(:cast_spell).and_return(true)
          allow(actions).to receive(:complete_or_interrupt_research)
          allow(actions).to receive(:continue_research)
          kneel_reply('You humbly kneel')
          seen = nil
          allow(DRC).to receive(:bput).with('pour wine on prayer tapestry', any_args) do |_command, *patterns|
            seen = patterns
            'You quietly pour'
          end

          expect(actions.wine).to be(true)

          regexes = seen.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }
          expect(regexes.any? { |r| r.match?("You don't need to POUR that.  Just PUT that where you'd like it to go.") }).to be(true)
          expect(regexes.any? { |r| r.match?('You quietly pour some of the silver wine onto the prayer mat.') }).to be(true)
        end

        describe 'a pour that does not work' do
          before do
            DRSpells._set_known_spells({ 'Bless' => true })
            allow(DRCA).to receive(:cast_spell).and_return(true)
            allow(actions).to receive(:complete_or_interrupt_research)
            allow(actions).to receive(:continue_research)
            kneel_reply('You humbly kneel')
          end

          def pour_reply(reply)
            allow(DRC).to receive(:bput).with('pour wine on prayer tapestry', any_args) do |_command, *patterns|
              patterns.find { |p| reply.match?(p.is_a?(Regexp) ? p : /#{p}/i) } ? reply : ''
            end
          end

          # 2026-12-29 14:54:48
          # The same reply as for a mat that was not laid out, so the message
          # names both causes.
          it 'returns false, puts the wine back and names both causes on "You don\'t need to POUR that.  Just PUT that where you\'d like it to go."' do
            pour_reply("You don't need to POUR that.  Just PUT that where you'd like it to go.")

            expect(actions.wine).to be(false)

            expect(DRCI).to have_received(:put_away_item?).with('wine', '#70001')
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the wine ritual: POUR refused the wine: it may not be blessed, or your prayer tapestry is not ' \
              'something to pour on ' \
              "(the game said \"You don't need to POUR that.  Just PUT that where you'd like it to go.\")."
            )
          end

          # Player log, 2024-05-07
          it 'ends the wait on "Maybe you should kneel." and returns false' do
            pour_reply('Maybe you should kneel.')

            expect(actions.wine).to be(false)

            expect(DRC).to have_received(:message).with(/pouring the wine on your prayer tapestry did not work \(the game said "Maybe you should kneel\."\)/)
          end

          it 'returns false on no reply theurgy knows' do
            pour_reply('')

            expect(actions.wine).to be(false)

            expect(DRC).to have_received(:message).with(/pouring the wine on your prayer tapestry did not work \(no reply theurgy knows\)/)
          end
        end

        it 'kneels on the ground and kisses the altar when there is no mat' do
          actions.instance_variable_set(:@prayer_mat, nil)
          actions.instance_variable_set(:@mat_unrolled, nil)
          # 2026-12-29 14:54:32; bput gives back the matched text.
          allow(DRC).to receive(:bput).with('kneel', any_args).and_return('You kneel down')
          # Player log, 2026-12-30, Shard altar 8178, kneeling.
          kiss_reply('kiss altar', 'You bend forward to kiss a carved wooden altar, a gesture of your humble devotions to the gods.')

          expect(actions.kiss_altar).to be(true)

          expect(DRC).to have_received(:bput).with('kneel', any_args)
          expect(DRC).to have_received(:bput).with('kiss altar', any_args)
        end

        # Player log, 2026-12-30 (Shard altar 8178, user-approved live
        # capture): KISS standing is the social kiss, "You kiss a carved
        # wooden altar!"; kneeling it is the devotion, "You bend forward to
        # kiss a carved wooden altar, a gesture of your humble devotions to
        # the gods.", in the words of the mat's devotion line. Only the
        # devotion line counts, at the mat and the altar alike.
        describe 'the kiss of devotion' do
          altar_devotion = 'You bend forward to kiss a carved wooden altar, a gesture of your humble devotions to the gods.'
          altar_social = 'You kiss a carved wooden altar!'

          before do
            actions.instance_variable_set(:@prayer_mat, nil)
            actions.instance_variable_set(:@mat_unrolled, nil)
            # Player log, 2026-12-30, Shard altar 8178; bput gives back
            # the matched text.
            allow(DRC).to receive(:bput).with('kneel', any_args) do |_command, *patterns|
              game_reply(['You kneel down upon the ground.'], patterns)
            end
          end

          it 'counts the kiss at the altar on the devotion line' do
            kiss_reply('kiss altar', altar_devotion)

            expect(actions.kiss_altar).to be(true)

            expect(DRC).not_to have_received(:message)
          end

          it 'returns false, stands and says why on the social kiss at the altar' do
            kiss_reply('kiss altar', altar_social)

            expect(actions.kiss_altar).to be(false)

            expect(DRC).to have_received(:fix_standing).twice
            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the kiss_altar ritual: kissing the altar was not the kiss of devotion ' \
              '(the game said "You kiss a carved wooden altar!").'
            )
          end

          # The social kiss ends KISS's wait, not the 15 s timeout.
          it 'waits for the devotion line or the social kiss, and only the game\'s own' do
            seen = nil
            allow(DRC).to receive(:bput).with('kiss altar', any_args) do |_command, *patterns|
              seen = patterns
              ''
            end

            actions.kiss_altar

            expect(game_reply([altar_devotion], seen)).to eq(altar_devotion)
            expect(game_reply([altar_social], seen)).to eq(altar_social)
            [altar_devotion, altar_social].each do |text|
              [%([General][Mallory] "#{text}"), %(Mallory says, "#{text}"), %(Mallory whispers, "#{text}")].each do |line|
                expect(game_reply([line], seen)).to eq(''), line
              end
            end
          end

          it 'returns false and says why when KISS gets no reply theurgy knows' do
            kiss_reply('kiss altar', '')

            expect(actions.kiss_altar).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the kiss_altar ritual: kissing the altar was not the kiss of devotion (no reply theurgy knows).'
            )
          end

          it 'does not count another player saying the devotion line' do
            kiss_reply('kiss altar', %(Mallory says, "#{altar_devotion}"))

            expect(actions.kiss_altar).to be(false)
          end

          it 'counts the kiss on the mat on the mat\'s devotion line' do
            actions.instance_variable_set(:@prayer_mat, 'prayer tapestry')
            actions.instance_variable_set(:@mat_unrolled, true)
            kneel_reply('You humbly kneel')
            kiss_reply('kiss prayer tapestry', mat_kiss_line)

            expect(actions.kiss_altar).to be(true)
          end

          it 'returns false and says why when the kiss on the mat gets no devotion line' do
            actions.instance_variable_set(:@prayer_mat, 'prayer tapestry')
            actions.instance_variable_set(:@mat_unrolled, true)
            kneel_reply('You humbly kneel')
            kiss_reply('kiss prayer tapestry', '')

            expect(actions.kiss_altar).to be(false)

            expect(DRC).to have_received(:message).with(
              'Theurgy: ending the kiss_altar ritual: kissing your prayer tapestry was not the kiss of devotion (no reply theurgy knows).'
            )
          end
        end
      end

      describe 'rolling it up' do
        # 2022-01-04: "You carefully gather up the delicate folds of a woven
        # dark green pine-needle prayer mat ..."
        it 'rolls the unrolled mat and puts it back in the mat container by the id it has in hand' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do
            $right_hand = 'prayer tapestry'
            $hand_ids = { 'prayer tapestry' => '80050' }
            'You carefully gather up'
          end

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
        end

        it 'matches the verified roll line and the 2026-12-29 refusal "You can\'t roll that."' do
          actions.instance_variable_set(:@mat_unrolled, true)
          seen = nil
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do |_command, *patterns|
            seen = patterns
            ''
          end

          actions.roll_prayer_mat

          expect(seen.first).to match('You carefully gather up the delicate folds of a woven dark green pine-needle prayer mat.')
          expect(seen.any? { |p| p.match?("You can't roll that.") }).to be(true)
        end

        # A refused ROLL means no mat of that name is here, and the walk
        # goes on, so the message does not say it may be on the ground.
        it 'says no mat is here to roll up and puts nothing away when the roll is refused' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return("You can't roll that.")

          expect(actions.roll_prayer_mat).to be(false)

          expect(DRCI).not_to have_received(:put_away_item?)
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
          expect(DRC).to have_received(:message).with(
            "Theurgy: found no prayer tapestry here to roll up (the game said \"You can't roll that.\")."
          )
          expect(DRC).not_to have_received(:message).with(/may still be on the ground/)
        end

        it 'says so when the rolled mat does not go back in its container' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return('You carefully gather up')
          allow(DRCI).to receive(:put_away_item?).and_return(false)

          expect(actions.roll_prayer_mat).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your prayer tapestry back in your watersilk bag (prayer_mat_container); it is still in your hand."
          )
        end

        # R-11 (layer 04 review): the mat counted as rolled after any
        # failed ROLL, and the next walk left it behind.
        it 'still counts the mat as laid out when both ROLLs get no reply theurgy knows and it is not in hand' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return('')

          expect(actions.roll_prayer_mat).to be(false)

          expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).twice
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(true)
          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't roll up your prayer tapestry (no reply theurgy knows); it may still be on the ground here."
          )
        end

        it 'does not walk away from a mat both ROLLs got no reply for, and says why' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return('')

          expect(actions.walked_to?(2, 'skipping the bathe ritual')).to be(false)

          expect(DRCT).not_to have_received(:walk_to)
          expect(DRC).to have_received(:message).with(
            'Theurgy: not walking to room 2, so as not to leave your prayer tapestry behind.'
          )
          expect(DRC).to have_received(:message).with('Theurgy: skipping the bathe ritual: couldn\'t walk to room 2.')
        end

        it 'tries the roll again at the next walk, and walks once the mat is gathered up' do
          actions.instance_variable_set(:@mat_unrolled, true)
          replies = ['', '', 'You carefully gather up']
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) { replies.shift }

          expect(actions.safe_walk_to(2)).to be(false)
          expect(actions.safe_walk_to(2)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(2).once
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
        end

        it 'walks on after a refused ROLL: nothing of that name is here to roll' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return("You can't roll that.")

          expect(actions.safe_walk_to(2)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(2)
        end

        it 'walks on with the rolled mat in hand when it does not go back in its container' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return('You carefully gather up')
          allow(DRCI).to receive(:put_away_item?).and_return(false)

          expect(actions.safe_walk_to(2)).to be(true)

          expect(DRCT).to have_received(:walk_to).with(2)
        end

        # A run stopped after ROLL gathered the mat up, before it was marked
        # rolled: STOW would put the mat in another container.
        it 'puts a mat already in hand away by its id, with no STOW or ROLL' do
          actions.instance_variable_set(:@mat_unrolled, true)
          actions.instance_variable_set(:@mat_id, '80050')
          $right_hand = 'prayer tapestry'
          $hand_ids = { 'prayer tapestry' => '80050' }
          allow(DRCI).to receive(:stow_hands)

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRCI).not_to have_received(:stow_hands)
          expect(DRC).not_to have_received(:bput).with('roll prayer tapestry', any_args)
          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
          expect(actions.instance_variable_get(:@mat_unrolled)).to be(false)
        end

        it 'still counts the mat as laid out when the roll is cut short, so the clean-up rolls it' do
          actions.instance_variable_set(:@mat_unrolled, true)
          allow(DRCI).to receive(:stow_hands).and_raise(RuntimeError, 'cut short')
          expect { actions.roll_prayer_mat }.to raise_error(RuntimeError, 'cut short')
          allow(DRCI).to receive(:stow_hands)
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args).and_return('You carefully gather up')

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).once
        end

        it 'sends nothing when no mat was laid out' do
          expect(actions.roll_prayer_mat).to be(true)

          expect(DRC).not_to have_received(:bput)
          expect(DRCI).not_to have_received(:put_away_item?)
        end

        it 'stows its hands before the roll' do
          actions.instance_variable_set(:@mat_unrolled, true)
          expect(DRCI).to receive(:stow_hands).ordered
          expect(DRC).to receive(:bput).with('roll prayer tapestry', any_args).ordered.and_return('You carefully gather up')

          actions.roll_prayer_mat
        end

        it 'rolls once more when the roll gets no reply theurgy knows and the mat is not in hand' do
          actions.instance_variable_set(:@mat_unrolled, true)
          replies = ['', 'You carefully gather up']
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) { replies.shift }

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).twice
          expect(DRCI).to have_received(:put_away_item?)
        end

        it 'puts the mat away, rolling no more, when it is in hand after a roll with no reply theurgy knows' do
          actions.instance_variable_set(:@mat_unrolled, true)
          actions.instance_variable_set(:@mat_id, '80050')
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do
            $right_hand = 'prayer tapestry'
            $hand_ids = { 'prayer tapestry' => '80050' }
            ''
          end

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).once
          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
        end

        it 'does not take another player\'s speech for a refusal of UNROLL, ROLL or POUR' do
          speech = ['Mallory says, "You need to be holding that first."', 'Mallory says, "It is not on the ground."',
                    'Mallory says, "Pour what?"', 'Mallory asks, "Pour what?"']
          lists = [described_class::MAT_UNROLL_REPLIES, described_class::MAT_ROLL_REPLIES, described_class::POUR_REPLIES]

          lists.product(speech).each do |patterns, line|
            expect(patterns.none? { |p| line.match?(p) }).to be(true), "#{line} matched #{patterns.inspect}"
          end
          # Player logs, 2022-04-17 and 2022-03-28
          ['You need to be holding that first.', 'You need to be holding that first!'].each do |line|
            expect(lists.take(2).all? { |patterns| patterns.any? { |p| line.match?(p) } }).to be(true)
          end
          # Player log, 2025-03-30
          expect(described_class::POUR_REPLIES.any? { |p| 'Pour what?'.match?(p) }).to be(true)
        end

        # The mat is put back by the id it had when got: with a second
        # tapestry in the other hand, DRCI.held_id('prayer tapestry')
        # answers nil, and a put by name could take either.
        it 'puts the rolled mat back by the id it had when got, not by its name, with another tapestry in the other hand' do
          actions.instance_variable_set(:@mat_unrolled, true)
          actions.instance_variable_set(:@mat_id, '80050')
          allow(DRC).to receive(:bput).with('roll prayer tapestry', any_args) do
            $right_hand = 'prayer tapestry'
            $left_hand = 'frayed prayer tapestry'
            $hand_ids = { 'prayer tapestry' => '80050', 'frayed prayer tapestry' => '80060' }
            'You carefully gather up'
          end

          expect(actions.roll_prayer_mat).to be(true)

          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
        end
      end

      # The 2026-12-29 14:53 run, replayed: no tapestry in the bag. Before
      # the fix it sent wave, kneel, pour and roll against nothing.
      it 'runs no mat ritual command after a failed get, and says why once' do
        allow(DRCI).to receive(:get_item?).and_return(false)
        allow(actions).to receive(:fput)
        DRSpells._set_known_spells({ 'Bless' => true })

        actions.perform_next_action while actions.rituals_remain? && actions.instance_variable_get(:@rituals).first[:method] != :clean_anloral
        actions.roll_prayer_mat

        expect(DRC).not_to have_received(:bput).with(/^(unroll|kneel|kiss|pour|roll|dance)/, any_args)
        expect(actions).not_to have_received(:fput).with(/^wave/)
        expect(DRC).to have_received(:message).with(/skipping the prayer mat rituals/).once
      end

      describe 'planning at startup' do
        let(:settings) do
          OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", theurgy_blacklist: [],
                         theurgy_whitelist: [], communes: [], theurgy_supply_levels: {}, tithe: false,
                         theurgy_use_prayer_mat: true, prayer_mat: 'prayer tapestry',
                         prayer_mat_container: 'watersilk bag', theurgy_prayer_mat_room: 1900)
        end

        before do
          $test_data.theurgy = {
            'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                      'flint_shop' => { 'id' => 3, 'price' => 10 }, 'wine_shop' => { 'id' => 4, 'price' => 10 } },
            'immortal_to_aspect' => {}
          }
          DRStats.circle = 20
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCI).to receive(:count_item_parts).and_return(0)
          allow(DRCI).to receive(:count_items_in_container).and_return(0)
        end

        def planned_at_start(actions)
          actions.instance_variable_get(:@rituals).map { |r| r[:method] }
        end

        it 'drops the mat rituals and their supplies, with one message, when the feed shows no mat in the mat container' do
          feed_lists(pack, silk_bag)

          actions = described_class.new(settings)

          expect(planned_at_start(actions)).not_to include(:kiss_altar, :dance, :incense, :wine)
          expect(planned_at_start(actions)).not_to include(:clean_altar, :recite_prayer)
          expect(actions.instance_variable_get(:@item_info).keys).not_to include('incense', 'wine', 'flint')
          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'you have no prayer tapestry in your watersilk bag (prayer_mat_container). ' \
            'Check the prayer_mat and prayer_mat_container settings.'
          ).once
          expect(DRC).not_to have_received(:message).with(/skipping the (incense|wine) ritual/)
        end

        # The feed lists the mat on the character, but not directly in the
        # mat container: theurgy gets it only from there, so the message
        # says where the read shows it.
        {
          'in your hand'      => -> { [feed_item('80050', 'a prayer tapestry', parent: nil, relation: 'righthand', noun: 'tapestry')] },
          'in a velvet pouch' => lambda {
            pouch = feed_bag(id: '70009', long: 'a velvet pouch')
            [pouch, feed_item('80050', 'a prayer tapestry', parent: pouch, noun: 'tapestry')]
          },
          'in a linen sack'   => lambda {
            sack = feed_box('70010', 'a linen sack', parent: silk_bag)
            [sack, feed_item('80050', 'a prayer tapestry', parent: sack, noun: 'tapestry')]
          }
        }.each do |place, items|
          it "drops the mat rituals and says the feed shows the mat #{place}" do
            elsewhere = instance_exec(&items)
            allow(elsewhere.last).to receive(:held?).and_return(true) if place == 'in your hand'
            feed_lists(pack, silk_bag, *elsewhere)

            actions = described_class.new(settings)

            expect(planned_at_start(actions)).not_to include(:kiss_altar, :dance, :incense, :wine)
            expect(DRC).to have_received(:message).with(
              'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
              "you have no prayer tapestry in your watersilk bag (prayer_mat_container). The startup read shows one #{place}. " \
              'Check the prayer_mat and prayer_mat_container settings.'
            ).once
          end
        end

        it 'names no place for a mat the feed shows off the character, in a box on the ground' do
          box = feed_box('70011', 'a wooden box')
          feed_lists(pack, silk_bag, box, feed_item('80050', 'a prayer tapestry', parent: box, noun: 'tapestry'))

          described_class.new(settings)

          expect(DRC).to have_received(:message).with(
            /you have no prayer tapestry in your watersilk bag \(prayer_mat_container\)\. Check the prayer_mat/
          ).once
        end

        it 'keeps the mat rituals when the feed shows the mat in the mat container' do
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(planned_at_start(actions)).to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).not_to have_received(:message).with(/prayer mat/)
        end

        it 'keeps the mat rituals for a get by name when the feed does not answer' do
          actions = described_class.new(settings)

          expect(planned_at_start(actions)).to include(:kiss_altar, :dance, :incense, :wine)
        end

        it 'looks for the mat in the supply container, and names that setting, when prayer_mat_container is unset' do
          settings.prayer_mat_container = nil
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(planned_at_start(actions)).not_to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).to have_received(:message).with(
            /you have no prayer tapestry in your traveler's pack \(theurgy_supply_container\)\./
          ).once
        end

        {
          'closed'                        => { closed: true },
          'locked'                        => { locked: true },
          'reached another way (an eddy)' => { in_selector: 'eddy' }
        }.each do |shape, flags|
          it "keeps the mat rituals, and says nothing, when the feed shows the mat container #{shape}" do
            feed_lists(pack, feed_bag(id: '70005', long: 'a watersilk bag', **flags))

            actions = described_class.new(settings)

            expect(planned_at_start(actions)).to include(:kiss_altar, :dance, :incense, :wine)
            expect(DRC).not_to have_received(:message).with(/prayer mat/)
          end
        end

        # The read names items by their whole noun (#8670): a shortened
        # setting names no mat, so the mat rituals are dropped with a message
        # rather than left to a GET by name.
        it 'drops the mat rituals with a message when the setting shortens the noun the feed lists ("prayer tap")' do
          settings.prayer_mat = 'prayer tap'
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(planned_at_start(actions)).not_to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).to have_received(:message).with(/you have no prayer tap in /).once
        end

        it 'drops the mat rituals with one message when theurgy_prayer_mat_room is not set' do
          settings.theurgy_prayer_mat_room = nil

          actions = described_class.new(settings)

          expect(planned_at_start(actions)).not_to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).to have_received(:message).with(/theurgy_prayer_mat_room, the room to lay out your prayer tapestry in, is not set/).once
        end

        it 'keeps restocking wine named in theurgy_supply_levels after dropping the mat rituals' do
          settings.theurgy_prayer_mat_room = nil
          settings.theurgy_supply_levels = { 'wine' => { 'min' => 2, 'target' => 4 } }

          actions = described_class.new(settings)

          expect(actions.instance_variable_get(:@item_info).keys).to include('wine')
        end
      end
    end

    # DR's parser reads a "." in an item name as a space, and players set
    # names that way: one character's theurgy_supply_container is
    # "traveler's.pack", and the 2026-12-29 14:53 run's `count my first
    # incense in my traveler's.pack` answered about "a scuffed traveler's
    # pack". lich-5's read matchers (v5.27.0 DRCI.worn_ref, carried_named)
    # split a name on blanks only, so "traveler's.pack" is one word and no
    # item's noun. Theurgy reads each "." as a space only where it matches
    # a setting against the inventory read, to find the item's id; the hands
    # are checked by id (the read's, or the one the hand gave at a get by
    # name), and commands by name send the setting as it is.
    describe "settings in DR's dot form" do
      # +name+ in the right hand, with the game's +id+ and +noun+.
      def holds(name, id, noun:)
        $right_hand = name
        $hand_ids = { name => id }
        $hand_nouns = { name => noun }
      end

      describe 'theurgy_supply_container at startup' do
        let(:settings) do
          OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's.pack", theurgy_blacklist: [],
                         theurgy_whitelist: [], communes: [], theurgy_supply_levels: {}, tithe: false)
        end

        before do
          $test_data.theurgy = {
            'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                      'flint_shop' => { 'id' => 3, 'price' => 10 }, 'wine_shop' => { 'id' => 4, 'price' => 10 } },
            'immortal_to_aspect' => {}
          }
          DRStats.circle = 20
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCI).to receive(:count_item_parts).and_return(0)
          allow(DRCI).to receive(:count_items_in_container).and_return(0)
        end

        it "finds the worn scuffed traveler's pack for the setting \"traveler's.pack\" and counts its supplies by id" do
          feed_lists(pack,
                     feed_item('80001', 'some burnt incense', parent: pack),
                     feed_item('80002', 'a flute of silver wine', parent: pack))
          # "There are seven parts left of the burnt incense." (log 13)
          allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)

          actions = described_class.new(settings)

          expect(actions.instance_variable_get(:@item_info)['incense']).to include(count: 7, on_hand: true)
          expect(actions.instance_variable_get(:@item_info)['wine']).to include(count: 1, on_hand: true)
          expect(DRCI).not_to have_received(:count_item_parts).with(/in my/)
          expect(DRCI).not_to have_received(:count_items_in_container)
          expect(DRC).not_to have_received(:message).with(/by name instead/)
        end

        it 'counts by name with the setting as it is, dot and all, when the feed does not answer' do
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
          allow(DRCI).to receive(:count_items_in_container).with('wine', "traveler's.pack").and_return(4)

          actions = described_class.new(settings)

          expect(actions.instance_variable_get(:@item_info)['wine'][:count]).to eq(4)
          expect(DRCI).to have_received(:count_item_parts).with("incense in my traveler's.pack")
        end
      end

      describe 'gets and put-backs' do
        let(:actions) do
          described_class.allocate.tap do |a|
            a.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
            a.instance_variable_set(:@theurgy_supply_container, "traveler's.pack")
          end
        end

        before do
          allow(DRCI).to receive(:get_item?).and_return(true)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
          allow(DRC).to receive(:bput).and_return('')
        end

        def feed_shows(*items)
          actions.instance_variable_set(:@snapshot, feed_lists(pack, *items))
        end

        it "names the supply container \"traveler's.pack\" by the worn pack's id" do
          expect(actions.supply_ref).to eq('#70001')
        end

        it "names the supply container by the setting, dot and all, when no single worn item has the setting's words" do
          $worn_items = []

          expect(actions.supply_ref).to eq("traveler's.pack")
        end

        it 'gets and puts back the water_holder "silver.chalice" by id' do
          actions.instance_variable_set(:@water_holder, 'silver.chalice')
          feed_shows(feed_item('80030', 'a silver chalice', parent: pack))

          expect(actions.with_water_holder('the holy water check') { true }).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80030')
          expect(DRCI).not_to have_received(:get_item?).with('silver.chalice', anything)
          expect(DRCI).to have_received(:put_away_item?).with('#80030', '#70001')
        end

        it 'puts a water_holder "silver.chalice" got by name back by the id the hand shows, however the run ends' do
          actions.instance_variable_set(:@water_holder, 'silver.chalice')
          allow(DRCI).to receive(:get_item?).with('silver.chalice', '#70001') do
            holds('silver chalice', '80030', noun: 'chalice')
            true
          end
          actions.get_water_holder('the holy water check')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80030', '#70001')
        end

        it 'checks the hands by the id the get gave for a water_holder "silver.chalice" that may be used up when its PUT fails' do
          allow(DRCI).to receive(:put_away_item?).and_return(false)
          allow(DRCI).to receive(:in_hands?).and_return(false)
          allow(DRCI).to receive(:in_hands?).with('#80030').and_return(true)

          expect(actions.put_supply_back('#80030', 'silver.chalice', 'the holy water refill', may_be_used_up: true)).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your silver.chalice back in your traveler's.pack (theurgy_supply_container) after " \
            'the holy water refill; check your hands.'
          )
        end

        # The degraded path: when the hand gives no id at the get, the end
        # of the run looks for the holder by the setting as written
        # (DRCI.held_id), which knows no dot-form name, so the holder stays
        # in hand, and that is said. A setting without a dot is found that
        # way ("puts a supply got by name back by the id the hand shows at
        # the end when it showed none at the get").
        it 'says to check the hands for a water_holder "silver.chalice" the setting as written does not find at the end when the hand gave no id at the get' do
          allow(DRCI).to receive(:held_id).and_call_original
          actions.instance_variable_set(:@water_holder, 'silver.chalice')
          allow(DRCI).to receive(:get_item?).with('silver.chalice', '#70001') do
            $right_hand = 'silver chalice'
            true
          end
          actions.get_water_holder('the holy water check')
          holds('silver chalice', '80030', noun: 'chalice')

          actions.put_taken_supplies_back

          expect(actions.supplies_taken.keys).to eq(['silver.chalice'])
          expect(DRCI).to have_received(:held_id).with('silver.chalice').at_least(:once)
          expect(DRCI).not_to have_received(:put_away_item?)
          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't tell which item in your hands is your silver.chalice (the get by name gave no id for it), " \
            'so it was not put back; check your hands.'
          )
        end

        it 'says nothing more for a supply recorded by name when the hand holds only supplies recorded by id' do
          actions.took_out('silver.chalice', 'silver.chalice')
          actions.took_out('#80002', 'wine')
          holds('flute of silver wine', '80002', noun: 'wine')

          actions.put_taken_supplies_back

          expect(DRCI).to have_received(:put_away_item?).with('#80002', '#70001')
          expect(DRC).not_to have_received(:message).with(/couldn't tell which item/)
        end

        it 'names a water_holder "silver.chalice" got by name by the id the hand shows for it' do
          actions.instance_variable_set(:@water_holder, 'silver.chalice')
          allow(DRCI).to receive(:get_item?).with('silver.chalice', '#70001') do
            holds('silver chalice', '80030', noun: 'chalice')
            true
          end

          actions.get_water_holder('the holy water check')

          expect(actions.supplies_taken.keys).to eq(['#80030'])
        end

        # Only the inventory read is matched by name. An item got by name
        # takes its id from the hand at the get (DRCI.id_into_hand), so no
        # name is matched against the hands afterwards: a setting that
        # shortens the noun, as the game allows ("silver.chal" for a
        # chalice), is no noun lich-5's DRCI.held_id knows.
        it 'puts a water_holder "silver.chal" got by name back at the end by the id the hand gave at the get' do
          actions.instance_variable_set(:@water_holder, 'silver.chal')
          allow(DRCI).to receive(:get_item?).with('silver.chal', '#70001') do
            holds('silver chalice', '80030', noun: 'chalice')
            true
          end

          expect(actions.get_water_holder('the holy water check')).to eq('#80030')
          actions.put_taken_supplies_back

          expect(actions.supplies_taken.keys).to eq(['#80030'])
          expect(DRCI).to have_received(:put_away_item?).with('#80030', '#70001')
        end

        it 'gets the flint_lighter "glaes.pasa" by name and records it by the id the hand gave, to go back in the supply container at the end' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasa')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRC).to receive(:bput).with('get my glaes.pasa', any_args) do
            holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
            'You get'
          end

          expect(actions.get_lighter).to be(true)

          expect(actions.supplies_taken).to eq('#80012' => { name: 'glaes.pasa', label: 'glaes.pasa (flint_lighter)', put_in: :supply, snuff: false })
          expect(DRC).not_to have_received(:message).with(/skipping the incense ritual/)
        end

        # The degraded path: the hand shows the lighter only after
        # DRCI.id_into_hand stopped looking, so the setting as written
        # finds it (DRCI.held_id); a dot-form setting would not.
        it 'counts a flint_lighter "pasabas" got by name when the hand shows it only after id_into_hand stopped looking' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRCI).to receive(:id_into_hand) do |&get|
            get.call
            holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
            nil
          end

          expect(actions.get_lighter).to be(true)

          expect(DRC).to have_received(:bput).with('get my pasabas', any_args)
          expect(actions.supplies_taken.keys).to eq(['#80012'])
        end

        # The hand showed the lighter after DRCI.id_into_hand stopped
        # looking: one more look at the hands finds it new since the GET,
        # by id, where the setting as written ("glaes.pasabas") finds none.
        it 'records a flint_lighter "glaes.pasabas" got by name by the id new in hand when the hand shows it only after id_into_hand stopped looking' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRCI).to receive(:id_into_hand) do |&get|
            get.call
            holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
            nil
          end

          expect(actions.get_lighter).to be(true)

          expect(actions.supplies_taken.keys).to eq(['#80012'])
        end

        it 'gets the theurgy_lighter "golden.croc" by name from the supply container and names it by the id the hand gave' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.croc')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRCI).to receive(:get_item?).with('golden.croc', '#70001') do
            holds('small golden crocodile', '80020', noun: 'crocodile')
            true
          end

          expect(actions.get_theurgy_lighter).to eq(ref: '#80020', put_in: '#70001')

          expect(actions.supplies_taken.keys).to eq(['#80020'])
        end

        it 'names the supply container when the theurgy_lighter "golden.croc" got there by name cannot be put back by its id' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.croc')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRCI).to receive(:get_item?).with('golden.croc', '#70001') do
            holds('small golden crocodile', '80020', noun: 'crocodile')
            true
          end
          allow(DRCI).to receive(:put_away_item?).with('#80020', '#70001').and_return(false)

          expect(actions.put_theurgy_lighter_back(actions.get_theurgy_lighter)).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your golden.croc (theurgy_lighter) back in your traveler's.pack (theurgy_supply_container)."
          )
        end

        it 'gets the prayer_mat "prayer.tap" by name from the prayer_mat_container and names it by the id the hand gave' do
          $worn_items = [worn_pack, OpenStruct.new(id: '70005', noun: 'bag', name: 'watersilk bag')]
          actions.instance_variable_set(:@prayer_mat, 'prayer.tap')
          actions.instance_variable_set(:@prayer_mat_container, 'watersilk.bag')
          allow(DRCI).to receive(:get_item?).with('prayer.tap', '#70005') do
            holds('prayer tapestry', '80050', noun: 'tapestry')
            true
          end

          expect(actions.get_mat(nil)).to eq('#80050')
        end

        it 'gets the flint_lighter "glaes.pasabas" by id' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          feed_shows(feed_item('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", parent: pack, noun: 'pasabas'))

          expect(actions.get_lighter).to be(true)

          expect(DRCI).to have_received(:get_item?).with('#80012')
        end

        it 'gets no flint_lighter "glaes.pasabas" when the startup read lists the one in hand' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          feed_shows(feed_held('80012', "a scarlet glaes pasabas inlaid with Eth'ral'khh symbols", noun: 'pasabas'))
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')

          expect(actions.get_lighter).to be(true)

          expect(DRCI).not_to have_received(:get_item?)
          expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
        end

        it 'gets the flint_lighter "glaes.pasabas" by name, the setting as it is, and counts it got by the id new in hand' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRC).to receive(:bput).with('get my glaes.pasabas', any_args) do
            holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
            'You get'
          end

          expect(actions.get_lighter).to be(true)

          expect(DRC).to have_received(:bput).with('get my glaes.pasabas', any_args)
          expect(actions.supplies_taken.keys).to eq(['#80012'])
        end

        it 'gets no theurgy_lighter "golden.crocodile" when the startup read lists the one in hand' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          feed_shows(feed_held('80020', 'a small golden crocodile'))
          holds('small golden crocodile', '80020', noun: 'crocodile')

          expect(actions.get_theurgy_lighter).to eq(ref: '#80020', put_in: :keep)

          expect(DRCI).not_to have_received(:get_item?)
        end

        it 'puts the prayer_mat "prayer.tapestry" in hand away by the id it was got by, in the prayer_mat_container by the worn bag\'s id' do
          $worn_items = [worn_pack, OpenStruct.new(id: '70005', noun: 'bag', name: 'watersilk bag')]
          actions.instance_variable_set(:@prayer_mat, 'prayer.tapestry')
          actions.instance_variable_set(:@prayer_mat_container, 'watersilk.bag')
          actions.instance_variable_set(:@mat_id, '80050')
          holds('prayer tapestry', '80050', noun: 'tapestry')

          expect(actions.mat_in_hand?).to be(true)
          expect(actions.put_mat_away).to be(true)

          expect(DRCI).to have_received(:put_away_item?).with('#80050', '#70005')
        end

        it 'gets the theurgy_lighter "golden.crocodile" by id and puts it back in its own container' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          belt_pouch = feed_bag(id: '70002', long: 'a leather belt pouch')
          feed_shows(belt_pouch, feed_item('80020', 'a small golden crocodile', parent: belt_pouch))

          lighter = actions.get_theurgy_lighter

          expect(lighter).to eq(ref: '#80020', put_in: '#70002')
          expect(DRCI).not_to have_received(:get_item?).with('golden.crocodile', anything)
        end

        it 'names the theurgy_lighter\'s own container when the lighter got by id there cannot be put back' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          belt_pouch = feed_bag(id: '70002', long: 'a leather belt pouch')
          feed_shows(belt_pouch, feed_item('80020', 'a small golden crocodile', parent: belt_pouch))
          allow(DRCI).to receive(:put_away_item?).with('#80020', '#70002').and_return(false)

          expect(actions.put_theurgy_lighter_back(actions.get_theurgy_lighter)).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your golden.crocodile (theurgy_lighter) back in a leather belt pouch."
          )
        end

        # Where the PUT went, not where the read saw the item: a lighter
        # the get by name took from the supply container has its failed PUT
        # said against that container, even when the read listed its id in
        # another one.
        it 'names the supply container for a theurgy_lighter got there by name whose id the read lists in another container' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          belt_pouch = feed_bag(id: '70002', long: 'a leather belt pouch', closed: true)
          feed_shows(belt_pouch, feed_item('80020', 'a small golden crocodile', parent: belt_pouch))
          allow(DRCI).to receive(:get_item?).with('#80020').and_return(false)
          allow(DRCI).to receive(:exists?).with('#80020').and_return(true)
          allow(DRCI).to receive(:get_item?).with('golden.crocodile', '#70001') do
            holds('small golden crocodile', '80020', noun: 'crocodile')
            true
          end
          allow(DRCI).to receive(:put_away_item?).with('#80020', '#70001').and_return(false)

          lighter = actions.get_theurgy_lighter
          expect(lighter).to eq(ref: '#80020', put_in: '#70001')
          expect(actions.put_theurgy_lighter_back(lighter)).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: couldn't put your golden.crocodile (theurgy_lighter) back in your traveler's.pack (theurgy_supply_container)."
          )
        end

        it 'gets the theurgy_lighter "golden.crocodile" from the supply container when the read lists another item in hand' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          feed_shows(feed_held('80099', 'an iron chain'), feed_item('80020', 'a small golden crocodile', parent: pack))
          holds('iron chain', '80099', noun: 'chain')

          expect(actions.get_theurgy_lighter).to eq(ref: '#80020', put_in: '#70001')

          expect(DRCI).to have_received(:get_item?).with('#80020')
        end

        # With no inventory read the hands are checked by the setting as
        # written (DRCI.held_id), which knows no dot-form name, so the GET
        # by name goes out for a lighter already in hand. lich-5's
        # DRCI.get_item? counts it got (an item of the noun is in hand) and
        # nothing new reaches the hand: the get reached the lighter held
        # before it, which stays where it is.
        it 'keeps a theurgy_lighter "golden.crocodile" already in hand where it is when, with no read, a GET by name reaches it' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          actions.instance_variable_set(:@snapshot, nil)
          holds('small golden crocodile', '80020', noun: 'crocodile')
          allow(DRCI).to receive(:get_item?).with('golden.crocodile', '#70001').and_return(false)
          allow(DRCI).to receive(:get_item?).with('golden.crocodile').and_return(true)

          expect(actions.get_theurgy_lighter).to eq(ref: '#80020', put_in: :keep)

          expect(actions.supplies_taken).to be_empty
        end

        # With no read, the hands are matched by the setting with each "."
        # read as a space, so the held crocodile is known without a GET.
        it 'keeps a theurgy_lighter "golden.crocodile" already in hand, with no read, and sends no GET for it' do
          actions.instance_variable_set(:@theurgy_lighter, 'golden.crocodile')
          actions.instance_variable_set(:@snapshot, nil)
          holds('small golden crocodile', '80020', noun: 'crocodile')

          expect(actions.get_theurgy_lighter).to eq(ref: '#80020', put_in: :keep)

          expect(DRCI).not_to have_received(:get_item?)
          expect(actions.supplies_taken).to be_empty
        end

        it 'counts a flint_lighter "glaes.pasabas" already in hand as got, with no read, sends no GET and records nothing' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')

          expect(actions.get_lighter).to be(true)

          expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
          expect(actions.supplies_taken).to be_empty
          expect(DRC).not_to have_received(:message).with(/skipping the incense ritual/)
        end

        # "You are already holding that." is GET's reply for an item in
        # hand (player log, 2026-12-20: `get my throwing club`): a held
        # lighter the hands' name check misses (a shortened noun, "pasa",
        # which the game takes) still counts as got.
        it 'counts a flint_lighter "glaes.pasa" as got, recording nothing, when with no read the GET says it is held' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasa')
          actions.instance_variable_set(:@snapshot, nil)
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
          allow(DRC).to receive(:bput).with('get my glaes.pasa', any_args).and_return('You are already holding that.')

          expect(actions.get_lighter).to be(true)

          expect(DRC).to have_received(:bput).with('get my glaes.pasa', any_args) do |*args|
            expect(args).to include('^You are already holding')
          end
          expect(actions.supplies_taken).to be_empty
        end

        it 'gets no flint_lighter "glaes.pasabas" theurgy got this run and still holds, with no read' do
          actions.instance_variable_set(:@flint_lighter, 'glaes.pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')
          actions.took_out('#80012', 'glaes.pasabas', put_in: :stow)

          expect(actions.get_lighter).to be(true)

          expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
        end

        it 'gets no flint_lighter "pasabas" in hand when the startup read lists no item in hand' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          feed_shows
          holds('scarlet glaes pasabas', '80012', noun: 'pasabas')

          expect(actions.get_lighter).to be(true)

          expect(DRC).not_to have_received(:bput).with(/^get/, any_args)
          expect(DRCI).not_to have_received(:get_item?)
        end

        it 'says the flint_lighter "pasabas" was not got, without waiting on the hand, when the GET by name finds none' do
          actions.instance_variable_set(:@flint_lighter, 'pasabas')
          actions.instance_variable_set(:@snapshot, nil)
          allow(DRC).to receive(:bput).with('get my pasabas', any_args).and_return('What were you referring to?')
          looked = nil
          allow(DRCI).to receive(:id_into_hand) do |&get|
            looked = get.call
            nil
          end

          expect(actions.get_lighter).to be(false)

          expect(looked).to be(false)
          expect(DRC).to have_received(:message).with(/skipping the incense ritual/)
        end
      end

      describe 'prayer_mat and prayer_mat_container at startup' do
        let(:worn_silk_bag) { OpenStruct.new(id: '70005', noun: 'bag', name: 'watersilk bag') }
        let(:silk_bag) { feed_bag(id: '70005', long: 'a watersilk bag') }
        let(:settings) do
          OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", theurgy_blacklist: [],
                         theurgy_whitelist: [], communes: [], theurgy_supply_levels: {}, tithe: false,
                         theurgy_use_prayer_mat: true, prayer_mat: 'prayer.tapestry',
                         prayer_mat_container: 'watersilk.bag', theurgy_prayer_mat_room: 1900)
        end

        before do
          $worn_items = [worn_pack, worn_silk_bag]
          $test_data.theurgy = {
            'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                      'flint_shop' => { 'id' => 3, 'price' => 10 }, 'wine_shop' => { 'id' => 4, 'price' => 10 } },
            'immortal_to_aspect' => {}
          }
          DRStats.circle = 20
          DRSpells._set_known_spells({ 'Bless' => true })
          allow(DRCI).to receive(:count_item_parts).and_return(0)
          allow(DRCI).to receive(:count_items_in_container).and_return(0)
        end

        def mat_in_bag
          feed_item('80050', 'a midnight-blue nightsilk prayer tapestry with elegant black fringe', parent: silk_bag, noun: 'tapestry')
        end

        it 'keeps the mat rituals for the prayer_mat "prayer.tapestry" the feed shows in its container' do
          settings.prayer_mat_container = 'watersilk bag'
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(actions.instance_variable_get(:@rituals).map { |r| r[:method] }).to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).not_to have_received(:message).with(/prayer mat/)
        end

        it 'finds the mat by id in the prayer_mat_container "watersilk.bag"' do
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(actions.mat_ids).to eq(['80050'])
        end

        # DRCI.carried_named lists nothing inside a container lich-5 takes
        # for a trash can by its noun (a basket), so the read can't say the
        # mat is missing there: the mat is got by name and its rituals stay.
        # (Before, the shortened-noun check happened to give nil here too.)
        it 'keeps the mat rituals, for a get by name, when the prayer_mat_container is a basket' do
          worn_basket = OpenStruct.new(id: '70006', noun: 'basket', name: 'wicker basket')
          basket = feed_bag(id: '70006', long: 'a wicker basket')
          $worn_items = [worn_pack, worn_basket]
          settings.prayer_mat_container = 'wicker basket'
          feed_lists(pack, basket,
                     feed_item('80050', 'a midnight-blue nightsilk prayer tapestry with elegant black fringe', parent: basket, noun: 'tapestry'))

          actions = described_class.new(settings)

          expect(actions.mat_ids).to be_nil
          expect(actions.instance_variable_get(:@rituals).map { |r| r[:method] }).to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).not_to have_received(:message).with(/prayer mat/)
        end

        it 'drops the mat rituals with a message when the prayer_mat "prayer.tap" shortens the noun the feed lists (#8670)' do
          settings.prayer_mat = 'prayer.tap'
          settings.prayer_mat_container = 'watersilk bag'
          feed_lists(pack, silk_bag, mat_in_bag)

          actions = described_class.new(settings)

          expect(actions.instance_variable_get(:@rituals).map { |r| r[:method] }).not_to include(:kiss_altar, :dance, :incense, :wine)
          expect(DRC).to have_received(:message).with(/you have no prayer.tap in /).once
        end

        it 'says where the startup read shows the prayer_mat "prayer.tapestry" when it is not in its container' do
          pouch = feed_bag(id: '70009', long: 'a velvet pouch')
          feed_lists(pack, silk_bag, pouch, feed_item('80050', 'a prayer tapestry', parent: pouch, noun: 'tapestry'))

          described_class.new(settings)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'you have no prayer.tapestry in your watersilk.bag (prayer_mat_container). The startup read shows one in a velvet pouch. ' \
            'Check the prayer_mat and prayer_mat_container settings.'
          ).once
        end

        it 'drops the mat rituals naming the settings as they are when the feed shows no mat in "watersilk.bag"' do
          feed_lists(pack, silk_bag)

          described_class.new(settings)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the prayer mat rituals (kiss_altar, dance, incense, wine) for this run: ' \
            'you have no prayer.tapestry in your watersilk.bag (prayer_mat_container). ' \
            'Check the prayer_mat and prayer_mat_container settings.'
          ).once
        end
      end
    end
  end

  # Layer 07: every wait ends. DANCE goes again only on a reply that says
  # the dance goes on, and at most DANCE_ATTEMPTS times; each closing-line
  # wait has a time limit; a ritual whose walk fails ends with a message.
  describe 'bounded waits and failed walks' do
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
        a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
        a.instance_variable_set(:@communes, [])
      end
    end

    before do
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:fix_standing)
      allow(actions).to receive(:pause)
      allow(actions).to receive(:waitrt?)
    end

    # lich-5 DRC.bput: Strings become /x/i, the first pattern a line matches
    # gives the matched text, and a line none matches leaves bput to time
    # out with ''. Each DANCE gets the next line; one DANCE more than there
    # are lines raises, so a loop with no bound fails instead of hanging.
    def dance_replies(*lines)
      sent = 0
      allow(DRC).to receive(:bput).with(/^dance/, any_args) do |_command, *patterns|
        line = lines.fetch(sent) { raise "DANCE sent #{sent + 1} times for #{lines.size} replies: the loop has no bound" }
        sent += 1
        regex = patterns.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }.find { |r| r.match?(line) }
        regex ? line[regex] : ''
      end
    end

    describe '#dance' do
      before { allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true) }

      it 'dances until the closing line, three DANCEs in the logged run, and says nothing' do
        # 2022-01-04 mat run, 21:44:53-21:45:13, verbatim.
        dance_replies('You begin to dance, your eyes shut tightly and your head thrown back...',
                      'Your actions grow in intensity as you dance, seeking to gain the attention of your deity.',
                      'Your dance reaches its conclusion flawlessly, finishing with a graceful flourish and a triumphant smile on your face.')

        expect(actions.dance).to be(true)

        expect(DRC).to have_received(:bput).with(/^dance/, any_args).exactly(3).times
        expect(DRC).to have_received(:fix_standing).twice
        expect(DRC).not_to have_received(:message)
      end

      # "In YOUR condition?  You must be joking." (game logs, 2023, starting the
      # line) carries the pattern in another case, and bput returns the
      # game's case. R-26: the closing and step lines start the game's line,
      # so a mid-line "in your condition" no longer ends the dance.
      it 'ends the dance on a closing line that carries its pattern in another case' do
        dance_replies('In YOUR condition?  You must be joking.')

        expect(actions.dance).to be(true)

        expect(DRC).to have_received(:bput).with(/^dance/, any_args).once
        expect(DRC).not_to have_received(:message)
      end

      it "ends after one DANCE, and says so, on the refusal 'Maybe you should unroll your prayer mat.'" do
        actions.instance_variable_set(:@prayer_mat, 'prayer mat')
        actions.instance_variable_set(:@mat_unrolled, true)
        # Player log, 2022-03-28: the old loop sent DANCE every 16 s for 9 minutes.
        dance_replies('Maybe you should unroll your prayer mat.')

        expect(actions.dance).to be(false)

        expect(DRC).to have_received(:bput).with('dance prayer mat', any_args).once
        expect(DRC).to have_received(:message).with(
          'Theurgy: ending the dance ritual: dancing on your prayer mat did not work (no reply theurgy knows).'
        )
      end

      it "ends after one DANCE at the altar on the reply 'Somehow, I think that might be a bit difficult to do.'" do
        # Player log, 2023-11-29, after "[Assuming you mean the mat.]".
        dance_replies('Somehow, I think that might be a bit difficult to do.')

        expect(actions.dance).to be(false)

        expect(DRC).to have_received(:bput).with('dance ', any_args).once
        expect(DRC).to have_received(:message).with(
          'Theurgy: ending the dance ritual: dancing at the altar did not work (no reply theurgy knows).'
        )
      end

      it 'stops after 10 DANCEs, and says so, when the dance goes on and never closes' do
        dance_replies(*Array.new(30, 'Your actions grow in intensity as you dance, seeking to gain the attention of your deity.'))

        expect(actions.dance).to be(false)

        expect(DRC).to have_received(:bput).with(/^dance/, any_args).exactly(10).times
        expect(DRC).to have_received(:message).with('Theurgy: ending the dance ritual: no closing line after 10 DANCEs.')
      end

      it 'does not dance when the altar or prayer mat cannot be reached' do
        allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(false)
        dance_replies

        expect(actions.dance).to be(false)

        expect(DRC).not_to have_received(:bput).with(/^dance/, any_args)
      end
    end

    # Each closing-line wait gives up (lich-5 matchtimeout), and runs only
    # after the command it waits on worked. lich-5 waitfor has no time limit:
    # it is stubbed to raise, so a wait that could hang fails here.
    describe 'closing-line waits' do
      before do
        allow(actions).to receive(:waitfor).and_raise('waitfor has no time limit: this wait would never end')
        allow(actions).to receive(:matchtimeout).and_return(false)
        allow(actions).to receive(:safe_walk_to).and_return(true)
        allow(actions).to receive(:move).and_return(true)
        allow(DRCI).to receive(:stow_hands)
      end

      describe '#bathe' do
        before do
          actions.instance_variable_set(:@data, { 'bath' => { 'id' => 11_690, 'path_in' => ['go pool'], 'path_out' => ['out'] } })
          allow(actions).to receive(:get_supply).and_return('#80001')
          allow(actions).to receive(:put_supply).and_return(true)
          allow(DRC).to receive(:bput).with(/^rub my/, any_args) do |_command, *patterns|
            # Player log, 2022-03-20 (Kaerna bath, 13215), verbatim.
            line = 'You rub the sage into your skin, splashing some of the water from the pool onto your body to further the work of the herbs.'
            patterns.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }.find { |r| r.match?(line) }.then { |r| r ? line[r] : '' }
          end
        end

        it 'rubs both herbs, waits at most 300 seconds to wake, stands and walks out' do
          allow(actions).to receive(:matchtimeout).and_return('You wake up once more, blinking dazedly.')

          expect(actions.bathe).to be(true)

          expect(DRC).to have_received(:bput).with('rub my sage', any_args)
          expect(DRC).to have_received(:bput).with('rub my lavender', any_args)
          expect(actions).to have_received(:matchtimeout).with(300, '^[^"]*?You wake up once more, blinking dazedly.')
          expect(DRC).to have_received(:fix_standing)
          expect(actions).to have_received(:move).with('out')
          expect(DRC).not_to have_received(:message)
        end

        it 'gives up after 300 seconds, says so, and still stands and walks out' do
          expect(actions.bathe).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: ending the bathe ritual: you didn't wake from the bath within 300 seconds.")
          expect(DRC).to have_received(:fix_standing)
          expect(actions).to have_received(:move).with('out')
        end

        it 'rubs nothing, waits for nothing and says so when going into the pool does not work' do
          allow(actions).to receive(:move).with('go pool').and_return(nil)

          expect(actions.bathe).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: ending the bathe ritual: going 'go pool' did not work.")
          expect(actions).not_to have_received(:get_supply)
          expect(actions).not_to have_received(:matchtimeout)
          expect(actions).not_to have_received(:move).with('out')
        end

        it 'puts the herb back, walks out and waits for nothing when RUB gets no reply theurgy knows' do
          allow(DRC).to receive(:bput).with('rub my sage', any_args).and_return('')

          expect(actions.bathe).to be(false)

          expect(DRC).to have_received(:message).with('Theurgy: ending the bathe ritual: rubbing your sage did not work (no reply theurgy knows).')
          expect(actions).to have_received(:put_supply).with('#80001')
          expect(DRC).not_to have_received(:bput).with('rub my lavender', any_args)
          expect(actions).not_to have_received(:matchtimeout)
          expect(actions).to have_received(:move).with('out')
        end
      end

      describe '#clean_altar' do
        before do
          actions.instance_variable_set(:@water_holder, 'chalice')
          allow(actions).to receive(:holy_water_ready?).and_return(true)
          allow(actions).to receive(:get_supply).and_return('#80040')
          allow(actions).to receive(:put_supply).and_return(true)
        end

        it 'waits at most 90 seconds for the job to finish after the CLEAN start line' do
          # Player log, 2022-03-20, verbatim.
          allow(DRC).to receive(:bput).with('clean altar with holy water', any_args)
                                      .and_return('You begin to wash a black obsidian altar with your holy water.')
          allow(actions).to receive(:matchtimeout)
            .and_return('You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.')

          expect(actions.clean_altar).to be(true)

          expect(actions).to have_received(:matchtimeout).with(90, TheurgyActions::ALTAR_WASH_FINISHED)
          expect(actions).to have_received(:put_supply).with('#80040')
        end

        it 'waits for nothing, puts the holder back and says so when CLEAN gets no reply theurgy knows' do
          allow(DRC).to receive(:bput).with('clean altar with holy water', any_args).and_return('')

          expect(actions.clean_altar).to be(false)

          expect(actions).not_to have_received(:matchtimeout)
          expect(actions).to have_received(:put_supply).with('#80040')
          expect(DRC).to have_received(:message).with('Theurgy: ending the clean_altar ritual: cleaning the altar did not work (no reply theurgy knows).')
        end

        it 'gives up after 90 seconds, puts the holder back and says so when the job never finishes' do
          allow(DRC).to receive(:bput).with('clean altar with holy water', any_args)
                                      .and_return('You begin to wash a living wood altar with your holy water.')

          expect(actions.clean_altar).to be(false)

          expect(actions).to have_received(:put_supply).with('#80040')
          expect(DRC).to have_received(:message).with("Theurgy: ending the clean_altar ritual: the cleaning didn't finish within 90 seconds.")
        end
      end

      describe '#study_wall' do
        before do
          allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('You grasp hold of the silver candlestick and pull it back')
          allow(DRC).to receive(:bput).with('study wall', any_args).and_return('Turning your attention to the sigils')
        end

        it 'walks no further, waits for nothing and says so when the first stair does not work' do
          allow(actions).to receive(:move).with('go stair').and_return(false)

          expect(actions.study_wall).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: ending the study_wall ritual: going 'go stair' did not work.")
          expect(actions).not_to have_received(:matchtimeout)
          expect(actions).not_to have_received(:safe_walk_to).with('5846')
        end

        # Lich's move (5.27.0 lib/common/move.rb) gives up after 10 seconds
        # with nil, even while a slow climb is still under way; the room
        # line that comes later decides, as it did before layer 07.
        it 'finishes the ritual when both stair moves give up (nil) and each room line comes later' do
          allow(actions).to receive(:move).with('go stair').and_return(nil, nil)
          allow(actions).to receive(:matchtimeout).and_return('(game line)')

          expect(actions.study_wall).to be(true)

          expect(actions).to have_received(:matchtimeout).with(120, '^[^"]*?Four beautifully detailed figures').once
          expect(actions).to have_received(:matchtimeout).with(120, '^[^"]*?A low relief has been carefully carved').once
          expect(DRC).not_to have_received(:message).with(/go stair/)
        end

        it 'gives up after 120 seconds, and says so, when the stairway line never shows' do
          expect(actions.study_wall).to be(false)

          expect(actions).to have_received(:matchtimeout).with(120, '^[^"]*?Four beautifully detailed figures').once
          expect(DRC).to have_received(:message).with(
            "Theurgy: ending the study_wall ritual: going 'go stair' did not show 'Four beautifully detailed figures' within 120 seconds."
          )
          expect(actions).not_to have_received(:safe_walk_to).with('5846')
        end

        it 'leaves the chamber and walks on, but says so and gives false, when the study does not end within 300 seconds' do
          allow(actions).to receive(:matchtimeout).and_return('(game line)')
          allow(actions).to receive(:matchtimeout).with(300, any_args).and_return(false)

          expect(actions.study_wall).to be(false)

          expect(DRC).to have_received(:message).with("Theurgy: ending the study_wall ritual: the study of the sigils didn't end within 300 seconds.")
          expect(actions).to have_received(:move).with('go small hatch')
          expect(actions).to have_received(:safe_walk_to).with('5756')
          expect(actions).to have_received(:matchtimeout).with(120, '^[^"]*?A low relief has been carefully carved')
        end

        it 'goes up no second stair, and says so, when the walk to room 5756 fails' do
          allow(actions).to receive(:matchtimeout).and_return('(game line)')
          allow(actions).to receive(:safe_walk_to).with('5756').and_return(false)

          expect(actions.study_wall).to be(false)

          expect(actions).to have_received(:move).with('go stair').once
          expect(actions).not_to have_received(:matchtimeout).with(120, '^[^"]*?A low relief has been carefully carved')
          expect(DRC).to have_received(:message).with("Theurgy: ending the study_wall ritual: couldn't walk to room 5756.")
        end

        it 'waits for no relief line, and says so, when the second stair does not work' do
          allow(actions).to receive(:matchtimeout).and_return('(game line)')
          allow(actions).to receive(:move).with('go stair').and_return(true, false)

          expect(actions.study_wall).to be(false)

          expect(actions).to have_received(:move).with('go stair').twice
          expect(actions).not_to have_received(:matchtimeout).with(120, '^[^"]*?A low relief has been carefully carved')
          expect(DRC).to have_received(:message).with("Theurgy: ending the study_wall ritual: going 'go stair' did not work.")
        end

        it 'waits for no study line, says why, and still gives true when STUDY WALL says it would interrupt research' do
          allow(actions).to receive(:matchtimeout).and_return('(game line)')
          allow(actions).to receive(:echo)
          allow(DRC).to receive(:bput).with('study wall', any_args).and_return('interrupt your research')

          expect(actions.study_wall).to be(true)

          expect(actions).not_to have_received(:matchtimeout).with(300, any_args)
          expect(actions).to have_received(:move).with('go small hatch')
          expect(actions).to have_received(:matchtimeout).with(120, '^[^"]*?A low relief has been carefully carved')
          expect(actions).not_to have_received(:echo)
          expect(DRC).to have_received(:message).once.with(
            'Theurgy: not studying the sigils in the study_wall ritual: the game warned STUDY WALL would interrupt your research; ' \
            'leaving the chamber.'
          )
        end
      end
    end

    # DRCT.walk_to returns false when it can't get there (no room, a room it
    # can't reach, or the character's room unknown). Every ritual and commune
    # that walks ends there with a message, instead of going on in the wrong
    # room.
    describe 'a walk that fails' do
      before do
        actions.instance_variable_set(:@data, { 'altar' => { 'id' => 1 }, 'dirt_foraging' => { 'id' => 5 },
                                                'gather_sirese' => { 'id' => 6 }, 'plant_sirese' => { 'id' => 7 },
                                                'bath' => { 'id' => 11_690, 'path_in' => ['go pool'], 'path_out' => ['out'] },
                                                'holy_water' => { 'id' => 8, 'noun' => 'basin' } })
        actions.instance_variable_set(:@safe_room, 3)
        actions.instance_variable_set(:@water_holder, 'chalice')
        actions.instance_variable_set(:@settings, OpenStruct.new(ignored_npcs: []))
        allow(actions).to receive(:safe_walk_to).and_return(false)
        allow(DRCT).to receive(:walk_to).and_return(false)
        allow(DRC).to receive(:bput).and_return('')
        allow(actions).to receive(:fput)
        allow(actions).to receive(:move).and_return(true)
        allow(actions).to receive(:matchtimeout).and_return(false)
        allow(actions).to receive(:holy_water_ready?).and_return(true)
        allow(actions).to receive(:get_supply).and_return('#80001')
        allow(actions).to receive(:put_supply).and_return(true)
        allow(actions).to receive(:supply_ids).and_return(['80008'])
      end

      it 'ends refectory without meditating' do
        expect(actions.refectory).to be(false)

        expect(DRC).not_to have_received(:bput).with('meditate', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the refectory ritual: couldn't walk to room 5988.")
      end

      it 'ends kiss_altar at no altar without kneeling or kissing' do
        expect(actions.kiss_altar).to be(false)

        expect(DRCT).to have_received(:walk_to).with(1)
        expect(DRC).not_to have_received(:bput).with('kneel', any_args)
        expect(DRC).not_to have_received(:bput).with('kiss altar', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the kiss_altar ritual: couldn't walk to the altar (room 1).")
      end

      it 'ends recite_prayer without reciting' do
        expect(actions.recite_prayer).to be(false)

        expect(actions).not_to have_received(:fput)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the recite_prayer ritual: couldn't walk to room 1.")
      end

      it 'recites and gives true when the walk to the altar works' do
        allow(actions).to receive(:safe_walk_to).with(1).and_return(true)
        allow(actions).to receive(:checkname).and_return('Tester')

        expect(actions.recite_prayer).to be(true)

        expect(actions).to have_received(:fput).with(/\Arecite Meraud, .*faithful soldier Tester\.\z/)
        expect(DRC).not_to have_received(:message)
      end

      it 'ends clean_altar without getting the holder or cleaning' do
        expect(actions.clean_altar).to be(false)

        expect(actions).not_to have_received(:get_supply)
        expect(DRC).not_to have_received(:bput).with('clean altar with holy water', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the clean_altar ritual: couldn't walk to room 1.")
      end

      it 'ends meditate_bead with the chain put back and no kneel' do
        allow(actions).to receive(:get_prayer_chain?).and_return(true)
        allow(actions).to receive(:count_prayer_beads).and_return(3)
        allow(actions).to receive(:replace_prayer_chain)

        expect(actions.meditate_bead).to be(false)

        expect(actions).to have_received(:replace_prayer_chain)
        expect(actions).not_to have_received(:fput).with('kneel')
        expect(DRC).not_to have_received(:bput).with('meditate my prayer chain', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the meditate_bead ritual: couldn't walk to room 1.")
      end

      it 'ends bathe without stepping into the pool or getting a herb' do
        expect(actions.bathe).to be(false)

        expect(actions).not_to have_received(:move)
        expect(actions).not_to have_received(:get_supply)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the bathe ritual: couldn't walk to room 11690.")
      end

      it 'ends embarass_myself without getting or invoking the parchment' do
        expect(actions.embarass_myself).to be(false)

        expect(actions).not_to have_received(:get_supply)
        expect(actions).not_to have_received(:fput).with('invoke my parchment')
        expect(DRC).to have_received(:message).with("Theurgy: skipping the embarass_myself ritual: couldn't walk to room 3.")
      end

      it 'says no room is set when safe_room is blank' do
        actions.instance_variable_set(:@safe_room, nil)

        expect(actions.embarass_myself).to be(false)

        expect(DRC).to have_received(:message).with('Theurgy: skipping the embarass_myself ritual: no room to walk to is set for it.')
      end

      it 'ends sirese_seed without gathering when the walk to the gathering spot fails' do
        allow(DRRoom).to receive(:unignored_npcs).and_return([])

        expect(actions.sirese_seed).to be(false)

        expect(DRC).not_to have_received(:bput).with('gather seed', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the sirese_seed ritual: couldn't walk to room 6.")
      end

      it 'ends sirese_seed without planting when the walk to the planting spot fails' do
        allow(DRRoom).to receive(:unignored_npcs).and_return([])
        allow(actions).to receive(:safe_walk_to).with(6).and_return(true)
        # 2022-01-04 mat run, 21:44:25.
        allow(DRC).to receive(:bput).with('gather seed', any_args).and_return('You find a tiny')

        expect(actions.sirese_seed).to be(false)

        expect(DRC).not_to have_received(:bput).with('plant seed', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: ending the sirese_seed ritual: couldn't walk to room 7.")
      end

      it 'ends study_wall without going up the stair' do
        expect(actions.study_wall).to be(false)

        expect(actions).not_to have_received(:move)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the study_wall ritual: couldn't walk to room 5872.")
      end

      it 'ends study_wall without pulling the candle when the walk to the chamber fails' do
        allow(actions).to receive(:safe_walk_to).with('5872').and_return(true)
        allow(actions).to receive(:matchtimeout).and_return('Four beautifully detailed figures (game line)')

        expect(actions.study_wall).to be(false)

        expect(DRC).not_to have_received(:bput).with('pull candle', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: ending the study_wall ritual: couldn't walk to room 5846.")
      end

      it 'skips the Eluned commune without foraging' do
        allow(DRC).to receive(:forage?)

        expect(actions.commune_eluned).to be(false)

        expect(DRC).not_to have_received(:forage?)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the Eluned commune: couldn't walk to room 5.")
      end

      it 'does not fill the water holder away from the basin' do
        actions.instance_variable_set(:@communes, [])
        allow(actions).to receive(:water_holder_set?).and_return(true)

        actions.refill_holy_water

        expect(DRCT).to have_received(:walk_to).with(8)
        expect(actions).not_to have_received(:get_supply)
        expect(DRC).not_to have_received(:bput).with(/^fill/, any_args)
        expect(DRC).to have_received(:message).with(
          "Theurgy: not refilling your chalice (water_holder) with holy water: couldn't walk to the basin in room 8."
        )
      end
    end
  end

  # Layer 08 (R-09, R-08, R-14): commune readiness from COMMUNE SENSE at
  # startup, and a commune that fails is not tried again in the same run.
  describe 'communes' do
    before do
      allow(DRC).to receive(:message)
      allow(Flags).to receive(:[]).and_return(nil)
    end

    # lich-5 DRC.bput: Strings become /x/i, the first pattern the line
    # matches gives the matched text; a line none matches times out ('').
    def game_replies(actions, command, line)
      allow(DRC).to receive(:bput).with(command, any_args) do |_command, *patterns|
        patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself)&.[](0) || ''
      end
      actions
    end

    # R-09: the commune cooldown flags only match COMMUNE SENSE lines, and
    # theurgy stopped sending COMMUNE SENSE in 2017.
    describe 'reading COMMUNE SENSE at startup' do
      let(:settings) do
        OpenStruct.new(hometown: 'Shard', theurgy_supply_container: "traveler's pack", immortal_aspect: 'ox',
                       water_holder: 'chalice', theurgy_blacklist: [], theurgy_whitelist: [],
                       communes: %w[Tamsine Kertigen], theurgy_supply_levels: {}, tithe: false)
      end

      before do
        $test_data.theurgy = YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__))
        DRStats.circle = 20
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCI).to receive(:count_items).and_return(0)
        allow(DRCI).to receive(:count_items_in_container).and_return(0)
        allow(DRCI).to receive(:count_item_parts).and_return(0)
        allow(DRCI).to receive(:wearing?).and_return(false)
      end

      def sense_says(**reading)
        allow(DRCTH).to receive(:commune_sense).and_return(DRCTH::CommuneSenseResult.new(**reading))
      end

      def planned_communes(actions)
        actions.instance_variable_get(:@communes).map { |c| c[:name] }
      end

      it 'sends COMMUNE SENSE once and plans every commune when it says all are ready' do
        sense_says

        actions = described_class.new(settings)

        expect(DRCTH).to have_received(:commune_sense).once
        expect(planned_communes(actions)).to eq(%i[tamsine kertigen])
        expect(actions.send(:can_commune?)).to be(true)
      end

      it 'drops, with a message, a commune COMMUNE SENSE says you completed too recently' do
        sense_says(recent_communes: ['Tamsine'])

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:kertigen])
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the Tamsine commune: COMMUNE SENSE says you communed with Tamsine too recently.'
        ).once
      end

      # The other startup drops forget the supplies only the dropped step
      # used (drop_supplies_only_for); this one didn't, so Shard oil (90
      # copper, base-theurgy.yaml) was still bought for a skipped Kertigen.
      it 'buys no oil for a Kertigen COMMUNE SENSE says you completed too recently' do
        sense_says(recent_communes: ['Kertigen'])

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:tamsine])
        expect(actions.instance_variable_get(:@item_info)).not_to have_key('oil')
      end

      it 'still buys oil for a too-recent Kertigen when theurgy_supply_levels names it' do
        settings.theurgy_supply_levels = { 'oil' => { 'min' => 1, 'target' => 1 } }
        sense_says(recent_communes: ['Kertigen'])

        actions = described_class.new(settings)

        expect(actions.instance_variable_get(:@item_info)).to have_key('oil')
      end

      it 'holds every commune back, and says why, when COMMUNE SENSE says no divine conduit can be opened yet' do
        sense_says(commune_ready: false)

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq(%i[tamsine kertigen])
        expect(actions.send(:can_commune?)).to be(false)
        expect(actions.communes_remain?).to be(false)
        expect(DRC).to have_received(:message).with(
          "Theurgy: COMMUNE SENSE says you can't open another divine conduit yet; communes go ahead only if it opens before the run ends."
        ).once
      end

      it 'says nothing of a commune COMMUNE SENSE lists that was never planned' do
        sense_says(recent_communes: %w[Eluned Tamsine])

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([:kertigen])
        expect(DRC).not_to have_received(:message).with(/Eluned/)
      end

      it 'says nothing of the shut conduit when COMMUNE SENSE drops every planned commune' do
        sense_says(recent_communes: %w[Tamsine Kertigen], commune_ready: false)

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq([])
        expect(DRC).not_to have_received(:message).with(/divine conduit/)
      end

      # "You feel fully prepared to seek assistance from the Immortals once
      # again." arrives on its own (2022-01-04 mat run, 21:44:23 and
      # 21:47:13), so the conduit flag opens the communes again.
      it 'opens the communes again on the game line saying the conduit is ready' do
        sense_says(commune_ready: false)
        actions = described_class.new(settings)

        # The flag's \K keeps only the words from 'fully prepared' on.
        line = 'You feel fully prepared to seek assistance from the Immortals once again.'
        allow(Flags).to receive(:[]).with('theurgy-commune')
                                    .and_return(line.match(/\Kfully prepared to seek assistance from the Immortals once again/))

        expect(actions.send(:can_commune?)).to be(true)
      end

      it 'says readiness is unknown and plans every commune as ready when COMMUNE SENSE gives no full reply' do
        sense_says(commune_ready: false, captured: false, recent_communes: ['Tamsine'])

        actions = described_class.new(settings)

        expect(planned_communes(actions)).to eq(%i[tamsine kertigen])
        expect(actions.send(:can_commune?)).to be(true)
        expect(DRC).to have_received(:message).with(
          'Theurgy: COMMUNE SENSE gave no full reply, so commune readiness is unknown; trying each planned commune.'
        ).once
      end

      it 'waits out the roundtime of COMMUNE SENSE' do
        sense_says
        actions = described_class.allocate
        actions.instance_variable_set(:@communes, [{ name: :tamsine }])
        allow(actions).to receive(:waitrt?)

        actions.read_commune_readiness

        expect(DRCTH).to have_received(:commune_sense).ordered
        expect(actions).to have_received(:waitrt?).ordered
      end

      it 'sends no COMMUNE SENSE when no commune is planned' do
        sense_says
        settings.communes = []

        described_class.new(settings)

        expect(DRCTH).not_to have_received(:commune_sense)
      end
    end

    # R-08: a commune that failed was tried again before every ritual,
    # repeating its setup each time (2022-01-04 mat run: forage dirt, GET
    # the chalice and 'commune eluned' at 21:46:05-10, refused, then the
    # chalice and 'commune eluned' again at 21:47:44-45, refused again).
    describe 'a commune that fails' do
      let(:eluned) { { name: :eluned, method: :commune_eluned, items: [] } }
      let(:tamsine) { { name: :tamsine, method: :commune_tamsine, items: [] } }
      let(:truffenyi) { { name: :truffenyi, method: :commune_truffenyi, items: [] } }
      let(:kertigen) { { name: :kertigen, method: :commune_kertigen, items: [] } }
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@data, { 'dirt_foraging' => { 'id' => 5 } })
        end
      end

      before do
        DRSpells._set_known_spells({})
        allow(DRCI).to receive(:stow_hands)
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCI).to receive(:inside?).and_return(false)
        allow(DRCI).to receive(:exists?).and_return(false)
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRC).to receive(:forage?).and_return(true)
        allow(DRC).to receive(:bput).and_return('')
        allow(actions).to receive(:pause)
        allow(actions).to receive(:waitrt?)
        allow(actions).to receive(:fput)
        allow(actions).to receive(:checkname).and_return('Tester')
      end

      def planned
        actions.instance_variable_get(:@communes).map { |c| c[:name] }
      end

      it 'walks once, and says once that it is not tried again, when the walk to the foraging room fails' do
        allow(DRCT).to receive(:walk_to).with(5).and_return(false)
        actions.instance_variable_set(:@communes, [eluned])

        2.times { expect(actions.perform_next_commune).to be(false) }

        expect(DRCT).to have_received(:walk_to).with(5).once
        expect(planned).to eq([])
        expect(DRC).to have_received(:message).with("Theurgy: skipping the Eluned commune: couldn't walk to room 5.").once
        expect(DRC).to have_received(:message).with('Theurgy: not trying the Eluned commune again this run.').once
      end

      it 'says no dirt was found, and does not forage again, when the forage finds none' do
        allow(DRC).to receive(:forage?).and_return(false)
        actions.instance_variable_set(:@communes, [eluned])

        2.times { actions.perform_next_commune }

        expect(DRC).to have_received(:forage?).once
        expect(DRC).not_to have_received(:bput).with('commune eluned', any_args)
        expect(DRC).to have_received(:message).with("Theurgy: skipping the Eluned commune: couldn't forage any dirt in room 5.").once
        expect(planned).to eq([])
      end

      # 2022-01-04 mat run, 21:46:10 and 21:47:45: the line arrives alone.
      it "says Eluned answered too recently, and does not forage again, on 'You feel like you have completed this commune too recently.'" do
        game_replies(actions, 'commune eluned', 'You feel like you have completed this commune too recently.')
        actions.instance_variable_set(:@communes, [eluned, tamsine])
        allow(actions).to receive(:commune_tamsine).and_return(false)

        actions.perform_next_commune
        actions.perform_next_commune

        expect(DRC).to have_received(:forage?).once
        expect(DRC).to have_received(:bput).with('commune eluned', any_args).once
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the Eluned commune: you communed with Eluned too recently ' \
          '(the game said "You feel like you have completed this commune too recently.").'
        ).once
        expect(planned).to eq([])
      end

      # Player log, 2023-11-29, after `commune eluned`; the old
      # theurgy tried Eluned again at 19:20:17 and got the same line.
      it 'is not tried again when the immortal does not answer, and the whole game line is named' do
        line = "You struggle to commune, but feel somehow too hollow to channel Eluned's waters."
        game_replies(actions, 'commune eluned', line)
        actions.instance_variable_set(:@communes, [eluned])

        2.times { actions.perform_next_commune }

        expect(DRC).to have_received(:bput).with('commune eluned', any_args).once
        expect(DRC).to have_received(:forage?).once
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Eluned commune: Eluned did not answer (the game said \"#{line}\")."
        ).once
        expect(planned).to eq([])
      end

      it 'drops Tamsine for the run when the sprinkle does not work' do
        actions.instance_variable_set(:@water_holder, 'chalice')
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)
        actions.instance_variable_set(:@communes, [tamsine])

        2.times { actions.perform_next_commune }

        expect(DRC).to have_received(:bput).with('sprinkle chalice on Tester', any_args).once
        expect(DRC).not_to have_received(:bput).with('commune tamsine', any_args)
        expect(planned).to eq([])
      end

      it 'drops Tamsine for the run when the water holder cannot be got' do
        actions.instance_variable_set(:@water_holder, 'chalice')
        allow(DRCI).to receive(:get_item?).with('chalice', "traveler's pack").and_return(false)
        actions.instance_variable_set(:@communes, [tamsine])

        2.times { actions.perform_next_commune }

        expect(DRCI).to have_received(:get_item?).with('chalice', "traveler's pack").once
        expect(DRC).to have_received(:message).with('Theurgy: not trying the Tamsine commune again this run.').once
        expect(planned).to eq([])
      end

      it "says Glythtide's Gift gave no drink, and drops Truffenyi for the run" do
        DRSpells._set_known_spells({ "Glythtide's Gift" => true })
        allow(DRCA).to receive(:cast_spell)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        actions.instance_variable_set(:@communes, [truffenyi])

        2.times { actions.perform_next_commune }

        expect(DRCA).to have_received(:cast_spell).once
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Truffenyi commune: Glythtide's Gift gave you no drink to offer."
        ).once
        expect(planned).to eq([])
      end

      it 'says there is no holy oil to sprinkle, and drops Kertigen for the run, when none is in the right hand' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(true)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRC).to receive(:right_hand).and_return('some oil')
        actions.instance_variable_set(:@communes, [kertigen])

        2.times { actions.perform_next_commune }

        expect(DRCA).to have_received(:cast_spell).once
        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the Kertigen commune: no holy oil in your right hand to sprinkle.'
        ).once
        expect(planned).to eq([])
      end

      it 'keeps the next commune planned after one fails' do
        allow(DRCT).to receive(:walk_to).with(5).and_return(false)
        allow(actions).to receive(:commune_tamsine).and_return(true)
        actions.instance_variable_set(:@communes, [eluned, tamsine])

        expect(actions.perform_next_commune).to be(true)

        expect(planned).to eq([:tamsine])
      end

      # The cooldown flags are fed by the game lines; when one is missed,
      # the commune that answered is still not tried again, and the
      # conduit counts as closed, as the answer's own line would say.
      it 'does not try a commune again in the run once it answered, though no flag caught the answer' do
        allow(actions).to receive(:commune_tamsine).and_return(true)
        actions.instance_variable_set(:@communes, [tamsine])

        expect(actions.perform_next_commune).to be(true)

        expect(actions.commune_ready?(tamsine)).to be(false)
        expect(actions.communes_remain?).to be(false)
      end

      it 'holds the next commune back after one answers, as the conduit is shut, though no flag caught the answer' do
        allow(actions).to receive(:commune_tamsine).and_return(true)
        allow(actions).to receive(:commune_kertigen)
        actions.instance_variable_set(:@communes, [tamsine, kertigen])

        actions.perform_next_commune

        expect(actions.commune_ready?(kertigen)).to be(true)
        expect(actions.communes_remain?).to be(false)
        expect(actions.perform_next_commune).to be(false)
        expect(actions).not_to have_received(:commune_kertigen)
      end

      it 'leaves nothing to try when the conduit opens again and only the commune that answered is planned' do
        allow(actions).to receive(:commune_tamsine).and_return(true)
        actions.instance_variable_set(:@communes, [tamsine])
        actions.perform_next_commune

        line = 'You feel fully prepared to seek assistance from the Immortals once again.'
        allow(Flags).to receive(:[]).with('theurgy-commune')
                                    .and_return(line.match(/\Kfully prepared to seek assistance from the Immortals once again/))

        expect(actions.send(:can_commune?)).to be(true)
        expect(actions.communes_remain?).to be(false)
      end

      # The flag's open line is only news until the next COMMUNE: an answer
      # shuts the conduit for about a minute (player log, 2025-12-08: Truffenyi
      # answered at 15:22:27, 'fully prepared' at 15:23:27).
      describe 'an open line the flag held from before the COMMUNE' do
        let(:open_line) { 'You feel fully prepared to seek assistance from the Immortals once again.' }
        let(:ozone) { 'The thick smell of ozone fills your nostrils.' }

        before do
          allow(Flags).to receive(:[]).and_call_original
          Flags.add('theurgy-commune', '^(?:<[^>]*>|[^"<])*?\Kfully prepared to seek assistance from the Immortals once again')
          Flags['theurgy-commune'] = open_line.match(/\Kfully prepared to seek assistance from the Immortals once again/)
          allow(actions).to receive(:commune_kertigen) { actions.communed?(:kertigen, 'The thick smell of ozone fills your nostrils') }
          allow(actions).to receive(:commune_tamsine)
          actions.instance_variable_set(:@communes, [kertigen, tamsine])
        end

        it 'holds the next commune back after an answer the flag missed' do
          game_replies(actions, 'commune kertigen', ozone)

          expect(actions.perform_next_commune).to be(true)

          expect(actions.send(:can_commune?)).to be(false)
          expect(actions.communes_remain?).to be(false)
          expect(actions.perform_next_commune).to be(false)
          expect(actions).not_to have_received(:commune_tamsine)
        end

        # Player log, 2025-12-08: Eluned answered at 15:21:54, 'fully prepared'
        # came at 15:21:55, and Truffenyi answered at 15:22:27.
        it 'lets the next commune go when the open line comes after the answer' do
          allow(DRC).to receive(:bput).with('commune kertigen', any_args) do
            Flags['theurgy-commune'] = open_line.match(/\Kfully prepared to seek assistance from the Immortals once again/)
            'The thick smell of ozone fills your nostrils'
          end

          expect(actions.perform_next_commune).to be(true)

          expect(actions.send(:can_commune?)).to be(true)
          expect(actions.communes_remain?).to be(true)
        end

        # 2022-01-04 mat run: Eluned refused at 21:46:10 ("You feel like you
        # have completed this commune too recently."), Tamsine answered at
        # 21:46:14. An earlier answer shut the conduit; the open line came
        # after it.
        it 'keeps the conduit open after one immortal refuses' do
          actions.instance_variable_set(:@conduit_closed, true)
          game_replies(actions, 'commune kertigen', 'You feel like you have completed this commune too recently.')

          actions.perform_next_commune

          expect(DRC).to have_received(:message).with(/you communed with Kertigen too recently/).once
          expect(actions).to have_received(:commune_tamsine)
        end
      end

      # The theurgy-commune flag reads this line as the shared conduit shut
      # (Theurgy.register_flags), open again on 'fully prepared'.
      describe 'a COMMUNE refused because the divine conduit is shut' do
        let(:conduit_line) { 'You stop as you realize that you have attempted a commune too recently in the past.' }

        it 'keeps the commune planned, holds every commune back, and quotes the whole line' do
          game_replies(actions, 'commune eluned', conduit_line)
          allow(actions).to receive(:commune_tamsine)
          actions.instance_variable_set(:@communes, [eluned, tamsine])

          expect(actions.perform_next_commune).to be(false)
          expect(actions.perform_next_commune).to be(false)

          expect(planned).to contain_exactly(:eluned, :tamsine)
          expect(DRC).to have_received(:forage?).once
          expect(actions).not_to have_received(:commune_tamsine)
          expect(actions.communes_remain?).to be(false)
          expect(DRC).to have_received(:message).with(
            "Theurgy: holding the Eluned commune back: no divine conduit can be opened yet (the game said \"#{conduit_line}\"); " \
            'it goes ahead if you feel fully prepared again before the run ends.'
          ).once
          expect(DRC).not_to have_received(:message).with(/not trying|did not answer/)
        end

        it 'stays shut though the flag still held an open line from before the refusal' do
          game_replies(actions, 'commune eluned', conduit_line)
          actions.instance_variable_set(:@communes, [eluned])
          allow(Flags).to receive(:[]).and_call_original
          Flags.add('theurgy-commune', 'fully prepared to seek assistance from the Immortals once again')
          Flags['theurgy-commune'] = ['fully prepared to seek assistance from the Immortals once again']

          expect(actions.perform_next_commune).to be(false)

          expect(actions.send(:can_commune?)).to be(false)
          expect(planned).to eq([:eluned])
        end

        it 'tries the commune again once the game says the conduit is open' do
          game_replies(actions, 'commune eluned', conduit_line)
          actions.instance_variable_set(:@communes, [eluned])
          actions.perform_next_commune

          line = 'You feel fully prepared to seek assistance from the Immortals once again.'
          allow(Flags).to receive(:[]).with('theurgy-commune')
                                      .and_return(line.match(/\Kfully prepared to seek assistance from the Immortals once again/))

          expect(actions.communes_remain?).to be(true)
        end

        it 'keeps Truffenyi planned and says nothing of a missing orb' do
          allow(actions).to receive(:in_supply_container?).and_return(true)
          allow(actions).to receive(:get_supply).and_return('#123')
          allow(actions).to receive(:put_supply)
          allow(DRC).to receive(:right_hand).and_return('taffelberries')
          game_replies(actions, 'commune truffenyi', conduit_line)
          actions.instance_variable_set(:@communes, [truffenyi])

          expect(actions.commune_truffenyi).to eq(:conduit_shut)
          expect(actions.perform_commune(truffenyi)).to be(false)

          expect(planned).to eq([:truffenyi])
          expect(DRC).not_to have_received(:message).with(/no orb|not trying/)
        end

        it 'keeps Tamsine planned' do
          game_replies(actions, 'sprinkle chalice on Tester', 'You sprinkle yourself with some holy water.')
          game_replies(actions, 'commune tamsine', conduit_line)
          actions.instance_variable_set(:@water_holder, 'chalice')
          allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)
          actions.instance_variable_set(:@communes, [tamsine])

          expect(actions.commune_tamsine).to eq(:conduit_shut)
          expect(actions.perform_commune(tamsine)).to be(false)

          expect(planned).to eq([:tamsine])
        end

        it "does not take another player's speech of the line for it" do
          game_replies(actions, 'commune eluned', "Bob says, \"#{conduit_line}\"")
          actions.instance_variable_set(:@communes, [eluned])

          actions.perform_next_commune

          expect(planned).to eq([])
          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the Eluned commune: Eluned did not answer (no reply theurgy knows).'
          ).once
        end
      end

      it "does not take another player's speech of the too-recent line for the immortal's refusal" do
        game_replies(actions, 'commune eluned', 'Bob says, "You feel like you have completed this commune too recently."')
        actions.instance_variable_set(:@communes, [eluned])

        actions.perform_next_commune

        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the Eluned commune: Eluned did not answer (no reply theurgy knows).'
        ).once
        expect(DRC).not_to have_received(:message).with(/too recently/)
      end

      it 'puts the water holder back and drops the leftover dirt after the Eluned commune' do
        actions.instance_variable_set(:@water_holder, 'chalice')
        allow(actions).to receive(:fetch_water_holder_for_eluned).and_return('#77')
        allow(actions).to receive(:put_water_holder)
        allow(DRC).to receive(:left_hand).and_return('dirt')
        allow(DRC).to receive(:right_hand).and_return(nil)
        game_replies(actions, 'commune eluned', 'You grind some dirt in your fist.')

        expect(actions.commune_eluned).to be(true)

        expect(actions).to have_received(:put_water_holder).with('the Eluned commune')
        expect(DRC).to have_received(:bput).with('drop dirt', any_args)
      end

      it 'says Truffenyi is skipped once, with no second line, when there are neither taffelberries nor the spell' do
        allow(actions).to receive(:in_supply_container?).and_return(false)
        actions.instance_variable_set(:@communes, [truffenyi])

        expect(actions.perform_commune(truffenyi)).to be(false)

        expect(planned).to eq([])
        expect(DRC).to have_received(:message).once
      end

      it 'says Truffenyi answered with no orb, and drops it for the run' do
        allow(actions).to receive(:in_supply_container?).and_return(true)
        allow(actions).to receive(:get_supply).and_return('#123')
        allow(actions).to receive(:put_supply)
        allow(DRC).to receive(:right_hand).and_return('taffelberries')
        game_replies(actions, 'commune truffenyi', 'The power of Truffenyi has answered your prayer.')
        actions.instance_variable_set(:@communes, [truffenyi])

        expect(actions.perform_commune(truffenyi)).to be(false)

        expect(DRC).to have_received(:message).with(
          'Theurgy: skipping the Truffenyi commune: Truffenyi answered, but no orb is in your right hand.'
        ).once
        expect(planned).to eq([])
      end

      # An answer takes the offered berries; the GET and PUT that follow
      # then fail, and "check your hands" after the right message was false.
      it 'says nothing of putting the taffelberries back after Truffenyi answered and took them' do
        allow(actions).to receive(:in_supply_container?).and_return(true)
        allow(actions).to receive(:get_supply).and_return('#123')
        allow(actions).to receive(:put_supply).and_return(false)
        allow(DRCI).to receive(:in_hands?).with('#123').and_return(false)
        allow(DRC).to receive(:right_hand).and_return(nil)
        game_replies(actions, 'commune truffenyi', 'The power of Truffenyi has answered your prayer.')
        actions.instance_variable_set(:@communes, [truffenyi])

        expect(actions.perform_commune(truffenyi)).to be(false)

        expect(DRC).not_to have_received(:message).with(/couldn't put your taffelberries back/)
      end

      it 'still says the taffelberries could not be put back when Truffenyi did not answer and they are in hand' do
        allow(actions).to receive(:in_supply_container?).and_return(true)
        allow(actions).to receive(:get_supply).and_return('#123')
        allow(actions).to receive(:put_supply).and_return(false)
        allow(DRCI).to receive(:in_hands?).with('#123').and_return(true)
        allow(DRC).to receive(:right_hand).and_return('taffelberries')
        game_replies(actions, 'commune truffenyi', 'You feel like you have completed this commune too recently.')
        actions.instance_variable_set(:@communes, [truffenyi])

        actions.perform_commune(truffenyi)

        expect(DRC).to have_received(:message).with(/couldn't put your taffelberries back in your .* after the Truffenyi commune; check your hands\./)
      end

      describe "Kertigen's reply" do
        before do
          allow(actions).to receive(:in_supply_container?).and_return(true)
          allow(actions).to receive(:get_supply).and_return('#55')
          allow(actions).to receive(:put_supply)
          allow(DRC).to receive(:right_hand).and_return('holy oil')
          actions.instance_variable_set(:@communes, [kertigen])
          # Player log, 2022-03-07, right after theurgy's
          # `sprinkle oil on Tester`.
          game_replies(actions, 'sprinkle oil on Tester', 'You sprinkle yourself with some holy oil.')
        end

        # The game's refusal of a SPRINKLE (player log, 2025-12-08,
        # after `sprinkle chalice on room`).
        it 'says the sprinkle did not work, puts the oil back, sends no COMMUNE, and drops Kertigen for the run' do
          game_replies(actions, 'sprinkle oil on Tester', 'Sprinkle what?')

          expect(actions.perform_commune(kertigen)).to be(false)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the Kertigen commune: sprinkling holy oil did not work (the game said "Sprinkle what?").'
          ).once
          expect(actions).to have_received(:put_supply).with('#55')
          expect(DRC).not_to have_received(:bput).with('commune kertigen', any_args)
          expect(planned).to eq([])
        end

        it 'says Kertigen was communed with too recently, and drops it for the run' do
          game_replies(actions, 'commune kertigen', 'You feel like you have completed this commune too recently.')

          expect(actions.perform_commune(kertigen)).to be(false)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the Kertigen commune: you communed with Kertigen too recently ' \
            '(the game said "You feel like you have completed this commune too recently.").'
          ).once
          expect(planned).to eq([])
        end

        it 'says Kertigen did not answer, and drops it for the run, on a reply theurgy does not know' do
          game_replies(actions, 'commune kertigen', 'You feel fully rested.')

          expect(actions.perform_commune(kertigen)).to be(false)

          expect(DRC).to have_received(:message).with(
            'Theurgy: skipping the Kertigen commune: Kertigen did not answer (no reply theurgy knows).'
          ).once
          expect(planned).to eq([])
        end

        it 'answers true on the ozone line, whatever its case, as bput matches it case-insensitively' do
          game_replies(actions, 'commune kertigen', 'THE THICK SMELL OF OZONE FILLS YOUR NOSTRILS.')

          expect(actions.perform_commune(kertigen)).to be(true)
        end

        it 'answers true on the ozone line' do
          game_replies(actions, 'commune kertigen', 'The thick smell of ozone fills your nostrils.')

          expect(actions.perform_commune(kertigen)).to be(true)
          expect(planned).to eq([:kertigen])
        end
      end
    end

    # R-14: research paused for Glythtide's Gift was never resumed when the
    # cast gave no drink (the early return ran before continue_research).
    describe "Truffenyi's research pause" do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@communes, [{ name: :truffenyi, method: :commune_truffenyi, items: [] }])
        end
      end

      before do
        DRSpells._set_known_spells({ "Glythtide's Gift" => true })
        allow(DRCI).to receive(:stow_hands)
        allow(DRCI).to receive(:inside?).and_return(false)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
      end

      it "resumes research when Glythtide's Gift gives no drink" do
        allow(DRCA).to receive(:cast_spell)

        expect(actions.commune_truffenyi).to be(false)

        expect(actions).to have_received(:complete_or_interrupt_research).ordered
        expect(actions).to have_received(:continue_research).ordered
      end

      it "resumes research when the Glythtide's Gift cast raises" do
        allow(DRCA).to receive(:cast_spell).and_raise(StandardError, 'cast broke')

        expect { actions.commune_truffenyi }.to raise_error(StandardError, 'cast broke')

        expect(actions).to have_received(:continue_research)
      end

      # The drink matcher is process-wide: left registered, it keeps
      # matching every line after theurgy exits.
      describe "the Glythtide's Gift drink matcher" do
        it 'is removed after a cast that gives no drink' do
          allow(DRCA).to receive(:cast_spell)

          actions.commune_truffenyi

          expect(Flags.matchers).not_to have_key('theurgy-gg-drink')
        end

        # A 2022 player log: "You hear a distant but hearty chuckle as
        # some black grog appears in your right hand!"
        it 'is removed after a cast that gives a drink, which is offered' do
          allow(Flags).to receive(:[]).and_call_original
          allow(DRCA).to receive(:cast_spell) do
            line = 'You hear a distant but hearty chuckle as some black grog appears in your right hand!'
            Flags['theurgy-gg-drink'] = line.match(Flags.matchers['theurgy-gg-drink'].first)
          end
          allow(DRC).to receive(:bput).and_return('')
          allow(DRC).to receive(:right_hand).and_return('black grog')
          allow(actions).to receive(:pause)

          actions.commune_truffenyi

          expect(Flags.matchers).not_to have_key('theurgy-gg-drink')
          expect(DRC).to have_received(:bput).with('drop grog', any_args)
        end
      end
    end
  end

  # R-22: one step of the run. A commune that goes through takes the turn;
  # otherwise the next ritual runs.
  describe 'one step of the run' do
    include GameLineFeed

    let(:tamsine) { { name: :tamsine, method: :commune_tamsine, items: [] } }
    let(:kertigen) { { name: :kertigen, method: :commune_kertigen, items: [] } }
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new)
        a.instance_variable_set(:@rituals, [{ method: :pray_badge }, { method: :clean_anloral }])
        a.instance_variable_set(:@communes, [])
      end
    end

    before do
      allow(DRC).to receive(:message)
      allow(Flags).to receive(:[]).and_return(nil)
      allow(DRCI).to receive(:stow_hands)
      allow(actions).to receive(:pray_badge)
      allow(actions).to receive(:clean_anloral)
    end

    def planned_rituals
      actions.instance_variable_get(:@rituals).map { |r| r[:method] }
    end

    it 'runs no ritual on a turn a commune went through' do
      allow(actions).to receive(:perform_next_commune).and_return(true)

      actions.perform_next_action

      expect(actions).not_to have_received(:pray_badge)
      expect(planned_rituals).to eq(%i[pray_badge clean_anloral])
    end

    it 'runs the first planned ritual, and takes it out of the plan, on a turn no commune went through' do
      allow(actions).to receive(:perform_next_commune).and_return(false)

      actions.perform_next_action

      expect(actions).to have_received(:pray_badge).once
      expect(actions).not_to have_received(:clean_anloral)
      expect(planned_rituals).to eq(%i[clean_anloral])
    end

    it "passes over a commune whose immortal is cooling down and runs the next one that's ready" do
      actions.instance_variable_set(:@communes, [kertigen, tamsine])
      allow(Flags).to receive(:[]).and_call_original
      Theurgy.register_flags
      deliver("The sounds of Kertigen's forge still ring in your ears.")
      allow(actions).to receive(:commune_kertigen).and_return(true)
      allow(actions).to receive(:commune_tamsine).and_return(true)

      expect(actions.perform_next_commune).to be(true)

      expect(actions).not_to have_received(:commune_kertigen)
      expect(actions).to have_received(:commune_tamsine).once
    end

    it 'says no divine conduit can be opened when no commune is planned, even with the conduit open' do
      actions.instance_variable_set(:@conduit_closed, false)

      expect(actions.can_commune?).to be(false)
    end

    it "stows the hands before a commune's own steps" do
      order = []
      allow(DRCI).to receive(:stow_hands) { order << :stow_hands }
      allow(actions).to receive(:commune_tamsine) { order << :commune_tamsine }
      actions.instance_variable_set(:@communes, [tamsine])

      actions.perform_commune(tamsine)

      expect(order).to eq(%i[stow_hands commune_tamsine])
    end

    it 'runs tithe.lic for the tithe ritual and gives back its script handle' do
      handle = double('tithe script')
      allow(DRC).to receive(:wait_for_script_to_complete).with('tithe').and_return(handle)

      expect(actions.tithe).to be(handle)
    end

    it 'runs carve-bead.lic for the carve_bead ritual' do
      allow(DRC).to receive(:wait_for_script_to_complete)

      actions.carve_bead

      expect(DRC).to have_received(:wait_for_script_to_complete).with('carve-bead')
    end
  end

  # R-23: each commune's own body, past the failures 'communes' pins.
  describe 'each commune body' do
    let(:actions) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new)
        a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
        a.instance_variable_set(:@data, { 'dirt_foraging' => { 'id' => 5 } })
        a.instance_variable_set(:@communes, [])
      end
    end

    before do
      DRSpells._set_known_spells({})
      allow(DRC).to receive(:message)
      allow(Flags).to receive(:[]).and_return(nil)
      allow(DRCI).to receive(:stow_hands)
      allow(DRCI).to receive(:get_item?).and_return(true)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      allow(DRCI).to receive(:inside?).and_return(false)
      allow(DRCI).to receive(:exists?).and_return(false)
      allow(DRCT).to receive(:walk_to).and_return(true)
      allow(DRC).to receive(:forage?).and_return(true)
      allow(DRC).to receive(:bput).and_return('')
      allow(actions).to receive(:pause)
      allow(actions).to receive(:waitrt?)
      allow(actions).to receive(:fput)
      allow(actions).to receive(:checkname).and_return('Tester')
    end

    include GameLineFeed

    # DRC.bput answers +command+ with +line+ as lich-5 picks the reply.
    def game_says(command, line)
      allow(DRC).to receive(:bput).with(command, any_args) { |_command, *patterns| game_reply([line], patterns) }
    end

    describe 'Eluned' do
      # Elanthipedia, "Eluned's commune (1)" (LEDGER.md, data answers).
      let(:eluned_answer) do
        "You grind some dirt in your fist, allowing the particles to slowly trickle out over your oracle's amphora. " \
          'The grains seem to melt into water, which overflow from your amphora.'
      end

      it 'forages for dirt up to five times before it communes' do
        game_says('commune eluned', eluned_answer)

        expect(actions.commune_eluned).to be(true)

        expect(DRC).to have_received(:forage?).with('dirt', 5)
      end

      it 'drops the dirt left in the right hand after the commune' do
        game_says('commune eluned', eluned_answer)
        allow(DRC).to receive(:left_hand).and_return(nil)
        allow(DRC).to receive(:right_hand).and_return('dirt')

        actions.commune_eluned

        expect(DRC).to have_received(:bput).with('drop dirt', any_args)
      end
    end

    describe 'Tamsine' do
      before { actions.instance_variable_set(:@water_holder, 'chalice') }

      it 'gives false, not nil, and sprinkles nothing, when the holder the TAP found holy water in cannot be got again' do
        allow(DRCI).to receive(:get_item?).with('chalice', "traveler's pack").and_return(true, false)
        allow(DRCI).to receive(:inside?).with('holy water', 'chalice').and_return(true)

        expect(actions.commune_tamsine).to be(false)

        expect(DRC).not_to have_received(:bput).with(/\Asprinkle /, any_args)
        expect(DRC).not_to have_received(:bput).with('commune tamsine', any_args)
      end
    end

    describe 'Truffenyi' do
      before do
        DRSpells._set_known_spells({ "Glythtide's Gift" => true })
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCA).to receive(:cast_spell)
      end

      it 'stows the hands before it looks for taffelberries' do
        order = []
        allow(DRCI).to receive(:stow_hands) { order << :stow_hands }
        allow(DRCI).to receive(:inside?) { order << :inside? and false }

        actions.commune_truffenyi

        expect(order.first).to eq(:stow_hands)
      end

      it "casts Glythtide's Gift with 5 mana and CAST DRINK for the offering" do
        actions.commune_truffenyi

        expect(DRCA).to have_received(:cast_spell)
          .with({ 'abbrev' => 'gg', 'mana' => 5, 'prep_time' => 2, 'cast' => 'cast drink' }, actions.instance_variable_get(:@settings))
      end
    end

    describe 'Kertigen' do
      before do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      it 'pauses research for the Bless on the plain oil, casting it with 1 mana and CAST OIL' do
        order = []
        allow(actions).to receive(:complete_or_interrupt_research) { order << :research_paused }
        allow(actions).to receive(:continue_research) { order << :research_resumed }
        allow(DRCA).to receive(:cast_spell) do |spell, _settings|
          order << spell
          true
        end
        allow(DRC).to receive(:right_hand).and_return('holy oil')

        actions.commune_kertigen

        expect(order).to eq([:research_paused,
                             { 'abbrev' => 'bless', 'mana' => 1, 'prep_time' => 2, 'cast' => 'cast oil' },
                             :research_resumed])
      end

      # An empty hand is nil (lich-5 DRC.right_hand), and in Lich nil
      # answers include? with nil (lib/common/class_exts/nilclass.rb,
      # v5.27.0), modelled here for this example only.
      it 'stows the hands, and sprinkles nothing, when the right hand is empty after the Bless' do
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRC).to receive(:right_hand).and_return(nil)

        with_lich_nil_patch { expect(actions.commune_kertigen).to be(false) }

        expect(DRCI).to have_received(:stow_hands)
        expect(DRC).not_to have_received(:bput).with(/\Asprinkle /, any_args)
        expect(DRC).to have_received(:message).with('Theurgy: skipping the Kertigen commune: no holy oil in your right hand to sprinkle.')
      end
    end
  end

  # R-24, R-38: RESEARCH STATUS replies (real game logs). A portion under way
  # reads as one line, alone or after the project's progress; a project
  # whose portion is not under way reads as the project line alone.
  describe 'research around a cast' do
    include GameLineFeed

    let(:actions) { described_class.allocate }
    let(:paused) { [] }

    def sent
      Array.new(sent_messages.size) { sent_messages.pop }
    end

    # RESEARCH STATUS answered with +lines+, picked as lich-5 DRC.bput picks
    # its reply (GameLineFeed#game_reply).
    def status_lines(*lines)
      allow(DRC).to receive(:bput).with('research status', any_args) { |_command, *patterns| game_reply(lines, patterns) }
    end

    # Registers the flags a run registers (Theurgy.register_flags),
    # research_done among them, so lines delivered during a wait reach the
    # real patterns.
    def register_theurgy_flags
      Theurgy.register_flags
    end

    before do
      allow(DRC).to receive(:message)
      allow(actions).to receive(:pause) { |seconds| paused << seconds }
    end

    # Player log, 2023-12-08
    it 'stops a symbiosis portion under way after the project line, and restarts it after the cast' do
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 10% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it about a minute from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['RESEARCH CANCEL', 'prep bless', 'RESEARCH SYMBIOSIS RESOLVE 300'])
      expect(DRC).to have_received(:message).with(
        'Theurgy: stopping your research about the Resolve symbiosis (10% through this portion) for a cast; it restarts after.'
      )
    end

    # Player log, 2023-06-19
    it 'waits, and says so, for a portion 60% or more through after the project line' do
      status_lines("You have completed 83% of a project about the Endure symbiosis.  You believe that you're 65% complete with a portion of research about the Endure symbiosis.  You estimate that you will complete it about a minute from now.")

      actions.complete_or_interrupt_research

      expect(paused).to eq([108])
      expect(sent).to be_empty
      expect(DRC).to have_received(:message).with(
        'Theurgy: waiting 108 seconds for your research about the Endure symbiosis (65% through this portion) to finish before a cast.'
      )
    end

    # LEDGER Answers, game logs 2025-2026
    it 'stops a field portion under way, and restarts it by its field after the cast' do
      status_lines("You believe that you're 37% complete with a portion of research about Mana Stream Theory.  You estimate that you will complete it a few minutes from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['RESEARCH CANCEL', 'prep bless', 'RESEARCH STREAM 300'])
      expect(DRC).to have_received(:message).with(
        'Theurgy: stopping your research about Mana Stream Theory (37% through this portion) for a cast; it restarts after.'
      )
    end

    # Player log, 2026-06-01
    it 'restarts an augmentation portion by its field after the cast' do
      status_lines("You believe that you're 54% complete with a portion of research about Augmentation Patterns Research.  You estimate that you will complete it a few minutes from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['RESEARCH CANCEL', 'prep bless', 'RESEARCH AUGMENTATION 300'])
    end

    # Player log, 2023-12-08, 23:41:21 and 23:38:51, either side of the 60%
    # line between stopping a portion and waiting for it.
    it 'stops a portion 59% through rather than waiting for it' do
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 59% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it about a minute from now.")

      actions.complete_or_interrupt_research

      expect(sent).to eq(['RESEARCH CANCEL'])
      expect(paused).to be_empty
    end

    it 'waits for a portion 63% through rather than stopping it, and restarts it after' do
      status_lines("You believe that you're 63% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it about a minute from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(paused).to eq([114])
      expect(sent).to eq(['prep bless', 'RESEARCH SYMBIOSIS RESOLVE 300'])
    end

    # No log holds a portion exactly 60% through; this is the 2023-12-08
    # 23:38:51 line with 63 changed to 60.
    it 'waits for a portion exactly 60% through' do
      status_lines("You believe that you're 60% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it about a minute from now.")

      actions.complete_or_interrupt_research

      expect(paused).to eq([123])
      expect(sent).to be_empty
    end

    # Player log, 2022-04-13: researcher sent `research symbiosis
    # resolve 300` and the project ended on this line, with no
    # "Breakthrough!".
    it 'does not restart a symbiosis project that was committed to memory during the wait' do
      register_theurgy_flags
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 96% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it very soon.")
      allow(actions).to receive(:pause) { deliver('You complete reviewing your knowledge of the Resolve symbiosis and commit the details to memory.') }

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
    end

    # Player logs, 2023-12-27 and 2024-03-04: a refresh of the symbiosis
    # starts like any portion and ends on this line instead.
    it 'does not restart a symbiosis refresh that finished during the wait' do
      register_theurgy_flags
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 96% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it very soon.")
      allow(actions).to receive(:pause) { deliver('You finish refreshing your knowledge of the Resolve symbiosis.') }

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
    end

    # Player log, 2023-12-08: hunting-buddy echoing the line is not
    # the game's line, nor is a player repeating it.
    it 'restarts a symbiosis portion when only a script echo or a player repeats the completion line' do
      register_theurgy_flags
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 96% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it very soon.")
      allow(actions).to receive(:pause) do
        deliver('[hunting-buddy: message: You complete reviewing your knowledge of the Resolve symbiosis and commit the details to memory.]')
        deliver(%(<preset id='speech'>Mallory says</preset>, "You complete reviewing your knowledge of the Resolve symbiosis and commit the details to memory."))
      end

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless', 'RESEARCH SYMBIOSIS RESOLVE 300'])
    end

    it 'does not restart a portion that broke through during the wait' do
      status_lines("You believe that you're 63% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it about a minute from now.")
      allow(actions).to receive(:pause) { Flags['research_done'] = 'Breakthrough!'.match(/^Breakthrough!/) }

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
    end

    # Player log, 2023-11-30: one digit, which the old
    # two-character slice of the match only read by luck.
    it 'reads a one-digit portion percent' do
      status_lines("You believe that you're 6% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it a few minutes from now.")

      actions.complete_or_interrupt_research

      expect(sent).to eq(['RESEARCH CANCEL'])
      expect(DRC).to have_received(:message).with(/\(6% through this portion\)/)
    end

    # Player log, 2023-12-08: the last of the three ETA wordings.
    it "waits for a portion near its end that the game says will finish 'very soon'" do
      status_lines("You have completed 82% of a project about the Resolve symbiosis.  You believe that you're 96% complete with a portion of research about the Resolve symbiosis.  You estimate that you will complete it very soon.")

      actions.complete_or_interrupt_research

      expect(paused).to eq([15])
      expect(sent).to be_empty
    end

    # Player log, 2026-06-01, 09:18:39 RESEARCH STOP ("You decide to stop
    # researching the Resolve symbiosis."), then 09:18:45 RESEARCH STATUS:
    # the project line alone means no portion is under way.
    it 'leaves a project with no portion under way alone, and starts nothing after the cast' do
      status_lines('You have completed 11% of a project about the Resolve symbiosis.')

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
      expect(paused).to be_empty
      expect(DRC).not_to have_received(:message)
    end

    # The game's reply with no project, as logged.
    it 'leaves research alone, and says nothing, when nothing is being researched' do
      status_lines("You're not researching anything!")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
      expect(paused).to be_empty
      expect(DRC).not_to have_received(:message)
    end

    it 'does not restart research stopped for an earlier cast when the project now has no portion under way' do
      status_lines("You believe that you're 37% complete with a portion of research about Mana Stream Theory.  You estimate that you will complete it a few minutes from now.")
      actions.with_research_paused { nil }
      sent
      status_lines('You have completed 95% of a project about Mana Stream Theory.')

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
    end

    it 'does not restart research stopped for an earlier cast when nothing is being researched now' do
      status_lines("You believe that you're 37% complete with a portion of research about Mana Stream Theory.  You estimate that you will complete it a few minutes from now.")
      actions.with_research_paused { nil }
      sent
      status_lines("You're not researching anything!")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
    end

    it 'restarts research it stopped even when an earlier wait saw a breakthrough' do
      Flags['research_done'] = 'Breakthrough!'.match(/^Breakthrough!/)
      status_lines("You believe that you're 37% complete with a portion of research about Mana Stream Theory.  You estimate that you will complete it a few minutes from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['RESEARCH CANCEL', 'prep bless', 'RESEARCH STREAM 300'])
    end

    it "reads the game's line, not a player repeating a status line, before it" do
      status_lines(%(Mallory says, "You believe that you're 37% complete with a portion of research about Mana Stream Theory.  You estimate that you will complete it a few minutes from now."),
                   "You're not researching anything!")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
      expect(DRC).not_to have_received(:message)
    end

    it 'says so, and leaves research alone, when RESEARCH STATUS gets no reply it knows' do
      status_lines

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['prep bless'])
      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't read RESEARCH STATUS, so research is left as it is for a cast."
      )
    end

    # Topic text invented, as below.
    it 'waits for a portion it cannot restart, and says to restart it by hand' do
      status_lines("You believe that you're 80% complete with a portion of research about Obscure Lore.  You estimate that you will complete it about a minute from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(paused).to eq([63])
      expect(sent).to eq(['prep bless'])
      expect(DRC).to have_received(:message).with(
        "Theurgy: waiting 63 seconds for your research about Obscure Lore (80% through this portion) to finish before a cast; theurgy can't tell which RESEARCH command restarts it, so restart it yourself."
      )
    end

    # Topic text invented: no log holds a portion about a topic outside the
    # six fields and the symbioses.
    it 'stops a portion it cannot restart, and says to restart it by hand' do
      status_lines("You believe that you're 20% complete with a portion of research about Obscure Lore.  You estimate that you will complete it a few minutes from now.")

      actions.with_research_paused { sent_messages << 'prep bless' }

      expect(sent).to eq(['RESEARCH CANCEL', 'prep bless'])
      expect(DRC).to have_received(:message).with(
        "Theurgy: stopping your research about Obscure Lore (20% through this portion) for a cast; theurgy can't tell which RESEARCH command restarts it, so restart it yourself."
      )
    end
  end
end

# Lich keeps TheurgyActions between runs and evaluates the class body again
# on each start (reload_lic_class). An older theurgy.lic (v1.0.16 and
# before) defined every method on the class itself; such a method must not
# win over the unit that holds it now.
RSpec.describe 'TheurgyActions started in Lich after an older theurgy.lic ran' do
  unit_methods = { count: TheurgyActions::Supplies, holy_water?: TheurgyActions::WaterHolder,
                   roll_prayer_mat: TheurgyActions::WorshipSpot, continue_research: TheurgyActions::Research }

  def owner_of(name)
    TheurgyActions.instance_method(name).owner
  end

  around do |example|
    verbose = $VERBOSE
    $VERBOSE = nil # the second run re-assigns every constant, which only warns
    example.run
  ensure
    $VERBOSE = verbose
    unit_methods.each_key do |name|
      TheurgyActions.send(:remove_method, name) if owner_of(name) == TheurgyActions
    end
  end

  unit_methods.each do |name, unit|
    it "runs #{unit.name.split('::').last}'s #{name}, not the copy the older run defined on the class" do
      TheurgyActions.class_eval { define_method(name) { |*| :older_body } }
      expect(owner_of(name)).to eq(TheurgyActions)

      reload_lic_class('theurgy.lic', 'TheurgyActions')

      expect(owner_of(name)).to eq(unit)
      expect(TheurgyActions.instance_method(name).source_location.first).to end_with('theurgy.lic')
    end
  end

  it 'runs the unit body of a method the older run defined as private on the class' do
    TheurgyActions.class_eval do
      define_method(:count) { |*| :older_body }
      private :count
    end

    reload_lic_class('theurgy.lic', 'TheurgyActions')

    expect(owner_of(:count)).to eq(TheurgyActions::Supplies)
    expect(TheurgyActions.public_method_defined?(:count)).to be(true)
  end
end

RSpec.describe Theurgy do
  # Builds and runs theurgy as the script's last line does
  # (Theurgy.new.run), on an instance allocated first so an example can stub
  # it before it is built. Every game wait is stubbed, so a run that has not
  # ended within the bound never would: the example fails rather than hangs.
  def run_theurgy(theurgy, within: 5)
    theurgy.send(:initialize)
    Timeout.timeout(within, Timeout::Error, "theurgy's run did not end within #{within} s") { theurgy.run }
  end

  # Building theurgy only registers before_dying; the script's last line
  # must also run it, or ;theurgy does nothing.
  it 'builds theurgy and runs it once from the script\'s entry point' do
    theurgy = instance_double(described_class, run: nil)
    allow(described_class).to receive(:new).and_return(theurgy)

    run_lic_entry('theurgy.lic', 'Theurgy')

    expect(described_class).to have_received(:new).once
    expect(theurgy).to have_received(:run).once
  end

  it 'announces its version when it starts' do
    allow(DRC).to receive(:message)
    theurgy = described_class.allocate
    allow(theurgy).to receive(:pray)
    allow(theurgy).to receive(:fput)
    allow(TheurgyActions).to receive(:new)
      .and_return(instance_double(TheurgyActions, buy_supplies: nil, steps_remain?: false, waited_for_conduit?: false, report_communes_held_back: nil,
                                                  put_taken_supplies_back: nil, roll_prayer_mat: nil))

    run_theurgy(theurgy)

    expect(DRC).to have_received(:message).with('== Theurgy v1.0.35 ==')
  end

  # R-40: building theurgy ran the whole script, so a spec had to allocate
  # it and send :initialize.
  it 'only registers before_dying when it is built; run starts the run' do
    allow(DRC).to receive(:message)
    allow(TheurgyActions).to receive(:new)
    dying = []
    theurgy = described_class.allocate
    allow(theurgy).to receive(:before_dying) { |&block| dying << block }

    theurgy.send(:initialize)

    expect(dying.size).to eq(1)
    expect(DRC).not_to have_received(:message)
    expect(TheurgyActions).not_to have_received(:new)
  end

  # R-22: a run prays (to favor_god, else Meraud), then shops, then works
  # through its steps.
  describe 'the start of a run' do
    let(:theurgy) { described_class.allocate }
    let(:calls) { [] }
    let(:actions) do
      instance_double(TheurgyActions, report_communes_held_back: nil, put_taken_supplies_back: nil, roll_prayer_mat: nil,
                                      waited_for_conduit?: false)
    end

    before do
      allow(DRC).to receive(:message)
      allow(theurgy).to receive(:fput)
      allow(theurgy).to receive(:waitrt?)
      allow(DRC).to receive(:bput) { |command, *_patterns| calls << command }
      allow(actions).to receive(:buy_supplies) { calls << :buy_supplies }
      allow(actions).to receive(:steps_remain?).and_return(true, false)
      allow(actions).to receive(:perform_next_action) { calls << :perform_next_action }
      allow(TheurgyActions).to receive(:new).and_return(actions)
    end

    it 'prays to favor_god, then buys supplies, then works through the steps' do
      $test_settings = OpenStruct.new(favor_god: 'Hodierna')

      run_theurgy(theurgy)

      expect(calls).to eq(['pray Hodierna', :buy_supplies, :perform_next_action])
      expect(DRC).to have_received(:bput).with('pray Hodierna', 'Hodierna', any_args)
    end

    it 'prays to Meraud when favor_god is not set' do
      $test_settings = OpenStruct.new

      run_theurgy(theurgy)

      expect(calls.first).to eq('pray meraud')
      expect(DRC).to have_received(:bput).with('pray meraud', 'meraud')
    end

    # The conduit wait ran before the exp check: with the rituals done, a
    # shut conduit and Theurgy at theurgy_exp_threshold, the run stood for
    # up to 90 seconds, then blamed the conduit.
    it 'waits for no conduit, and blames none, when Theurgy is at theurgy_exp_threshold' do
      $test_settings = OpenStruct.new(theurgy_exp_threshold: 33)
      allow(DRSkill).to receive(:getxp).with('Theurgy').and_return(34)
      allow(actions).to receive(:steps_remain?).and_return(false)

      run_theurgy(theurgy)

      expect(actions).not_to have_received(:waited_for_conduit?)
      expect(actions).not_to have_received(:perform_next_action)
      expect(actions).not_to have_received(:report_communes_held_back)
    end

    # OSXLich-Doug's #8659 review: experience reached the threshold while
    # the run waited for the conduit, and one more commune still started.
    it 'starts nothing after a conduit wait during which Theurgy reached theurgy_exp_threshold' do
      $test_settings = OpenStruct.new(theurgy_exp_threshold: 33)
      xp = [10, 34]
      allow(DRSkill).to receive(:getxp).with('Theurgy') { xp.size > 1 ? xp.shift : xp.first }
      allow(actions).to receive(:steps_remain?).and_return(false)
      allow(actions).to receive(:waited_for_conduit?).and_return(true)

      run_theurgy(theurgy)

      expect(actions).to have_received(:waited_for_conduit?).once
      expect(actions).not_to have_received(:perform_next_action)
      expect(actions).not_to have_received(:report_communes_held_back)
    end

    it 'goes on after a conduit wait when Theurgy is still below theurgy_exp_threshold' do
      $test_settings = OpenStruct.new(theurgy_exp_threshold: 33)
      allow(DRSkill).to receive(:getxp).with('Theurgy').and_return(10)
      allow(actions).to receive(:steps_remain?).and_return(false)
      waits = [true, false]
      allow(actions).to receive(:waited_for_conduit?) { waits.shift }

      run_theurgy(theurgy)

      expect(actions).to have_received(:perform_next_action).once
    end

    it 'still says which communes a shut conduit held back when the threshold is not reached' do
      $test_settings = OpenStruct.new(theurgy_exp_threshold: 33)
      allow(DRSkill).to receive(:getxp).with('Theurgy').and_return(10)
      allow(actions).to receive(:steps_remain?).and_return(false)

      run_theurgy(theurgy)

      expect(actions).to have_received(:waited_for_conduit?)
      expect(actions).to have_received(:report_communes_held_back)
    end
  end

  # R-11, R-25, Q-15: the mat was rolled up and the flags deleted only on
  # a normal finish (flags also in a top-level before_dying no spec could
  # load), and theurgy-gg-drink in neither.
  describe 'however the run ends' do
    let(:theurgy) { described_class.allocate }
    let(:actions) do
      instance_double(TheurgyActions, buy_supplies: nil, steps_remain?: false, waited_for_conduit?: false,
                        report_communes_held_back: nil, put_taken_supplies_back: nil, roll_prayer_mat: true,
                        perform_next_action: nil)
    end
    let(:theurgy_flags) { -> { Flags.matchers.keys & described_class::FLAG_NAMES } }

    before do
      allow(DRC).to receive(:message)
      allow(theurgy).to receive(:pray)
      allow(theurgy).to receive(:fput)
      allow(TheurgyActions).to receive(:new).and_return(actions)
      $test_settings = OpenStruct.new
    end

    it 'names the six contract flags and the Glythtide\'s Gift drink flag, frozen' do
      expect(described_class::FLAG_NAMES).to eq(%w[theurgy-commune theurgy-eluned theurgy-tamsine theurgy-truffenyi
                                                   theurgy-kertigen research_done theurgy-gg-drink])
      expect(described_class::FLAG_NAMES).to be_frozen
    end

    it 'names every flag theurgy.lic adds, so none outlives the run' do
      added = File.read(lic_path('theurgy.lic')).scan(/Flags\.add\(\s*'([^']+)'/).flatten.uniq

      expect(added).to contain_exactly(*described_class::FLAG_NAMES)
    end

    # The clean-up's own roll after the COMMUNE finds no mat laid out and
    # sends nothing (TheurgyActions#roll_prayer_mat).
    it 'rolls up the mat, then sends the closing COMMUNE, then deletes the flags on a normal finish' do
      calls = []
      allow(actions).to receive(:roll_prayer_mat) { calls << :roll }
      allow(theurgy).to receive(:fput) { |command| calls << command }

      run_theurgy(theurgy)

      expect(calls.first(2)).to eq([:roll, 'commune'])
      expect(theurgy_flags.call).to be_empty
    end

    it 'rolls up the mat and deletes the flags, sending no closing COMMUNE, when the run raises' do
      allow(actions).to receive(:steps_remain?).and_return(true)
      allow(actions).to receive(:perform_next_action).and_raise(RuntimeError, 'lost link')

      expect { run_theurgy(theurgy) }.to raise_error(RuntimeError, 'lost link')

      expect(actions).to have_received(:roll_prayer_mat).once
      expect(theurgy).not_to have_received(:fput).with('commune')
      expect(theurgy_flags.call).to be_empty
    end

    it 'deletes the flags when the run raises before the actions are built' do
      allow(TheurgyActions).to receive(:new).and_raise(RuntimeError, 'no data')

      expect { run_theurgy(theurgy) }.to raise_error(RuntimeError, 'no data')

      expect(theurgy_flags.call).to be_empty
    end

    it 'deletes the flags even when rolling up the mat raises' do
      allow(actions).to receive(:roll_prayer_mat).and_raise(RuntimeError, 'roll broke')
      theurgy.instance_variable_set(:@actions, actions)
      described_class.register_flags
      Flags.add('theurgy-gg-drink', /chuckle/)

      expect { theurgy.clean_up }.to raise_error(RuntimeError, 'roll broke')

      expect(theurgy_flags.call).to be_empty
    end

    # ;kill theurgy: lich-5 Script#kill kills the script thread (its
    # ensure sees status 'aborting'), then runs the before_dying blocks on
    # its cleanup thread.
    it 'leaves a killed run to before_dying, which rolls up the mat and deletes the flags' do
      dying = nil
      allow(theurgy).to receive(:before_dying) { |&block| dying = block }
      started = Queue.new
      allow(actions).to receive(:buy_supplies) do
        started << true
        sleep
      end
      run = Thread.new { run_theurgy(theurgy) }
      expect(started.pop(timeout: 5)).to be(true)

      run.kill
      run.join

      expect(actions).not_to have_received(:roll_prayer_mat)
      expect(theurgy_flags.call).not_to be_empty
      expect(theurgy).not_to have_received(:fput).with('commune')

      dying.call

      expect(actions).to have_received(:roll_prayer_mat).once
      expect(theurgy_flags.call).to be_empty
    ensure
      run&.kill
    end

    # The killed thread still runs its ensure blocks: with_research_paused
    # restarts research (fput) there, which must not cross before_dying's
    # STOW and ROLL replies.
    it 'has before_dying wait for the killed run thread\'s ensure blocks before it rolls up the mat' do
      dying = nil
      allow(theurgy).to receive(:before_dying) { |&block| dying = block }
      started = Queue.new
      order = Queue.new
      allow(actions).to receive(:buy_supplies) do
        started << true
        sleep
      ensure
        sleep 0.2
        order << :research_restarted
      end
      allow(actions).to receive(:roll_prayer_mat) { order << :rolled }
      run = Thread.new { run_theurgy(theurgy) }
      expect(started.pop(timeout: 5)).to be(true)

      run.kill
      dying.call

      expect(Array.new(order.size) { order.pop }).to eq(%i[research_restarted rolled])
    ensure
      run&.kill&.join
    end

    # The thread that runs theurgy, not the one that built it, is the one
    # before_dying waits for.
    it 'has before_dying wait for the thread theurgy runs on when another thread built it' do
      dying = nil
      allow(theurgy).to receive(:before_dying) { |&block| dying = block }
      started = Queue.new
      order = Queue.new
      allow(actions).to receive(:buy_supplies) do
        started << true
        sleep
      ensure
        sleep 0.2
        order << :research_restarted
      end
      allow(actions).to receive(:roll_prayer_mat) { order << :rolled }
      theurgy.send(:initialize)
      run = Thread.new { theurgy.run }
      expect(started.pop(timeout: 5)).to be(true)

      run.kill
      dying.call

      expect(Array.new(order.size) { order.pop }).to eq(%i[research_restarted rolled])
    ensure
      run&.kill&.join
    end

    it 'waits a bounded time for a run thread that does not end' do
      stub_const('Theurgy::RUN_THREAD_WAIT_SECONDS', 0.1)
      stuck = Thread.new { sleep }
      theurgy.instance_variable_set(:@run_thread, stuck)
      theurgy.instance_variable_set(:@actions, actions)

      theurgy.clean_up

      expect(actions).to have_received(:roll_prayer_mat).once
    ensure
      stuck&.kill
    end

    it 'tries the roll again in before_dying when the ensure\'s roll raised' do
      dying = nil
      allow(theurgy).to receive(:before_dying) { |&block| dying = block }
      rolls = 0
      allow(actions).to receive(:roll_prayer_mat) do
        rolls += 1
        raise RuntimeError, 'roll broke' if rolls == 1

        true
      end

      expect { run_theurgy(theurgy) }.to raise_error(RuntimeError, 'roll broke')
      dying.call
      dying.call

      expect(rolls).to eq(2)
    end

    # R-11 left a mat whose ROLLs get no reply counted as laid out; the
    # finish roll, the ensure and before_dying (which lich-5 also runs on
    # a normal finish) each rolled it: 6 ROLLs, 3 STOWs, 3 messages.
    describe 'a mat whose ROLL gets no reply' do
      let(:actions) do
        TheurgyActions.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@rituals, [])
          a.instance_variable_set(:@communes, [])
          a.instance_variable_set(:@prayer_mat, 'prayer tapestry')
          a.instance_variable_set(:@prayer_mat_container, 'watersilk bag')
          a.instance_variable_set(:@mat_id, '80050')
          a.instance_variable_set(:@mat_unrolled, true)
        end
      end
      let(:dying) { [] }

      before do
        allow(theurgy).to receive(:before_dying) { |&block| dying << block }
        allow(actions).to receive(:buy_supplies)
        allow(DRCI).to receive(:stow_hands)
        allow(DRC).to receive(:bput).and_return('')
      end

      def expect_one_roll_attempt
        expect(DRC).to have_received(:bput).with('roll prayer tapestry', any_args).twice
        expect(DRCI).to have_received(:stow_hands).once
        expect(DRC).to have_received(:message).with(/couldn't roll up your prayer tapestry/).once
      end

      it 'tries the roll once on a normal finish, then before_dying, then sends the closing COMMUNE once' do
        run_theurgy(theurgy)
        dying.each(&:call)

        expect_one_roll_attempt
        expect(theurgy).to have_received(:fput).with('commune').once
        expect(theurgy_flags.call).to be_empty
      end

      it 'tries the roll once when the run raises, then before_dying' do
        allow(actions).to receive(:report_communes_held_back).and_raise(RuntimeError, 'lost link')

        expect { run_theurgy(theurgy) }.to raise_error(RuntimeError, 'lost link')
        dying.each(&:call)

        expect_one_roll_attempt
      end
    end

    # The 2026-12-29 15:07 run was killed mid-wine and the flute stayed in
    # hand (LEDGER, "Wine flute in the duffel bag"). The supplies go back
    # before the mat is rolled up: the roll stows the hands first
    # (TheurgyActions#roll_prayer_mat), which would take a held supply to
    # the STOW container.
    describe 'supplies still in hand' do
      it 'has before_dying put them back, then roll up the mat, when the run is killed' do
        dying = nil
        allow(theurgy).to receive(:before_dying) { |&block| dying = block }
        started = Queue.new
        order = []
        allow(actions).to receive(:buy_supplies) do
          started << true
          sleep
        end
        allow(actions).to receive(:put_taken_supplies_back) { order << :supplies }
        allow(actions).to receive(:roll_prayer_mat) { order << :rolled }
        run = Thread.new { run_theurgy(theurgy) }
        expect(started.pop(timeout: 5)).to be(true)

        run.kill
        run.join
        dying.call

        expect(order).to eq(%i[supplies rolled])
      ensure
        run&.kill
      end

      it 'has before_dying wait for the killed run thread\'s ensure blocks before it puts them back' do
        dying = nil
        allow(theurgy).to receive(:before_dying) { |&block| dying = block }
        started = Queue.new
        order = Queue.new
        allow(actions).to receive(:buy_supplies) do
          started << true
          sleep
        ensure
          sleep 0.2
          order << :research_restarted
        end
        allow(actions).to receive(:put_taken_supplies_back) { order << :supplies }
        run = Thread.new { run_theurgy(theurgy) }
        expect(started.pop(timeout: 5)).to be(true)

        run.kill
        dying.call

        expect(Array.new(order.size) { order.pop }).to eq(%i[research_restarted supplies])
      ensure
        run&.kill&.join
      end

      it 'puts them back, then rolls up the mat, when the run raises' do
        order = []
        allow(actions).to receive(:steps_remain?).and_return(true)
        allow(actions).to receive(:perform_next_action).and_raise(RuntimeError, 'lost link')
        allow(actions).to receive(:put_taken_supplies_back) { order << :supplies }
        allow(actions).to receive(:roll_prayer_mat) { order << :rolled }

        expect { run_theurgy(theurgy) }.to raise_error(RuntimeError, 'lost link')

        expect(order).to eq(%i[supplies rolled])
      end

      it 'puts them back once on a normal finish, before the roll and the closing COMMUNE, and not again in before_dying' do
        dying = nil
        allow(theurgy).to receive(:before_dying) { |&block| dying = block }
        calls = []
        allow(actions).to receive(:put_taken_supplies_back) { calls << :supplies }
        allow(actions).to receive(:roll_prayer_mat) { calls << :roll }
        allow(theurgy).to receive(:fput) { |command| calls << command }

        run_theurgy(theurgy)
        dying.call

        expect(calls).to eq([:supplies, :roll, 'commune'])
      end

      it 'still rolls up the mat and deletes the flags when putting them back raises, and tries again on the next clean-up' do
        tries = 0
        allow(actions).to receive(:put_taken_supplies_back) do
          tries += 1
          raise RuntimeError, 'put broke' if tries == 1
        end
        theurgy.instance_variable_set(:@actions, actions)
        described_class.register_flags

        expect { theurgy.clean_up }.to raise_error(RuntimeError, 'put broke')

        expect(actions).to have_received(:roll_prayer_mat).once
        expect(theurgy_flags.call).to be_empty

        theurgy.clean_up

        expect(tries).to eq(2)
      end
    end

    it 'registers before_dying before any flag, so a run killed at startup still deletes them' do
      flags_when_registered = nil
      allow(theurgy).to receive(:before_dying) { flags_when_registered = theurgy_flags.call }

      run_theurgy(theurgy)

      expect(flags_when_registered).to eq([])
    end
  end

  # R-36: communes ran only while rituals remained, so a plan with none
  # left (or none at all) never communed.
  describe 'the run loop' do
    let(:actions) do
      TheurgyActions.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new)
        a.instance_variable_set(:@rituals, [])
        a.instance_variable_set(:@communes, [{ name: :kertigen, method: :commune_kertigen, items: [] },
                                             { name: :tamsine, method: :commune_tamsine, items: [] }])
      end
    end
    let(:theurgy) { described_class.allocate }

    before do
      allow(DRC).to receive(:message)
      allow(Flags).to receive(:[]).and_return(nil)
      allow(DRCI).to receive(:stow_hands)
      allow(theurgy).to receive(:pray)
      allow(theurgy).to receive(:fput)
      allow(actions).to receive(:buy_supplies)
      allow(actions).to receive(:pause)
      allow(TheurgyActions).to receive(:new).and_return(actions)
      $test_settings = OpenStruct.new
    end

    let(:open_flag) do
      'You feel fully prepared to seek assistance from the Immortals once again.'
        .match(/\Kfully prepared to seek assistance from the Immortals once again/)
    end

    it 'communes when planning leaves no ritual, waiting a bounded time for the conduit after an answer' do
      allow(actions).to receive(:commune_kertigen).and_return(true)

      run_theurgy(theurgy)

      expect(actions).to have_received(:commune_kertigen).once
      expect(theurgy).to have_received(:fput).with('commune')
      expect(DRC).to have_received(:message).with(
        'Theurgy: waiting up to 90 seconds for a divine conduit to open, for these communes: Tamsine.'
      ).once
      expect(actions).to have_received(:pause).with(1).exactly(90).times
      # Kertigen answered, so only Tamsine is named as held back.
      expect(DRC).to have_received(:message).with(
        'Theurgy: no divine conduit could be opened before the run ended, so these communes did not run: Tamsine.'
      ).once
    end

    # Player log, 2025-12-08: Truffenyi answered at 15:22:27, and the game
    # said the conduit was open again at 15:23:27.
    it 'runs the next commune when the conduit opens during the wait' do
      allow(actions).to receive(:commune_kertigen).and_return(true)
      allow(actions).to receive(:commune_tamsine).and_return(true)
      pauses = 0
      allow(actions).to receive(:pause) do
        pauses += 1
        allow(Flags).to receive(:[]).with('theurgy-commune').and_return(open_flag) if pauses == 60
      end

      run_theurgy(theurgy)

      expect(actions).to have_received(:commune_kertigen).once
      expect(actions).to have_received(:commune_tamsine).once
      expect(DRC).not_to have_received(:message).with(/did not run/)
    end

    it 'waits at most once per planned commune when the conduit keeps opening and refusing' do
      allow(actions).to receive(:commune_kertigen).and_return(:conduit_shut)
      allow(actions).to receive(:commune_tamsine).and_return(:conduit_shut)
      actions.instance_variable_set(:@conduit_closed, true)
      allow(actions).to receive(:pause) do
        allow(Flags).to receive(:[]).with('theurgy-commune').and_return(open_flag)
      end
      allow(actions).to receive(:perform_commune).and_wrap_original do |original, commune|
        result = original.call(commune)
        allow(Flags).to receive(:[]).with('theurgy-commune').and_return(nil)
        result
      end

      run_theurgy(theurgy)

      expect(DRC).to have_received(:message).with(/\ATheurgy: waiting up to 90 seconds/).twice
      expect(DRC).to have_received(:message).with(/did not run: Kertigen, Tamsine\.\z/).once
    end

    it 'does not wait for the conduit while rituals are left' do
      actions.instance_variable_set(:@conduit_closed, true)
      actions.instance_variable_set(:@rituals, [:bathe])

      expect(actions.waited_for_conduit?).to be(false)
      expect(actions).not_to have_received(:pause)
      expect(DRC).not_to have_received(:message)
    end

    it 'tries each commune once and ends when every one fails' do
      allow(actions).to receive(:commune_kertigen).and_return(false)
      allow(actions).to receive(:commune_tamsine).and_return(false)

      run_theurgy(theurgy)

      expect(actions).to have_received(:commune_kertigen).once
      expect(actions).to have_received(:commune_tamsine).once
    end

    # COMMUNE SENSE said the conduit is shut; once no ritual is left the
    # loop waits for it a bounded time.
    it 'says which communes did not run when the conduit stays shut and no ritual is planned' do
      actions.instance_variable_set(:@conduit_closed, true)
      allow(actions).to receive(:commune_kertigen)
      allow(actions).to receive(:commune_tamsine)

      run_theurgy(theurgy)

      expect(DRC).to have_received(:message).with(
        'Theurgy: waiting up to 90 seconds for a divine conduit to open, for these communes: Kertigen, Tamsine.'
      ).once
      expect(actions).not_to have_received(:commune_kertigen)
      expect(actions).not_to have_received(:commune_tamsine)
      expect(DRC).to have_received(:message).with(
        'Theurgy: no divine conduit could be opened before the run ended, so these communes did not run: Kertigen, Tamsine.'
      ).once
    end

    it 'says which communes did not run when the rituals run out before the conduit opens' do
      actions.instance_variable_set(:@conduit_closed, true)
      actions.instance_variable_set(:@rituals, [:bathe])
      allow(actions).to receive(:perform_next_ritual) { actions.instance_variable_get(:@rituals).clear }
      allow(actions).to receive(:commune_kertigen)

      run_theurgy(theurgy)

      expect(actions).to have_received(:perform_next_ritual).once
      expect(actions).not_to have_received(:commune_kertigen)
      expect(DRC).to have_received(:message).with(
        'Theurgy: no divine conduit could be opened before the run ended, so these communes did not run: Kertigen, Tamsine.'
      ).once
    end

    it 'names no commune held back when every one answered or failed' do
      allow(actions).to receive(:commune_kertigen).and_return(false)
      allow(actions).to receive(:commune_tamsine).and_return(false)

      run_theurgy(theurgy)

      expect(DRC).not_to have_received(:message).with(/did not run/)
    end

    it 'communes no more once the Theurgy exp threshold is reached' do
      $test_settings = OpenStruct.new(theurgy_exp_threshold: 10)
      allow(DRSkill).to receive(:getxp).with('Theurgy').and_return(10)
      allow(actions).to receive(:commune_kertigen).and_return(true)

      run_theurgy(theurgy)

      expect(actions).not_to have_received(:commune_kertigen)
      # The conduit is open, so the communes were not held back by it.
      expect(DRC).not_to have_received(:message).with(/did not run/)
    end
  end
end
