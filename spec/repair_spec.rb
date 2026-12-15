require 'ostruct'

require_relative 'spec_helper'

# Load the Repair class without executing repair.lic's top-level code. The
# shared game doubles (DRCC.get_crafting_item / stow_crafting_item, DRCI, etc.)
# come from test/test_harness.rb via spec_helper -- per the spec_helper header,
# they must never be reopened here; examples override them with `allow(...)`.
load_lic_class('repair.lic', 'Repair')

RSpec.describe Repair do
  # The methods under test read only @disciplines / @settings (build_tool_lists)
  # and @toolbelts_list / @toolset_list / @bag / @bag_items (smart_get/stow), so
  # a bare allocated instance with those injected isolates the belt logic.
  let(:repair) { Repair.allocate }

  # Real discipline order from Repair#initialize; the new sub-discipline belts
  # (carving/shaping/tinkering) live between forging and outfitting.
  let(:disciplines) { %w[forging tinkering carving shaping outfitting alchemy enchanting engineering] }

  describe '#build_tool_lists' do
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

  describe '#smart_get_gear' do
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
      expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], belt)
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
      expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], hash_including('name' => 'engineering belt'))
    end
  end

  describe '#smart_stow_gear' do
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
  end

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

  describe '#resolve_town' do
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

  # The whole start-up, from the command line to the first step of the run.
  describe '.new' do
    # base-town.yaml entries
    let(:leth_repairer) { { 'id' => 51_797, 'name' => 'Verrys' } }
    let(:merkresh_repairer) { { 'id' => 11_807, 'name' => 'Diwitt' } }

    around do |example|
      saved = $HOMETOWN_REGEX
      $HOMETOWN_REGEX = Regexp.union(town_patterns.values)
      example.run
    ensure
      $HOMETOWN_REGEX = saved
    end

    before(:each) do
      $parse_args_model = true
      $script_vars = []
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:get_town_name) { |text| town_patterns.find { |_town, pattern| pattern =~ text }&.first }
      allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', empty_hands: true))
      allow_any_instance_of(Repair).to receive(:get_settings).and_return(OpenStruct.new(hometown: "Mer'Kresh"))
      allow_any_instance_of(Repair).to receive(:prep_full_repair).and_return(['hammer'])
      allow_any_instance_of(Repair).to receive(:repair_gear)
      allow_any_instance_of(Repair).to receive(:pickup_repaired_items)
      $test_data = OpenStruct.new(
        town: { 'Leth Deriel' => { 'metal_repair' => leth_repairer }, "Mer'Kresh" => { 'metal_repair' => merkresh_repairer } },
        crafting: { 'blacksmithing' => {} }
      )
    end

    context 'choosing the town' do
      it "goes to Leth Deriel's repairer for ';repair leth'" do
        $script_vars = ArgParserModel.script_vars('leth')
        expect_any_instance_of(Repair).to receive(:repair_gear).with(['hammer'], leth_repairer, nil)
        Repair.new
      end

      it "goes to Mer'Kresh's repairer for a Mer'Kresh hometown" do
        expect_any_instance_of(Repair).to receive(:repair_gear).with(['hammer'], merkresh_repairer, nil)
        Repair.new
      end
    end

    # Bug A7: the flag was 'proper-repair', the name workorders and
    # mining-buddy also use, with an unanchored pattern.
    context 'the Proper Forging Tool Care flag' do
      let(:game_line) { 'Your excellent training in the ways of tool repair' }
      let(:speech) { 'Someone says, "Your excellent training in the ways of tool repair is legendary."' }
      let(:workorders_pattern) { /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/i }

      it 'watches for the game line under its own flag, not for speech that quotes it' do
        Repair.new
        matchers = Harness::Flags.matchers['repair-proper-repair']
        expect(matchers).not_to be_nil
        expect(matchers.any? { |pattern| pattern.match?(game_line) }).to be true
        expect(matchers.any? { |pattern| pattern.match?(speech) }).to be false
      end

      it "leaves the 'proper-repair' flag another script set up as it was" do
        Flags.add('proper-repair', workorders_pattern)
        Repair.new
        expect(Harness::Flags.matchers['proper-repair']).to eq([workorders_pattern])
      end
    end
  end

  describe '#self_repair' do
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
  end

  describe 'when the script ends' do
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
