# See spec/spec_helper.rb for the shared harness conventions relied on here:
# the game/commons doubles (DRC, get_noun, list_to_array, fput) and the
# load_lic_class extractor are provided centrally, so this spec neither
# reopens a module nor redefines a top-level method (doing so would clobber
# the shared doubles for the whole run and break other specs).

load_lic_class('trade.lic', 'Trade')

RSpec.describe Trade do
  # find_contracts takes only a container noun; no instance state is needed,
  # so a bare allocated instance keeps the parse/filter logic isolated.
  let(:trade) { Trade.allocate }

  # The edges forbid_certain_transport overrides are remembered on the class
  # until restore_certain_transport puts them back. Start each example clean.
  before { Trade.instance_variable_set(:@saved_transport, nil) }

  # Game-reply matchers must match only the game's own line, not another
  # player's speech, ESP or whisper carrying the same words. These helpers
  # model lich-5: DRC.bput compiles Strings to /x/i, tries each incoming line
  # against every pattern in order and returns the first match's text ('' on
  # timeout); Flags (DRParser.check_events) test every matcher against each raw
  # XML line and store the first match.
  def model_bput(lines, patterns)
    regexes = patterns.flatten.map { |item| item.is_a?(Regexp) ? item : /#{item}/i }
    lines.each do |line|
      regexes.each do |regex|
        match = line.match(regex)
        return match.to_a.first if match
      end
    end
    ''
  end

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

  # Stripped-text shapes, as bput and reget see them.
  def player_lines(text)
    [%([General][Mallory] "#{text}"), %(Mallory says, "#{text}"), %(Mallory whispers, "#{text}")]
  end

  # Raw XML shapes, as Flags see them.
  def player_xml(text)
    [%(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
     %(<preset id='speech'>Mallory says</preset>, "#{text}"),
     %(Mallory whispers, "#{text}")]
  end

  describe 'VERSION' do
    it 'is a frozen semantic version' do
      expect(Trade::VERSION).to be_frozen
      expect(Trade::VERSION).to match(/\A\d+\.\d+\.\d+\z/)
    end
  end

  # Whether the caravan was left in a stable decides, on the next start, whether
  # the script fetches it from that stable or rents a new one. The old check
  # called include? with a Regexp on the room title, which is an Array of
  # Strings, so it was always false.
  describe '#save_caravan_position' do
    before do
      UserVars.last_seen_caravan = nil
      allow(trade).to receive(:caravan_check?).and_return(true)
    end

    after { UserVars.last_seen_caravan = nil }

    def stand_in(tags:, title: ['[Somewhere]'])
      allow(Room).to receive(:current).and_return(double('room', id: 42, tags: tags, title: title))
    end

    it 'records the caravan as stabled in a room tagged caravan_stable' do
      stand_in(tags: %w[caravan_stable], title: ['[Crossing, Caravan Stable]'])
      trade.save_caravan_position(42)
      expect(UserVars.last_seen_caravan).to include('room' => 42, 'stabled' => true)
    end

    it 'does not count a horse stable, tagged only stable' do
      # Room 7623, the Zoluren Royal Mews, as tagged in the map.
      stand_in(tags: %w[stable], title: ['[Zoluren Royal Mews, Stables]'])
      trade.save_caravan_position(42)
      expect(UserVars.last_seen_caravan['stabled']).to be(false)
    end

    it 'does not count a room whose title says Barn but is not tagged as a stable' do
      stand_in(tags: %w[outdoors], title: ['[Farmlands, Old Barn]'])
      trade.save_caravan_position(42)
      expect(UserVars.last_seen_caravan['stabled']).to be(false)
    end

    it 'records not stabled when Lich does not know the room' do
      allow(Room).to receive(:current).and_return(nil)
      trade.save_caravan_position(42)
      expect(UserVars.last_seen_caravan['stabled']).to be(false)
    end

    it 'records nothing when the caravan is not with you' do
      stand_in(tags: %w[caravan_stable])
      allow(trade).to receive(:caravan_check?).and_return(false)
      trade.save_caravan_position(42)
      expect(UserVars.last_seen_caravan).to be_nil
    end
  end

  describe '#get_caravan_stable' do
    let(:walks) { [] }
    let(:messages) { [] }
    let(:fetched) { 'Haldofurd motions to a stableboy who hurries off to a stall, returning shortly with a cherry-red caravan.' }

    before do
      UserVars.last_seen_caravan = { 'room' => 7878, 'stabled' => true }
      allow(DRCT).to receive(:walk_to) { |room| walks << room }
      # As in a record made before #8274, when horse stables counted: the
      # last-seen room isn't tagged caravan_stable, so it gets a retry.
      allow(trade).to receive(:in_stable?).and_return(false)
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(DRC).to receive(:beep)
    end

    after { UserVars.last_seen_caravan = nil }

    def replies(*lines)
      allow(DRC).to receive(:bput) { |_command, *patterns| model_bput([lines.shift].compact, patterns) }
    end

    it 'fetches the caravan from the stable it was last seen in (unchanged)' do
      replies(fetched)
      trade.get_caravan_stable
      expect(walks).to eq([7878])
    end

    it 'tries the nearest caravan stable, never a horse stable, when the last one does not know you' do
      replies('Please rephrase that command.', fetched)
      trade.get_caravan_stable
      expect(walks).to eq([7878, 'caravan_stable'])
      expect(UserVars.last_seen_caravan['stabled']).to be(false)
    end

    it 'stops after the nearest caravan stable does not know you either' do
      replies('Please rephrase that command.', 'Please rephrase that command.', fetched)
      expect { trade.get_caravan_stable }.to raise_error(SystemExit)
      expect(walks).to eq([7878, 'caravan_stable'])
      expect(messages.last).to include('caravan_stable')
    end

    it 'asks the nearest caravan stable only once when the caravan was not recorded as stabled' do
      UserVars.last_seen_caravan = { 'room' => 7878, 'stabled' => false }
      replies('Please rephrase that command.', fetched)
      expect { trade.get_caravan_stable }.to raise_error(SystemExit)
      expect(walks).to eq(['caravan_stable'])
      expect(DRC).to have_received(:bput).with('RETURN CARAVAN', any_args).once
    end

    it 'asks a last-seen caravan stable only once, since it is also the nearest one' do
      allow(trade).to receive(:in_stable?).and_return(true)
      replies('Please rephrase that command.', fetched)
      expect { trade.get_caravan_stable }.to raise_error(SystemExit)
      expect(walks).to eq([7878])
      expect(DRC).to have_received(:bput).with('RETURN CARAVAN', any_args).once
    end
  end

  # Issue #4201: the container is rummaged and each entry kept only if it is
  # actually a contract. The bug was a substring match (item.include?('contract'))
  # that also matched a "contract case", so the fix matches on the item noun.
  # DRC.list_to_array preserves the leading space on non-first items (real game
  # behaviour), so results are compared after stripping that incidental space.
  describe '#find_contracts' do
    def stub_look(*items)
      sentence = items.join(', ')
      allow(DRC).to receive(:bput).and_return("you see #{sentence}.")
    end

    def contracts_in(container)
      trade.find_contracts(container).map(&:strip)
    end

    it 'keeps a real contract and rejects a contract case in the same container' do
      stub_look('a Trading contract', 'a contract case', 'some silver coins')
      expect(contracts_in('backpack')).to eq(['a Trading contract'])
    end

    it 'rejects a contract case even when it is the only item (the exact #4201 bug)' do
      stub_look('a contract case')
      expect(contracts_in('backpack')).to eq([])
    end

    it 'returns every contract when several are present' do
      stub_look('a Trading contract', 'a Trading contract', 'a contract case')
      expect(contracts_in('backpack')).to eq(['a Trading contract', 'a Trading contract'])
    end

    it 'returns an empty array when no contracts are present' do
      stub_look('a contract case', 'a leather duffel bag', 'some grass')
      expect(contracts_in('backpack')).to eq([])
    end

    it 'does not match a plural "contracts" noun (only a single contract counts)' do
      stub_look('a bundle of contracts', 'a Trading contract')
      expect(contracts_in('backpack')).to eq(['a Trading contract'])
    end

    it 'reopens a closed container and retries before parsing' do
      responses = ['That is closed', 'you see a Trading contract.']
      allow(DRC).to receive(:bput) { responses.shift }
      expect(contracts_in('contract case')).to eq(['a Trading contract'])

      sent = []
      sent << $sent_messages.pop until $sent_messages.empty?
      expect(sent).to include('open my contract case')
    end

    context "when another player's line carries the look reply" do
      let(:real_look) { 'In the leather case you see a Trading contract and a contract case.' }

      def reply_with(lines)
        allow(DRC).to receive(:bput) { |_command, *patterns| model_bput(lines, patterns) }
      end

      it "reads the contracts from the game's own look line (unchanged)" do
        reply_with([real_look])
        expect(contracts_in('case')).to eq(['a Trading contract'])
      end

      it 'ignores ESP, say and whisper lines that say "you see"' do
        reply_with(player_lines('you see nothing in here.') + [real_look])
        expect(contracts_in('case')).to eq(['a Trading contract'])
      end
    end
  end

  # LethFerry is a lead, not a town: no data file has an outpost for it. The
  # old outpost_from_name('LethFerry') was nil under Lich's NilClass patch, so
  # every lead from Leth toward Crossing saved the caravan in room 0.
  describe '#lead_caravan_to? for the Leth ferry' do
    let(:here) { { id: 957 } }

    before do
      trade.instance_variable_set(:@no_lead_towns, [])
      trade.instance_variable_set(:@trading_towns, { 'Leth Deriel' => { 'trader_outpost' => { 'id' => '1960' } } })
      trade.instance_variable_set(:@outside_exits, {})
      allow(Room).to receive(:current) { double('room', id: here[:id], tags: []) }
      allow(trade).to receive(:track_caravan)
      allow(trade).to receive(:caravan_trip_seconds).and_return(0)
      # The caravan arrives once the order goes out.
      allow(trade).to receive(:command_caravan?) { Flags['lead-arrived'] = true }
      allow(trade).to receive(:save_caravan_position)
      allow(trade).to receive(:be_inside_caravan)
      allow(trade).to receive(:pause)
      allow(trade).to receive(:training_cleanup)
      allow(trade).to receive(:lead_training)
      Flags.add('lead-arrived', 'stops and waits')
      Flags.add('lead-failed', 'caravan guide comes to you')
    end

    after do
      Flags.delete('lead-arrived')
      Flags.delete('lead-failed')
    end

    it 'records the caravan at the Leth ferry dock' do
      expect(trade.lead_caravan_to?('LethFerry')).to be(true)
      expect(trade).to have_received(:save_caravan_position).with(1904)
    end

    it 'does not lead again when you are already at the dock' do
      here[:id] = 1904
      expect(trade.lead_caravan_to?('LethFerry')).to be(true)
      expect(trade).not_to have_received(:command_caravan?)
    end

    it "still records a town's own outpost for an ordinary lead (unchanged)" do
      trade.lead_caravan_to?('Leth Deriel')
      expect(trade).to have_received(:save_caravan_position).with(1960)
    end
  end

  describe 'forbidding and restoring caravan transport' do
    let(:rooms) { Hash.new { |all, id| all[id] = OpenStruct.new(id: id, timeto: {}) } }
    let(:thief_only) { ";e (DRStats.guild == 'Thief') ? 0.2 : nil" }

    before { allow(Room).to receive(:[]) { |id| rooms[id.to_i] } }

    it 'puts a StringProc travel time back as it was, not as a number' do
      rooms[2525].timeto['9588'] = thief_only
      trade.forbid_certain_transport
      expect(rooms[2525].timeto).not_to have_key('9588')
      Trade.restore_certain_transport
      expect(rooms[2525].timeto['9588']).to eq(thief_only)
    end

    it 'leaves an edge the map lacks absent after restoring' do
      trade.forbid_certain_transport
      Trade.restore_certain_transport
      expect(rooms[8637].timeto).not_to have_key('8650')
      expect(rooms[6872].timeto).not_to have_key('6872')
    end

    it 'puts back the original time of an edge it only slowed' do
      rooms[3766].timeto['6872'] = 799
      trade.forbid_certain_transport
      expect(rooms[3766].timeto['6872']).to eq(600.0)
      Trade.restore_certain_transport
      expect(rooms[3766].timeto['6872']).to eq(799)
    end

    it "sets the sand barge's time both ways, not on a Muspar'i self-loop" do
      rooms[3766].timeto['6872'] = 799
      rooms[6872].timeto['3766'] = 799
      trade.forbid_certain_transport
      expect(rooms[6872].timeto['3766']).to eq(600.0)
      expect(rooms[6872].timeto).not_to have_key('6872')
      Trade.restore_certain_transport
      expect(rooms[6872].timeto['3766']).to eq(799)
    end

    it 'restores the originals even after forbidding twice' do
      rooms[472].timeto['473'] = 0.2
      trade.forbid_certain_transport
      trade.forbid_certain_transport
      Trade.restore_certain_transport
      expect(rooms[472].timeto['473']).to eq(0.2)
    end

    it "keeps the caravan off skill-gated edges and gives them back their StringProcs" do
      boulder = ";e (DRStats.guild == 'Thief' &&  DRSkill.getmodrank('Athletics') >= 25) ? 0.2 : nil"
      branch = ";e unless DRSkill.getmodrank('Athletics') >= 540 then nil else 0.2 end"
      rooms[1907].timeto['9969'] = boulder
      rooms[9969].timeto['1907'] = boulder
      rooms[19_459].timeto['2245'] = branch
      trade.forbid_certain_transport
      expect([rooms[1907], rooms[9969], rooms[19_459]].map { |room| room.timeto.size }).to eq([0, 0, 0])
      Trade.restore_certain_transport
      expect(rooms[1907].timeto['9969']).to eq(boulder)
      expect(rooms[9969].timeto['1907']).to eq(boulder)
      expect(rooms[19_459].timeto['2245']).to eq(branch)
      expect(rooms[2245].timeto).not_to have_key('19459')
    end

    it 'changes nothing when restoring without forbidding first' do
      rooms[472].timeto['473'] = 0.2
      Trade.restore_certain_transport
      expect(rooms[8637].timeto).to be_empty
      expect(rooms[472].timeto['473']).to eq(0.2)
    end
  end

  # Expired contracts used to stay in the counts the next leg was planned
  # from, so the caravan could set off for a dead contract's town and only
  # drop its crate on arrival.
  describe '#drop_expired_contracts' do
    before do
      trade.instance_variable_set(:@contract_container, 'satchel')
      allow(trade).to receive(:find_crates)
      allow(DRC).to receive(:bput)
      allow(trade).to receive(:mark_towns)
    end

    it 'drops an expired contract and its crate, then counts the contracts again' do
      trade.instance_variable_set(:@held_contracts, [OpenStruct.new(expired: false), OpenStruct.new(expired: true, origin_town: 'Dirge')])
      allow(trade).to receive(:gather_contracts) { trade.instance_variable_set(:@held_contracts, [OpenStruct.new(expired: false)]) }
      trade.drop_expired_contracts
      expect(trade).to have_received(:find_crates).with('Dirge')
      expect(DRC).to have_received(:bput).with('get my second contract from satchel', 'You get')
      expect(trade).to have_received(:mark_towns)
    end

    it 'leaves the counts alone when nothing has expired' do
      trade.instance_variable_set(:@held_contracts, [OpenStruct.new(expired: false)])
      trade.drop_expired_contracts
      expect(trade).not_to have_received(:mark_towns)
      expect(DRC).not_to have_received(:bput)
    end
  end

  # The deadline lines below marked "seen in game" are copied from contracts
  # read in game (our logs, and issue #4180); the units come from
  # Elanthipedia's Elanthian time page.
  describe 'contract deadlines' do
    let(:now) { Time.at(1_000_000) }

    before { allow(Time).to receive(:now) { now } }

    describe '#parse_contract' do
      before do
        trade.instance_variable_set(:@contract_container, 'satchel')
        trade.instance_variable_set(:@town_data, {
          'Crossing'   => { 'trader_outpost' => { 'id' => 1 }, 'shipment_clerk' => { 'id' => 2 }, 'trade_minister' => { 'id' => 3 } },
          'Arthe Dale' => { 'trader_outpost' => { 'id' => 4 }, 'shipment_clerk' => { 'id' => 5 }, 'trade_minister' => { 'id' => 6 } }
        })
        allow(trade).to receive(:fput)
      end

      def deadline_from(line)
        allow(trade).to receive(:get).and_return(
          ' Trading Contract Issued by:  The Crossing',
          ' The guild office at Arthe Dale requires delivery of these goods',
          line,
          'You estimate these goods are currently worth 900 Kronars on delivery.'
        )
        trade.parse_contract('first').deadline
      end

      {
        # Seen in game.
        '  to be delivered within about 4 anlaen.'                  => 4 * 1800,
        '  to be delivered within a bit over 10 anlaen.'            => 10 * 1800,
        '  to be delivered within about 2 andaen.'                  => 2 * 86_400,
        '  to be delivered within about 1 andu.'                    => 86_400,
        '  to be delivered within 1 andu and 8 anlaen.'             => 86_400 + 8 * 1800,
        '  to be delivered within 1 andu and about 3 anlaen.'       => 86_400 + 3 * 1800,
        '  to be delivered within 2 andaen and a bit over 1 anlas.' => 2 * 86_400 + 1800,
        # Units from the Elanthian time page, not yet seen on a contract.
        '  to be delivered within about an hour.'                   => 900,
        '  to be delivered within 1 day.'                           => 21_600,
        '  to be delivered within about 40 roisaen.'                => 40 * 60,
        '  to be delivered within about 3 anlasaen.'                => 3 * 1800,
        '  to be delivered within 2 anlaen and 10 roisaen.'         => 2 * 1800 + 10 * 60
      }.each do |line, seconds|
        it "reads #{line.strip.inspect} as due in #{seconds} seconds" do
          expect(deadline_from(line)).to eq(now + seconds)
        end
      end

      it 'gives no deadline for a unit it does not know' do
        expect(deadline_from('  to be delivered within about 2 fortnights.')).to be_nil
      end

      it 'gives no deadline when any part of a compound deadline has a unit it does not know' do
        expect(deadline_from('  to be delivered within 1 andu and about 2 fortnights.')).to be_nil
      end

      it "ignores another player's speech about a deadline" do
        expect(deadline_from('Mallory says, "to be delivered within about an hour"')).to be_nil
      end
    end

    describe '#urgent_contract' do
      def held(*contracts)
        trade.instance_variable_set(:@held_contracts, contracts)
      end

      def contract(due_in:, presented: true, expired: false, to: 'Dirge')
        OpenStruct.new(presented: presented, expired: expired, destination_town: to, deadline: due_in && now + due_in)
      end

      it 'is the contract due soonest when it is due within the hour' do
        held(contract(due_in: 3000, to: 'Dirge'), contract(due_in: 1200, to: 'Arthe Dale'))
        expect(trade.urgent_contract.destination_town).to eq('Arthe Dale')
      end

      it 'is nil when nothing is due within the hour' do
        held(contract(due_in: 4000))
        expect(trade.urgent_contract).to be_nil
      end

      it 'skips contracts not yet loaded, already expired, or with no readable deadline' do
        held(contract(due_in: 60, presented: false), contract(due_in: 60, expired: true), contract(due_in: nil))
        expect(trade.urgent_contract).to be_nil
      end

      it 'is nil when you chose to let contracts expire' do
        trade.instance_variable_set(:@allow_expire, true)
        held(contract(due_in: 60))
        expect(trade.urgent_contract).to be_nil
      end
    end

    describe '#check_for_emergency_delivery' do
      before do
        trade.instance_variable_set(:@inconvenient_towns, [])
        trade.instance_variable_set(:@inconvenient_contract_threshold, 4)
        trade.instance_variable_set(:@trading_towns, {
          'Dirge'      => { 'trader_outpost' => { 'id' => '7' }, 'contracts_to' => 1, 'contracts_from' => 1, 'contract_threshold' => 2 },
          'Arthe Dale' => { 'trader_outpost' => { 'id' => '4' }, 'contracts_to' => 0, 'contracts_from' => 0, 'contract_threshold' => 2 }
        })
        allow(Room).to receive(:current).and_return(double('room', id: 1))
        allow(trade).to receive(:forbid_certain_transport)
        allow(Trade).to receive(:restore_certain_transport)
        allow(trade).to receive(:echo)
      end

      it 'heads for the town of a nearly due contract' do
        allow(Map).to receive(:dijkstra).and_return([{}, { 7 => 50.0, 4 => 10.0 }])
        trade.instance_variable_set(:@held_contracts, [OpenStruct.new(presented: true, expired: false, destination_town: 'Dirge', deadline: now + 600)])
        trade.check_for_emergency_delivery
        expect(trade.instance_variable_get(:@emergency_delivery_town)).to eq('Dirge')
      end

      it "doesn't chase a nearly due contract the caravan can't reach" do
        allow(Map).to receive(:dijkstra).and_return([{}, { 4 => 10.0 }])
        trade.instance_variable_set(:@held_contracts, [OpenStruct.new(presented: true, expired: false, destination_town: 'Dirge', deadline: now + 600)])
        trade.check_for_emergency_delivery
        expect(trade.instance_variable_get(:@emergency_delivery_town)).to be_nil
      end
    end
  end

  describe 'starting check mode while the caravan travels' do
    let(:echoes) { [] }
    let(:messages) { [] }

    before do
      UserVars.trade_check = { 'room' => 4, 'left_at' => Time.now.to_i, 'trip_seconds' => 600 }
      allow_any_instance_of(Trade).to receive(:parse_args).and_return(OpenStruct.new(check: true))
      allow_any_instance_of(Trade).to receive(:echo) { |_trade, text| echoes << text }
      allow(DRC).to receive(:message) { |text| messages << text }
    end

    after { UserVars.trade_check = nil }

    it 'prints only the travel line, not the banner and version' do
      expect { Trade.new }.to raise_error(SystemExit)
      expect(echoes).to be_empty
      expect(messages).to contain_exactly(a_string_matching(/still on its way to room 4/))
    end
  end

  describe 'check mode' do
    let(:messages) { [] }
    let(:clock) { { now: Time.at(1_000_000) } }

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(Time).to receive(:now) { clock[:now] }
      UserVars.trade_check = nil
    end

    after { UserVars.trade_check = nil }

    def save_trip(room: 2000, left_ago: 60, trip_seconds: 600)
      UserVars.trade_check = { 'room' => room, 'left_at' => clock[:now].to_i - left_ago, 'trip_seconds' => trip_seconds }
    end

    describe '#exit_while_caravan_travels' do
      it 'stops at once, saying how long is left, while the caravan is on its way' do
        save_trip(left_ago: 60, trip_seconds: 600)
        expect { trade.exit_while_caravan_travels }.to raise_error(SystemExit)
        expect(messages).to include(a_string_matching(/room 2000, about 9 more minutes/))
      end

      it 'carries on once the caravan should have arrived' do
        save_trip(left_ago: 700, trip_seconds: 600)
        expect { trade.exit_while_caravan_travels }.not_to raise_error
      end

      it 'carries on when no lead was saved' do
        expect { trade.exit_while_caravan_travels }.not_to raise_error
      end

      it 'stops at once, without searching again, while the caravan is lost' do
        UserVars.trade_check = { 'room' => 2000, 'left_at' => 0, 'trip_seconds' => 600, 'lost' => true }
        expect { trade.exit_while_caravan_travels }.to raise_error(SystemExit)
        expect(messages).to include(a_string_matching(/not where it was leading itself.*;trade reset/))
      end
    end

    describe '#go_to_saved_trip' do
      before do
        allow(trade).to receive(:pause) { |secs| clock[:now] += secs }
        allow(DRCT).to receive(:walk_to)
      end

      it 'walks to the stop of a caravan that should have arrived' do
        save_trip(left_ago: 700, trip_seconds: 600)
        trade.go_to_saved_trip
        expect(trade).not_to have_received(:pause)
        expect(DRCT).to have_received(:walk_to).with(2000)
      end

      it 'waits for an early arrival first outside check mode' do
        save_trip(left_ago: 60, trip_seconds: 600)
        trade.go_to_saved_trip
        expect(trade).to have_received(:pause).with(540)
        expect(DRCT).to have_received(:walk_to).with(2000)
      end

      it 'runs trade_before_scripts in check mode before walking back' do
        save_trip(left_ago: 700, trip_seconds: 600)
        trade.instance_variable_set(:@check_mode, true)
        trade.instance_variable_set(:@settings, OpenStruct.new(trade_before_scripts: ['gosafe']))
        order = []
        allow(DRC).to receive(:wait_for_script_to_complete) { |name, _args| order << name }
        allow(DRCT).to receive(:walk_to) { |room| order << room }
        trade.go_to_saved_trip
        expect(order).to eq(['gosafe', 2000])
      end

      it 'stops without walking while the caravan is lost' do
        UserVars.trade_check = { 'room' => 2000, 'left_at' => 0, 'trip_seconds' => 600, 'lost' => true }
        expect { trade.go_to_saved_trip }.to raise_error(SystemExit)
        expect(DRCT).not_to have_received(:walk_to)
      end
    end

    describe '#leave_caravan_on_lead' do
      before do
        trade.instance_variable_set(:@check_mode, true)
        trade.instance_variable_set(:@closeup, nil)
        trade.instance_variable_set(:@settings, OpenStruct.new)
        trade.instance_variable_set(:@current_caravan_destination, 4)
        trade.instance_variable_set(:@trade_town, 'Crossing')
        trade.instance_variable_set(:@trading_towns, { 'Arthe Dale' => { 'trader_outpost' => { 'id' => '4' } } })
        trade.instance_variable_set(:@town_data, {
          'Crossing'   => { 'trader_outpost' => { 'id' => 1 }, 'shipment_clerk' => { 'id' => 2 }, 'trade_minister' => { 'id' => 3 }, 'deposit' => { 'id' => 9 } },
          'Arthe Dale' => { 'trader_outpost' => { 'id' => 4 }, 'shipment_clerk' => { 'id' => 5 }, 'trade_minister' => { 'id' => 6 } }
        })
        allow(Room).to receive(:current).and_return(double('room', id: 1))
        allow(trade).to receive(:forbid_certain_transport)
        allow(Trade).to receive(:restore_certain_transport)
        allow(trade).to receive(:training_cleanup)
        allow(trade).to receive(:lead_failed_within?).and_return(false)
        # The caravan has already moved off without you.
        allow(trade).to receive(:caravan_present?).and_return(false)
        # 101 rooms to Arthe Dale's outpost: about 400 seconds of caravan lead.
        allow(trade).to receive(:compute_path).with(4).and_return([1] + Array.new(99) { |i| 100 + i } + [4])
        allow(trade).to receive(:time_to_room).with(1, 9).and_return(30.0)
      end

      it "saves the lead and stops when it is the leg's last and worth leaving for" do
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.to raise_error(SystemExit)
        expect(UserVars.trade_check).to eq('room' => 4, 'left_at' => 1_000_000, 'trip_seconds' => 400)
        expect(messages).to include(a_string_matching(/leading itself to Arthe Dale.*about 7 minutes/))
      end

      it 'runs trade_after_scripts before it stops' do
        trade.instance_variable_set(:@settings, OpenStruct.new(trade_after_scripts: ['magzon task once']))
        expect(DRC).to receive(:wait_for_script_to_complete).with('magzon', %w[task once])
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.to raise_error(SystemExit)
      end

      it 'steps away from the caravan, from where the lead started, before the after-scripts run' do
        trade.instance_variable_set(:@settings, OpenStruct.new(trade_after_scripts: ['magzon task once']))
        expect(trade).to receive(:step_away_from_caravan).with(1).ordered
        expect(DRC).to receive(:wait_for_script_to_complete).with('magzon', %w[task once]).ordered
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.to raise_error(SystemExit)
        expect(UserVars.trade_check).to include('room' => 4)
      end

      it 'steps back to where the lead started when the order reply already pulled you on' do
        here = { id: 1 }
        trade.instance_variable_set(:@no_lead_towns, [])
        allow(Room).to receive(:current) { double('room', id: here[:id], tags: []) }
        allow(trade).to receive(:track_caravan)
        allow(trade).to receive(:save_caravan_position)
        # "The caravan moves west." and "You follow your caravan." come with the order's reply.
        allow(trade).to receive(:command_caravan?) do
          here[:id] = 100
          true
        end
        allow(trade).to receive(:compute_path).with(4).and_return(Array.new(100) { |i| 100 + i } + [4])
        allow(trade).to receive(:time_to_room).with(100, 9).and_return(30.0)
        expect(trade).to receive(:step_away_from_caravan).with(1)
        expect { trade.lead_caravan_to?('Arthe Dale') }.to raise_error(SystemExit)
      end

      it 'stays by the caravan when it rides along' do
        allow(trade).to receive(:lead_failed_within?).with(Trade::LEAD_FAIL_WATCH).and_return(true)
        expect(trade).not_to receive(:step_away_from_caravan)
        trade.leave_caravan_on_lead('Arthe Dale')
      end

      it 'rides along outside check mode (unchanged)' do
        trade.instance_variable_set(:@check_mode, nil)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'rides along while a contract is nearly due' do
        allow(trade).to receive(:urgent_contract).and_return(OpenStruct.new(destination_town: 'Arthe Dale'))
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'rides along when the guide gives up on the lead at once' do
        allow(trade).to receive(:lead_failed_within?).with(Trade::LEAD_FAIL_WATCH).and_return(true)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it "measures the way home to the trade town's outpost when it has no bank" do
        trade.instance_variable_set(:@trade_town, 'Arthe Dale')
        allow(trade).to receive(:time_to_room).with(1, 4).and_return(30.0)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.to raise_error(SystemExit)
      end

      it 'rides along on a hop part-way to the outpost' do
        trade.instance_variable_set(:@current_caravan_destination, 1)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'rides along when the lead is quicker than getting back to train' do
        allow(trade).to receive(:time_to_room).with(1, 9).and_return(500.0)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'rides along when the lead is quicker than walking to train and back again' do
        allow(trade).to receive(:time_to_room).with(1, 9).and_return(250.0)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'leaves on a lead exactly as long as the walk there and back' do
        allow(trade).to receive(:time_to_room).with(1, 9).and_return(200.0)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.to raise_error(SystemExit)
      end

      it 'rides along on a lead shorter than CHECK_MIN_LEAD, however close home is' do
        # 51 rooms: about 200 seconds of caravan lead.
        allow(trade).to receive(:compute_path).with(4).and_return([1] + Array.new(49) { |i| 100 + i } + [4])
        allow(trade).to receive(:time_to_room).with(1, 9).and_return(2.6)
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end

      it 'rides along when the caravan has no way there' do
        allow(trade).to receive(:compute_path).with(4).and_return([4])
        expect { trade.leave_caravan_on_lead('Arthe Dale') }.not_to raise_error
        expect(UserVars.trade_check).to be_nil
      end
    end

    describe '#step_away_from_caravan' do
      # The caravan sets off from the outpost (room 1) and, while you stand in
      # its room, pulls you along one room per move.
      let(:world) { { player: 1, caravan: 1, moves_at: 1_000_004 } }

      before do
        allow(trade).to receive(:current_room_id) { world[:player] }
        allow(trade).to receive(:caravan_present?) { world[:caravan] == world[:player] }
        allow(trade).to receive(:pause) do |secs|
          clock[:now] += secs
          next unless world[:moves_at] && clock[:now].to_f >= world[:moves_at]

          world[:player] += 1 if world[:caravan] == world[:player]
          world[:caravan] += 1
          world[:moves_at] += 4
        end
        allow(DRCT).to receive(:walk_to) { |room| world[:player] = room }
      end

      it 'walks back to where the lead started once the caravan pulls you along' do
        expect(DRCT).to receive(:walk_to).with(1)
        trade.step_away_from_caravan(1)
        expect(world[:player]).to eq(1)
        expect(world[:caravan]).not_to eq(1)
        expect(messages).to be_empty
      end

      it 'stays put when the caravan leaves without you' do
        world[:player] = 1
        world[:caravan] = 2
        expect(DRCT).not_to receive(:walk_to)
        trade.step_away_from_caravan(1)
        expect(messages).to be_empty
      end

      it 'says so when the caravan has not set off within CARAVAN_DEPART_WAIT' do
        world[:moves_at] = nil
        expect(DRCT).not_to receive(:walk_to)
        trade.step_away_from_caravan(1)
        expect(clock[:now].to_f).to be >= 1_000_000 + Trade::CARAVAN_DEPART_WAIT
        expect(messages).to include(a_string_matching(/hasn't set off yet/))
      end

      it 'waits out a room Lich cannot place after the pull, then walks back' do
        unplaced = { left: 3 }
        allow(trade).to receive(:current_room_id) do
          next world[:player] if world[:player] == 1 || unplaced[:left].zero?

          unplaced[:left] -= 1
          nil
        end
        # As in Lich, a walk from a room it can't place fails (walk_to_unresolved_failure).
        allow(DRCT).to receive(:walk_to) do |room|
          next false if unplaced[:left].positive?

          world[:player] = room
          true
        end
        expect(DRCT).to receive(:walk_to).with(1)
        trade.step_away_from_caravan(1)
        expect(world[:player]).to eq(1)
        expect(messages).to be_empty
      end

      it 'says so when the room stays unplaceable for CARAVAN_DEPART_WAIT' do
        allow(trade).to receive(:current_room_id) { world[:player] == 1 ? 1 : nil }
        expect(DRCT).not_to receive(:walk_to)
        trade.step_away_from_caravan(1)
        expect(messages).to include(a_string_matching(/Couldn't walk back from your caravan/))
      end

      it 'says so when the walk back fails' do
        allow(DRCT).to receive(:walk_to).and_return(false)
        trade.step_away_from_caravan(1)
        expect(messages).to include(a_string_matching(/Couldn't walk back from your caravan/))
      end

      it 'does nothing from an unknown room' do
        expect(trade).not_to receive(:pause)
        expect(DRCT).not_to receive(:walk_to)
        trade.step_away_from_caravan(nil)
      end
    end

    describe '#lead_failed_within?' do
      before do
        Flags.add('lead-failed', 'caravan guide comes to you')
        allow(trade).to receive(:pause) { |secs| clock[:now] += secs }
      end

      after { Flags.delete('lead-failed') }

      it 'is true once the guide gives up within the window' do
        allow(trade).to receive(:pause) do |secs|
          clock[:now] += secs
          Flags['lead-failed'] = true if clock[:now] - Time.at(1_000_000) >= 2
        end
        expect(trade.lead_failed_within?(5)).to be(true)
      end

      it 'is false when the window passes quietly' do
        expect(trade.lead_failed_within?(5)).to be(false)
        expect(clock[:now] - Time.at(1_000_000)).to be >= 5
      end
    end

    describe '#resume_at_caravan' do
      let(:steps) { [] }

      before do
        trade.instance_variable_set(:@trading_towns, {
          'Crossing'   => { 'trader_outpost' => { 'id' => '2000' } },
          'Arthe Dale' => { 'trader_outpost' => { 'id' => '4' } },
          'Dirge'      => { 'trader_outpost' => { 'id' => '7' } }
        })
        allow(DRCT).to receive(:sort_destinations) { |rooms| rooms.sort }
        allow(trade).to receive(:pause) { |secs| clock[:now] += secs }
        allow(DRCT).to receive(:walk_to) { |room| steps << [:walk_to, room] }
        %i[track_caravan speed_up_caravan mark_towns dump_expired deliver_contract pay_dues close_out].each do |step|
          allow(trade).to receive(step) { steps << step }
        end
      end

      it 'forgets the lead and finishes the arrival before the loop' do
        save_trip(left_ago: 700, trip_seconds: 600)
        allow(trade).to receive(:recall_caravan?).and_return(true)
        trade.resume_at_caravan
        expect(steps).to eq(%i[track_caravan speed_up_caravan mark_towns dump_expired deliver_contract pay_dues])
        expect(UserVars.trade_check).to be_nil
      end

      it 'waits for a caravan running late' do
        save_trip(left_ago: 600, trip_seconds: 600)
        answers = [false, false, true]
        allow(trade).to receive(:recall_caravan?) { answers.shift }
        trade.resume_at_caravan
        expect(steps).to include(:deliver_contract)
      end

      it 'marks the lead lost and stops when the caravan never shows up' do
        save_trip(left_ago: 600, trip_seconds: 600)
        allow(trade).to receive(:recall_caravan?).and_return(false)
        expect { trade.resume_at_caravan }.to raise_error(SystemExit)
        expect(messages).to include(a_string_matching(/not where it was leading itself \(room 2000\).*;trade reset/))
        expect(steps.select { |step| step.is_a?(Array) }.last(3)).to eq([[:walk_to, 4], [:walk_to, 7], [:walk_to, 2000]])
        expect(UserVars.trade_check).to include('room' => 2000, 'lost' => true)
        expect(clock[:now].to_i).to be >= 1_000_000 + Trade::CARAVAN_LATE_GRACE
      end

      it 'checks the stop again after the search, for a caravan that was only running late' do
        save_trip(left_ago: 600, trip_seconds: 600)
        allow(trade).to receive(:recall_caravan?) { steps.last == [:walk_to, 2000] && steps.include?([:walk_to, 7]) }
        trade.resume_at_caravan
        expect(steps.select { |step| step.is_a?(Array) }.last(3)).to eq([[:walk_to, 4], [:walk_to, 7], [:walk_to, 2000]])
        expect(steps).to include(:deliver_contract)
        expect(UserVars.trade_check).to be_nil
      end

      it 'looks for a caravan that missed its stop at the other outposts, nearest first' do
        save_trip(left_ago: 600, trip_seconds: 600)
        allow(trade).to receive(:recall_caravan?) { steps.last == [:walk_to, 7] }
        trade.resume_at_caravan
        expect(steps.take(2)).to eq([[:walk_to, 4], [:walk_to, 7]])
        expect(steps).to include(:deliver_contract)
        expect(UserVars.trade_check).to be_nil
      end

      it 'stables at once when closing up with expire' do
        save_trip(left_ago: 700, trip_seconds: 600)
        allow(trade).to receive(:recall_caravan?).and_return(true)
        trade.instance_variable_set(:@closeup, true)
        trade.instance_variable_set(:@allow_expire, true)
        trade.resume_at_caravan
        expect(steps.last).to eq(:close_out)
      end
    end

    describe '#top_up_grass' do
      before do
        trade.instance_variable_set(:@no_forage_rooms, ['Crossing'])
        allow(trade).to receive(:be_outside_caravan)
        allow(DRC).to receive(:bput).and_return('You put')
      end

      def bag_holds(count)
        allow(trade).to receive(:count_grass) { trade.instance_variable_set(:@current_grass_count, count) }
      end

      it 'counts the bag, then forages until it holds 70' do
        bag_holds(60)
        allow(XMLData).to receive(:room_title).and_return('[Arthe Dale, Trader Outpost]')
        allow(trade).to receive(:forage?).and_return(true)
        trade.top_up_grass
        expect(trade).to have_received(:forage?).twice
        expect(trade.instance_variable_get(:@current_grass_count)).to eq(72)
      end

      it 'gives up after five forages in a row find nothing, and warns when the bag is nearly empty' do
        bag_holds(4)
        allow(XMLData).to receive(:room_title).and_return('[Arthe Dale, Trader Outpost]')
        allow(trade).to receive(:forage?).and_return(false)
        trade.top_up_grass
        expect(trade).to have_received(:forage?).exactly(5).times
        expect(messages).to include(a_string_matching(/down to 4 grass/))
      end

      it 'does not forage where foraging is futile' do
        bag_holds(50)
        allow(XMLData).to receive(:room_title).and_return('[The Crossing, Trader Outpost]')
        expect(trade).not_to receive(:forage?)
        trade.top_up_grass
        expect(messages).to be_empty
      end
    end

    describe '#run_scripts' do
      it 'runs each entry in order with its arguments' do
        calls = []
        allow(DRC).to receive(:wait_for_script_to_complete) { |name, args| calls << [name, args] }
        trade.run_scripts(['gosafe', 'magzon task once'])
        expect(calls).to eq([['gosafe', []], ['magzon', %w[task once]]])
      end

      it 'does nothing for an unset list' do
        expect(DRC).not_to receive(:wait_for_script_to_complete)
        trade.run_scripts(nil)
      end
    end

    it 'reset forgets the saved lead' do
      save_trip
      expect { trade.reset_caravan_state }.to raise_error(SystemExit)
      expect(UserVars.trade_check).to be_nil
    end

    it 'runs town errands only in your trade town' do
      trade.instance_variable_set(:@check_mode, true)
      trade.instance_variable_set(:@trade_town, 'Crossing')
      trade.instance_variable_set(:@caravan_training_skills, {})
      allow(Room).to receive(:current).and_return(double('room', id: 4))
      allow(trade).to receive(:find_closest_id).with('trader_outpost').and_return(4)
      allow(trade).to receive(:time_to_room).and_return(0.0)
      allow(trade).to receive(:closest_town).and_return('Arthe Dale')
      expect(trade).not_to receive(:turn_in_items)
      trade.town_business
    end

    it 'leaves health to your training loop' do
      trade.instance_variable_set(:@check_mode, true)
      expect(DRC).not_to receive(:wait_for_script_to_complete)
      trade.check_wounds
    end
  end

  describe 'closing up with expire' do
    describe '#start_up' do
      before do
        trade.instance_variable_set(:@trade_town, 'Crossing')
        trade.instance_variable_set(:@caravan_coins_on_hand, 0)
        allow(DRCM).to receive(:wealth).and_return(100)
        allow(trade).to receive(:caravan_exists?).and_return(true)
        allow(trade).to receive(:track_caravan)
        allow(trade).to receive(:speed_up_caravan)
        allow(trade).to receive(:close_out) { raise SystemExit }
        allow(trade).to receive(:holding_contracts?).and_return(true)
      end

      it 'stables the caravan before looking at contracts or leading anywhere' do
        trade.instance_variable_set(:@closeup, true)
        trade.instance_variable_set(:@allow_expire, true)
        expect(trade).not_to receive(:mark_towns)
        expect { trade.start_up }.to raise_error(SystemExit)
        expect(trade).to have_received(:close_out)
      end

      it 'carries on to the contracts when closing up without expire (unchanged)' do
        trade.instance_variable_set(:@closeup, true)
        allow(trade).to receive(:mark_towns) { raise 'reached the contracts' }
        expect { trade.start_up }.to raise_error('reached the contracts')
        expect(trade).not_to have_received(:close_out)
      end
    end

    describe '#validate_requirements' do
      before do
        trade.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing', storage_containers: [], have_climbing_rope: true))
        trade.instance_variable_set(:@trading_towns, { 'Crossing' => {} })
        trade.instance_variable_set(:@trade_town, 'Crossing')
        trade.instance_variable_set(:@caravan_training_skills, {})
        trade.instance_variable_set(:@allow_expire, true)
        allow(XMLData).to receive(:room_title).and_return('[Crossing, Trader Outpost]')
        allow(DRCI).to receive(:exists?).and_return(true)
      end

      it 'stops when closing up with expire without stables' do
        trade.instance_variable_set(:@closeup, true)
        trade.instance_variable_set(:@use_stable, false)
        expect { trade.validate_requirements(OpenStruct.new) }.to raise_error(SystemExit)
      end

      it 'allows check mode with expire without stables, since it only turns off emergency runs' do
        trade.instance_variable_set(:@check_mode, true)
        trade.instance_variable_set(:@province, 'Zoluren')
        trade.instance_variable_set(:@use_stable, false)
        expect { trade.validate_requirements(OpenStruct.new) }.not_to raise_error
      end

      it 'allows expire with stables' do
        trade.instance_variable_set(:@use_stable, true)
        expect { trade.validate_requirements(OpenStruct.new) }.not_to raise_error
      end
    end
  end

  describe '#reset_caravan_state' do
    it 'forgets where the caravan was left, says what to do next, and stops' do
      UserVars.last_seen_caravan = { 'room' => 1234, 'stabled' => true }
      allow(DRC).to receive(:message)
      expect { trade.reset_caravan_state }.to raise_error(SystemExit)
      expect(UserVars.last_seen_caravan).to be_nil
      expect(DRC).to have_received(:message).with(/Walk to your caravan/)
    end
  end

  describe 'trade_town' do
    describe '#trade_town_from' do
      it 'uses trade_town first' do
        settings = OpenStruct.new(trade_town: 'Shard', fang_cove_override_town: 'Crossing', hometown: 'Fang Cove')
        expect(trade.trade_town_from(settings)).to eq('Shard')
      end

      it 'uses fang_cove_override_town for a Fang Cove hometown' do
        settings = OpenStruct.new(fang_cove_override_town: 'Crossing', hometown: 'Fang Cove')
        expect(trade.trade_town_from(settings)).to eq('Crossing')
      end

      it 'keeps a real hometown even when fang_cove_override_town is set for other scripts' do
        settings = OpenStruct.new(fang_cove_override_town: 'Crossing', hometown: 'Shard')
        expect(trade.trade_town_from(settings)).to eq('Shard')
      end

      it 'falls back to hometown (unchanged)' do
        expect(trade.trade_town_from(OpenStruct.new(hometown: 'Crossing'))).to eq('Crossing')
      end
    end

    describe '#validate_requirements' do
      before do
        trade.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing', storage_containers: [], have_climbing_rope: true))
        trade.instance_variable_set(:@trading_towns, { 'Shard' => {}, 'Steelclaw Clan' => {} })
        trade.instance_variable_set(:@caravan_training_skills, {})
        allow(XMLData).to receive(:room_title).and_return('[Shard, Trader Outpost]')
        allow(DRCI).to receive(:exists?).and_return(true)
      end

      it 'accepts a trade_town in the province even when hometown is not' do
        trade.instance_variable_set(:@trade_town, 'Shard')
        expect { trade.validate_requirements(OpenStruct.new) }.not_to raise_error
      end

      it 'stops when the trade town is outside the province' do
        trade.instance_variable_set(:@trade_town, 'Crossing')
        expect { trade.validate_requirements(OpenStruct.new) }.to raise_error(SystemExit)
      end
    end

    it 'fetches coins from the trade town, not the hometown' do
      settings = OpenStruct.new(hometown: 'Crossing')
      trade.instance_variable_set(:@settings, settings)
      trade.instance_variable_set(:@trade_town, 'Shard')
      allow(trade).to receive(:count_materials).and_return(0)
      allow(trade).to receive(:get_item)
      allow(trade).to receive(:stow_item)
      allow(DRCT).to receive(:walk_to)
      allow(DRCT).to receive(:order_item)
      allow(DRCI).to receive(:exists?).and_return(false)
      allow(DRCI).to receive(:dispose_trash)
      expect(DRCM).to receive(:ensure_copper_on_hand).with(1000, settings, 'Shard')
      trade.check_pins({ 'tool-room' => 99 })
    end
  end

  describe '#validate_requirements and the climbing rope' do
    def validate_with(have_climbing_rope:)
      trade.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing', storage_containers: [], have_climbing_rope: have_climbing_rope))
      trade.instance_variable_set(:@trading_towns, { 'Crossing' => {} })
      trade.instance_variable_set(:@trade_town, 'Crossing')
      trade.instance_variable_set(:@caravan_training_skills, { 'Athletics' => 60, 'Appraisal' => 60 })
      trade.instance_variable_set(:@lead_training_skills, { 'Athletics' => 60, 'Appraisal' => 60 })
      trade.instance_variable_set(:@walk_training_skills, { 'Appraisal' => 60 })
      allow(XMLData).to receive(:room_title).and_return('[Crossing, Trader Outpost]')
      allow(DRCI).to receive(:exists?).and_return(true)
      trade.validate_requirements(OpenStruct.new)
    end

    it 'drops Athletics from every training list without a climbing rope' do
      validate_with(have_climbing_rope: false)
      expect(trade.instance_variable_get(:@lead_training_skills).keys).to eq(['Appraisal'])
      expect(trade.instance_variable_get(:@caravan_training_skills).keys).to eq(['Appraisal'])
    end

    it 'keeps Athletics with a climbing rope' do
      validate_with(have_climbing_rope: true)
      expect(trade.instance_variable_get(:@lead_training_skills)).to include('Athletics')
    end
  end

  describe '#forage_grass' do
    before do
      trade.instance_variable_set(:@training_token, nil)
      trade.instance_variable_set(:@no_forage_rooms, [])
      trade.instance_variable_set(:@cooldown_timers, {})
      allow(XMLData).to receive(:room_title).and_return('[Northern Trade Road]')
      allow(trade).to receive(:be_outside_caravan)
      allow(trade).to receive(:forage?).and_return(false)
    end

    it 'leaves the road alone while the feedbag holds more than 30 grass' do
      trade.instance_variable_set(:@current_grass_count, 31)
      trade.forage_grass
      expect(trade).not_to have_received(:forage?)
    end

    it 'forages once the feedbag is down to 30 grass' do
      trade.instance_variable_set(:@current_grass_count, 30)
      trade.forage_grass
      expect(trade).to have_received(:forage?).with('grass')
    end
  end

  describe 'magic training while the caravan leads you' do
    it 'keeps only Forging off the lead training list' do
      expect(Trade::NOT_TRAINED_WHILE_LEADING).to eq(%w[Forging])
    end

    it 'casts from lead_training when a magic skill is picked' do
      trade.instance_variable_set(:@lead_training_skills, { 'Augmentation' => 60 })
      trade.instance_variable_set(:@training_token, 'Augmentation')
      %i[check_training_token forage_grass attunement_routine locksmithing_routine outdoorsmanship_routine
         performance_routine appraisal_routine first_aid_routine athletics_routine outfitting_routine
         engineering_routine].each { |routine| allow(trade).to receive(routine) }
      expect(trade).to receive(:magic_routine)
      trade.lead_training
    end
  end

  # find_contracts numbers the contracts in the contract container, and
  # parse_contract reads them by that number, so both must look in the same
  # place. A contract carried anywhere else used to be read in its place.
  describe 'contracts are read from the contract container only' do
    before do
      trade.instance_variable_set(:@contract_container, 'satchel')
      trade.instance_variable_set(:@town_data, {
        'Crossing'   => { 'trader_outpost' => { 'id' => 1 }, 'shipment_clerk' => { 'id' => 2 }, 'trade_minister' => { 'id' => 3 } },
        'Arthe Dale' => { 'trader_outpost' => { 'id' => 4 }, 'shipment_clerk' => { 'id' => 5 }, 'trade_minister' => { 'id' => 6 } }
      })
    end

    describe '#parse_contract' do
      it 'reads the numbered contract in the contract container' do
        sent = []
        allow(trade).to receive(:fput) { |command| sent << command }
        allow(trade).to receive(:get).and_return(
          ' Trading Contract Issued by:  The Crossing',
          ' The guild office at Arthe Dale requires delivery of these goods.',
          'You estimate these goods are currently worth 900 Kronars on delivery.'
        )
        contract = trade.parse_contract('second')
        expect(sent).to eq(['read my second contract in my satchel'])
        expect(contract.origin_town).to eq('Crossing')
        expect(contract.destination_town).to eq('Arthe Dale')
      end
    end

    describe '#holding_contracts?' do
      it 'is true when the contract container holds a contract' do
        allow(trade).to receive(:find_contracts).with('satchel').and_return(['a Trading contract'])
        expect(trade.holding_contracts?).to be(true)
      end

      it 'is false when the contract container holds none' do
        allow(trade).to receive(:find_contracts).with('satchel').and_return([])
        expect(trade.holding_contracts?).to be(false)
      end
    end
  end

  # Read in game on one trip. The first contract's goods were never loaded,
  # and its "has yet to be presented" line comes before the estimate, where
  # parse_contract stops reading.
  describe '#parse_contract' do
    let(:separator) { '~' * 62 }

    before do
      trade.instance_variable_set(:@contract_container, 'toolbelt')
      trade.instance_variable_set(:@town_data, {
        'Stone Clan'  => { 'trader_outpost' => { 'id' => 1 }, 'shipment_clerk' => { 'id' => 2 }, 'trade_minister' => { 'id' => 3 } },
        'Leth Deriel' => { 'trader_outpost' => { 'id' => 4 }, 'shipment_clerk' => { 'id' => 5 }, 'trade_minister' => { 'id' => 6 } },
        'Dirge'       => { 'trader_outpost' => { 'id' => 7 }, 'shipment_clerk' => { 'id' => 8 }, 'trade_minister' => { 'id' => 9 } },
        'Arthe Dale'  => { 'trader_outpost' => { 'id' => 10 }, 'shipment_clerk' => { 'id' => 11 }, 'trade_minister' => { 'id' => 12 } }
      })
      allow(trade).to receive(:fput)
    end

    it 'reads a contract whose goods were never loaded as not presented' do
      allow(trade).to receive(:get).and_return(
        separator,
        ' Trading Contract Issued by:  Stone Clan',
        ' The guild office at Leth Deriel requires 23 crates of grappling hooks,',
        ' to be delivered within about 4 anlaen.',
        ' The bearer of the goods and this contract will receive,',
        ' upon safe and timely delivery of the merchandise, a payment',
        ' in the form of the local currency.',
        ' This contract has yet to be presented to the Stone Clan guild',
        ' clerk.',
        separator,
        'You estimate these goods are currently worth 33281 Kronars on delivery.'
      )
      contract = trade.parse_contract('first')
      expect(contract.presented).to be(false)
      expect([contract.origin_town, contract.destination_town, contract.payment]).to eq(['Stone Clan', 'Leth Deriel', '33281'])
    end

    it 'reads a loaded contract as presented' do
      allow(trade).to receive(:get).and_return(
        separator,
        ' Trading Contract Issued by:  Dirge',
        ' The guild office at Arthe Dale requires 45 crates of braziers,',
        ' to be delivered within about 11 anlaen.',
        ' The bearer of the goods and this contract will receive,',
        ' upon safe and timely delivery of the merchandise, a payment',
        ' in the form of the local currency.',
        separator,
        'You estimate these goods are currently worth 28890 Kronars on delivery.'
      )
      contract = trade.parse_contract('second')
      expect(contract.presented).to be(true)
      expect([contract.origin_town, contract.destination_town, contract.payment]).to eq(['Dirge', 'Arthe Dale', '28890'])
    end
  end

  describe '#feed_caravan' do
    let(:messages) { [] }
    let(:looks) { [] }
    let(:three_grass) { 'In the feedbag you see some grass, some grass and some grass.' }

    before do
      trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'ox-drawn', noun: 'caravan'))
      trade.instance_variable_set(:@equipment_manager, double('equipment manager', empty_hands: nil))
      trade.instance_variable_set(:@worn_feedbag, true)
      trade.instance_variable_set(:@current_grass_count, 40)
      allow(DRC).to receive(:message) { |text| messages << text }
    end

    def give_reply(line, look: three_grass)
      allow(DRC).to receive(:bput) do |command, *patterns|
        case command
        when 'remove my feedbag'  then 'You remove'
        when /^give /             then model_bput([line], patterns)
        when 'look in my feedbag' then looks << command && model_bput([look], patterns)
        else ''
        end
      end
    end

    def grass
      trade.instance_variable_get(:@current_grass_count)
    end

    it 'counts the bag after the driver feeds, since a feeding eats one to five grass' do
      give_reply('The driver takes the feedbag from you and feeds the oxen.')
      trade.feed_caravan
      expect(grass).to eq(3)
      expect(looks.length).to eq(1)
    end

    it 'counts the bag after the animals eat from it' do
      give_reply('The ox sticks its nose into your feedbag and munches away happily.')
      trade.feed_caravan
      expect(grass).to eq(3)
    end

    it 'counts the bag even when the animals are not hungry' do
      give_reply('The ox sniffs disinterestedly at your canvas feedbag.')
      trade.feed_caravan
      expect(grass).to eq(3)
    end

    it 'says so, and counts zero, when the driver finds the feedbag empty' do
      give_reply('The driver takes a look into the feedbag and shakes his head.', look: 'There is nothing in there.')
      trade.feed_caravan
      expect(grass).to eq(0)
      expect(messages).to include(a_string_matching(/out of grass/))
    end

    it "ignores another player's speech about an empty feedbag" do
      give_reply(player_lines('The driver takes a look into the feedbag and shakes his head').first)
      trade.feed_caravan
      expect(grass).to eq(3)
      expect(messages).to be_empty
    end

    it 'leaves the counting to top_up_grass in check mode, so the bag is looked at once' do
      trade.instance_variable_set(:@check_mode, true)
      give_reply('The driver takes the feedbag from you and feeds the oxen.')
      expect(trade).to receive(:top_up_grass)
      expect(trade).not_to receive(:count_grass)
      trade.feed_caravan
    end
  end

  describe '#count_grass' do
    let(:real_look) { 'In the feedbag you see some grass, some grass and some grass.' }

    def reply_with(lines)
      allow(DRC).to receive(:bput) { |_command, *patterns| model_bput(lines, patterns) }
    end

    it "counts the grass from the game's own look line (unchanged)" do
      reply_with([real_look])
      trade.count_grass
      expect(trade.instance_variable_get(:@current_grass_count)).to eq(3)
    end

    it 'ignores ESP, say and whisper lines that say "you see"' do
      reply_with(player_lines('you see me hungry.') + [real_look])
      trade.count_grass
      expect(trade.instance_variable_get(:@current_grass_count)).to eq(3)
    end

    it 'counts zero in an empty feedbag' do
      reply_with(['There is nothing in there.'])
      trade.count_grass
      expect(trade.instance_variable_get(:@current_grass_count)).to eq(0)
    end

    it "opens the feedbag and looks again on \"While it's closed\"" do
      replies = ["While it's closed, you can't see inside.", real_look]
      allow(DRC).to receive(:bput) { |_command, *patterns| model_bput([replies.shift], patterns) }
      expect(trade).to receive(:fput).with('open my feedbag')
      trade.count_grass
      expect(trade.instance_variable_get(:@current_grass_count)).to eq(3)
    end

    it "does not stop the script on another player's \"I could not find\"" do
      reply_with(player_lines('I could not find my horse') + [real_look])
      expect { trade.count_grass }.not_to raise_error
      expect(trade.instance_variable_get(:@current_grass_count)).to eq(3)
    end
  end

  describe '#recall_caravan?' do
    # The game's replies when the caravan isn't in your room, as seen in our
    # logs. "located in..." is followed by the caravan's room title and
    # description, and came once with a trailing carriage return.
    let(:located) { 'You recall that your cherry-red caravan should be located in...' }
    let(:nearby) { 'You seem to recall your cherry-red caravan should be somewhere to the west.' }
    let(:here) { 'You seem to recall that you left your cherry-red caravan right behind you.' }

    before do
      trade.instance_variable_set(:@caravan, OpenStruct.new)
      trade.instance_variable_set(:@last_seen_caravan, [])
      allow(trade).to receive(:debugging?).and_return(false)
      allow(Room).to receive(:current).and_return(double('room', id: 7))
    end

    def replies(*lines)
      allow(DRC).to receive(:bput) { |_command, *patterns| model_bput([lines.shift], patterns) }
    end

    def caravan
      trade.instance_variable_get(:@caravan).to_h
    end

    it 'learns the caravan from "should be located in..."' do
      replies(located)
      expect(trade.recall_caravan?).to be(false)
      expect(caravan).to eq(adjective: 'cherry-red', noun: 'caravan')
    end

    it 'learns the caravan from "should be located in..." ending in a carriage return' do
      replies("#{located}\r")
      expect(trade.recall_caravan?).to be(false)
      expect(caravan).to eq(adjective: 'cherry-red', noun: 'caravan')
    end

    it 'learns the caravan from "should be somewhere to the <direction>"' do
      replies(nearby)
      expect(trade.recall_caravan?).to be(false)
      expect(caravan).to eq(adjective: 'cherry-red', noun: 'caravan')
    end

    it 'keeps the right noun when the caravan arrives after "located in..."' do
      replies(located, here)
      trade.recall_caravan?
      expect(trade.recall_caravan?).to be(true)
      expect(caravan).to eq(adjective: 'cherry-red', noun: 'caravan')
    end

    it 'learns nothing from a reply without "should"' do
      replies('You recall that your cherry-red caravan is to the west.')
      expect(trade.recall_caravan?).to be(false)
      expect(caravan).to eq({})
    end
  end

  describe '#track_caravan' do
    let(:clock) { { now: Time.at(1_000_000) } }
    let(:messages) { [] }

    before do
      allow(Time).to receive(:now) { clock[:now] }
      allow(trade).to receive(:pause) { |secs| clock[:now] += secs }
      allow(trade).to receive(:echo)
      allow(trade).to receive(:caravan_exists?).and_return(true)
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(Flags).to receive(:reset)
    end

    it 'stops the script once the caravan has been missing for CARAVAN_FIND_WAIT' do
      checks = 0
      allow(trade).to receive(:caravan_check?) { checks += 1; false }
      expect { trade.track_caravan }.to raise_error(SystemExit)
      expect(clock[:now] - Time.at(1_000_000)).to be > Trade::CARAVAN_FIND_WAIT
      expect(messages.last).to include("Your caravan still isn't here")
      expect(checks).to be > 2
    end

    context 'in check mode' do
      before do
        trade.instance_variable_set(:@check_mode, true)
        allow(trade).to receive(:caravan_check?).and_return(false)
        allow(trade).to receive(:current_room_id).and_return(1904)
        UserVars.trade_check = nil
      end

      after { UserVars.trade_check = nil }

      it 'marks the caravan lost and says to reset' do
        expect { trade.track_caravan }.to raise_error(SystemExit)
        expect(UserVars.trade_check).to eq('room' => 1904, 'lost' => true, 'missing' => true)
        expect(messages.last).to include(';trade reset')
      end

      it 'makes the next check run stop at once, before any game command' do
        expect { trade.track_caravan }.to raise_error(SystemExit)
        messages.clear
        expect(DRC).not_to receive(:bput)
        expect { trade.exit_while_caravan_travels }.to raise_error(SystemExit)
        expect(messages).to eq(['Your caravan was not with you (room 1904). Find it, then run ;trade reset and start trade with the caravan.'])
      end

      it 'remembers an unplaced room as unknown' do
        allow(trade).to receive(:current_room_id).and_return(nil)
        expect { trade.track_caravan }.to raise_error(SystemExit)
        expect(trade.saved_trip).to include('room' => 'unknown', 'lost' => true)
      end
    end

    it 'remembers nothing outside check mode' do
      UserVars.trade_check = nil
      allow(trade).to receive(:caravan_check?).and_return(false)
      expect { trade.track_caravan }.to raise_error(SystemExit)
      expect(UserVars.trade_check).to be_nil
      expect(messages.last).not_to include(';trade reset')
    end

    it 'carries on when the caravan turns up during the wait' do
      found_at = Time.at(1_000_000) + 60
      allow(trade).to receive(:caravan_check?) { clock[:now] >= found_at }
      expect { trade.track_caravan }.not_to raise_error
      expect(messages).to be_empty
      expect(clock[:now]).to be < Time.at(1_000_000) + Trade::CARAVAN_FIND_WAIT
    end

    it 'looks once more before giving up, so a caravan arriving on the last tick is found' do
      # find_timer starts after the first 2 s pause; true only on the check
      # made after CARAVAN_FIND_WAIT has run out.
      allow(trade).to receive(:caravan_check?) { clock[:now] - Time.at(1_000_000) > Trade::CARAVAN_FIND_WAIT + 2 }
      expect { trade.track_caravan }.not_to raise_error
      expect(messages).to be_empty
    end

    it 'does not wait when the caravan is already here (unchanged)' do
      allow(trade).to receive(:caravan_check?).and_return(true)
      expect(trade).not_to receive(:pause)
      trade.track_caravan
    end
  end

  describe '#lead_caravan_to? when the guide gives up' do
    let(:moves) { [] }

    before do
      trade.instance_variable_set(:@no_lead_towns, [])
      trade.instance_variable_set(:@trading_towns, { 'Arthe Dale' => { 'trader_outpost' => { 'id' => '4' } } })
      allow(Room).to receive(:current).and_return(double('room', id: 1, tags: []))
      allow(trade).to receive(:track_caravan)
      allow(trade).to receive(:in_stable?).and_return(false)
      allow(trade).to receive(:caravan_trip_seconds).and_return(0)
      # The guide gives up once the order goes out.
      allow(trade).to receive(:command_caravan?) { Flags['lead-failed'] = true }
      allow(trade).to receive(:save_caravan_position)
      allow(trade).to receive(:leave_caravan_on_lead)
      allow(trade).to receive(:be_inside_caravan)
      allow(trade).to receive(:training_cleanup)
      allow(trade).to receive(:pause)
      allow(trade).to receive(:waitrt?)
      allow(trade).to receive(:move) { |dir| moves << dir }
    end

    after do
      Flags['lead-failed'] = nil
      XMLData.room_title = nil
    end

    it 'steps out of the interior so the next lead or walk starts beside the caravan' do
      XMLData.room_title = '[Ox-drawn Caravan, Interior]'
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(false)
      expect(moves).to eq(['go door'])
    end

    it 'stays put when you were outside it (unchanged)' do
      XMLData.room_title = '[Northern Trade Road, Forest]'
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(false)
      expect(moves).to be_empty
    end
  end

  # Issue #8169: a lead that the caravan accepts but that neither arrives nor
  # fails used to wait forever. It now gives up after a deadline set from the
  # lead's estimated length, and every caller already treats false as "walk it
  # instead".
  describe '#lead_caravan_to? when the lead never ends' do
    let(:clock) { { t: 0.0 } }
    let(:here) { { id: 1 } }
    let(:orders) { [] }
    let(:moves) { [] }
    let(:messages) { [] }
    let(:events) { {} }

    before do
      trade.instance_variable_set(:@no_lead_towns, [])
      trade.instance_variable_set(:@trading_towns, { 'Arthe Dale' => { 'trader_outpost' => { 'id' => '4' } } })
      trade.instance_variable_set(:@outside_exits, {})
      allow(Room).to receive(:current) { double('room', id: here[:id], tags: []) }
      allow(trade).to receive(:track_caravan)
      allow(trade).to receive(:in_stable?).and_return(false)
      allow(trade).to receive(:caravan_trip_seconds).and_return(0)
      allow(trade).to receive(:command_caravan?) { |order| orders << order }
      allow(trade).to receive(:save_caravan_position)
      allow(trade).to receive(:leave_caravan_on_lead)
      allow(trade).to receive(:be_inside_caravan)
      allow(trade).to receive(:training_cleanup)
      allow(trade).to receive(:lead_training)
      allow(trade).to receive(:waitrt?)
      allow(trade).to receive(:move) { |dir| moves << dir }
      allow(trade).to receive(:monotonic_now) { clock[:t] }
      # Game lines due at a time on the clock arrive once it gets there.
      allow(trade).to receive(:pause) do |secs|
        clock[:t] += secs
        events.each { |flag, at| Flags[flag] = true if clock[:t] >= at }
      end
      allow(DRC).to receive(:message) { |text| messages << text }
      Flags.add('lead-arrived', 'stops and waits')
      Flags.add('lead-failed', 'caravan guide comes to you')
      XMLData.room_title = '[Ox-drawn Caravan, Interior]'
    end

    after do
      Flags.delete('lead-arrived')
      Flags.delete('lead-failed')
      XMLData.room_title = nil
    end

    it 'gives up, steps out and parks the caravan, and returns false' do
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(false)
      expect(moves).to eq(['go door'])
      expect(orders).to eq(['lead to Arthe Dale', 'wait'])
      expect(messages).to include(a_string_matching(/lead to Arthe Dale hasn't arrived after 30 minutes/))
    end

    it 'waits LEAD_UNKNOWN_WAIT when the map has no estimate for the lead' do
      trade.lead_caravan_to?('Arthe Dale')
      expect(clock[:t]).to be_between(Trade::LEAD_UNKNOWN_WAIT, Trade::LEAD_UNKNOWN_WAIT + 5)
    end

    it 'waits LEAD_WAIT_FACTOR times a long estimate' do
      allow(trade).to receive(:caravan_trip_seconds).with(4).and_return(400)
      trade.lead_caravan_to?('Arthe Dale')
      expect(clock[:t]).to be_between(1200, 1205)
    end

    it 'waits at least LEAD_MIN_WAIT for a short lead' do
      allow(trade).to receive(:caravan_trip_seconds).with(4).and_return(60)
      trade.lead_caravan_to?('Arthe Dale')
      expect(clock[:t]).to be_between(Trade::LEAD_MIN_WAIT, Trade::LEAD_MIN_WAIT + 5)
    end

    it 'carries on as arrived when the caravan is at the stop after all' do
      trade.instance_variable_set(:@outside_exits, { 'Arthe Dale' => 'go outpost' })
      trade.instance_variable_set(:@caravan_interior, true)
      allow(trade).to receive(:be_outside_caravan) { here[:id] = 4 }
      allow(trade).to receive(:perform_outside_move)
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(true)
      expect(trade).to have_received(:perform_outside_move).with('go outpost')
      expect(orders).to eq(['lead to Arthe Dale'])
      expect(messages).to be_empty
    end

    it 'does not end the wait on an arrival seen before the order' do
      # Another trader's caravan arrived at the outpost before you set off.
      Flags['lead-arrived'] = true
      events['lead-arrived'] = 90
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(true)
      expect(clock[:t]).to be >= 90
    end

    it 'clears the flags after giving up, so a late arrival cannot end the next lead' do
      trade.lead_caravan_to?('Arthe Dale')
      expect(Flags['lead-arrived']).to be_falsey
      expect(Flags['lead-failed']).to be_falsey
    end

    it 'still returns true on an arrival before the deadline (unchanged)' do
      events['lead-arrived'] = 300
      expect(trade.lead_caravan_to?('Arthe Dale')).to be(true)
      expect(orders).to eq(['lead to Arthe Dale'])
    end
  end

  describe '#caravan_trip_seconds' do
    let(:rooms) { Hash.new { |all, id| all[id] = OpenStruct.new(id: id, timeto: {}) } }

    before do
      allow(Room).to receive(:[]) { |id| rooms[id.to_i] }
      allow(Room).to receive(:current).and_return(double('room', id: 1, tags: []))
      allow(trade).to receive(:compute_path).with(4).and_return([1, 2, 3, 4])
    end

    it 'estimates CARAVAN_SECONDS_PER_ROOM a room and puts the edges back' do
      expect(trade.caravan_trip_seconds(4)).to eq(3 * Trade::CARAVAN_SECONDS_PER_ROOM)
      expect(Trade.transport_forbidden?).to be(false)
    end

    it 'leaves the edges forbidden when take_caravan_to forbade them first' do
      trade.forbid_certain_transport
      trade.caravan_trip_seconds(4)
      expect(Trade.transport_forbidden?).to be(true)
    end
  end

  describe '#lead_wait_seconds' do
    it 'is LEAD_UNKNOWN_WAIT for a lead the map cannot estimate' do
      expect(trade.lead_wait_seconds(0)).to eq(Trade::LEAD_UNKNOWN_WAIT)
    end

    it 'is LEAD_MIN_WAIT for a short lead' do
      expect(trade.lead_wait_seconds(20)).to eq(Trade::LEAD_MIN_WAIT)
    end

    it 'is LEAD_WAIT_FACTOR times a long lead' do
      expect(trade.lead_wait_seconds(500)).to eq(500 * Trade::LEAD_WAIT_FACTOR)
    end
  end

  describe '#wait_for_lead' do
    before do
      Flags.add('lead-arrived', 'stops and waits')
      Flags.add('lead-failed', 'caravan guide comes to you')
      allow(trade).to receive(:pause)
      allow(trade).to receive(:lead_training)
    end

    after do
      Flags.delete('lead-arrived')
      Flags.delete('lead-failed')
    end

    it 'reports a failed lead when the guide gives up and an arrival shows at once' do
      Flags['lead-arrived'] = true
      Flags['lead-failed'] = true
      expect(trade.wait_for_lead(60)).to eq(:failed)
    end
  end

  describe '#command_caravan? with the caravan in another room' do
    let(:wrong_room) { 'You have to be in the same room as your cherry-red caravan to command it.' }
    let(:matched) { [] }

    before do
      trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'cherry-red', noun: 'caravan'))
      allow(trade).to receive(:pause)
      # model_bput returns '' (a full bput timeout) when no pattern matches.
      allow(DRC).to receive(:bput) do |_command, *patterns|
        model_bput([wrong_room], patterns).tap { |reply| matched << reply }
      end
    end

    %w[follow wait].each do |order|
      it "takes the wrong-room reply to #{order} instead of waiting out the timeout" do
        trade.command_caravan?(order)
        expect(matched).to eq([wrong_room.chomp('.')])
      end
    end

    it 'reads the wrong-room reply to a lead as a failed lead' do
      expect(trade.command_caravan?('lead to Crossing')).to be(false)
      expect(matched).to eq([wrong_room.chomp('.')])
    end

    it "ignores another player's speech with the same words" do
      allow(DRC).to receive(:bput) do |_command, *patterns|
        model_bput(player_lines(wrong_room), patterns).tap { |reply| matched << reply }
      end
      trade.command_caravan?('wait')
      expect(matched).to eq([''])
    end
  end

  describe "#command_caravan?('go faster')" do
    let(:sent) { [] }

    before do
      trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'cherry-red', noun: 'caravan'))
      allow(trade).to receive(:pause)
    end

    def replies(*lines)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        model_bput([lines.shift].compact, patterns)
      end
    end

    let(:step) { 'You tell your driver to speed up the pace.' }
    let(:top) { 'You tell your driver to speed up the pace, but he looks at you and says, "But your cherry-red caravan is going as fast as it can go already!"' }

    it 'asks again after each step and stops at top speed (unchanged)' do
      replies(step, step, top)
      expect(trade.command_caravan?('go faster')).to be(true)
      expect(sent.length).to eq(3)
    end

    it 'stops when the caravan is not in your room' do
      replies('You have to be in the same room as your cherry-red caravan to command it.')
      expect(trade.command_caravan?('go faster')).to be(true)
      expect(sent.length).to eq(1)
    end

    it 'stops when the game gives no matching reply' do
      replies
      expect(trade.command_caravan?('go faster')).to be(true)
      expect(sent.length).to eq(1)
    end
  end

  describe '#find_crates' do
    let(:dumped) { [] }
    let(:report) do
      ['You tell the driver to give you an inventory report for your ox-drawn caravan.',
       '  A sturdy crate is for a contract from Riverhaven and destined for Shard.',
       '  A sturdy crate is for a contract from Shard and destined for Riverhaven.']
    end

    before do
      trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'ox-drawn', noun: 'caravan'))
      allow(trade).to receive(:debugging?).and_return(false)
      allow(trade).to receive(:pause)
      allow(trade).to receive(:dump_crate) { |ordinal| dumped << ordinal }
      allow(DRC).to receive(:bput).and_return('You tell the driver')
    end

    it "dumps the crate at the game's own position (unchanged)" do
      $server_buffer = report.dup
      trade.find_crates('Shard')
      expect(dumped).to eq(['second'])
    end

    it 'does not count a crate line said before the report' do
      $server_buffer = [report.first, *player_xml('a sturdy crate'), *report.drop(1)]
      trade.find_crates('Shard')
      expect(dumped).to eq(['second'])
    end

    it 'does not dump an extra crate for a crate line thought after the report' do
      $server_buffer = report + player_xml('A sturdy crate is for a contract from Shard and destined for Riverhaven.')
      trade.find_crates('Shard')
      expect(dumped).to eq(['second'])
    end
  end

  describe '#ride_gondola' do
    let(:arrival) { 'With a soft bump, the gondola comes to a stop at its destination.' }
    let(:events) { [] }

    def ride(feed)
      allow(Room).to receive(:current).and_return(double('room', id: 2249))
      %i[wipe_bescort_skills restore_bescort_skills wait_for_caravan training_cleanup].each { |name| allow(trade).to receive(name) }
      allow(DRC).to receive(:bput).and_return('Gondola, Cab')
      allow(trade).to receive(:move) { |dir| events << [:move, dir] }
      allow(trade).to receive(:lead_training) do
        line = feed.shift
        raise 'never heard the arrival line' unless line

        events << [:heard, line]
        deliver(line)
      end
      trade.ride_gondola
    end

    it 'steps out once the gondola really arrives (unchanged)' do
      ride([arrival])
      expect(events).to eq([[:move, 'south'], [:heard, arrival], [:move, 'out']])
    end

    it 'stays aboard through ESP, say and whisper lines carrying the arrival text' do
      ride(player_xml(arrival) + ["<pushBold/>#{arrival}"])
      expect(events.last).to eq([:move, 'out'])
      expect(events[-2]).to eq([:heard, "<pushBold/>#{arrival}"])
      expect(events.count { |event| event.first == :move }).to eq(2)
    end
  end

  # A Leth Deriel clerk refused a contract whose goods were never loaded
  # ("Nope, not for us."), and the script handed it over again every half
  # minute for two hours, never reaching the deliverable contracts behind it.
  describe '#deliver_contract' do
    let(:belt) { [] } # the Leth Deriel contracts in the toolbelt, front first
    let(:hands) { [] }
    let(:delivered) { [] }
    let(:commands) { [] }
    let(:refusal) { 'The shipment clerk accepts your contract and peruses it.  "Nope, not for us."  He smiles up at you and hands the contract back.' }
    let(:clerk_replies) do
      {
        good: ['The shipment clerk accepts your contract and peruses it.  "Ah, yes," he smiles.  "We did order this, didn\'t we?"',
               'The shipment clerk finds everything in order with your merchandise.  "Took you long enough." he says, handing you your payment of 43287 Kronars.'],
        unloaded: [refusal],
        elsewhere: ['The shipment clerk accepts your contract and peruses it.  "Hey!" he frowns.  "Asher, this isn\'t our contract.  You sure this is the right one?" he asks as he hands it back.'],
        odd: ['The shipment clerk squints at the contract.']
      }
    end

    before do
      trade.instance_variable_set(:@contract_container, 'toolbelt')
      allow(trade).to receive(:find_closest_id).and_return(1)
      allow(trade).to receive(:find_town).and_return('Leth Deriel')
      allow(trade).to receive(:echo)
      allow(DRCT).to receive(:walk_to)
      allow(Room).to receive(:current).and_return(double('room', id: 1))
      allow(DRCI).to receive(:in_hands?) { hands.any? }
      allow(DRC).to receive(:bput) do |command, *patterns|
        commands << command
        raise 'deliver_contract is looping' if commands.size > 40

        model_bput(game_reply(command), patterns)
      end
    end

    # The game: GET takes the nth Leth contract (the first when no ordinal is
    # given) into a free hand, a contract put away goes in front of the rest,
    # and the clerk keeps a contract only when it delivers it.
    def game_reply(command)
      case command
      when /^get my (?:(\w+) )?Leth contract from my toolbelt$/
        return ['You need a free hand to pick that up.'] if hands.size == 2

        contract = belt.delete_at($ORDINALS.index(Regexp.last_match(1) || 'first'))
        return ['What were you referring to?'] unless contract

        hands << contract
        ["You get a Leth Deriel contract from inside your artisan's toolbelt."]
      when 'give my contract to clerk'
        contract = hands.first
        delivered << hands.shift if contract == :good
        clerk_replies.fetch(contract)
      when 'put my contract in my toolbelt'
        belt.unshift(hands.shift)
        ["You put your contract in your artisan's toolbelt."]
      else
        []
      end
    end

    it 'delivers the contracts behind one whose goods were never loaded' do
      belt.push(:unloaded, :good, :good)
      trade.deliver_contract
      expect(delivered).to eq(%i[good good])
      expect(belt).to eq(%i[unloaded])
      expect(hands).to be_empty
      expect(commands).to include('get my second Leth contract from my toolbelt')
    end

    it 'puts back a contract for another outpost the same way' do
      belt.push(:elsewhere, :good)
      trade.deliver_contract
      expect(delivered).to eq(%i[good])
      expect(belt).to eq(%i[elsewhere])
    end

    it 'puts back a contract still in hand after a reply it does not know' do
      belt.push(:odd, :good)
      trade.deliver_contract
      expect(delivered).to eq(%i[good])
      expect(belt).to eq(%i[odd])
      expect(hands).to be_empty
    end

    it 'delivers every contract, then stops when none is left (unchanged)' do
      belt.push(:good, :good)
      trade.deliver_contract
      expect(delivered).to eq(%i[good good])
      expect(commands.last).to match(/\Aget my (?:first )?Leth contract from my toolbelt\z/)
    end

    it "does not take a player quoting the refusal for the clerk's reply" do
      clerk_replies[:good] = player_lines(refusal) + clerk_replies[:good]
      belt.push(:good)
      trade.deliver_contract
      expect(delivered).to eq(%i[good])
      expect(commands).not_to include('put my contract in my toolbelt')
    end
  end

  describe '#give_clerk' do
    def give(*heard)
      allow(trade).to receive(:find_closest_id).and_return(1)
      allow(trade).to receive(:get_caravan)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        heard.each { |line| deliver(line) } if command == 'give my contract to clerk'
        'You get'
      end
      trade.give_clerk
    end

    it 'gets a bigger caravan when the game says the load is too heavy (unchanged)' do
      give('Unfortunately, this load would kill your current animals.')
      expect(trade).to have_received(:get_caravan)
    end

    it "does not rent a caravan on another player's line" do
      give(*player_xml('Unfortunately, this load would kill your current animals.'))
      expect(trade).not_to have_received(:get_caravan)
    end

    # The caravan followed the trader to the bank for dues money and was still
    # catching up when the contract was shown, so the goods were never loaded
    # and the receiving clerk handed the contract back.
    context 'when the caravan is not outside the outpost yet' do
      let(:walks) { [] }
      let(:messages) { [] }
      # The contract the minister just gave you, and the contract container,
      # front first. A contract put away goes in front.
      let(:hands) { ['new contract'] }
      let(:container) { ['older contract'] }
      # The contract in your hand at each GIVE.
      let(:shown) { [] }
      let(:accepted) { 'The shipment clerk accepts your contract and peruses it.  "Okay," the clerk says.  "Let\'s see... that\'s 23 crates of grappling hooks, with a total weight of...46 pounds!"' }
      let(:not_outside) { 'The clerk says, "We can\'t help you until your cherry-red caravan is out by the Foothills.  Sorry!"' }
      let(:carried_out) { 'An assistant lifts the crate on his shoulder and carries it out the door, heading in the direction of your cherry-red caravan.' }

      before do
        trade.instance_variable_set(:@contract_container, 'toolbelt')
        allow(trade).to receive(:find_closest_id) { |entity| entity == 'trader_outpost' ? 1169 : 8996 }
        allow(trade).to receive(:get_caravan)
        allow(trade).to receive(:track_caravan)
        allow(trade).to receive(:command_caravan?).and_return(true)
        allow(DRCT).to receive(:walk_to) { |room| walks << room }
        allow(DRC).to receive(:message) { |text| messages << text }
      end

      # Each argument is what the clerk says to one GIVE.
      def clerk_says(*replies)
        allow(DRC).to receive(:bput) do |command, *patterns|
          case command
          when 'give my contract to clerk'
            shown << hands.first
            model_bput(replies.shift || [], patterns)
          when 'put my contract in my toolbelt'
            container.unshift(hands.shift)
            'You put'
          when 'get my contract from my toolbelt'
            hands.unshift(container.shift)
            'You get'
          else
            'You are already holding that'
          end
        end
      end

      it 'waits outside for the caravan, then shows the clerk the same contract again' do
        clerk_says([accepted, not_outside], [accepted, carried_out])
        trade.give_clerk
        expect(shown).to eq(['new contract', 'new contract'])
        expect(walks).to eq([8996, 1169, 8996])
        expect(trade).to have_received(:track_caravan)
        expect(trade).to have_received(:command_caravan?).with('wait')
        expect(messages).to be_empty
        expect(container).to eq(['new contract', 'older contract'])
      end

      it 'shows it only once more, and says so if the clerk still refuses' do
        clerk_says([accepted, not_outside], [accepted, not_outside])
        trade.give_clerk
        expect(shown).to eq(['new contract', 'new contract'])
        expect(messages.last).to include("goods aren't loaded")
        expect(container).to eq(['new contract', 'older contract'])
      end

      it 'leaves the contract in the contract container when the caravan never comes' do
        clerk_says([accepted, not_outside])
        allow(trade).to receive(:track_caravan) { exit }
        expect { trade.give_clerk }.to raise_error(SystemExit)
        expect(hands).to be_empty
        expect(container).to eq(['new contract', 'older contract'])
      end

      it 'loads at once when the caravan is outside (unchanged)' do
        clerk_says([accepted, carried_out])
        trade.give_clerk
        expect(shown).to eq(['new contract'])
        expect(walks).to eq([8996])
        expect(trade).not_to have_received(:track_caravan)
      end

      it "does not go out for another player's line" do
        clerk_says([accepted, *player_lines(not_outside), carried_out])
        trade.give_clerk
        expect(walks).to eq([8996])
      end
    end
  end

  describe '#locksmithing_routine' do
    let(:running) { [] }

    before do
      trade.instance_variable_set(:@training_token, 'Locksmithing')
      trade.instance_variable_set(:@box, 'strongbox')
      allow(Script).to receive(:running?) { |name| running.include?(name) }
      allow(trade).to receive(:be_outside_caravan)
      allow(trade).to receive(:locksmithing_cleanup)
      trade.locksmithing_routine
      running << 'lockbox'
    end

    it 'cleans up when the lock burns out (unchanged)' do
      deliver('The lock feels warm.')
      trade.locksmithing_routine
      expect(trade).to have_received(:locksmithing_cleanup)
    end

    it 'keeps training through ESP, say and whisper lines carrying the text' do
      player_xml('The lock feels warm.').each { |line| deliver(line) }
      trade.locksmithing_routine
      expect(trade).not_to have_received(:locksmithing_cleanup)
    end
  end

  describe '#locksmithing_cleanup' do
    it "waits for the game's own pick reply, not a player line" do
      trade.instance_variable_set(:@training_token, 'Locksmithing')
      trade.instance_variable_set(:@box, 'strongbox')
      trade.instance_variable_set(:@worn_lockbox, true)
      allow(Script).to receive(:running?).and_return(false)
      allow(trade).to receive(:pause)
      allow(DRCI).to receive(:in_hands?).and_return(true)
      pick_patterns = nil
      allow(DRC).to receive(:bput) do |command, *patterns|
        pick_patterns = patterns if command.start_with?('pick ')
        'You open'
      end
      trade.locksmithing_cleanup

      ['not making any progress', 'it opens.', "isn't locked", 'The lock feels warm', "But you aren't"].each do |text|
        expect(model_bput(player_lines(text), pick_patterns)).to eq('')
      end
      expect(model_bput(player_lines('it opens.') + ['With a faint *CLICK* it opens.'], pick_patterns)).to match(/it opens\./)
      expect(model_bput(['The lock feels warm.'], pick_patterns)).to match(/The lock feels warm/)
    end
  end

  describe '#loot_item' do
    before do
      trade.instance_variable_set(:@settings, OpenStruct.new(loot_specials: [], spare_gem_pouch_container: nil))
      trade.instance_variable_set(:@loot_nouns, ['ruby'])
      trade.instance_variable_set(:@trash_nouns, ['rock'])
      allow(DRCI).to receive(:dispose_trash)
    end

    # Records the reply loot_item got for each bput command, so a spec can see
    # which reply the stow matched ('' is a 15-second timeout in the game).
    def loot(get_lines, stow_lines)
      @replies = {}
      allow(DRC).to receive(:bput) do |command, *patterns|
        @replies[command] = model_bput(command.start_with?('get ') ? get_lines : stow_lines, patterns)
      end
      trade.loot_item('ruby', 'strongbox')
    end

    def sent
      [].tap { |out| out << $sent_messages.pop until $sent_messages.empty? }
    end

    let(:got_ruby) { 'You get a red ruby from inside your strongbox.' }
    let(:stowed) { 'You put your ruby in your gem pouch.' }

    it 'stows a looted gem (unchanged)' do
      loot([got_ruby], [stowed])
      expect(sent).not_to include('drop ruby')
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it "decides from the game's own get line, not a player's" do
      loot(player_lines('You get a rock from inside it') + [got_ruby], [stowed])
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it "does not drop the gem on another player's \"you put\"" do
      loot([got_ruby], player_lines('did you put it in your hair') + [stowed])
      expect(sent).not_to include('drop ruby')
    end

    # The game puts the tie sentence after a lead-in on the same line, so a
    # '^You'd better' matcher never sees it and the stow times out.
    let(:needs_tie) { "You've already got a wealth of gems in there!  You'd better tie it up before putting more gems inside." }

    it "matches the game's needs-tie reply after its lead-in" do
      loot([got_ruby], [needs_tie])
      expect(@replies['stow my ruby']).to match(/tie it up/)
    end

    it 'takes the needs-tie branch (closes the spare pouch) when a spare is configured' do
      trade.instance_variable_set(:@settings, OpenStruct.new(loot_specials: [], spare_gem_pouch_container: 'backpack'))
      trade.instance_variable_set(:@gem_pouch_adjective, 'gem')
      loot([got_ruby], [needs_tie])
      expect(sent).to include('drop ruby', 'close my pouch')
      expect(@replies).not_to have_key('tie my pouch')
    end

    it "keeps the gem when another player speaks the needs-tie line" do
      loot([got_ruby], player_lines(needs_tie) + [stowed])
      expect(@replies['stow my ruby']).to eq('You put')
      expect(sent).not_to include('drop ruby')
    end

    # A lootable written as a Regexp (a !ruby/regexp entry in loot_additions)
    # keeps every item whose name it matches; a string entry is looked for in
    # the name, as before.
    context 'with a Regexp lootable for items made of senci or tyrium' do
      let(:by_material) { /\b(?:senci|tyrium)\b/i }

      def loot_nugget(get_line)
        @replies = {}
        allow(DRC).to receive(:bput) do |command, *patterns|
          @replies[command] = model_bput(command.start_with?('get ') ? [get_line] : ['You put your nugget in your gem pouch.'], patterns)
        end
        allow(DRC).to receive(:beep)
        allow(trade).to receive(:echo)
        trade.loot_item('nugget', 'strongbox')
      end

      it 'stows a senci nugget the Regexp matches' do
        trade.instance_variable_set(:@loot_nouns, ['ruby', by_material])

        loot_nugget('You get a senci nugget from inside your strongbox.')

        expect(@replies).to have_key('stow my nugget')
        expect(DRCI).not_to have_received(:dispose_trash)
      end

      it 'throws away a copper nugget the Regexp does not match' do
        trade.instance_variable_set(:@loot_nouns, ['ruby', by_material])

        loot_nugget('You get a copper nugget from inside your strongbox.')

        expect(@replies).not_to have_key('stow my nugget')
        expect(DRCI).to have_received(:dispose_trash).with('nugget', anything, anything)
      end

      it 'still stows a gem a string entry names (unchanged)' do
        trade.instance_variable_set(:@loot_nouns, [by_material, 'ruby'])

        loot([got_ruby], [stowed])

        expect(@replies).to have_key('stow my ruby')
        expect(DRCI).not_to have_received(:dispose_trash)
      end
    end
  end

  describe 'crafting cleanup taps the item' do
    let(:unfinished) { 'You tap an unfinished wood band inside your haversack.' }

    before do
      trade.instance_variable_set(:@crafted_item, 'wood band')
      trade.instance_variable_set(:@craft_bag, 'haversack')
      trade.instance_variable_set(:@times_engineering, 0)
      trade.instance_variable_set(:@times_outfitting, 0)
      trade.instance_variable_set(:@outfitting_material_type, 'burlap cloth')
      %i[stow_item get_item dispose_item_caravan be_outside_caravan wipe_token magic_cleanup open_storage_box].each do |name|
        allow(trade).to receive(name)
      end
      allow(trade).to receive(:pause)
      allow(trade).to receive(:should_knit?).and_return(false)
      allow(DRCI).to receive(:in_hands?).and_return(false)
    end

    def tap_with(lines)
      allow(DRC).to receive(:bput) do |command, *patterns|
        command.start_with?('tap ') ? model_bput(lines, patterns) : 'You get'
      end
    end

    { 'Engineering' => :engineering_cleanup, 'Outfitting' => :outfitting_cleanup }.each do |skill, cleanup|
      context "in ##{cleanup}" do
        before { trade.instance_variable_set(:@training_token, skill) }

        it 'stores an unfinished item (unchanged)' do
          tap_with([unfinished])
          trade.send(cleanup)
          expect(trade).to have_received(:stow_item).with('band')
          expect(trade).not_to have_received(:dispose_item_caravan)
        end

        it 'disposes of a finished item (unchanged)' do
          tap_with(['You tap a wood band inside your haversack.'])
          trade.send(cleanup)
          expect(trade).to have_received(:dispose_item_caravan).with('band')
        end

        it 'does not throw away an unfinished item on ESP, say or whisper lines' do
          tap_with(player_lines('You tap a wood band') + [unfinished])
          trade.send(cleanup)
          expect(trade).not_to have_received(:dispose_item_caravan)
          expect(trade).to have_received(:stow_item).with('band')
        end
      end
    end
  end

  describe '#complete_work_order' do
    let(:gives) { [] }

    it "hands the logbook in again when only another player's line said \"You hand\"" do
      replies = [player_lines('You hand it over') + ['What were you referring to?'], ['You hand Jakke your logbook and bundled items.']]
      allow(trade).to receive(:find_npc)
      allow(trade).to receive(:stow_item)
      allow(DRC).to receive(:bput) do |command, *patterns|
        next 'You get' unless command.start_with?('give ')

        gives << command
        model_bput(replies.shift || [], patterns)
      end
      trade.complete_work_order({ 'npc' => 'Jakke', 'logbook' => 'engineering', 'npc-rooms' => [1], 'npc_last_name' => 'Jakke' })
      expect(gives.size).to eq(2)
    end
  end

  # Room.current is nil until Lich has worked out which room you're in, and
  # under Lich's NilClass patch nil.id returns nil instead of raising. Any
  # "am I in room X?" check that compares Room.current.id with an id that can
  # itself be nil (a failed tag_to_id lookup, a caravan last seen in an unknown
  # room, a fresh @last_seen_caravan) then passes as nil == nil. These examples
  # pin that an unknown room is never "here".
  describe 'room checks when Lich does not know the current room' do
    let(:messages) { [] }
    # nil means "Lich doesn't know the room". unknown_room picks how that shows
    # up: Room.current itself nil, or a room whose id is nil (a stand-in for
    # nil.id under the NilClass patch, which rspec does not load).
    let(:location) { { id: nil } }
    let(:unknown_room) { double('unknown room', id: nil) }

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(Room).to receive(:current) do
        location[:id].nil? ? unknown_room : double('room', id: location[:id])
      end
      trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'ox-drawn', noun: 'caravan'))
      trade.instance_variable_set(:@last_seen_caravan, [])
      trade.instance_variable_set(:@step_toggle, 0)
    end

    def unknown_room_message
      a_string_matching(/doesn't know what room it's in/)
    end

    shared_examples 'for both forms of unknown room' do |examples|
      context 'with Room.current nil' do
        let(:unknown_room) { nil }

        instance_exec(&examples)
      end

      context 'with Room.current.id nil (nil.id under the NilClass patch)' do
        instance_exec(&examples)
      end
    end

    describe '#take_caravan_to' do
      let(:steps) { [] }
      # room => [direction, room it leads to]
      let(:exits) { { 10 => ['north', 11], 11 => ['east', 12] } }

      before do
        allow(trade).to receive(:be_outside_caravan)
        allow(trade).to receive(:track_caravan)
        allow(trade).to receive(:forbid_certain_transport)
        allow(trade).to receive(:command_caravan?).and_return(true)
        allow(trade).to receive(:caravan_check?).and_return(true)
        allow(trade).to receive(:caravan_present?).and_return(true)
        allow(trade).to receive(:save_caravan_position)
        allow(trade).to receive(:training_cleanup)
        allow(trade).to receive(:wait_for_caravan)
        allow(trade).to receive(:handle_special_room?).and_return(false)
        allow(trade).to receive(:compute_path) { |dest| [location[:id], dest] }
        allow(trade).to receive(:get_next_dir) { exits.fetch(location[:id], [nil]).first }
        allow(trade).to receive(:step) do |dir|
          steps << dir
          exit_for = exits[location[:id]]
          location[:id] = exit_for.last if exit_for && exit_for.first == dir
        end
        # A bounded walk: on main an unknown room or nil destination makes the
        # step loop spin forever, so fail fast instead of hanging the suite.
        walked = 0
        allow(trade).to receive(:walk_training) { raise 'take_caravan_to is spinning' if (walked += 1) > 20 }
        allow(Trade).to receive(:restore_certain_transport)
      end

      describe 'with no destination (nil room id)' do
        include_examples 'for both forms of unknown room', proc {
          it 'stops with a message instead of treating the unknown room as the destination' do
            expect { trade.take_caravan_to(nil) }.to raise_error(SystemExit)
            expect(messages).to include(a_string_matching(/No destination room was found/))
          end

          it 'never tells the caravan to follow or wait' do
            expect(trade).not_to receive(:command_caravan?)
            expect { trade.take_caravan_to(nil) }.to raise_error(SystemExit)
          end
        }

        it 'stops from a known room too instead of walking towards nil' do
          location[:id] = 10
          expect(trade).not_to receive(:step)
          expect { trade.take_caravan_to(nil) }.to raise_error(SystemExit)
          expect(messages).to include(a_string_matching(/No destination room was found/))
        end
      end

      describe 'starting in an unknown room' do
        include_examples 'for both forms of unknown room', proc {
          it 'waits for Lich to place the room, then leads the caravan to the destination' do
            # Moving on and back (the 1 s wait after the message) puts you in 10.
            allow(trade).to receive(:pause) { |secs| location[:id] = 10 if secs == 1 }
            trade.take_caravan_to(12)
            expect(messages).to include(unknown_room_message)
            expect(steps).to eq(%w[north east])
            expect(location[:id]).to eq(12)
          end

          it 'does not plan a path until the room is known' do
            allow(trade).to receive(:pause) { location[:id] = 10 }
            expect(trade).to receive(:compute_path).with(12).once.and_wrap_original do |_m, dest|
              expect(location[:id]).to eq(10)
              [10, dest]
            end
            trade.take_caravan_to(12)
          end

          it 'does not ask you to move when the room resolves on its own a moment later' do
            polls = 0
            allow(trade).to receive(:pause) { location[:id] = 10 if (polls += 1) == 3 }
            trade.take_caravan_to(12)
            expect(messages).not_to include(unknown_room_message)
            expect(steps).to eq(%w[north east])
          end

          it 'returns without walking when the now-known room is the destination' do
            allow(trade).to receive(:pause) { location[:id] = 12 }
            trade.take_caravan_to(12)
            expect(steps).to be_empty
          end
        }
      end

      describe 'stepping into an unknown room part-way' do
        include_examples 'for both forms of unknown room', proc {
          it 'waits for the room, re-plans from there and finishes the walk' do
            # The north exit from 10 lands somewhere Lich can't place; moving
            # on and back (the 1 s wait after the message) puts you in 11.
            exits[10] = ['north', nil]
            allow(trade).to receive(:pause) { |secs| location[:id] = 11 if secs == 1 }
            location[:id] = 10
            trade.take_caravan_to(12)
            expect(messages).to include(unknown_room_message)
            expect(steps).to eq(%w[north east])
            expect(trade).to have_received(:compute_path).twice
          end

          it 'polls quietly for 2 seconds before asking you to move' do
            exits[10] = ['north', nil]
            allow(trade).to receive(:pause) { |secs| location[:id] = 11 if secs == 1 }
            location[:id] = 10
            trade.take_caravan_to(12)
            expect(trade).to have_received(:pause).with(0.25).exactly(8).times
          end

          it 'does not ask you to move when the room resolves on its own a moment later' do
            exits[10] = ['north', nil]
            polls = 0
            allow(trade).to receive(:pause) { location[:id] = 11 if location[:id].nil? && (polls += 1) == 3 }
            location[:id] = 10
            trade.take_caravan_to(12)
            expect(messages).not_to include(unknown_room_message)
            expect(steps).to eq(%w[north east])
            expect(trade).to have_received(:compute_path).twice
          end

          it 'never steps with a missing direction while the room is unknown' do
            exits[10] = ['north', nil]
            allow(trade).to receive(:pause) { location[:id] = 11 if location[:id].nil? }
            location[:id] = 10
            trade.take_caravan_to(12)
            expect(steps).not_to include(nil)
          end
        }
      end

      it 'walks a known route without waiting or messaging (unchanged)' do
        location[:id] = 10
        expect(trade).not_to receive(:pause)
        trade.take_caravan_to(12)
        expect(steps).to eq(%w[north east])
        expect(messages).to be_empty
      end

      it 'returns straight away when already at the destination (unchanged)' do
        location[:id] = 12
        expect(trade).not_to receive(:command_caravan?)
        trade.take_caravan_to(12)
        expect(steps).to be_empty
      end
    end

    # The real track_caravan, wait_for_caravan, caravan_check?, recall_caravan?,
    # command_caravan?, compute_path and get_next_dir, so the order of the waits
    # is what's tested. Only the game is simulated: rooms in an east-west line,
    # a clock that moves on with each pause, a caravan that follows a room at a
    # time, a second behind, once told to (setting the arrival flag when it
    # reaches you), and a player who does exactly what the unknown-room message
    # says: moves one room away, then comes back back_after seconds later only
    # if told to.
    describe '#take_caravan_to when you move one room away' do
      let(:echoes) { [] }
      let(:world) do
        { player: 10, caravan: 10, unknown: [], following: false, clock: Time.at(1_000_000),
          away_dir: 'west', away_since: nil, coming_back: false, back_after: 5, apart: 0, follow_told_from: [], steps: [],
          caravan_barred: [], gone_back: false }
      end

      def leave(dir)
        world[:unknown].delete(world[:player]) # coming back in lets Lich place the room
        world[:player] += dir == 'east' ? 1 : -1
      end

      # One pause: the player reacts to the message, then the caravan moves.
      def tick(secs)
        world[:clock] += secs
        instruction = messages.find { |m| m =~ /doesn't know what room/ }
        if instruction && world[:away_since].nil?
          leave(world[:away_dir])
          world[:away_since] = world[:clock]
          world[:coming_back] = instruction.match?(/return|come straight back/)
        elsif world[:coming_back] && world[:clock] - world[:away_since] >= world[:back_after]
          leave(world[:away_dir] == 'west' ? 'east' : 'west')
          world[:coming_back] = false
        elsif !world[:gone_back] && messages.any? { |m| m =~ /caravan hasn't caught up/ }
          # Told the caravan can't reach you: walk back to it.
          leave(world[:caravan] > world[:player] ? 'east' : 'west')
          world[:gone_back] = true
        end
        world[:apart] = 0 if world[:caravan] == world[:player]
        return unless world[:following] && world[:caravan] != world[:player]

        # The caravan takes a second to follow you into the next room.
        world[:apart] += secs
        return if world[:apart] < 1

        world[:apart] = 0
        next_room = world[:caravan] + (world[:player] <=> world[:caravan])
        return if world[:caravan_barred].include?(next_room) # a room the caravan can't enter

        world[:caravan] = next_room
        Flags['caravan-arrived'] = true if world[:caravan] == world[:player]
      end

      before do
        allow(Time).to receive(:now) { world[:clock] }
        allow(trade).to receive(:pause) do |secs = 1|
          raise 'take_caravan_to is spinning' if world[:clock] - Time.at(1_000_000) > 600

          tick(secs.to_f)
        end
        allow(Room).to receive(:current) do
          next nil if world[:unknown].include?(world[:player])

          here = world[:player]
          double('room', id: here, title: ['[Road]'], tags: [], wayto: { (here + 1).to_s => 'east', (here - 1).to_s => 'west' })
        end
        allow(Map).to receive(:dijkstra) do |from, _to|
          [(8..14).to_h { |id| [id, id == from ? nil : id - (id <=> from)] }, {}]
        end
        allow(DRRoom).to receive(:room_objs) { world[:caravan] == world[:player] ? ['an ox-drawn caravan'] : [] }
        allow(DRC).to receive(:bput) do |command, *_replies|
          case command
          when 'recall caravan'
            if world[:caravan] == world[:player]
              'You seem to recall that you left your ox-drawn caravan right behind you.'
            else
              'You seem to recall your ox-drawn caravan should be somewhere to the west.'
            end
          when /to follow/
            world[:follow_told_from] << world[:player]
            world[:following] = true
            'You grab hold of your ox-drawn caravan harness and make it follow.'
          else
            'You grab hold of your ox-drawn caravan harness and make it wait.'
          end
        end
        allow(trade).to receive(:move) do |dir|
          world[:steps] << [world[:player], dir, world[:caravan] == world[:player]]
          leave(dir)
          tick(0.5)
        end
        %i[be_outside_caravan forbid_certain_transport walk_training training_cleanup].each do |name|
          allow(trade).to receive(name)
        end
        allow(trade).to receive(:handle_special_room?).and_return(false)
        allow(trade).to receive(:echo) { |text| echoes << text }
        allow(Trade).to receive(:restore_certain_transport)
        trade.instance_variable_set(:@caravan_room_descriptions, {})
        Flags.add('caravan-arrived', /^Your .*, following you/)
      end

      def caravan_left_behind
        world[:steps].reject(&:last).map { |from, dir, _| "#{from} #{dir}" }
      end

      %w[west east].each do |away|
        context "when Lich doesn't know the start room and you step #{away} and back" do
          before do
            world[:unknown] << 10
            world[:away_dir] = away
          end

          it 'tells the caravan to follow only once you are back in its room' do
            trade.take_caravan_to(13)
            expect(world[:follow_told_from]).to eq([10])
          end

          it 'leads the caravan all the way, never stepping without it' do
            trade.take_caravan_to(13)
            expect(world.values_at(:player, :caravan)).to eq([13, 13])
            expect(caravan_left_behind).to be_empty
          end

          it 'asks you to come straight back to the caravan' do
            trade.take_caravan_to(13)
            expect(messages).to include(a_string_matching(/come straight back to your caravan/))
          end

          it 'does not warn that the caravan is missing while you walk back to it' do
            trade.take_caravan_to(13)
            expect(echoes).not_to include(a_string_matching(/CARAVAN NOT PRESENT/))
          end

          it 'keeps waiting for you, with a reminder, however long you take to come back' do
            world[:back_after] = 200
            trade.take_caravan_to(13)
            expect(world[:follow_told_from]).to eq([10])
            expect(echoes).not_to include(a_string_matching(/CARAVAN NOT PRESENT/))
            expect(messages).to include('Still waiting for you to come back to your caravan.')
            expect(caravan_left_behind).to be_empty
          end
        end

        context "when a step lands in a room Lich can't place and you step #{away} from there" do
          before do
            world[:unknown] << 11
            world[:away_dir] = away
          end

          it 'waits for the caravan to catch up before the next step' do
            trade.take_caravan_to(13)
            expect(caravan_left_behind).to be_empty
            expect(world.values_at(:player, :caravan)).to eq([13, 13])
          end

          it 'tells you to stay in the room you moved to, since the caravan follows you there' do
            trade.take_caravan_to(13)
            instructions = messages.grep(/doesn't know what room/)
            expect(instructions).not_to be_empty
            expect(instructions).to all(include('Your caravan will follow you'))
            expect(instructions).not_to include(a_string_matching(/return|come straight back/))
          end

          it "tells you to move somewhere the caravan can follow" do
            trade.take_caravan_to(13)
            expect(messages.grep(/doesn't know what room/)).to all(include('somewhere your caravan can follow'))
          end

          it 'carries on from the room you moved to without you stepping back' do
            trade.take_caravan_to(13)
            # The script's steps only: 10 east into 11 (unknown), then on from
            # wherever you moved to, with the caravan beside you each time.
            expected = away == 'west' ? [[10, 'east'], [10, 'east'], [11, 'east'], [12, 'east']] : [[10, 'east'], [12, 'east']]
            expect(world[:steps].map { |from, dir, _| [from, dir] }).to eq(expected)
          end
        end
      end

      # Rooms are in a line, so only a room off the route (west of 11, with the
      # destination east) can be one the caravan can't enter.
      context "when a step lands in a room Lich can't place and you step west into a room the caravan can't enter" do
        before do
          world[:unknown] << 11
          world[:away_dir] = 'west'
          world[:caravan_barred] << 10
        end

        it "tells you to go back to the caravan if it can't follow you, then carries on with it" do
          trade.take_caravan_to(13)
          expect(messages).to include(a_string_matching(/caravan hasn't caught up/))
          expect(world.values_at(:player, :caravan)).to eq([13, 13])
          expect(caravan_left_behind).to be_empty
        end

        it 'waits about 15 seconds for the caravan before telling you to go back' do
          told_at = nil
          allow(DRC).to receive(:message) do |text|
            messages << text
            told_at ||= world[:clock] if text.include?("caravan hasn't caught up")
          end
          trade.take_caravan_to(13)
          expect(told_at - world[:away_since]).to be_between(15, 17)
        end
      end

      it 'walks a known route with the caravan in tow (unchanged)' do
        trade.take_caravan_to(13)
        expect(world[:steps].map { |from, dir, with| [from, dir, with] })
          .to eq([[10, 'east', true], [11, 'east', true], [12, 'east', true]])
        expect(messages).to be_empty
      end
    end

    describe '#close_out_stable' do
      let(:stable_id) { 50 }
      let(:paid_in) { [] }

      before do
        trade.instance_variable_set(:@caravan_training_skills, {})
        trade.instance_variable_set(:@exit, nil)
        UserVars.last_seen_caravan = { 'room' => nil, 'stabled' => false }
        allow(trade).to receive(:turn_in_items)
        # Like the real tag_to_id: pathfinding from an unknown room fails.
        allow(DRCT).to receive(:tag_to_id).with('caravan_stable') { location[:id].nil? ? nil : stable_id }
        allow(trade).to receive(:take_caravan_to).and_call_original
        allow(trade).to receive(:be_outside_caravan)
        allow(trade).to receive(:track_caravan)
        allow(trade).to receive(:forbid_certain_transport)
        allow(trade).to receive(:command_caravan?).and_return(true)
        allow(trade).to receive(:caravan_check?).and_return(true)
        allow(trade).to receive(:caravan_present?).and_return(true)
        allow(trade).to receive(:save_caravan_position)
        allow(trade).to receive(:training_cleanup)
        allow(trade).to receive(:wait_for_caravan)
        allow(trade).to receive(:handle_special_room?).and_return(false)
        walked = 0
        allow(trade).to receive(:walk_training) { raise 'take_caravan_to is spinning' if (walked += 1) > 20 }
        allow(trade).to receive(:compute_path) { |dest| [location[:id], dest] }
        allow(trade).to receive(:get_next_dir).and_return('west')
        allow(trade).to receive(:step) { location[:id] = stable_id }
        allow(Trade).to receive(:restore_certain_transport)
        allow(DRC).to receive(:bput) do |command, *_|
          paid_in << location[:id] if command.start_with?('pay')
          command == 'pay' ? 'The cost for stabling is 12 Kronars for a caravan' : 'The stable boy who runs up and leads your caravan away'
        end
      end

      include_examples 'for both forms of unknown room', proc {
        it 'does not pay for stabling in the room you are standing in' do
          walked = 0
          # Stay lost for a while, then let Lich place you in room 10.
          allow(trade).to receive(:pause) { location[:id] = 10 if (walked += 1) > 2 }
          expect { trade.close_out_stable }.to raise_error(SystemExit)
          expect(paid_in).to all(eq(stable_id))
          expect(paid_in).not_to be_empty
        end

        it 'looks up the stable only once the room is known, then leads the caravan there' do
          allow(trade).to receive(:pause) { |secs| location[:id] = 10 if secs == 1 }
          expect { trade.close_out_stable }.to raise_error(SystemExit)
          expect(messages).to include(unknown_room_message)
          expect(trade).to have_received(:take_caravan_to).with(stable_id)
          expect(UserVars.last_seen_caravan['stabled']).to be(true)
        end
      }

      it 'stops without paying when no stable can be found from a known room' do
        location[:id] = 10
        allow(DRCT).to receive(:tag_to_id).with('caravan_stable').and_return(nil)
        expect(trade).not_to receive(:step)
        expect { trade.close_out_stable }.to raise_error(SystemExit)
        expect(paid_in).to be_empty
        expect(messages).to include(a_string_matching(/No destination room was found/))
      end

      it 'does not log out when it stops without a stable' do
        location[:id] = 10
        trade.instance_variable_set(:@exit, true)
        allow(DRCT).to receive(:tag_to_id).with('caravan_stable').and_return(nil)
        expect { trade.close_out_stable }.to raise_error(SystemExit)
        sent = []
        sent << $sent_messages.pop until $sent_messages.empty?
        expect(sent).not_to include('exit')
      end

      it 'leads to the stable and pays there from a known room (unchanged)' do
        location[:id] = 10
        expect { trade.close_out_stable }.to raise_error(SystemExit)
        expect(paid_in).to eq([stable_id, stable_id])
        expect(UserVars.last_seen_caravan['stabled']).to be(true)
      end

      it "pays the game's stabling price, ignoring ESP, say and whisper lines" do
        location[:id] = 10
        paid = []
        replies = {
          'pay'    => player_lines('The cost for stabling is 90000 Kronars for a caravan.') +
                      ['The cost for stabling is 12 Kronars for a caravan.'],
          'pay 12' => player_lines('The price for stabling and feeding is more than that.') +
                      ['You hand over the coins to the stable boy who runs up and leads your caravan away.']
        }
        allow(DRC).to receive(:bput) do |command, *patterns|
          paid << command
          model_bput(replies.fetch(command, []), patterns)
        end
        expect { trade.close_out_stable }.to raise_error(SystemExit)
        expect(paid).to eq(['pay', 'pay 12'])
        expect(messages).not_to include(a_string_matching(/Something has gone wrong/))
      end
    end

    describe '#close_out' do
      let(:outpost_lookups) { [] }

      before do
        trade.instance_variable_set(:@use_stable, false)
        trade.instance_variable_set(:@exit, nil)
        allow(trade).to receive(:find_closest_id) do |entity|
          outpost_lookups << [entity, location[:id]]
          { 'trader_outpost' => 20, 'shipment_clerk' => 21 }[entity]
        end
        allow(trade).to receive(:take_caravan_to)
        allow(trade).to receive(:caravan_present?).and_return(true)
        allow(trade).to receive(:turn_in_items)
        allow(trade).to receive(:empty_storage_box)
        allow(trade).to receive(:should_knit?).and_return(true)
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRC).to receive(:bput).and_return('You drop')
      end

      include_examples 'for both forms of unknown room', proc {
        it 'waits for the room before picking the nearest outpost' do
          allow(trade).to receive(:pause) { |secs| location[:id] = 10 if secs == 1 }
          expect { trade.close_out }.to raise_error(SystemExit)
          expect(messages).to include(unknown_room_message)
          expect(outpost_lookups.first).to eq(['trader_outpost', 10])
          expect(trade).to have_received(:take_caravan_to).with(20)
        end

        it 'waits for you to come back to the caravan before picking the nearest outpost' do
          # Moving away puts you in 9; you come back to the caravan in 10 a few
          # seconds later.
          away_for = 0
          allow(trade).to receive(:pause) do |secs|
            if location[:id].nil?
              location[:id] = 9 if secs == 1
            elsif location[:id] == 9 && (away_for += secs) >= 5
              location[:id] = 10
            end
          end
          allow(trade).to receive(:caravan_present?) { location[:id] == 10 }
          expect { trade.close_out }.to raise_error(SystemExit)
          expect(messages).to include(a_string_matching(/come straight back to your caravan/))
          expect(outpost_lookups.first).to eq(['trader_outpost', 10])
        end
      }

      it 'picks the nearest outpost straight away from a known room (unchanged)' do
        location[:id] = 10
        expect(trade).not_to receive(:pause)
        expect { trade.close_out }.to raise_error(SystemExit)
        expect(outpost_lookups.first).to eq(['trader_outpost', 10])
      end
    end

    describe '#wait_for_known_room_at_caravan' do
      it "does not wait for a caravan whose look isn't known, which could never match" do
        trade.instance_variable_set(:@caravan, OpenStruct.new)
        allow(trade).to receive(:pause) { |secs| location[:id] = 9 if secs == 1 }
        expect(trade).not_to receive(:caravan_present?)
        trade.wait_for_known_room_at_caravan
        expect(location[:id]).to eq(9)
      end

      it 'returns straight away from a known room, without looking for the caravan (unchanged)' do
        location[:id] = 10
        expect(trade).not_to receive(:pause)
        expect(trade).not_to receive(:caravan_present?)
        trade.wait_for_known_room_at_caravan
        expect(messages).to be_empty
      end
    end

    describe '#recall_caravan?' do
      before do
        allow(DRC).to receive(:bput).and_return("You don't recall where you left your caravan.")
      end

      include_examples 'for both forms of unknown room', proc {
        it 'asks the game when the caravan was last seen in an unknown room' do
          trade.instance_variable_set(:@last_seen_caravan, [nil, Time.now])
          expect(DRC).to receive(:bput).with('recall caravan', anything).and_return("You don't recall where you left your caravan.")
          expect(trade.recall_caravan?).to be(false)
        end

        it 'asks the game when the caravan has never been seen' do
          trade.instance_variable_set(:@last_seen_caravan, [])
          expect(DRC).to receive(:bput).with('recall caravan', anything).and_return("You don't recall where you left your caravan.")
          expect(trade.recall_caravan?).to be(false)
        end

        it 'still trusts the game saying the caravan is right behind you' do
          allow(DRC).to receive(:bput).and_return('You seem to recall that you left your ox-drawn caravan right behind you.')
          expect(trade.recall_caravan?).to be(true)
        end
      }

      it 'skips the game check when the caravan was seen here moments ago (unchanged)' do
        location[:id] = 10
        trade.instance_variable_set(:@last_seen_caravan, [10, Time.now])
        expect(DRC).not_to receive(:bput)
        expect(trade.recall_caravan?).to be(true)
      end

      it 'asks the game when the caravan was seen in another room (unchanged)' do
        location[:id] = 10
        trade.instance_variable_set(:@last_seen_caravan, [11, Time.now])
        expect(DRC).to receive(:bput).with('recall caravan', anything)
        trade.recall_caravan?
      end
    end

    describe '#wait_for_caravan' do
      before do
        trade.instance_variable_set(:@caravan_being_led, false)
        allow(trade).to receive(:pause)
      end

      include_examples 'for both forms of unknown room', proc {
        it 'waits for the caravan when it was last seen in an unknown room' do
          trade.instance_variable_set(:@last_seen_caravan, [nil, Time.now])
          Flags['caravan-arrived'] = nil
          allow(trade).to receive(:pause) { Flags['caravan-arrived'] = true }
          trade.wait_for_caravan
          expect(trade).to have_received(:pause).at_least(:once)
          expect(Flags['caravan-arrived']).to be_falsey
        end
      }

      it 'returns straight away when the caravan was seen here moments ago (unchanged)' do
        location[:id] = 10
        trade.instance_variable_set(:@last_seen_caravan, [10, Time.now])
        expect(trade).not_to receive(:pause)
        trade.wait_for_caravan
      end

      # Another script walked you off as you stepped out of the caravan at the
      # Leth ferry dock, so its arrival never came and the script waited for it
      # for over a day.
      context 'when the caravan never catches up' do
        let(:clock) { { now: Time.at(1_000_000) } }

        def waited
          clock[:now] - Time.at(1_000_000)
        end

        before do
          location[:id] = 10
          trade.instance_variable_set(:@last_seen_caravan, [11, Time.at(0)])
          Flags['caravan-arrived'] = nil
          allow(Time).to receive(:now) { clock[:now] }
          allow(trade).to receive(:pause) do |secs|
            clock[:now] += secs
            raise 'wait_for_caravan never gave up' if waited > 1200
          end
          allow(trade).to receive(:caravan_check?).and_return(false)
        end

        it 'looks for it the way track_caravan does once CARAVAN_CATCH_UP_WAIT is up' do
          looked_after = nil
          allow(trade).to receive(:track_caravan) { looked_after = waited }
          trade.wait_for_caravan
          expect(looked_after).to be > Trade::CARAVAN_CATCH_UP_WAIT
          expect(looked_after).to be < Trade::CARAVAN_CATCH_UP_WAIT + 1
        end

        it "stops the script with track_caravan's message when it still isn't found" do
          allow(trade).to receive(:caravan_exists?).and_return(true)
          allow(trade).to receive(:echo)
          expect { trade.wait_for_caravan }.to raise_error(SystemExit)
          expect(messages.last).to include("Your caravan still isn't here")
        end

        it 'does not look for a caravan that catches up within the wait (unchanged)' do
          allow(trade).to receive(:pause) do |secs|
            clock[:now] += secs
            Flags['caravan-arrived'] = true if waited >= 30
          end
          expect(trade).not_to receive(:track_caravan)
          trade.wait_for_caravan
        end
      end
    end

    describe '#return_to_caravan' do
      before do
        allow(DRCT).to receive(:walk_to).and_return(true)
      end

      include_examples 'for both forms of unknown room', proc {
        it 'carries on when the caravan, last seen in an unknown room, is right here' do
          trade.instance_variable_set(:@last_seen_caravan, [nil, Time.now])
          allow(trade).to receive(:caravan_check?).and_return(true)
          expect(DRCT).not_to receive(:walk_to)
          expect { trade.return_to_caravan }.not_to raise_error
        end

        it 'stops when the caravan was last seen in an unknown room and is not here' do
          trade.instance_variable_set(:@last_seen_caravan, [nil, Time.now])
          allow(trade).to receive(:caravan_check?).and_return(false)
          expect { trade.return_to_caravan }.to raise_error(SystemExit)
          expect(messages).to include(a_string_matching(/Lost track of the caravan/))
        end

        it 'walks back to a known last-seen room (unchanged)' do
          trade.instance_variable_set(:@last_seen_caravan, [10, Time.now])
          expect(DRCT).to receive(:walk_to).with(10)
          trade.return_to_caravan
        end
      }

      it 'stops from a known room when the caravan was last seen in an unknown room and is not here' do
        location[:id] = 10
        trade.instance_variable_set(:@last_seen_caravan, [nil, Time.now])
        allow(trade).to receive(:caravan_check?).and_return(false)
        expect(DRCT).not_to receive(:walk_to)
        expect { trade.return_to_caravan }.to raise_error(SystemExit)
      end

      it 'stays put when already in the last-seen room (unchanged)' do
        location[:id] = 10
        trade.instance_variable_set(:@last_seen_caravan, [10, Time.now])
        expect(DRCT).not_to receive(:walk_to)
        trade.return_to_caravan
      end

      # A fresh @last_seen_caravan ([]) means the caravan hasn't been seen in
      # your room since the script started. That is not an unknown room, so
      # return_to_caravan keeps its old no-op: nothing to walk back to.
      [[:known, 10], [:unknown, nil]].each do |label, id|
        it "does nothing when the caravan has never been seen (#{label} room, unchanged)" do
          location[:id] = id
          trade.instance_variable_set(:@last_seen_caravan, [])
          allow(trade).to receive(:caravan_check?).and_return(false)
          expect(DRCT).not_to receive(:walk_to)
          expect { trade.return_to_caravan }.not_to raise_error
          expect(messages).to be_empty
        end
      end

      it 'walks back from another known room (unchanged)' do
        location[:id] = 11
        trade.instance_variable_set(:@last_seen_caravan, [10, Time.now])
        expect(DRCT).to receive(:walk_to).with(10)
        trade.return_to_caravan
      end
    end
  end

  # Issue #7679: since the 2026-03-22 mapdb update, the only map route between
  # Therengia's east (Therenborough, Langenfirth, Riverhaven) and west
  # (Fornsted, Hvaral, Muspar'i) climbs Ker'Leor's fallen tree and fallen
  # trunk. You climb over; the caravan can't follow, and the script waited for
  # it forever. The map below keeps that shape: Fornsted is the nearest outpost
  # to Therenborough, but only over the tree and trunk. Room is the map, and
  # Map.dijkstra skips an exit with no timeto, as Lich's does, so the real
  # forbid_certain_transport and restore_certain_transport decide what the
  # caravan can reach.
  describe "Therengia split by Ker'Leor's fallen tree" do
    # [from, to, way there, way back, time]
    let(:edges) do
      [[3155, 3407, 'east', 'west', 13.0],
       [3155, 386, 'south', 'north', 17.0],
       [3155, 3640, 'northwest', 'southeast', 1.0],
       [3640, 3641, 'climb fallen tree', 'climb fallen tree', 0.2],
       [3641, 3647, 'north', 'south', 1.0],
       [3647, 3648, 'climb fallen trunk', 'climb fallen trunk', 0.2],
       [3648, 3693, 'west', 'east', 1.0],
       [3693, 3751, 'north', 'south', 10.0],
       [3751, 14_282, 'go barge', 'go barge', 800.0]]
    end
    let(:rooms) do
      map = Hash.new { |all, id| all[id] = OpenStruct.new(id: id, wayto: {}, timeto: {}) }
      edges.each do |from, to, there, back, time|
        map[from].wayto[to.to_s] = there
        map[from].timeto[to.to_s] = time
        map[to].wayto[from.to_s] = back
        map[to].timeto[from.to_s] = time
      end
      map
    end
    let(:outposts) do
      { 'Therenborough' => 3155, 'Langenfirth' => 3407, 'Riverhaven' => 386,
        'Fornsted' => 3693, 'Hvaral' => 3751, "Muspar'i" => 14_282 }
    end
    let(:location) { { id: 3155 } }
    let(:clock) { { now: Time.at(1_000_000) } }
    # The contracts in your contract container, in order.
    let(:held) { [] }
    let(:dropped) { [] }
    let(:messages) { [] }

    def contract(from, to, expires_after: nil, presented: true)
      OpenStruct.new(origin_town: from, destination_town: to, expired: false, expires_after: expires_after, presented: presented)
    end

    def destination_town
      outposts.key(trade.instance_variable_get(:@current_caravan_destination))
    end

    before do
      allow(Room).to receive(:[]) { |id| rooms[id.to_i] }
      allow(Room).to receive(:current) { rooms[location[:id]] }
      allow(Map).to receive(:dijkstra) do |source, _destination = nil|
        distances = { source => 0 }
        previous = {}
        queue = [source]
        until queue.empty?
          here = queue.min_by { |id| distances[id] }
          queue.delete(here)
          rooms[here].wayto.each_key do |key|
            time = rooms[here].timeto[key]
            next unless time

            there = key.to_i
            next if distances[there] && distances[there] <= distances[here] + time

            distances[there] = distances[here] + time
            previous[there] = here
            queue << there
          end
        end
        [previous, distances]
      end
      # Like the real one: closest first, rooms it can't reach dropped.
      allow(DRCT).to receive(:sort_destinations) do |ids|
        _previous, distances = Map.dijkstra(Room.current.id)
        ids.map(&:to_i).select { |id| distances[id] }.sort_by { |id| distances[id] }
      end
      allow(Time).to receive(:now) { clock[:now] }
      allow(trade).to receive(:pause) do |secs = 1|
        clock[:now] += secs
        raise 'waiting forever' if clock[:now] - Time.at(1_000_000) > 86_400

        held.each { |c| c.expired = true if c.expires_after && clock[:now] - Time.at(1_000_000) >= c.expires_after }
      end
      allow(trade).to receive(:gather_contracts) { trade.instance_variable_set(:@held_contracts, held.dup) }
      allow(trade).to receive(:find_crates)
      in_hand = nil
      allow(DRC).to receive(:bput) do |command, *_|
        if (ordinal = command[/^get my (\w+) contract/, 1])
          in_hand = held.delete_at($ORDINALS.index(ordinal))
        elsif command == 'drop my contract'
          dropped << in_hand
        end
        'You get'
      end
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(trade).to receive(:echo)
      allow(trade).to receive(:close_out) { exit }

      towns = outposts.to_h do |name, id|
        [name, { 'trader_outpost' => { 'id' => id }, 'shipment_clerk' => { 'id' => id }, 'trade_minister' => { 'id' => id } }]
      end
      trade.instance_variable_set(:@town_data, towns)
      trade.instance_variable_set(:@trading_towns, {})
      trade.instance_variable_set(:@force_contract_from, [])
      trade.instance_variable_set(:@inconvenient_towns, ['Dirge', 'Riverhaven', "Muspar'i", 'Leth Deriel', 'Ain Ghazal'])
      trade.instance_variable_set(:@emergency_delivery_town, nil)
      trade.instance_variable_set(:@closeup, nil)
      trade.instance_variable_set(:@time_to_end, nil)
    end

    # What run does at an outpost before setting off.
    def plan_next_leg
      trade.mark_towns
      trade.check_for_emergency_delivery
      trade.set_next_outpost
    end

    describe '#forbid_certain_transport' do
      it 'takes out the fallen tree and trunk both ways, and restore_certain_transport puts them back' do
        trade.forbid_certain_transport
        expect([rooms[3640].timeto['3641'], rooms[3641].timeto['3640'],
                rooms[3647].timeto['3648'], rooms[3648].timeto['3647']]).to all(be_nil)
        Trade.restore_certain_transport
        expect([rooms[3640].timeto['3641'], rooms[3641].timeto['3640'],
                rooms[3647].timeto['3648'], rooms[3648].timeto['3647']]).to all(eq(0.2))
      end
    end

    describe '#set_next_outpost' do
      it 'heads for Langenfirth, not the nearer Fornsted that only the tree reaches' do
        held.push(contract('Therenborough', 'Fornsted'), contract('Riverhaven', 'Langenfirth'))
        plan_next_leg
        expect(destination_town).to eq('Langenfirth')
      end

      it 'still trades across the west: from Fornsted it heads for Hvaral' do
        location[:id] = 3693
        held.push(contract('Fornsted', 'Hvaral'))
        plan_next_leg
        expect(destination_town).to eq('Hvaral')
      end

      context 'when every contract you hold is for the other half' do
        before do
          held.push(contract('Therenborough', 'Fornsted', expires_after: 1800),
                    contract('Langenfirth', 'Hvaral'),
                    contract('Riverhaven', "Muspar'i"))
        end

        it 'waits at the outpost for one to expire, drops it, then picks the town whose minister is free again' do
          plan_next_leg
          expect(messages).to include(a_string_matching(/can't reach any town you hold a contract for/))
          expect(dropped.map(&:destination_town)).to eq(['Fornsted'])
          expect(held.map(&:destination_town)).to eq(%w[Hvaral Muspar'i])
          expect(destination_town).to eq('Therenborough')
          expect(clock[:now] - Time.at(1_000_000)).to be_between(1800, 2100)
        end

        it 'drops a contract that has already expired without waiting' do
          held.first.expired = true
          plan_next_leg
          expect(trade).not_to have_received(:pause)
          expect(destination_town).to eq('Therenborough')
        end

        it 'when closing up, waits for them all to expire and then returns the caravan' do
          held.each_with_index { |c, i| c.expires_after = 600 * (i + 1) }
          trade.instance_variable_set(:@closeup, true)
          expect { plan_next_leg }.to raise_error(SystemExit)
          expect(trade).to have_received(:close_out)
          expect(dropped.size).to eq(3)
        end

        it 'notices the time limit passing while it waits' do
          trade.instance_variable_set(:@time_to_end, clock[:now] + 600)
          held.each { |c| c.expires_after = 3600 }
          expect { plan_next_leg }.to raise_error(SystemExit)
          expect(trade.instance_variable_get(:@closeup)).to be(true)
        end
      end

      # Its text says it "has yet to be presented" to the clerk that issued it,
      # and the clerk it's for hands it back ("Nope, not for us."). Counted as
      # a delivery there, it kept the caravan at that clerk's outpost.
      context 'with a contract whose goods were never loaded' do
        let(:unloaded) { contract('Riverhaven', 'Langenfirth', presented: false, expires_after: 3600) }

        before { location[:id] = 3407 }

        it 'leaves the town the contract is for' do
          held.push(unloaded, contract('Langenfirth', 'Therenborough'))
          plan_next_leg
          expect(destination_town).to eq('Therenborough')
        end

        it 'still counts it against the minister that issued it' do
          held.push(unloaded)
          trade.mark_towns
          towns = trade.instance_variable_get(:@trading_towns)
          expect(towns['Riverhaven']['contracts_from']).to eq(1)
          expect(towns['Langenfirth']['contracts_to']).to eq(0)
        end

        it 'when closing up, returns the caravan rather than wait for the contract to expire' do
          held.push(unloaded)
          trade.instance_variable_set(:@closeup, true)
          expect { plan_next_leg }.to raise_error(SystemExit)
          expect(trade).to have_received(:close_out)
          expect(trade).not_to have_received(:pause)
        end
      end

      it 'does not wait with no contract to expire, and reports the error as before' do
        trade.instance_variable_set(:@force_contract_from, %w[Therenborough Langenfirth Riverhaven])
        plan_next_leg
        expect(trade).not_to have_received(:pause)
        expect(trade.instance_variable_get(:@current_caravan_destination)).to be_nil
        expect(messages).to include(a_string_matching(/encountered an error/))
      end
    end

    describe '#check_for_emergency_delivery' do
      it "doesn't count contracts for Muspar'i, which the caravan can't reach from the east" do
        3.times { held.push(contract('Therenborough', "Muspar'i")) }
        trade.mark_towns
        trade.check_for_emergency_delivery
        expect(trade.instance_variable_get(:@emergency_delivery_town)).to be_nil
      end

      it 'still calls an emergency for Riverhaven' do
        3.times { held.push(contract('Langenfirth', 'Riverhaven')) }
        trade.mark_towns
        trade.check_for_emergency_delivery
        expect(trade.instance_variable_get(:@emergency_delivery_town)).to eq('Riverhaven')
      end

      it "doesn't call an emergency for Fornsted however many you hold for it" do
        2.times { held.push(contract('Langenfirth', 'Fornsted')) }
        trade.mark_towns
        trade.check_for_emergency_delivery
        expect(trade.instance_variable_get(:@emergency_delivery_town)).to be_nil
      end

      # From Riverhaven, the western outposts have no distance at all. They
      # must drop out rather than be compared with the ones that do.
      it 'heads for the emergency town by way of the outposts the caravan can reach' do
        3.times { held.push(contract('Langenfirth', 'Riverhaven')) }
        location[:id] = 3407
        plan_next_leg
        # Therenborough is on the way and its minister has a contract for you.
        expect(destination_town).to eq('Therenborough')
      end
    end

    describe '#take_caravan_to' do
      let(:steps) { [] }

      before do
        trade.instance_variable_set(:@caravan, OpenStruct.new(adjective: 'ox-drawn', noun: 'caravan'))
        trade.instance_variable_set(:@last_seen_caravan, [])
        trade.instance_variable_set(:@step_toggle, 0)
        %i[be_outside_caravan wait_for_known_room_at_caravan track_caravan save_caravan_position
           training_cleanup wait_for_caravan walk_training].each { |name| allow(trade).to receive(name) }
        allow(trade).to receive(:command_caravan?).and_return(true)
        allow(trade).to receive(:caravan_check?).and_return(true)
        allow(trade).to receive(:handle_special_room?).and_return(false)
        allow(trade).to receive(:step) do |dir|
          steps << dir
          raise 'take_caravan_to is spinning' if steps.size > 20

          location[:id] = rooms[location[:id]].wayto.key(dir).to_i
        end
      end

      it 'stops with a message, without the caravan following, when it has no way to the room' do
        expect(trade).not_to receive(:command_caravan?).with('follow')
        expect { trade.take_caravan_to(3693) }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to include(a_string_matching(/no way to room 3693/))
      end

      it 'walks the west without the tree: Fornsted to Hvaral' do
        location[:id] = 3693
        trade.take_caravan_to(3751)
        expect(steps).to eq(['north'])
        expect(location[:id]).to eq(3751)
      end
    end
  end
end
