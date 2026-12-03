# frozen_string_literal: true

require_relative 'spec_helper'

# Load the DRYamlValidator class (the trailing DRYamlValidator.new is not
# executed; load_lic_class extracts only the class body).
load_lic_class('validate.lic', 'DRYamlValidator')

RSpec.describe DRYamlValidator do
  # Build a bare instance with the counters #warn/#error touch, rather than
  # driving the full #initialize workflow (which scans profiles on disk).
  def build
    instance = DRYamlValidator.allocate
    instance.instance_variable_set(:@warning_count, 0)
    instance.instance_variable_set(:@error_count, 0)
    instance
  end

  before do
    # Mirrors data/base-theurgy.yaml: Crossing has favor altars (incl. Hodierna),
    # Fang Cove exists but has no favor_altars key.
    $test_data[:theurgy] = {
      'Crossing'  => { 'favor_altars' => { 'Hodierna' => { 'id' => 5850 }, 'Meraud' => { 'id' => 5852 } } },
      'Fang Cove' => { 'Alamhif' => { 'id' => 8347 } }
    }
  end

  describe '#assert_that_hometown_has_altar_if_using_altars' do
    let(:instance) { build }

    def settings(overrides = {})
      OpenStruct.new({ use_favor_altars: true, favor_goal: 100, favor_god: 'Hodierna', hometown: 'Crossing' }.merge(overrides))
    end

    it 'does not warn when the resolved town has an altar for the favor_god' do
      instance.assert_that_hometown_has_altar_if_using_altars(settings)
      expect($warn_msgs).to be_empty
    end

    it 'resolves fang_cove_override_town for a Fang Cove character' do
      instance.assert_that_hometown_has_altar_if_using_altars(
        settings(hometown: 'Fang Cove', fang_cove_override_town: 'Crossing')
      )
      expect($warn_msgs).to be_empty
    end

    it 'prefers favor_town over fang_cove_override_town and hometown' do
      instance.assert_that_hometown_has_altar_if_using_altars(
        settings(hometown: 'Fang Cove', fang_cove_override_town: 'Riverhaven', favor_town: 'Crossing')
      )
      expect($warn_msgs).to be_empty
    end

    it 'warns (without crashing) when the favor town has no altars at all' do
      instance.assert_that_hometown_has_altar_if_using_altars(settings(hometown: 'Fang Cove'))
      expect($warn_msgs.join).to include('Fang Cove')
    end

    it 'warns when the resolved town lacks an altar for the favor_god' do
      instance.assert_that_hometown_has_altar_if_using_altars(settings(favor_god: 'Kertigen'))
      expect($warn_msgs.join).to include('Kertigen')
    end

    it 'skips the check when favor altars are not in use' do
      instance.assert_that_hometown_has_altar_if_using_altars(settings(use_favor_altars: false, hometown: 'Fang Cove'))
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_hunting_info_escort_zones_are_reachable' do
    let(:instance) { build }

    before do
      $test_data[:hunting] = OpenStruct.new(escort_zones: { 'ship' => {}, 'boat' => {} }, hunting_zones: { 'rats' => [1], 'goblins' => [2] })
    end

    def check(zones, custom = {})
      instance.assert_that_hunting_info_escort_zones_are_reachable(OpenStruct.new(hunting_info: [{ zone: zones }], custom_hunting_zones: custom))
    end

    it 'warns when a leading escort zone hides the rest of the list' do
      check(%w[ship rats])
      expect($warn_msgs.first).to include('ship is an escort zone listed first').and include('never uses rats')
    end

    it 'warns when a second escort zone can never be used' do
      check(%w[rats ship boat])
      expect($warn_msgs.first).to include('only the first escort zone (ship)').and include('boat never will be')
    end

    it 'does not warn for one escort zone as the fallback, or on its own' do
      check(%w[rats goblins ship])
      check('ship')
      check(%w[rats goblins])
      expect($warn_msgs).to be_empty
    end

    it 'treats a custom zone named like an escort zone as the custom zone' do
      check(%w[ship rats], { 'ship' => [5] })
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_stop_on_high_threshold_does_not_hide_skillset_thresholds' do
    let(:instance) { build }

    def settings(overrides = {})
      OpenStruct.new({
        stop_on_high_threshold: 32,
        armor_exp_training_max_threshold: 32, weapon_exp_training_max_threshold: 32,
        magic_exp_training_max_threshold: 32, survival_exp_training_max_threshold: 32,
        lore_exp_training_max_threshold: 32,
        hunting_info: [{ :zone => 'rats', 'stop_on' => ['Small Edged', 'Arcana'] }]
      }.merge(overrides))
    end

    def check(overrides = {})
      instance.assert_that_stop_on_high_threshold_does_not_hide_skillset_thresholds(settings(overrides))
    end

    it 'does not warn with the base.yaml defaults (every threshold 32)' do
      check
      expect($warn_msgs).to be_empty
    end

    it 'warns for each overridden threshold of a skillset a stop_on skill belongs to' do
      check(magic_exp_training_max_threshold: 10, weapon_exp_training_max_threshold: 20)
      expect($warn_msgs.size).to eq(2)
      expect($warn_msgs.join).to include('stop_on_high_threshold (32) overrides magic_exp_training_max_threshold (10)')
      expect($warn_msgs.join).to include('weapon_exp_training_max_threshold (20)')
    end

    it 'does not warn about a skillset no stop_on skill belongs to (e.g. magic set for combat-trainer)' do
      check(magic_exp_training_max_threshold: 8, hunting_info: [{ :zone => 'rats', 'stop_on' => ['Small Edged', 'Skinning'] }])
      expect($warn_msgs).to be_empty
    end

    it 'checks stop_on skills from every hunt, including nested lists' do
      check(lore_exp_training_max_threshold: 20,
            hunting_info: [{ :zone => 'rats', 'stop_on' => ['Small Edged'] }, { :zone => 'goblins', 'stop_on' => [['Tactics']] }])
      expect($warn_msgs.size).to eq(1)
      expect($warn_msgs.first).to include('lore_exp_training_max_threshold (20)')
    end

    it 'warns once per skillset even when several stop_on skills share it' do
      check(weapon_exp_training_max_threshold: 20,
            hunting_info: [{ :zone => 'rats', 'stop_on' => ['Small Edged', 'Parry Ability'] }, { :zone => 'b', 'stop_on' => ['Small Edged'] }])
      expect($warn_msgs.size).to eq(1)
    end

    it 'does not warn about a blank per-skillset threshold' do
      check(weapon_exp_training_max_threshold: nil)
      expect($warn_msgs).to be_empty
    end

    it 'does not warn when stop_on_high_threshold is blank or false, since the per-skillset values apply' do
      check(stop_on_high_threshold: nil, magic_exp_training_max_threshold: 10)
      check(stop_on_high_threshold: false, magic_exp_training_max_threshold: 10)
      expect($warn_msgs).to be_empty
    end

    it 'does not warn when no hunt has stop_on skills' do
      check(magic_exp_training_max_threshold: 10, hunting_info: [{ :zone => 'rats', :duration => 30 }, { :zone => 'rats', 'stop_on' => [] }])
      expect($warn_msgs).to be_empty
    end

    it 'does not warn when there is no hunting_info' do
      check(magic_exp_training_max_threshold: 10, hunting_info: nil)
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_prehunt_buffing_room_exists_without_waggle_set' do
    let(:instance) { build }

    def check(overrides)
      instance.assert_that_prehunt_buffing_room_exists_without_waggle_set(OpenStruct.new({ waggle_sets: {} }.merge(overrides)))
    end

    it 'warns about buffing in place for the default prehunt_buffs set with no room' do
      check(waggle_sets: { 'prehunt_buffs' => {} })
      expect($warn_msgs.first).to include('prehunt_buffs waggle set')
    end

    it 'checks the set named by prehunt_buff_waggle' do
      check(prehunt_buff_waggle: 'before_hunt', waggle_sets: { 'before_hunt' => {} })
      expect($warn_msgs.first).to include('before_hunt waggle set')
    end

    it 'does not warn about an unused prehunt_buffs set when prehunt_buff_waggle names another' do
      check(prehunt_buff_waggle: 'before_hunt', waggle_sets: { 'prehunt_buffs' => {} })
      expect($warn_msgs).to be_empty
    end

    it 'does not warn (or raise) when waggle_sets is blank, as base.yaml ships it' do
      check(waggle_sets: nil)
      expect($warn_msgs).to be_empty
    end

    it 'does not warn when a room is set, including the deprecated prehunt_buffs room' do
      check(waggle_sets: { 'prehunt_buffs' => {} }, prehunt_buffing_room: 1234)
      check(waggle_sets: { 'prehunt_buffs' => {} }, prehunt_buffs: 1234)
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_prehunt_buff_waggle_set_exists' do
    let(:instance) { build }

    def check(overrides)
      instance.assert_that_prehunt_buff_waggle_set_exists(OpenStruct.new({ waggle_sets: {} }.merge(overrides)))
    end

    it 'warns when prehunt_buff_waggle names a set that does not exist' do
      check(prehunt_buff_waggle: 'before_hunt', waggle_sets: { 'other' => {} })
      expect($warn_msgs.first).to include('prehunt_buff_waggle is before_hunt')
    end

    it 'warns when waggle_sets is blank too' do
      check(prehunt_buff_waggle: 'before_hunt', waggle_sets: nil)
      expect($warn_msgs.size).to eq(1)
    end

    it 'does not warn when the named set exists' do
      check(prehunt_buff_waggle: 'before_hunt', waggle_sets: { 'before_hunt' => {} })
      expect($warn_msgs).to be_empty
    end

    it 'does not warn for the default name, or a blank/false value meaning it, since prehunt buffs are optional' do
      check(prehunt_buff_waggle: 'prehunt_buffs')
      check(prehunt_buff_waggle: nil)
      check(prehunt_buff_waggle: false)
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_training_abilities_are_valid' do
    let(:instance) { build }

    def check(abilities)
      instance.assert_that_training_abilities_are_valid(OpenStruct.new(training_abilities: abilities))
    end

    it 'accepts Locksmithing and the Berserk abilities' do
      check('Locksmithing' => 600, 'Berserk Landslide' => 120, 'Berserk Avalanche' => 120)
      expect($error_msgs).to be_empty
    end

    it 'accepts every ability combat-trainer dispatches' do
      dispatch = File.read(lic_path('combat-trainer.lic'))[/case select_ability\(game_state\)\n(.*?)^    end$/m, 1]
      patterns = dispatch.scan(%r{^    when /\^(.+)\$/i$}).flatten
      expect(patterns.size).to eq(dispatch.scan(/^    when /).size)
      # Non-literal patterns need a concrete name to check.
      samples = { 'Summon (?<element>.*?) Domain' => 'Summon Fire Domain', '(Ret|Retreat) Stealth' => 'Retreat Stealth' }
      names = patterns.map { |pattern| samples.fetch(pattern, pattern) }
      expect(names).to include('Locksmithing', 'Tessera', 'Summon Fire Domain')

      check(names.to_h { |name| [name, 60] })
      expect($error_msgs).to be_empty
    end

    it 'matches case-insensitively and rejects unknown abilities' do
      check('locksmithing' => 600, 'Lockpicking' => 600)
      expect($error_msgs.size).to eq(1)
      expect($error_msgs.first).to include('not valid: Lockpicking')
    end
  end

  describe '#assert_that_gear_reply_texts_are_valid' do
    let(:instance) { build }
    let(:sling) { { adjective: 'spidersilk', name: 'sling', is_worn: true } }

    def check(*gear)
      instance.assert_that_gear_reply_texts_are_valid(OpenStruct.new(gear: gear))
    end

    it 'is quiet for replies that name their item, singly or in a list' do
      check(sling.merge(remove_text: 'You yank your sling off your belt', wear_text: ['You hang your SLING on your belt', 'You hook the sling on']))
      expect($warn_msgs).to be_empty
      expect($error_msgs).to be_empty
    end

    it 'is quiet for gear without the keys, and for String keys that name the item' do
      check(sling, { 'name' => 'sling', 'remove_text' => 'You yank your sling off your belt' })
      expect($warn_msgs).to be_empty
      expect($error_msgs).to be_empty
    end

    it 'errors for each value that is not reply text, naming the item and key' do
      check(sling.merge(remove_text: 42), sling.merge(wear_text: ['You hang your sling on your belt', '', '  ', nil, :sym]))
      expect($error_msgs.size).to eq(5)
      expect($error_msgs.first).to include('spidersilk sling', 'remove_text', '42', 'Lich ignores it')
      expect($error_msgs.drop(1).join).to include('wear_text')
      expect($warn_msgs).to be_empty
    end

    it 'checks String keys too' do
      check({ 'name' => 'sling', 'remove_text' => 7 })
      expect($error_msgs.join).to include('sling', 'remove_text')
    end

    it 'warns when a reply does not name its item, with the verb it applies to' do
      check(sling.merge(remove_text: 'You yank it off your belt', wear_text: 'You hang it on your belt'))
      expect($warn_msgs.size).to eq(2)
      expect($warn_msgs.first).to include('spidersilk sling', 'remove_text', 'does not mention sling', 'every REMOVE reply')
      expect($warn_msgs.last).to include('wear_text', 'every WEAR reply')
      expect($error_msgs).to be_empty
    end

    it 'warns about non-ASCII text, as Lich does, alongside the noun check' do
      check(sling.merge(remove_text: "You yank your sling off your belt#{[0x2019].pack('U')}s loop",
                        wear_text: ["You hang it on#{[0x00A0].pack('U')}your belt"]))
      expect($warn_msgs.size).to eq(3)
      expect($warn_msgs.first).to include('spidersilk sling', 'remove_text', 'non-ASCII', 'can never match')
      expect($warn_msgs.drop(1).join).to include('wear_text', 'non-ASCII', 'does not mention sling')
      expect($error_msgs).to be_empty
    end

    it 'needs the noun as a whole word, not the adjective' do
      check(sling.merge(remove_text: 'You yank your spidersilk slingshot off your belt'))
      expect($warn_msgs.join).to include('does not mention sling')
    end

    it 'skips the noun check for an entry with no name' do
      check({ remove_text: 'You yank it off your belt' })
      expect($warn_msgs).to be_empty
      expect($error_msgs).to be_empty
    end

    it 'ignores a gear setting that is not a list, and entries that are not maps' do
      instance.assert_that_gear_reply_texts_are_valid(OpenStruct.new(gear: nil))
      check('sling', nil)
      expect($warn_msgs).to be_empty
      expect($error_msgs).to be_empty
    end

    it 'runs as one of the validator assertions' do
      assertions = DRYamlValidator.instance_methods.select { |x| x.to_s =~ /^assert_that_/ && DRYamlValidator.instance_method(x).arity == 1 }
      expect(assertions).to include(:assert_that_gear_reply_texts_are_valid)
      expect(assertions).not_to include(:check_gear_reply)
    end
  end
end
