# frozen_string_literal: true

require 'ostruct'
require 'time'
require 'yaml'

require_relative 'spec_helper'

# Helper to create a Flags stub for tests that need it
# Use stub_const to avoid conflicts with other specs (e.g., workorders_spec.rb)
def stub_flags_class
  stub_const('Flags', Class.new do
    @flags = {}

    class << self
      def []=(key, value)
        @flags ||= {}
        @flags[key] = value
      end

      def [](key)
        @flags ||= {}
        @flags[key]
      end

      def reset(key)
        @flags ||= {}
        @flags[key] = false
      end

      def add(key, *_matchers)
        @flags ||= {}
        @flags[key] = false
      end

      def delete(key)
        @flags ||= {}
        @flags.delete(key)
      end

      def _reset_all
        @flags = {}
      end
    end
  end)
end

# Minimal stub modules for game interaction
# MockRoom for private forge testing - Room is defined in test_harness.rb
class MockRoom
  attr_accessor :id

  def initialize(id = 0)
    @id = id
  end
end

# Lich messaging mock
# Load the Forge class
load_lic_class('forge.lic', 'Forge')

RSpec.describe Forge do
  describe 'class constants' do
    # smith's 'here' runs forge with 'skip here'. On main, forge rejected that
    # ("DON'T MATCH ANY PATTERN"), so every pattern smith uses must accept it.
    describe 'ARG_DEFINITIONS' do
      let(:patterns) { Forge::ARG_DEFINITIONS }
      let(:here_arg) { ->(pattern) { pattern.find { |arg| arg[:name] == 'here' } } }

      it "accepts an optional 'here' in the item, instructions and enhancement patterns" do
        patterns.first(3).each do |pattern|
          expect(here_arg[pattern]).to include(optional: true)
          expect('here').to match(here_arg[pattern][:regex])
        end
      end

      it "matches only the word 'here', not a recipe noun that contains it" do
        here = here_arg[patterns.first][:regex]

        expect(%w[there hereby]).to all(satisfy { |word| word !~ here })
      end

      # lich-5's ArgParser takes a form's required arguments from the front,
      # in order, and only then finds its optional ones anywhere after them
      # (test/arg_parser_model.rb). The help lists each form's arguments in
      # the order they are defined, so an optional one listed before a
      # required one reads as a place it can never go: the help said
      # ";forge [finish] instructions <metal> <noun>", and a player typing
      # "stow" first got DON'T MATCH ANY PATTERN every time.
      it 'lists every optional argument after all the required ones, the order they are taken in' do
        patterns.each do |pattern|
          flags = pattern.map { |arg| arg[:optional] ? 1 : 0 }
          expect(flags).to eq(flags.sort), "#{pattern.map { |arg| arg[:name] }.join(' ')} lists an optional argument first"
        end
      end

      context 'with the arguments a player typed (2026-11-10)' do
        def parsed(line)
          ArgParserModel.parse(patterns, ArgParserModel.script_vars(line).drop(1))
        end

        it 'takes a finish after the noun, with skip, here and debug in any order after it' do
          expect(parsed('instructions bronze trunk stow here').to_h).to eq(instructions: 'instructions', metal: 'bronze', noun: 'trunk', finish: 'stow', here: 'here')
          expect(parsed('instructions bronze trunk here debug skip stow').to_h)
            .to eq(instructions: 'instructions', metal: 'bronze', noun: 'trunk', finish: 'stow', skip: 'skip', here: 'here', debug: 'debug')
          expect(parsed('weaponsmithing 4 "steel throwing hammer" steel hammer log').to_h)
            .to eq(book_type: 'weaponsmithing', chapter: '4', recipe_name: 'steel throwing hammer', metal: 'steel', noun: 'hammer', finish: 'log')
        end

        it 'still reads the instructions run taskmaster starts, which names no finish' do
          expect(parsed(ArgParserModel.caller_vars(['instructions', 'bronze', 'trunk', 'skip']).first).to_h)
            .to eq(instructions: 'instructions', metal: 'bronze', noun: 'trunk', skip: 'skip')
        end

        it 'still rejects a finish typed first, as the parser always has' do
          ['stow instructions bronze trunk here', 'hold trunk instructions bronze trunk', 'log weaponsmithing 4 "steel throwing hammer" steel hammer'].each do |line|
            expect { parsed(line) }.to raise_error(SystemExit)
          end
        end
      end

      it "keeps 'skip' optional in the same patterns" do
        patterns.first(3).each do |pattern|
          expect(pattern.find { |arg| arg[:name] == 'skip' }).to include(optional: true)
        end
      end
    end

    it 'defines TONGS_ERROR_PATTERNS as frozen array' do
      expect(Forge::TONGS_ERROR_PATTERNS).to be_frozen
      expect(Forge::TONGS_ERROR_PATTERNS).to include('You must be holding some metal tongs')
    end

    it 'defines FUEL_NEEDED_PATTERNS as frozen array' do
      expect(Forge::FUEL_NEEDED_PATTERNS).to be_frozen
      expect(Forge::FUEL_NEEDED_PATTERNS).to include('needs more fuel')
      expect(Forge::FUEL_NEEDED_PATTERNS).to include('Almost all of the coal has been consumed')
    end

    it 'defines BELLOWS_NEEDED_PATTERNS as frozen array' do
      expect(Forge::BELLOWS_NEEDED_PATTERNS).to be_frozen
      expect(Forge::BELLOWS_NEEDED_PATTERNS).to include('fire dims and produces less heat')
    end

    it 'defines TONGS_TURN_PATTERNS as frozen array' do
      expect(Forge::TONGS_TURN_PATTERNS).to be_frozen
      expect(Forge::TONGS_TURN_PATTERNS.length).to eq(6)
      expect(Forge::TONGS_TURN_PATTERNS).to include('straightening along the horn of the anvil')
    end

    it 'defines COOLING_PATTERNS as frozen array' do
      expect(Forge::COOLING_PATTERNS).to be_frozen
      expect(Forge::COOLING_PATTERNS).to include('in the slack tub')
      expect(Forge::COOLING_PATTERNS).to include('The metal is ready to be cooled')
    end

    it 'defines POUND_PATTERNS as frozen array' do
      expect(Forge::POUND_PATTERNS).to be_frozen
      expect(Forge::POUND_PATTERNS.length).to eq(6)
      expect(Forge::POUND_PATTERNS).to include('must be pounded free')
    end

    it 'defines GRINDSTONE_PATTERNS as frozen array' do
      expect(Forge::GRINDSTONE_PATTERNS).to be_frozen
      expect(Forge::GRINDSTONE_PATTERNS).to include('ready for grinding away of the excess metal')
      expect(Forge::GRINDSTONE_PATTERNS).to include('The armor is ready to be lightened')
    end

    it 'defines PLIERS_PATTERNS as frozen array' do
      expect(Forge::PLIERS_PATTERNS).to be_frozen
      expect(Forge::PLIERS_PATTERNS).to include('Some pliers are now required')
      expect(Forge::PLIERS_PATTERNS).to include('using pliers')
    end

    it 'defines OIL_PATTERNS as frozen array' do
      expect(Forge::OIL_PATTERNS).to be_frozen
      expect(Forge::OIL_PATTERNS).to include('in need of some oil to preserve')
      expect(Forge::OIL_PATTERNS).to include('metal will quickly rust')
    end

    it 'defines SPIN_SUCCESS_PATTERNS as frozen array' do
      expect(Forge::SPIN_SUCCESS_PATTERNS).to be_frozen
      expect(Forge::SPIN_SUCCESS_PATTERNS).to include('keeping it spinning fast')
    end

    it 'defines SPIN_FAILURE_PATTERNS as frozen array' do
      expect(Forge::SPIN_FAILURE_PATTERNS).to be_frozen
      expect(Forge::SPIN_FAILURE_PATTERNS).to include('not spinning fast enough')
    end

    it 'defines ASSEMBLE_SUCCESS_PATTERNS as frozen array' do
      expect(Forge::ASSEMBLE_SUCCESS_PATTERNS).to be_frozen
      expect(Forge::ASSEMBLE_SUCCESS_PATTERNS).to include('affix it securely in place')
    end

    it 'defines STAMP_PATTERNS as frozen array' do
      expect(Forge::STAMP_PATTERNS).to be_frozen
      expect(Forge::STAMP_PATTERNS).to include('carefully hammer the stamp')
    end

    it 'defines SWAP_PATTERNS as frozen array' do
      expect(Forge::SWAP_PATTERNS).to be_frozen
      expect(Forge::SWAP_PATTERNS).to include('You move')
    end

    it 'defines string constants for single patterns' do
      expect(Forge::TEMPER_START_PATTERN).to eq('You glance down at the hot coals of the forge')
      expect(Forge::TEMPER_CONTINUE_PATTERN).to eq('ensure even heating in the forge')
      expect(Forge::WIRE_BRUSH_PATTERN).to eq('The grinding has left many nicks and burs')
      expect(Forge::HANDLE_ASSEMBLY_PATTERN).to eq('now needs the handle assembled and pounded into place')
      expect(Forge::INGREDIENTS_PATTERN).to eq('Ingredients can be added')
      expect(Forge::INGOT_TOO_SMALL_PATTERN).to eq('You need a larger volume of metal')
      expect(Forge::ITEM_NOT_FOUND_PATTERN).to eq('I could not find what you were referring to')
      expect(Forge::OIL_EMPTY_PATTERN).to eq('Pour what')
      expect(Forge::FINAL_TOUCHES_PATTERN).to eq('Applying the final touches')
      expect(Forge::ROUNDTIME_PATTERN).to eq('Roundtime')
      expect(Forge::GRINDSTONE_SLOW_PATTERN).to eq('not spinning fast enough')
      expect(Forge::GET_SUCCESS_PATTERN).to eq('You get')
      expect(Forge::GET_FAILURE_PATTERN).to eq('What were you referring to?')
      expect(Forge::PUT_SUCCESS_PATTERN).to eq('You put')
      expect(Forge::ASSEMBLE_NOT_REQUIRED_PATTERN).to eq('is not required to continue crafting')
      expect(Forge::SPIN_MISSING_PATTERN).to eq('Turn what')
      expect(Forge::ANVIL_HAS_ITEM_PATTERN).to eq('anvil you see')
      expect(Forge::ANVIL_EMPTY_PATTERN).to eq('clean and ready')
      expect(Forge::FORGE_HAS_ITEM_PATTERN).to eq('forge you see')
      expect(Forge::FORGE_EMPTY_PATTERN).to eq('There is nothing')
    end

    # The private-forge entry patterns live in lich-5 DRCC; a local copy here
    # would silently drift from the commons version.
    it 'does not keep its own copy of the DRCC private-forge entry patterns' do
      expect(Forge.const_defined?(:PRIVATE_FORGE_ENTRY_SUCCESS, false)).to be(false)
      expect(Forge.const_defined?(:PRIVATE_FORGE_ENTRY_BLOCKED, false)).to be(false)
    end

    # The rental protocol lives in lich-5 DRCC too (#8219).
    it 'does not keep its own copy of the DRCC private forge rental lines' do
      %i[RENTAL_EXPIRE_PATTERN RENTAL_NOT_FOUND_PATTERNS RENTAL_RENEW_SUCCESS_PATTERNS RENTAL_WARNING_PATTERN RENTAL_RENEW_FAILURE_PATTERNS].each do |name|
        expect(Forge.const_defined?(name, false)).to be(false), "Forge::#{name} is defined"
      end
      expect(Forge.private_method_defined?(:eastern_utc_offset)).to be(false)
    end
  end

  describe 'private methods' do
    let(:forge_instance) { Forge.allocate }

    before do
      forge_instance.instance_variable_set(:@debug, false)
      forge_instance.instance_variable_set(:@bag, 'backpack')
      forge_instance.instance_variable_set(:@forging_belt, nil)
      forge_instance.instance_variable_set(:@item, 'sword')
      forge_instance.instance_variable_set(:@hammer, 'forging hammer')
      forge_instance.instance_variable_set(:@adjustable_tongs, false)
      forge_instance.instance_variable_set(:@stamp, false)
      forge_instance.instance_variable_set(:@finish, 'hold')
      forge_instance.instance_variable_set(:@metal, 'steel')
      forge_instance.instance_variable_set(:@bag_items, [])
      forge_instance.instance_variable_set(:@hometown, 'Crossing')
      forge_instance.instance_variable_set(:@next_spin, Time.now - 100)
      forge_instance.instance_variable_set(:@info, { 'finisher-room' => 1, 'finisher-number' => 1 })
    end

    # An item as lich-5's inventory feed lists it (Lich::Common::Inventory::Item's
    # readers). +long+ is its full name ("a steel ingot"); a held item's
    # relation is its hand.
    #
    # @return [OpenStruct]
    def feed_thing(id, noun, long, held: false)
      OpenStruct.new(id: id, noun: noun, name: long, long: long, held?: held, relation: held ? 'righthand' : nil,
                     parent_item: nil, container?: false, closed?: false, in_selector: nil)
    end

    # A container as the feed lists it, its contents linked to it ("in" it).
    #
    # @return [OpenStruct]
    def feed_bag(id, noun, contents, closed: false, in_selector: nil, relation: 'worn')
      bag = OpenStruct.new(id: id, noun: noun, name: noun, long: noun, held?: relation == 'righthand', relation: relation,
                           parent_item: nil, container?: true, closed?: closed, in_selector: in_selector)
      contents.each do |item|
        item.relation = 'in'
        item.parent_item = bag
      end
      bag.define_singleton_method(:contents) { |_where = nil| contents }
      bag
    end

    # A feed snapshot: every item (Snapshot#all, nested contents too), the
    # worn containers and the hands.
    #
    # @return [OpenStruct]
    def feed_snapshot(*worn, right_hand: nil, left_hand: nil)
      walk = ->(item) { [item, *(item.container? ? item.contents.flat_map(&walk) : [])] }
      all = [*worn, right_hand, left_hand].compact.flat_map(&walk)
      OpenStruct.new(all: all, worn: worn, right_hand: right_hand, left_hand: left_hand)
    end

    describe '#resolve_recipe_name' do
      it 'converts hone to metal weapon honing' do
        result = forge_instance.send(:resolve_recipe_name, 'hone')
        expect(result).to eq('metal weapon honing')
      end

      it 'converts balance to metal weapon balancing' do
        result = forge_instance.send(:resolve_recipe_name, 'balance')
        expect(result).to eq('metal weapon balancing')
      end

      it 'converts lighten to metal armor lightening' do
        result = forge_instance.send(:resolve_recipe_name, 'lighten')
        expect(result).to eq('metal armor lightening')
      end

      it 'converts reinforce to metal armor reinforcing' do
        result = forge_instance.send(:resolve_recipe_name, 'reinforce')
        expect(result).to eq('metal armor reinforcing')
      end

      it 'returns other recipe names unchanged' do
        result = forge_instance.send(:resolve_recipe_name, 'short sword')
        expect(result).to eq('short sword')
      end

      it 'returns nil for nil input' do
        result = forge_instance.send(:resolve_recipe_name, nil)
        expect(result).to be_nil
      end
    end

    describe '#debug_log' do
      it 'calls Lich::Messaging.msg when debug is true' do
        forge_instance.instance_variable_set(:@debug, true)
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: test message')
        forge_instance.send(:debug_log, 'test message')
      end

      it 'does not call Lich::Messaging.msg when debug is false' do
        forge_instance.instance_variable_set(:@debug, false)
        expect(Lich::Messaging).not_to receive(:msg)
        forge_instance.send(:debug_log, 'test message')
      end
    end

    describe '#error_log' do
      it 'calls Lich::Messaging.msg with bold styling' do
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: error message')
        forge_instance.send(:error_log, 'error message')
      end
    end

    describe '#info_log' do
      it 'calls Lich::Messaging.msg with plain styling' do
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: info message')
        forge_instance.send(:info_log, 'info message')
      end
    end

    describe '#validate_free_hand' do
      it 'passes when both hands are empty' do
        allow(DRC).to receive(:right_hand).and_return(nil)
        allow(DRC).to receive(:left_hand).and_return(nil)
        expect { forge_instance.send(:validate_free_hand) }.not_to raise_error
      end

      it 'passes when one hand has item and the other is free' do
        allow(DRC).to receive(:right_hand).and_return('sword')
        allow(DRC).to receive(:left_hand).and_return(nil)
        expect { forge_instance.send(:validate_free_hand) }.not_to raise_error
      end

      it 'exits when both hands hold non-target items' do
        allow(DRC).to receive(:right_hand).and_return('hammer')
        allow(DRC).to receive(:left_hand).and_return('shield')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Need a free hand/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Please stow extra items/)
        expect { forge_instance.send(:validate_free_hand) }.to raise_error(SystemExit)
      end
    end

    # Saelia log 2026-11-04 13:39: a 'hold' run left a loimic slender awl in
    # the left hand, the next run untied the mallet into the right, and
    # 'get my loimic ingot' got "You need a free hand to pick that up."
    describe '#free_hand_for_ingot' do
      let(:hands) { { left: nil, right: nil } }
      let(:stowed) { [] }

      before do
        forge_instance.instance_variable_set(:@hammer, 'silversteel mallet')
        forge_instance.instance_variable_set(:@metal, 'loimic')
        allow(DRC).to receive(:left_hand) { hands[:left] }
        allow(DRC).to receive(:right_hand) { hands[:right] }
        allow(DRCI).to receive(:in_right_hand?) { |item| hands[:right]&.include?(item.split.last) }
        allow(DRCC).to receive(:stow_crafting_item) do |name, _bag, _belt|
          stowed << name
          hands.each_key { |hand| hands[hand] = nil if hands[hand] == name }
          true
        end
        allow(forge_instance).to receive(:magic_cleanup)
      end

      it 'does nothing when a hand is already free' do
        hands[:right] = 'silversteel mallet'
        forge_instance.send(:free_hand_for_ingot)
        expect(stowed).to be_empty
      end

      it 'does nothing when both hands are empty' do
        forge_instance.send(:free_hand_for_ingot)
        expect(stowed).to be_empty
      end

      it 'stows the left-hand item and keeps the hammer in the right hand' do
        hands.merge!(left: 'slender awl', right: 'silversteel mallet')
        forge_instance.send(:free_hand_for_ingot)
        expect(stowed).to eq(['slender awl'])
        expect(hands).to eq(left: nil, right: 'silversteel mallet')
      end

      it 'stows the right-hand item when the hammer is in the left hand' do
        hands.merge!(left: 'silversteel mallet', right: 'slender awl')
        forge_instance.send(:free_hand_for_ingot)
        expect(stowed).to eq(['slender awl'])
        expect(hands).to eq(left: 'silversteel mallet', right: nil)
      end

      it 'exits instead of attempting the get when the stow leaves both hands full' do
        hands.merge!(left: 'slender awl', right: 'silversteel mallet')
        allow(DRCC).to receive(:stow_crafting_item).with('slender awl', anything, anything).and_return(false)
        allow(DRCC).to receive(:stow_crafting_item).with('silversteel mallet', anything, anything)
        expect(Lich::Messaging).to receive(:msg).with('plain', /Stowing slender awl/)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Need a free hand for the loimic ingot, but could not stow slender awl.')
        expect { forge_instance.send(:free_hand_for_ingot) }.to raise_error(SystemExit)
      end

      it 'frees the hand before prep_ingot asks for the ingot' do
        hands.merge!(left: 'slender awl', right: 'silversteel mallet')
        allow(forge_instance).to receive(:ready_hammer_with_tongs)
        allow(DRC).to receive(:bput)
        allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
        expect(DRCC).to receive(:get_crafting_item).with('loimic ingot', 'backpack', [], nil, true) do
          expect(hands[:left]).to be_nil
        end
        forge_instance.send(:prep_ingot)
        expect(stowed).to eq(['slender awl'])
      end
    end

    describe '#prepare_item_in_left_hand' do
      it 'returns true immediately when item already in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(true)
        expect(DRC).not_to receive(:bput)
        expect(forge_instance.send(:prepare_item_in_left_hand)).to eq(true)
      end

      it 'gets item from anvil and ensures in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(false, true)
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRC).to receive(:bput).with('get sword on anvil', 'You get', 'What were you referring to?').and_return('You get')
        expect(forge_instance.send(:prepare_item_in_left_hand)).to eq(true)
      end

      it 'logs error when get fails' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(false, true)
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput).and_return('What were you referring to?')
        expect(Lich::Messaging).to receive(:msg).with('bold', /Failed to get sword/)
        forge_instance.send(:prepare_item_in_left_hand, 'on anvil', 'grindstone work')
      end
    end

    describe '#check_rental_status' do
      before { stub_flags_class }

      it 'reads the notice by its noun' do
        expect(DRCC).to receive(:private_forge_rental_minutes_left).with('notice').and_return(nil)
        forge_instance.send(:check_rental_status)
      end

      it 'does nothing when the notice cannot be read' do
        allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(nil)
        expect(forge_instance).not_to receive(:renew_forge_rental)
        expect(Lich::Messaging).not_to receive(:msg)
        expect(forge_instance.send(:check_rental_status)).to be_nil
      end

      it 'renews when fewer than 10 minutes remain' do
        allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(4)
        allow(forge_instance).to receive(:renew_forge_rental)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: RENTAL LOW (4 min) - PRE-EMPTIVELY RENEWING')
        forge_instance.send(:check_rental_status)
        expect(forge_instance).to have_received(:renew_forge_rental)
      end

      it 'renews a rental already past its expiry' do
        allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(-3)
        allow(Lich::Messaging).to receive(:msg)
        allow(forge_instance).to receive(:renew_forge_rental)
        forge_instance.send(:check_rental_status)
        expect(forge_instance).to have_received(:renew_forge_rental)
      end

      it 'logs the minutes left without renewing between 10 and 20' do
        allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(15)
        expect(forge_instance).not_to receive(:renew_forge_rental)
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: Rental has 15 minutes remaining')
        forge_instance.send(:check_rental_status)
      end

      it 'stays quiet with 20 minutes or more left' do
        allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(45)
        expect(forge_instance).not_to receive(:renew_forge_rental)
        expect(Lich::Messaging).not_to receive(:msg)
        forge_instance.send(:check_rental_status)
      end
    end

    describe '#renew_forge_rental' do
      before do
        stub_flags_class
        Flags.add('forge-rental-warning', 'test')
        Flags['forge-rental-warning'] = true
        allow(Lich::Messaging).to receive(:msg)
      end

      it 'marks the notice by its noun and resets the forge-rental-warning flag' do
        expect(DRCC).to receive(:renew_private_forge_rental).with('notice').and_return(:renewed)
        forge_instance.send(:renew_forge_rental)
        expect(Flags['forge-rental-warning']).to eq(false)
      end

      {
        renewed: ['plain', 'Forge: RENTAL RENEWED'],
        no_coin: ['bold', 'Forge: INSUFFICIENT FUNDS TO RENEW RENTAL'],
        no_notice: ['bold', 'Forge: COULD NOT FIND NOTICE - CHECK LOCATION'],
        no_reply: ['bold', 'Forge: RENTAL RENEWAL NOT CONFIRMED - CHECK THE NOTICE']
      }.each do |outcome, (style, message)|
        it "announces the renewal, then logs #{message.inspect} on :#{outcome}" do
          allow(DRCC).to receive(:renew_private_forge_rental).and_return(outcome)
          forge_instance.send(:renew_forge_rental)
          expect(Lich::Messaging).to have_received(:msg).with('bold', 'Forge: FORGE RENTAL EXPIRING - AUTO-RENEWING').ordered
          expect(Lich::Messaging).to have_received(:msg).with(style, message).ordered
        end
      end

      it 'does not log a renewal unless DRCC renewed' do
        %i[no_coin no_notice no_reply].each do |outcome|
          allow(DRCC).to receive(:renew_private_forge_rental).and_return(outcome)
          forge_instance.send(:renew_forge_rental)
        end
        expect(Lich::Messaging).not_to have_received(:msg).with('plain', 'Forge: RENTAL RENEWED')
      end
    end

    describe '#find_item' do
      it 'sets up for enhancement when item in hands' do
        allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
        forge_instance.send(:find_item)
        expect(forge_instance.instance_variable_get(:@recipe_name)).to eq('metal weapon balancing')
        expect(forge_instance.instance_variable_get(:@command)).to eq('analyze my sword')
      end

      it 'sets up for anvil work when item on anvil' do
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRC).to receive(:bput).with('look on anvil', anything, anything).and_return('anvil you see')
        forge_instance.send(:find_item)
        expect(forge_instance.instance_variable_get(:@recipe_name)).to eq('metal thing')
        expect(forge_instance.instance_variable_get(:@location)).to eq('on anvil')
        expect(forge_instance.send(:home_command)).to eq('pound sword on anvil with my forging hammer')
      end

      it 'sets up for temper when item on forge' do
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRC).to receive(:bput).with('look on anvil', anything, anything).and_return('clean and ready')
        allow(DRC).to receive(:bput).with('look on forge', anything, anything).and_return('forge you see')
        forge_instance.send(:find_item)
        expect(forge_instance.instance_variable_get(:@recipe_name)).to eq('temper')
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('tongs')
        expect(forge_instance.instance_variable_get(:@location)).to eq('on forge')
        expect(forge_instance.send(:home_command)).to eq('turn sword on forge with my tongs')
      end

      it 'exits with error when item not found' do
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRC).to receive(:bput).with('look on anvil', anything, anything).and_return('clean and ready')
        allow(DRC).to receive(:bput).with('look on forge', anything, anything).and_return('There is nothing')
        allow(DRC).to receive(:bput) # Allow magic_cleanup bput calls
        allow(DRCC).to receive(:stow_crafting_item)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: sword not found on anvil, forge, or in hands.')
        expect { forge_instance.send(:find_item) }.to raise_error(SystemExit)
      end
    end

    describe '#restow_ingot' do
      # A real split line names the stow container by its noun, with the
      # period outside the capture: "... leave the portion you won't be using
      # in your pack." (Mahtra, 2026-09-22 08:54:04, ingot from her duffel bag).
      def split_into(container)
        Flags['ingot-restow'] = Forge::INGOT_RESTOW_PATTERN.match(
          "You realize the sword will not require as much metal as you have, and so you split the ingot and leave the portion you won't be using in your #{container}."
        )
      end

      before do
        stub_flags_class
        Flags.add('ingot-restow', /pattern/)
        forge_instance.instance_variable_set(:@metal, 'bronze')
        forge_instance.instance_variable_set(:@forging_belt, nil)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(forge_instance).to receive(:swap_tool)
      end

      it 'moves the portion from the stow container named in the line, by its whole noun, to the crafting container' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        $right_hand = 'hammer'
        split_into('pack')
        expect(DRCC).to receive(:stow_crafting_item).with('hammer', 'duffel bag', nil).ordered
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack').ordered.and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('bronze ingot', 'my duffel bag').ordered.and_return(true)
        expect(forge_instance).to receive(:swap_tool).with('hammer').ordered
        forge_instance.send(:restow_ingot)
        expect(Flags['ingot-restow']).to be(false)
      end

      it 'puts the leftover away by the new id the hand shows once it is got by name' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        $right_hand = nil
        $hand_ids = { 'bronze ingot' => '38751059' }
        split_into('pack')
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack') { $left_hand = 'bronze ingot' }
        expect(DRCI).to receive(:put_away_item?).with('#38751059', 'my duffel bag').and_return(true)
        forge_instance.send(:restow_ingot)
      end

      # 2026-12-22 player log (a bola): `get my steel ingot from my pack`,
      # then `put #103268316 in my duffel bag`.
      context 'with the containers worn and the feed answering' do
        let(:pack) { OpenStruct.new(name: "scuffed traveler's pack", noun: 'pack', id: '102971500') }
        let(:duffel) { OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '102971544') }

        before do
          forge_instance.instance_variable_set(:@bag, 'duffel bag')
          $worn_items = [pack, duffel]
          $right_hand = nil
          # The read before the split: the bronze ingot the run took was in the pack.
          forge_instance.instance_variable_set(:@inventory_snapshot, feed_snapshot(feed_bag('102971500', 'pack', [feed_thing('103263102', 'ingot', 'a bronze ingot')])))
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(Object.new)
          split_into('pack')
        end

        it 'gets the leftover from the pack by its new id and puts it in the duffel bag by id' do
          allow(DRCI).to receive(:stored_ids).with('bronze ingot', '102971500', snapshot: anything).and_return(%w[103263102 103268316])
          expect(DRCI).to receive(:get_item?).with('#103268316', '#102971500') do
            $left_hand = 'bronze ingot'
            $hand_ids = { 'bronze ingot' => '103268316' }
            true
          end
          expect(DRCI).to receive(:put_away_item?).with('#103268316', '#102971544').and_return(true)
          forge_instance.send(:restow_ingot)
        end

        it 'gets by name from the pack by id when the feed shows no single new ingot' do
          allow(DRCI).to receive(:stored_ids).and_return(%w[1 2])
          expect(DRCI).to receive(:get_item?).with('bronze ingot', '#102971500').and_return(true)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
          forge_instance.send(:restow_ingot)
        end

        it 'gets by name when the get by the new id fails' do
          allow(DRCI).to receive(:stored_ids).and_return(%w[103268316])
          expect(DRCI).to receive(:get_item?).with('#103268316', '#102971500').ordered.and_return(false)
          expect(DRCI).to receive(:get_item?).with('bronze ingot', '#102971500').ordered.and_return(true)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
          forge_instance.send(:restow_ingot)
        end

        it 'gets by name when the feed does not answer' do
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
          expect(DRCI).to receive(:get_item?).with('bronze ingot', '#102971500').and_return(true)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
          forge_instance.send(:restow_ingot)
        end
      end

      it 'moves it when the crafting container merely contains the word, like a backpack or leather-pack and the pack' do
        ['backpack', 'leather-pack', 'pack.basket'].each do |bag|
          forge_instance.instance_variable_set(:@bag, bag)
          $right_hand = 'hammer'
          split_into('pack')
          expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack').and_return(true)
          expect(DRCI).to receive(:put_away_item?).with('bronze ingot', "my #{bag}").and_return(true)
          forge_instance.send(:restow_ingot)
        end
      end

      # The report's log (2026-11-06): the ingot came out of "a blacksmith's
      # lootsack" (crafting_container), and each of 28 splits said "in your
      # backpack." (the stow container), where taskmaster never looked.
      it "moves the reporter's portion from the backpack to the lootsack" do
        forge_instance.instance_variable_set(:@bag, 'lootsack')
        $right_hand = 'ball-peen hammer'
        Flags['ingot-restow'] = Forge::INGOT_RESTOW_PATTERN.match(
          "You realize the waterproof case will not require as much metal as you have, and so you split the ingot and leave the portion you won't be using in your backpack."
        )
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my backpack').and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('bronze ingot', 'my lootsack').and_return(true)
        forge_instance.send(:restow_ingot)
      end

      it 'moves it by the plain noun on a resume run, which has no metal' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        forge_instance.instance_variable_set(:@metal, nil)
        $right_hand = 'hammer'
        split_into('pack')
        expect(DRCI).to receive(:get_item?).with('ingot', 'my pack').and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('ingot', 'my duffel bag').and_return(true)
        forge_instance.send(:restow_ingot)
        expect(Flags['ingot-restow']).to be(false)
      end

      it 'leaves it when the stow container is the crafting container' do
        ["traveler's pack", 'pack', 'Pack'].each do |bag|
          forge_instance.instance_variable_set(:@bag, bag)
          split_into('pack')
          expect(DRCI).not_to receive(:get_item?)
          expect(DRCC).not_to receive(:stow_crafting_item)
          forge_instance.send(:restow_ingot)
        end
      end

      it 'does nothing without a match' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        Flags['ingot-restow'] = false
        expect(DRCI).not_to receive(:get_item?)
        forge_instance.send(:restow_ingot)
      end

      # The work loop restows right after the command that split the ingot,
      # before the result is handled: handling a Roundtime can finish the item
      # and exit, which would leave the portion where the game put it.
      it 'is called by the work loop after the splitting command and before its result is handled' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        forge_instance.instance_variable_set(:@command, 'pound ingot on anvil with my hammer')
        allow(DRCA).to receive(:crafting_magic_routine)
        allow(forge_instance).to receive(:assemble_part)
        expect(forge_instance).to receive(:execute_work_command).ordered do
          split_into('pack')
          'Roundtime'
        end
        expect(forge_instance).to receive(:restow_ingot).ordered.and_call_original
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack').ordered.and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('bronze ingot', 'my duffel bag').ordered.and_return(true)
        expect(forge_instance).to receive(:handle_work_result).with('Roundtime').ordered.and_raise(RuntimeError, 'end of work loop')
        expect { forge_instance.send(:work) }.to raise_error(RuntimeError, 'end of work loop')
      end

      it 'says so when the portion cannot be got, and puts nothing away' do
        forge_instance.instance_variable_set(:@bag, 'duffel bag')
        $right_hand = 'hammer'
        split_into('pack')
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack').and_return(false)
        expect(DRCI).not_to receive(:put_away_item?)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Could not get the leftover bronze ingot from your pack, so it stays there.')
        expect(forge_instance).to receive(:swap_tool).with('hammer')
        forge_instance.send(:restow_ingot)
      end

      it 'logs error when put_away fails, with nothing in hand to stow or swap back' do
        forge_instance.instance_variable_set(:@bag, 'backpack')
        $right_hand = nil
        split_into('pack')
        expect(DRCC).not_to receive(:stow_crafting_item)
        expect(forge_instance).not_to receive(:swap_tool)
        expect(DRCI).to receive(:get_item?).with('bronze ingot', 'my pack').and_return(true)
        expect(DRCI).to receive(:put_away_item?).with('bronze ingot', 'my backpack').and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Failed to stow bronze ingot in backpack.')
        forge_instance.send(:restow_ingot)
      end
    end

    describe '#handle_fuel_needed' do
      it 'uses tongs when adjustable_tongs is true' do
        forge_instance.instance_variable_set(:@adjustable_tongs, true)
        expect(forge_instance).to receive(:swap_tool).with('shovel')
        forge_instance.send(:handle_fuel_needed)
        expect(forge_instance.instance_variable_get(:@command)).to eq('push fuel with my tongs')
      end

      it 'uses shovel when adjustable_tongs is false' do
        forge_instance.instance_variable_set(:@adjustable_tongs, false)
        expect(forge_instance).to receive(:swap_tool).with('shovel')
        forge_instance.send(:handle_fuel_needed)
        expect(forge_instance.instance_variable_get(:@command)).to eq('push fuel with my shovel')
      end
    end

    describe '#handle_pounding' do
      it 'puts item on anvil if in hands' do
        allow(DRCI).to receive(:in_hands?).with('sword').and_return(true)
        expect(DRC).to receive(:bput).with('put my sword on anvil', 'You put')
        expect(forge_instance).to receive(:swap_tool).with('forging hammer')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        forge_instance.send(:handle_pounding)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pound sword on anvil with my forging hammer')
      end

      it 'skips put if item not in hands' do
        allow(DRCI).to receive(:in_hands?).with('sword').and_return(false)
        expect(DRC).not_to receive(:bput).with('put my sword on anvil', anything)
        expect(forge_instance).to receive(:swap_tool).with('forging hammer')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        forge_instance.send(:handle_pounding)
      end
    end

    describe '#handle_grindstone' do
      before do
        forge_instance.instance_variable_set(:@show_progress, false)
      end

      it 'prepares item in left hand when not already there' do
        forge_instance.instance_variable_set(:@resume, false)
        allow(DRCI).to receive(:in_left_hand?).and_return(false)
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRCI).to receive(:in_right_hand?).and_return(false)
        allow(DRC).to receive(:bput).and_return('You get')
        allow(DRCC).to receive(:stow_crafting_item)
        allow(forge_instance).to receive(:ensure_item_in_left_hand)
        forge_instance.send(:handle_grindstone)
        expect(forge_instance.instance_variable_get(:@command)).to eq('push grindstone with my sword')
      end

      it 'sets home_tool to wire brush when resuming' do
        forge_instance.instance_variable_set(:@resume, true)
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:handle_grindstone)
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('wire brush')
      end
    end

    describe '#handle_pliers' do
      before do
        forge_instance.instance_variable_set(:@show_progress, false)
      end

      it 'prepares item in left hand and swaps to pliers' do
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        expect(forge_instance).to receive(:swap_tool).with('pliers')
        forge_instance.send(:handle_pliers)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pull my sword with my pliers')
      end
    end

    describe '#handle_oiling' do
      before do
        forge_instance.instance_variable_set(:@location, 'on anvil')
        forge_instance.instance_variable_set(:@home_tool, 'hammer')
        forge_instance.instance_variable_set(:@show_progress, false)
      end

      it 'gets item when not in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(false, true)
        allow(DRCI).to receive(:in_right_hand?).and_return(false)
        # prepare_item_in_left_hand/handle_oiling now stow BOTH hands (via
        # stow_both_hands) before retrieving the item, so stow_crafting_item is
        # called once per hand.
        expect(DRCC).to receive(:stow_crafting_item).twice
        expect(DRC).to receive(:bput).with('get sword on anvil', 'You get', 'What were you referring to?').and_return('You get')
        expect(forge_instance).to receive(:swap_tool).with('oil', true)
        forge_instance.send(:handle_oiling)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pour my oil on my sword')
      end

      it 'always gets item when home_tool is tongs (temper)' do
        forge_instance.instance_variable_set(:@home_tool, 'tongs')
        forge_instance.instance_variable_set(:@location, 'on forge')
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(true)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput).with('get sword on forge', anything, anything).and_return('You get')
        allow(forge_instance).to receive(:swap_tool)
        forge_instance.send(:handle_oiling)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pour my oil on my sword')
        expect(forge_instance).to have_received(:swap_tool).with('oil', true)
      end
    end

    describe '#forge_in_room? and #ensure_forge (temper forge guard)' do
      it 'FORGE_MISSING_PATTERN matches no-forge responses' do
        expect(Forge::FORGE_MISSING_PATTERN).to be_a(Regexp)
        expect('I could not find').to match(Forge::FORGE_MISSING_PATTERN)
        expect('What were you referring to').to match(Forge::FORGE_MISSING_PATTERN)
      end

      it 'forge_in_room? is true when the forge holds an item' do
        allow(DRC).to receive(:bput).and_return(Forge::FORGE_HAS_ITEM_PATTERN)
        expect(forge_instance.send(:forge_in_room?)).to be true
      end

      it 'forge_in_room? is true when the forge is empty' do
        allow(DRC).to receive(:bput).and_return(Forge::FORGE_EMPTY_PATTERN)
        expect(forge_instance.send(:forge_in_room?)).to be true
      end

      it 'forge_in_room? is false when there is no forge in the room' do
        allow(DRC).to receive(:bput).and_return('I could not find')
        expect(forge_instance.send(:forge_in_room?)).to be false
      end

      it 'ensure_forge does not search when a forge is already present' do
        allow(forge_instance).to receive(:forge_in_room?).and_return(true)
        expect(DRCC).not_to receive(:find_anvil)
        forge_instance.send(:ensure_forge)
      end

      it 'ensure_forge walks to a free anvil room when the current room has no forge' do
        allow(forge_instance).to receive(:forge_in_room?).and_return(false, true)
        expect(DRCC).to receive(:find_anvil).with('Crossing')
        forge_instance.send(:ensure_forge)
      end

      it 'ensure_forge exits when no forge can be found even after searching' do
        allow(forge_instance).to receive(:forge_in_room?).and_return(false, false)
        allow(DRCC).to receive(:find_anvil)
        expect(forge_instance).to receive(:cleanup_and_exit).with(/Could not find a forge/)
        forge_instance.send(:ensure_forge)
      end
    end

    describe '#handle_handle_assembly' do
      it 'gets item, assembles, puts back, and sets up pounding' do
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        expect(DRC).to receive(:bput).with('get sword from anvil', 'You get', 'What were you referring to?').and_return('You get')
        expect(forge_instance).to receive(:assemble_part)
        expect(DRC).to receive(:bput).with('put my sword on anvil', 'You put')
        expect(forge_instance).to receive(:swap_tool).with('forging hammer')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        forge_instance.send(:handle_handle_assembly)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pound sword on anvil with my forging hammer')
      end
    end

    describe '#handle_roundtime' do
      before do
        stub_flags_class
        Flags.add('work-done', 'pattern')
        forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
        forge_instance.instance_variable_set(:@home_action, :pound)
      end

      it 'calls complete_crafting when work-done flag is set' do
        Flags['work-done'] = true
        expect(forge_instance).to receive(:waitrt?)
        expect(forge_instance).to receive(:complete_crafting)
        expect(forge_instance).to receive(:swap_tool).with('forging hammer')
        forge_instance.send(:handle_roundtime)
      end

      it 'swaps to home tool and sets home command' do
        Flags['work-done'] = false
        expect(forge_instance).to receive(:waitrt?)
        expect(forge_instance).to receive(:swap_tool).with('forging hammer')
        forge_instance.send(:handle_roundtime)
        expect(forge_instance.instance_variable_get(:@command)).to eq('pound sword on anvil with my forging hammer')
      end

      it 'adjusts tongs when home_tool is hammer' do
        Flags['work-done'] = false
        forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
        forge_instance.instance_variable_set(:@hammer, 'forging hammer')
        expect(forge_instance).to receive(:waitrt?)
        expect(forge_instance).to receive(:swap_tool)
        expect(DRCC).to receive(:get_adjust_tongs?).with('tongs', 'backpack', [], nil, false)
        forge_instance.send(:handle_roundtime)
      end
    end

    describe '#assemble_part' do
      before do
        stub_flags_class
        Flags.add('forge-assembly', 'pattern')
      end

      it 'does nothing when flag is not set' do
        Flags['forge-assembly'] = false
        expect(DRCC).not_to receive(:get_crafting_item)
        forge_instance.send(:assemble_part)
      end

      it 'gets part and assembles when flag is set' do
        Flags['forge-assembly'] = ['full match', 'leather', 'cord']
        $right_hand = 'tongs'
        allow(DRCC).to receive(:get_crafting_item).with('leather cord', 'backpack', nil, nil, true).and_return(true)
        expect(DRC).to receive(:bput).with('assemble my sword with my leather cord', *Forge::ASSEMBLE_SUCCESS_PATTERNS, Forge::ASSEMBLE_NOT_REQUIRED_PATTERN).and_return('affix it securely in place')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        forge_instance.send(:assemble_part)
      end

      it 'stows part when not required' do
        Flags['forge-assembly'] = ['full match', 'leather', 'strips']
        $right_hand = nil
        allow(DRCC).to receive(:get_crafting_item).with('leather strips', 'backpack', nil, nil, true).and_return(true)
        expect(DRC).to receive(:bput).and_return('is not required to continue crafting')
        expect(DRCI).to receive(:put_away_item?).with('leather strips', 'my backpack')
        forge_instance.send(:assemble_part)
      end

      it 'exits with error when part not found' do
        Flags['forge-assembly'] = ['full match', 'wooden', 'hilt']
        $right_hand = nil
        allow(DRCC).to receive(:get_crafting_item).with('wooden hilt', 'backpack', nil, nil, true).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Missing wooden hilt. Cannot continue assembly.')
        expect { forge_instance.send(:assemble_part) }.to raise_error(SystemExit)
      end
    end

    describe '#spin_grindstone' do
      it 'returns immediately if next_spin is in the future' do
        forge_instance.instance_variable_set(:@next_spin, Time.now + 100)
        expect(DRC).not_to receive(:bput)
        forge_instance.send(:spin_grindstone)
      end

      it 'spins and sets next_spin on success' do
        forge_instance.instance_variable_set(:@next_spin, Time.now - 100)
        expect(DRC).to receive(:bput).with('turn grind', *Forge::SPIN_SUCCESS_PATTERNS, *Forge::SPIN_FAILURE_PATTERNS, Forge::SPIN_MISSING_PATTERN).and_return('keeping it spinning fast')
        forge_instance.send(:spin_grindstone)
        expect(forge_instance.instance_variable_get(:@next_spin)).to be > Time.now
      end

      it 'finds grindstone when Turn what returned' do
        forge_instance.instance_variable_set(:@next_spin, Time.now - 100)
        expect(DRC).to receive(:bput).and_return('Turn what', 'keeping it spinning fast')
        expect(DRCC).to receive(:find_grindstone).with('Crossing')
        forge_instance.send(:spin_grindstone)
      end
    end

    describe '#swap_tool' do
      # swap_tool ends by calling verify_tool_in_hand, which exits the script if
      # the tool is not in hand. These examples exercise the tool-selection
      # branches (the DRCC calls), not the post-swap verification, so neutralize
      # the verify step to keep a failed check from terminating the run.
      before { allow(forge_instance).to receive(:verify_tool_in_hand) }

      it 'uses adjustable tongs when switching to tongs' do
        forge_instance.instance_variable_set(:@adjustable_tongs, true)
        expect(DRCC).to receive(:get_adjust_tongs?).with('tongs', 'backpack', [], nil, true)
        forge_instance.send(:swap_tool, 'tongs')
      end

      it 'uses adjustable tongs when switching to shovel' do
        forge_instance.instance_variable_set(:@adjustable_tongs, true)
        expect(DRCC).to receive(:get_adjust_tongs?).with('shovel', 'backpack', [], nil, true)
        forge_instance.send(:swap_tool, 'shovel')
      end

      it 'gets tongs directly when not adjustable' do
        forge_instance.instance_variable_set(:@adjustable_tongs, false)
        allow(DRCI).to receive(:in_hands?).with('tongs').and_return(false)
        expect(DRCC).to receive(:get_crafting_item).with('tongs', 'backpack', [], nil)
        forge_instance.send(:swap_tool, 'tongs')
      end

      it 'stows right hand and gets new tool for non-tongs' do
        forge_instance.instance_variable_set(:@adjustable_tongs, false)
        $right_hand = 'hammer'
        allow(DRCI).to receive(:in_hands?).with('bellows').and_return(false)
        expect(DRCC).to receive(:stow_crafting_item).with('hammer', 'backpack', nil)
        expect(DRCC).to receive(:get_crafting_item).with('bellows', 'backpack', [], nil, false)
        forge_instance.send(:swap_tool, 'bellows')
      end

      it 'does nothing if already holding the tool' do
        forge_instance.instance_variable_set(:@adjustable_tongs, false)
        allow(DRCI).to receive(:in_hands?).with('hammer').and_return(true)
        expect(DRCC).not_to receive(:get_crafting_item)
        expect(DRCC).not_to receive(:stow_crafting_item)
        forge_instance.send(:swap_tool, 'hammer')
      end
    end

    describe '#ensure_item_in_left_hand' do
      it 'returns immediately when item is in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(true)
        expect(DRC).not_to receive(:bput)
        forge_instance.send(:ensure_item_in_left_hand)
      end

      it 'swaps hands when item in right hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(false)
        allow(DRCI).to receive(:in_right_hand?).with('sword').and_return(true)
        expect(DRC).to receive(:bput).with('swap', 'You move', 'You have nothing')
        forge_instance.send(:ensure_item_in_left_hand)
      end

      it 'accepts explicit item parameter' do
        allow(DRCI).to receive(:in_left_hand?).with('tongs').and_return(false)
        allow(DRCI).to receive(:in_right_hand?).with('tongs').and_return(true)
        expect(DRC).to receive(:bput).with('swap', 'You move', 'You have nothing')
        forge_instance.send(:ensure_item_in_left_hand, 'tongs')
      end

      it 'exits with error when item not in either hand' do
        allow(DRCI).to receive(:in_left_hand?).with('sword').and_return(false)
        allow(DRCI).to receive(:in_right_hand?).with('sword').and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: MISSING sword. Please find it and restart.')
        expect(forge_instance).to receive(:magic_cleanup)
        expect { forge_instance.send(:ensure_item_in_left_hand) }.to raise_error(SystemExit)
      end
    end

    describe '#complete_crafting' do
      before do
        $right_hand = 'hammer'
        allow(DRCC).to receive(:stow_crafting_item)
        allow(forge_instance).to receive(:magic_cleanup)
      end

      it 'logs item to forging logbook when finish is log' do
        forge_instance.instance_variable_set(:@finish, 'log')
        expect(DRCC).to receive(:logbook_item).with('forging', 'sword', 'backpack')
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: sword logged to forging logbook.')
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      it 'stows item when finish is stow' do
        forge_instance.instance_variable_set(:@finish, 'stow')
        expect(DRCC).to receive(:stow_crafting_item).with('sword', 'backpack', nil).and_return(true)
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: sword stowed in backpack.')
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      it 'logs failure when stow fails' do
        forge_instance.instance_variable_set(:@finish, 'stow')
        expect(DRCC).to receive(:stow_crafting_item).with('sword', 'backpack', nil).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Failed to stow sword. Item may still be in hand.')
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      it 'disposes item when finish is trash' do
        forge_instance.instance_variable_set(:@finish, 'trash')
        expect(DRCI).to receive(:dispose_trash).with('sword')
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: sword disposed.')
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      it 'holds item in hand when finish is hold' do
        forge_instance.instance_variable_set(:@finish, 'hold')
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: sword complete. Holding in hand.')
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      it 'stamps item when @stamp is true' do
        forge_instance.instance_variable_set(:@stamp, true)
        forge_instance.instance_variable_set(:@finish, 'hold')
        expect(forge_instance).to receive(:swap_tool).with('stamp')
        expect(DRC).to receive(:bput).with('mark my sword with my stamp', *Forge::STAMP_PATTERNS)
        expect(DRCC).to receive(:stow_crafting_item).with('stamp', 'backpack', nil)
        expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
      end

      # #8554. Every run ends with the oil poured on the item in the left
      # hand and the oil in the right, and "Applying the final touches"
      # hands the item back under a new id (2026-12-22 player log: the ring
      # hauberk went from #102051383 to #102091306). complete_crafting puts
      # the oil away first.
      context 'when the finished item comes back under a new id' do
        let(:old_id) { '102051383' }
        let(:new_id) { '102091306' }
        let(:belt) { { 'name' => 'forging belt', 'items' => ['forging hammer', 'tongs', 'shovel', 'pliers', 'bellows'] } }
        let(:stowed) { [] }

        def finish_holding(item, held_name, finish: 'stow')
          forge_instance.instance_variable_set(:@item, item)
          forge_instance.instance_variable_set(:@item_id, old_id)
          forge_instance.instance_variable_set(:@forging_belt, belt)
          forge_instance.instance_variable_set(:@bag, 'duffel bag')
          forge_instance.instance_variable_set(:@finish, finish)
          $right_hand = 'flask of oil'
          $left_hand = held_name
          $hand_ids = { 'flask of oil' => '102073175', held_name => new_id }
          allow(DRCC).to receive(:stow_crafting_item) do |name, _bag, _belt|
            stowed << name
            $right_hand = nil if name == 'flask of oil'
            true
          end
          expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
        end

        # The issue's closing condition. DRCC.stow_crafting_item ties a
        # belt-listed name to the belt unless it is an id ("#..."), so the
        # id is what sends the tongs into the crafting container.
        it 'stows finished tongs by their new id, with a forging belt that lists tongs' do
          finish_holding('tongs', 'steel tongs')
          expect(DRCC).to have_received(:stow_crafting_item).with("##{new_id}", 'duffel bag', belt)
          expect(stowed).to eq(['flask of oil', "##{new_id}"])
        end

        %w[shovel pliers bellows].each do |noun|
          it "stows finished #{noun} by the new id" do
            finish_holding(noun, "steel #{noun}")
            expect(stowed).to eq(['flask of oil', "##{new_id}"])
          end
        end

        it 'stows a finished hammer named like the forging hammer by its new id' do
          finish_holding('hammer', 'forging hammer')
          expect(stowed).to eq(['flask of oil', "##{new_id}"])
        end

        it 'trashes finished tongs by their new id' do
          expect(DRCI).to receive(:dispose_trash).with("##{new_id}")
          finish_holding('tongs', 'steel tongs', finish: 'trash')
        end

        it 'marks finished tongs by their new id' do
          forge_instance.instance_variable_set(:@stamp, true)
          allow(forge_instance).to receive(:swap_tool).with('stamp') do
            $right_hand = 'iron stamp'
            $hand_ids['iron stamp'] = '99627900'
          end
          expect(DRC).to receive(:bput).with("mark ##{new_id} with #99627900", *Forge::STAMP_PATTERNS)
          finish_holding('tongs', 'steel tongs', finish: 'hold')
        end

        it 'keeps the id after the run, so it is the one the item is known by' do
          finish_holding('tongs', 'steel tongs', finish: 'hold')
          expect(forge_instance.instance_variable_get(:@item_id)).to eq(new_id)
        end

        it 'still stows a finished hauberk by its new id' do
          finish_holding('hauberk', 'ring hauberk')
          expect(stowed).to eq(['flask of oil', "##{new_id}"])
        end

        # An enhancement keeps the item's id (2026-12-22 player log: the
        # hauberk stayed #102091306 through the temper and the lighten).
        it 'stows tempered tongs by the id they kept' do
          finish_holding('tongs', 'steel tongs')
          forge_instance.instance_variable_set(:@item_id, new_id)
          stowed.clear
          $right_hand = 'flask of oil'
          expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
          expect(stowed).to eq(['flask of oil', "##{new_id}"])
        end

        it 'names the tongs by noun, as before, when the oil stow fails and forging tongs are still held' do
          forge_instance.instance_variable_set(:@item, 'tongs')
          forge_instance.instance_variable_set(:@item_id, old_id)
          forge_instance.instance_variable_set(:@forging_belt, belt)
          forge_instance.instance_variable_set(:@finish, 'stow')
          $right_hand = 'clockwork tongs'
          $left_hand = 'steel tongs'
          $hand_ids = { 'clockwork tongs' => '99627832', 'steel tongs' => new_id }
          allow(DRCC).to receive(:stow_crafting_item) { |name, *| stowed << name && true }
          expect { forge_instance.send(:complete_crafting) }.to raise_error(SystemExit)
          expect(stowed).to eq(['clockwork tongs', 'tongs'])
          expect(forge_instance.instance_variable_get(:@item_id)).to eq(old_id)
        end

        it 'keeps the old id when nothing the item names is held' do
          finish_holding('tongs', 'steel tongs', finish: 'hold')
          forge_instance.instance_variable_set(:@item_id, old_id)
          $right_hand = nil
          $left_hand = nil
          forge_instance.send(:note_finished_item_id)
          expect(forge_instance.instance_variable_get(:@item_id)).to eq(old_id)
        end
      end
    end

    describe '#magic_cleanup' do
      it 'releases spell, mana, and symbiosis' do
        expect(DRC).to receive(:bput).with('release spell', 'You let your concentration lapse', "You aren't preparing a spell")
        expect(DRC).to receive(:bput).with('release mana', 'You release all', "You aren't harnessing any mana")
        expect(DRC).to receive(:bput).with('release symb', "But you haven't", 'You release', 'Repeat this command')
        forge_instance.send(:magic_cleanup)
      end
    end

    describe '#go_to_private_forge' do
      before do
        forge_instance.instance_variable_set(:@info, { 'private_forge' => 16_936 })
        forge_instance.instance_variable_set(:@private_forge_cost, 5000)
        forge_instance.instance_variable_set(:@hometown, 'Crossing')
        forge_instance.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing'))
      end

      it 'returns early and logs when no private forge defined' do
        forge_instance.instance_variable_set(:@info, {})
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: No private forge defined for Crossing. Using public forge.')
        expect(DRCM).not_to receive(:ensure_copper_on_hand)
        forge_instance.send(:go_to_private_forge)
      end

      it 'exits when unable to get money' do
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Unable to get 5000 copper/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Check your bank balance/)
        expect { forge_instance.send(:go_to_private_forge) }.to raise_error(SystemExit)
      end

      it 'succeeds when already in private forge room after walk_to' do
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        allow(DRCT).to receive(:walk_to)
        allow(Room).to receive(:current).and_return(MockRoom.new(16_936))
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: Arrived at private forge.')
        forge_instance.send(:go_to_private_forge)
      end

      it 'tries go door when not in private forge room' do
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        allow(DRCT).to receive(:walk_to)
        allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
        expect(DRC).to receive(:bput).with('go door', *DRCC::PRIVATE_FORGE_ENTRY_SUCCESS, *DRCC::PRIVATE_FORGE_ENTRY_BLOCKED, 'What were you').and_return('You head through')
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: Entered private forge.')
        forge_instance.send(:go_to_private_forge)
      end

      DRCC::PRIVATE_FORGE_ENTRY_SUCCESS.each do |response|
        it "reports entry on the DRCC success response '#{response}'" do
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
          allow(DRCT).to receive(:walk_to)
          allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
          allow(DRC).to receive(:bput).and_return(response)
          expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: Entered private forge.')
          forge_instance.send(:go_to_private_forge)
        end
      end

      DRCC::PRIVATE_FORGE_ENTRY_BLOCKED.each do |response|
        it "exits on the DRCC blocked response '#{response}'" do
          allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
          allow(DRCT).to receive(:walk_to)
          allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
          allow(DRC).to receive(:bput).and_return(response)
          allow(Lich::Messaging).to receive(:msg)
          expect { forge_instance.send(:go_to_private_forge) }.to raise_error(SystemExit)
          expect(Lich::Messaging).to have_received(:msg).with('bold', 'Forge: BLOCKED from entering private forge!')
        end
      end

      # A blocked response lich-5 adds later must stop forge too, rather than
      # falling through to "Entered private forge." on a stale local list.
      it 'follows a blocked pattern added to the DRCC list' do
        stub_const('Harness::DRCC::PRIVATE_FORGE_ENTRY_BLOCKED', [*DRCC::PRIVATE_FORGE_ENTRY_BLOCKED, 'The forge is closed'].freeze)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        allow(DRCT).to receive(:walk_to)
        allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
        allow(DRC).to receive(:bput).and_return('The forge is closed')
        allow(Lich::Messaging).to receive(:msg)
        expect { forge_instance.send(:go_to_private_forge) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:bput).with('go door', *DRCC::PRIVATE_FORGE_ENTRY_SUCCESS, *DRCC::PRIVATE_FORGE_ENTRY_BLOCKED, 'What were you')
        expect(Lich::Messaging).not_to have_received(:msg).with('plain', 'Forge: Entered private forge.')
      end

      it 'exits with verbose error when blocked by sentry' do
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        allow(DRCT).to receive(:walk_to)
        allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
        allow(DRC).to receive(:bput).and_return("You don't have enough")
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: BLOCKED from entering private forge!')
        expect(Lich::Messaging).to receive(:msg).with('bold', /sentry won't let you in/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Not enough money/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Forge is already rented/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Other restriction/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Use a public forge or resolve the issue/)
        expect { forge_instance.send(:go_to_private_forge) }.to raise_error(SystemExit)
      end

      it 'falls back gracefully when no door found' do
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        allow(DRCT).to receive(:walk_to)
        allow(Room).to receive(:current).and_return(MockRoom.new(12_345))
        expect(DRC).to receive(:bput).and_return('What were you')
        expect(Lich::Messaging).to receive(:msg).with('bold', /No door found/)
        expect(Lich::Messaging).to receive(:msg).with('bold', /Falling back/)
        forge_instance.send(:go_to_private_forge)
      end
    end

    # 'here' keeps forge in the current room (a rented forge you are already
    # in, or a forge wand) even with use_private_forge on. smith's 'here'
    # passes it; before, forge walked to the private forge regardless.
    describe '#execute_workflow private-forge walk' do
      before do
        forge_instance.instance_variable_set(:@use_private_forge, true)
        allow(forge_instance).to receive(:go_to_private_forge)
        allow(forge_instance).to receive(:check_rental_status)
        allow(forge_instance).to receive(:check_all_consumables)
        allow(forge_instance).to receive(:set_defaults)
        allow(forge_instance).to receive(:prep)
        allow(forge_instance).to receive(:work)
      end

      it 'walks to the private forge by default' do
        forge_instance.send(:execute_workflow, OpenStruct.new)

        expect(forge_instance).to have_received(:go_to_private_forge)
      end

      it "stays in the current room with 'here', and still checks the rental" do
        forge_instance.send(:execute_workflow, OpenStruct.new(here: 'here'))

        expect(forge_instance).not_to have_received(:go_to_private_forge)
        expect(forge_instance).to have_received(:check_rental_status)
      end

      it 'does not walk when resuming' do
        forge_instance.send(:execute_workflow, OpenStruct.new(resume: 'resume'))

        expect(forge_instance).not_to have_received(:go_to_private_forge)
      end

      it 'does not walk when use_private_forge is off' do
        forge_instance.instance_variable_set(:@use_private_forge, false)

        forge_instance.send(:execute_workflow, OpenStruct.new)

        expect(forge_instance).not_to have_received(:go_to_private_forge)
      end
    end

    # 2026-12-22 player log: the temper's second put left the mallet on the
    # forge and got "Your lack of knowledge of the Metal Weapon Tempering
    # technique prevents you from proceeding."; forge then sent `put
    # #103278192 on #103206474` 44 times, each "What were you referring to?",
    # until it was killed.
    describe 'replies forge must not loop on' do
      let(:technique) { 'Your lack of knowledge of the Metal Weapon Tempering technique prevents you from proceeding' }

      before do
        forge_instance.instance_variable_set(:@item, 'mallet')
        forge_instance.instance_variable_set(:@recipe_name, 'temper')
        forge_instance.instance_variable_set(:@location, 'on forge')
        forge_instance.instance_variable_set(:@item_id, '103278192')
        forge_instance.instance_variable_set(:@home_action, :temper_turn)
        allow(forge_instance).to receive(:magic_cleanup)
        allow(DRCC).to receive(:stow_crafting_item)
      end

      it 'waits for the technique refusal and the bare "What were you referring to" in the work command' do
        forge_instance.instance_variable_set(:@command, 'turn mallet on forge with my tongs')
        sent = nil
        allow(DRC).to receive(:bput) { |*args| sent = args }
        forge_instance.send(:execute_work_command)
        expect(sent.first).to eq('turn mallet on forge with my tongs')
        expect(sent).to include(Forge::TECHNIQUE_MISSING_PATTERN, 'What were you referring to')
      end

      describe 'a missing technique' do
        it 'picks the item back up off the forge, then stops through its cleanup, naming the technique' do
          expect(DRC).to receive(:bput).with('get #103278192 on forge', any_args).ordered.and_return('You get')
          expect(forge_instance).to receive(:stow_both_hands).twice
          expect(Lich::Messaging).to receive(:msg).with('bold', "Forge: You don't know the Metal Weapon Tempering technique, which temper needs. Learn it, then run forge again.")
          expect { forge_instance.send(:handle_work_result, technique) }.to raise_error(SystemExit)
        end

        it 'gets nothing back when the item is already in hand' do
          $left_hand = 'steel mallet'
          $hand_ids = { 'steel mallet' => '103278192' }
          expect(DRC).not_to receive(:bput).with(/\Aget /, any_args)
          allow(Lich::Messaging).to receive(:msg)
          expect { forge_instance.send(:handle_work_result, technique) }.to raise_error(SystemExit)
        end

        it 'gets nothing back for a routine that never puts the item down' do
          forge_instance.instance_variable_set(:@location, nil)
          expect(DRC).not_to receive(:bput).with(/\Aget /, any_args)
          allow(Lich::Messaging).to receive(:msg)
          expect { forge_instance.send(:handle_work_result, technique) }.to raise_error(SystemExit)
        end

        it 'says where the item is when it cannot be picked back up' do
          allow(DRC).to receive(:bput).and_return('What were you referring to')
          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Could not pick the mallet back up; it is still on forge.')
          allow(Lich::Messaging).to receive(:msg).with('plain', anything)
          allow(Lich::Messaging).to receive(:msg).with('bold', /technique/)
          expect { forge_instance.send(:handle_work_result, technique) }.to raise_error(SystemExit)
        end

        it 'stops on the live sequence: the temper starts, the put is refused, the mallet comes back' do
          $left_hand = 'steel mallet'
          $hand_ids = { 'steel mallet' => '103278192' }
          forge_instance.send(:handle_work_result, Forge::TEMPER_START_PATTERN)
          expect(forge_instance.instance_variable_get(:@command)).to eq('put #103278192 on the forge')

          $left_hand = nil # the put left it on the forge
          expect(DRC).to receive(:bput).with('get #103278192 on forge', any_args).and_return('You get')
          allow(Lich::Messaging).to receive(:msg)
          expect { forge_instance.send(:handle_work_result, technique) }.to raise_error(SystemExit)
        end
      end

      describe '"What were you referring to"' do
        it 'is a not-found: a command naming the item by id falls back to the home command by noun' do
          forge_instance.instance_variable_set(:@command, 'put #103278192 on the forge')
          allow(Lich::Messaging).to receive(:msg)
          forge_instance.send(:handle_work_result, 'What were you referring to')
          expect(forge_instance.instance_variable_get(:@command)).to start_with('turn mallet on forge with ')
        end

        it 'stops when the command named nothing by id' do
          forge_instance.instance_variable_set(:@command, 'push tub')
          allow(Lich::Messaging).to receive(:msg)
          expect { forge_instance.send(:handle_work_result, 'What were you referring to') }.to raise_error(SystemExit)
        end
      end

      describe 'replies forge does not know' do
        before do
          forge_instance.instance_variable_set(:@command, 'push #102971341')
          forge_instance.instance_variable_set(:@location, nil)
          allow(Lich::Messaging).to receive(:msg)
        end

        it 'sends the command again for the first two, and stops on the third in a row' do
          2.times { forge_instance.send(:handle_work_result, 'Something new happens.') }
          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: The game answered `push #102971341` 3 times in a row with nothing forge knows (no reply). Stopping.')
          expect { forge_instance.send(:handle_work_result, '') }.to raise_error(SystemExit)
        end

        it 'counts only replies in a row: a known one starts the count again' do
          allow(forge_instance).to receive(:waitrt?)
          allow(forge_instance).to receive(:swap_tool)
          allow(DRCC).to receive(:get_adjust_tongs?)
          stub_flags_class
          2.times { forge_instance.send(:handle_work_result, nil) }
          forge_instance.send(:handle_work_result, Forge::ROUNDTIME_PATTERN)
          expect { 2.times { forge_instance.send(:handle_work_result, nil) } }.not_to raise_error
        end
      end
    end

    # 2026-12-22 player log: `get my weaponsmithing book` got "What were you
    # referring to?", and DRCC stopped forge from inside get_crafting_item,
    # after smith had already walked to the shops and back.
    describe 'the recipe book check' do
      let(:args) { OpenStruct.new }

      before do
        forge_instance.instance_variable_set(:@settings, OpenStruct.new(master_crafting_book: nil))
        forge_instance.instance_variable_set(:@recipe_name, 'a metal mallet')
        forge_instance.instance_variable_set(:@book_type, 'weaponsmithing')
        forge_instance.instance_variable_set(:@instruction, nil)
        allow(DRC).to receive(:bput)
        allow(DRCC).to receive(:stow_crafting_item)
      end

      describe '#recipe_book' do
        it "is the item's book type for a recipe" do
          expect(forge_instance.send(:recipe_book, args)).to eq('weaponsmithing book')
        end

        it "is the enhancement's book, which set_defaults has not set yet" do
          forge_instance.instance_variable_set(:@book_type, nil)
          { 'metal weapon balancing' => 'weaponsmithing book', 'metal weapon honing' => 'weaponsmithing book',
            'metal armor lightening' => 'armorsmithing book', 'metal armor reinforcing' => 'armorsmithing book' }.each do |recipe, book|
            forge_instance.instance_variable_set(:@recipe_name, recipe)
            expect(forge_instance.send(:recipe_book, args)).to eq(book)
          end
        end

        it 'is the master crafting book when one is set' do
          forge_instance.instance_variable_set(:@settings, OpenStruct.new(master_crafting_book: 'master forging book'))
          expect(forge_instance.send(:recipe_book, args)).to eq('master forging book')
        end

        it 'is nil for tempering, instructions and a resume' do
          forge_instance.instance_variable_set(:@recipe_name, 'temper')
          expect(forge_instance.send(:recipe_book, args)).to be_nil
          forge_instance.instance_variable_set(:@recipe_name, 'a metal mallet')
          forge_instance.instance_variable_set(:@instruction, 'instructions')
          expect(forge_instance.send(:recipe_book, args)).to be_nil
          forge_instance.instance_variable_set(:@instruction, nil)
          expect(forge_instance.send(:recipe_book, OpenStruct.new(resume: 'resume'))).to be_nil
        end
      end

      describe '#validate_recipe_book' do
        %w[What\ were\ you\ referring\ to I\ could\ not\ find I\ don't\ know\ what\ you\ are\ referring\ to].each do |miss|
          it "stops through forge's own cleanup when TAP answers #{miss.inspect}" do
            expect(DRCI).to receive(:tap).with('weaponsmithing book').and_return(miss)
            expect(forge_instance).to receive(:stow_both_hands)
            expect(forge_instance).to receive(:magic_cleanup)
            expect(Lich::Messaging).to receive(:msg).with('bold', "Forge: You don't carry a weaponsmithing book, which forge needs for a metal mallet. Get one, then run forge again.")
            expect { forge_instance.send(:validate_recipe_book, args) }.to raise_error(SystemExit)
          end
        end

        it 'goes on when the book is carried' do
          allow(DRCI).to receive(:tap).and_return('You tap a book of master weaponsmithing instructions inside your duffel bag.')
          expect { forge_instance.send(:validate_recipe_book, args) }.not_to raise_error
        end

        it 'goes on when TAP gets no reply, so a lagging game never stops a run that can work' do
          allow(DRCI).to receive(:tap).and_return('')
          expect { forge_instance.send(:validate_recipe_book, args) }.not_to raise_error
        end

        it 'taps nothing for a temper' do
          forge_instance.instance_variable_set(:@recipe_name, 'temper')
          expect(DRCI).not_to receive(:tap)
          forge_instance.send(:validate_recipe_book, args)
        end

        it 'runs in validate_setup, before the walk to the private forge or anything else' do
          forge_instance.instance_variable_set(:@settings, OpenStruct.new(master_crafting_book: nil, adjustable_tongs: false))
          allow(forge_instance).to receive(:validate_crafting_container)
          allow(forge_instance).to receive(:validate_hammer)
          allow(forge_instance).to receive(:validate_free_hand)
          allow(DRC).to receive(:wait_for_script_to_complete)
          allow(DRCI).to receive(:tap).and_return('What were you referring to')
          allow(forge_instance).to receive(:magic_cleanup)
          expect(forge_instance).not_to receive(:go_to_private_forge)
          expect { forge_instance.send(:validate_setup, args) }.to raise_error(SystemExit)
        end
      end

      # 2026-12-22 player log: with no steel ingot, forge got the book,
      # studied the mallet and untied the mallet before `get my steel ingot`
      # failed.
      describe '#validate_ingot' do
        before { forge_instance.instance_variable_set(:@metal, 'steel') }

        it "stops through forge's own cleanup when the ingot isn't carried" do
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('I could not find what you were referring to.')
          expect(forge_instance).to receive(:stow_both_hands)
          expect(forge_instance).to receive(:magic_cleanup)
          expect(Lich::Messaging).to receive(:msg).with('bold', "Forge: You don't carry a steel ingot, which forge needs for a metal mallet. Get one, then run forge again.")
          expect { forge_instance.send(:validate_ingot, args) }.to raise_error(SystemExit)
        end

        it 'goes on when the ingot is tapped, or TAP gets no reply' do
          allow(DRCI).to receive(:tap).and_return('You tap a steel ingot inside your traveler\'s pack.', '')
          2.times { expect { forge_instance.send(:validate_ingot, args) }.not_to raise_error }
        end

        it 'taps nothing for a run with no metal, or a resume' do
          expect(DRCI).not_to receive(:tap)
          forge_instance.send(:validate_ingot, OpenStruct.new(resume: 'resume'))
          forge_instance.instance_variable_set(:@metal, nil)
          forge_instance.send(:validate_ingot, args)
        end

        it 'runs in validate_setup, before the book is got' do
          forge_instance.instance_variable_set(:@settings, OpenStruct.new(master_crafting_book: nil, adjustable_tongs: false))
          allow(forge_instance).to receive(:validate_crafting_container)
          allow(forge_instance).to receive(:validate_hammer)
          allow(forge_instance).to receive(:validate_free_hand)
          allow(DRC).to receive(:wait_for_script_to_complete)
          allow(DRCI).to receive(:tap).with('weaponsmithing book').and_return('You tap a book.')
          allow(DRCI).to receive(:tap).with('steel ingot').and_return('What were you referring to')
          allow(forge_instance).to receive(:magic_cleanup)
          expect(DRCC).not_to receive(:get_crafting_item)
          expect { forge_instance.send(:validate_setup, args) }.to raise_error(SystemExit)
        end
      end

      # 2026-12-22 player log (the bola): `tap my weaponsmithing book` and
      # `tap my steel ingot` by name while both lay in the duffel bag, then
      # `get my steel ingot`.
      describe 'the book and ingot from the feed' do
        let(:book) { feed_thing('103206127', 'book', 'a book of master weaponsmithing instructions') }
        let(:ingot) { feed_thing('103470001', 'ingot', 'a steel ingot') }
        let(:duffel) { feed_bag('102971544', 'bag', [book, ingot]) }
        let(:snapshot) { feed_snapshot(duffel) }

        before do
          forge_instance.instance_variable_set(:@metal, 'steel')
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(snapshot)
        end

        # The feed answers with these worn containers, and +right_hand+ held.
        def feed_shows(*bags, right_hand: nil)
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(feed_snapshot(*bags, right_hand: right_hand))
        end

        it 'checks both with no game command when the feed shows them in reach, reading the feed once' do
          expect(DRCI).not_to receive(:tap)
          expect(Lich::Common::Inventory).to receive(:refresh).once.and_return(snapshot)
          forge_instance.send(:validate_recipe_book, args)
          forge_instance.send(:validate_ingot, args)
        end

        it 'asks DRCI.carried_named of the one snapshot, never with none (which would read the feed again)' do
          expect(DRCI).to receive(:carried_named).twice.with(anything, snapshot: snapshot).and_call_original
          forge_instance.send(:validate_recipe_book, args)
          forge_instance.send(:validate_ingot, args)
        end

        it 'taps by name only when the feed does not show it' do
          feed_shows(feed_bag('102971544', 'bag', []))
          expect(DRCI).to receive(:tap).with('weaponsmithing book').and_return('You tap a book.')
          forge_instance.send(:validate_recipe_book, args)
        end

        it 'taps by name when the feed does not answer, reading it only once for both checks' do
          expect(Lich::Common::Inventory).to receive(:refresh).once.and_return(nil)
          expect(DRCI).not_to receive(:carried_named)
          expect(DRCI).to receive(:tap).with('weaponsmithing book').and_return('You tap a book.')
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
          forge_instance.send(:validate_recipe_book, args)
          forge_instance.send(:validate_ingot, args)
        end

        it 'does not count what lies in a closed container' do
          feed_shows(feed_bag('9', 'bag', [feed_thing('9', 'ingot', 'a steel ingot')], closed: true))
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
          forge_instance.send(:validate_ingot, args)
        end

        it 'does not count what lies in a worn trash can (a bucket lists what went in until it is flushed)' do
          feed_shows(feed_bag('9', 'bucket', [feed_thing('9', 'ingot', 'a steel ingot')]))
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
          forge_instance.send(:validate_ingot, args)
        end

        it 'does not count an ingot that was thrown away, nor get it by its id' do
          allow(DRCI).to receive(:thrown_away?) { |id| id == '103470001' }
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
          forge_instance.send(:validate_ingot, args)
          expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', 'backpack', [], nil, true).and_return(true)
          forge_instance.send(:get_ingot)
        end

        it 'does not count what lies in a container reached another way (an eddy)' do
          feed_shows(feed_bag('9', 'eddy', [feed_thing('9', 'ingot', 'a steel ingot')], in_selector: 'my watery portal in #9'))
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
          forge_instance.send(:validate_ingot, args)
        end

        # Review on #8579: a get by id doesn't reach into a container inside
        # an eddy (in game, 2026-12-01 and 2026-12-05: "What were you
        # referring to?"), and only the eddy carries an in_selector in the
        # feed (lich-5's dr_full_inventory.xml: a barrel in an eddy has none).
        context 'when the item lies in a pouch inside another container' do
          def pouch_inside(noun, item, closed: false, in_selector: nil)
            feed_bag('8', noun, [feed_bag('7', 'pouch', [item])], closed: closed, in_selector: in_selector)
          end

          it 'taps for an ingot inside an eddy' do
            feed_shows(pouch_inside('eddy', feed_thing('6', 'ingot', 'a steel ingot'), in_selector: 'my watery portal in #8'))
            expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
            forge_instance.send(:validate_ingot, args)
          end

          it 'taps for an ingot inside a closed pack' do
            feed_shows(pouch_inside('pack', feed_thing('6', 'ingot', 'a steel ingot'), closed: true))
            expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
            forge_instance.send(:validate_ingot, args)
          end

          it 'taps for an ingot inside a worn trash can' do
            feed_shows(pouch_inside('bucket', feed_thing('6', 'ingot', 'a steel ingot')))
            expect(DRCI).to receive(:tap).with('steel ingot').and_return('You tap a steel ingot.')
            forge_instance.send(:validate_ingot, args)
          end

          it 'counts an ingot inside an open worn pack with no game command' do
            feed_shows(pouch_inside('pack', feed_thing('6', 'ingot', 'a steel ingot')))
            expect(DRCI).not_to receive(:tap)
            forge_instance.send(:validate_ingot, args)
          end

          it 'taps for the recipe book inside an eddy' do
            feed_shows(pouch_inside('eddy', feed_thing('6', 'book', 'a weaponsmithing book'), in_selector: 'my watery portal in #8'))
            expect(DRCI).to receive(:tap).with('weaponsmithing book').and_return('You tap a book.')
            forge_instance.send(:validate_recipe_book, args)
          end

          it 'gets an ingot inside an eddy by name, not by its id' do
            feed_shows(pouch_inside('eddy', feed_thing('6', 'ingot', 'a steel ingot'), in_selector: 'my watery portal in #8'))
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', 'backpack', [], nil, true).and_return(true)
            forge_instance.send(:get_ingot)
          end
        end

        it 'counts an ingot in hand with no game command' do
          feed_shows(right_hand: feed_thing('5', 'ingot', 'a steel ingot', held: true))
          expect(DRCI).not_to receive(:tap)
          forge_instance.send(:validate_ingot, args)
        end

        it 'does not take a bronze ingot for a steel one' do
          feed_shows(feed_bag('9', 'bag', [feed_thing('5', 'ingot', 'a bronze ingot')]))
          expect(DRCI).to receive(:tap).with('steel ingot').and_return('I could not find what you were referring to.')
          allow(forge_instance).to receive(:stow_both_hands)
          allow(forge_instance).to receive(:magic_cleanup)
          expect { forge_instance.send(:validate_ingot, args) }.to raise_error(SystemExit)
        end

        it 'gets the ingot by the id the feed shows' do
          expect(DRCC).to receive(:get_crafting_item).with('#103470001', 'backpack', [], nil, true).and_return(true)
          expect(DRCC).not_to receive(:get_crafting_item).with('steel ingot', any_args)
          forge_instance.send(:get_ingot)
        end

        it 'gets it by name when the get by id fails' do
          expect(DRCC).to receive(:get_crafting_item).with('#103470001', any_args).ordered.and_return(false)
          expect(DRCC).to receive(:get_crafting_item).with('steel ingot', 'backpack', [], nil, true).ordered.and_return(true)
          forge_instance.send(:get_ingot)
        end

        it 'gets it by name when the feed does not answer' do
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
          expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', 'backpack', [], nil, true).and_return(true)
          forge_instance.send(:get_ingot)
        end

        # 2026-12-22 player log: with more than one steel ingot in the duffel
        # bag, forge fell back to `get my steel ingot`.
        it 'gets the first of two steel ingots the feed lists, by id, skipping a bronze one' do
          feed_shows(feed_bag('9', 'bag', [feed_thing('5', 'ingot', 'a bronze ingot'), feed_thing('1', 'ingot', 'a steel ingot'), feed_thing('2', 'ingot', 'a steel ingot')]))
          expect(DRCC).to receive(:get_crafting_item).once.with('#1', 'backpack', [], nil, true).and_return(true)
          forge_instance.send(:get_ingot)
        end

        # Review on #8545: DRCC gets an item crafting_items_in_container lists
        # `from` the crafting container, so the get by id may only take one
        # from there.
        context 'when crafting_items_in_container lists the ingot' do
          let(:pack_ingot) { feed_thing('103470009', 'ingot', 'a steel ingot') }
          let(:pack) { feed_bag('102971500', 'pack', [pack_ingot]) }
          let(:snapshot) { feed_snapshot(pack, duffel) }

          before do
            forge_instance.instance_variable_set(:@bag, 'duffel bag')
            forge_instance.instance_variable_set(:@bag_items, ['steel ingot'])
            allow(GameObj).to receive(:inv).and_return([OpenStruct.new(id: '102971544', noun: 'bag', name: 'heavy silk duffel bag'),
                                                        OpenStruct.new(id: '102971500', noun: 'pack', name: "traveler's pack")])
          end

          it 'does not take one from another container' do
            feed_shows(pack, feed_bag('102971544', 'bag', []))
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', 'duffel bag', ['steel ingot'], nil, true).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'does not take one from a container inside the crafting container' do
            feed_shows(feed_bag('102971544', 'bag', [feed_bag('7', 'pouch', [feed_thing('8', 'ingot', 'a steel ingot')])]))
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', any_args).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'does not take the one in hand' do
            feed_shows(feed_bag('102971544', 'bag', []), right_hand: feed_thing('8', 'ingot', 'a steel ingot', held: true))
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', any_args).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'takes the one in the crafting container by id' do
            expect(DRCC).to receive(:get_crafting_item).once.with('#103470001', 'duffel bag', ['steel ingot'], nil, true).and_return(true)
            forge_instance.send(:get_ingot)
          end

          # Review on #8551: the feed's first is the pack's here, but `get my
          # steel ingot from my duffel bag` takes the duffel bag's first.
          it "takes the crafting container's first of several, not the feed's first" do
            feed_shows(pack, feed_bag('102971544', 'bag', [feed_thing('103470002', 'ingot', 'a steel ingot'), feed_thing('103470003', 'ingot', 'a steel ingot')]))
            expect(DRCC).to receive(:get_crafting_item).once.with('#103470002', 'duffel bag', ['steel ingot'], nil, true).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'gets by name when the crafting container is not named by its worn id' do
            allow(GameObj).to receive(:inv).and_return([])
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', any_args).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'gets by name when the crafting container is closed' do
            feed_shows(pack, feed_bag('102971544', 'bag', [feed_thing('103470001', 'ingot', 'a steel ingot')], closed: true))
            expect(DRCC).to receive(:get_crafting_item).once.with('steel ingot', any_args).and_return(true)
            forge_instance.send(:get_ingot)
          end

          it 'still counts an ingot in another container as carried, as the TAP did' do
            feed_shows(pack, feed_bag('102971544', 'bag', []))
            expect(DRCI).not_to receive(:tap)
            forge_instance.send(:validate_ingot, args)
          end

          # Review question on #8530: TAP may not reach into some containers.
          it 'taps in the crafting container, where the get looks, when the feed shows none' do
            allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
            expect(DRCI).to receive(:tap).with('steel ingot', '#102971544').and_return('You tap a steel ingot inside your bag.')
            forge_instance.send(:validate_ingot, args)
          end

          it "names the crafting container as DRCC would when it isn't worn" do
            allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
            forge_instance.instance_variable_set(:@bag, 'eddy')
            expect(DRCI).to receive(:tap).with('steel ingot', 'my eddy').and_return('I could not find what you were referring to.')
            allow(forge_instance).to receive(:magic_cleanup)
            allow(forge_instance).to receive(:stow_both_hands)
            expect { forge_instance.send(:validate_ingot, args) }.to raise_error(SystemExit)
          end

          it 'taps plainly for an item the setting does not list' do
            allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
            expect(DRCI).to receive(:tap).with('weaponsmithing book').and_return('You tap a book.')
            forge_instance.send(:validate_recipe_book, args)
          end
        end
      end

      # 2026-12-22 player log (a bola): `turn my book to chapter 4`, `read my
      # book`, `turn my book to page 18`, `study my book` with the book in
      # hand as #103206127.
      describe '#study_recipe' do
        let(:sent) { [] }

        before do
          forge_instance.instance_variable_set(:@chapter, 4)
          forge_instance.instance_variable_set(:@recipe_name, 'a metal bola')
          allow(DRC).to receive(:bput) do |command, *|
            sent << command
            case command
            when /to chapter/ then 'You turn your book to chapter 4'
            when /\Aread / then ' Page 18: a metal bola'
            else ''
            end
          end
        end

        it 'turns, reads and studies the book in hand by its id' do
          $right_hand = 'book of master weaponsmithing instructions'
          $hand_ids = { 'book of master weaponsmithing instructions' => '103206127' }
          $hand_nouns = { 'book of master weaponsmithing instructions' => 'book' }
          forge_instance.send(:study_recipe, 'book')
          expect(sent).to eq(['turn #103206127 to chapter 4', 'read #103206127', 'turn #103206127 to page 18', 'study #103206127'])
        end

        it 'turns a held master book to its discipline by id first' do
          $right_hand = 'master forging book'
          $hand_ids = { 'master forging book' => '7' }
          forge_instance.send(:study_recipe, 'master forging book', 'weaponsmithing')
          expect(sent.first).to eq('turn #7 to discipline weaponsmithing')
          expect(sent.drop(1)).to all(include('#7'))
        end

        it 'names a book not in hand "my <book>", as before' do
          forge_instance.send(:study_recipe, 'master forging book')
          expect(sent).to eq(['turn my master forging book to chapter 4', 'read my master forging book', 'turn my master forging book to page 18', 'study my master forging book'])
        end

        it 'stops cleanly when too distracted to turn the book, reading nothing' do
          allow(DRC).to receive(:bput) { |command, *| (sent << command) && 'You are too distracted to be doing that right now' }
          expect(forge_instance).to receive(:stow_both_hands)
          expect(forge_instance).to receive(:magic_cleanup)
          expect { forge_instance.send(:study_recipe, 'book') }.to raise_error(SystemExit)
          expect(sent.grep(/\Aread /)).to be_empty
        end

        it 'stops cleanly when the chapter lists no such recipe, never turning to an empty page' do
          allow(DRC).to receive(:bput) do |command, *|
            sent << command
            command.start_with?('read ') ? '' : 'You turn your book to chapter 4'
          end
          expect(forge_instance).to receive(:stow_both_hands)
          expect(forge_instance).to receive(:magic_cleanup)
          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Chapter 4 of the book lists no a metal bola.')
          expect { forge_instance.send(:study_recipe, 'book') }.to raise_error(SystemExit)
          expect(sent.grep(/to page/)).to be_empty
        end
      end

      # With two tiers of one discipline's book in the bag, `get my
      # weaponsmithing book` took whichever the game found first.
      describe 'the highest-tier book' do
        def book(id, tier)
          feed_thing(id, 'book', "a book of #{tier} weaponsmithing instructions")
        end

        def bag_of(*items)
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(feed_snapshot(feed_bag('9', 'bag', items)))
        end

        before { forge_instance.instance_variable_set(:@book_type, 'weaponsmithing') }

        it 'gets the master book by id over an apprentice one listed first' do
          bag_of(book('1', 'apprentice'), book('3', 'master'))
          expect(DRCC).to receive(:get_crafting_item).with('#3', 'backpack', [], nil, true).and_return(true)
          forge_instance.send(:get_recipe_book)
        end

        it 'gets the journeyman book over an apprentice one' do
          bag_of(book('1', 'apprentice'), book('2', 'journeyman'))
          expect(forge_instance.send(:highest_tier_book_ref, 'weaponsmithing book')).to eq('#2')
        end

        it 'takes the first of two books of the same tier' do
          bag_of(book('4', 'master'), book('5', 'master'))
          expect(forge_instance.send(:highest_tier_book_ref, 'weaponsmithing book')).to eq('#4')
        end

        it 'ranks a book with no tier word below the tiers' do
          bag_of(feed_thing('9', 'book', 'a battered weaponsmithing book'), book('1', 'apprentice'))
          expect(forge_instance.send(:highest_tier_book_ref, 'weaponsmithing book')).to eq('#1')
        end

        it "doesn't take another discipline's master book" do
          bag_of(book('1', 'apprentice'), feed_thing('7', 'book', 'a book of master armorsmithing instructions'))
          expect(forge_instance.send(:highest_tier_book_ref, 'weaponsmithing book')).to eq('#1')
        end

        %w[weaponsmithing armorsmithing blacksmithing].each do |discipline|
          it "gets the highest #{discipline} book, and no other discipline's" do
            forge_instance.instance_variable_set(:@book_type, discipline)
            others = %w[weaponsmithing armorsmithing blacksmithing] - [discipline]
            bag_of(feed_thing('1', 'book', "a book of apprentice #{discipline} instructions"),
                   *others.each_with_index.map { |other, i| feed_thing("8#{i}", 'book', "a book of master #{other} instructions") },
                   feed_thing('2', 'book', "a book of journeyman #{discipline} instructions"))
            expect(DRCC).to receive(:get_crafting_item).with('#2', 'backpack', [], nil, true).and_return(true)
            forge_instance.send(:get_recipe_book)
          end
        end

        it 'gets the highest armorsmithing book for a lighten, which studies chapter 5 of it' do
          forge_instance.instance_variable_set(:@recipe_name, 'metal armor lightening')
          allow(DRCI).to receive(:in_left_hand?).and_return(true)
          forge_instance.send(:set_defaults)
          bag_of(feed_thing('1', 'book', 'a book of apprentice armorsmithing instructions'),
                 feed_thing('3', 'book', 'a book of master armorsmithing instructions'))
          expect(DRCC).to receive(:get_crafting_item).with('#3', any_args).and_return(true)
          forge_instance.send(:get_recipe_book)
        end

        it 'gets by name when the feed does not answer, or shows no such book' do
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
          expect(DRCC).to receive(:get_crafting_item).once.with('weaponsmithing book', 'backpack', [], nil, true).and_return(true)
          forge_instance.send(:get_recipe_book)
        end

        it 'gets by name when the get by id fails' do
          bag_of(book('3', 'master'))
          expect(DRCC).to receive(:get_crafting_item).with('#3', any_args).ordered.and_return(false)
          expect(DRCC).to receive(:get_crafting_item).with('weaponsmithing book', any_args).ordered.and_return(true)
          forge_instance.send(:get_recipe_book)
        end

        # Review note on #8550 (raised for the ingot on #8545): with the book
        # in crafting_items_in_container, DRCC gets it `from` that container.
        it 'takes the best book in the crafting container when the setting lists it' do
          duffel = feed_bag('102971544', 'bag', [feed_thing('1', 'book', 'a book of apprentice weaponsmithing instructions')])
          pack = feed_bag('102971500', 'pack', [feed_thing('3', 'book', 'a book of master weaponsmithing instructions')])
          allow(Lich::Common::Inventory).to receive(:refresh).and_return(feed_snapshot(pack, duffel))
          allow(GameObj).to receive(:inv).and_return([OpenStruct.new(id: '102971544', noun: 'bag', name: 'heavy silk duffel bag')])
          forge_instance.instance_variable_set(:@bag, 'duffel bag')
          forge_instance.instance_variable_set(:@bag_items, ['weaponsmithing book'])
          expect(DRCC).to receive(:get_crafting_item).once.with('#1', 'duffel bag', ['weaponsmithing book'], nil, true).and_return(true)
          forge_instance.send(:get_recipe_book)
        end
      end

      it "stops through forge's own cleanup, not DRCC's exit, when the book get fails" do
        expect(DRCC).to receive(:get_crafting_item).with('weaponsmithing book', 'backpack', [], nil, true).and_return(false)
        allow(DRCI).to receive(:in_hands?).with('book').and_return(false)
        expect(forge_instance).to receive(:stow_both_hands)
        expect(forge_instance).to receive(:magic_cleanup)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Failed to get weaponsmithing book.')
        expect { forge_instance.send(:prep_with_individual_book) }.to raise_error(SystemExit)
      end

      it 'sets the enhancement book and chapter from the same table the check reads' do
        forge_instance.instance_variable_set(:@recipe_name, 'metal weapon balancing')
        forge_instance.instance_variable_set(:@resume, true)
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:set_defaults)
        expect([forge_instance.instance_variable_get(:@book_type), forge_instance.instance_variable_get(:@chapter)]).to eq(['weaponsmithing', 10])
      end
    end

    describe '#prep' do
      before do
        forge_instance.instance_variable_set(:@bag, 'backpack')
        forge_instance.instance_variable_set(:@bag_items, [])
        forge_instance.instance_variable_set(:@forging_belt, nil)
        forge_instance.instance_variable_set(:@instruction, false)
        forge_instance.instance_variable_set(:@recipe_name, 'short sword')
        forge_instance.instance_variable_set(:@chapter, 3)
        forge_instance.instance_variable_set(:@book_type, 'weaponsmithing')
        forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
        forge_instance.instance_variable_set(:@hammer, 'forging hammer')
        forge_instance.instance_variable_set(:@settings, OpenStruct.new(master_crafting_book: false))
        allow(DRCA).to receive(:crafting_magic_routine)
        allow(DRSkill).to receive(:getrank).and_return(200)
      end

      context 'when fetching ingot with metal specified' do
        before do
          forge_instance.instance_variable_set(:@metal, 'bronze')
          allow(DRCC).to receive(:get_crafting_item)
          allow(forge_instance).to receive(:study_recipe)
          allow(DRCC).to receive(:stow_crafting_item)
          allow(forge_instance).to receive(:swap_tool)
          # prep runs the recipe-book flow before fetching the ingot; default the
          # book check to success so examples can focus on the ingot handling.
          allow(DRCI).to receive(:in_hands?).and_return(true)
        end

        it 'uses DRCC.get_crafting_item to fetch ingot' do
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          allow(DRC).to receive(:bput).with('put my ingot on anvil', Forge::PUT_SUCCESS_PATTERN).and_return('You put')

          expect(DRCC).to receive(:get_crafting_item).with('bronze ingot', 'backpack', [], nil, true)
          forge_instance.send(:prep)
        end

        it 'exits when ingot not in hands after fetch attempt' do
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(false)
          allow(forge_instance).to receive(:magic_cleanup)

          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Failed to get bronze ingot.')
          expect { forge_instance.send(:prep) }.to raise_error(SystemExit)
        end

        it 'places ingot on anvil when successfully fetched' do
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          expect(DRC).to receive(:bput).with('put my ingot on anvil', Forge::PUT_SUCCESS_PATTERN)
          forge_instance.send(:prep)
        end

        it 'sets up command for pounding after placing ingot' do
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          allow(DRC).to receive(:bput).with('put my ingot on anvil', Forge::PUT_SUCCESS_PATTERN)
          forge_instance.send(:prep)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound ingot on anvil with my forging hammer')
        end
      end

      context 'when metal is not specified (enhancement)' do
        before do
          forge_instance.instance_variable_set(:@metal, nil)
          forge_instance.instance_variable_set(:@recipe_name, 'temper')
          allow(DRCC).to receive(:get_crafting_item)
          allow(DRCC).to receive(:find_recipe2)
          allow(DRCC).to receive(:stow_crafting_item)
          allow(forge_instance).to receive(:swap_tool)
        end

        it 'does not attempt to fetch ingot' do
          expect(DRCC).not_to receive(:get_crafting_item).with(/ingot/, anything, anything, anything, anything)
          forge_instance.send(:prep)
        end
      end
    end

    # lich-5's DRCC.study_instructions does the get, the study and the stow;
    # these pin what forge passes it and what forge does with its answer.
    describe '#prep_with_instructions' do
      # The fields of lich-5's DRCC::StudyInstructionsResult that forge reads.
      let(:result_class) { Struct.new(:studied?, :discarded?) }
      let(:name) { "#{forge_instance.instance_variable_get(:@item)} instructions" }

      before do
        allow(forge_instance).to receive(:stow_both_hands)
        allow(forge_instance).to receive(:magic_cleanup)
      end

      it "studies with DRCC.study_instructions, passing the bag, its items and the forging belt, without letting DRCC stop the script" do
        expect(DRCC).to receive(:study_instructions).with(name, 'backpack', [], nil, true).and_return(result_class.new(true, false))
        expect(DRC).not_to receive(:bput)

        forge_instance.send(:prep_with_instructions)

        expect(forge_instance).not_to have_received(:magic_cleanup)
      end

      it 'carries on after the study that used the last of the instructions' do
        allow(DRCC).to receive(:study_instructions).and_return(result_class.new(true, true))

        expect { forge_instance.send(:prep_with_instructions) }.not_to raise_error
      end

      it 'stops through cleanup_and_exit, putting away what is in hand, when the study did not complete' do
        allow(DRCC).to receive(:study_instructions).and_return(result_class.new(false, false))

        expect(Lich::Messaging).to receive(:msg).with('bold', "Forge: Could not study the #{name}.")
        expect { forge_instance.send(:prep_with_instructions) }.to raise_error(SystemExit)
        expect(forge_instance).to have_received(:stow_both_hands)
        expect(forge_instance).to have_received(:magic_cleanup)
      end

      it 'keeps no local copy of the study loop' do
        expect(Forge.constants.grep(/\ASTUDY_/)).to be_empty
        expect(Forge.private_instance_methods + Forge.instance_methods).not_to include(:study_instructions)
      end
    end

    describe '#set_defaults' do
      it 'sets up for temper recipe' do
        forge_instance.instance_variable_set(:@recipe_name, 'temper')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:set_defaults)
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('tongs')
        expect(forge_instance.instance_variable_get(:@stamp)).to eq(false)
        expect(forge_instance.instance_variable_get(:@location)).to eq('on forge')
        expect(forge_instance.send(:home_command)).to eq('turn sword on forge with my tongs')
      end

      it 'sets up for metal weapon honing recipe' do
        forge_instance.instance_variable_set(:@recipe_name, 'metal weapon honing')
        forge_instance.instance_variable_set(:@resume, true)
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:set_defaults)
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('wire brush')
        expect(forge_instance.send(:home_command)).to eq('push grindstone with my sword')
        expect(forge_instance.instance_variable_get(:@chapter)).to eq(10)
        expect(forge_instance.instance_variable_get(:@book_type)).to eq('weaponsmithing')
      end

      it 'sets up for metal armor lightening recipe' do
        forge_instance.instance_variable_set(:@recipe_name, 'metal armor lightening')
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:set_defaults)
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('pliers')
        expect(forge_instance.send(:home_command)).to eq('push grindstone with my sword')
        expect(forge_instance.instance_variable_get(:@chapter)).to eq(5)
        expect(forge_instance.instance_variable_get(:@book_type)).to eq('armorsmithing')
      end

      it 'sets up for regular forging recipe' do
        forge_instance.instance_variable_set(:@recipe_name, 'short sword')
        forge_instance.send(:set_defaults)
        expect(forge_instance.instance_variable_get(:@home_tool)).to eq('forging hammer')
        expect(forge_instance.instance_variable_get(:@location)).to eq('on anvil')
        expect(forge_instance.send(:home_command)).to eq('pound sword on anvil with my forging hammer')
      end
    end

    # The home command used to be a string fixed by set_defaults, before the
    # ingot was on the anvil. It is now built from @home_action whenever it
    # is sent, with the same text it had for each routine.
    describe '#home_command' do
      it 'is nil before set_defaults or a resume chose an action' do
        expect(forge_instance.send(:home_command)).to be_nil
      end

      it 'pounds on the anvil with the hammer for :pound' do
        forge_instance.instance_variable_set(:@home_action, :pound)
        expect(forge_instance.send(:home_command)).to eq('pound sword on anvil with my forging hammer')
      end

      it 'turns on the forge with the tongs for :temper_turn' do
        forge_instance.instance_variable_set(:@home_action, :temper_turn)
        expect(forge_instance.send(:home_command)).to eq('turn sword on forge with my tongs')
      end

      it 'pushes the grindstone with the item for :grind' do
        forge_instance.instance_variable_set(:@home_action, :grind)
        expect(forge_instance.send(:home_command)).to eq('push grindstone with my sword')
      end

      it 'is nil for an action it does not know, so work falls back to nothing rather than a stale string' do
        forge_instance.instance_variable_set(:@home_action, :polish)
        expect(forge_instance.send(:home_command)).to be_nil
      end

      it 'is built when it is sent, from the item and hammer as they are then' do
        forge_instance.instance_variable_set(:@recipe_name, 'short sword')
        forge_instance.send(:set_defaults)
        forge_instance.instance_variable_set(:@item, 'ring hauberk')
        forge_instance.instance_variable_set(:@hammer, 'silversteel mallet')

        expect(forge_instance.send(:home_command)).to eq('pound ring hauberk on anvil with my silversteel mallet')
      end

      it 'is what handle_tool_not_suitable goes back to' do
        forge_instance.instance_variable_set(:@home_action, :temper_turn)
        forge_instance.instance_variable_set(:@home_tool, 'tongs')
        expect(forge_instance).to receive(:swap_tool).with('tongs')
        forge_instance.send(:handle_tool_not_suitable)
        expect(forge_instance.instance_variable_get(:@command)).to eq('turn sword on forge with my tongs')
      end
    end

    # The item being forged, while it is in a hand, is named by the id the
    # hand shows. 2026-12-22 player log: forge sent `pull my hauberk with my
    # pliers`, `pour my oil on my hauberk`, `push grindstone with my
    # hauberk` and `put my hauberk on the forge` while the hand showed
    # <left exist="102091306" noun="hauberk">ring hauberk</left>.
    describe 'the held item by id' do
      let(:hauberk) { 'agonite ring hauberk' }

      before do
        forge_instance.instance_variable_set(:@item, 'hauberk')
        forge_instance.instance_variable_set(:@show_progress, false)
        $hand_ids = { hauberk => '102091306' }
        allow(forge_instance).to receive(:swap_tool)
      end

      describe '#held_item_ref' do
        it 'is the id of the item in the left hand' do
          $left_hand = hauberk
          expect(forge_instance.send(:held_item_ref)).to eq('#102091306')
        end

        it 'is the id of the item in the right hand' do
          $right_hand = hauberk
          expect(forge_instance.send(:held_item_ref)).to eq('#102091306')
        end

        it 'is the id when the other hand holds a tool with another noun' do
          $left_hand = hauberk
          $right_hand = 'pair of pliers'
          $hand_ids['pair of pliers'] = '99627829'
          expect(forge_instance.send(:held_item_ref)).to eq('#102091306')
        end

        it 'falls back to "my <item>" when nothing is held' do
          expect(forge_instance.send(:held_item_ref)).to eq('my hauberk')
        end

        it 'falls back to "my <item>" when the hand shows no id' do
          $left_hand = hauberk
          $hand_ids = {}
          expect(forge_instance.send(:held_item_ref)).to eq('my hauberk')
        end

        it 'falls back to "my <item>" when both hands hold something with its noun' do
          forge_instance.instance_variable_set(:@item, 'tongs')
          $left_hand = 'steel tongs'
          $right_hand = 'clockwork tongs'
          $hand_ids = { 'steel tongs' => '1', 'clockwork tongs' => '99627832' }
          expect(forge_instance.send(:held_item_ref)).to eq('my tongs')
        end

        it 'does not take a held tool for the item when the item is not held' do
          $right_hand = 'pair of pliers'
          $hand_ids['pair of pliers'] = '99627829'
          expect(forge_instance.send(:held_item_ref)).to eq('my hauberk')
        end

        it 'reads the hand each time, so the finished item is named by its new id' do
          $left_hand = 'unfinished ring hauberk'
          $hand_ids['unfinished ring hauberk'] = '102051383'
          expect(forge_instance.send(:held_item_ref)).to eq('#102051383')

          $left_hand = hauberk
          expect(forge_instance.send(:held_item_ref)).to eq('#102091306')
        end
      end

      describe '#held_item_name' do
        it 'is "#<id>" when held' do
          $left_hand = hauberk
          expect(forge_instance.send(:held_item_name)).to eq('#102091306')
        end

        it 'is the plain item name, without "my ", when no id is known' do
          expect(forge_instance.send(:held_item_name)).to eq('hauberk')
        end
      end

      context 'with the hauberk in the left hand' do
        before do
          $left_hand = hauberk
          allow(DRCI).to receive(:in_hands?).with('hauberk').and_return(true)
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(true)
        end

        it 'pulls it with the pliers by id' do
          forge_instance.send(:handle_pliers)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pull #102091306 with my pliers')
        end

        it 'pours oil on it by id' do
          forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
          forge_instance.send(:handle_oiling)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pour my oil on #102091306')
        end

        it 'rubs it with the brush by id' do
          forge_instance.send(:handle_wire_brush)
          expect(forge_instance.instance_variable_get(:@command)).to eq('rub #102091306 with my brush')
        end

        it 'pushes the grindstone with it by id' do
          forge_instance.instance_variable_set(:@resume, false)
          forge_instance.send(:handle_grindstone)
          expect(forge_instance.instance_variable_get(:@command)).to eq('push grindstone with #102091306')
        end

        it 'puts it on the anvil by id before pounding' do
          expect(DRC).to receive(:bput).with('put #102091306 on anvil', 'You put')
          forge_instance.send(:handle_pounding)
        end

        it 'puts it back on the anvil by id after a handle assembly' do
          allow(DRC).to receive(:bput).with('get hauberk from anvil', anything, anything).and_return('You get')
          allow(forge_instance).to receive(:assemble_part)
          expect(DRC).to receive(:bput).with('put #102091306 on anvil', 'You put')
          forge_instance.send(:handle_handle_assembly)
        end

        it 'puts it on the forge by id when the game says tempering starts' do
          forge_instance.send(:handle_work_result, Forge::TEMPER_START_PATTERN)
          expect(forge_instance.instance_variable_get(:@command)).to eq('put #102091306 on the forge')
        end

        it 'puts it on the forge by id as the first temper command' do
          forge_instance.instance_variable_set(:@recipe_name, 'temper')
          allow(DRCI).to receive(:in_left_hand?).with('tongs').and_return(true)
          forge_instance.send(:set_defaults)
          expect(forge_instance.instance_variable_get(:@command)).to eq('put #102091306 on the forge')
        end

        it 'pulls it and grinds with it by id when lightening' do
          forge_instance.instance_variable_set(:@recipe_name, 'metal armor lightening')
          forge_instance.send(:set_defaults)
          expect(forge_instance.send(:opening_command)).to eq('pull #102091306 with my pliers')
          expect(forge_instance.send(:home_command)).to eq('push grindstone with #102091306')
        end

        it 'analyzes it by id when a resume finds it in hand' do
          forge_instance.send(:find_item)
          expect(forge_instance.instance_variable_get(:@command)).to eq('analyze #102091306')
        end

        it 'analyzes it by id for a progress report' do
          expect(DRC).to receive(:bput).with('analyze #102091306', any_args).and_return('is approximately 40% complete')
          expect(forge_instance.send(:analyze_progress)).to eq(percent: 40)
        end

        it 'assembles a part into it by id' do
          stub_flags_class
          Flags['forge-assembly'] = ['full match', 'large', 'padding']
          allow(DRCC).to receive(:get_crafting_item).with('large padding', 'backpack', nil, nil, true).and_return(true)
          expect(DRC).to receive(:bput).with('assemble #102091306 with my large padding', any_args).and_return('affix it securely in place')
          forge_instance.send(:assemble_part)
        end

        it 'marks it with the stamp by id' do
          expect(DRC).to receive(:bput).with('mark #102091306 with my stamp', *Forge::STAMP_PATTERNS)
          allow(DRCC).to receive(:stow_crafting_item)
          forge_instance.send(:stamp_item)
        end

        it 'stows the finished item by id' do
          forge_instance.instance_variable_set(:@finish, 'stow')
          expect(DRCC).to receive(:stow_crafting_item).with('#102091306', 'backpack', nil).and_return(true)
          forge_instance.send(:finalize_item)
        end

        it 'throws the finished item away by id' do
          forge_instance.instance_variable_set(:@finish, 'trash')
          expect(DRCI).to receive(:dispose_trash).with('#102091306')
          forge_instance.send(:finalize_item)
        end

        it 'still gives the logbook the noun, which DRCC.logbook_item bundles as "my <noun>"' do
          forge_instance.instance_variable_set(:@finish, 'log')
          expect(DRCC).to receive(:logbook_item).with('forging', 'hauberk', 'backpack')
          forge_instance.send(:finalize_item)
        end
      end

      it 'puts nothing on the anvil when the item is not in hand' do
        allow(DRCI).to receive(:in_hands?).with('hauberk').and_return(false)
        expect(DRC).not_to receive(:bput).with(/\Aput .* on anvil\z/, anything)
        forge_instance.send(:handle_pounding)
      end
    end

    # The item on the anvil or the forge is named by the id it had when last
    # seen in a hand. 2026-12-22 player log: the hauberk was #102051383 from
    # the ingot to the oil, yet forge sent `pound hauberk on anvil`, `turn
    # hauberk on anvil with my tongs`, `get hauberk from anvil` and `turn
    # hauberk on forge with my tongs`.
    describe 'the placed item by id' do
      let(:hauberk) { 'unfinished ring hauberk' }

      before do
        forge_instance.instance_variable_set(:@item, 'hauberk')
        forge_instance.instance_variable_set(:@show_progress, false)
        $hand_ids = { hauberk => '102051383' }
        allow(forge_instance).to receive(:swap_tool)
      end

      describe '#placed_item_ref' do
        it 'is the bare noun while no id is known (a resume that finds it on the anvil)' do
          expect(forge_instance.send(:placed_item_ref)).to eq('hauberk')
        end

        it 'is the id the item had when last seen in a hand' do
          $left_hand = hauberk
          forge_instance.send(:held_item_ref)
          $left_hand = nil

          expect(forge_instance.send(:placed_item_ref)).to eq('#102051383')
        end

        it 'keeps the last id seen when the hands no longer show the item' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          $left_hand = 'pair of pliers'
          $hand_ids['pair of pliers'] = '99627829'
          forge_instance.send(:held_item_ref)

          expect(forge_instance.send(:placed_item_ref)).to eq('#102051383')
        end

        it 'takes the newer id when the hand shows the item under another one' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          $left_hand = 'agonite ring hauberk'
          $hand_ids['agonite ring hauberk'] = '102091306'
          forge_instance.send(:held_item_ref)

          expect(forge_instance.send(:placed_item_ref)).to eq('#102091306')
        end
      end

      # Review on #8522: forging a hammer, mallet or tongs, the hammer and
      # tongs in hand share the item's noun while the item lies on the anvil.
      describe 'a held tool that shares the item noun' do
        before do
          forge_instance.instance_variable_set(:@item, 'hammer')
          forge_instance.instance_variable_set(:@item_id, '500')
          forge_instance.instance_variable_set(:@location, 'on anvil')
          $right_hand = 'forging hammer'
          $left_hand = 'clockwork tongs'
          $hand_ids.merge!('forging hammer' => '900', 'clockwork tongs' => '99627832')
          allow(DRCI).to receive(:in_hands?).with('hammer').and_return(true)
        end

        it 'is not taken for the item, which keeps its id' do
          expect(forge_instance.send(:held_item_ref)).to eq('my hammer')
          expect(forge_instance.instance_variable_get(:@item_id)).to eq('500')
          expect(forge_instance.send(:pound_command)).to eq('pound #500 on anvil with #900')
        end

        it 'keeps the id through handle_pounding, and does not put the tool on the anvil' do
          expect(DRC).not_to receive(:bput).with(/\Aput /, anything)
          forge_instance.send(:handle_pounding)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound #500 on anvil with #900')
        end

        it 'keeps the id through the progress report at cooling, and analyzes the item on the anvil' do
          forge_instance.instance_variable_set(:@show_progress, true)
          allow(DRCC).to receive(:stow_crafting_item)
          expect(DRC).to receive(:bput).with('analyze #500 on anvil', any_args).and_return('is approximately 60% complete')
          forge_instance.send(:handle_cooling)
          expect(forge_instance.instance_variable_get(:@item_id)).to eq('500')
        end

        it 'still finds the forged hammer once it is picked up, the tongs put away' do
          $left_hand = 'unfinished steel hammer'
          $hand_ids['unfinished steel hammer'] = '500'
          # lich-5's held_id also wants "forging" in the name, so it names
          # only the tool; the harness copy checks the noun alone.
          allow(DRCI).to receive(:held_id).and_call_original
          allow(DRCI).to receive(:held_id).with('forging hammer').and_return('900')
          expect(forge_instance.send(:held_item_ref)).to eq('#500')
        end

        it 'names the item by noun when only it and no tool is held and a tool name matches it' do
          forge_instance.instance_variable_set(:@item, 'tongs')
          $right_hand = nil
          $left_hand = 'unfinished steel tongs'
          $hand_ids['unfinished steel tongs'] = '501'
          expect(forge_instance.send(:held_item_ref)).to eq('my tongs')
        end

        context 'forging a pair of tongs with no tongs out' do
          before do
            forge_instance.instance_variable_set(:@item, 'tongs')
            $right_hand = nil
            $left_hand = 'unfinished steel tongs'
            $hand_ids['unfinished steel tongs'] = '501'
            allow(DRCI).to receive(:in_hands?).with('tongs').and_return(true)
          end

          it 'names the held tongs by the id it knows they have' do
            forge_instance.instance_variable_set(:@item_id, '501')
            expect(forge_instance.send(:held_item_ref)).to eq('#501')
          end

          it 'still puts them on the anvil before pounding, by that id' do
            forge_instance.instance_variable_set(:@item_id, '501')
            allow(forge_instance).to receive(:ready_hammer_with_tongs)
            expect(DRC).to receive(:bput).with('put #501 on anvil', 'You put')
            forge_instance.send(:handle_pounding)
          end

          it 'puts them on the anvil by noun, as before, when no id is known yet' do
            forge_instance.instance_variable_set(:@item_id, nil)
            allow(forge_instance).to receive(:ready_hammer_with_tongs)
            expect(DRC).to receive(:bput).with('put my tongs on anvil', 'You put')
            forge_instance.send(:handle_pounding)
          end
        end

        it 'still puts the held item on the anvil when the hands show no ids, as before' do
          $hand_ids = {}
          $right_hand = nil
          $left_hand = 'unfinished steel hammer'
          expect(DRC).to receive(:bput).with('put my hammer on anvil', 'You put')
          allow(forge_instance).to receive(:ready_hammer_with_tongs)
          forge_instance.send(:handle_pounding)
        end
      end

      context 'with the id known' do
        before { forge_instance.instance_variable_set(:@item_id, '102051383') }

        it 'pounds it on the anvil by id' do
          expect(forge_instance.send(:pound_command)).to eq('pound #102051383 on anvil with my forging hammer')
        end

        it 'goes back to pounding it by id after a roundtime' do
          stub_flags_class
          forge_instance.instance_variable_set(:@home_action, :pound)
          forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
          allow(forge_instance).to receive(:waitrt?)
          allow(DRCC).to receive(:get_adjust_tongs?)
          forge_instance.send(:handle_roundtime)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound #102051383 on anvil with my forging hammer')
        end

        it 'turns it on the anvil with the tongs by id' do
          forge_instance.send(:handle_tongs_turn)
          expect(forge_instance.instance_variable_get(:@command)).to eq('turn #102051383 on anvil with my tongs')
        end

        it 'turns it on the forge with the tongs by id' do
          forge_instance.send(:handle_temper_continue)
          expect(forge_instance.instance_variable_get(:@command)).to eq('turn #102051383 on forge with my tongs')
        end

        it 'analyzes it on the anvil by id when it is not in hand' do
          forge_instance.instance_variable_set(:@location, 'on anvil')
          allow(DRCI).to receive(:in_hands?).with('hauberk').and_return(false)
          expect(DRC).to receive(:bput).with('analyze #102051383 on anvil', any_args).and_return('is practically finished')
          expect(forge_instance.send(:analyze_progress)).to eq(percent: 99)
        end

        it 'gets it from the anvil by id for the pliers' do
          allow(DRCC).to receive(:stow_crafting_item)
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(false, true)
          expect(DRC).to receive(:bput).with('get #102051383 from anvil', 'You get', 'What were you referring to?').and_return('You get')
          forge_instance.send(:handle_pliers)
        end

        it 'gets it from the forge by id for the oil' do
          forge_instance.instance_variable_set(:@home_tool, 'tongs')
          forge_instance.instance_variable_set(:@location, 'on forge')
          allow(DRCC).to receive(:stow_crafting_item)
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(true)
          expect(DRC).to receive(:bput).with('get #102051383 on forge', 'You get', 'What were you referring to?').and_return('You get')
          forge_instance.send(:handle_oiling)
        end

        it 'gets it from the anvil by id for a handle assembly' do
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(true)
          allow(forge_instance).to receive(:assemble_part)
          allow(DRC).to receive(:bput).with(/\Aput /, anything)
          expect(DRC).to receive(:bput).with('get #102051383 from anvil', 'You get', 'What were you referring to?').and_return('You get')
          forge_instance.send(:handle_handle_assembly)
        end

        it 'analyzes it on the anvil by id when a resume finds it there' do
          forge_instance.send(:configure_anvil_resume)
          expect(forge_instance.instance_variable_get(:@command)).to eq('analyze #102051383 on anvil')
        end
      end

      describe '#get_placed_item' do
        it 'gets it by id' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          expect(DRC).to receive(:bput).with('get #102051383 from anvil', 'You get', 'What were you referring to?').and_return('You get')
          expect(forge_instance.send(:get_placed_item, 'from anvil')).to eq('You get')
        end

        it 'gets it by its noun, once, when the game cannot find the id, and forgets the id' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          expect(DRC).to receive(:bput).with('get #102051383 from anvil', any_args).ordered.and_return('What were you referring to?')
          expect(DRC).to receive(:bput).with('get hauberk from anvil', any_args).ordered.and_return('You get')
          expect(forge_instance.send(:get_placed_item, 'from anvil')).to eq('You get')
          expect(forge_instance.instance_variable_get(:@item_id)).to be_nil
        end

        it 'says it could not find it when the noun fails too, without a third get' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          expect(DRC).to receive(:bput).twice.and_return('What were you referring to?')
          expect(forge_instance.send(:get_placed_item, 'from anvil')).to eq('What were you referring to?')
        end

        # DRC.bput gives back the matched text, and the "?" of the pattern is a
        # Regexp quantifier: the game's "What were you referring to?" comes
        # back as "What were you referring to".
        it 'takes the text bput really gives back for the miss and retries by noun' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          expect(DRC).to receive(:bput).with('get #102051383 from anvil', any_args).ordered.and_return('What were you referring to')
          expect(DRC).to receive(:bput).with('get hauberk from anvil', any_args).ordered.and_return('You get')
          expect(forge_instance.send(:get_placed_item, 'from anvil')).to eq('You get')
        end

        it 'says it failed to get the item when the noun misses too' do
          allow(DRCC).to receive(:stow_crafting_item)
          allow(DRC).to receive(:bput).and_return('What were you referring to')
          allow(forge_instance).to receive(:ensure_item_in_left_hand)
          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Failed to get hauberk from anvil for pliers work.')
          allow(Lich::Messaging).to receive(:msg).with('plain', anything)
          forge_instance.send(:prepare_item_in_left_hand, 'from anvil', 'pliers work')
        end

        it 'gets it by its noun, once, when no id is known' do
          expect(DRC).to receive(:bput).once.with('get hauberk on forge', any_args).and_return('What were you referring to?')
          expect(forge_instance.send(:get_placed_item, 'on forge')).to eq('What were you referring to?')
        end
      end

      describe '#handle_item_not_found' do
        before do
          forge_instance.instance_variable_set(:@home_action, :pound)
          allow(DRC).to receive(:bput)
          allow(DRCC).to receive(:stow_crafting_item)
        end

        it 'drops the id and goes back to pounding by noun when the command named the item by id' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          forge_instance.instance_variable_set(:@command, 'turn #102051383 on anvil with my tongs')
          expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: The game could not find the hauberk as #102051383; naming it hauberk from here on.')
          forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound hauberk on anvil with my forging hammer')
        end

        it 'stops when the command named the item by its noun, so a missing item cannot loop' do
          forge_instance.instance_variable_set(:@command, 'pound hauberk on anvil with my forging hammer')
          expect { forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN) }.to raise_error(SystemExit)
        end

        it 'stops when the id fallback already ran and the noun is not found either' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          forge_instance.instance_variable_set(:@command, 'pound #102051383 on anvil with my forging hammer')
          forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN)
          expect { forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN) }.to raise_error(SystemExit)
        end

        it 'stops when only a tool id is in the command' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          forge_instance.instance_variable_set(:@command, 'push #99627831')
          expect { forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN) }.to raise_error(SystemExit)
        end

        # Review on #8522: with the item in hand, naming it again read the
        # same id back from the hand, so the retry never ended.
        it 'stops at once when the item is in hand under the id the game could not find' do
          $left_hand = 'agonite ring hauberk'
          $hand_ids['agonite ring hauberk'] = '102091306'
          forge_instance.instance_variable_set(:@item_id, '102091306')
          forge_instance.instance_variable_set(:@home_action, :grind)
          forge_instance.instance_variable_set(:@command, 'push grindstone with #102091306')
          replies = 0
          expect do
            50.times do
              replies += 1
              forge_instance.send(:handle_work_result, Forge::ITEM_NOT_FOUND_PATTERN)
            end
          end.to raise_error(SystemExit)
          expect(replies).to eq(1)
        end
      end

      describe '#names_item_id?' do
        before { forge_instance.instance_variable_set(:@item_id, '1020') }

        it 'matches the id as a whole word' do
          expect(forge_instance.send(:names_item_id?, 'pound #1020 on anvil with my hammer')).to be true
          expect(forge_instance.send(:names_item_id?, 'push grindstone with #1020')).to be true
        end

        it 'does not match a longer id that starts with it' do
          expect(forge_instance.send(:names_item_id?, 'pound #102051383 on anvil')).to be false
        end

        it 'is false with no id or no command' do
          expect(forge_instance.send(:names_item_id?, nil)).to be false
          forge_instance.instance_variable_set(:@item_id, nil)
          expect(forge_instance.send(:names_item_id?, 'pound # on anvil')).to be false
        end
      end

      describe '#prep_ingot by id' do
        before do
          forge_instance.instance_variable_set(:@metal, 'agonite')
          allow(forge_instance).to receive(:ready_hammer_with_tongs)
          allow(DRCC).to receive(:get_crafting_item)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
        end

        it 'puts the ingot on the anvil by id and pounds the item by that id' do
          $left_hand = 'agonite ingot'
          $hand_ids['agonite ingot'] = '102051383'
          expect(DRC).to receive(:bput).with('put #102051383 on anvil', 'You put').and_return('You put')
          forge_instance.send(:prep_ingot)
          expect(forge_instance.instance_variable_get(:@item_id)).to eq('102051383')
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound #102051383 on anvil with my forging hammer')
        end

        it 'keeps pounding by the ingot id, which the item keeps, after the ingot is gone' do
          $left_hand = 'agonite ingot'
          $hand_ids['agonite ingot'] = '102051383'
          allow(DRC).to receive(:bput).and_return('You put')
          forge_instance.send(:prep_ingot)
          forge_instance.instance_variable_set(:@home_action, :pound)
          $left_hand = nil

          expect(forge_instance.send(:home_command)).to eq('pound #102051383 on anvil with my forging hammer')
        end

        it 'puts and pounds by name, as before, when the hand shows no id' do
          $left_hand = 'agonite ingot'
          expect(DRC).to receive(:bput).with('put my ingot on anvil', 'You put')
          forge_instance.send(:prep_ingot)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound ingot on anvil with my forging hammer')
          expect(forge_instance.instance_variable_get(:@item_id)).to be_nil
        end

        it 'drops an id seen before, so it cannot name the new item' do
          forge_instance.instance_variable_set(:@item_id, '99999999')
          $left_hand = 'agonite ingot'
          allow(DRC).to receive(:bput)
          forge_instance.send(:prep_ingot)
          expect(forge_instance.instance_variable_get(:@item_id)).to be_nil
          expect(forge_instance.send(:placed_item_ref)).to eq('hauberk')
        end

        it 'puts by name when an ingot of another metal is the only one held' do
          $left_hand = 'bronze ingot'
          $hand_ids['bronze ingot'] = '5'
          allow(DRCI).to receive(:held_id).and_call_original
          allow(DRCI).to receive(:held_id).with('agonite ingot').and_return(nil)
          expect(DRC).to receive(:bput).with('put my ingot on anvil', 'You put')
          forge_instance.send(:prep_ingot)
        end
      end

      describe '#held_name' do
        it 'is the leftover ingot id the hand shows' do
          $right_hand = 'agonite ingot'
          $hand_ids['agonite ingot'] = '38751059'
          expect(forge_instance.send(:held_name, 'agonite ingot')).to eq('#38751059')
        end

        it 'is the ingot name when the hand shows no id' do
          expect(forge_instance.send(:held_name, 'agonite ingot')).to eq('agonite ingot')
        end
      end

      # The forging tools are named by the ids the hands show once swap_tool
      # has them out. 2026-12-22 player log: mallet #99627830, tongs
      # #99627832, pliers #99627829, bellows #99627831 and oil #102073175
      # were all got or untied by id, then used as "my silversteel mallet",
      # "my tongs", "my pliers", "my bellows" and "my oil".
      describe 'the tools by id' do
        before do
          forge_instance.instance_variable_set(:@hammer, 'silversteel mallet')
          forge_instance.instance_variable_set(:@item_id, '102051383')
          $hand_ids.merge!(
            'silversteel mallet' => '99627830', 'clockwork tongs' => '99627832',
            'pair of pliers' => '99627829', 'set of bellows' => '99627831',
            'flask of oil' => '102073175', 'stiff wire brush' => '7', 'iron stamp' => '8',
            'wide shovel' => '9', 'agonite ring hauberk' => '102091306'
          )
        end

        describe '#tool_ref' do
          it 'is the id of the tool in hand' do
            $right_hand = 'pair of pliers'
            expect(forge_instance.send(:tool_ref, 'pliers')).to eq('#99627829')
          end

          it 'is "my <tool>" when the tool is not in hand' do
            expect(forge_instance.send(:tool_ref, 'pliers')).to eq('my pliers')
          end

          it 'is "my <tool>" when both hands hold something with its noun' do
            $right_hand = 'clockwork tongs'
            $left_hand = 'steel tongs'
            $hand_ids['steel tongs'] = '11'
            expect(forge_instance.send(:tool_ref, 'tongs')).to eq('my tongs')
          end

          it 'does not take the held item for the tool when the nouns differ' do
            $left_hand = 'agonite ring hauberk'
            expect(forge_instance.send(:tool_ref, 'pliers')).to eq('my pliers')
          end
        end

        it 'pounds with the hammer by id' do
          $right_hand = 'silversteel mallet'
          $left_hand = 'clockwork tongs'
          expect(forge_instance.send(:pound_command)).to eq('pound #102051383 on anvil with #99627830')
        end

        it 'pounds the fresh ingot with the hammer by id even when the ingot has no id' do
          forge_instance.instance_variable_set(:@metal, 'agonite')
          allow(DRCC).to receive(:get_crafting_item)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          allow(DRC).to receive(:bput)
          allow(forge_instance).to receive(:ready_hammer_with_tongs) { $right_hand = 'silversteel mallet' }
          forge_instance.send(:prep_ingot)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pound ingot on anvil with #99627830')
        end

        it 'turns on the anvil and the forge with the tongs by id' do
          $left_hand = 'clockwork tongs'
          forge_instance.send(:handle_tongs_turn)
          expect(forge_instance.instance_variable_get(:@command)).to eq('turn #102051383 on anvil with #99627832')
          expect(forge_instance.send(:temper_turn_command)).to eq('turn #102051383 on forge with #99627832')
        end

        it 'pulls with the pliers by id' do
          $left_hand = 'agonite ring hauberk'
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(true)
          allow(forge_instance).to receive(:swap_tool).with('pliers') { $right_hand = 'pair of pliers' }
          forge_instance.send(:handle_pliers)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pull #102091306 with #99627829')
        end

        it 'pours the oil by id' do
          $left_hand = 'agonite ring hauberk'
          forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
          allow(DRCI).to receive(:in_left_hand?).with('hauberk').and_return(true)
          allow(forge_instance).to receive(:swap_tool).with('oil', true) { $right_hand = 'flask of oil' }
          forge_instance.send(:handle_oiling)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pour #102073175 on #102091306')
        end

        it 'pours the new flask by its id after the empty one is replaced' do
          $left_hand = 'agonite ring hauberk'
          $right_hand = 'flask of oil'
          forge_instance.instance_variable_set(:@command, 'pour #102073175 on #102091306')
          allow(DRCC).to receive(:check_consumables) { $hand_ids['flask of oil'] = '200' }
          forge_instance.send(:handle_work_result, Forge::OIL_EMPTY_PATTERN)
          expect(forge_instance.instance_variable_get(:@command)).to eq('pour #200 on #102091306')
        end

        it 'rubs with the wire brush by id' do
          $left_hand = 'agonite ring hauberk'
          allow(forge_instance).to receive(:swap_tool).with('wire brush') { $right_hand = 'stiff wire brush' }
          forge_instance.send(:handle_wire_brush)
          expect(forge_instance.instance_variable_get(:@command)).to eq('rub #102091306 with #7')
        end

        it 'pushes the bellows by id' do
          allow(forge_instance).to receive(:swap_tool).with('bellows') { $right_hand = 'set of bellows' }
          forge_instance.send(:handle_bellows_needed)
          expect(forge_instance.instance_variable_get(:@command)).to eq('push #99627831')
        end

        it 'pushes the fuel with the shovel by id' do
          allow(forge_instance).to receive(:swap_tool).with('shovel') { $right_hand = 'wide shovel' }
          forge_instance.send(:handle_fuel_needed)
          expect(forge_instance.instance_variable_get(:@command)).to eq('push fuel with #9')
        end

        it 'pushes the fuel with adjustable tongs, set as a shovel, by id' do
          forge_instance.instance_variable_set(:@adjustable_tongs, true)
          allow(forge_instance).to receive(:swap_tool).with('shovel') { $right_hand = 'clockwork tongs' }
          forge_instance.send(:handle_fuel_needed)
          expect(forge_instance.instance_variable_get(:@command)).to eq('push fuel with #99627832')
        end

        it 'marks with the stamp by id' do
          $left_hand = 'agonite ring hauberk'
          allow(forge_instance).to receive(:swap_tool).with('stamp') { $right_hand = 'iron stamp' }
          allow(DRCC).to receive(:stow_crafting_item)
          expect(DRC).to receive(:bput).with('mark #102091306 with #8', *Forge::STAMP_PATTERNS)
          forge_instance.send(:stamp_item)
        end

        describe '#opening_command' do
          it 'is the pliers pull of an armor enhancement, built once the pliers are in hand, and given once' do
            $left_hand = 'agonite ring hauberk'
            forge_instance.instance_variable_set(:@recipe_name, 'metal armor lightening')
            allow(DRCI).to receive(:in_left_hand?).and_return(true)
            forge_instance.send(:set_defaults)
            expect(forge_instance.instance_variable_get(:@command)).to be_nil

            $right_hand = 'pair of pliers'
            expect(forge_instance.send(:opening_command)).to eq('pull #102091306 with #99627829')
            expect(forge_instance.send(:opening_command)).to be_nil
          end

          it 'is nil when the routine has no opening' do
            expect(forge_instance.send(:opening_command)).to be_nil
          end

          it 'is not set when a resume already chose the command' do
            forge_instance.instance_variable_set(:@recipe_name, 'metal armor lightening')
            forge_instance.instance_variable_set(:@command, 'analyze my hauberk')
            allow(DRCI).to receive(:in_left_hand?).and_return(true)
            forge_instance.send(:set_defaults)
            expect(forge_instance.send(:opening_command)).to be_nil
            expect(forge_instance.instance_variable_get(:@command)).to eq('analyze my hauberk')
          end
        end
      end

      # 2026-12-22 player log: smith put the paddings in the bag by id
      # (#102069626, #102069706, #102069753); forge got them with `get my
      # large padding` and assembled `with my large padding`.
      describe 'the assembly parts by id' do
        before do
          stub_flags_class
          $left_hand = 'agonite ring hauberk'
          $right_hand = nil
          $hand_ids.merge!('agonite ring hauberk' => '102091306', 'large cloth padding' => '102069626', 'some leather strips' => '55')
        end

        it 'gets the part through DRCC, which goes by the id it remembers, and assembles with it by id' do
          Flags['forge-assembly'] = ['full match', 'large', 'padding']
          expect(DRCC).to receive(:get_crafting_item).with('large padding', 'backpack', nil, nil, true) { $right_hand = 'large cloth padding' }
          expect(DRC).to receive(:bput).with('assemble #102091306 with #102069626', any_args).and_return('affix it securely in place')
          forge_instance.send(:assemble_part)
        end

        it 'assembles with "my <part>" when the hand shows no id for it' do
          Flags['forge-assembly'] = ['full match', 'large', 'padding']
          $hand_ids.delete('large cloth padding')
          allow(DRCC).to receive(:get_crafting_item) { $right_hand = 'large cloth padding' }
          expect(DRC).to receive(:bput).with('assemble #102091306 with my large padding', any_args).and_return('affix it securely in place')
          forge_instance.send(:assemble_part)
        end

        it 'puts a part the game does not need away by id' do
          Flags['forge-assembly'] = ['full match', 'leather strips']
          allow(DRCC).to receive(:get_crafting_item) { $right_hand = 'some leather strips' }
          allow(DRC).to receive(:bput).and_return('is not required to continue crafting')
          expect(DRCI).to receive(:put_away_item?).with('#55', 'my backpack')
          forge_instance.send(:assemble_part)
        end

        it 'stops, naming the part, when DRCC cannot get it' do
          Flags['forge-assembly'] = ['full match', 'small', 'padding']
          allow(DRCC).to receive(:get_crafting_item).and_return(false)
          allow(DRCC).to receive(:stow_crafting_item)
          allow(DRC).to receive(:bput)
          expect(Lich::Messaging).to receive(:msg).with('bold', 'Forge: Missing small padding. Cannot continue assembly.')
          expect { forge_instance.send(:assemble_part) }.to raise_error(SystemExit)
        end

        it 'gets each of two parts of one kind on its own' do
          Flags['forge-assembly'] = ['full match', 'small', 'padding']
          $hand_ids['small cloth padding'] = '102069706'
          got = 0
          allow(DRCC).to receive(:get_crafting_item) do
            got += 1
            Flags['forge-assembly'] = ['full match', 'small', 'padding'] if got == 1
            $hand_ids['small cloth padding'] = got == 1 ? '102069706' : '102069753'
            $right_hand = 'small cloth padding'
          end
          commands = []
          allow(DRC).to receive(:bput) { |command, *| commands << command && 'affix it securely in place' }
          forge_instance.send(:assemble_part)
          expect(commands).to eq(['assemble #102091306 with #102069706', 'assemble #102091306 with #102069753'])
        end
      end

      # The room names every fixture of a private forge by id (2026-12-22
      # player log: <a exist="102059138" noun="anvil">iron anvil</a>, forge
      # #102059141, grindstone #102059140, tub #102059139, fuel #102059135,
      # notice #102059131), yet forge sent `turn grind`, `push grindstone
      # with my hauberk`, `push tub`, `push fuel with my tongs`, `look on
      # forge` and `read notice`.
      describe 'the room fixtures by id' do
        def fixture(noun, id)
          OpenStruct.new(noun: noun, id: id, name: noun)
        end

        let(:private_forge) do
          [fixture('bucket', '102059133'), fixture('fuel', '102059135'), fixture('anvil', '102059138'),
           fixture('tub', '102059139'), fixture('grindstone', '102059140'), fixture('forge', '102059141'),
           fixture('notice', '102059131')]
        end

        before { $room_loot = private_forge }

        describe '#fixture_ref' do
          it 'is the id of the one object with the noun' do
            expect(forge_instance.send(:fixture_ref, 'grindstone')).to eq('#102059140')
          end

          it 'is nil when the room has none' do
            expect(forge_instance.send(:fixture_ref, 'crucible')).to be_nil
          end

          it 'is nil when the room has two, so neither is picked by guessing' do
            $room_loot = private_forge + [fixture('anvil', '5')]
            expect(forge_instance.send(:fixture_ref, 'anvil')).to be_nil
          end

          it 'is nil when the object has no id, or the room list is not there yet' do
            $room_loot = [fixture('anvil', nil)]
            expect(forge_instance.send(:fixture_ref, 'anvil')).to be_nil
            $room_loot = nil
            expect(forge_instance.send(:fixture_ref, 'anvil')).to be_nil
          end
        end

        describe '#with_fixture_ids' do
          {
            'pound #102051383 on anvil with #99627830' => 'pound #102051383 on #102059138 with #99627830',
            'turn #102051383 on anvil with #99627832'  => 'turn #102051383 on #102059138 with #99627832',
            'turn #102091306 on forge with #99627832'  => 'turn #102091306 on #102059141 with #99627832',
            'put #102091306 on the forge'              => 'put #102091306 on #102059141',
            'get #102051383 from anvil'                => 'get #102051383 from #102059138',
            'get #102091306 on forge'                  => 'get #102091306 on #102059141',
            'analyze #102051383 on anvil'              => 'analyze #102051383 on #102059138',
            'push grindstone with #102091306'          => 'push #102059140 with #102091306',
            'turn grind'                               => 'turn #102059140',
            'push tub'                                 => 'push #102059139',
            'push fuel with #99627832'                 => 'push #102059135 with #99627832',
            'look on forge'                            => 'look on #102059141',
            'look on anvil'                            => 'look on #102059138'
          }.each do |command, sent|
            it "sends #{command.inspect} as #{sent.inspect}" do
              expect(forge_instance.send(:with_fixture_ids, command)).to eq(sent)
            end
          end

          it 'leaves a command with no fixture alone' do
            ['pull #102091306 with #99627829', 'pour #102073175 on #102091306', 'push #99627831', 'push my bellows'].each do |command|
              expect(forge_instance.send(:with_fixture_ids, command)).to eq(command)
            end
          end

          it 'does not take words that only start with a fixture noun' do
            expect(forge_instance.send(:with_fixture_ids, 'pound sword on anvil with my forging hammer')).to eq('pound sword on #102059138 with my forging hammer')
            expect(forge_instance.send(:with_fixture_ids, 'push tubs')).to eq('push tubs')
          end

          it 'keeps the nouns where the room shows no single fixture, as before' do
            $room_loot = []
            ['turn grind', 'push grindstone with #1', 'put #1 on the forge', 'push fuel with #2', 'look on anvil'].each do |command|
              expect(forge_instance.send(:with_fixture_ids, command)).to eq(command)
            end
          end

          it 'reads the ids of the room it is in when it sends, after a walk to another room' do
            command = 'push grindstone with #102091306'
            $room_loot = [fixture('grindstone', '777')]
            expect(forge_instance.send(:with_fixture_ids, command)).to eq('push #777 with #102091306')
          end
        end

        it 'sends the work command with fixture ids, keeping the nouns in @command for the grindstone and forge checks' do
          forge_instance.instance_variable_set(:@command, 'push grindstone with #102091306')
          expect(DRC).to receive(:bput).with('push #102059140 with #102091306', any_args).and_return('Roundtime')
          forge_instance.send(:execute_work_command)
          expect(forge_instance.instance_variable_get(:@command)).to include('grindstone')
        end

        it 'spins the grindstone by id' do
          allow(forge_instance).to receive(:waitrt?)
          expect(DRC).to receive(:bput).with('turn #102059140', any_args).and_return('making it spin even faster')
          forge_instance.send(:spin_grindstone)
        end

        it 'spins the grindstone of the room it walked to after "Turn what"' do
          allow(forge_instance).to receive(:waitrt?)
          expect(DRC).to receive(:bput).with('turn #102059140', any_args).ordered.and_return('Turn what')
          # The noun is tried once first; it misses too, so the room has none.
          expect(DRC).to receive(:bput).with('turn grind', any_args).ordered.and_return('Turn what')
          allow(DRCC).to receive(:find_grindstone) { $room_loot = [fixture('grindstone', '888')] }
          expect(DRC).to receive(:bput).with('turn #888', any_args).ordered.and_return('making it spin even faster')
          forge_instance.send(:spin_grindstone)
        end

        it 'looks on the forge and the anvil by id' do
          expect(DRC).to receive(:bput).with('look on #102059141', any_args).and_return(Forge::FORGE_EMPTY_PATTERN)
          expect(forge_instance.send(:forge_in_room?)).to be true
          expect(DRC).to receive(:bput).with('look on #102059138', any_args).and_return(Forge::ANVIL_EMPTY_PATTERN)
          expect(forge_instance.send(:check_anvil_for_item)).to be false
        end

        it 'still finds no forge where the room lists none' do
          $room_loot = [fixture('grindstone', '102059140')]
          expect(DRC).to receive(:bput).with('look on forge', any_args).and_return('I could not find')
          expect(forge_instance.send(:forge_in_room?)).to be false
        end

        it 'puts the held item on the anvil by id' do
          $left_hand = 'agonite ring hauberk'
          $hand_ids['agonite ring hauberk'] = '102091306'
          allow(DRCI).to receive(:in_hands?).with('hauberk').and_return(true)
          expect(DRC).to receive(:bput).with('put #102091306 on #102059138', 'You put', any_args).and_return('You put')
          forge_instance.send(:handle_pounding)
        end

        it 'gets the item from the anvil by id' do
          forge_instance.instance_variable_set(:@item_id, '102051383')
          expect(DRC).to receive(:bput).with('get #102051383 from #102059138', any_args).and_return('You get')
          forge_instance.send(:get_placed_item, 'from anvil')
        end

        it 'puts the ingot on the anvil by id' do
          forge_instance.instance_variable_set(:@metal, 'agonite')
          $left_hand = 'agonite ingot'
          $hand_ids['agonite ingot'] = '102051383'
          allow(DRCC).to receive(:get_crafting_item)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          allow(forge_instance).to receive(:ready_hammer_with_tongs)
          expect(DRC).to receive(:bput).with('put #102051383 on #102059138', 'You put', any_args).and_return('You put')
          forge_instance.send(:prep_ingot)
        end

        it 'reads and renews the rental notice by id' do
          expect(DRCC).to receive(:private_forge_rental_minutes_left).with('#102059131').and_return(5)
          expect(DRCC).to receive(:renew_private_forge_rental).with('#102059131').and_return(:renewed)
          allow(Flags).to receive(:reset)
          forge_instance.send(:check_rental_status)
        end

        # Review on #8526: no log shows these verbs with a fixture id yet, so
        # a refused id falls back to the nouns.
        describe '#fixture_bput' do
          it 'sends once, by id, when the game takes it' do
            expect(DRC).to receive(:bput).once.with('look on #102059141', any_args).and_return(Forge::FORGE_EMPTY_PATTERN)
            forge_instance.send(:fixture_bput, 'look on forge', Forge::FORGE_EMPTY_PATTERN)
          end

          it 'sends once, by noun, when the command names no fixture the room shows' do
            $room_loot = []
            expect(DRC).to receive(:bput).once.with('look on forge', any_args).and_return('I could not find')
            forge_instance.send(:fixture_bput, 'look on forge', Forge::FORGE_EMPTY_PATTERN)
          end

          it 'resends by noun when the id is not found, and names fixtures by noun from then on' do
            expect(DRC).to receive(:bput).with('turn #102059140', any_args).ordered.and_return('Turn what')
            expect(DRC).to receive(:bput).with('turn grind', any_args).ordered.and_return('making it spin even faster')
            expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: The game did not take `turn #102059140`, but took the fixtures by noun; naming them by noun from here on.')
            expect(forge_instance.send(:fixture_bput, 'turn grind', 'making it spin even faster')).to eq('making it spin even faster')
            expect(forge_instance.send(:with_fixture_ids, 'push tub')).to eq('push tub')
            expect(forge_instance.send(:notice_ref)).to eq('notice')
          end

          it 'resends by noun when the id gets no reply at all' do
            expect(DRC).to receive(:bput).with('push #102059139', any_args).ordered.and_return('')
            expect(DRC).to receive(:bput).with('push tub', any_args).ordered.and_return('Roundtime')
            expect(forge_instance.send(:fixture_bput, 'push tub', 'Roundtime')).to eq('Roundtime')
            expect(forge_instance.instance_variable_get(:@fixture_ids_off)).to be true
          end

          it 'keeps the ids when the nouns miss too: the miss was about something else' do
            expect(DRC).to receive(:bput).twice.and_return('I could not find what you were referring to')
            result = forge_instance.send(:fixture_bput, 'pound #500 on anvil with #900', Forge::ITEM_NOT_FOUND_PATTERN)
            expect(result).to eq('I could not find what you were referring to')
            expect(forge_instance.instance_variable_get(:@fixture_ids_off)).to be_nil
            expect(forge_instance.send(:with_fixture_ids, 'push tub')).to eq('push #102059139')
          end

          it 'takes the short "I could not find" a command waits for as a miss too' do
            expect(DRC).to receive(:bput).with('look on #102059141', any_args).ordered.and_return('I could not find')
            expect(DRC).to receive(:bput).with('look on forge', any_args).ordered.and_return('There is nothing')
            expect(forge_instance.send(:forge_in_room?)).to be true
            expect(forge_instance.instance_variable_get(:@fixture_ids_off)).to be true
          end

          it 'never sends a third time' do
            expect(DRC).to receive(:bput).twice.and_return('')
            forge_instance.send(:fixture_bput, 'push tub', 'Roundtime')
          end

          it 'spins by noun after "Turn what" to the id, without walking to another grindstone' do
            allow(forge_instance).to receive(:waitrt?)
            allow(DRC).to receive(:bput).with('turn #102059140', any_args).and_return('Turn what')
            allow(DRC).to receive(:bput).with('turn grind', any_args).and_return('making it spin even faster')
            expect(DRCC).not_to receive(:find_grindstone)
            forge_instance.send(:spin_grindstone)
          end

          it 'sends the work command by noun after the id is refused' do
            forge_instance.instance_variable_set(:@command, 'push grindstone with #102091306')
            expect(DRC).to receive(:bput).with('push #102059140 with #102091306', any_args).ordered.and_return('I could not find what you were referring to')
            expect(DRC).to receive(:bput).with('push grindstone with #102091306', any_args).ordered.and_return('Roundtime')
            expect(forge_instance.send(:execute_work_command)).to eq('Roundtime')
          end
        end

        it 'reads the notice by noun when the game will not read it by id' do
          expect(DRCC).to receive(:private_forge_rental_minutes_left).with('#102059131').ordered.and_return(nil)
          expect(DRCC).to receive(:private_forge_rental_minutes_left).with('notice').ordered.and_return(30)
          forge_instance.send(:check_rental_status)
        end

        it 'renews by noun when the game finds no notice by id' do
          allow(Flags).to receive(:reset)
          expect(DRCC).to receive(:renew_private_forge_rental).with('#102059131').ordered.and_return(:no_notice)
          expect(DRCC).to receive(:renew_private_forge_rental).with('notice').ordered.and_return(:renewed)
          expect(Lich::Messaging).to receive(:msg).with('plain', 'Forge: RENTAL RENEWED')
          allow(Lich::Messaging).to receive(:msg).with('bold', anything)
          forge_instance.send(:renew_forge_rental)
        end

        it 'reads the notice by noun where the room lists none' do
          $room_loot = []
          expect(DRCC).to receive(:private_forge_rental_minutes_left).with('notice').and_return(nil)
          forge_instance.send(:check_rental_status)
        end
      end

      # 2026-12-22 player log: forge sent `touch my pugilist armguard` while
      # the worn list showed <a exist="99627778" noun="armguard">pugilist's
      # armguard of layered black steel plates</a>.
      describe 'the cube by its worn id' do
        def worn(name, noun, id)
          OpenStruct.new(name: name, noun: noun, id: id)
        end

        let(:armguard) { worn("pugilist's armguard of layered black steel plates", 'armguard', '99627778') }

        before do
          forge_instance.instance_variable_set(:@cube, 'pugilist armguard')
          $worn_items = [worn('duffel bag', 'bag', '99628034'), armguard]
        end

        it 'touches the worn cube by id, the setting words starting words of its name' do
          expect(DRC).to receive(:bput).with('touch #99627778', any_args)
          forge_instance.send(:touch_cube)
        end

        it 'touches "my <setting>" when nothing worn matches' do
          $worn_items = [worn('duffel bag', 'bag', '99628034')]
          expect(DRC).to receive(:bput).with('touch my pugilist armguard', any_args)
          forge_instance.send(:touch_cube)
        end

        it 'touches "my <setting>" when two worn items match' do
          $worn_items << worn("pugilist's armguard of riveted bronze", 'armguard', '5')
          expect(forge_instance.send(:cube_ref)).to eq('my pugilist armguard')
        end

        it 'touches "my <setting>" before the worn list has come' do
          $worn_items = nil
          expect(forge_instance.send(:cube_ref)).to eq('my pugilist armguard')
        end

        it 'does not take a worn item whose noun is another' do
          $worn_items = [worn("pugilist's gloves", 'gloves', '6')]
          expect(forge_instance.send(:cube_ref)).to eq('my pugilist armguard')
        end

        it 'does not take an armguard whose name has no word the adjective starts' do
          $worn_items = [worn('bronze armguard', 'armguard', '7')]
          expect(forge_instance.send(:cube_ref)).to eq('my pugilist armguard')
        end

        it 'takes a one-word setting by its noun alone' do
          forge_instance.instance_variable_set(:@cube, 'armguard')
          expect(forge_instance.send(:cube_ref)).to eq('#99627778')
        end
      end

      it 'tempers by id from the first put to the turns' do
        $left_hand = 'agonite ring hauberk'
        $hand_ids['agonite ring hauberk'] = '102091306'
        forge_instance.instance_variable_set(:@recipe_name, 'temper')
        allow(DRCI).to receive(:in_left_hand?).and_return(true)
        forge_instance.send(:set_defaults)
        expect(forge_instance.instance_variable_get(:@command)).to eq('put #102091306 on the forge')

        $left_hand = nil
        expect(forge_instance.send(:home_command)).to eq('turn #102091306 on forge with my tongs')
      end
    end
  end

  # load_settings resolves the crafting town and the private-forge settings
  # through DRCC (lich-5 #1560), the same rules smith and makesteel use.
  describe '#load_settings private-forge settings' do
    let(:forge_instance) { Forge.allocate }
    let(:settings) do
      OpenStruct.new(hometown: 'Crossing', force_crafting_town: 'Shard', forging_tools: ['forging hammer'])
    end
    let(:args) { OpenStruct.new(recipe_name: 'short sword') }

    before do
      $test_settings = settings
      $test_data[:crafting] = { 'blacksmithing' => { 'Shard' => { 'private_forge' => 51_058 } } }
      allow(DRCC).to receive(:crafting_hometown).with(settings).and_return('Shard')
      allow(DRCC).to receive(:use_private_forge?).with(settings).and_return(true)
      allow(DRCC).to receive(:private_forge_cost).with(settings).and_return(7_500)
    end

    it 'takes the town, the private-forge toggle and its cost from DRCC' do
      forge_instance.send(:load_settings, args)

      expect(forge_instance.instance_variable_get(:@hometown)).to eq('Shard')
      expect(forge_instance.instance_variable_get(:@use_private_forge)).to be true
      expect(forge_instance.instance_variable_get(:@private_forge_cost)).to eq(7_500)
    end

    it "reads the town's blacksmithing data for the town DRCC picks" do
      forge_instance.send(:load_settings, args)

      expect(forge_instance.instance_variable_get(:@info)).to eq({ 'private_forge' => 51_058 })
    end
  end

  # 2026-12-22 player log: forge and smith ran in the Crossing private forge
  # for a Shard-hometown character, and every errand went to Shard.
  describe "'here' uses the town the character is in" do
    let(:forge_instance) { Forge.allocate }

    before do
      $test_data[:crafting] = { 'blacksmithing' => { 'Shard' => {}, 'Crossing' => {}, 'Riverhaven' => {} } }
      allow(Lich::Messaging).to receive(:msg)
    end

    {
      '[Crossing Forging Society, A Private Forge]' => 'Crossing',
      '[The Crossing, Trothfang Street]'            => 'Crossing',
      '[Shard Forging Society, Supply Stand]'       => 'Shard',
      '[Segoltha River, Midstream]'                 => nil
    }.each do |title, town|
      it "reads #{town.inspect} from #{title.inspect}" do
        XMLData.room_title = title
        expect(forge_instance.send(:current_crafting_town)).to eq(town)
      end
    end

    it 'falls back to the crafting hometown, saying so, when the room names no town' do
      XMLData.room_title = '[Segoltha River, Midstream]'
      settings = OpenStruct.new
      allow(DRCC).to receive(:crafting_hometown).with(settings).and_return('Shard')
      expect(Lich::Messaging).to receive(:msg).with('plain', "Forge: Can't tell which town this room is in; using Shard.")
      expect(forge_instance.send(:town_here, settings)).to eq('Shard')
    end

    # Titles that name no town (map titles); the room id decides, from the
    # real base-crafting tables.
    context 'when the title names no town' do
      let(:crafting) { YAML.unsafe_load_file(File.expand_path('../data/base-crafting.yaml', __dir__)) }

      before { $test_data[:crafting] = crafting }

      {
        [52505, '']                                      => 'Volcano',
        [52506, '']                                      => "Shadow's Reach",
        [19252, '[Lava Forge, Forge]']                   => 'Volcano',
        [19255, '[Smelting and Grinding Area]']          => 'Volcano',
        [16406, '[Reach Forge, Eastern Smithy]']         => "Shadow's Reach",
        [16410, '[Reach Forge, Eastern Foundry]']        => "Shadow's Reach",
        [10759, '[Forging Society, Forge]']              => 'Ratha',
        [10762, '[Forging Society, Grinding Room]']      => 'Ratha',
        [8888, '[Hibarnhvidar Forging Society, Smithy]'] => 'Hibarnhvidar'
      }.each do |(room, title), town|
        it "gives #{town} in room #{room} #{title.inspect}" do
          XMLData.room_title = title
          allow(Room).to receive(:current).and_return(OpenStruct.new(id: room))
          expect(forge_instance.send(:current_crafting_town)).to eq(town)
        end
      end

      it 'gives the first town in the data when two list the same rooms (Leth Deriel copies Crossing)' do
        XMLData.room_title = '[Somewhere]'
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16936))
        expect(forge_instance.send(:current_crafting_town)).to eq('Crossing')
      end

      it 'gives nil for a room no town lists, or an unknown room' do
        XMLData.room_title = '[Segoltha River, Midstream]'
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 1))
        expect(forge_instance.send(:current_crafting_town)).to be_nil
        allow(Room).to receive(:current).and_return(nil)
        expect(forge_instance.send(:current_crafting_town)).to be_nil
      end

      it 'still takes the town the title names first' do
        XMLData.room_title = '[Shard Forging Society, Forge]'
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 52505))
        expect(forge_instance.send(:current_crafting_town)).to eq('Shard')
      end
    end

    it 'uses the town here for the crafting data with here, the hometown without' do
      XMLData.room_title = '[Crossing Forging Society, A Private Forge]'
      settings = OpenStruct.new(forging_tools: ['forging hammer'])
      allow(forge_instance).to receive(:get_settings).and_return(settings)
      allow(DRCC).to receive(:crafting_hometown).and_return('Shard')
      allow(DRCC).to receive(:use_private_forge?).and_return(false)
      allow(DRCC).to receive(:private_forge_cost).and_return(0)

      forge_instance.send(:load_settings, OpenStruct.new(here: 'here', noun: 'mallet'))
      expect(forge_instance.instance_variable_get(:@hometown)).to eq('Crossing')

      forge_instance.send(:load_settings, OpenStruct.new(noun: 'mallet'))
      expect(forge_instance.instance_variable_get(:@hometown)).to eq('Shard')
    end
  end

  # lich-5 tests every Flags matcher against every raw (XML) game line, other
  # players' speech, whispers and ESP included, and these flags are never reset
  # during a craft. Lines are fed through the matchers the way
  # DRParser.check_events does.
  describe 'Flags matchers (game lines only)' do
    let(:forge_instance) { Forge.allocate }
    let(:flag_keys) { %w[forge-assembly work-done ingot-restow forge-rental-warning] }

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

    # Player-written line shapes, plain (stripped) and raw XML.
    def player_shapes(text)
      [
        %([General][Mallory] "#{text}"),
        %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        %(Mallory says, "#{text}"),
        %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        %(Mallory whispers, "#{text}"),
        %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{text}"<popStream/>)
      ]
    end

    before do
      forge_instance.instance_variable_set(:@debug, false)
      forge_instance.instance_variable_set(:@bag, 'backpack')
      forge_instance.instance_variable_set(:@forging_belt, nil)
      forge_instance.instance_variable_set(:@item, 'sword')
      forge_instance.instance_variable_set(:@hammer, 'forging hammer')
      forge_instance.instance_variable_set(:@home_tool, 'forging hammer')
      forge_instance.instance_variable_set(:@home_action, :pound)
      forge_instance.instance_variable_set(:@adjustable_tongs, false)
      forge_instance.instance_variable_set(:@bag_items, [])
      forge_instance.instance_variable_set(:@stamp, false)
      forge_instance.instance_variable_set(:@finish, 'trash')
      forge_instance.send(:setup_flags)
    end

    after { flag_keys.each { |key| Flags.delete(key) } }

    describe 'work-done' do
      let(:real_lines) do
        [
          'Applying the final touches, you complete working on a steel sword.',
          '<pushBold/>Applying the final touches, you complete working on a steel sword.',
          'The steel sword was successfully balanced.',
          'The steel sword glows from the successful tempering process.',
          'The steel sword shows a slightly reduced weight.',
          'The steel shield shows improved protection.'
        ]
      end
      let(:messages) do
        ['Applying the final touches, you complete working on a steel sword.', 'The steel sword was successfully balanced.',
         'from the successful tempering process', 'shows a slightly reduced weight', 'shows improved protection']
      end

      # Runs the Roundtime branch; returns the items disposed (finish=trash)
      # if it finished the craft, nil if it kept working.
      def finish_after_roundtime
        disposed = []
        allow(forge_instance).to receive(:waitrt?)
        allow(forge_instance).to receive(:swap_tool)
        allow(forge_instance).to receive(:magic_cleanup)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:get_adjust_tongs?)
        allow(DRCI).to receive(:dispose_trash) { |item| disposed << item }
        $right_hand = 'forging hammer'
        forge_instance.send(:handle_roundtime)
        expect(disposed).to be_empty
        nil
      rescue SystemExit
        disposed
      end

      it 'finishes the item on each real completion line' do
        real_lines.each do |line|
          Flags.reset('work-done')
          deliver(line)
          expect(finish_after_roundtime).to eq(['sword']), "expected finish on: #{line}"
        end
      end

      it 'keeps working when the completion text is in speech, whispers or ESP' do
        messages.flat_map { |m| player_shapes(m) }.each do |line|
          Flags.reset('work-done')
          deliver(line)
          expect(Flags['work-done']).to be(false), "flag set by: #{line}"
          expect(finish_after_roundtime).to be_nil
        end
      end
    end

    describe 'forge-assembly' do
      let(:real_parts) do
        {
          'You need another finished steel shield handle to continue crafting the sword.' => 'handle',
          'You need another finished wooden hilt to continue crafting the sword.'         => 'hilt',
          'You need another finished long leather cord to continue crafting the sword.'   => 'long cord',
          'You need another finished small cloth padding to continue crafting the sword.' => 'small padding',
          'You need another finished short wooden pole to continue crafting the sword.'   => 'short pole',
          'The sword appears ready to be reinforced with some leather strips.'            => 'leather strips'
        }
      end

      def assembled_part
        part = nil
        $right_hand = nil
        allow(DRCC).to receive(:get_crafting_item) { |name, *| part = name }
        allow(DRC).to receive(:bput).and_return('affix it securely in place')
        forge_instance.send(:assemble_part)
        part
      end

      it 'fetches the same part as before for each real assembly line' do
        real_parts.each do |line, part|
          Flags.reset('forge-assembly')
          deliver(line)
          expect(assembled_part).to eq(part), "wrong part for: #{line}"
        end
      end

      it 'does not assemble when the assembly text is in speech, whispers or ESP' do
        real_parts.keys.flat_map { |line| player_shapes(line) }.each do |line|
          Flags.reset('forge-assembly')
          deliver(line)
          expect(Flags['forge-assembly']).to be(false), "flag set by: #{line}"
          expect(assembled_part).to be_nil
        end
      end
    end

    describe 'ingot-restow and forge-rental-warning' do
      let(:restow_line) { "You realize the sword will not require as much metal as you have, and so you split the ingot and leave the portion you won't be using in your pack." }
      # The game's warning (angua DR log 2026-11-02) is the sentry's speech,
      # which has a quote before the text, then this bracketed line.
      let(:rental_line) { '[You have less than 10 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]' }
      let(:sentry_line) { 'The sentry peeks in and gruffly announces, "Your rental time is almost up.  If you want to stay longer, you gotta pay up again."' }

      it 'sets both flags from the real lines with the same capture' do
        ["<pushBold/>#{restow_line}", restow_line].each do |line|
          Flags.reset('ingot-restow')
          deliver(line)
          expect(Flags['ingot-restow'][1]).to eq('pack')
        end
        deliver(rental_line)
        expect(Flags['forge-rental-warning']).to be_truthy
      end

      # The split portion goes to the stow container, and DR puts the stow
      # container's feed in front of the first line of a reply that changes
      # it, on the same raw line. This prefix is verbatim from
      # DR-Quilsilgas/2026/09/2026-09-27_09-06-21.xml:17015 (before "You put
      # your ring in your scribe's pack."). Both the old /^You realize/ and
      # the /^(?:<[^>]+>)*You realize/ pattern missed such a line, so forge
      # never moved the portion and taskmaster left one ingot per task.
      let(:stow_feed) do
        %(<clearContainer id="stow"/><inv id='stow'>In the pack:</inv><inv id='stow'> an ornate niello ring</inv><inv id='stow'> an enormous slate Albreda lollipop covered in iridescent sugar crystals</inv><inv id='stow'> a large jade bowl painted with lilac blossoms</inv><inv id='stow'> some powdery blue jaguar-pelt ice skates with watered steel blades</inv><inv id='stow'> a bronze rapier</inv>)
      end

      it 'sets ingot-restow from the split line behind the stow feed, with the same capture' do
        ["#{stow_feed}#{restow_line}", "<pushBold/>#{stow_feed}#{restow_line}", "#{stow_feed}#{restow_line}\r\n"].each do |line|
          Flags.reset('ingot-restow')
          deliver(line)
          expect(Flags['ingot-restow']).to be_truthy, "no match: #{line}"
          expect(Flags['ingot-restow'][1]).to eq('pack')
        end
      end

      it 'does not take text between two inv elements for part of the feed' do
        deliver(%(<inv id='stow'>x</inv>Mallory says, "<inv id='stow'>y</inv>#{restow_line}))
        expect(Flags['ingot-restow']).to be(false)
      end

      # The Saga stream's stow feed (lich-5 spec/fixtures/streams/
      # dr_saga_login.xml) links each item: <inv id='stow'> a <a exist="198537323"
      # noun="dagesse">kertig dagesse ...</a></inv>. Flags see it after
      # DRParser.match_line has stripped the <a> tags, as below; the pattern
      # relies on that strip.
      it 'sets ingot-restow behind a Saga stow feed once its links are stripped' do
        saga_feed = %(<clearContainer id="stow"/><inv id='stow'>In the pack:</inv><inv id='stow'> a kertig dagesse fitted with a pattern welded hilt guard</inv><inv id='stow'> a spiderweb jasper</inv><inv id='stow'> some blunt-tipped bolts with black chevrons</inv>)
        deliver("#{saga_feed}#{restow_line}")
        expect(Flags['ingot-restow'][1]).to eq('pack')
      end

      it "captures a stow container's whole name, and nothing after the period" do
        deliver(restow_line.sub('your pack.', "your traveler's pack.  Following solid heating in the forge, you fold the metal."))
        expect(Flags['ingot-restow'][1]).to eq("traveler's pack")
      end

      it 'ignores the split text in speech even with the stow feed in front' do
        player_shapes(restow_line).each do |line|
          deliver("#{stow_feed}#{line}")
          expect(Flags['ingot-restow']).to be(false), "flag set by: #{line}"
        end
      end

      it 'sets the rental warning from the two game lines, with leading XML tags' do
        deliver("<pushBold/>#{sentry_line}\r\n<pushBold/>#{rental_line}")
        expect(Flags['forge-rental-warning']).to be_truthy
      end

      it 'ignores both lines in speech, whispers or ESP' do
        (player_shapes(restow_line) + player_shapes(rental_line) + player_shapes('Your rental time is almost up.')).each { |line| deliver(line) }
        expect(Flags['ingot-restow']).to be(false)
        expect(Flags['forge-rental-warning']).to be(false)
      end
    end
  end
end
