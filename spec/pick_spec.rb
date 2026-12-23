# frozen_string_literal: true

require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

# Define stub modules only if not already defined
class EquipmentManager
  def empty_hands; end
  def remove_gear_by; end
  def wear_items(_items); end
  def wear_equipment_set?(_set_name); end
end unless defined?(EquipmentManager)

load_lic_class('pick.lic', 'Pick')

RSpec.describe Pick do
  # Shared test state
  let(:messages) { [] }
  let(:disposed_items) { [] }
  let(:refill_data) { {} }
  let(:copper_data) { {} }

  before(:each) do
    reset_data

    # Setup DRC stubs
    allow(DRC).to receive(:bput).and_return('Roundtime')
    allow(DRC).to receive(:left_hand).and_return(nil)
    allow(DRC).to receive(:right_hand).and_return(nil)
    allow(DRC).to receive(:message) { |msg| messages << msg }
    allow(DRC).to receive(:wait_for_script_to_complete)
    allow(DRC).to receive(:fix_standing)
    allow(DRC).to receive(:release_invisibility)
    allow(DRC).to receive(:get_noun) { |item| item.to_s.split.last }

    # Setup DRCI stubs
    allow(DRCI).to receive(:open_container?).and_return(true)
    allow(DRCI).to receive(:get_box_list_in_container).and_return([])
    allow(DRCI).to receive(:get_item?).and_return(true)
    allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
    allow(DRCI).to receive(:stow_hand).and_return(true)
    allow(DRCI).to receive(:stow_hands).and_return(true)
    allow(DRCI).to receive(:stow_item?).and_return(true)
    allow(DRCI).to receive(:in_hands?).and_return(true)
    allow(DRCI).to receive(:in_left_hand?).and_return(false)
    allow(DRCI).to receive(:in_right_hand?).and_return(false)
    allow(DRCI).to receive(:dispose_trash) { |item, *_| disposed_items << item }
    allow(DRCI).to receive(:count_lockpick_container).and_return(0)
    allow(DRCI).to receive(:get_item_list).and_return([])
    allow(DRCI).to receive(:lower_item?).and_return(true)
    allow(DRCI).to receive(:remove_item?).and_return(true)
    allow(DRCI).to receive(:wear_item?).and_return(true)
    allow(DRCI).to receive(:tie_gem_pouch?).and_return(true)
    allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(true)
    allow(DRCI).to receive(:fill_gem_pouch_with_container)

    # Setup DRCH stubs
    allow(DRCH).to receive(:check_health).and_return({
      'bleeders' => [], 'poisoned' => false,
                                                       'diseased' => false, 'score' => 0
    })

    # Setup DRCT stubs
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(DRCT).to receive(:refill_lockpick_container) do |type, town, container, count|
      refill_data[:type] = type
      refill_data[:town] = town
      refill_data[:container] = container
      refill_data[:count] = count
    end

    # Setup DRCM stubs
    allow(DRCM).to receive(:ensure_copper_on_hand) do |amount, _settings, town|
      copper_data[:amount] = amount
      copper_data[:town] = town
    end

    # Setup Lich::Messaging stub
    allow(Lich::Messaging).to receive(:msg)
  end

  # Helper: create a bare Pick instance without running initialize
  def build_instance(**overrides)
    instance = Pick.allocate
    # Set default ivars
    instance.instance_variable_set(:@settings, OpenStruct.new(
                                                 use_lockpick_ring: true,
                                                 lockpick_container: 'ring',
                                                 pick: {},
                                                 worn_trashcan: 'bucket',
                                                 worn_trashcan_verb: 'put',
                                                 gem_pouch_adjective: 'small',
                                                 gem_pouch_noun: 'pouch',
                                                 lootables: ['gem', 'coin'],
                                                 loot_specials: [],
                                                 fill_pouch_with_box: true,
                                                 saferoom_health_threshold: 50,
                                                 refill_town: 'Crossing',
                                                 hometown: 'Crossing',
                                                 lockpick_type: 'standard',
                                                 waggle_sets: {}
                                               ))
    instance.instance_variable_set(:@debug, false)
    instance.instance_variable_set(:@sources, ['backpack'])
    instance.instance_variable_set(:@use_lockpick_ring, true)
    instance.instance_variable_set(:@lockpick_container, 'ring')
    instance.instance_variable_set(:@worn_trashcan, 'bucket')
    instance.instance_variable_set(:@worn_trashcan_verb, 'put')
    instance.instance_variable_set(:@too_hard_container, 'sack')
    instance.instance_variable_set(:@blacklist_container, nil)
    instance.instance_variable_set(:@component_container, 'pouch')
    instance.instance_variable_set(:@max_identify_attempts, 5)
    instance.instance_variable_set(:@max_disarm_attempts, 5)
    instance.instance_variable_set(:@disarm_quick_threshold, 0)
    instance.instance_variable_set(:@disarm_normal_threshold, 2)
    instance.instance_variable_set(:@disarm_careful_threshold, 5)
    instance.instance_variable_set(:@disarm_too_hard_threshold, 10)
    instance.instance_variable_set(:@pick_quick_threshold, 2)
    instance.instance_variable_set(:@pick_normal_threshold, 4)
    instance.instance_variable_set(:@pick_careful_threshold, 7)
    instance.instance_variable_set(:@assumed_difficulty, nil)
    instance.instance_variable_set(:@trap_blacklist, [])
    instance.instance_variable_set(:@trap_greylist, [])
    instance.instance_variable_set(:@harvest_traps, false)
    instance.instance_variable_set(:@trash_empty_boxes, false)
    instance.instance_variable_set(:@dismantle_type, 'careful')
    instance.instance_variable_set(:@loot_nouns, ['gem', 'coin'])
    instance.instance_variable_set(:@trash_nouns, ['rock', 'pebble'])
    instance.instance_variable_set(:@trap_parts, ['wire', 'spring'])
    instance.instance_variable_set(:@picking_room_id, 1)
    instance.instance_variable_set(:@gem_pouch_adjective, 'small')
    instance.instance_variable_set(:@gem_pouch_noun, 'pouch')
    instance.instance_variable_set(:@tie_gem_pouches, false)
    instance.instance_variable_set(:@first_fill, true)
    instance.instance_variable_set(:@full_pouch_container, nil)
    instance.instance_variable_set(:@spare_gem_pouch_container, 'trunk')
    instance.instance_variable_set(:@tend_own_wounds, false)
    instance.instance_variable_set(:@disarm_on_failed_identify, false)
    instance.instance_variable_set(:@failed_identify_container, nil)
    instance.instance_variable_set(:@equipment_manager, EquipmentManager.new)

    # Data from picking.yaml
    instance.instance_variable_set(:@disarm_identify_messages, [
                                     'You have a completely trivial trap here',
                                     'You have an easy trap here',
                                     'You have a simple trap here'
                                   ])
    instance.instance_variable_set(:@disarm_identify_failed, ['not make head or tails'])
    instance.instance_variable_set(:@disarm_succeeded, ['You successfully disarm'])
    instance.instance_variable_set(:@disarm_retry, ['You are unable to make any progress'])
    instance.instance_variable_set(:@trap_sprung_matches, ['You hear a sudden click'])
    instance.instance_variable_set(:@disarm_lost_box_matches, ["You'll need to have the item"])
    instance.instance_variable_set(:@pick_identify_messages, ['easy lock', 'difficult lock'])
    instance.instance_variable_set(:@pick_retry, ['unable to make progress'])
    instance.instance_variable_set(:@all_trap_messages, { 'flame' => 'a flame trap' })
    instance.instance_variable_set(:@disarmed_trap_messages, { 'flame' => 'disarmed flame' })

    overrides.each { |k, v| instance.instance_variable_set(:"@#{k}", v) }
    instance
  end

  # ---------------------------------------------------------------------------
  # Default Settings
  # ---------------------------------------------------------------------------

  describe 'default settings' do
    it 'defaults max_identify_attempts to 5' do
      instance = build_instance
      expect(instance.instance_variable_get(:@max_identify_attempts)).to eq(5)
    end

    it 'defaults max_disarm_attempts to 5' do
      instance = build_instance
      expect(instance.instance_variable_get(:@max_disarm_attempts)).to eq(5)
    end

    it 'defaults disarm_on_failed_identify to false' do
      instance = build_instance
      expect(instance.instance_variable_get(:@disarm_on_failed_identify)).to be false
    end

    it 'defaults failed_identify_container to nil' do
      instance = build_instance
      expect(instance.instance_variable_get(:@failed_identify_container)).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # difficulty_to_speed
  # ---------------------------------------------------------------------------

  describe '#difficulty_to_speed' do
    let(:instance) { build_instance }

    it 'returns blind for difficulty below quick threshold' do
      speed = instance.send(:difficulty_to_speed, 0, 1, 3, 5)
      expect(speed).to eq('blind')
    end

    it 'returns quick for difficulty at quick threshold' do
      speed = instance.send(:difficulty_to_speed, 1, 1, 3, 5)
      expect(speed).to eq('quick')
    end

    it 'returns empty string for difficulty at normal threshold' do
      speed = instance.send(:difficulty_to_speed, 3, 1, 3, 5)
      expect(speed).to eq('')
    end

    it 'returns careful for difficulty at careful threshold' do
      speed = instance.send(:difficulty_to_speed, 5, 1, 3, 5)
      expect(speed).to eq('careful')
    end

    it 'returns careful for difficulty well above careful threshold' do
      speed = instance.send(:difficulty_to_speed, 99, 1, 3, 5)
      expect(speed).to eq('careful')
    end

    it 'returns assumed_difficulty when set' do
      instance = build_instance(assumed_difficulty: 'quick')
      speed = instance.send(:difficulty_to_speed, 99, 1, 3, 5)
      expect(speed).to eq('quick')
    end
  end

  # ---------------------------------------------------------------------------
  # holding_box?
  # ---------------------------------------------------------------------------

  describe '#holding_box?' do
    it 'returns true when box is in hands' do
      instance = build_instance
      allow(DRCI).to receive(:in_hands?).with('strongbox').and_return(true)
      box = { 'noun' => 'strongbox' }
      expect(instance.send(:holding_box?, box)).to be true
    end

    it 'returns false when box is not in hands' do
      instance = build_instance
      allow(DRCI).to receive(:in_hands?).with('strongbox').and_return(false)
      box = { 'noun' => 'strongbox' }
      expect(instance.send(:holding_box?, box)).to be false
    end
  end

  # ---------------------------------------------------------------------------
  # handle_trap_too_hard_or_blacklisted
  # ---------------------------------------------------------------------------

  describe '#handle_trap_too_hard_or_blacklisted' do
    it 'stows box in container when put succeeds' do
      instance = build_instance
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      box = { 'noun' => 'strongbox' }

      instance.send(:handle_trap_too_hard_or_blacklisted, box, 'sack')

      expect(disposed_items).to be_empty
    end

    it 'disposes box when put fails' do
      instance = build_instance
      allow(DRCI).to receive(:put_away_item?).and_return(false)
      box = { 'noun' => 'strongbox' }

      instance.send(:handle_trap_too_hard_or_blacklisted, box, 'sack')

      expect(disposed_items).to include('strongbox')
      expect(messages.last).to include('Throwing away box')
    end

    it 'disposes box when no container set' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }

      instance.send(:handle_trap_too_hard_or_blacklisted, box, nil)

      expect(disposed_items).to include('strongbox')
    end
  end

  # ---------------------------------------------------------------------------
  # dismantle (loop conversion test)
  # ---------------------------------------------------------------------------

  describe '#dismantle' do
    it 'retries on repeat request up to max attempts' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }
      call_count = 0

      allow(DRC).to receive(:bput) do |*_args|
        call_count += 1
        'repeat this request in the next 15 seconds'
      end

      instance.send(:dismantle, box)

      expect(call_count).to eq(5)
      expect(disposed_items).to include('strongbox')
      expect(messages.last).to include('Failed to dismantle')
    end

    it 'succeeds on Roundtime response' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }

      allow(DRC).to receive(:bput).and_return('Roundtime')

      instance.send(:dismantle, box)

      expect(disposed_items).to be_empty
    end

    it 'disposes box when cannot dismantle' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }

      allow(DRC).to receive(:bput).and_return('You can not dismantle that')

      instance.send(:dismantle, box)

      expect(disposed_items).to include('strongbox')
    end
  end

  # ---------------------------------------------------------------------------
  # analyze_and_harvest (loop conversion test)
  # ---------------------------------------------------------------------------

  describe '#analyze_and_harvest' do
    it 'retries analyze on failure up to max attempts' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }
      call_count = 0

      allow(DRC).to receive(:bput) do |*_args|
        call_count += 1
        'You are unable to determine a proper method'
      end

      instance.send(:analyze_and_harvest, box)

      expect(call_count).to eq(5)
      expect(messages.last).to include('Failed to analyze trap')
    end

    it 'proceeds to harvest on successful analyze' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }
      analyze_called = false
      harvest_called = false

      allow(DRC).to receive(:bput) do |cmd, *_args|
        if cmd.include?('analyze')
          analyze_called = true
          'Roundtime'
        elsif cmd.include?('harvest')
          harvest_called = true
          'completely unsuitable for harvesting'
        end
      end

      instance.send(:analyze_and_harvest, box)

      expect(analyze_called).to be true
      expect(harvest_called).to be true
    end
  end

  # ---------------------------------------------------------------------------
  # harvest (loop conversion test)
  # ---------------------------------------------------------------------------

  describe '#harvest' do
    it 'retries on fumble up to max attempts' do
      instance = build_instance
      box = { 'noun' => 'strongbox' }
      call_count = 0

      allow(DRC).to receive(:bput) do |*_args|
        call_count += 1
        'You fumble around with the trap apparatus'
      end

      instance.send(:harvest, box)

      expect(call_count).to eq(5)
      expect(messages.last).to include('Failed to harvest trap')
    end
  end

  # ---------------------------------------------------------------------------
  # loot (loop conversion test)
  # ---------------------------------------------------------------------------

  describe '#loot' do
    it 'exits loop when max loot rounds exceeded' do
      instance = build_instance
      loot_round = 0

      allow(DRC).to receive(:bput).and_return('That is already open')
      allow(DRCI).to receive(:get_item_list) do
        loot_round += 1
        ['some stuff']
      end

      instance.send(:loot, 'strongbox')

      expect(loot_round).to eq(10)
      expect(messages.last).to include('Exceeded max loot rounds')
    end

    it 'exits loop when no more stuff' do
      instance = build_instance
      call_count = 0

      allow(DRC).to receive(:bput).and_return('That is already open')
      allow(DRCI).to receive(:get_item_list) do
        call_count += 1
        call_count == 1 ? ['a gem'] : []
      end

      instance.send(:loot, 'strongbox')

      expect(call_count).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # loot_item (nil safety tests)
  # ---------------------------------------------------------------------------

  describe '#loot_item' do
    it 'skips fragments' do
      instance = build_instance
      expect(DRC).not_to receive(:bput)
      instance.send(:loot_item, 'fragment', 'strongbox')
    end

    it 'skips stuff' do
      instance = build_instance
      expect(DRC).not_to receive(:bput)
      instance.send(:loot_item, 'stuff', 'strongbox')
    end

    it 'handles coins correctly' do
      instance = build_instance
      allow(DRC).to receive(:bput).and_return('You pick up 5 gold kronars')

      result = instance.send(:loot_item, 'kronars', 'strongbox')

      expect(result).to be_nil
    end

    it 'handles failed get with message' do
      instance = build_instance
      allow(DRC).to receive(:bput).and_return('What were you referring')

      instance.send(:loot_item, 'gem', 'strongbox')

      expect(messages.last).to include('Could not get gem')
    end

    it 'handles nil item_long gracefully' do
      instance = build_instance
      allow(DRC).to receive(:bput).and_return('Some unexpected response')

      # Should not crash
      instance.send(:loot_item, 'gem', 'strongbox')
    end

    it 'disposes unrecognized items with message' do
      instance = build_instance(loot_nouns: [], trash_nouns: [])
      allow(DRC).to receive(:bput).and_return('You get a weird rock from inside')

      instance.send(:loot_item, 'rock', 'strongbox')

      expect(messages.last).to include('Unrecognized item')
      expect(disposed_items).to include('rock')
    end

    # A lootable written as a Regexp (a !ruby/regexp entry in loot_additions)
    # keeps every item whose name it matches; a string entry is looked for in
    # the name, as before.
    context 'with a Regexp lootable for items made of senci or tyrium' do
      let(:by_material) { /\b(?:senci|tyrium)\b/i }

      it 'keeps a senci nugget the Regexp matches' do
        instance = build_instance(loot_nouns: ['coin', by_material])
        allow(instance).to receive(:stow_gem)
        allow(DRC).to receive(:bput).and_return('You get a senci nugget from inside')

        instance.send(:loot_item, 'nugget', 'strongbox')

        expect(instance).to have_received(:stow_gem).with('nugget')
        expect(disposed_items).to be_empty
      end

      it 'throws away a copper nugget the Regexp does not match' do
        instance = build_instance(loot_nouns: ['coin', by_material])
        allow(instance).to receive(:stow_gem)
        allow(DRC).to receive(:bput).and_return('You get a copper nugget from inside')

        instance.send(:loot_item, 'nugget', 'strongbox')

        expect(instance).not_to have_received(:stow_gem)
        expect(disposed_items).to include('nugget')
      end

      it 'still keeps an item a string entry names (unchanged): "coin" keeps a bronze coin' do
        instance = build_instance(loot_nouns: [by_material, 'coin'])
        allow(instance).to receive(:stow_gem)
        allow(DRC).to receive(:bput).and_return('You get a bronze coin from inside')

        instance.send(:loot_item, 'coin', 'strongbox')

        expect(instance).to have_received(:stow_gem).with('coin')
      end
    end
  end

  # ---------------------------------------------------------------------------
  # refill_ring (@refill_town bug fix test)
  # ---------------------------------------------------------------------------

  describe '#refill_ring' do
    it 'uses settings.refill_town when available' do
      settings = OpenStruct.new(
        refill_town: 'Riverhaven',
        hometown: 'Crossing',
        lockpick_type: 'standard',
        skip_lockpick_ring_refill: false
      )
      instance = build_instance(settings: settings, use_lockpick_ring: true)
      instance.instance_variable_set(:@lockpick_costs, { 'standard' => 100 })
      allow(DRCI).to receive(:count_lockpick_container).and_return(20)

      instance.send(:refill_ring)

      expect(copper_data[:town]).to eq('Riverhaven')
      expect(refill_data[:town]).to eq('Riverhaven')
    end

    it 'falls back to hometown when refill_town not set' do
      settings = OpenStruct.new(
        refill_town: nil,
        fang_cove_override_town: nil,
        hometown: 'Crossing',
        lockpick_type: 'standard',
        skip_lockpick_ring_refill: false
      )
      instance = build_instance(settings: settings, use_lockpick_ring: true)
      instance.instance_variable_set(:@lockpick_costs, { 'standard' => 100 })
      allow(DRCI).to receive(:count_lockpick_container).and_return(20)

      instance.send(:refill_ring)

      expect(copper_data[:town]).to eq('Crossing')
      expect(refill_data[:town]).to eq('Crossing')
    end

    it 'skips refill when not using lockpick ring' do
      instance = build_instance(use_lockpick_ring: false)

      instance.send(:refill_ring)

      expect(refill_data).to be_empty
    end

    it 'skips refill when lockpick count is low' do
      instance = build_instance(use_lockpick_ring: true)
      allow(DRCI).to receive(:count_lockpick_container).and_return(5)

      instance.send(:refill_ring)

      expect(refill_data).to be_empty
    end

    it 'shows message for unknown lockpick type' do
      settings = OpenStruct.new(
        refill_town: 'Crossing',
        hometown: 'Crossing',
        lockpick_type: 'unknown_type',
        skip_lockpick_ring_refill: false
      )
      instance = build_instance(settings: settings, use_lockpick_ring: true)
      instance.instance_variable_set(:@lockpick_costs, { 'standard' => 100 })
      allow(DRCI).to receive(:count_lockpick_container).and_return(20)

      instance.send(:refill_ring)

      expect(messages.last).to include('Unknown lockpick type')
      expect(refill_data).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # stop_khris (hash iteration fix test)
  # ---------------------------------------------------------------------------

  describe '#stop_khris' do
    it 'iterates over hash keys correctly' do
      instance = build_instance
      spells = { 'focus' => { 'abbrev' => 'foc' }, 'vanish' => { 'abbrev' => 'van' } }
      commands = []

      allow(DRC).to receive(:bput) do |cmd, *_args|
        commands << cmd
        'You attempt to relax'
      end

      instance.send(:stop_khris, spells)

      expect(commands).to include('khri stop focus')
      expect(commands).to include('khri stop vanish')
      expect(commands.length).to eq(2)
    end
  end

  # ---------------------------------------------------------------------------
  # release_spells (hash iteration fix test)
  # ---------------------------------------------------------------------------

  describe '#release_spells' do
    it 'iterates over hash values and uses abbrev' do
      instance = build_instance
      spells = {
        'Protection from Evil' => { 'abbrev' => 'pfe' },
        'Bless'                => { 'abbrev' => 'bless' }
      }
      commands = []

      allow(DRC).to receive(:bput) do |cmd, *_args|
        commands << cmd
        'You release'
      end

      instance.send(:release_spells, spells)

      expect(commands).to include('release pfe')
      expect(commands).to include('release bless')
    end

    it 'skips spells without abbrev' do
      instance = build_instance
      spells = {
        'Protection from Evil' => { 'abbrev' => 'pfe' },
        'Some Other Spell'     => {}
      }
      commands = []

      allow(DRC).to receive(:bput) do |cmd, *_args|
        commands << cmd
        'You release'
      end

      instance.send(:release_spells, spells)

      expect(commands).to eq(['release pfe'])
    end
  end

  # ---------------------------------------------------------------------------
  # handle_trap_sprung
  # ---------------------------------------------------------------------------

  describe '#handle_trap_sprung' do
    it 'displays trap type when provided' do
      instance = build_instance

      instance.send(:handle_trap_sprung, 'flame')

      expect(messages).to include('Pick: **SPRUNG TRAP**')
      expect(messages).to include('Pick:   TRAP TYPE: flame')
    end

    it 'does not display trap type when nil' do
      instance = build_instance

      instance.send(:handle_trap_sprung, nil)

      expect(messages).to include('Pick: **SPRUNG TRAP**')
      trap_type_messages = messages.select { |m| m.include?('TRAP TYPE') }
      expect(trap_type_messages).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # dispose_empty_box
  # ---------------------------------------------------------------------------

  describe '#dispose_empty_box' do
    it 'trashes box when trash_empty_boxes is true' do
      instance = build_instance(trash_empty_boxes: true)
      box = { 'noun' => 'strongbox' }

      instance.send(:dispose_empty_box, box)

      expect(disposed_items).to include('strongbox')
    end

    it 'dismantles box when trash_empty_boxes is false' do
      instance = build_instance(trash_empty_boxes: false)
      box = { 'noun' => 'strongbox' }

      allow(DRC).to receive(:bput).and_return('Roundtime')

      instance.send(:dispose_empty_box, box)

      expect(disposed_items).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # stow_gem
  # ---------------------------------------------------------------------------

  describe '#stow_gem' do
    it 'stows successfully on first attempt' do
      instance = build_instance
      allow(DRC).to receive(:bput)
        .with('stow my gem', /You put/, /You open/,
              /You'd better tie it up before putting/,
              /is too full to fit another gem/)
        .and_return('You put your gem in your pouch')

      instance.send(:stow_gem, 'gem')

      expect(DRCI).not_to have_received(:tie_gem_pouch?)
      expect(DRCI).not_to have_received(:swap_out_full_gempouch?)
    end

    context 'when pouch needs tying (70 gems)' do
      before(:each) do
        allow(DRC).to receive(:bput)
          .with('stow my gem', /You put/, /You open/,
                /You'd better tie it up before putting/,
                /is too full to fit another gem/)
          .and_return("You'd better tie it up before putting more in")
      end

      it 'ties pouch then stows' do
        instance = build_instance(tie_gem_pouches: true)

        instance.send(:stow_gem, 'gem')

        expect(DRCI).to have_received(:tie_gem_pouch?).with('small', 'pouch')
        expect(DRCI).to have_received(:stow_item?).with('gem')
      end

      it 'does not swap the pouch' do
        instance = build_instance

        instance.send(:stow_gem, 'gem')

        expect(DRCI).not_to have_received(:swap_out_full_gempouch?)
      end
    end

    context 'when pouch is full (500 gems)' do
      before(:each) do
        allow(DRC).to receive(:bput)
          .with('stow my gem', /You put/, /You open/,
                /You'd better tie it up before putting/,
                /is too full to fit another gem/)
          .and_return('is too full to fit another gem')
      end

      it 'lowers gem, swaps pouch, retrieves and stows gem' do
        instance = build_instance(
          full_pouch_container: 'backpack',
          spare_gem_pouch_container: 'trunk',
          tie_gem_pouches: true
        )

        instance.send(:stow_gem, 'gem')

        expect(DRCI).to have_received(:lower_item?).with('gem').ordered
        expect(DRCI).to have_received(:swap_out_full_gempouch?)
          .with('small', 'pouch', 'backpack', 'trunk', true).ordered
        expect(DRCI).to have_received(:get_item?).with('gem').ordered
        expect(DRCI).to have_received(:stow_item?).with('gem').ordered
      end

      it 'passes nil containers when not configured' do
        instance = build_instance(
          full_pouch_container: nil,
          spare_gem_pouch_container: nil,
          tie_gem_pouches: false
        )

        instance.send(:stow_gem, 'gem')

        expect(DRCI).to have_received(:swap_out_full_gempouch?)
          .with('small', 'pouch', nil, nil, false)
      end

      it 'still attempts to retrieve gem even when swap fails' do
        allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(false)
        instance = build_instance

        instance.send(:stow_gem, 'gem')

        expect(DRCI).to have_received(:get_item?).with('gem')
        expect(DRCI).to have_received(:stow_item?).with('gem')
      end
    end
  end

  # ---------------------------------------------------------------------------
  # loot (fill delegation)
  # ---------------------------------------------------------------------------

  describe '#loot' do
    before(:each) do
      allow(DRC).to receive(:bput)
        .with(/^open my/, anything, anything, anything)
        .and_return('That is already open')
      allow(DRCI).to receive(:get_item_list).and_return([])
    end

    it 'ties on first fill when tie_gem_pouches is true' do
      instance = build_instance(tie_gem_pouches: true)

      instance.send(:loot, 'chest')

      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
        .with('small', 'pouch', 'chest', nil, 'trunk', true)
    end

    it 'does not tie on subsequent fills' do
      instance = build_instance(tie_gem_pouches: true)

      instance.send(:loot, 'chest')
      instance.send(:loot, 'chest')

      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
        .with('small', 'pouch', 'chest', nil, 'trunk', true).once
      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
        .with('small', 'pouch', 'chest', nil, 'trunk', false).once
    end

    it 'never ties when tie_gem_pouches is false' do
      instance = build_instance(tie_gem_pouches: false)

      instance.send(:loot, 'chest')

      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
        .with('small', 'pouch', 'chest', nil, 'trunk', false)
    end

    it 'passes pouch settings through to fill method' do
      instance = build_instance(
        gem_pouch_adjective: 'black',
        gem_pouch_noun: 'sack',
        full_pouch_container: 'backpack',
        spare_gem_pouch_container: 'locker',
        tie_gem_pouches: true
      )

      instance.send(:loot, 'strongbox')

      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
        .with('black', 'sack', 'strongbox', 'backpack', 'locker', true)
    end

    it 'skips fill when fill_pouch_with_box is false and loot_specials exist' do
      settings = OpenStruct.new(
        fill_pouch_with_box: false,
        loot_specials: [{ 'name' => 'diamond', 'bag' => 'sack' }],
        gem_pouch_adjective: 'small',
        gem_pouch_noun: 'pouch'
      )
      instance = build_instance(settings: settings)

      instance.send(:loot, 'chest')

      expect(DRCI).not_to have_received(:fill_gem_pouch_with_container)
    end

    it 'skips looting when box is locked' do
      allow(DRC).to receive(:bput)
        .with(/^open my/, anything, anything, anything)
        .and_return('It is locked')
      instance = build_instance

      instance.send(:loot, 'chest')

      expect(DRCI).not_to have_received(:fill_gem_pouch_with_container)
      expect(messages.last).to include('Bug')
    end

    it 'loots the box when a player says the locked line before the game reply' do
      allow(DRC).to receive(:bput).with(/^open my/, anything, anything, anything) do |_command, *patterns|
        regexes = patterns.map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
        ['Mallory says, "It is locked"', 'In the chest you see a dull gem.'].each do |line|
          match = regexes.lazy.filter_map { |regex| line.match(regex) }.first
          break match.to_a.first if match
        end
      end
      instance = build_instance

      instance.send(:loot, 'chest')

      expect(DRCI).to have_received(:fill_gem_pouch_with_container)
      expect(messages).not_to include(a_string_including('Bug'))
    end
  end

  # ---------------------------------------------------------------------------
  # Identification failure handling (disarm_on_failed_identify toggle)
  # ---------------------------------------------------------------------------

  describe '#attempt_open identification failure' do
    before(:each) do
      allow(Flags).to receive(:reset)
      allow(Flags).to receive(:[]).and_return(nil)
      allow(DRCI).to receive(:in_hands?).and_return(true)
    end

    context 'when disarm_on_failed_identify is true' do
      let(:instance) { build_instance(disarm_on_failed_identify: true) }

      context 'when trap identification fails' do
        before(:each) do
          allow(DRC).to receive(:bput) do |cmd, *_args|
            if cmd.include?('disarm') && cmd.include?('identify')
              'not make head or tails'
            else
              'Roundtime'
            end
          end
          # Let the box eventually "vanish" so attempt_open exits its loops
          call_count = 0
          allow(DRCI).to receive(:in_hands?) do
            call_count += 1
            call_count <= 6
          end
        end

        it 'proceeds with careful disarm after max attempts' do
          instance.send(:attempt_open, 'strongbox')

          expect(messages).to include('Pick: Failed to identify trap after 5 attempts. Proceeding with careful disarm.')
          expect(disposed_items).to be_empty
        end
      end

      context 'when lock identification fails' do
        before(:each) do
          allow(DRC).to receive(:bput) do |cmd, *_args|
            if cmd.include?('disarm') && cmd.include?('identify')
              'disarmed flame'
            elsif cmd.include?('pick') && cmd.include?('ident')
              'unable to make progress'
            else
              'Roundtime'
            end
          end
          call_count = 0
          allow(DRCI).to receive(:in_hands?) do
            call_count += 1
            call_count <= 8
          end
        end

        it 'proceeds with careful pick after max attempts' do
          instance.send(:attempt_open, 'strongbox')

          expect(messages).to include('Pick: Failed to identify lock after 5 attempts. Proceeding with careful pick.')
          expect(disposed_items).to be_empty
        end
      end
    end

    context 'when disarm_on_failed_identify is false (default)' do
      context 'when trap identification fails' do
        before(:each) do
          allow(DRC).to receive(:bput) do |cmd, *_args|
            if cmd.include?('disarm') && cmd.include?('identify')
              'not make head or tails'
            else
              'Roundtime'
            end
          end
        end

        it 'trashes box when no container is configured' do
          instance = build_instance

          instance.send(:attempt_open, 'strongbox')

          expect(messages).to include('Pick: Failed to identify trap after 5 attempts. Disposing of box.')
          expect(disposed_items).to include('strongbox')
        end

        it 'stows box in failed_identify_container when only the container is configured' do
          instance = build_instance(failed_identify_container: 'sack')
          stowed_items = []
          allow(DRCI).to receive(:put_away_item?) do |item, container|
            stowed_items << { item: item, container: container }
            true
          end

          instance.send(:attempt_open, 'strongbox')

          expect(stowed_items).to include(item: 'strongbox', container: 'sack')
          expect(disposed_items).to be_empty
        end

        it 'respects custom max_identify_attempts before disposing' do
          instance = build_instance(max_identify_attempts: 3)

          instance.send(:attempt_open, 'strongbox')

          expect(messages).to include('Pick: Failed to identify trap after 3 attempts. Disposing of box.')
          expect(disposed_items).to include('strongbox')
        end
      end

      context 'when lock identification fails' do
        before(:each) do
          allow(DRC).to receive(:bput) do |cmd, *_args|
            if cmd.include?('disarm') && cmd.include?('identify')
              'disarmed flame'
            elsif cmd.include?('pick') && cmd.include?('ident')
              'unable to make progress'
            else
              'Roundtime'
            end
          end
        end

        it 'trashes box when no container is configured' do
          instance = build_instance

          instance.send(:attempt_open, 'strongbox')

          expect(messages).to include('Pick: Failed to identify lock after 5 attempts. Disposing of box.')
          expect(disposed_items).to include('strongbox')
        end

        it 'stows box in failed_identify_container when only the container is configured' do
          instance = build_instance(failed_identify_container: 'trunk')
          stowed_items = []
          allow(DRCI).to receive(:put_away_item?) do |item, container|
            stowed_items << { item: item, container: container }
            true
          end

          instance.send(:attempt_open, 'strongbox')

          expect(stowed_items).to include(item: 'strongbox', container: 'trunk')
          expect(disposed_items).to be_empty
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Trap and lock messages: only the game's own lines count, not other players'
  # speech, ESP or whispers repeating the same words
  # ---------------------------------------------------------------------------

  describe 'trap and lock messages heard from other players' do
    let(:picking_data) do
      YAML.load_file(File.expand_path('../data/base-picking.yaml', __dir__), aliases: true)['picking']
    end
    let(:sent) { [] }
    let(:instance) do
      build_instance(
        all_trap_messages: picking_data['traps'],
        disarmed_trap_messages: picking_data['disarmed_traps'],
        disarm_identify_messages: picking_data['disarm_messages_by_difficulty'],
        disarm_identify_failed: picking_data['disarm_identify_failed'],
        disarm_succeeded: picking_data['disarm_succeeded'].values,
        disarm_retry: picking_data['disarm_retry'],
        trap_sprung_matches: picking_data['trap_sprung'],
        pick_identify_messages: picking_data['pick_messages_by_difficulty'],
        pick_retry: picking_data['pick_retry'],
        disarm_lost_box_matches: ["You'll need to have the item in your hands or placed on the ground."]
      )
    end

    # One incoming line: Flags see the raw XML, bput sees the stripped text.
    def game(text) = { raw: text, text: text }
    def esp(text) = { raw: %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>), text: %([General][Mallory] "#{text}") }
    def say(text) = { raw: %(<preset id='speech'>Mallory says</preset>, "#{text}"), text: %(Mallory says, "#{text}") }
    def whisper(text) = { raw: %(Mallory whispers, "#{text}"), text: %(Mallory whispers, "#{text}") }
    def player_shapes(text) = [esp(text), say(text), whisper(text)]

    # Feed a server line through the registered Flags matchers, the way
    # Lich's DRParser.check_events does for every downstream line.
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

    # DRC.bput as lich-5 runs it: Strings compile to /x/i, the first line that
    # matches any pattern ends the wait and match[0] is returned. Every line up
    # to that one has already passed through the Flags.
    def game_replies(replies)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        regexes = patterns.flatten.map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
        lines = replies.find { |prefix, _| command.start_with?(prefix) }&.last || []
        reply = ''
        lines.each do |line|
          deliver(line[:raw])
          match = regexes.lazy.filter_map { |regex| line[:text].match(regex) }.first
          next unless match

          reply = match.to_a.first
          break
        end
        reply
      end
    end

    let(:shocker_line) { game('You notice two silver studs right below the keyhole.') }
    let(:difficulty_line) { game('The trap should not take long with your skills.') }

    before(:each) { instance.send(:setup_flags) }

    describe '#setup_flags' do
      {
        'disarm-shift'     => 'You find something to shift the odds against you.',
        'disarm-trap-type' => 'You notice two silver studs right below the keyhole.',
        'more-traps'       => 'The strongbox is not yet fully disarmed.',
        'more-locks'       => 'You discover another lock protecting the strongbox.',
        'glance-no-traps'  => 'It looks like there are no traps left on the strongbox.',
        'glance-no-locks'  => 'It looks like there are no locks left on the strongbox.'
      }.each do |key, line|
        it "sets '#{key}' from the game line but not from ESP, speech or whispers" do
          deliver(line)
          expect(Flags[key]).to be_truthy

          player_shapes(line).each do |shape|
            Flags.reset(key)
            deliver(shape[:raw])
            expect(Flags[key]).to be_falsey, "fired on #{shape[:raw]}"
          end
        end
      end

      it 'still sets the flag when the game line carries leading tags' do
        deliver('<pushBold/>It looks like there are no locks left on the strongbox.<popBold/>')

        expect(Flags['glance-no-locks']).to be_truthy
      end
    end

    describe '#identify_trap' do
      let(:box) { { 'noun' => 'strongbox', 'trapped' => true, 'trap' => nil, 'trap_difficulty' => nil } }

      it 'reads the trap type and difficulty from the game lines' do
        game_replies([['disarm my strongbox identify', [shocker_line, difficulty_line]]])

        instance.send(:identify_trap, box)

        expect(box).to include('trapped' => true, 'trap' => 'shocker', 'trap_difficulty' => 4)
      end

      it 'keeps the real trap type when a player names another trap before the difficulty line' do
        game_replies([['disarm my strongbox identify',
                       [shocker_line, say(picking_data['traps']['teleport']), difficulty_line]]])

        instance.send(:identify_trap, box)

        expect(box['trap']).to eq('shocker')
      end

      it 'does not mark the box disarmed when a player says a disarmed-trap phrase' do
        game_replies([['disarm my strongbox identify',
                       [whisper(picking_data['disarmed_traps']['acid']), shocker_line, difficulty_line]]])

        instance.send(:identify_trap, box)

        expect(box).to include('trapped' => true, 'trap' => 'shocker', 'trap_difficulty' => 4)
      end

      it 'ignores a difficulty phrase thought on ESP' do
        game_replies([['disarm my strongbox identify',
                       [shocker_line, esp(picking_data['disarm_messages_by_difficulty'][16]), difficulty_line]]])

        instance.send(:identify_trap, box)

        expect(box['trap_difficulty']).to eq(4)
      end

      it 'still recognises an already disarmed trap from the game line' do
        game_replies([['disarm my strongbox identify',
                       [game('You see the hole next to the lock, stuffed with dirt rendering the trap harmless.')]]])

        instance.send(:identify_trap, box)

        expect(box).to include('trapped' => false, 'trap' => 'acid', 'trap_difficulty' => 0)
      end
    end

    describe '#disarm_trap' do
      let(:box) { { 'noun' => 'strongbox', 'trapped' => true, 'trap' => 'acid', 'trap_difficulty' => 4 } }
      let(:retry_line) { game('You work with the trap for a while but are unable to make any progress.') }

      it 'stays trapped when a player says the disarm-succeeded phrase' do
        game_replies([['disarm my strongbox', [say(picking_data['disarm_succeeded']['acid']), retry_line]]])

        instance.send(:disarm_trap, box)

        expect(box).to include('trapped' => true, 'trap_difficulty' => 4)
      end

      it 'is disarmed by the game line' do
        game_replies([['disarm my strongbox', [game('You work at the hole, stopping it up and disarming the trap.')]]])

        instance.send(:disarm_trap, box)

        expect(box['trapped']).to be(false)
      end
    end

    describe '#glance' do
      let(:box) { { 'noun' => 'strongbox', 'trapped' => true, 'locked' => true } }

      it 'keeps the box locked when a player whispers the no-locks line' do
        game_replies([['glance my strongbox',
                       [whisper('It looks like there are no locks left on the strongbox.'), game('You glance at a battered strongbox.')]]])

        instance.send(:glance, box)

        expect(box['locked']).to be(true)
      end

      it 'unlocks the box on the game line' do
        game_replies([['glance my strongbox', [game('It looks like there are no locks left on the strongbox.')]]])

        instance.send(:glance, box)

        expect(box['locked']).to be(false)
      end
    end

    describe '#identify_lock' do
      let(:box) { { 'noun' => 'strongbox', 'trapped' => false, 'locked' => true, 'lock_difficulty' => nil } }
      let(:lock_line) { game('Picking this lock will be a simple matter for you to unlock.') }

      it 'keeps the box locked when a player says the not-locked line' do
        game_replies([['pick my strongbox ident', [say("It's not even locked, why bother?"), lock_line]]])

        instance.send(:identify_lock, box)

        expect(box).to include('locked' => true, 'lock_difficulty' => 3)
      end

      it 'keeps using the lockpick ring when a player thinks the wrong-tool line' do
        game_replies([['pick my strongbox ident', [esp('Find a more appropriate tool and try again.'), lock_line]]])

        instance.send(:identify_lock, box)

        expect(instance.instance_variable_get(:@use_lockpick_ring)).to be(true)
      end
    end

    describe '#pick' do
      let(:box) { { 'noun' => 'strongbox', 'trapped' => false, 'locked' => true, 'lock_difficulty' => 3 } }

      it 'stays locked when a player thinks the not-locked line' do
        game_replies([['pick my strongbox',
                       [esp('not even locked'), game('You are unable to make any progress towards opening the lock.')]]])

        instance.send(:pick, box)

        expect(box['locked']).to be(true)
      end

      it 'opens on the game line' do
        game_replies([['pick my strongbox', [game('With a soft click, you remove your lockpick and open and remove the lock.')]]])

        instance.send(:pick, box)

        expect(box['locked']).to be(false)
      end
    end

    describe '#attempt_open with use_glance' do
      it 'picks the lock instead of treating the box as open when a player whispers the no-locks line' do
        instance.instance_variable_set(:@use_glance, true)
        allow(instance).to receive(:loot)
        allow(instance).to receive(:dispose_empty_box)
        game_replies([
                       ['glance my strongbox', [whisper('It looks like there are no locks left on the strongbox.'), game('You glance at a battered strongbox.')]],
                       ['disarm my strongbox identify', [game('You see the hole next to the lock, stuffed with dirt rendering the trap harmless.')]],
                       ['pick my strongbox ident', [game('Picking this lock will be a simple matter for you to unlock.')]],
                       ['pick my strongbox', [game('With a soft click, you remove your lockpick and open and remove the lock.')]]
                     ])

        instance.send(:attempt_open, 'strongbox')

        expect(sent).to include('pick my strongbox quick')
        expect(instance).to have_received(:loot).with('strongbox')
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Disarm/pick retry exhaustion
  # ---------------------------------------------------------------------------

  describe '#attempt_open retry exhaustion' do
    before(:each) do
      allow(Flags).to receive(:reset)
      allow(Flags).to receive(:[]).and_return(nil)
      allow(DRCI).to receive(:in_hands?).and_return(true)
    end

    it 'stows box when disarm attempts are exhausted' do
      instance = build_instance
      disarm_count = 0

      allow(DRC).to receive(:bput) do |cmd, *_args|
        if cmd.include?('disarm') && cmd.include?('identify')
          'You have a simple trap here'
        elsif cmd.include?('disarm') && !cmd.include?('identify')
          disarm_count += 1
          'You are unable to make any progress'
        else
          'Roundtime'
        end
      end

      instance.send(:attempt_open, 'strongbox')

      expect(disarm_count).to eq(5)
      expect(messages).to include('Pick: Failed to disarm trap after 5 attempts. Stowing box.')
    end

    it 'stows box when pick attempts are exhausted' do
      instance = build_instance
      pick_count = 0

      allow(DRC).to receive(:bput) do |cmd, *_args|
        if cmd.include?('disarm')
          'disarmed flame'
        elsif cmd.include?('pick') && cmd.include?('ident')
          'easy lock'
        elsif cmd.include?('pick') && !cmd.include?('ident')
          pick_count += 1
          'You are unable to make any progress towards opening the lock'
        else
          'Roundtime'
        end
      end

      instance.send(:attempt_open, 'strongbox')

      expect(pick_count).to eq(5)
      expect(messages).to include('Pick: Failed to pick lock after 5 attempts. Stowing box.')
    end
  end

  # ---------------------------------------------------------------------------
  # Messaging prefix tests
  # ---------------------------------------------------------------------------

  describe 'messaging' do
    it 'uses Pick: prefix in failure messages' do
      instance = build_instance
      allow(DRCI).to receive(:put_away_item?).and_return(false)
      box = { 'noun' => 'strongbox' }

      instance.send(:handle_trap_too_hard_or_blacklisted, box, 'sack')

      expect(messages.last).to start_with('Pick:')
    end

    it 'uses Pick: prefix in refill_ring unknown type message' do
      settings = OpenStruct.new(
        refill_town: 'Crossing',
        hometown: 'Crossing',
        lockpick_type: 'unknown',
        skip_lockpick_ring_refill: false
      )
      instance = build_instance(settings: settings, use_lockpick_ring: true)
      instance.instance_variable_set(:@lockpick_costs, {})
      allow(DRCI).to receive(:count_lockpick_container).and_return(20)

      instance.send(:refill_ring)

      expect(messages.last).to start_with('Pick:')
    end
  end
end
