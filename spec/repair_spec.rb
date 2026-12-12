require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

# Load the Repair class without executing repair.lic's top-level code. The
# shared game doubles (DRCC.get_crafting_item / stow_crafting_item, DRCI, etc.)
# come from test/test_harness.rb via spec_helper -- per the spec_helper header,
# they must never be reopened here; examples override them with `allow(...)`.
load_lic_class('repair.lic', 'Repair')

# A `;repair ...` run started the way Lich starts it: Repair.new with the words
# in $script_vars, parsed like lich-5's ArgParser. Only what the script reaches
# out to is stubbed: the game (DRC.bput, fput, pause), walking, the bank, the
# item helpers it calls (DRCI), the gear (EquipmentManager), the settings and
# data/base-town.yaml. Every step is read back in order.
#
# The repairer is modelled as a counter: each item given (DRCI.give_item?)
# leaves a ticket, and each ticket handed in ("give Catrox") brings that item
# back into the right hand.
RSpec.shared_context 'a ;repair run' do
  let(:town_data) { YAML.load_file(File.expand_path('../data/base-town.yaml', __dir__), aliases: true) }

  # Gear as EquipmentManager#items gives it. The shield is marked skip_repair.
  let(:mortar) { OpenStruct.new(adjective: 'stone', name: 'mortar', short_regex: /\bstone.*\bmortar/i, skip_repair: false) }
  let(:hauberk) { OpenStruct.new(adjective: 'mail', name: 'hauberk', short_regex: /\bmail.*\bhauberk/i, skip_repair: false) }
  let(:shield) { OpenStruct.new(adjective: 'target', name: 'shield', short_regex: /\btarget.*\bshield/i, skip_repair: true) }
  let(:gear) { [mortar, hauberk, shield] }

  # <Character>-setup.yaml: a three-hour repair_timer.
  let(:settings) do
    OpenStruct.new(hometown: 'Crossing', repair_timer: 10_800, repair_withdrawal_amount: 20_000,
                   crafting_container: 'backpack', crafting_items_in_container: [], sort_auto_head: true)
  end
  let(:last_repair) { Time.now - (4 * 3600) }

  let(:steps) { [] }
  let(:snaps) { [] }
  let(:messages) { [] }
  # Items at the repairer, oldest first: one ticket each.
  let(:at_repairer) { [] }
  # Names a plain get does not find.
  let(:missing) { [] }
  # Replies per game command, in order; none left is no reply ('').
  let(:game) { {} }

  let(:equipment) do
    double('EquipmentManager', items: gear).tap do |manager|
      allow(manager).to receive(:empty_hands) do
        step('empty hands')
        true
      end
      allow(manager).to receive(:get_item?) do |item|
        step("get #{item.adjective} #{item.name}")
        $right_hand = "#{item.adjective} #{item.name}"
        true
      end
      allow(manager).to receive(:return_held_gear) do
        step('return held gear')
        $right_hand = nil
        true
      end
    end
  end

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = Regexp.union(town_patterns.values)
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    $parse_args_model = true
    $test_data = OpenStruct.new(town: town_data,
                                crafting: { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8776, 'finisher-number' => 6 } } })
    UserVars.repair_timer_snap = last_repair
    $right_hand = nil
    $left_hand = nil

    allow(DRC).to receive(:get_town_name) { |text| town_patterns.find { |_town, pattern| pattern =~ text.to_s }&.first }
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(DRC).to receive(:bput) do |command, *patterns|
      step(command)
      answer(command, patterns)
    end
    allow(DRCT).to receive(:walk_to) do |room|
      step("walk to #{room}")
      true
    end
    allow(DRCM).to receive(:ensure_copper_on_hand) do |copper, _settings, town = nil|
      step("withdraw #{copper} copper in #{town}")
      true
    end
    allow(DRCI).to receive(:give_item?) do |repairer, item|
      step("give #{item} to #{repairer}")
      at_repairer << item
      true
    end
    allow(DRCI).to receive(:stow_item?) do |item|
      step("stow #{item}")
      $right_hand = nil
      true
    end
    allow(DRCI).to receive(:exists?) { |item| item.end_with?(' ticket') && at_repairer.any? }
    allow(DRCI).to receive(:get_item?) do |item, container = nil|
      step(container ? "get #{item} from #{container}" : "get #{item}")
      item.end_with?(' ticket') ? at_repairer.any? : !missing.include?(item)
    end
    allow(DRCI).to receive(:put_away_item?) do |item, container|
      step("put #{item} in #{container}")
      $right_hand = nil
      true
    end
    allow(DRCI).to receive(:get_item) { |item, container| step("get #{item} from #{container}") }
    allow(DRCC).to receive(:check_consumables) { |item, *_rest| step("check #{item}") }
    allow(EquipmentManager).to receive(:new).and_return(equipment)

    allow_any_instance_of(Repair).to receive(:get_settings).and_return(settings)
    allow_any_instance_of(Repair).to receive(:fput) { |_repair, command| step(command) }
    allow_any_instance_of(Repair).to receive(:pause) { |_repair, seconds| step("pause #{seconds}") }
  end

  after do
    $right_hand = nil
    $left_hand = nil
  end

  # Records a step, and the snap as it stood when the step was taken.
  def step(text)
    steps << text
    snaps << UserVars.repair_timer_snap
  end

  # The next reply to the command, matched the way DRC.bput matches. A ticket
  # LOOK says the item is ready; a bare "give <repairer>" hands the oldest
  # ticket in and puts its item in the right hand.
  def answer(command, patterns)
    line = Array(game[command]).shift
    line ||= 'Looking at the ticket you see it is for an item.  You recall that it should be ready by now.' if command == 'look at my ticket'
    if (repairer = command[/\Agive (\w+)\z/, 1]) && at_repairer.any?
      $right_hand = at_repairer.shift
      line ||= "#{repairer} takes your ticket"
    end
    hit = patterns.flatten.lazy.map { |pattern| line.to_s.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.find(&:itself)
    hit ? hit[0] : ''
  end

  def run_repair(words = '')
    $script_vars = ArgParserModel.script_vars(words)
    Repair.new
  end
end

RSpec.describe Repair do
  # The methods under test read only @disciplines / @settings (build_tool_lists)
  # and @toolbelts_list / @toolset_list / @bag / @bag_items (smart_get/stow), so
  # a bare allocated instance with those injected isolates the belt logic.
  let(:repair) { Repair.allocate }

  # Real discipline order from Repair#initialize; the new sub-discipline belts
  # (carving/shaping/tinkering) live between forging and outfitting.
  let(:disciplines) { %w[forging tinkering carving shaping outfitting alchemy enchanting engineering] }

  # lich-5 DRC.get_town_name (common.rb:684) over an excerpt of
  # $HOMETOWN_REGEX_MAP (drvariables.rb:236): the first town whose pattern
  # matches the text, else nil.
  let(:town_patterns) do
    {
      'Crossing'      => /^(cross(ing)?)$/i,
      'Leth Deriel'   => /^(leth( deriel)?)$/i,
      'Shard'         => /^(shard)$/i,
      'Riverhaven'    => /^(river|haven|riverhaven)$/i,
      'Therenborough' => /^(theren(borough)?)$/i,
      'Langenfirth'   => /^(lang(enfirth)?)$/i,
      "Mer'Kresh"     => /^(mer'?kresh)$/i,
      'Hibarnhvidar'  => /^(hib(arnhvidar)?)$/i,
      'Fang Cove'     => /^(fang( cove)?)$/i
    }
  end

  # ;repair with no words: every gear item not marked skip_repair, handed in
  # and collected at the repair town's repairer, on repair_timer.
  describe 'the full run (;repair)' do
    include_context 'a ;repair run'

    it "hands every gear item not marked skip_repair to the town's repairer, collects them, then sorts" do
      expect { run_repair }.not_to raise_error

      expect(steps).to eq([
                            'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            'get stone mortar', 'give stone mortar to Catrox', 'stow Catrox ticket',
                            'get mail hauberk', 'give mail hauberk to Catrox', 'stow Catrox ticket',
                            'walk to 19093',
                            'get Catrox ticket', 'look at my ticket', 'give Catrox', 'return held gear',
                            'get Catrox ticket', 'look at my ticket', 'give Catrox', 'return held gear',
                            'get Catrox ticket',
                            'sort auto head'
                          ])
      expect(messages).to be_empty
    end

    it 'stops with a message, sending nothing to the game, while repair_timer has not run out' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair }.to raise_error(SystemExit)
      expect(messages).to eq(["Last repair was 60 minutes ago, which is less than your repair_timer settings\n" \
                              'Currently set to repair only once every 180 minutes. Run with arg force_repair to repair anyways.'])
      expect(steps).to eq(['empty hands'])
    end

    it 'runs with force_repair although repair_timer has not run out' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair('force_repair') }.not_to raise_error
      expect(steps).to include('give stone mortar to Catrox', 'give mail hauberk to Catrox')
    end

    # crossing-repair repairs on a blank repair_timer only when forced (or the
    # heuristic says so); merging the two scripts settles on that (ledger D6).
    it 'runs every time when repair_timer is not set' do
      settings.repair_timer = nil
      UserVars.repair_timer_snap = Time.now

      expect { run_repair }.not_to raise_error
      expect(steps).to include('give stone mortar to Catrox')
    end

    it 'remembers the town while the items are out, and forgets it once it collects' do
      town_while_out = nil
      allow(DRCI).to receive(:stow_item?) { town_while_out = UserVars.last_repair_town }

      run_repair
      expect(town_while_out).to eq('Crossing')
      expect(UserVars.last_repair_town).to be_nil
    end

    # training-manager (repair_every) counts a forced run as finished only when
    # UserVars.repair_timer_snap changed during it, so a repair script must
    # write it at the end of a finished run. repair.lic writes it before the
    # first item is handed in (ledger B6); spec/support's default-use examples
    # hold a script that replaces crossing-repair to the rule.
    it 'writes UserVars.repair_timer_snap only at the end of a finished run' do
      pending 'repair.lic writes it as the run starts (ledger B6)'
      run_repair

      give = steps.index('give stone mortar to Catrox')
      expect(snaps[give]).to eq(last_repair)
    end
  end

  # ;repair drop_off [words]: hand in only; the tickets are collected later
  # with pick_up.
  describe 'drop_off' do
    include_context 'a ;repair run'

    it 'hands the gear in, keeps the tickets, and remembers the town for pick_up' do
      expect { run_repair('drop_off') }.not_to raise_error

      expect(steps).to eq([
                            'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            'get stone mortar', 'give stone mortar to Catrox', 'stow Catrox ticket',
                            'get mail hauberk', 'give mail hauberk to Catrox', 'stow Catrox ticket'
                          ])
      expect(UserVars.last_repair_town).to eq('Crossing')
    end

    it 'hands in only the items named' do
      run_repair('drop_off mortar')
      expect(steps.grep(/^give /)).to eq(['give mortar to Catrox'])
    end

    it 'is held to repair_timer like the full run when no items are named' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair('drop_off') }.to raise_error(SystemExit)
      expect(steps.grep(/^give /)).to be_empty
    end
  end

  # ;repair pick_up: collect the tickets of the last drop-off.
  describe 'pick_up' do
    include_context 'a ;repair run'

    it 'goes to the repairer of the town of the last drop-off, collects every ticket, then sorts' do
      UserVars.last_repair_town = 'Shard'
      at_repairer.push('stone mortar', 'mail hauberk')

      expect { run_repair('pick_up') }.not_to raise_error

      expect(steps).to eq([
                            'empty hands',
                            'walk to 19270',
                            'get Ylono ticket', 'look at my ticket', 'give Ylono', 'return held gear',
                            'get Ylono ticket', 'look at my ticket', 'give Ylono', 'return held gear',
                            'get Ylono ticket',
                            'sort auto head'
                          ])
    end

    it "goes to the hometown's repairer when no drop-off town is remembered" do
      at_repairer.push('stone mortar')

      run_repair('pick_up')
      expect(steps).to include('walk to 19093', 'give Catrox')
    end

    it 'stops before walking anywhere when no ticket is carried' do
      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      expect(steps).to eq(['empty hands'])
    end

    it 'waits 30 seconds between looks until the ticket says the item should be ready' do
      at_repairer.push('stone mortar')
      game['look at my ticket'] = ['Looking at the Catrox ticket you see it is for a stone mortar.  You recall that your mortar should be ready any moment now.',
                                   'Looking at the Catrox ticket you see it is for a stone mortar.  You recall that your mortar should be ready by now.']

      run_repair('pick_up')
      expect(steps).to include('look at my ticket', 'pause 30', 'look at my ticket', 'give Catrox')
    end
  end

  # ;repair self_repair [words]: wire brush and oil, where the character
  # stands, with no repairer.
  describe 'self_repair' do
    context 'from the command line' do
      include_context 'a ;repair run'

      before do
        settings.forging_tools = ['hammer']
        game['rub my hammer with my wire brush'] = ['Roundtime', 'not damaged enough']
        game['pour my oil on my hammer'] = ['Roundtime']
      end

      it 'brushes and oils each tool until it is not damaged enough, without going to the repairer' do
        expect { run_repair('forging self_repair') }.not_to raise_error

        expect(steps).to eq([
                              'empty hands',
                              'withdraw 20000 copper in Crossing', 'walk to 1', 'check oil', 'check wire brush',
                              'get hammer from backpack',
                              'get wire brush from backpack', 'rub my hammer with my wire brush', 'put wire brush in backpack',
                              'get oil from backpack', 'pour my oil on my hammer', 'put oil in backpack',
                              'get wire brush from backpack', 'rub my hammer with my wire brush', 'put wire brush in backpack',
                              'put hammer in backpack'
                            ])
      end

      it 'does not remember a town for pick_up' do
        run_repair('forging self_repair')
        expect(UserVars.last_repair_town).to be_nil
      end
    end

    context 'one item' do
      let(:replies) { [] }
      let(:commands) { [] }

      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        # base-crafting.yaml blacksmithing entries carry these keys
        repair.instance_variable_set(:@craft_data, { 'finisher-room' => 8_775, 'finisher-number' => 7 })
        allow(DRC).to receive(:message)
        allow(DRCI).to receive(:get_item)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCC).to receive(:check_consumables)
        allow(repair).to receive(:smart_stow_gear)
        allow(repair).to receive(:set_immune)
        # One reply per command, in order; a guard turns an endless loop into a failure.
        allow(DRC).to receive(:bput) do |command, *_patterns|
          commands << command
          raise 'self_repair still sending commands after 100' if commands.size > 100

          replies.shift || ''
        end
      end

      it 'stops with the item stowed once the game says it is not damaged enough' do
        replies.push('Roundtime', 'Roundtime', 'not damaged enough')
        repair.self_repair('hammer')
        expect(commands).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer', 'rub my hammer with my wire brush'])
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end

      # Bug B2: the 'Pour what' branch read an undefined local `info`.
      it "fetches more oil from the town's finisher on 'Pour what' and pours it" do
        replies.push('Roundtime', 'Pour what', 'Roundtime', 'not damaged enough')
        repair.self_repair('hammer')
        expect(DRCC).to have_received(:check_consumables).with('oil', 8_775, 7, 'backpack', [], nil)
        expect(commands).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer', 'pour my oil on my hammer', 'rub my hammer with my wire brush'])
      end

      # Bug B3: DRC.bput returns '' when no pattern matches before its timeout,
      # which no branch handled, so the loop repeated forever.
      it 'gives up on the item with a message when a command gets no reply it knows' do
        repair.self_repair('hammer')
        expect(commands).to eq(['rub my hammer with my wire brush'])
        expect(DRC).to have_received(:message).with('No reply to: rub my hammer with my wire brush. Moving to the next item.')
        expect(DRCI).to have_received(:put_away_item?).with('wire brush', 'backpack')
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end

      it 'gives up on the item with a message after 20 brush-and-oil passes' do
        replies.concat(['Roundtime'] * 100)
        repair.self_repair('hammer')
        expect(commands.size).to eq(40)
        expect(DRC).to have_received(:message).with('hammer is still not repaired after 20 passes. Moving to the next item.')
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end
    end

    describe 'immunity after Proper Forging Tool Care' do
      # Bug B7: the script never set up UserVars.immune_list (only lich-5's
      # DRCC.repair_own_tools does), so is_immune? crashed outside Lich and, in
      # Lich (where nil answers every method), immunity was never stored for a
      # character without that list.
      it 'reports no immunity when no list exists yet' do
        expect(repair.is_immune?('hammer')).to be false
      end

      it 'records the item for about two hours when its own flag fired' do
        Flags['repair-proper-repair'] = true
        repair.set_immune('hammer')
        expect(UserVars.immune_list['hammer']).to be_within(5).of(Time.now + 7000)
        expect(repair.is_immune?('hammer')).to be true
        expect(Flags['repair-proper-repair']).to be false
      end

      it 'drops expired entries and keeps current ones' do
        UserVars.immune_list = { 'hammer' => Time.now - 10, 'tongs' => Time.now + 600 }
        expect(repair.is_immune?('hammer')).to be false
        expect(repair.is_immune?('tongs')).to be true
        expect(UserVars.immune_list.keys).to eq(['tongs'])
      end

      # Bug A7: workorders and mining-buddy set 'proper-repair' for their own
      # repairs; this script must read only its own flag.
      it "ignores the 'proper-repair' flag other scripts use" do
        Flags['proper-repair'] = true
        repair.set_immune('hammer')
        expect(repair.is_immune?('hammer')).to be false
        expect(Flags['proper-repair']).to be true
      end

      # Any run reads the list, a shop run too: it then finds no ticket to
      # collect and stops there.
      context 'from the command line' do
        include_context 'a ;repair run'

        it 'skips an item that is still immune, and says so when nothing is left' do
          settings.forging_tools = ['hammer']
          UserVars.immune_list = { 'hammer' => Time.now + 600 }

          expect { run_repair('forging') }.to raise_error(SystemExit)
          expect(messages).to include('All items queued for repair remain immune to damage, exiting')
          expect(steps.grep(/hammer/)).to be_empty
        end
      end
    end
  end

  # ;repair <discipline>: the tools in <discipline>_tools.
  describe 'disciplines' do
    context 'from the command line' do
      include_context 'a ;repair run'

      before { settings.forging_tools = %w[hammer tongs] }

      it 'hands in the tools of the discipline from the crafting container, and puts them back there' do
        expect { run_repair('forging') }.not_to raise_error

        expect(steps).to eq([
                              'empty hands',
                              'withdraw 20000 copper in Crossing',
                              'walk to 19093',
                              'get hammer from backpack', 'give hammer to Catrox', 'stow Catrox ticket',
                              'get tongs from backpack', 'give tongs to Catrox', 'stow Catrox ticket',
                              'walk to 19093',
                              'get Catrox ticket', 'look at my ticket', 'give Catrox', 'put hammer in backpack',
                              'get Catrox ticket', 'look at my ticket', 'give Catrox', 'put tongs in backpack',
                              'get Catrox ticket'
                            ])
      end

      it 'ignores repair_timer, and leaves it alone' do
        UserVars.repair_timer_snap = snap = Time.now - 60

        expect { run_repair('forging') }.not_to raise_error
        expect(steps).to include('give hammer to Catrox')
        expect(UserVars.repair_timer_snap).to eq(snap)
      end
    end

    describe 'the items for the words given' do
      before(:each) do
        repair.instance_variable_set(:@disciplines, disciplines)
        allow(DRC).to receive(:message)
      end

      it "queues a discipline's tools and keeps the other words as item names" do
        repair.instance_variable_set(:@settings, OpenStruct.new(forging_tools: %w[hammer tongs]))
        expect(repair.build_list(%w[forging shield])).to eq(%w[hammer tongs shield])
      end

      # Bug B8: an unset <discipline>_tools put nil in the list, which became
      # "Missing , skipping".
      it 'says so and queues nothing for a discipline with no tools set' do
        repair.instance_variable_set(:@settings, OpenStruct.new(forging_tools: %w[hammer tongs]))
        expect(repair.build_list(%w[carving forging])).to eq(%w[hammer tongs])
        expect(DRC).to have_received(:message).with('No carving_tools in your settings, skipping carving.')
      end
    end

    describe 'the belts and toolsets read from the settings' do
      before(:each) { repair.instance_variable_set(:@disciplines, disciplines) }

      # Issue #1420: carving_belt/shaping_belt/tinkering_belt are new and usually
      # unset, so @settings.send('carving_belt') is nil. The list must exclude
      # those nils or smart_get_gear/smart_stow_gear crash on belt["items"].
      it 'excludes disciplines whose belt is unset (nil), leaving no nil holes' do
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_belt: { 'name' => 'forging belt', 'items' => ['hammer'] },
                                                   engineering_belt: { 'name' => 'engineering belt', 'items' => ['shaper'] }
                                                 ))
        toolbelts, = repair.build_tool_lists
        expect(toolbelts).not_to include(nil)
        expect(toolbelts).to contain_exactly(
          { 'name' => 'forging belt', 'items' => ['hammer'] },
          { 'name' => 'engineering belt', 'items' => ['shaper'] }
        )
      end

      it 'excludes disciplines whose tools are unset (nil)' do
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_tools: %w[hammer tongs]
                                                 ))
        _, toolsets = repair.build_tool_lists
        expect(toolsets).not_to include(nil)
        expect(toolsets).to eq([%w[hammer tongs]])
      end

      it 'includes a configured sub-discipline belt (carving_belt)' do
        carving = { 'name' => 'carving belt', 'items' => ['rasp'] }
        engineering = { 'name' => 'engineering belt', 'items' => ['shaper'] }
        repair.instance_variable_set(:@settings, OpenStruct.new(carving_belt: carving, engineering_belt: engineering))
        toolbelts, = repair.build_tool_lists
        expect(toolbelts).to contain_exactly(carving, engineering)
      end

      it 'returns two empty lists when nothing is configured' do
        repair.instance_variable_set(:@settings, OpenStruct.new)
        expect(repair.build_tool_lists).to eq([[], []])
      end
    end
  end

  # ;repair <item> ...: the items named, by belt, toolset, gear or a plain GET.
  describe 'items' do
    context 'from the command line' do
      include_context 'a ;repair run'

      it 'hands in the gear named and returns it through EquipmentManager' do
        expect { run_repair('mortar') }.not_to raise_error

        expect(steps).to eq([
                              'empty hands',
                              'withdraw 20000 copper in Crossing',
                              'walk to 19093',
                              'get stone mortar', 'give mortar to Catrox', 'stow Catrox ticket',
                              'walk to 19093',
                              'get Catrox ticket', 'look at my ticket', 'give Catrox', 'return held gear',
                              'get Catrox ticket'
                            ])
      end

      it 'ignores repair_timer, and leaves it alone' do
        UserVars.repair_timer_snap = snap = Time.now - 60

        run_repair('mortar')
        expect(steps).to include('give mortar to Catrox')
        expect(UserVars.repair_timer_snap).to eq(snap)
      end

      it 'skips an item it cannot get, hands in the rest, and lists what was missing at the end' do
        missing << 'lantern'

        expect { run_repair('lantern mortar') }.not_to raise_error
        expect(steps.grep(/^give .* to Catrox$/)).to eq(['give mortar to Catrox'])
        expect(messages).to eq(['Missing lantern, skipping', 'Missing listed gear item: lantern'])
      end
    end

    describe 'getting an item ready to hand in' do
      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        repair.instance_variable_set(:@toolset_list, [])
        allow(DRCC).to receive(:get_crafting_item)
      end

      it 'fetches a tool from the belt whose items include it' do
        belt = { 'name' => 'engineering belt', 'items' => ['shaper', 'carving knife'] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_get_gear('shaper')
        expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], belt, true)
      end

      it 'returns false for a nil gear_item without touching the belts' do
        repair.instance_variable_set(:@toolbelts_list, [])
        expect(repair.smart_get_gear(nil)).to be false
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      # End-to-end: a realistic config (only forging + engineering belts set) must
      # build a nil-free list and resolve a tool without a NoMethodError -- the
      # crash the #1420 nil-guard prevents.
      it 'resolves a tool end-to-end from a config with unset sub-belts, without crashing' do
        repair.instance_variable_set(:@disciplines, disciplines)
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_belt: { 'name' => 'forging belt', 'items' => ['hammer'] },
                                                   engineering_belt: { 'name' => 'engineering belt', 'items' => ['shaper'] }
                                                 ))
        toolbelts, toolsets = repair.build_tool_lists
        repair.instance_variable_set(:@toolbelts_list, toolbelts)
        repair.instance_variable_set(:@toolset_list, toolsets)
        expect { repair.smart_get_gear('shaper') }.not_to raise_error
        expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], hash_including('name' => 'engineering belt'), true)
      end

      # A longer name than the belt entry (a full item name typed on the command
      # line) used to miss the belt and fall through to a bare GET.
      it 'finds the belt entry inside a longer item name and gets the tool by the name given' do
        belt = { 'name' => 'apron', 'items' => %w[bowl mortar] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        repair.smart_get_gear('purpleheart bowl')
        expect(DRCC).to have_received(:get_crafting_item).with('purpleheart bowl', 'backpack', [], belt, true)
      end

      it 'finds the toolset entry inside a longer item name and gets the tool from the crafting container' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [%w[bowl mortar]])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('purpleheart bowl')).to be true
        expect(DRCI).to have_received(:get_item?).with('purpleheart bowl', 'backpack')
      end

      # lich-5's DRCC.get_crafting_item and stow_crafting_item put the name into
      # a regexp unescaped (common-crafting.rb, v5.25.1), so a name that is not
      # a valid regexp must not be handed to them even when it holds a belt entry.
      it 'does not hand a name lich-5 cannot match to the belt, and gets it plainly' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod'] }])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCC).not_to have_received(:get_crafting_item)
        expect(DRCI).to have_received(:get_item?).with('rod (blue')
      end

      it 'does not hand a name lich-5 cannot match to a belt whose entry holds it' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod (blue)'] }])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      it 'gets worn gear whose name holds a belt entry from EquipmentManager, not from the belt' do
        hammer = OpenStruct.new(name: 'hammer', short_regex: /\blight.*\bhammer/i)
        equipmanager = double('EquipmentManager', items: [hammer], get_item?: true)
        repair.instance_variable_set(:@equipmanager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.smart_get_gear('light hammer')
        expect(equipmanager).to have_received(:get_item?).with(hammer)
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      # Bug B9: the item name went into a regexp unescaped. A toolset that does
      # not name the item makes the name reach the toolset match.
      it 'takes an item name holding regexp characters as plain text' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.instance_variable_set(:@toolset_list, [%w[tongs]])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCI).to have_received(:get_item?).with('rod (blue')
      end

      it 'does not read a dot in an item name as any character' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [%w[rodXblue]])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        repair.smart_get_gear('rod.blue')
        expect(DRCI).to have_received(:get_item?).with('rod.blue')
        expect(DRCI).not_to have_received(:get_item?).with('rodXblue', 'backpack')
      end

      # The old first check: a short name a toolset entry holds gets that entry
      # from the crafting container, before the inside-name fallback.
      it 'gets the toolset entry that holds a shorter name from the crafting container' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [['carving knife']])
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        repair.smart_get_gear('knife')
        expect(DRCI).to have_received(:get_item?).with('carving knife', 'backpack')
      end
    end

    describe 'putting an item back' do
      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@toolset_list, [])
        allow(DRCC).to receive(:stow_crafting_item)
      end

      it 'stows a tool into the belt whose items include it' do
        belt = { 'name' => 'forging belt', 'items' => %w[hammer tongs] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_stow_gear('hammer')
        expect(DRCC).to have_received(:stow_crafting_item).with('hammer', 'backpack', belt)
      end

      it 'returns true for a nil gear_item without touching the belts' do
        repair.instance_variable_set(:@toolbelts_list, [])
        expect(repair.smart_stow_gear(nil)).to be true
        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      context 'with the full name the item has in hand' do
        # A logged hand name (see base-crafting.yaml repair_replies comments)
        let(:hand_name) { 'large purpleheart bowl edged with ivory' }
        let(:equipmanager) { double('EquipmentManager', items: [], return_held_gear: false) }

        before(:each) do
          repair.instance_variable_set(:@equipmanager, equipmanager)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
        end

        # Bug A1: the setting name was matched against the hand name the wrong
        # way round, so a repaired tool was left in hand.
        it 'ties it back to the belt whose entry the name holds, by that entry' do
          belt = { 'name' => 'apron', 'items' => %w[bowl mortar] }
          repair.instance_variable_set(:@toolbelts_list, [belt])
          repair.smart_stow_gear(hand_name)
          expect(DRCC).to have_received(:stow_crafting_item).with('bowl', 'backpack', belt)
          expect(equipmanager).not_to have_received(:return_held_gear)
        end

        it 'puts it in the crafting container when a toolset entry names it' do
          repair.instance_variable_set(:@toolbelts_list, [])
          repair.instance_variable_set(:@toolset_list, [%w[bowl mortar]])
          repair.smart_stow_gear(hand_name)
          expect(DRCI).to have_received(:put_away_item?).with('bowl', 'backpack')
          expect(equipmanager).not_to have_received(:return_held_gear)
        end
      end

      it 'returns worn gear whose name holds a belt entry through EquipmentManager, not to the belt' do
        hammer = OpenStruct.new(name: 'hammer', short_regex: /\blight.*\bhammer/i)
        equipmanager = double('EquipmentManager', items: [hammer], return_held_gear: true)
        repair.instance_variable_set(:@equipmanager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.smart_stow_gear('light hammer')
        expect(equipmanager).to have_received(:return_held_gear)
        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      it 'takes an item name holding regexp characters as plain text' do
        equipmanager = double('EquipmentManager', items: [], return_held_gear: true)
        repair.instance_variable_set(:@equipmanager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.instance_variable_set(:@toolset_list, [%w[tongs]])
        expect { repair.smart_stow_gear('rod (blue') }.not_to raise_error
        expect(equipmanager).to have_received(:return_held_gear)
      end

      # The tie goes by the belt entry, which lich-5 can match; the name itself
      # (not a valid regexp) never reaches lich-5's unescaped belt match.
      it 'ties a name lich-5 cannot match back to its belt by the entry the name holds' do
        belt = { 'name' => 'forging belt', 'items' => ['rod'] }
        repair.instance_variable_set(:@equipmanager, double('EquipmentManager', items: []))
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_stow_gear('rod (blue')
        expect(DRCC).to have_received(:stow_crafting_item).with('rod', 'backpack', belt)
      end

      it 'does not hand a name lich-5 cannot match to a belt whose entry holds it' do
        equipmanager = double('EquipmentManager', items: [], return_held_gear: true)
        repair.instance_variable_set(:@equipmanager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod (blue)'] }])
        repair.smart_stow_gear('rod (blue')
        expect(DRCC).not_to have_received(:stow_crafting_item)
        expect(equipmanager).to have_received(:return_held_gear)
      end
    end

    describe 'a belt tool it cannot get' do
      let(:belt) { { 'name' => 'apron', 'items' => %w[bowl mortar] } }
      let(:catrox) { { 'name' => 'Catrox', 'id' => 19_093 } } # base-town.yaml Crossing

      before(:each) do
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.instance_variable_set(:@toolset_list, [])
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        allow(repair).to receive(:is_immune?).and_return(false)
        allow(repair).to receive(:verify_funds)
        allow(repair).to receive(:shop_repair)
        allow(DRC).to receive(:message)
        allow(DRCT).to receive(:walk_to)
      end

      # Bug A3: get_crafting_item was called without skip_exit, and lich-5
      # stops the script when it cannot get the tool unless skip_exit is true.
      it 'reports a tool it cannot get and goes on with the rest' do
        allow(DRCC).to receive(:get_crafting_item) do |name, _bag, _bag_items, _belt, skip_exit|
          raise SystemExit unless skip_exit

          name == 'mortar'
        end
        repair.repair_gear(%w[bowl mortar], catrox)
        expect(DRC).to have_received(:message).with('Missing bowl, skipping')
        expect(repair).to have_received(:shop_repair).with('mortar', catrox)
        expect(repair).not_to have_received(:shop_repair).with('bowl', anything)
      end
    end
  end

  # The town to repair in, for every mode.
  describe 'the town' do
    describe 'which town' do
      before(:each) do
        allow(DRC).to receive(:message)
        allow(DRC).to receive(:get_town_name) { |text| town_patterns.find { |_town, pattern| pattern =~ text }&.first }
        # Hara'jaal is a base-town.yaml key that lich-5's town map does not list.
        $test_data = OpenStruct.new(town: { 'Crossing' => {}, "Hara'jaal" => {}, 'Knife Clan' => {} })
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing'))
      end

      # Bug B1: the town was rebuilt with String#capitalize, which turns
      # Mer'Kresh into Mer'kresh and leaves the short forms the town argument
      # accepts (leth, theren, ...) as names base-town.yaml has no entry for.
      {
        'leth'   => 'Leth Deriel',
        'theren' => 'Therenborough',
        'lang'   => 'Langenfirth',
        'hib'    => 'Hibarnhvidar',
        'river'  => 'Riverhaven',
        'fang'   => 'Fang Cove',
        'cross'  => 'Crossing'
      }.each do |typed, town|
        it "reads the town argument '#{typed}' as #{town}" do
          expect(repair.resolve_town(typed)).to eq(town)
        end
      end

      it "keeps the hometown Mer'Kresh as Mer'Kresh" do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: "Mer'Kresh"))
        expect(repair.resolve_town(nil)).to eq("Mer'Kresh")
      end

      it 'accepts a town that lich-5 does not know when base-town.yaml has it under that exact name' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: "Hara'jaal"))
        expect(repair.resolve_town(nil)).to eq("Hara'jaal")
      end

      # The old capitalize-based reading turned 'knife clan' into Knife Clan;
      # lich-5's town map has no Knife Clan, so the base-town.yaml name is
      # matched without regard to letter case.
      it 'accepts a base-town.yaml name written in another letter case' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'knife clan'))
        expect(repair.resolve_town(nil)).to eq('Knife Clan')
      end

      it 'takes the town argument over the last drop-off town, repair_town and hometown' do
        UserVars.last_repair_town = 'Shard'
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Riverhaven', hometown: 'Crossing'))
        expect(repair.resolve_town('leth')).to eq('Leth Deriel')
      end

      it 'takes the last drop-off town over repair_town and hometown' do
        UserVars.last_repair_town = 'Shard'
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Riverhaven', hometown: 'Crossing'))
        expect(repair.resolve_town(nil)).to eq('Shard')
      end

      it 'takes repair_town over hometown, reading its short form' do
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'theren', hometown: 'Crossing'))
        expect(repair.resolve_town(nil)).to eq('Therenborough')
      end

      it 'names the setting and stops when a town setting is not a town' do
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Crosing', hometown: 'Crossing'))
        expect { repair.resolve_town(nil) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not identify town for repair_town: Crosing')
      end

      # The last drop-off town is read before repair_town and hometown, so a
      # value that is not a town would stop every later run. The old code
      # cleared it on the way out; this keeps that.
      it 'clears a last drop-off town that is not a town before stopping, so the next run falls back' do
        UserVars.last_repair_town = 'Crosing'
        expect { repair.resolve_town(nil) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not identify town for last_repair_town: Crosing')
        expect(DRC).to have_received(:message).with('Cleared last_repair_town. The next run uses repair_town or hometown.')
        expect(UserVars.last_repair_town).to be_nil
      end

      it 'keeps the last drop-off town when the bad value came from elsewhere' do
        UserVars.last_repair_town = 'Shard'
        expect { repair.resolve_town('Crosing') }.to raise_error(SystemExit)
        expect(UserVars.last_repair_town).to eq('Shard')
      end

      it 'stops when no town is set anywhere' do
        repair.instance_variable_set(:@settings, OpenStruct.new)
        expect { repair.resolve_town(nil) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with(/No town to repair in/)
      end
    end

    context 'from the command line' do
      include_context 'a ;repair run'

      it "goes to Leth Deriel's repairer for ';repair leth'" do
        run_repair('leth')
        expect(steps).to include('withdraw 20000 copper in Leth Deriel', 'walk to 51797', 'give stone mortar to Verrys')
      end

      it "goes to Mer'Kresh's repairer for a Mer'Kresh hometown" do
        settings.hometown = "Mer'Kresh"
        run_repair
        expect(steps).to include('walk to 11807', 'give stone mortar to Diwitt')
      end

      it 'goes to the repairer of the repair_town setting over the hometown' do
        settings.repair_town = 'Shard'
        run_repair
        expect(steps).to include('walk to 19270', 'give stone mortar to Ylono')
      end

      it 'stops before doing anything in Fang Cove outside its opening hours' do
        game['time'] = ['It is currently night and it is late evening.']

        expect { run_repair('fang') }.to raise_error(SystemExit)
        expect(steps).to eq(['time'])
        expect(messages).to eq(['Fang Cove repair personnel are sleeping off their latest hangover, and are not available for repairs at this hour. Try back between mid-morning and sunset'])
      end

      it "clears the remembered drop-off town with 'reset_town', and does nothing else" do
        UserVars.last_repair_town = 'Shard'

        expect { run_repair('reset_town') }.to raise_error(SystemExit)
        expect(UserVars.last_repair_town).to be_nil
        expect(messages).to eq(['Last repair town was: Shard. Resetting.'])
        expect(steps).to be_empty
      end
    end
  end

  # Bug A7: the flag was 'proper-repair', the name workorders and
  # mining-buddy also use, with an unanchored pattern.
  describe 'the Proper Forging Tool Care flag' do
    context 'while it runs' do
      include_context 'a ;repair run'

      let(:game_line) { 'Your excellent training in the ways of tool repair' }
      let(:speech) { 'Someone says, "Your excellent training in the ways of tool repair is legendary."' }
      let(:workorders_pattern) { /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/i }

      it 'watches for the game line under its own flag, not for speech that quotes it' do
        run_repair
        matchers = Harness::Flags.matchers['repair-proper-repair']
        expect(matchers).not_to be_nil
        expect(matchers.any? { |pattern| pattern.match?(game_line) }).to be true
        expect(matchers.any? { |pattern| pattern.match?(speech) }).to be false
      end

      it "leaves the 'proper-repair' flag another script set up as it was" do
        Flags.add('proper-repair', workorders_pattern)
        run_repair
        expect(Harness::Flags.matchers['proper-repair']).to eq([workorders_pattern])
      end
    end

    context 'when the script ends' do
      let(:cleanups) { [] }

      before(:each) do
        # Stubbed on the top-level object the entry code runs as, so another
        # spec's top-level before_dying stub cannot swallow the block.
        allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&cleanup| cleanups << cleanup }
        allow(Repair).to receive(:new)
      end

      # Bug A7: it deleted 'proper-repair', which workorders or mining-buddy
      # may be using at the same time.
      it "deletes its own flag and leaves 'proper-repair' in place" do
        Flags.add('proper-repair', /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/i)
        Flags.add('repair-proper-repair', /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/)
        run_lic_entry('repair.lic', 'Repair')
        cleanups.each(&:call)
        expect(Harness::Flags.matchers).to have_key('proper-repair')
        expect(Harness::Flags.matchers).not_to have_key('repair-proper-repair')
      end
    end
  end
end
