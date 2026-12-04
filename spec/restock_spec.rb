# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

$ORDINALS = %w[first second third fourth fifth sixth seventh eighth ninth tenth].freeze

load_lic_class('restock.lic', 'Restock')

RSpec.describe Restock do
  # Build a Restock instance without calling initialize (avoids game I/O).
  def build_instance(**overrides)
    instance = Restock.allocate
    defaults = {
      debug: false,
      settings: OpenStruct.new(hometown: 'Crossing'),
      restock: {},
      hometown: 'Crossing',
      runestone_storage: 'backpack',
      keep_copper: 300
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  # Build a restock item hash with sensible defaults.
  def make_item(overrides = {})
    {
      'name'      => 'arrow',
      'quantity'  => 30,
      'size'      => 10,
      'price'     => 100,
      'stackable' => false,
      'room'      => 1234
    }.merge(overrides)
  end

  # ===========================================================================
  # #start_restock -- duplicate purchase bug regression test
  # ===========================================================================
  describe '#start_restock' do
    context 'with items from multiple custom hometowns' do
      it 'restocks each hometown group exactly once' do
        crossing_item = make_item('hometown' => 'Crossing', 'name' => 'arrow')
        shard_item = make_item('hometown' => 'Shard', 'name' => 'bolt')
        instance = build_instance(
          settings: OpenStruct.new(hometown: 'Riverhaven'),
          hometown: 'Riverhaven'
        )

        allow(instance).to receive(:parse_restockable_items).and_return([crossing_item, shard_item])

        call_log = []
        allow(instance).to receive(:restock_items) do |items, town|
          call_log << { town: town, items: items.map { |i| i['name'] } }
        end

        instance.send(:start_restock)

        # Default hometown gets the non-custom items (empty in this case)
        default_calls = call_log.select { |c| c[:town] == 'Riverhaven' }
        expect(default_calls.length).to eq(1)
        expect(default_calls.first[:items]).to be_empty

        # Each custom hometown called exactly once -- not duplicated
        crossing_calls = call_log.select { |c| c[:town] == 'Crossing' }
        expect(crossing_calls.length).to eq(1)
        expect(crossing_calls.first[:items]).to eq(['arrow'])

        shard_calls = call_log.select { |c| c[:town] == 'Shard' }
        expect(shard_calls.length).to eq(1)
        expect(shard_calls.first[:items]).to eq(['bolt'])
      end
    end

    context 'with no custom hometown items' do
      it 'only restocks the default hometown' do
        item = make_item
        instance = build_instance(
          settings: OpenStruct.new(hometown: 'Crossing')
        )

        allow(instance).to receive(:parse_restockable_items).and_return([item])

        call_log = []
        allow(instance).to receive(:restock_items) do |items, town|
          call_log << { town: town, count: items.length }
        end

        instance.send(:start_restock)

        expect(call_log.length).to eq(1)
        expect(call_log.first[:town]).to eq('Crossing')
        expect(call_log.first[:count]).to eq(1)
      end
    end

    context 'with fang_cove_override_town set' do
      it 'gets and banks the coins in the override town, where it buys' do
        $test_settings = OpenStruct.new(
          hometown: 'Fang Cove', fang_cove_override_town: 'Crossing',
          restock: { 'arrow' => { 'quantity' => 30 } },
          sell_loot_money_on_hand: '3 silver', storage_containers: []
        )
        $test_data.consumables = { 'Crossing' => { 'arrow' => make_item('room' => 8263) } }
        $parse_args_model = true
        $script_vars = ['']
        instance = Restock.allocate
        allow(instance).to receive(:count_nonstackable_item).and_return(0)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)

        instance.send(:initialize)

        expect(instance).to have_received(:purchase_item).with(hash_including('room' => 8263), 'Crossing').exactly(3).times
        expect(DRCM).to have_received(:ensure_copper_on_hand).with(anything, $test_settings, 'Crossing')
        expect(DRCM).to have_received(:deposit_coins).with(anything, $test_settings, 'Crossing')
      end
    end
  end

  # ===========================================================================
  # #restock_items -- min_quantity, coin calc, buy quantity
  # ===========================================================================
  describe '#restock_items' do
    context 'min_quantity threshold' do
      it 'skips item when remaining is at or above min_quantity' do
        item = make_item('min_quantity' => 10, 'quantity' => 30)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(15)
        allow(DRCT).to receive(:buy_item)

        instance.send(:restock_items, [item], 'Crossing')

        # items_to_restock is empty so method returns early -- no purchase attempted
        expect(DRCT).not_to have_received(:buy_item)
      end

      it 'restocks when remaining drops below min_quantity' do
        item = make_item('min_quantity' => 10, 'quantity' => 30)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(5)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        instance.send(:restock_items, [item], 'Crossing')

        # (30 - 5) / 10 = 2.5, ceil = 3
        expect(instance).to have_received(:purchase_item).exactly(3).times
      end

      it 'uses regular quantity check when min_quantity is not set' do
        item = make_item('quantity' => 30)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(20)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        instance.send(:restock_items, [item], 'Crossing')

        # (30 - 20) / 10 = 1
        expect(instance).to have_received(:purchase_item).once
      end
    end

    context 'coin calculation' do
      it 'calculates bribe padding based on items needing restock, not total item list' do
        needed_item = make_item('name' => 'arrow', 'quantity' => 10, 'price' => 100, 'size' => 10)
        stocked_item = make_item('name' => 'bolt', 'quantity' => 10, 'price' => 200, 'size' => 10)
        instance = build_instance

        call_count = 0
        allow(instance).to receive(:count_nonstackable_item) do
          call_count += 1
          call_count == 1 ? 0 : 10 # first item needs restock, second doesn't
        end

        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        # 1 item needs restock: price(100) + bribe(2502 * 1) = 2602
        expected_coin = 100 + (2502 * 1)
        expect(DRCM).to receive(:ensure_copper_on_hand).with(expected_coin, anything, 'Crossing')

        instance.send(:restock_items, [needed_item, stocked_item], 'Crossing')
      end
    end

    context 'buy quantity calculation' do
      it 'rounds up when size does not divide evenly into quantity needed' do
        item = make_item('quantity' => 25, 'size' => 10, 'price' => 50)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(0)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        instance.send(:restock_items, [item], 'Crossing')

        # (25 - 0) / 10.0 = 2.5, ceil = 3
        expect(instance).to have_received(:purchase_item).exactly(3).times
      end

      it 'does not round up when size divides evenly' do
        item = make_item('quantity' => 30, 'size' => 10, 'price' => 50)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(0)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item).and_return(true)
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        instance.send(:restock_items, [item], 'Crossing')

        expect(instance).to have_received(:purchase_item).exactly(3).times
      end
    end

    context 'when a purchase fails' do
      it 'stops buying that item but still buys the next one' do
        failing = make_item('name' => 'wolf primer', 'quantity' => 3, 'size' => 1)
        working = make_item('name' => 'arrow', 'quantity' => 2, 'size' => 1)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(0)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)
        allow(instance).to receive(:purchase_item) { |item, _town| item['name'] == 'arrow' }
        allow(instance).to receive(:handle_encumbrance)
        allow(instance).to receive(:stow_item)

        instance.send(:restock_items, [failing, working], 'Shard')

        expect(instance).to have_received(:purchase_item).with(failing, 'Shard').once
        expect(instance).to have_received(:purchase_item).with(working, 'Shard').twice
        expect(instance).to have_received(:stow_item).twice
        expect(DRCM).to have_received(:deposit_coins)
      end
    end

    context 'when no items need restocking' do
      it 'returns early without withdrawing coin or purchasing' do
        item = make_item('quantity' => 10)
        instance = build_instance

        allow(instance).to receive(:count_nonstackable_item).and_return(10)
        allow(DRCI).to receive(:stow_hands)
        allow(DRCM).to receive(:ensure_copper_on_hand)
        allow(DRCM).to receive(:deposit_coins)

        instance.send(:restock_items, [item], 'Crossing')

        expect(DRCI).not_to have_received(:stow_hands)
        expect(DRCM).not_to have_received(:ensure_copper_on_hand)
        expect(DRCM).not_to have_received(:deposit_coins)
      end
    end
  end

  # ===========================================================================
  # #purchase_item -- clerk vs buy flow (foot gun fix)
  # ===========================================================================
  describe '#purchase_item' do
    it 'uses ask-for flow when item has a clerk' do
      item = make_item('clerk' => 'shopkeeper', 'room' => 5678)
      instance = build_instance

      allow(DRCT).to receive(:walk_to)
      allow(DRCT).to receive(:buy_item)

      expect(instance.send(:purchase_item, item, 'Crossing')).to be true

      expect(DRCT).to have_received(:walk_to).with(5678)
      expect(DRCT).not_to have_received(:buy_item)
    end

    it 'uses standard buy_item when item has no clerk' do
      item = make_item('room' => 5678)
      instance = build_instance

      allow(DRCT).to receive(:buy_item)
      allow(DRCT).to receive(:walk_to)

      expect(instance.send(:purchase_item, item, 'Crossing')).to be true

      expect(DRCT).to have_received(:buy_item).with(5678, 'arrow')
      expect(DRCT).not_to have_received(:walk_to)
    end
  end

  # ===========================================================================
  # #order_from_wandering_npc? -- find the NPC, then ORDER from it
  # Replies from Emeshest's 2026-12-04 log (theurgist, Shard):
  #   "You decide to purchase the primer and pay the black-robed theurgist 250 Dokoras."
  #   "You realize you don't have that much."
  # ===========================================================================
  describe '#order_from_wandering_npc?' do
    let(:item) do
      make_item('name' => 'wolf primer', 'wandering_npc' => 'theurgist', 'order_number' => 103, 'size' => 1, 'price' => 250)
    end
    let(:instance) { build_instance }
    let(:theurgist) { 'pale black-robed theurgist' }

    before do
      DRRoom.npcs = [theurgist]
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRC).to receive(:message)
    end

    after { DRRoom.npcs = [] }

    it 'is the purchase flow purchase_item uses for a wandering_npc item' do
      allow(instance).to receive(:order_from_wandering_npc?).and_return(false)
      allow(DRCT).to receive(:buy_item)

      expect(instance.send(:purchase_item, item, 'Shard')).to be false
      expect(instance).to have_received(:order_from_wandering_npc?).with(item, 'Shard')
      expect(DRCT).not_to have_received(:buy_item)
    end

    it 'runs find with the town and NPC, then orders the menu number' do
      allow(DRC).to receive(:bput)
        .and_return('You decide to purchase the primer and pay the black-robed theurgist 250 Dokoras.')

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be true
      expect(DRC).to have_received(:wait_for_script_to_complete).with('find', %w[shard theurgist])
      expect(DRC).to have_received(:bput).with('order 103 from theurgist', { 'no_resend' => true }, anything, anything)
    end

    it 'passes "boar" for Boar Clan, the form find accepts' do
      allow(DRC).to receive(:bput).and_return('You decide to purchase the primer')

      instance.send(:order_from_wandering_npc?, item, 'Boar Clan')

      expect(DRC).to have_received(:wait_for_script_to_complete).with('find', %w[boar theurgist])
    end

    it 'leaves the town out for a town find does not know' do
      allow(DRC).to receive(:bput).and_return('You decide to purchase the primer')

      instance.send(:order_from_wandering_npc?, item, 'Hibarnhvidar')

      expect(DRC).to have_received(:wait_for_script_to_complete).with('find', ['theurgist'])
    end

    it 'does not order when find did not put the NPC in the room' do
      DRRoom.npcs = ['Sentinel Janeros']
      allow(DRC).to receive(:bput)

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
      expect(DRC).not_to have_received(:bput)
    end

    it 'does not match a longer word that contains the NPC noun' do
      DRRoom.npcs = ['theurgists']
      allow(DRC).to receive(:bput)

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
      expect(DRC).not_to have_received(:bput)
    end

    it 'sends the paid ORDER with no_resend, so a type-ahead or wait line never buys twice' do
      allow(DRC).to receive(:bput).and_return('You decide to purchase the primer')

      instance.send(:order_from_wandering_npc?, item, 'Shard')

      expect(DRC).to have_received(:bput).with('order 103 from theurgist', { 'no_resend' => true }, anything, anything)
    end

    it "treats the monk's \"don't have enough\" reply as short of coin" do
      DRRoom.npcs = ['monk']
      monk_item = item.merge('wandering_npc' => 'monk', 'order_number' => 4)
      allow(DRC).to receive(:bput) do |_command, _options, *patterns|
        "You realize you don't have enough coins." if patterns.any? { |p| p.match?("You realize you don't have enough coins.") }
      end

      expect(instance.send(:order_from_wandering_npc?, monk_item, 'Boar Clan')).to be false
      expect(DRC).to have_received(:message).with(/Not enough coin/)
    end

    it 'returns false without retrying when short of coin' do
      allow(DRC).to receive(:bput).and_return("You realize you don't have that much.")

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
      expect(DRC).to have_received(:bput).once
    end

    it 'searches again when the order times out because the NPC walked off' do
      replies = ['', 'You decide to purchase the primer']
      allow(DRC).to receive(:bput) do
        reply = replies.shift
        DRRoom.npcs = [] if reply.empty? # walked away mid-order
        reply
      end
      allow(DRC).to receive(:wait_for_script_to_complete) { DRRoom.npcs = [theurgist] }

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be true
      expect(DRC).to have_received(:wait_for_script_to_complete).twice
      expect(DRC).to have_received(:bput).twice
    end

    it 'does not order again when the order times out with the NPC still present' do
      allow(DRC).to receive(:bput).and_return('')

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
      expect(DRC).to have_received(:bput).once
    end

    # A sale whose reply goes unmatched (late, or in other wording) still
    # hands the item over; it must not be bought again (OSXLich-Doug's Q1 on
    # lich-5#2537, same retry as here).
    context 'when the sale shows up only as a new item in hand' do
      it 'returns true without a second ORDER when the NPC walks off after an unmatched reply' do
        held = []
        allow(DRCI).to receive(:held_ids) { held.dup }
        allow(DRC).to receive(:bput) do
          held << '7766554'
          DRRoom.npcs = []
          'The theurgist hands you a parchment wolf primer.'
        end
        allow(DRC).to receive(:wait_for_script_to_complete) { DRRoom.npcs = [theurgist] }

        expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be true
        expect(DRC).to have_received(:bput).once
      end

      it 'returns true, not "No reply", when an unmatched reply hands the item over and the NPC stays' do
        held = []
        allow(DRCI).to receive(:held_ids) { held.dup }
        allow(DRC).to receive(:bput) do
          held << '7766554'
          'The theurgist hands you a parchment wolf primer.'
        end

        expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be true
        expect(DRC).not_to have_received(:message).with(/No reply/)
      end

      it 'returns true without a second ORDER when the item arrives during the second search' do
        held = []
        finds = 0
        allow(DRCI).to receive(:held_ids) { held.dup }
        allow(DRC).to receive(:bput) do
          DRRoom.npcs = []
          ''
        end
        allow(DRC).to receive(:wait_for_script_to_complete) do
          finds += 1
          held << '7766554' if finds == 2
          DRRoom.npcs = [theurgist]
        end

        expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be true
        expect(DRC).to have_received(:bput).once
      end

      it 'does not count an item already in hand before the ORDER' do
        allow(DRCI).to receive(:held_ids).and_return(['5550001'])
        allow(DRC).to receive(:bput) do
          DRRoom.npcs = []
          ''
        end
        allow(DRC).to receive(:wait_for_script_to_complete) { DRRoom.npcs = [theurgist] }

        expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
        expect(DRC).to have_received(:bput).twice
      end
    end

    it 'gives up after two searches when the NPC keeps walking off' do
      allow(DRC).to receive(:bput) do
        DRRoom.npcs = []
        ''
      end
      allow(DRC).to receive(:wait_for_script_to_complete) { DRRoom.npcs = [theurgist] }

      expect(instance.send(:order_from_wandering_npc?, item, 'Shard')).to be false
      expect(DRC).to have_received(:bput).twice
    end
  end

  # ===========================================================================
  # #handle_encumbrance -- picking a purchase up off the counter
  # ===========================================================================
  describe '#handle_encumbrance' do
    it 'gets the item from the counter when too encumbered to take it' do
      instance = build_instance
      allow(instance).to receive(:reget).with(3, 'Seeing that you are too encumbered')
                                        .and_return(['Seeing that you are too encumbered...'])
      allow(DRC).to receive(:bput)

      instance.send(:handle_encumbrance, make_item)

      expect(DRC).to have_received(:bput).with('get arrow from counter', 'You get a')
    end

    it 'does nothing when the item was handed over' do
      instance = build_instance
      allow(instance).to receive(:reget).with(3, 'Seeing that you are too encumbered').and_return(nil)
      allow(DRC).to receive(:bput)

      instance.send(:handle_encumbrance, make_item)

      expect(DRC).not_to have_received(:bput)
    end
  end

  # ===========================================================================
  # #stow_item -- container, runestone, and default stow
  # ===========================================================================
  describe '#stow_item' do
    it 'uses item container when specified' do
      item = make_item('container' => 'quiver')
      instance = build_instance

      allow(DRCI).to receive(:put_away_item?)

      instance.send(:stow_item, item)

      expect(DRCI).to have_received(:put_away_item?).with('arrow', 'quiver')
    end

    it 'uses runestone storage for runestones' do
      item = make_item('name' => 'runestone')
      instance = build_instance(runestone_storage: 'pouch')

      allow(DRCI).to receive(:put_away_item?)

      instance.send(:stow_item, item)

      expect(DRCI).to have_received(:put_away_item?).with('runestone', 'pouch')
    end

    it 'matches runestone case-insensitively' do
      item = make_item('name' => 'Runestone')
      instance = build_instance(runestone_storage: 'pouch')

      allow(DRCI).to receive(:put_away_item?)

      instance.send(:stow_item, item)

      expect(DRCI).to have_received(:put_away_item?).with('Runestone', 'pouch')
    end

    it 'falls back to stow_hands for other items' do
      item = make_item
      instance = build_instance

      allow(DRCI).to receive(:stow_hands)

      instance.send(:stow_item, item)

      expect(DRCI).to have_received(:stow_hands)
    end

    it 'prefers container over runestone storage when both apply' do
      item = make_item('name' => 'runestone', 'container' => 'satchel')
      instance = build_instance(runestone_storage: 'pouch')

      allow(DRCI).to receive(:put_away_item?)

      instance.send(:stow_item, item)

      # container takes priority
      expect(DRCI).to have_received(:put_away_item?).with('runestone', 'satchel')
    end
  end

  # ===========================================================================
  # #count_stackable_item -- empty ones
  # ===========================================================================
  describe '#count_stackable_item' do
    let(:item) { make_item('name' => 'jar', 'stackable' => true) }

    it 'skips an empty one and counts the stacks either side of it' do
      instance = build_instance
      replies = {
        'count my first jar'  => 'and see there are ten left.',
        'count my second jar' => 'The jar is empty.',
        'count my third jar'  => 'and see there are five left.'
      }
      calls = 0
      allow(DRC).to receive(:bput) do |command, *|
        calls += 1
        raise 'counted the same item forever' if calls > 10

        replies.fetch(command, 'I could not find what you were referring to.')
      end
      allow(DRC).to receive(:text2num) { |text| { 'ten' => 10, 'five' => 5 }.fetch(text) }
      allow(DRCI).to receive(:dispose_trash)

      expect(instance.send(:count_stackable_item, item)).to eq(15)
      expect(DRC).to have_received(:bput).with('count my second jar', any_args).once
      expect(DRCI).not_to have_received(:dispose_trash)
    end
  end

  # ===========================================================================
  # #count_nonstackable_item -- countable_name and container discovery
  # ===========================================================================
  describe '#count_nonstackable_item' do
    it 'uses countable_name when present' do
      item = make_item('name' => 'gold pouch', 'countable_name' => 'pouch', 'container' => 'backpack')
      instance = build_instance

      allow(DRCI).to receive(:count_items_in_container).and_return(3)

      result = instance.send(:count_nonstackable_item, item)

      expect(DRCI).to have_received(:count_items_in_container).with('pouch', 'backpack')
      expect(result).to eq(3)
    end

    it 'falls back to name when countable_name is not set' do
      item = make_item('name' => 'arrow', 'container' => 'quiver')
      instance = build_instance

      allow(DRCI).to receive(:count_items_in_container).and_return(5)

      result = instance.send(:count_nonstackable_item, item)

      expect(DRCI).to have_received(:count_items_in_container).with('arrow', 'quiver')
      expect(result).to eq(5)
    end

    it 'discovers container via tap when not specified' do
      item = { 'name' => 'arrow', 'quantity' => 30, 'stackable' => false }
      instance = build_instance

      allow(DRC).to receive(:bput)
        .with("tap my arrow", 'inside your (.*).', 'I could not find')
        .and_return('inside your quiver.')
      allow(DRCI).to receive(:count_items_in_container).and_return(10)

      result = instance.send(:count_nonstackable_item, item)

      expect(DRCI).to have_received(:count_items_in_container).with('arrow', 'quiver')
      expect(result).to eq(10)
    end

    it 'returns 0 when tap finds nothing' do
      item = { 'name' => 'arrow', 'quantity' => 30, 'stackable' => false }
      instance = build_instance

      allow(DRC).to receive(:bput)
        .with("tap my arrow", 'inside your (.*).', 'I could not find')
        .and_return('I could not find what you were referring to.')
      allow(DRCI).to receive(:count_items_in_container)

      result = instance.send(:count_nonstackable_item, item)

      expect(result).to eq(0)
      expect(DRCI).not_to have_received(:count_items_in_container)
    end
  end

  # ===========================================================================
  # #parse_restockable_items -- data merging and validation
  # ===========================================================================
  describe '#parse_restockable_items' do
    let(:consumables) do
      {
        'arrow' => {
          'name'      => 'arrow',
          'size'      => 10,
          'price'     => 100,
          'room'      => 1234,
          'stackable' => false,
          'quantity'  => 20
        }
      }
    end

    it 'merges base-consumables data for known items' do
      restock_config = { 'arrow' => { 'quantity' => 30 } }
      instance = build_instance(restock: restock_config, hometown: 'Crossing')

      $test_data = OpenStruct.new(consumables: { 'Crossing' => consumables })

      result = instance.send(:parse_restockable_items)

      expect(result.length).to eq(1)
      item = result.first
      # User's quantity overrides base-consumables
      expect(item['quantity']).to eq(30)
      # Base-consumables fills in missing fields
      expect(item['name']).to eq('arrow')
      expect(item['size']).to eq(10)
      expect(item['price']).to eq(100)
    end

    it 'preserves all user overrides over base-consumables defaults' do
      restock_config = { 'arrow' => { 'quantity' => 50, 'price' => 200 } }
      instance = build_instance(restock: restock_config, hometown: 'Crossing')

      $test_data = OpenStruct.new(consumables: { 'Crossing' => consumables })

      result = instance.send(:parse_restockable_items)
      item = result.first

      expect(item['quantity']).to eq(50)
      expect(item['price']).to eq(200)
    end

    it 'accepts fully custom items with all required fields' do
      restock_config = {
        'custom_thing' => {
          'name'      => 'widget',
          'size'      => 1,
          'room'      => 9999,
          'price'     => 50,
          'stackable' => false,
          'quantity'  => 5
        }
      }
      instance = build_instance(restock: restock_config, hometown: 'Crossing')

      $test_data = OpenStruct.new(consumables: { 'Crossing' => {} })

      result = instance.send(:parse_restockable_items)

      expect(result.length).to eq(1)
      expect(result.first['name']).to eq('widget')
    end

    it 'rejects custom items missing required fields' do
      restock_config = {
        'broken_thing' => { 'name' => 'widget' }
        # missing size, room, price, stackable, quantity
      }
      instance = build_instance(restock: restock_config, hometown: 'Crossing')

      $test_data = OpenStruct.new(consumables: { 'Crossing' => {} })

      result = instance.send(:parse_restockable_items)

      expect(result).to be_empty
    end

    it 'skips base-consumables lookup when item specifies custom hometown' do
      restock_config = {
        'arrow' => {
          'hometown'  => 'Shard',
          'name'      => 'arrow',
          'size'      => 10,
          'room'      => 5678,
          'price'     => 150,
          'stackable' => false,
          'quantity'  => 20
        }
      }
      instance = build_instance(restock: restock_config, hometown: 'Crossing')

      $test_data = OpenStruct.new(consumables: { 'Crossing' => consumables })

      result = instance.send(:parse_restockable_items)

      expect(result.length).to eq(1)
      # Should use the user's custom values, not base-consumables
      expect(result.first['price']).to eq(150)
      expect(result.first['room']).to eq(5678)
    end
  end

  # ===========================================================================
  # #initialize -- arguments as typed, parsed like lich-5's ArgParser
  # ===========================================================================
  describe '#initialize arguments' do
    # Runs initialize with the arguments as typed, without restocking.
    def start_with(*argv)
      $parse_args_model = true
      $script_vars = [argv.join(' '), *argv]
      $test_settings = OpenStruct.new(
        hometown: 'Crossing', restock: {}, sell_loot_money_on_hand: '3 silver', storage_containers: []
      )
      instance = Restock.allocate
      allow(instance).to receive(:start_restock)
      instance.send(:initialize)
      instance
    end

    it 'requests no keys when run bare' do
      instance = start_with
      expect(instance.instance_variable_get(:@requested_keys)).to eq([])
      expect(instance.instance_variable_get(:@debug)).to be false
    end

    it 'reads one key' do
      expect(start_with('wolf_primer').instance_variable_get(:@requested_keys)).to eq(['wolf_primer'])
    end

    it 'reads several keys, lowercased, with debug in any position' do
      instance = start_with('Arrow', 'debug', 'BOLT')
      expect(instance.instance_variable_get(:@requested_keys)).to eq(%w[arrow bolt])
      expect(instance.instance_variable_get(:@debug)).to eq('debug')
    end

    it 'treats a key that merely contains "debug" as a key, not the debug flag' do
      instance = start_with('debug_wand')
      expect(instance.instance_variable_get(:@requested_keys)).to eq(['debug_wand'])
      expect(instance.instance_variable_get(:@debug)).to be false
    end
  end

  # ===========================================================================
  # #select_requested_items -- ;restock <key> ...
  # ===========================================================================
  describe '#select_requested_items' do
    let(:restock_config) do
      {
        'arrow'       => { 'quantity' => 30 },
        'wolf_primer' => { 'quantity' => 1 },
        'Bolt'        => { 'quantity' => 20 }
      }
    end

    before { allow_any_instance_of(Restock).to receive(:echo) }

    it 'returns every item when no keys were named' do
      instance = build_instance(requested_keys: [])
      expect(instance.send(:select_requested_items, restock_config)).to eq(restock_config)
    end

    it 'returns every item when requested_keys was never set' do
      instance = build_instance
      expect(instance.send(:select_requested_items, restock_config)).to eq(restock_config)
    end

    it 'keeps only the named keys' do
      instance = build_instance(requested_keys: ['wolf_primer'])
      expect(instance.send(:select_requested_items, restock_config).keys).to eq(['wolf_primer'])
    end

    it 'matches keys case-insensitively (parse_args lowercases the first one)' do
      instance = build_instance(requested_keys: ['bolt'])
      expect(instance.send(:select_requested_items, restock_config).keys).to eq(['Bolt'])
    end

    it 'reports an unknown key and still restocks the known ones' do
      instance = build_instance(requested_keys: %w[arrow wolfprimer])
      allow(instance).to receive(:echo)

      result = instance.send(:select_requested_items, restock_config)

      expect(result.keys).to eq(['arrow'])
      expect(instance).to have_received(:echo).with(/No restock entry named 'wolfprimer'.*wolf_primer/)
    end

    it 'returns nothing when every named key is unknown' do
      instance = build_instance(requested_keys: ['nope'])
      allow(instance).to receive(:echo)
      expect(instance.send(:select_requested_items, restock_config)).to be_empty
    end

    it 'does not modify the restock settings' do
      instance = build_instance(requested_keys: ['arrow'])
      instance.send(:select_requested_items, restock_config)
      expect(restock_config.keys).to eq(%w[arrow wolf_primer Bolt])
    end

    it 'narrows parse_restockable_items to the named keys' do
      consumables = {
        'arrow' => { 'name' => 'arrow', 'size' => 10, 'price' => 100, 'room' => 1234, 'stackable' => false, 'quantity' => 20 },
        'bolt'  => { 'name' => 'bolt', 'size' => 10, 'price' => 100, 'room' => 1234, 'stackable' => false, 'quantity' => 20 }
      }
      config = { 'arrow' => { 'quantity' => 30 }, 'bolt' => { 'quantity' => 30 } }
      instance = build_instance(restock: config, requested_keys: ['bolt'])
      $test_data = OpenStruct.new(consumables: { 'Crossing' => consumables })

      expect(instance.send(:parse_restockable_items).map { |i| i['name'] }).to eq(['bolt'])
    end
  end

  # ===========================================================================
  # #valid_item_data? -- required field validation
  # ===========================================================================
  describe '#valid_item_data?' do
    it 'returns true when all required fields are present' do
      instance = build_instance
      expect(instance.send(:valid_item_data?, make_item)).to be true
    end

    %w[name size room price stackable quantity].each do |field|
      it "returns false when '#{field}' is missing" do
        item = make_item
        item.delete(field)
        instance = build_instance
        expect(instance.send(:valid_item_data?, item)).to be false
      end
    end

    context 'with a wandering_npc' do
      def wandering_item
        item = make_item('wandering_npc' => 'theurgist', 'order_number' => 103)
        item.delete('room')
        item
      end

      it 'returns true without a room' do
        instance = build_instance
        expect(instance.send(:valid_item_data?, wandering_item)).to be true
      end

      it 'returns false without an order_number' do
        item = wandering_item
        item.delete('order_number')
        instance = build_instance
        expect(instance.send(:valid_item_data?, item)).to be false
      end
    end
  end
end
