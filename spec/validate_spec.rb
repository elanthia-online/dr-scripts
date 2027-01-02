# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'yaml'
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

  describe '#assert_that_weapon_training_has_ranged_skill_when_retreat_is_enabled' do
    let(:instance) do
      build.tap { |validator| validator.instance_variable_set(:@valid_ranged_skills, ['Heavy Thrown', 'Light Thrown', 'Bow', 'Slings', 'Crossbow']) }
    end

    def check(hunting_info, weapon_training = { 'Small Edged' => 'dagger' })
      instance.assert_that_weapon_training_has_ranged_skill_when_retreat_is_enabled(
        OpenStruct.new(hunting_info: hunting_info, weapon_training: weapon_training)
      )
    end

    it 'errors for a hunt whose args list sets a retreat threshold' do
      check([{ :zone => 'rats', 'args' => %w[d0 r2] }])
      expect($error_msgs.size).to eq(1)
      expect($error_msgs.first).to include("Hunt 'rats' has a retreat threshold set")
    end

    # hunting-buddy accepts `args: d0 r2` written as a plain value, splitting
    # it into words; the check reads it the same way instead of raising
    # NoMethodError (String has no any?).
    it 'reads a plain String args value as its words' do
      check([{ :zone => 'rats', 'args' => 'd0 r2' }, { :zone => 'goblins', 'args' => 'd0' }])
      expect($error_msgs.size).to eq(1)
      expect($error_msgs.first).to include("Hunt 'rats'")
    end

    it 'reads a plain number args value without raising' do
      expect { check([{ :zone => 'rats', 'args' => 5 }]) }.not_to raise_error
      expect($error_msgs).to be_empty
    end

    it 'does not error without args, or with a ranged skill trained' do
      check([{ :zone => 'rats' }, { :zone => 'goblins', 'args' => nil }])
      check([{ :zone => 'rats', 'args' => 'd0 r2' }], { 'Small Edged' => 'dagger', 'Bow' => 'bow' })
      expect($error_msgs).to be_empty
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

  # A misspelt setting name is ignored without a word, so the script quietly
  # falls back to the default. Seen with spare_pouch_container (for
  # spare_gem_pouch_container): no spare pouches, so every gem after the first
  # full pouch was left on the ground, and validate passed.
  describe 'unknown top-level keys' do
    let(:instance) { build }
    let(:known) do
      %w[spare_gem_pouch_container gem_pouch_adjective pick burgle_town gear_sets skinning safe_room pick_blind
         play_no_use_rooms almanac_no_use_rooms tessera_no_use_rooms]
    end

    # { key => candidates (misspelt), replacement (retired) or nil (unread) }
    def suggestions(keys)
      instance.send(:unknown_setting_keys, keys, known).to_h { |key, _kind, detail| [key, detail] }
    end

    def kinds(keys)
      instance.send(:unknown_setting_keys, keys, known).to_h { |key, kind, _detail| [key, kind] }
    end

    it 'suggests the key with the missing word for spare_pouch_container' do
      expect(suggestions(['spare_pouch_container'])).to eq('spare_pouch_container' => ['spare_gem_pouch_container'])
    end

    it 'suggests the key a small typo was meant to be' do
      expect(suggestions(%w[gem_pouch_adjectiv skining gear_set])).to eq(
        'gem_pouch_adjectiv' => ['gem_pouch_adjective'], 'skining' => ['skinning'], 'gear_set' => ['gear_sets']
      )
    end

    it 'counts a swap of two neighbouring letters as one typo' do
      expect(suggestions(['skinnnig'])).to eq('skinnnig' => ['skinning'])
    end

    it 'does not take two edits that turn one word into another for a typo' do
      checker = instance
      expect(checker.send(:unknown_setting_keys, %w[mining_tools sell_pouch_container tie_gem_pouch],
                          %w[missing_tools full_pouch_container tie_gem_pouches]).to_h { |key, _k, detail| [key, detail] })
        .to eq('mining_tools' => nil, 'sell_pouch_container' => nil, 'tie_gem_pouch' => ['tie_gem_pouches'])
    end

    it 'names every equally close key instead of picking the shortest' do
      expect(suggestions(['no_use_rooms'])).to eq(
        'no_use_rooms' => %w[almanac_no_use_rooms play_no_use_rooms tessera_no_use_rooms]
      )
    end

    it 'does not point a key with a word added (a custom script\'s own) at the live key' do
      expect(kinds(%w[get2_safe_room my_safe_room])).to eq('get2_safe_room' => :unread, 'my_safe_room' => :unread)
    end

    # #7303 retired always_pick_blind; the spelling rule would have offered
    # pick_blind, which validate's own deprecation check sends back here.
    it 'names the replacement of a retired key rather than a look-alike live key' do
      expect(kinds(['always_pick_blind'])).to eq('always_pick_blind' => :retired)
      expect(suggestions(%w[always_pick_blind never_pick_blind])).to eq(
        'always_pick_blind' => 'pick: pick_quick_threshold: 16', 'never_pick_blind' => 'pick: pick_quick_threshold: 0'
      )
    end

    it 'suggests nothing for a short key one letter off a known one' do
      expect(suggestions(['pack'])).to eq('pack' => nil)
    end

    it 'suggests nothing for a key with a different word in it' do
      expect(suggestions(['burgle_room'])).to eq('burgle_room' => nil)
    end

    it 'does not match a single word to a longer name that ends with it' do
      expect(suggestions(['rooms'])).to eq('rooms' => nil)
    end

    it 'leaves known keys and the loader keys include and union_keys alone' do
      expect(suggestions(%w[skinning gem_pouch_adjective include union_keys])).to be_empty
    end

    describe '#referenced_setting_keys' do
      it 'finds each way code reads a top-level setting' do
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'reader.lic')
          File.write(path, <<~RUBY)
            a = settings.dotted_key
            b = @settings['quoted_key']
            c = settings[:symbol_key]
            d = settings.dig('dug_key', 'nested')
            e = get_settings('triggers').called_key
            f = UserVars.not_a_setting
          RUBY
          expect(instance.send(:referenced_setting_keys, [path])).to contain_exactly(
            'dotted_key', 'quoted_key', 'symbol_key', 'dug_key', 'called_key'
          )
        end
      end

      # Counting every symbol of such a file made ~268 non-settings known
      # (missing_tools, name, town, ...), offered as spellings.
      it 'does not count symbols, even in a file that reads settings by a computed name' do
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'tools.lic')
          File.write(path, <<~RUBY)
            TOOLSETS = { 'tailoring' => { tools: :tailoring_tools } }.freeze
            survey = { missing_tools: [] }
            x = settings.plain_key
            tools = settings.send(TOOLSETS['tailoring'][:tools])
          RUBY
          keys = instance.send(:referenced_setting_keys, [path])
          expect(keys).to include('plain_key')
          expect(keys).not_to include('tailoring_tools', 'missing_tools')
        end
      end
    end

    # Against the repo's own scripts and base.yaml (lich-5 isn't in this
    # checkout, so LIB_DIR is an empty directory).
    describe 'known keys of this repo' do
      let(:repo) { File.expand_path('..', __dir__) }

      before do
        @lib = Dir.mktmpdir('validate-no-lib')
        stub_const('SCRIPT_DIR', repo)
        stub_const('LIB_DIR', @lib)
      end

      after { FileUtils.rm_rf(@lib) }

      # clerk-tools reads these through settings.send(symbol) from TOOLSETS,
      # which no reference scan sees, so base.yaml has to declare them. A new
      # toolset without a base.yaml entry fails here.
      it 'knows every setting clerk-tools\' TOOLSETS names' do
        table = File.read(File.join(repo, 'clerk-tools.lic'))[/TOOLSETS = \{.*?\}\.freeze/m]
        names = table.scan(/\b(?:tools|tools_fallback|belt|belt_override): :(\w+)/).flatten.uniq
        expect(names).to include('blacksmithing_tools', 'tailoring_tools', 'remedies_tools', 'artificing_tools')
        expect(names - instance.send(:known_setting_keys)).to be_empty
      end

      it 'offers no spelling for missing_tool and lists name as unread' do
        found = instance.send(:unknown_setting_keys, %w[missing_tool name], instance.send(:known_setting_keys))
        expect(found).to eq([['missing_tool', :unread, nil], ['name', :unread, nil]])
      end

      it 'skips a file it cannot read' do
        expect(instance.send(:referenced_setting_keys, ['/nonexistent/reader.lic'])).to eq([])
      end
    end

    describe '#warn_unknown_keys' do
      before do
        @dir = Dir.mktmpdir('validate-unknown-keys')
        FileUtils.mkdir_p(File.join(@dir, 'profiles'))
        FileUtils.mkdir_p(File.join(@dir, 'custom'))
        FileUtils.mkdir_p(File.join(@dir, 'lib', 'dragonrealms'))
        File.write(File.join(@dir, 'profiles', 'base.yaml'),
                   "spare_gem_pouch_container:\ngem_pouch_adjective:\nplay_no_use_rooms:\nalmanac_no_use_rooms:\n")
        File.write(File.join(@dir, 'sell-loot.lic'), "x = settings.sell_loot_pouch\n")
        File.write(File.join(@dir, 'custom', 'mine.lic'), "x = settings.my_custom_key\n")
        File.write(File.join(@dir, 'lib', 'dragonrealms', 'items.rb'), "x = settings.worn_trashcan\n")
        stub_const('SCRIPT_DIR', @dir)
        stub_const('LIB_DIR', File.join(@dir, 'lib'))
      end

      after { FileUtils.rm_rf(@dir) }

      def write_profile(suffix, body)
        File.write(File.join(@dir, 'profiles', "#{checkname}-#{suffix}.yaml"), body)
      end

      it 'warns with the likely spelling for the reported misspelt key' do
        write_profile('setup', "spare_pouch_container: bag\ngem_pouch_adjective: dark\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs.size).to eq(1)
        expect($warn_msgs.first).to include("#{checkname}-setup.yaml: 'spare_pouch_container'")
          .and include("Did you mean 'spare_gem_pouch_container'?")
      end

      it 'passes keys read by scripts, custom scripts and lich-5 even when base.yaml lacks them' do
        write_profile('setup', "sell_loot_pouch: true\nmy_custom_key: 1\nworn_trashcan: bin\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs).to be_empty
        expect(displayed_messages).to include('   PASSED')
      end

      it 'checks every profile file of the character, not only setup' do
        write_profile('setup', "gem_pouch_adjective: dark\n")
        write_profile('hunt', "gem_pouch_adjectiv: dark\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs.join).to include("#{checkname}-hunt.yaml: 'gem_pouch_adjectiv'")
      end

      it 'lists keys with no likely spelling on one note per file, without counting them as warnings' do
        write_profile('setup', "pack: &pack [a]\nburgle_room: 5\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs).to be_empty
        expect(instance.instance_variable_get(:@warning_count)).to eq(0)
        notes = displayed_messages.grep(/NOTE:/)
        expect(notes.size).to eq(1)
        expect(notes.first).to include("#{checkname}-setup.yaml has settings no script reads: pack, burgle_room")
      end

      it 'names every equally close key in one warning' do
        write_profile('setup', "no_use_rooms: []\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs.join).to include("Did you mean one of 'almanac_no_use_rooms', 'play_no_use_rooms'?")
      end

      it 'warns with the replacement for a retired key' do
        write_profile('setup', "always_pick_blind: true\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs.join).to include("'always_pick_blind' was retired and is ignored; set pick: pick_quick_threshold: 16 instead.")
      end

      it 'checks the include files a profile names, nested ones too' do
        write_profile('setup', "include:\n  - hunting\n")
        File.write(File.join(@dir, 'profiles', 'include-hunting.yaml'), "include: shared\ngem_pouch_adjectiv: dark\n")
        File.write(File.join(@dir, 'profiles', 'include-shared.yaml'), "spare_pouch_container: bag\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs.join).to include("include-hunting.yaml: 'gem_pouch_adjectiv'")
          .and include("include-shared.yaml: 'spare_pouch_container'")
      end

      it 'skips a named include file that does not exist, and include loops' do
        write_profile('setup', "include: [missing, loop]\n")
        File.write(File.join(@dir, 'profiles', 'include-loop.yaml'), "include: [loop]\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs).to be_empty
        expect(displayed_messages).to include('   PASSED')
      end

      it 'ignores a profile that does not parse to a mapping' do
        write_profile('setup', "- just\n- a list\n")
        write_profile('broken', "key: [unclosed\n")
        instance.send(:warn_unknown_keys)
        expect($warn_msgs).to be_empty
      end
    end
  end

  describe 'setting shapes' do
    let(:repo) { File.expand_path('..', __dir__) }
    let(:instance) { build.tap { |i| i.send(:setup_data) } }
    let(:empty_values) { YAML.unsafe_load_file(File.join(repo, 'profiles/base-empty.yaml'))['empty_values'] }
    let(:base) { YAML.unsafe_load_file(File.join(repo, 'profiles/base.yaml')) }

    before { stub_const('SCRIPT_DIR', repo) }

    # Settings as Lich builds them: base.yaml, the overrides, then
    # empty_values for anything still unset.
    def lich_settings(overrides = {})
      merged = base.merge(overrides)
      empty_values.each { |key, value| merged[key] = value if merged[key].nil? }
      OpenStruct.new(merged)
    end

    def assertions
      DRYamlValidator.instance_methods.select { |x| x.to_s =~ /^assert_that_/ && DRYamlValidator.instance_method(x).arity == 1 }
    end

    it 'warns about a lone string in a list setting with an example, and still checks it as a one-entry list' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(priority_weapons: 'Bows'))
      expect($warn_msgs.first).to include('priority_weapons is a single entry, "Bows"')
      expect($error_msgs).to be_empty
      expect(displayed_messages).to include("priority_weapons:\n  - first entry\n  - second entry")
      expect(checked.priority_weapons).to eq(['Bows'])
    end

    # hunting-buddy reads hunting_nemesis through Array(), as it reads
    # hunting_buddies, and stores it as a list for lich-5's buddy pass.
    it 'warns, rather than errors, about a plain-name hunting_nemesis, as it does for hunting_buddies' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(hunting_buddies: 'Bob', hunting_nemesis: 'Carl'))
      expect($warn_msgs).to contain_exactly(a_string_including('hunting_buddies is a single entry, "Bob"'),
                                            a_string_including('hunting_nemesis is a single entry, "Carl"'))
      expect($error_msgs).to be_empty
      expect([checked.hunting_buddies, checked.hunting_nemesis]).to eq([['Bob'], ['Carl']])
    end

    it 'flags the misspelt skill name in that one-entry list too (the reported priority_weapons: Bows crash)' do
      instance.send(:run_assertions, assertions, lich_settings('priority_weapons' => 'Bows'), false)
      expect($warn_msgs).to include(a_string_including('priority_weapons is a single entry'))
      expect($error_msgs).to include(a_string_including("Invalid priority_weapons: skill name 'Bows'"))
    end

    it 'replaces a list where a hash belongs with the empty default' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(weapon_training: ['Bow']))
      expect($error_msgs.first).to include('weapon_training should be a set of name: value entries')
      expect(checked.weapon_training).to eq({})
    end

    it 'errors on a lone string in a list setting whose readers crash on one, and still checks it as one entry' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(cornmaze_containers: 'haversack'))
      expect($error_msgs.first).to include('cornmaze_containers should be a list, not "haversack"')
      expect($warn_msgs).to be_empty
      expect(checked.cornmaze_containers).to eq(['haversack'])
    end

    it 'errors on a number where a list belongs, rather than treating it as one entry' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(crossing_training: 5))
      expect($error_msgs.first).to include('crossing_training should be a list, not 5')
      expect(checked.crossing_training).to eq([])
    end

    it 'replaces a hash where a list belongs with the empty default' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(crossing_training: { 'Athletics' => 1 }))
      expect($error_msgs.first).to include('crossing_training should be a list')
      expect(checked.crossing_training).to eq([])
    end

    it 'leaves a setting with no empty default unset when it is the wrong shape' do
      checked = instance.send(:check_setting_shapes, OpenStruct.new(cycle_armors: ['Light Armor']))
      expect($error_msgs.first).to include('cycle_armors should be a set of name: value entries')
      expect(checked.cycle_armors).to be_nil
    end

    it 'accepts settings of the right shape, and unset ones' do
      instance.send(:check_setting_shapes, OpenStruct.new(priority_weapons: ['Bow'], weapon_training: { 'Bow' => 'bow' }, hunting_info: nil))
      expect($error_msgs).to be_empty
      expect($warn_msgs).to be_empty
    end

    it "does not change the caller's settings" do
      settings = OpenStruct.new(priority_weapons: 'Bows')
      instance.send(:check_setting_shapes, settings)
      expect(settings.priority_weapons).to eq('Bows')
    end

    it 'runs every check without a String crash when any list or hash setting is a string' do
      instance.send(:setting_shapes).each_key do |key|
        instance.send(:run_assertions, assertions, lich_settings(key => 'Bows'), false)
      end
      expect($error_msgs.grep(/instance of String/)).to be_empty
    end

    it 'keeps the deprecation warning for a deprecated setting in the wrong shape' do
      instance.send(:run_assertions, assertions, lich_settings('lockpick_buffs' => ['Hasten']), false)
      expect($error_msgs).to include(a_string_including('lockpick_buffs should be a set of name: value entries'))
      expect($warn_msgs).to include(a_string_including('THE SETTING lockpick_buffs IS NO LONGER USED'))
    end

    it 'runs a deprecation check on the corrected copy when the raw value crashes it' do
      instance.send(:run_assertions, assertions, lich_settings('crossing_training' => 5), false)
      expect($error_msgs).to include(a_string_including('crossing_training should be a list, not 5'))
      expect($error_msgs.grep(/assert_that_mech_lore_is_deprecated/)).to be_empty
    end

    it 'reports a check that crashes and still runs the checks after it' do
      ran = []
      instance.define_singleton_method(:assert_that_crashes) { |_s| raise NoMethodError, 'boom' }
      instance.define_singleton_method(:assert_that_runs) { |_s| ran << :runs }
      instance.send(:run_assertions, %i[assert_that_crashes assert_that_runs], OpenStruct.new, false)
      expect($error_msgs.first).to include('Could not finish the assert_that_crashes check (NoMethodError: boom)')
      expect(ran).to eq([:runs])
    end

    it 'gives every empty_values entry the same shape as the base.yaml default, where base.yaml sets one' do
      mismatched = empty_values.reject { |key, value| base[key].nil? || base[key].instance_of?(value.class) }
      expect(mismatched.keys).to be_empty
    end

    it 'lists no EXTRA_SETTING_SHAPES key that empty_values already covers' do
      expect(DRYamlValidator::EXTRA_SETTING_SHAPES.keys & empty_values.keys).to be_empty
    end

    it 'lists only list settings in SINGLE_ENTRY_LIST_SETTINGS' do
      shapes = instance.send(:setting_shapes)
      expect(DRYamlValidator::SINGLE_ENTRY_LIST_SETTINGS.map { |key| shapes[key] }.uniq).to eq([Array])
    end
  end

  # Must match combat-trainer's start-up rule (SpellProcess#normalize_barb_famine_healing):
  # anything combat-trainer would turn Famine healing off for is an error here,
  # for Barbarians only.
  describe '#assert_that_barb_famine_healing_has_both_required_settings' do
    let(:instance) { build }

    before { allow(DRStats).to receive(:barbarian?).and_return(true) }

    def check(setting)
      instance.assert_that_barb_famine_healing_has_both_required_settings(OpenStruct.new(barb_famine_healing: setting))
    end

    [
      { 'health_threshold' => 50 },
      { 'inner_fire_threshold' => 30 },
      { 'health_threshold' => '50', 'inner_fire_threshold' => 30 },
      50,
      [50, 30]
    ].each do |setting|
      it "errors, naming health_threshold, on #{setting.inspect}" do
        expect { check(setting) }.not_to raise_error
        expect($error_msgs.size).to eq(1)
        expect($error_msgs.first).to include('requires a health_threshold and inner_fire_threshold, both numbers')
      end
    end

    it 'accepts both thresholds as numbers, and an unused (nil or {}) setting' do
      check({ 'health_threshold' => 50, 'inner_fire_threshold' => 30.5 })
      check({})
      check(nil)
      expect($error_msgs).to be_empty
    end

    # combat-trainer reads the setting only for Barbarians, so an include file
    # shared with alts of other guilds is not an error for them.
    it 'does not check the setting for a non-Barbarian' do
      allow(DRStats).to receive(:barbarian?).and_return(false)
      check({ 'health_threshold' => 50 })
      expect($error_msgs).to be_empty
    end
  end

  # #7303 stopped pick.lic reading pick_blind and always_pick_blind; ulfhara
  # still reads pick_blind.
  describe '#assert_that_pick_blind_is_deprecated' do
    it 'points at pick_quick_threshold, not the retired always_pick_blind' do
      build.assert_that_pick_blind_is_deprecated(OpenStruct.new(pick_blind: true))
      expect($warn_msgs.join).to include('pick_quick_threshold: 16').and include('ulfhara')
      expect($warn_msgs.join).not_to include('always_pick_blind')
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

  # Every repairer repairs every item, so no script splits gear by is_leather
  # any more (crossing-repair.lic's own comment says so at its leather/metal
  # split). The warning says the line is ignored and can go.
  describe '#assert_that_gear_has_deprecated_is_leather_entry' do
    let(:instance) { build }

    it 'says a gear entry with is_leather set is ignored and the line can be removed' do
      instance.assert_that_gear_has_deprecated_is_leather_entry(
        OpenStruct.new(gear: [{ adjective: 'leather', name: 'shield', is_leather: true }])
      )
      expect($warn_msgs.size).to eq(1)
      expect($warn_msgs.first).to include('shield')
        .and include('is_leather is ignored')
        .and include('every repairer repairs every item')
        .and include('remove the is_leather line')
    end

    it 'warns once for each gear entry with is_leather set' do
      instance.assert_that_gear_has_deprecated_is_leather_entry(
        OpenStruct.new(gear: [{ name: 'shield', is_leather: true }, { name: 'gloves', is_leather: true }])
      )
      expect($warn_msgs.size).to eq(2)
    end

    it 'says nothing for gear without is_leather, or with it set to false' do
      instance.assert_that_gear_has_deprecated_is_leather_entry(
        OpenStruct.new(gear: [{ name: 'shield' }, { name: 'gloves', is_leather: false }])
      )
      expect($warn_msgs).to be_empty
    end
  end

  # loot_additions takes item names as text and, with the !ruby/regexp tag,
  # Regexps that match item names as patterns. A text entry written as a
  # pattern matches no item, so validate warns about it and shows the tagged
  # form.
  describe '#assert_that_loot_additions_strings_are_not_regexps' do
    let(:instance) { build }

    # The entries as a profile's YAML gives them, so the Regexp is the object
    # the !ruby/regexp tag makes.
    def additions(yaml)
      OpenStruct.new(loot_additions: YAML.unsafe_load("loot_additions:\n#{yaml}")['loot_additions'])
    end

    it 'accepts a !ruby/regexp entry without a warning' do
      settings = additions("  - !ruby/regexp '/\\b(?:senci|telothian|tyrium)\\b/i'\n  - nugget\n")

      instance.assert_that_loot_additions_strings_are_not_regexps(settings)

      expect(settings.loot_additions.first).to be_a(Regexp)
      expect($warn_msgs).to be_empty
    end

    it 'warns about a text entry written as a regular expression and shows the !ruby/regexp form' do
      instance.assert_that_loot_additions_strings_are_not_regexps(additions("  - '(?:senci|tyrium) \\w+'\n  - nugget\n"))

      expect($warn_msgs.size).to eq(1)
      expect($warn_msgs.join).to include("'(?:senci|tyrium) \\w+'").and include("!ruby/regexp '/(?:senci|tyrium) \\w+/i'")
    end

    # The suggested line is copied into a profile, so it must load as the Regexp it
    # names, apostrophes and backslashes included.
    it 'suggests a line that loads as the Regexp it names, even with an apostrophe in the entry' do
      instance.assert_that_loot_additions_strings_are_not_regexps(OpenStruct.new(loot_additions: ["ju'ladan oil|tooth", '(?:senci|tyrium) \\w+']))

      lines = $warn_msgs.map { |message| message[%r{- !ruby/regexp '/.*/i'}] }
      loaded = lines.map { |line| YAML.unsafe_load("loot_additions:\n  #{line}\n")['loot_additions'].first }

      expect(loaded).to all(be_a(Regexp))
      expect(loaded.first).to match("ju'ladan oil").and match('tooth')
      expect(loaded.last).to match('senci shard')
    end

    it 'warns about an alternation alone: "senci|tyrium"' do
      instance.assert_that_loot_additions_strings_are_not_regexps(OpenStruct.new(loot_additions: ['senci|tyrium']))

      expect($warn_msgs.join).to include("'senci|tyrium'")
    end

    it 'does not warn about plain item names, hyphens, apostrophes and parentheses included' do
      names = ['nugget', 'yellowed ivory wolf tooth', 'blow-dart', "dragon's tear", 'sapphire (cut)']

      instance.assert_that_loot_additions_strings_are_not_regexps(OpenStruct.new(loot_additions: names))

      expect($warn_msgs).to be_empty
    end

    it 'does not raise when loot_additions is unset' do
      expect { instance.assert_that_loot_additions_strings_are_not_regexps(OpenStruct.new) }.not_to raise_error
      expect($warn_msgs).to be_empty
    end
  end

  describe '#assert_that_sell_loot_metals_and_stones_is_correct' do
    let(:instance) { build }

    def settings(loot_additions)
      OpenStruct.new(sell_loot_metals_and_stones: true, sell_loot_metals_and_stones_container: 'sack', loot_additions: loot_additions)
    end

    it 'does not warn when a !ruby/regexp entry matches nugget' do
      instance.assert_that_sell_loot_metals_and_stones_is_correct(settings([/\b(?:nugget|bar)\b/]))

      expect($warn_msgs).to be_empty
    end

    it 'warns when no entry names or matches nugget or bar, a Regexp entry included' do
      instance.assert_that_sell_loot_metals_and_stones_is_correct(settings([/\bsenci\b/, 'sapphire']))

      expect($warn_msgs.join).to include('"nugget" and "bar"')
    end

    it 'does not warn when the text entry "bar" is listed (unchanged)' do
      instance.assert_that_sell_loot_metals_and_stones_is_correct(settings(['bar']))

      expect($warn_msgs).to be_empty
    end
  end
end
