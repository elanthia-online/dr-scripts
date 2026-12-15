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

  # The whole start-up, from the command line to the repair shop it uses.
  describe '.new choosing the town' do
    let(:leth_repairer) { { 'id' => 8_888, 'name' => 'Sedreg' } }
    let(:merkresh_repairer) { { 'id' => 9_999, 'name' => 'Ruuzik' } }

    around do |example|
      saved = $HOMETOWN_REGEX
      $HOMETOWN_REGEX = Regexp.union(town_patterns.values)
      example.run
    ensure
      $HOMETOWN_REGEX = saved
    end

    before(:each) do
      $parse_args_model = true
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

    it "goes to Leth Deriel's repairer for ';repair leth'" do
      $script_vars = ArgParserModel.script_vars('leth')
      expect_any_instance_of(Repair).to receive(:repair_gear).with(['hammer'], leth_repairer, nil)
      Repair.new
    end

    it "goes to Mer'Kresh's repairer for a Mer'Kresh hometown" do
      $script_vars = []
      expect_any_instance_of(Repair).to receive(:repair_gear).with(['hammer'], merkresh_repairer, nil)
      Repair.new
    end
  end
end
