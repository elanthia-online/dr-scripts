# frozen_string_literal: true

require 'ostruct'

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

    # Feed a server line through the registered Flags matchers, the way
    # lich-5's DRParser.check_events does for every downstream line.
    def deliver(line)
      Flags.matchers.each do |key, regexes|
        regexes.each do |regex|
          if (match = line.match(regex))
            Flags[key] = match
            break
          end
        end
      end
    end

    # lich-5 DRC.bput: Strings become /x/i; the first line that matches any
    # pattern ends the wait and bput returns the matched text.
    def lich_bput(patterns, lines)
      regexes = patterns.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }
      lines.each do |line|
        regexes.each do |regex|
          match = line.match(regex)
          return match.to_a.first if match
        end
      end
      nil
    end

    describe 'commune cooldown flags' do
      before do
        theurgy = Theurgy.allocate
        allow(theurgy).to receive(:pray)
        allow(TheurgyActions).to receive(:new)
          .and_return(double('actions', buy_supplies: nil, rituals_remain?: false, roll_prayer_mat: nil))
        theurgy.send(:initialize)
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

      it 'does not commune when the game says both hands are full' do
        heard << 'Both your hands are full!'
        expect(actions.commune_truffenyi).to be(false)
        expect(DRC).not_to have_received(:bput).with('commune truffenyi', any_args)
      end

      it "does not take a drink named in other players' ESP, speech or whispers" do
        heard.concat(raw_player_lines('You hear a distant but hearty chuckle as a sword appears in your right hand!'))
        expect(actions.commune_truffenyi).to be(false)
        expect(DRC).not_to have_received(:bput).with('commune truffenyi', any_args)
        expect(DRC).not_to have_received(:bput).with('drop sword', any_args)
      end
    end

    # lich-5 waitfor joins its strings into /x/i and returns the first line
    # that matches. Here each wait gets player lines carrying the text first,
    # then the game line; the wait must end on the game line.
    describe 'waits for ritual messages' do
      let(:waited) { [] }

      def wait_through(text, game_line)
        feed = player_lines(text) + [game_line]
        allow(actions).to receive(:waitfor) do |*strings|
          regex = /#{strings.flatten.join('|')}/i
          waited << feed.find { |line| line =~ regex }
        end
      end

      before do
        allow(actions).to receive(:safe_walk_to)
        allow(actions).to receive(:pause)
      end

      it 'waits for the game line on the stairway, the sigil study and the relief' do
        allow(actions).to receive(:get_data).and_return(OpenStruct.new(spell_data: {}))
        allow(DRC).to receive(:bput).with('pull candle', any_args).and_return('You grasp hold of the silver candlestick and pull it back')
        allow(DRC).to receive(:bput).with('study wall', any_args).and_return('Turning your attention to the sigils')
        feed = {}
        ['Four beautifully detailed figures', 'as your understanding of the sigils gradually slips away.',
         'A low relief has been carefully carved'].each do |text|
          feed[text] = player_lines(text) + ["#{text} (game line)"]
        end
        allow(actions).to receive(:waitfor) do |*strings|
          regex = /#{strings.flatten.join('|')}/i
          waited << feed.values.flatten.find { |line| line =~ regex }
        end
        expect(actions.study_wall).to be(true)
        expect(waited).to eq(['Four beautifully detailed figures (game line)',
                              'as your understanding of the sigils gradually slips away. (game line)',
                              'A low relief has been carefully carved (game line)'])
      end

      it 'waits for the game line when a bead detaches' do
        allow(actions).to receive(:get_prayer_chain?).and_return(true)
        allow(actions).to receive(:count_prayer_beads).and_return(3)
        allow(actions).to receive(:replace_prayer_chain)
        wait_through('suddenly detaches from your prayer bead chain', 'A bead suddenly detaches from your prayer bead chain.')
        actions.meditate_bead
        expect(waited).to eq(['A bead suddenly detaches from your prayer bead chain.'])
      end

      it 'waits for the game line after the bath' do
        wait_through('You wake up once more, blinking dazedly.', 'You wake up once more, blinking dazedly.')
        actions.bathe
        expect(waited).to eq(['You wake up once more, blinking dazedly.'])
      end

      it 'waits for the game line when cleaning the altar' do
        allow(actions).to receive(:holy_water?).and_return(true)
        wait_through('You finish your job', 'You finish your job.')
        actions.clean_altar
        expect(waited).to eq(['You finish your job.'])
      end

      it 'waits for the game line when invoking the parchment' do
        allow(DRCI).to receive(:inside?).and_return(true)
        wait_through('You conclude', 'You conclude your recitation.')
        actions.embarass_myself
        expect(waited).to eq(['You conclude your recitation.'])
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
          lich_bput(patterns, [player, game].compact)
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
                'get badge'            => ['[General][Mallory] "You get used to it."', 'What were you referring to?'])
        expect(actions.pray_badge).to be(false)
        expect(sent).not_to include('pray pilgrim badge')
      end

      it 'prays with the badge the game handed over' do
        replies('remove pilgrim badge' => [nil, 'Remove what?'],
                'get badge'            => [nil, 'You get a pilgrim badge from inside your bag.'])
        allow(actions).to receive(:waitrt?)
        expect(actions.pray_badge).to be(true)
        expect(sent).to include('pray pilgrim badge')
      end

      it 'ends the incense waits on the game replies, not on player speech' do
        allow(actions).to receive(:walk_to_altar_or_prayer_mat)
        allow(actions).to receive(:pause)
        allow(DRCI).to receive(:exists?).and_return(false)
        seen = {}
        allow(DRC).to receive(:bput) do |command, *patterns|
          seen[command] = patterns
          'bursts into flames'
        end
        actions.incense
        game = { 'get flint'                  => 'You get a piece of black flint from inside your bag.',
                 'lower my incense to ground' => 'You lower some incense to the ground.',
                 'get my incense'             => 'You pick up some incense.' }
        game.each do |command, reply|
          expect(lich_bput(seen.fetch(command), [reply])).not_to be_nil, command
          player_lines('you get the idea, you lower it and you put it back').each do |line|
            expect(lich_bput(seen.fetch(command), [line])).to be_nil, "#{command}: #{line}"
          end
        end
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
      allow(actions).to receive(:safe_walk_to)
      allow(DRC).to receive(:bput).and_return('You find a tiny')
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

    it 'leaves the free commands around them resendable' do
      actions.buy_parchment
      expect(DRC).to have_received(:bput).with('read placard', 'The placard reads')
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
        a.instance_variable_set(:@hometown, 'Shard')
        a.instance_variable_set(:@data, { 'parchment_shop' => { 'id' => 1, 'method' => 'buy_parchment' } })
        a.instance_variable_set(:@theurgy_supply_container, 'vruna rugursora')
      end
    end

    let(:parchment) do
      actions.all_rituals.find { |r| r[:method] == :embarass_myself }[:items].first
    end

    before do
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

    it 'gets and puts away the parchment by its one-adjective name' do
      allow(DRCI).to receive(:inside?).and_return(true)
      allow(DRCI).to receive(:get_item_safe)
      allow(DRCI).to receive(:put_away_item?)
      allow(actions).to receive(:safe_walk_to)
      allow(actions).to receive(:fput)
      allow(actions).to receive(:waitfor_game_line)
      actions.instance_variable_set(:@safe_room, 1)
      actions.embarass_myself
      expect(DRCI).to have_received(:get_item_safe).with('golden parchment', 'vruna rugursora')
      expect(DRCI).to have_received(:put_away_item?).with('golden parchment', 'vruna rugursora')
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
          'Shard'              => { 'altar'      => { 'id' => 1 }, 'incense_shop' => { 'id' => 2, 'price' => 10 },
                                    'flint_shop' => { 'id' => 3, 'price' => 10 }, 'wine_shop' => { 'id' => 4, 'price' => 10 },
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
          "Theurgy: skipping the Kertigen commune: you have no holy oil in your pack, and you don't know Bless."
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
          allow(DRCT).to receive(:buy_item)
          allow(DRCT).to receive(:walk_to)
          allow(DRCI).to receive(:get_item_safe).and_return(true)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
          allow(DRCA).to receive(:cast_spell).and_return(true)
          allow(DRC).to receive(:bput).and_return('You combine')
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

        it 'still buys oil for Kertigen when Bless is a known spell' do
          DRSpells._set_known_spells({ 'Bless' => true })

          actions = shop_ready(described_class.new(settings))
          actions.buy_supplies

          expect(DRCM).to have_received(:ensure_copper_on_hand).with(1300, settings, 'Shard')
          expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        end
      end
    end

    describe '#wine' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
          a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
          a.instance_variable_set(:@prayer_mat, 'prayer tapestry')
        end
      end

      before do
        allow(actions).to receive(:walk_to_altar_or_prayer_mat)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('')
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
    end

    describe '#buy_single_supply' do
      let(:actions) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new)
        end
      end
      let(:holy_oil_shop) { { 'id' => 5, 'needs_bless' => true } }

      before do
        allow(DRCT).to receive(:buy_item)
        allow(actions).to receive(:complete_or_interrupt_research)
        allow(actions).to receive(:continue_research)
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      # buy_supplies says, once per item, that it is bought unblessed.
      it 'buys the oil without casting, touching research or saying anything when Bless is not a known spell' do
        DRSpells._set_known_spells({})

        actions.buy_single_supply({ name: 'oil' }, holy_oil_shop)

        expect(DRCT).to have_received(:buy_item).with(5, 'oil')
        expect(DRCA).not_to have_received(:cast_spell)
        expect(actions).not_to have_received(:complete_or_interrupt_research)
        expect(DRC).not_to have_received(:message)
      end

      it 'blesses the oil it bought when Bless is a known spell' do
        DRSpells._set_known_spells({ 'Bless' => true })

        actions.buy_single_supply({ name: 'oil' }, holy_oil_shop)

        expect(DRCA).to have_received(:cast_spell).with(hash_including('abbrev' => 'bless', 'cast' => 'cast my oil'), anything)
        expect(DRC).not_to have_received(:message)
      end

      it 'says the Bless failed when a known Bless does not cast on the bought oil' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(nil)

        actions.buy_single_supply({ name: 'oil' }, holy_oil_shop)

        expect(DRC).to have_received(:message).with('Theurgy: Bless on the oil you bought failed; it stays unblessed.')
      end

      it 'neither casts nor says anything for a shop item that needs no blessing' do
        DRSpells._set_known_spells({})

        actions.buy_single_supply({ name: 'flint' }, { 'id' => 3 })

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
        allow(DRCI).to receive(:get_item_safe)
        allow(DRCA).to receive(:cast_spell)
      end

      it 'does not get oil or cast, and says why, when there is no holy oil and Bless is not a known spell' do
        DRSpells._set_known_spells({})

        result = actions.commune_kertigen

        expect(result).to be(false)
        expect(DRCI).to have_received(:inside?).with('holy oil', 'pack').twice
        expect(DRCI).not_to have_received(:get_item_safe)
        expect(DRCA).not_to have_received(:cast_spell)
        expect(DRC).to have_received(:message).with(
          "Theurgy: skipping the Kertigen commune: you have no holy oil in your pack, and you don't know Bless."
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
        allow(DRCI).to receive(:put_away_item?)
        actions.instance_variable_set(:@communes, [{ name: :kertigen }])

        result = actions.commune_kertigen

        expect(result).to be(true)
        expect(DRCI).to have_received(:get_item_safe).with('holy oil', 'pack')
        expect(actions.instance_variable_get(:@communes)).to eq([{ name: :kertigen }])
        expect(DRC).not_to have_received(:message)
      end

      it 'says the Bless failed, stows and does not sprinkle or commune when a known Bless does not cast' do
        DRSpells._set_known_spells({ 'Bless' => true })
        allow(DRCA).to receive(:cast_spell).and_return(false)
        allow(DRCI).to receive(:stow_hands)
        allow(DRC).to receive(:right_hand).and_return('oil')
        allow(DRC).to receive(:bput)

        result = actions.commune_kertigen

        expect(result).to be(false)
        expect(DRC).not_to have_received(:bput)
        expect(DRCI).to have_received(:stow_hands)
        expect(DRC).to have_received(:message).with('Theurgy: Bless on the oil failed; skipping the Kertigen commune.')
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
          "Theurgy: skipping the Truffenyi commune: you have no taffelberries in your pack, and you don't know Glythtide's Gift."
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
        expect(DRC).to have_received(:message).with('Theurgy: skipping the Kertigen commune: you have no oil in your pack.').once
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
          "Theurgy: skipping the Truffenyi commune: you have no taffelberries in your pack, and you don't know Glythtide's Gift."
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
end

RSpec.describe Theurgy do
  it 'announces its version when it starts' do
    allow(DRC).to receive(:message)
    theurgy = described_class.allocate
    allow(theurgy).to receive(:pray)
    allow(theurgy).to receive(:fput)
    allow(TheurgyActions).to receive(:new)
      .and_return(double('actions', buy_supplies: nil, rituals_remain?: false, roll_prayer_mat: nil))

    theurgy.send(:initialize)

    expect(DRC).to have_received(:message).with('== Theurgy v1.0.0 ==')
  end
end
