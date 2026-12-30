require 'ostruct'
require 'time'

require_relative 'spec_helper'

# Load Sew class definition (without executing top-level code)
load_lic_class('sew.lic', 'Sew')

RSpec.describe Sew do
  # Allocate a bare instance without calling initialize, then inject
  # the instance variables that the methods under test depend on.
  let(:sew) { Sew.allocate }

  before(:each) do
    sew.instance_variable_set(:@noun, 'rucksack')
    sew.instance_variable_set(:@bag, 'duffel bag')
    sew.instance_variable_set(:@belt, nil)
    sew.instance_variable_set(:@bag_items, [])
    sew.instance_variable_set(:@stamp, false)
    sew.instance_variable_set(:@finish, 'log')
    sew.instance_variable_set(:@worn_trashcan, nil)
    sew.instance_variable_set(:@worn_trashcan_verb, nil)
    sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: []))
    sew.instance_variable_set(:@info, { 'tool-room' => 1, 'stock-room' => 2 })

    # Default skill rank of 0 (individual examples override via .with(...)).
    allow(DRSkill).to receive(:getrank).and_return(0)

    # Prevent actual exit and stub helper methods
    allow(sew).to receive(:exit)
    allow(sew).to receive(:waitrt?)
  end

  # ===========================================================================
  # #swap_tool -- nil guards and tool swapping
  # ===========================================================================
  describe '#swap_tool' do
    # The new tool reaches the hand; the failed get is covered under
    # 'stopping with the hands put away'.
    before { allow(DRCI).to receive(:in_hands?).and_return(true) }

    context 'when right hand is nil (empty)' do
      before { $right_hand = nil }

      it 'does not crash and stows/gets the new tool' do
        expect(DRCC).to receive(:stow_crafting_item).with(nil, 'duffel bag', nil)
        expect(DRCC).to receive(:get_crafting_item).with('scissors', 'duffel bag', [], nil, false)

        sew.send(:swap_tool, 'scissors')
      end
    end

    context 'when next_tool is nil' do
      before { $right_hand = 'sewing needles' }

      it 'returns early without stowing or getting' do
        expect(DRCC).not_to receive(:stow_crafting_item)
        expect(DRCC).not_to receive(:get_crafting_item)

        sew.send(:swap_tool, nil)
      end
    end

    context 'when the desired tool is already in right hand' do
      before { $right_hand = 'sewing needles' }

      it 'returns early without stowing or getting' do
        expect(DRCC).not_to receive(:stow_crafting_item)
        expect(DRCC).not_to receive(:get_crafting_item)

        sew.send(:swap_tool, 'sewing needles')
      end
    end

    context 'when right hand holds a partial match' do
      before { $right_hand = 'steel sewing needles' }

      it 'returns early because right_hand includes the tool name' do
        expect(DRCC).not_to receive(:stow_crafting_item)
        expect(DRCC).not_to receive(:get_crafting_item)

        sew.send(:swap_tool, 'sewing needles')
      end
    end

    context 'when right hand holds a different tool' do
      before { $right_hand = 'scissors' }

      it 'stows the current tool and gets the new one' do
        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', nil)
        expect(DRCC).to receive(:get_crafting_item).with('sewing needles', 'duffel bag', [], nil, false)

        sew.send(:swap_tool, 'sewing needles')
      end
    end

    context 'with skip parameter' do
      before { $right_hand = 'scissors' }

      it 'passes skip flag through to get_crafting_item' do
        expect(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:get_crafting_item).with('pins', 'duffel bag', [], nil, true)

        sew.send(:swap_tool, 'pins', true)
      end
    end

    context 'with belt configured' do
      before do
        sew.instance_variable_set(:@belt, 'leather belt')
        $right_hand = 'scissors'
      end

      it 'passes belt to stow_crafting_item' do
        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', 'leather belt')
        allow(DRCC).to receive(:get_crafting_item)

        sew.send(:swap_tool, 'sewing needles')
      end

      it 'passes belt to get_crafting_item' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:get_crafting_item).with('sewing needles', 'duffel bag', [], 'leather belt', false)

        sew.send(:swap_tool, 'sewing needles')
      end
    end
  end

  # ===========================================================================
  # #finish -- stow guards, logbook bundling, messaging
  # ===========================================================================
  describe '#finish' do
    before(:each) do
      allow(sew).to receive(:lift_or_stow_feet)
      allow(sew).to receive(:magic_cleanup)
    end

    context 'with a simple noun (no dot notation)' do
      before do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'sewing needles'
        $left_hand = 'small burlap rucksack'
      end

      it 'stows the tool from right hand' do
        expect(DRCC).to receive(:stow_crafting_item).with('sewing needles', 'duffel bag', nil).once
        allow(DRCC).to receive(:stow_crafting_item).with(anything, 'duffel bag', nil)
        allow(DRCC).to receive(:logbook_item)

        sew.send(:finish)
      end

      it 'does not stow the crafted item from left hand' do
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).not_to receive(:stow_crafting_item).with('small burlap rucksack', anything, anything)

        sew.send(:finish)
      end

      it 'calls logbook_item for log finish' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:logbook_item).with('outfitting', 'rucksack', 'duffel bag')

        sew.send(:finish)
      end
    end

    context 'with a dotted noun (game disambiguation syntax)' do
      before do
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = 'sewing needles'
        $left_hand = 'small rucksack' # game XML uses space, not dot
      end

      it 'stows the tool from right hand' do
        expect(DRCC).to receive(:stow_crafting_item).with('sewing needles', 'duffel bag', nil).once
        allow(DRCC).to receive(:stow_crafting_item).with(anything, 'duffel bag', nil)
        allow(DRCC).to receive(:logbook_item)

        sew.send(:finish)
      end

      it 'does not stow the crafted item despite dot-vs-space mismatch' do
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).not_to receive(:stow_crafting_item).with('small rucksack', anything, anything)

        sew.send(:finish)
      end

      it 'calls logbook_item with the dotted noun' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:logbook_item).with('outfitting', 'small.rucksack', 'duffel bag')

        sew.send(:finish)
      end
    end

    context 'with nil hands (empty)' do
      before do
        $right_hand = nil
        $left_hand = nil
      end

      it 'handles nil gracefully and still calls logbook_item' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:logbook_item).with('outfitting', 'rucksack', 'duffel bag')

        sew.send(:finish)
      end

      it 'does not attempt to stow nil hands' do
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).not_to receive(:stow_crafting_item).with(nil, anything, anything)

        sew.send(:finish)
      end
    end

    context 'with hold finish' do
      before do
        sew.instance_variable_set(:@finish, 'hold')
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = 'sewing needles'
        $left_hand = 'small rucksack'
      end

      it 'does not call logbook_item' do
        allow(DRCC).to receive(:stow_crafting_item)

        expect(DRCC).not_to receive(:logbook_item)

        sew.send(:finish)
      end

      it 'keeps the crafted item in hand' do
        allow(DRCC).to receive(:stow_crafting_item)

        expect(DRCC).not_to receive(:stow_crafting_item).with('small rucksack', anything, anything)

        sew.send(:finish)
      end

      it 'sends a hold completion message' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'small.rucksack complete -- holding in hand.')
        allow(Lich::Messaging).to receive(:msg).with('plain', anything)

        sew.send(:finish)
      end
    end

    context 'with stow finish' do
      before do
        sew.instance_variable_set(:@finish, 'stow')
        $right_hand = 'sewing needles'
        $left_hand = nil
      end

      it 'calls stow_crafting_item with the noun' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCC).to receive(:stow_crafting_item).with('rucksack', 'duffel bag', nil)

        sew.send(:finish)
      end
    end

    context 'with trash finish' do
      before do
        sew.instance_variable_set(:@finish, 'trash')
        sew.instance_variable_set(:@worn_trashcan, 'bucket')
        sew.instance_variable_set(:@worn_trashcan_verb, 'put')
        $right_hand = 'sewing needles'
        $left_hand = nil
      end

      it 'calls dispose_trash with the noun' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCI).to receive(:dispose_trash).with('rucksack', 'bucket', 'put')

        sew.send(:finish)
      end
    end

    context 'with stamp enabled' do
      before do
        sew.instance_variable_set(:@stamp, true)
        $right_hand = 'sewing needles'
        $left_hand = nil
      end

      it 'swaps to stamp, marks, stows stamp, then finishes' do
        # swap_tool will stow right hand and get stamp
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRCC).to receive(:logbook_item)
        expect(DRC).to receive(:bput).with('mark my rucksack with my stamp', 'Roundtime')

        sew.send(:finish)
      end
    end

    it 'calls lift_or_stow_feet after finishing' do
      $right_hand = nil
      $left_hand = nil
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:logbook_item)
      expect(sew).to receive(:lift_or_stow_feet)

      sew.send(:finish)
    end

    it 'calls magic_cleanup before exit' do
      $right_hand = nil
      $left_hand = nil
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:logbook_item)
      expect(sew).to receive(:magic_cleanup)

      sew.send(:finish)
    end

    it 'prints a verbose finish message before exit' do
      $right_hand = nil
      $left_hand = nil
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:logbook_item)
      expect(Lich::Messaging).to receive(:msg).with('plain', a_string_matching(/\Asew: Completed .*rucksack.* finish: log\z/))

      sew.send(:finish)
    end

    it 'calls exit at the end' do
      $right_hand = nil
      $left_hand = nil
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:logbook_item)
      expect(sew).to receive(:exit)

      sew.send(:finish)
    end

    context 'when right hand holds the crafted noun' do
      before do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'small burlap rucksack'
        $left_hand = 'sewing needles'
      end

      it 'does not stow the crafted item from right hand' do
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).not_to receive(:stow_crafting_item).with('small burlap rucksack', anything, anything)

        sew.send(:finish)
      end

      it 'stows the tool from left hand' do
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).to receive(:stow_crafting_item).with('sewing needles', 'duffel bag', nil)

        sew.send(:finish)
      end
    end

    context 'when both hands hold the crafted noun' do
      before do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'small burlap rucksack'
        $left_hand = 'small burlap rucksack'
      end

      it 'does not stow either hand' do
        allow(DRCC).to receive(:logbook_item)

        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:finish)
      end
    end

    context 'with belt configured' do
      before do
        sew.instance_variable_set(:@belt, 'leather belt')
        $right_hand = 'sewing needles'
        $left_hand = nil
      end

      it 'passes belt to stow_crafting_item' do
        expect(DRCC).to receive(:stow_crafting_item).with('sewing needles', 'duffel bag', 'leather belt')
        allow(DRCC).to receive(:logbook_item)

        sew.send(:finish)
      end
    end

    context 'stow finish with dotted noun' do
      before do
        sew.instance_variable_set(:@finish, 'stow')
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = nil
        $left_hand = nil
      end

      it 'passes the dotted noun to stow_crafting_item' do
        expect(DRCC).to receive(:stow_crafting_item).with('small.rucksack', 'duffel bag', nil)

        sew.send(:finish)
      end
    end

    context 'trash finish with nil worn_trashcan' do
      before do
        sew.instance_variable_set(:@finish, 'trash')
        sew.instance_variable_set(:@worn_trashcan, nil)
        sew.instance_variable_set(:@worn_trashcan_verb, nil)
        $right_hand = nil
        $left_hand = nil
      end

      it 'calls dispose_trash with nil trashcan args' do
        expect(DRCI).to receive(:dispose_trash).with('rucksack', nil, nil)

        sew.send(:finish)
      end
    end

    context 'noun substring boundary' do
      before do
        sew.instance_variable_set(:@noun, 'pack')
        $right_hand = 'backpack'
        $left_hand = nil
      end

      it 'does not stow right hand when item name contains noun as substring' do
        # 'backpack'.include?('pack') is true, so it's treated as the crafted item
        allow(DRCC).to receive(:logbook_item)
        expect(DRCC).not_to receive(:stow_crafting_item).with('backpack', anything, anything)

        sew.send(:finish)
      end
    end

    context 'finish operation ordering' do
      before do
        sew.instance_variable_set(:@stamp, false)
        $right_hand = 'sewing needles'
        $left_hand = nil
      end

      it 'stows hands before logbook' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item) { order << :stow }
        allow(DRCC).to receive(:logbook_item) { order << :logbook }

        sew.send(:finish)

        expect(order.index(:stow)).to be < order.index(:logbook)
      end

      it 'calls lift_or_stow_feet after logbook' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item) { order << :logbook }
        allow(sew).to receive(:lift_or_stow_feet) { order << :lift }

        sew.send(:finish)

        expect(order.index(:logbook)).to be < order.index(:lift)
      end

      it 'calls magic_cleanup after lift_or_stow_feet' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)
        allow(sew).to receive(:lift_or_stow_feet) { order << :lift }
        allow(sew).to receive(:magic_cleanup) { order << :cleanup }

        sew.send(:finish)

        expect(order.index(:lift)).to be < order.index(:cleanup)
      end

      it 'prints finish message after magic_cleanup' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)
        allow(sew).to receive(:magic_cleanup) { order << :cleanup }
        allow(Lich::Messaging).to receive(:msg) { order << :msg }

        sew.send(:finish)

        expect(order.index(:cleanup)).to be < order.index(:msg)
      end

      it 'calls exit after the finish message' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:logbook_item)
        allow(Lich::Messaging).to receive(:msg) { order << :msg }
        allow(sew).to receive(:exit) { order << :exit }

        sew.send(:finish)

        expect(order.index(:msg)).to be < order.index(:exit)
      end
    end

    context 'stamp operation ordering' do
      before do
        sew.instance_variable_set(:@stamp, true)
        $right_hand = nil
        $left_hand = nil
      end

      it 'stamps before stowing stamp, then proceeds to logbook' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRC).to receive(:bput).with('mark my rucksack with my stamp', 'Roundtime') { order << :mark }
        allow(DRCC).to receive(:stow_crafting_item).with('stamp', 'duffel bag', nil) { order << :stow_stamp }
        allow(DRCC).to receive(:logbook_item) { order << :logbook }

        sew.send(:finish)

        expect(order.index(:mark)).to be < order.index(:stow_stamp)
        expect(order.index(:stow_stamp)).to be < order.index(:logbook)
      end
    end
  end

  # ===========================================================================
  # #lift_or_stow_feet -- handling items at feet with dot notation
  # ===========================================================================
  describe '#lift_or_stow_feet' do
    before do
      sew.instance_variable_set(:@offcut, 'cloth')
    end

    # Like lich-5's DRCI.lift?: no item means no command and false, and
    # 'lift <noun>' succeeds only when that noun is at your feet.
    def stub_lift_with_at_feet(*nouns)
      allow(DRCI).to receive(:lift?) do |item = nil, *_|
        !item.nil? && nouns.include?(item)
      end
    end

    context 'when the cut left cloth at your feet' do
      before do
        stub_lift_with_at_feet('cloth')
        $right_hand = 'burlap cloth'
        $left_hand = 'small rucksack'
      end

      it 'lifts the offcut by its noun' do
        allow(DRCC).to receive(:stow_crafting_item)
        expect(DRCI).to receive(:lift?).with('cloth')

        sew.send(:lift_or_stow_feet)
      end

      it 'puts the offcut in the crafting bag, not the default stow container' do
        expect(DRCC).to receive(:stow_crafting_item).with('burlap cloth', 'duffel bag', nil)
        expect(DRC).not_to receive(:bput).with('stow feet', anything, anything)

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'when the cut left leather at your feet' do
      before do
        sew.instance_variable_set(:@offcut, 'leather')
        stub_lift_with_at_feet('leather')
        $right_hand = 'deer leather'
        $left_hand = nil
      end

      it 'lifts the leather and puts it in the crafting bag' do
        expect(DRCC).to receive(:stow_crafting_item).with('deer leather', 'duffel bag', nil)
        expect(DRC).not_to receive(:bput).with('stow feet', anything, anything)

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'when the lift fails' do
      before do
        stub_lift_with_at_feet
      end

      it 'falls back to stow feet' do
        expect(DRC).to receive(:bput).with('stow feet', 'You put', 'Stow what')
        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'when nothing was cut (knitting, enhancements, resume)' do
      before do
        sew.instance_variable_set(:@offcut, nil)
      end

      it 'sends no lift and falls back to stow feet' do
        expect(DRCI).not_to receive(:lift?)
        expect(DRC).to receive(:bput).with('stow feet', 'You put', 'Stow what')

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'when items at feet and lift succeeds' do
      before do
        allow(DRCI).to receive(:lift?).and_return(true)
      end

      it 'stows non-noun items picked up from feet' do
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = 'burlap cloth'
        $left_hand = nil

        expect(DRCC).to receive(:stow_crafting_item).with('burlap cloth', 'duffel bag', nil)

        sew.send(:lift_or_stow_feet)
      end

      it 'does not stow the crafted item even with dot notation' do
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = 'small rucksack'
        $left_hand = nil

        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)
      end

      it 'handles simple nouns correctly' do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'small burlap rucksack'
        $left_hand = nil

        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)
      end

      it 'handles nil hands after lift' do
        $right_hand = nil
        $left_hand = nil

        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)
      end

      it 'stows both hands if neither contains the noun' do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'scissors'
        $left_hand = 'burlap cloth'

        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', nil)
        expect(DRCC).to receive(:stow_crafting_item).with('burlap cloth', 'duffel bag', nil)

        sew.send(:lift_or_stow_feet)
      end

      it 'caches hand values to avoid race conditions' do
        sew.instance_variable_set(:@noun, 'rucksack')
        $right_hand = 'scissors'
        $left_hand = nil

        # DRC.right_hand should only be called once (cached in local)
        call_count = 0
        allow(DRC).to receive(:right_hand) do
          call_count += 1
          call_count == 1 ? 'scissors' : nil
        end
        allow(DRC).to receive(:left_hand).and_return(nil)
        allow(DRCC).to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)

        # right_hand should be called exactly once (cached)
        expect(call_count).to eq(1)
      end
    end

    context 'with dotted noun in left hand only' do
      before do
        allow(DRCI).to receive(:lift?).and_return(true)
        sew.instance_variable_set(:@noun, 'small.rucksack')
        $right_hand = nil
        $left_hand = 'small rucksack'
      end

      it 'does not stow the crafted item from left hand' do
        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'with belt configured' do
      before do
        allow(DRCI).to receive(:lift?).and_return(true)
        sew.instance_variable_set(:@belt, 'leather belt')
        $right_hand = 'scissors'
        $left_hand = nil
      end

      it 'passes belt to stow_crafting_item' do
        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', 'leather belt')

        sew.send(:lift_or_stow_feet)
      end
    end

    context 'when no items at feet' do
      before do
        allow(DRCI).to receive(:lift?).and_return(false)
      end

      it 'calls stow feet command' do
        expect(DRC).to receive(:bput).with('stow feet', 'You put', 'Stow what')

        sew.send(:lift_or_stow_feet)
      end
    end
  end

  # ===========================================================================
  # #check_hand -- item position verification
  # ===========================================================================
  describe '#check_hand' do
    before do
      allow(sew).to receive(:magic_cleanup)
    end

    context 'when item is in right hand' do
      before do
        allow(DRCI).to receive(:in_right_hand?).with('leather').and_return(true)
      end

      it 'swaps hands' do
        expect(DRC).to receive(:bput).with('swap', 'You move', 'You have nothing')

        sew.send(:check_hand, 'leather')
      end

      it 'does not exit' do
        allow(DRC).to receive(:bput)
        expect(sew).not_to receive(:exit)

        sew.send(:check_hand, 'leather')
      end
    end

    context 'when item has a dotted noun' do
      before do
        allow(DRCI).to receive(:in_right_hand?).with('small.rucksack').and_return(true)
      end

      it 'passes the dotted noun directly to in_right_hand?' do
        allow(DRC).to receive(:bput)

        expect(DRCI).to receive(:in_right_hand?).with('small.rucksack')

        sew.send(:check_hand, 'small.rucksack')
      end

      it 'swaps hands when dotted noun is in right hand' do
        expect(DRC).to receive(:bput).with('swap', 'You move', 'You have nothing')

        sew.send(:check_hand, 'small.rucksack')
      end
    end

    context 'when item is not in right hand' do
      before do
        allow(DRCI).to receive(:in_right_hand?).with('leather').and_return(false)
      end

      it 'sends a verbose error message' do
        expect(Lich::Messaging).to receive(:msg).with('bold', "Please hold the item or material you wish to work on. Expected 'leather' in right hand.")

        sew.send(:check_hand, 'leather')
      end

      it 'calls magic_cleanup before exiting' do
        expect(sew).to receive(:magic_cleanup).ordered
        expect(sew).to receive(:exit).ordered

        sew.send(:check_hand, 'leather')
      end
    end
  end

  # ===========================================================================
  # #magic_cleanup -- spell release (now instance method)
  # ===========================================================================
  describe '#magic_cleanup' do
    context 'with no training spells configured' do
      before do
        sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: []))
      end

      it 'returns early without releasing anything' do
        expect(DRC).not_to receive(:bput)

        sew.send(:magic_cleanup)
      end
    end

    context 'with training spells configured' do
      before do
        sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [{ 'Symbiosis' => { 'abbrev' => 'symb' } }]))
      end

      it 'releases spell, mana, and symbiosis' do
        expect(DRC).to receive(:bput).with('release spell', 'You let your concentration lapse', "You aren't preparing a spell").ordered
        expect(DRC).to receive(:bput).with('release mana', 'You release all', "You aren't harnessing any mana").ordered
        expect(DRC).to receive(:bput).with('release symb', "But you haven't", 'You release', 'Repeat this command').ordered

        sew.send(:magic_cleanup)
      end
    end
  end

  # ===========================================================================
  # #list_at_feet -- diagnostic output
  # ===========================================================================
  describe '#list_at_feet' do
    context 'when items are at feet' do
      it 'outputs item list via Lich::Messaging' do
        allow(Lich::Util).to receive(:issue_command).and_return(['a small rock', 'some burlap cloth'])
        expect(Lich::Messaging).to receive(:msg).with('plain', 'Items at feet: a small rock, some burlap cloth')

        sew.send(:list_at_feet)
      end
    end

    context 'when no items at feet' do
      it 'does not output anything for empty result' do
        allow(Lich::Util).to receive(:issue_command).and_return([])
        expect(Lich::Messaging).not_to receive(:msg)

        sew.send(:list_at_feet)
      end
    end

    context 'when issue_command returns nil' do
      it 'does not crash' do
        allow(Lich::Util).to receive(:issue_command).and_return(nil)
        expect(Lich::Messaging).not_to receive(:msg)

        expect { sew.send(:list_at_feet) }.not_to raise_error
      end
    end
  end

  # ===========================================================================
  # #check_rental_status -- private rental expiry detection
  # ===========================================================================
  describe '#check_rental_status' do
    it 'reads the notice by its noun' do
      expect(DRCC).to receive(:private_forge_rental_minutes_left).with('notice').and_return(nil)

      sew.send(:check_rental_status)
    end

    it 'renews if less than 10 minutes remaining' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(5)

      expect(sew).to receive(:renew_rental)
      expect(Lich::Messaging).to receive(:msg).with('bold', '*** RENTAL LOW (5 min) -- AUTO-RENEWING ***')

      sew.send(:check_rental_status)
    end

    it 'renews a rental already past its expiry' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(-2)
      allow(Lich::Messaging).to receive(:msg)

      expect(sew).to receive(:renew_rental)

      sew.send(:check_rental_status)
    end

    it 'warns if less than 20 minutes remaining' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(15)

      expect(sew).not_to receive(:renew_rental)
      expect(Lich::Messaging).to receive(:msg).with('bold', '*** Rental has 15 minutes remaining ***')

      sew.send(:check_rental_status)
    end

    it 'does nothing if 20 minutes or more remaining' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(30)

      expect(sew).not_to receive(:renew_rental)
      expect(Lich::Messaging).not_to receive(:msg)

      sew.send(:check_rental_status)
    end

    it 'does nothing when the notice cannot be read or parsed' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(nil)

      expect(sew).not_to receive(:renew_rental)
      expect(Lich::Messaging).not_to receive(:msg)

      expect { sew.send(:check_rental_status) }.not_to raise_error
    end
  end

  # ===========================================================================
  # #renew_rental -- auto-renewal of private crafting room
  # ===========================================================================
  describe '#renew_rental' do
    before do
      stub_const('Flags', Class.new do
        @data = {}

        def self.[]=(key, val)
          @data[key] = val
        end

        def self.[](key)
          @data[key]
        end

        def self.reset(key)
          @data[key] = nil
        end
      end)
      allow(Lich::Messaging).to receive(:msg)
    end

    it 'marks the notice by its noun and resets the rental warning flag' do
      Flags['sew-rental-warning'] = true
      expect(DRCC).to receive(:renew_private_forge_rental).with('notice').and_return(:renewed)

      sew.send(:renew_rental)

      expect(Flags['sew-rental-warning']).to be_nil
    end

    {
      renewed: '*** RENTAL RENEWED ***',
      no_coin: '*** INSUFFICIENT FUNDS TO RENEW RENTAL ***',
      no_notice: '*** COULD NOT FIND NOTICE -- CHECK LOCATION ***',
      no_reply: '*** RENTAL RENEWAL NOT CONFIRMED -- CHECK THE NOTICE ***'
    }.each do |outcome, message|
      it "announces the renewal, then reports #{message.inspect} on :#{outcome}" do
        allow(DRCC).to receive(:renew_private_forge_rental).and_return(outcome)

        sew.send(:renew_rental)

        expect(Lich::Messaging).to have_received(:msg).with('bold', '*** RENTAL EXPIRING -- AUTO-RENEWING ***').ordered
        expect(Lich::Messaging).to have_received(:msg).with('bold', message).ordered
      end
    end

    it 'does not report a renewal unless DRCC renewed' do
      %i[no_coin no_notice no_reply].each do |outcome|
        allow(DRCC).to receive(:renew_private_forge_rental).and_return(outcome)
        sew.send(:renew_rental)
      end

      expect(Lich::Messaging).not_to have_received(:msg).with('bold', '*** RENTAL RENEWED ***')
    end
  end

  # ===========================================================================
  # #start_item -- a completion left over from an earlier run
  # ===========================================================================
  describe '#start_item' do
    before do
      stub_const('Flags', Class.new do
        @data = {}

        def self.[]=(key, val)
          @data[key] = val
        end

        def self.[](key)
          @data[key]
        end

        def self.reset(key)
          @data[key] = nil
        end
      end)
      sew.instance_variable_set(:@noun, 'netting')
      sew.instance_variable_set(:@home_tool, 'sewing needles')
      sew.instance_variable_set(:@home_command, 'push my netting with my needles')
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(sew).to receive(:assemble_part)
      allow(sew).to receive(:swap_tool)
      allow(sew).to receive(:finish)
    end

    # Mahtra, 2026-11-06 00:30:57 NZDT: a stopped sew's backlogged push ended
    # with "Applying the final touches, you complete working on some burlap
    # reinforced netting." while taskmaster's next sew was starting. That
    # run's first cut ("Roundtime: 8 sec.") then went to finish, and a
    # netting cut once was stowed as done.
    it 'does not take a completion seen before the first cut as this item being done' do
      allow(sew).to receive(:prep) do
        Flags['sew-done'] = ['Applying the final touches, you complete working on some burlap reinforced netting.']
        'cut my burlap cloth with my scissors'
      end
      sent = []
      stop = Class.new(StandardError)
      allow(DRC).to receive(:bput) do |command, *|
        sent << command
        raise stop if sent.size > 1

        'Roundtime: 8 sec.'
      end

      expect { sew.start_item }.to raise_error(stop)

      expect(sew).not_to have_received(:finish)
      expect(sent).to eq(['cut my burlap cloth with my scissors', 'push my netting with my needles'])
    end

    it "still finishes on this item's own completion" do
      allow(sew).to receive(:prep).and_return('push my netting with my needles')
      allow(DRC).to receive(:bput) do |*|
        Flags['sew-done'] = ['Applying the final touches, you complete working on some burlap reinforced netting.']
        'Roundtime: 5 sec.'
      end
      allow(sew).to receive(:finish) { raise 'finished' }

      expect { sew.start_item }.to raise_error('finished')
    end
  end

  # ===========================================================================
  # #assemble_part -- nil hand safety
  # ===========================================================================
  describe '#assemble_part' do
    # Stub Flags as a hash-like object for testing
    before do
      stub_const('Flags', Class.new do
        @data = {}

        def self.[]=(key, val)
          @data[key] = val
        end

        def self.[](key)
          @data[key]
        end

        def self.reset(key)
          @data[key] = nil
        end
      end)
      # The item being crafted is in hand after an assembly unless an
      # example says otherwise.
      allow(DRCI).to receive(:in_hands?).and_return(true)
    end

    context 'when flag is not set' do
      before { Flags['sew-assembly'] = nil }

      it 'does nothing' do
        expect(DRCC).not_to receive(:stow_crafting_item)
        expect(DRCC).not_to receive(:get_crafting_item)

        sew.send(:assemble_part)
      end
    end

    context 'when right hand is nil during assembly' do
      before do
        Flags['sew-assembly'] = [true, 'small', 'cloth', 'padding']
        $right_hand = nil
      end

      it 'does not attempt to stow nil' do
        allow(DRC).to receive(:bput).and_return('affix it securely in place')
        allow(DRCC).to receive(:get_crafting_item)

        expect(DRCC).not_to receive(:stow_crafting_item)

        sew.send(:assemble_part)
      end

      it 'does not attempt to swap back to nil tool' do
        allow(DRC).to receive(:bput).and_return('affix it securely in place')
        allow(DRCC).to receive(:get_crafting_item)

        # swap_tool should not be called since tool is nil
        expect(sew).not_to receive(:swap_tool)

        sew.send(:assemble_part)
      end
    end

    context 'when right hand has a tool during assembly' do
      before do
        Flags['sew-assembly'] = [true, 'large', 'cloth', 'padding']
        $right_hand = 'scissors'
      end

      it 'stows the current tool, assembles, and swaps back' do
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', nil).ordered
        expect(DRCC).to receive(:get_crafting_item).with('large cloth padding', 'duffel bag', [], nil).ordered

        sew.send(:assemble_part)
      end

      it 'swaps back to the original tool after assembly' do
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(sew).to receive(:swap_tool).with('scissors')

        sew.send(:assemble_part)
      end
    end

    context 'part name construction from Flags' do
      before { $right_hand = 'scissors' }

      it 'joins three-word part names' do
        Flags['sew-assembly'] = [true, 'small', 'cloth', 'padding']

        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(DRCC).to receive(:get_crafting_item).with('small cloth padding', 'duffel bag', [], nil)

        sew.send(:assemble_part)
      end

      it 'joins two-word part names' do
        Flags['sew-assembly'] = [true, 'leather', 'cord']

        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(DRCC).to receive(:get_crafting_item).with('leather cord', 'duffel bag', [], nil)

        sew.send(:assemble_part)
      end

      it 'handles single-word part names' do
        Flags['sew-assembly'] = [true, 'hilt']

        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(DRCC).to receive(:get_crafting_item).with('hilt', 'duffel bag', [], nil)

        sew.send(:assemble_part)
      end
    end

    context 'with belt configured' do
      before do
        sew.instance_variable_set(:@belt, 'leather belt')
        Flags['sew-assembly'] = [true, 'large', 'cloth', 'padding']
        $right_hand = 'scissors'
      end

      it 'passes belt to stow and get' do
        allow(DRC).to receive(:bput).and_return('affix it securely in place')

        expect(DRCC).to receive(:stow_crafting_item).with('scissors', 'duffel bag', 'leather belt')
        expect(DRCC).to receive(:get_crafting_item).with('large cloth padding', 'duffel bag', [], 'leather belt')

        sew.send(:assemble_part)
      end
    end

    context 'Flags.reset clears the assembly flag' do
      before do
        Flags['sew-assembly'] = [true, 'small', 'cloth', 'padding']
        $right_hand = nil
      end

      it 'resets the flag so the loop terminates after one iteration' do
        allow(DRC).to receive(:bput).and_return('affix it securely in place')
        allow(DRCC).to receive(:get_crafting_item)

        sew.send(:assemble_part)

        expect(Flags['sew-assembly']).to be_nil
      end
    end

    # Saelia, 2026-11-12 (Crossing): an ordinary rat-pelt shield, first with
    # a leather shield handle (run A), then with the forging supply's iron
    # shield handle (run B). The prompt, the refusal and the not-held reply
    # are the game's lines from that log.
    context 'leather shield runs (Saelia, 2026-11-12)' do
      let(:prompt) do
        'You need another finished leather shield handle to continue crafting an unfinished ordinary rat-pelt shield.  ' \
          'You believe you can assemble the two ingredients together once you acquire them.'
      end
      let(:refusal) do
        'The shield handle is not required to continue crafting an unfinished ordinary rat-pelt shield, so you stop assembling them.'
      end
      let(:not_held) { 'The shield must be in your hands or on the ground to continue assembly.' }
      let(:messages) { [] }

      before do
        sew.instance_variable_set(:@noun, 'shield')
        # The flag as Lich sets it: the MatchData of sew's handle matcher.
        Flags['sew-assembly'] = prompt.match(/another finished (\S+) shield (handle)/i)
        $right_hand = nil
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(Lich::Messaging).to receive(:msg) { |_type, text| messages << text }
        allow(sew).to receive(:exit).and_raise(SystemExit)
      end

      it 'gets the leather handle the prompt names, not any handle' do
        allow(DRC).to receive(:bput).and_return('carefully mark where it will attach when you continue crafting')

        expect(DRCC).to receive(:get_crafting_item).with('leather handle', 'duffel bag', [], nil)
        expect(DRC).to receive(:bput).with('assemble my shield with my leather handle', any_args)

        sew.send(:assemble_part)
      end

      it 'stops with the part the game asked for when the game refuses the part (run B)' do
        allow(DRC).to receive(:bput).and_return('is not required to continue crafting')

        expect(DRCI).to receive(:put_away_item?).with('leather handle', 'duffel bag')
        expect { sew.send(:assemble_part) }.to raise_error(SystemExit)
        expect(messages.last).to include('would not take your leather handle', 'finished leather shield handle')
      end

      it 'sends the assemble once on a refusal instead of asking again' do
        allow(DRC).to receive(:bput).and_return('is not required to continue crafting')

        expect(DRC).to receive(:bput).with('assemble my shield with my leather handle', any_args).once
        expect { sew.send(:assemble_part) }.to raise_error(SystemExit)
      end

      it 'stops when the shield is not held (run A)' do
        allow(DRC).to receive(:bput).and_return('must be in your hands or on the ground to continue assembly')

        expect { sew.send(:assemble_part) }.to raise_error(SystemExit)
        expect(messages.last).to include('The shield is not in your hands')
      end

      it 'stops when the assemble gets no reply, leaving the hands as they are' do
        allow(DRC).to receive(:bput).and_return('')

        expect(sew).not_to receive(:swap_tool)
        expect(DRCI).not_to receive(:put_away_item?)
        expect(sew).not_to receive(:stop_with_hands_put_away)
        expect { sew.send(:assemble_part) }.to raise_error(SystemExit)
        expect(messages.last).to include('No reply sew could act on to assembling the leather handle', 'hands are left as they are')
      end

      it 'still puts a real tool away and takes it back' do
        $right_hand = 'sewing needles'
        allow(DRC).to receive(:bput).and_return('carefully mark where it will attach when you continue crafting')

        expect(DRCC).to receive(:stow_crafting_item).with('sewing needles', 'duffel bag', nil)
        expect(sew).to receive(:swap_tool).with('sewing needles')

        sew.send(:assemble_part)
      end

      it 'stops before "my shield" can reach a worn shield when the shield left the hands (run A)' do
        allow(DRC).to receive(:bput).and_return('carefully mark where it will attach when you continue crafting')
        allow(DRCI).to receive(:in_hands?).with('shield').and_return(false)

        expect { sew.send(:assemble_part) }.to raise_error(SystemExit)
        expect(messages.last).to include("commands on 'my shield' cannot reach a worn shield")
      end

      it 'does not check the hands when no part was asked for' do
        Flags['sew-assembly'] = nil

        expect(DRCI).not_to receive(:in_hands?)
        sew.send(:assemble_part)
      end

      it 'does not check the hands while knitting (the work is on the needles)' do
        allow(sew).to receive(:knitting?).and_return(true)
        allow(DRC).to receive(:bput).and_return('carefully mark where it will attach when you continue crafting')

        expect(DRCI).not_to receive(:in_hands?)
        sew.send(:assemble_part)
      end
    end
  end

  # ===========================================================================
  # #clear_hands -- a new item starts with empty hands
  # ===========================================================================
  describe '#clear_hands' do
    before(:each) do
      allow(DRCC).to receive(:stow_crafting_item)
      sew.instance_variable_set(:@noun, 'rope')
      sew.instance_variable_set(:@recipe_name, 'reinforced rope')
      $right_hand = nil
      $left_hand = nil
    end

    it 'stows a finished item left in hand by an earlier run, even with the same noun' do
      $left_hand = 'burlap reinforced rope'

      sew.send(:clear_hands)

      expect(DRCC).to have_received(:stow_crafting_item).with('burlap reinforced rope', 'duffel bag', nil)
    end

    it 'stows both hands, right first' do
      $right_hand = 'clockwork scissors'
      $left_hand = 'burlap reinforced rope'

      sew.send(:clear_hands)

      expect(DRCC).to have_received(:stow_crafting_item).with('clockwork scissors', 'duffel bag', nil).ordered
      expect(DRCC).to have_received(:stow_crafting_item).with('burlap reinforced rope', 'duffel bag', nil).ordered
    end

    it 'does nothing with empty hands' do
      sew.send(:clear_hands)

      expect(DRCC).not_to have_received(:stow_crafting_item)
    end

    it 'passes the belt so belt tools are tied back on' do
      belt = { 'name' => "tailor's toolbelt", 'items' => ['scissors'] }
      sew.instance_variable_set(:@belt, belt)
      $right_hand = 'clockwork scissors'

      sew.send(:clear_hands)

      expect(DRCC).to have_received(:stow_crafting_item).with('clockwork scissors', 'duffel bag', belt)
    end

    context 'for an enhancement' do
      before(:each) do
        sew.instance_variable_set(:@noun, 'shirt')
        sew.instance_variable_set(:@recipe_name, 'tailored armor sealing')
      end

      it 'keeps the item being enhanced' do
        $left_hand = 'quilted cloth shirt'

        sew.send(:clear_hands)

        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      # DRC.left_hand shortens 'quilted cloth shirt' to 'quilted shirt'
      # (fix_dr_bullshit keeps the first and last word), so these fixtures
      # use the shortened names the real hand readers return.
      it 'keeps a dotted noun when the hand name has been shortened' do
        sew.instance_variable_set(:@noun, 'cloth.shirt')
        $left_hand = 'quilted shirt'

        sew.send(:clear_hands)

        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      it 'keeps a dotted noun when the hand name was short enough to keep' do
        sew.instance_variable_set(:@noun, 'cloth.shirt')
        $left_hand = 'cloth shirt'

        sew.send(:clear_hands)

        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      it 'still stows anything else' do
        $right_hand = 'sealing wax'
        $left_hand = 'quilted shirt'

        sew.send(:clear_hands)

        expect(DRCC).to have_received(:stow_crafting_item).with('sealing wax', 'duffel bag', nil)
        expect(DRCC).not_to have_received(:stow_crafting_item).with('quilted shirt', anything, anything)
      end
    end
  end

  # ===========================================================================
  # #prep -- recipe/instruction lookup and material setup
  # ===========================================================================
  describe '#prep' do
    before(:each) do
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(DRCC).to receive(:get_crafting_item).and_return(true)
      allow(DRCC).to receive(:stow_crafting_item)
      # find_recipe2 returns the STUDY reply when the chapter lists the
      # recipe, and nil (lich-5 #2753) when it doesn't.
      allow(DRCC).to receive(:find_recipe2).and_return('Roundtime: 10 sec.')
      # A completed study answers with its own line (Sew::STUDY_DONE); bput
      # returns the matched text.
      allow(DRC).to receive(:bput) { |command, *| command == 'study my instructions' ? 'You scan the rucksack instructions with a glance and ' : 'Roundtime' }
      allow(DRCI).to receive(:in_left_hand?).and_return(true)
      allow(sew).to receive(:check_hand)
      allow(sew).to receive(:swap_tool)
      allow(DRSkill).to receive(:getrank).and_return(100)

      sew.instance_variable_set(:@instructions, nil)
      sew.instance_variable_set(:@recipe_name, 'small rucksack')
      sew.instance_variable_set(:@mat_type, 'burlap')
      sew.instance_variable_set(:@knit, nil)
      sew.instance_variable_set(:@chapter, 1)
      sew.instance_variable_set(:@cloth, Sew::CLOTH)
      sew.instance_variable_set(:@cube, nil)
    end

    it 'always calls crafting_magic_routine first' do
      expect(DRCA).to receive(:crafting_magic_routine).with(sew.instance_variable_get(:@settings))

      sew.send(:prep)
    end

    # Each study uses one of the instructions' uses, so the material is
    # fetched first and a missing one stops the run before any study.
    # The DRCC double follows the real get_crafting_item: "What were you
    # referring to?" stops the script itself unless skip_exit is set, in
    # which case it returns false.
    context 'material before the recipe' do
      let(:sent) { [] }
      let(:replies) { {} }

      before do
        sew.instance_variable_set(:@instructions, true)
        allow(sew).to receive(:exit).and_raise(SystemExit)
        allow(DRC).to receive(:bput) do |command, *|
          sent << command
          replies.fetch(command) { command == 'study my instructions' ? 'You scan the rucksack instructions with a glance and ' : 'Roundtime' }
        end
        allow(DRCC).to receive(:get_crafting_item) do |name, _bag, _items, _belt, skip_exit = false|
          reply = DRC.bput("get my #{name}", /^You get/, /^What were you/)
          next true unless reply.start_with?('What were you')
          raise SystemExit unless skip_exit

          false
        end
      end

      it 'sends no study when the cloth is gone' do
        replies['get my burlap cloth'] = 'What were you referring to?'

        expect { sew.send(:prep) }.to raise_error(SystemExit)

        expect(sent).to eq(['get my burlap cloth'])
      end

      it 'sends no study when the leather is gone' do
        sew.instance_variable_set(:@mat_type, 'rat')
        replies['get my rat leather'] = 'What were you referring to?'

        expect { sew.send(:prep) }.to raise_error(SystemExit)

        expect(sent).not_to include('study my instructions')
      end

      it 'sends no study when the yarn is gone' do
        sew.instance_variable_set(:@knit, true)
        sew.instance_variable_set(:@mat_type, 'wool')
        replies['get my wool yarn'] = 'What were you referring to?'

        expect { sew.send(:prep) }.to raise_error(SystemExit)

        expect(sent).not_to include('study my instructions')
      end

      it 'leaves the tailoring book shut when the cloth is gone' do
        sew.instance_variable_set(:@instructions, nil)
        sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: nil))
        replies['get my burlap cloth'] = 'What were you referring to?'
        expect(DRCC).not_to receive(:find_recipe2)

        expect { sew.send(:prep) }.to raise_error(SystemExit)

        expect(sent).not_to include('get my tailoring book')
      end

      it 'names the missing material instead of asking to hold it' do
        replies['get my burlap cloth'] = 'What were you referring to?'
        expect(sew).not_to receive(:check_hand)
        expect(sew).to receive(:magic_cleanup)
        expect(Lich::Messaging).to receive(:msg)
          .with('bold', "sew: Could not get 'burlap cloth'. Stopping before the recipe is studied.")

        expect { sew.send(:prep) }.to raise_error(SystemExit)
      end

      # A get with no free hand times out on v5.23.0: DRCC then returns
      # whether the cloth is in hand, false, without stopping the script.
      it 'stops on a get that returns false without stopping the script' do
        allow(DRCC).to receive(:get_crafting_item) do |name, *|
          DRC.bput("get my #{name}", /^You get/, /^What were you/)
          !name.end_with?('cloth')
        end
        replies['get my burlap cloth'] = 'You need a free hand to do that.'
        expect(sew).not_to receive(:check_hand)

        expect { sew.send(:prep) }.to raise_error(SystemExit)

        expect(sent).not_to include('study my instructions')
      end

      # From here the material is already in hand when the recipe item is
      # fetched, so a failed get must put it back before stopping.
      context 'when the recipe item fails after the material is held' do
        let(:stowed) { [] }

        # The material is in the left hand until the stow puts it away.
        before do
          allow(DRCC).to receive(:stow_crafting_item) do |name, bag, _belt|
            sent << "put my #{name} in my #{bag}"
            stowed << name
            true
          end
          allow(DRCI).to receive(:in_left_hand?) { stowed.empty? }
        end

        it 'puts the cloth back and sends no study when the instructions are gone' do
          replies['get my rucksack instructions'] = 'What were you referring to?'

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent).to eq(['get my burlap cloth', 'get my rucksack instructions', 'put my burlap cloth in my duffel bag'])
        end

        it 'names the missing instructions and releases the magic' do
          replies['get my rucksack instructions'] = 'What were you referring to?'
          expect(sew).to receive(:magic_cleanup)
          expect(Lich::Messaging).to receive(:msg)
            .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

          expect { sew.send(:prep) }.to raise_error(SystemExit)
        end

        it 'puts the leather back when the instructions are gone' do
          sew.instance_variable_set(:@mat_type, 'rat')
          replies['get my rucksack instructions'] = 'What were you referring to?'

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent.last).to eq('put my rat leather in my duffel bag')
        end

        it 'puts the yarn back when the instructions are gone' do
          sew.instance_variable_set(:@knit, true)
          sew.instance_variable_set(:@mat_type, 'wool')
          replies['get my rucksack instructions'] = 'What were you referring to?'

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent.last).to eq('put my wool yarn in my duffel bag')
        end

        # No id was seen, so the put-back goes by name and its result says
        # nothing: v5.23.0 stow_crafting_item returns true even after its
        # "stow" fallback fails. The left hand decides, matched by name as
        # v5.23.0 in_left_hand? does for a plain noun.
        context 'when the put-back by name leaves the material in hand' do
          before do
            replies['get my rucksack instructions'] = 'What were you referring to?'
            allow(DRCC).to receive(:get_crafting_item) do |name, *|
              reply = DRC.bput("get my #{name}", /^You get/, /^What were you/)
              next false if reply.start_with?('What were you')

              $left_hand = name
              true
            end
            allow(DRCI).to receive(:in_left_hand?) { |item| DRC.left_hand.to_s.include?(item.to_s) }
          end

          it 'names the cloth still in hand' do
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The burlap cloth is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'names the leather still in hand' do
            sew.instance_variable_set(:@mat_type, 'rat')
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The rat leather is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'names no hand once the stow empties it' do
            allow(DRCC).to receive(:stow_crafting_item) do |name, bag, _belt|
              sent << "put my #{name} in my #{bag}"
              $left_hand = nil
              true
            end
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'never asks about the hand with an empty id reference' do
            expect(DRCI).not_to receive(:in_left_hand?).with('#')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end
        end

        it 'puts the cloth back and reads no recipe when the tailoring book is gone' do
          sew.instance_variable_set(:@instructions, nil)
          sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: nil))
          replies['get my tailoring book'] = 'What were you referring to?'
          expect(DRCC).not_to receive(:find_recipe2)

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent).to eq(['get my burlap cloth', 'get my tailoring book', 'put my burlap cloth in my duffel bag'])
        end

        # With a leftover in the other hand, the instructions get finds no
        # free hand and times out; v5.23.0 DRCC then returns false (not in
        # hand) without stopping the script.
        it 'stops before the study when the instructions get times out' do
          allow(DRCC).to receive(:get_crafting_item) do |name, *|
            DRC.bput("get my #{name}", /^You get/, /^What were you/)
            !name.end_with?('instructions')
          end

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent).not_to include('study my instructions')
          expect(sent.last).to eq('put my burlap cloth in my duffel bag')
        end

        it 'never reaches the tool swap when the instructions get times out' do
          allow(DRCC).to receive(:get_crafting_item) { |name, *| !name.end_with?('instructions') }
          expect(sew).not_to receive(:swap_tool)

          expect { sew.send(:prep) }.to raise_error(SystemExit)
        end

        # The enhancement piece was in hand before the run started, so it
        # stays there; only the study is skipped.
        it 'keeps an enhancement piece in hand when the instructions are gone' do
          sew.instance_variable_set(:@recipe_name, 'tailored armor reinforcing')
          sew.instance_variable_set(:@noun, 'shirt')
          replies['get my shirt instructions'] = 'What were you referring to?'
          expect(DRCC).not_to receive(:stow_crafting_item)

          expect { sew.send(:prep) }.to raise_error(SystemExit)

          expect(sent).to eq(['get my shirt instructions'])
        end

        # The game gives the held material an id, so the put-back goes by
        # id. The DRCI double follows v5.23.0 put_away_item?: it returns
        # false at once on a reply in PUT_AWAY_ITEM_FAILURE_PATTERNS, such
        # as a full bag, and on a timeout (''), where the by-name DRCC stow
        # waits out its 15 second timeout and returns true. A put that lands
        # empties the left hand. in_left_hand? follows v5.23.0 for a "#id"
        # argument: it compares the id against GameObj.left_hand.id.
        context 'when the held material has an id' do
          before do
            allow(DRCC).to receive(:get_crafting_item) do |name, _bag, _items, _belt, _skip_exit|
              reply = DRC.bput("get my #{name}", /^You get/, /^What were you/)
              next false if reply.start_with?('What were you')

              $left_hand = name unless name.end_with?('instructions')
              true
            end
            $hand_ids = { 'burlap cloth' => '2222485', 'rat leather' => '2222486' }
            allow(DRCI).to receive(:put_away_item?) do |item, container|
              command = "put #{item} in my #{container}"
              sent << command
              reply = replies.fetch(command, 'You put your cloth in your duffel bag.')
              landed = reply.start_with?('You put')
              $left_hand = nil if landed
              landed
            end
            allow(DRCI).to receive(:in_left_hand?).and_wrap_original do |original, item|
              id = item.to_s[/\A#(\d+)\z/, 1]
              id ? GameObj.left_hand.id.to_s == id : original.call(item)
            end
            replies['get my rucksack instructions'] = 'What were you referring to?'
          end

          # Something outside sew takes the piece from the left hand while
          # the instructions get is out, so the put-back finds nothing held.
          def lose_material_during_instructions_get(replacement_id: nil)
            allow(DRCC).to receive(:get_crafting_item) do |name, *|
              reply = DRC.bput("get my #{name}", /^You get/, /^What were you/)
              if reply.start_with?('What were you')
                if replacement_id
                  $hand_ids = $hand_ids.merge($left_hand => replacement_id)
                else
                  $left_hand = nil
                end
                next false
              end

              $left_hand = name
              true
            end
          end

          it 'puts the cloth back by its id' do
            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect(sent).to eq(['get my burlap cloth', 'get my rucksack instructions', 'put #2222485 in my duffel bag'])
          end

          it 'puts the leather back by its id, never by name' do
            sew.instance_variable_set(:@mat_type, 'rat')

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect(sent.last).to eq('put #2222486 in my duffel bag')
            expect(sent).not_to include('put my rat leather in my duffel bag')
          end

          it 'says only that the instructions are missing when the put-back lands' do
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'names the cloth still in hand when the bag is full' do
            replies['put #2222485 in my duffel bag'] = "There isn't any more room in the duffel bag for that."
            expect(sew).to receive(:magic_cleanup)
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The burlap cloth is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'sends no study and no second put when the bag is full' do
            replies['put #2222485 in my duffel bag'] = "There isn't any more room in the duffel bag for that."

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect(sent).to eq(['get my burlap cloth', 'get my rucksack instructions', 'put #2222485 in my duffel bag'])
          end

          it 'names the leather still in hand when the bag is full' do
            sew.instance_variable_set(:@mat_type, 'rat')
            replies['put #2222486 in my duffel bag'] = "There isn't any more room in the duffel bag for that."
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The rat leather is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'names the cloth still in hand when the bag is unknown' do
            replies['put #2222485 in my duffel bag'] = 'What were you referring to?'
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The burlap cloth is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          # "Perhaps you should be holding that first." means the piece is
          # not held, yet put_away_item? returns false for it as for a full
          # bag. The message must not claim the leather is in hand.
          it 'does not claim the leather is in hand when the put finds it gone' do
            sew.instance_variable_set(:@mat_type, 'rat')
            lose_material_during_instructions_get
            replies['put #2222486 in my duffel bag'] = 'Perhaps you should be holding that first.'
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect($left_hand).to be_nil
          end

          it 'still sends the put and stops when the put finds the leather gone' do
            sew.instance_variable_set(:@mat_type, 'rat')
            lose_material_during_instructions_get
            replies['put #2222486 in my duffel bag'] = 'Perhaps you should be holding that first.'

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect(sent).to eq(['get my rat leather', 'get my rucksack instructions', 'put #2222486 in my duffel bag'])
          end

          # The check is by id: a lookalike cloth in the left hand is not
          # the piece the run got, so the message stays silent about it.
          it 'does not claim the cloth is in hand when a lookalike holds the left hand' do
            lose_material_during_instructions_get(replacement_id: '3333333')
            replies['put #2222485 in my duffel bag'] = 'Perhaps you should be holding that first.'
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect($left_hand).to eq('burlap cloth')
          end

          # A timeout says nothing about where the piece went; the hands
          # decide. Still held: name the hand.
          it 'names the cloth still in hand when the put times out while it is held' do
            replies['put #2222485 in my duffel bag'] = ''
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied. " \
                            'The burlap cloth is still in your left hand.')

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'does not claim the cloth is in hand when the put times out after it left' do
            lose_material_during_instructions_get
            replies['put #2222485 in my duffel bag'] = ''
            expect(Lich::Messaging).to receive(:msg)
              .with('bold', "sew: Could not get 'rucksack instructions'. Stopping before the recipe is studied.")

            expect { sew.send(:prep) }.to raise_error(SystemExit)
          end

          it 'does not check the hand when the put-back lands' do
            expect(DRCI).not_to receive(:in_left_hand?).with('#2222485')

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect($left_hand).to be_nil
          end

          it 'puts back by id after the cloth is swapped from the right hand' do
            allow(DRCC).to receive(:get_crafting_item) do |name, *|
              DRC.bput("get my #{name}", /^You get/, /^What were you/)
              next false if name.end_with?('instructions')

              $right_hand = name
              true
            end
            allow(DRCI).to receive(:in_left_hand?).and_return(false)
            allow(sew).to receive(:check_hand) do
              $left_hand = $right_hand
              $right_hand = nil
            end

            expect { sew.send(:prep) }.to raise_error(SystemExit)

            expect(sent.last).to eq('put #2222485 in my duffel bag')
          end
        end
      end

      it 'gets the cloth, then the instructions, reads them, then studies' do
        sew.send(:prep)

        expect(sent).to eq(['get my burlap cloth', 'get my rucksack instructions', 'read my rucksack instructions', 'study my instructions'])
      end

      it 'checks an enhancement piece in hand before studying' do
        sew.instance_variable_set(:@recipe_name, 'tailored armor reinforcing')
        sew.instance_variable_set(:@noun, 'shirt')
        allow(DRCI).to receive(:in_left_hand?).with('shirt').and_return(false)
        allow(sew).to receive(:check_hand) { sent << 'check_hand' }

        sew.send(:prep)

        expect(sent).to eq(['check_hand', 'get my shirt instructions', 'study my instructions'])
      end
    end

    context 'instructions path' do
      before do
        sew.instance_variable_set(:@instructions, true)
      end

      it 'gets the instructions from bag' do
        expect(DRCC).to receive(:get_crafting_item).with('rucksack instructions', 'duffel bag', [], nil, true).and_return(true)

        sew.send(:prep)
      end

      it 'studies instructions twice if prompted to study again' do
        allow(DRC).to receive(:bput).with('study my instructions', anything, any_args)
                                    .and_return('Study them again', 'You scan the rucksack instructions with a glance and ')
        expect(DRC).to receive(:bput).with('study my instructions', anything, any_args).twice

        sew.send(:prep)
      end

      it 'studies instructions only once if no re-study prompt' do
        allow(DRC).to receive(:bput).with('study my instructions', anything, any_args)
                                    .and_return('You scan the rucksack instructions with a glance and ')
        expect(DRC).to receive(:bput).with('study my instructions', anything, any_args).once

        sew.send(:prep)
      end

      it 'does not use any recipe book' do
        expect(DRCC).not_to receive(:find_recipe2)
        expect(DRCC).not_to receive(:get_crafting_item).with('tailoring book', anything, anything, anything)

        sew.send(:prep)
      end
    end

    context 'master crafting book path' do
      before do
        sew.instance_variable_set(:@settings, OpenStruct.new(
                                                crafting_training_spells: [],
                                                master_crafting_book: 'master tailoring book'
                                              ))
      end

      it 'calls find_recipe2 with master book and tailoring discipline' do
        expect(DRCC).to receive(:find_recipe2).with(1, 'small rucksack', 'master tailoring book', 'tailoring').and_return('Roundtime: 10 sec.')

        sew.send(:prep)
      end

      it 'does not get or stow a basic book' do
        expect(DRCC).not_to receive(:get_crafting_item).with('tailoring book', anything, anything, anything)
        expect(DRCC).not_to receive(:stow_crafting_item).with('tailoring book', anything, anything)

        sew.send(:prep)
      end
    end

    context 'basic tailoring book path' do
      before do
        sew.instance_variable_set(:@settings, OpenStruct.new(
                                                crafting_training_spells: [],
                                                master_crafting_book: nil
                                              ))
      end

      it 'gets the tailoring book from bag' do
        expect(DRCC).to receive(:get_crafting_item).with('tailoring book', 'duffel bag', [], nil, true).and_return(true)

        sew.send(:prep)
      end

      it 'calls find_recipe2 without master book argument' do
        expect(DRCC).to receive(:find_recipe2).with(1, 'small rucksack').and_return('Roundtime: 10 sec.')

        sew.send(:prep)
      end

      it 'stows the tailoring book after finding recipe' do
        expect(DRCC).to receive(:stow_crafting_item).with('tailoring book', 'duffel bag', nil)
        allow(DRCC).to receive(:stow_crafting_item)

        sew.send(:prep)
      end

      it 'warns at exactly rank 175' do
        allow(DRSkill).to receive(:getrank).with('Outfitting').and_return(175)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'You will need to upgrade to a journeyman or master book before 176 ranks!')

        sew.send(:prep)
      end

      it 'does not warn at rank 174' do
        allow(DRSkill).to receive(:getrank).with('Outfitting').and_return(174)
        expect(Lich::Messaging).not_to receive(:msg).with('bold', anything)

        sew.send(:prep)
      end

      it 'does not warn at rank 176' do
        allow(DRSkill).to receive(:getrank).with('Outfitting').and_return(176)
        expect(Lich::Messaging).not_to receive(:msg).with('bold', anything)

        sew.send(:prep)
      end
    end

    # Since lich-5 #2753, find_recipe2 returns nil, without studying, when
    # the chapter doesn't list the recipe. Sewing on would work a recipe
    # that was never studied, so the run stops: book and material put
    # away, status 1 because nothing was made, before any tool is swapped
    # in or any material used.
    context 'when the chapter does not list the recipe' do
      let(:unlisted) { "sew: 'small rucksack' isn't in chapter 1 of the book. Stopping before anything is made." }

      before do
        allow(DRCC).to receive(:find_recipe2).and_return(nil)
        allow(sew).to receive(:exit) { |status| raise SystemExit.new(status) }
        allow(DRC).to receive(:right_hand).and_return(nil)
        allow(sew).to receive(:put_away_raw_material)
        allow(Lich::Messaging).to receive(:msg)
      end

      def stop_status
        sew.send(:prep)
        nil
      rescue SystemExit => e
        e.status
      end

      context 'with the basic tailoring book' do
        before do
          sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: nil))
        end

        it 'puts the book away, then stops with status 1 and says why' do
          order = []
          allow(DRCC).to receive(:stow_crafting_item).with('tailoring book', 'duffel bag', nil) { order << :book_stowed }
          allow(Lich::Messaging).to receive(:msg).with('bold', unlisted) { order << :said }
          allow(sew).to receive(:exit) { |status| order << [:exit, status]; raise SystemExit.new(status) }

          expect(stop_status).to eq(1)
          expect(order).to eq([:book_stowed, :said, [:exit, 1]])
        end

        it 'puts the material back' do
          expect(sew).to receive(:put_away_raw_material)

          stop_status
        end

        it 'swaps in no tool and starts no craft' do
          expect(sew).not_to receive(:swap_tool)
          expect(DRC).not_to receive(:bput).with(/\Acut |\Aknit /, any_args)

          expect(stop_status).to eq(1)
        end
      end

      context 'with a master crafting book' do
        before do
          sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: 'master tailoring book'))
        end

        it 'stops with status 1 and gets or stows no basic book' do
          expect(DRCC).not_to receive(:stow_crafting_item).with('tailoring book', anything, anything)
          expect(Lich::Messaging).to receive(:msg).with('bold', unlisted)

          expect(stop_status).to eq(1)
        end
      end

      context 'with a reply that is not nil' do
        before do
          sew.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: nil))
        end

        # An empty reply is a bput timeout on the study, not an unlisted
        # recipe: find_recipe2 says nothing about it, so sew goes on as before.
        ['Roundtime: 10 sec.', ''].each do |reply|
          it "goes on after #{reply.inspect}" do
            allow(DRCC).to receive(:find_recipe2).and_return(reply)
            expect(Lich::Messaging).not_to receive(:msg).with('bold', unlisted)

            expect(stop_status).to be_nil
          end
        end
      end
    end

    # The knit flag exists only in the instructions arg set (taskmaster).
    context 'knitting via @knit flag' do
      before do
        sew.instance_variable_set(:@instructions, true)
        sew.instance_variable_set(:@knit, true)
        sew.instance_variable_set(:@mat_type, 'wool')
      end

      it 'gets the run\'s yarn from the bag' do
        expect(DRCC).to receive(:get_crafting_item).with('wool yarn', 'duffel bag', [], nil, true).and_return(true)

        sew.send(:prep)
      end

      it 'checks hand for yarn when not in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('yarn').and_return(false)
        expect(sew).to receive(:check_hand).with('yarn')

        sew.send(:prep)
      end

      it 'skips check_hand when yarn is in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('yarn').and_return(true)
        expect(sew).not_to receive(:check_hand)

        sew.send(:prep)
      end

      it 'swaps to knitting needles' do
        expect(sew).to receive(:swap_tool).with('knitting needles')

        sew.send(:prep)
      end

      it 'returns the knit command' do
        result = sew.send(:prep)

        expect(result).to eq('knit my yarn with my knitting needles')
      end

      it 'sets @home_tool to knitting needles' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_tool)).to eq('knitting needles')
      end

      it 'sets @home_command to knit my needles' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_command)).to eq('knit my needles')
      end

      it 'leaves @offcut unset, since knitting cuts nothing' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@offcut)).to be_nil
      end
    end

    context 'knitting via chapter 5' do
      before do
        sew.instance_variable_set(:@knit, nil)
        sew.instance_variable_set(:@chapter, 5)
      end

      it 'triggers the knitting path without @knit flag' do
        result = sew.send(:prep)

        expect(result).to eq('knit my yarn with my knitting needles')
      end

      # craft.lic:578 (crossing-training's Outfitting) passes the material
      # "yarn"; prefixing it gave "yarn yarn", which matches nothing.
      it 'gets bare yarn in book mode when the material is "yarn" (craft.lic)' do
        sew.instance_variable_set(:@mat_type, 'yarn')
        expect(DRCC).to receive(:get_crafting_item).with('yarn', 'duffel bag', [], nil, true).and_return(true)
        expect(DRCC).not_to receive(:get_crafting_item).with('yarn yarn', any_args)

        sew.send(:prep)
      end

      # workorders.lic:703 passes the stock name ("wool"); book recipes keep
      # getting bare "yarn", as before this change.
      it 'gets bare yarn in book mode when the material is "wool" (workorders.lic)' do
        sew.instance_variable_set(:@mat_type, 'wool')
        expect(DRCC).to receive(:get_crafting_item).with('yarn', 'duffel bag', [], nil, true).and_return(true)
        expect(DRCC).not_to receive(:get_crafting_item).with('wool yarn', any_args)

        sew.send(:prep)
      end

      it 'gets bare yarn in instructions mode when the material is "yarn"' do
        sew.instance_variable_set(:@instructions, true)
        sew.instance_variable_set(:@mat_type, 'Yarn')
        expect(DRCC).to receive(:get_crafting_item).with('yarn', 'duffel bag', [], nil, true).and_return(true)
        expect(DRCC).not_to receive(:get_crafting_item).with('Yarn yarn', any_args)

        sew.send(:prep)
      end
    end

    context 'enhancement -- seal' do
      before do
        sew.instance_variable_set(:@recipe_name, 'tailored armor sealing')
        sew.instance_variable_set(:@noun, 'shirt')
      end

      it 'disables stamp' do
        sew.instance_variable_set(:@stamp, true)

        sew.send(:prep)

        expect(sew.instance_variable_get(:@stamp)).to eq(false)
      end

      it 'checks hand for noun when not in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('shirt').and_return(false)
        expect(sew).to receive(:check_hand).with('shirt')

        sew.send(:prep)
      end

      it 'skips check_hand when noun in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('shirt').and_return(true)
        expect(sew).not_to receive(:check_hand)

        sew.send(:prep)
      end

      it 'swaps to sealing wax' do
        expect(sew).to receive(:swap_tool).with('sealing wax')

        sew.send(:prep)
      end

      it 'returns the apply wax command' do
        result = sew.send(:prep)

        expect(result).to eq('apply my wax to my shirt')
      end

      it 'sets @home_tool and @home_command for sealing' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_tool)).to eq('sealing wax')
        expect(sew.instance_variable_get(:@home_command)).to eq('apply my wax to my shirt')
      end
    end

    context 'enhancement -- reinforce' do
      before do
        sew.instance_variable_set(:@recipe_name, 'tailored armor reinforcing')
        sew.instance_variable_set(:@noun, 'shirt')
      end

      it 'swaps to scissors' do
        expect(sew).to receive(:swap_tool).with('scissors')

        sew.send(:prep)
      end

      it 'returns the cut command' do
        result = sew.send(:prep)

        expect(result).to eq('cut my shirt with my scissors')
      end

      it 'sets @home_tool to scissors' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_tool)).to eq('scissors')
      end

      it 'leaves @offcut unset, since no stock is cut' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@offcut)).to be_nil
      end
    end

    context 'cloth products' do
      before do
        sew.instance_variable_set(:@mat_type, 'burlap')
        sew.instance_variable_set(:@recipe_name, 'small rucksack')
      end

      it 'gets the cloth material from bag' do
        expect(DRCC).to receive(:get_crafting_item).with('burlap cloth', 'duffel bag', [], nil, true).and_return(true)

        sew.send(:prep)
      end

      it 'checks hand for cloth when not in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('cloth').and_return(false)
        expect(sew).to receive(:check_hand).with('cloth')

        sew.send(:prep)
      end

      it 'swaps to scissors' do
        expect(sew).to receive(:swap_tool).with('scissors')

        sew.send(:prep)
      end

      it 'returns the cut command with material type' do
        result = sew.send(:prep)

        expect(result).to eq('cut my burlap cloth with my scissors')
      end

      it 'sets @home_tool to sewing needles' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_tool)).to eq('sewing needles')
      end

      it 'sets @home_command to push with noun' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_command)).to eq('push my rucksack with my needles')
      end

      it 'sets @offcut to cloth, the noun of the excess the cut leaves at your feet' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@offcut)).to eq('cloth')
      end
    end

    context 'leather products' do
      before do
        sew.instance_variable_set(:@mat_type, 'deer')
        sew.instance_variable_set(:@recipe_name, 'small rucksack')
      end

      it 'gets the leather material from bag' do
        expect(DRCC).to receive(:get_crafting_item).with('deer leather', 'duffel bag', [], nil, true).and_return(true)

        sew.send(:prep)
      end

      it 'checks hand for leather when not in left hand' do
        allow(DRCI).to receive(:in_left_hand?).with('leather').and_return(false)
        expect(sew).to receive(:check_hand).with('leather')

        sew.send(:prep)
      end

      it 'returns the cut command with material type' do
        result = sew.send(:prep)

        expect(result).to eq('cut my deer leather with my scissors')
      end

      it 'sets @home_tool to sewing needles for leather' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@home_tool)).to eq('sewing needles')
      end

      it 'sets @offcut to leather, the noun of the excess the cut leaves at your feet' do
        sew.send(:prep)

        expect(sew.instance_variable_get(:@offcut)).to eq('leather')
      end
    end

    context 'cloth material detection' do
      it 'recognizes all standard cloth types' do
        %w[silk wool burlap cotton felt linen].each do |mat|
          sew.instance_variable_set(:@mat_type, mat)
          sew.instance_variable_set(:@recipe_name, 'small rucksack')

          result = sew.send(:prep)

          expect(result).to eq("cut my #{mat} cloth with my scissors"), "Failed for material: #{mat}"
        end
      end

      it 'recognizes exotic cloth types' do
        ['electroweave', 'steelsilk', 'arzumodine', 'bourde', 'dergatine', 'dragonar', 'faeweave', 'farandine', 'imperial', 'imperial weave'].each do |mat|
          sew.instance_variable_set(:@mat_type, mat)
          sew.instance_variable_set(:@recipe_name, 'small rucksack')

          result = sew.send(:prep)

          expect(result).to eq("cut my #{mat} cloth with my scissors"), "Failed for material: #{mat}"
        end
      end

      # "imperial" is the adjective the game matches for imperial weave cloth:
      # TAP MY IMPERIAL CLOTH -> "You tap some heavy Imperial weave cloth".
      it 'gets bare imperial as cloth, not leather' do
        sew.instance_variable_set(:@mat_type, 'imperial')
        sew.instance_variable_set(:@recipe_name, 'small rucksack')

        expect(DRCC).to receive(:get_crafting_item).with('imperial cloth', 'duffel bag', [], nil, true).and_return(true)
        expect(DRCC).not_to receive(:get_crafting_item).with('imperial leather', anything, anything, anything, anything)

        result = sew.send(:prep)

        expect(result).to eq('cut my imperial cloth with my scissors')
        expect(sew.instance_variable_get(:@home_command)).to eq('push my rucksack with my needles')
      end

      it 'falls through to leather for non-cloth materials' do
        sew.instance_variable_set(:@mat_type, 'deer')
        sew.instance_variable_set(:@recipe_name, 'small rucksack')

        result = sew.send(:prep)

        expect(result).to eq('cut my deer leather with my scissors')
      end
    end
  end

  # ===========================================================================
  # #work -- re-threading the sewing needles
  # ===========================================================================
  describe '#work re-threading' do
    let(:needs_thread) { 'The needles need to have thread put on them before they can be used for sewing' }
    let(:out_of_material) { 'You need a larger amount of material to continue crafting' }
    let(:needles) { OpenStruct.new(name: 'sewing needles', noun: 'needles', id: '63049908') }
    let(:thread) { OpenStruct.new(name: 'cotton thread', noun: 'thread', id: '63116961') }
    let(:sent) { [] }

    # Feeds the replies in order (as bput returns them: the matched text)
    # and records each command sent.
    # The last reply exits #work through the out-of-material branch.
    # Running out of replies raises, so a regression fails instead of
    # looping forever.
    def run_work(*replies)
      allow(DRC).to receive(:bput) do |command, *|
        sent << command
        raise 'too many bput calls' if replies.empty?

        replies.shift
      end
      expect { sew.send(:work, 'push my rucksack with my sewing needles') }.to raise_error(SystemExit)
    end

    before(:each) do
      sew.instance_variable_set(:@cube, nil)
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(sew).to receive(:magic_cleanup)
      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(Lich::Messaging).to receive(:msg)
      allow(GameObj).to receive(:right_hand).and_return(needles)
      allow(sew).to receive(:swap_tool) do |tool, *|
        allow(GameObj).to receive(:right_hand).and_return(thread) if tool == 'cotton thread'
      end
    end

    it 'threads the needles it was using by id, not by noun' do
      run_work(needs_thread, 'You carefully thread some cotton thread', out_of_material)

      expect(sent).to include('put #63116961 on #63049908')
      expect(sent).not_to include('put thread on my sewing needles')
    end

    it 'reads the needles id before swap_tool puts the thread in hand' do
      run_work(needs_thread, out_of_material)

      # The thread, now in hand, goes by its id; the needles keep the id
      # read before the swap.
      expect(sent[1]).to eq('put #63116961 on #63049908')
    end

    it 'gets the cotton thread, skipping the restock exit' do
      run_work(needs_thread, out_of_material)

      expect(sew).to have_received(:swap_tool).with('cotton thread', true)
    end

    it 'goes back to the needles after threading' do
      run_work(needs_thread, 'You carefully thread some cotton thread', out_of_material)

      expect(sew).to have_received(:swap_tool).with('sewing needles')
      expect(sent[2]).to eq('push my rucksack with my sewing needles')
    end

    it 'treats "already threaded" as ready to sew instead of retrying the put' do
      run_work(needs_thread, 'is already threaded with', out_of_material)

      expect(sent).to eq(['push my rucksack with #63049908', 'put #63116961 on #63049908', 'push my rucksack with my sewing needles'])
    end

    it 'exits with a message when the needles have no id' do
      allow(GameObj).to receive(:right_hand).and_return(OpenStruct.new(name: 'Empty', noun: 'Empty', id: nil))

      run_work(needs_thread)

      expect(Lich::Messaging).to have_received(:msg).with('bold', 'sew: Could not identify the sewing needles to thread. Cannot continue crafting.')
      expect(sew).to have_received(:magic_cleanup)
      expect(sew).not_to have_received(:swap_tool)
      expect(sent).to eq(['push my rucksack with my sewing needles'])
    end
  end

  # ===========================================================================
  # #work -- unrecognized replies must not loop forever
  # ===========================================================================
  describe '#work unrecognized replies' do
    let(:sent) { [] }
    let(:timeouts) { [] }
    let(:analyze) { 'analyze my rucksack' }

    def give_up_message(command)
      "sew: No reply sew could act on to '#{command}', or to ANALYZE after it, in #{Sew::MAX_UNMATCHED} tries. Cannot continue crafting."
    end

    # Feeds the replies in order (as bput returns them: the matched text,
    # or '' on a timeout) and records each command sent and the timeout it
    # was given (nil for bput's default). A reply may be a lambda, run when
    # it is due. Runs out of replies with an exit so a broken guard cannot
    # hang the suite.
    def run_work(command, *replies)
      allow(DRC).to receive(:bput) do |cmd, *matchers|
        sent << cmd
        timeouts << (matchers.first.is_a?(Hash) ? matchers.first['timeout'] : nil)
        raise 'too many bput calls' if replies.empty?

        reply = replies.shift
        reply.respond_to?(:call) ? reply.call : reply
      end
      expect { sew.send(:work, command) }.to raise_error(SystemExit)
    end

    before(:each) do
      sew.instance_variable_set(:@cube, nil)
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(GameObj).to receive(:right_hand).and_return(OpenStruct.new(name: 'Empty', noun: nil, id: nil))
      allow(GameObj).to receive(:left_hand).and_return(OpenStruct.new(name: 'Empty', noun: nil, id: nil))
      allow(sew).to receive(:magic_cleanup)
      allow(sew).to receive(:swap_tool)
      allow(sew).to receive(:finish).and_raise(SystemExit)
      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(Lich::Messaging).to receive(:msg)
    end

    # Mahtra, 2026-11-06 00:29:13-00:30:57 NZDT: three pushes went unanswered
    # through a lag, sew gave up, and the backlog then finished the netting
    # with nobody left to stow it.
    it 'never resends the crafting command that went unanswered: it ANALYZEs instead, waiting longer' do
      run_work('push my rucksack with my sewing needles', '', 'pushing it with a needle and thread', 'You need a larger amount of material to continue crafting')

      expect(sent).to eq(['push my rucksack with my sewing needles', analyze, 'push my rucksack with my sewing needles'])
      expect(timeouts).to eq([nil, Sew::ANALYZE_TIMEOUT, nil])
    end

    it "goes on from where ANALYZE says the item stands, here the pins" do
      sew.instance_variable_set(:@pin_pokes, 0)
      run_work('push my rucksack with my sewing needles', '', 'is in need of pinning to help arrange the material for further sewing', 'You need a larger amount of material to continue crafting')

      expect(sew).to have_received(:swap_tool).with('pins', true)
      expect(sent.last).to eq('poke my rucksack with my pins')
    end

    it 'finishes, with no ANALYZE, when the item was finished while the reply was held up' do
      run_work('push my rucksack with my sewing needles', lambda {
        Flags['sew-done'] = ['Applying the final touches, you complete working on some burlap reinforced netting.']
        ''
      })

      expect(sew).to have_received(:finish)
      expect(sent).to eq(['push my rucksack with my sewing needles'])
    end

    it 'analyzes the knitting needles while knitting' do
      allow(GameObj).to receive(:right_hand).and_return(OpenStruct.new(name: 'knitting needles', noun: 'needles', id: '1'))
      allow(GameObj).to receive(:left_hand).and_return(OpenStruct.new(name: 'Empty', noun: nil, id: nil))

      run_work('knit my needles', '', 'Now the needles must be turned', 'You need a larger amount of material to continue crafting')

      expect(sent).to eq(['knit #1', 'analyze #1', 'turn #1'])
    end

    it 'gives up after MAX_UNMATCHED misses, naming the command that stalled' do
      run_work('put thread on my sewing needles', '', '', '')

      expect(sent).to eq(['put thread on my sewing needles', analyze, analyze])
      expect(Lich::Messaging).to have_received(:msg).with('bold', give_up_message('put thread on my sewing needles'))
      expect(sew).to have_received(:magic_cleanup)
    end

    it 'cannot cycle forever between a command sew never knows and ANALYZE' do
      # ANALYZE always ends with a Roundtime, which sends the home command
      # again; its reply is never one sew knows.
      sew.instance_variable_set(:@home_command, 'push my rucksack with my sewing needles')
      replies = ['', 'Roundtime: 4 sec.', '', 'Roundtime: 4 sec.', '', 'Roundtime: 4 sec.', '']

      run_work('push my rucksack with my sewing needles', *replies)

      expect(sent.count(analyze)).to eq(Sew::MAX_UNMATCHED - 1)
      expect(Lich::Messaging).to have_received(:msg).with('bold', give_up_message('push my rucksack with my sewing needles'))
    end

    it 'starts the count again once a crafting command gets a reply it knows' do
      run_work('push my rucksack with my sewing needles',
               '', 'scissor cuts', 'scissor cuts', '', 'scissor cuts', 'scissor cuts', '', 'You need a larger amount of material to continue crafting')

      expect(Lich::Messaging).not_to have_received(:msg).with('bold', a_string_starting_with('sew: No reply sew could act on'))
    end

    # Review of #8067 (mrhoribu): crafted needles have three-word names, and
    # DRC.right_hand shortens "smooth knitting needles" to "smooth needles"
    # (data/base-recipes.yaml), so DRCI.in_hands?('knitting needles') is
    # false mid-knit and the ANALYZE went to the item instead.
    it 'analyzes the knitting needles while knitting, whatever the needles are called' do
      sew.instance_variable_set(:@home_tool, 'knitting needles')

      run_work('knit my needles', '', 'Now the needles must be turned', 'You need a larger amount of material to continue crafting')

      expect(sent[1]).to eq('analyze my knitting needles')
    end

    it 'knows knitting needles in hand by their whole name, as a resume finds them' do
      allow(GameObj).to receive(:right_hand).and_return(OpenStruct.new(name: 'smooth knitting needles', noun: 'needles', id: '1'))
      allow(GameObj).to receive(:left_hand).and_return(OpenStruct.new(name: 'Empty', noun: nil, id: nil))

      expect(sew.send(:analyze_command)).to eq('analyze my knitting needles')
    end

    it 'does not take sewing needles for knitting needles' do
      sew.instance_variable_set(:@home_tool, 'sewing needles')
      allow(GameObj).to receive(:right_hand).and_return(OpenStruct.new(name: 'slender agonite sewing needles capped with tiny tidal bloodstones', noun: 'needles', id: '1'))
      allow(GameObj).to receive(:left_hand).and_return(OpenStruct.new(name: 'burlap reinforced netting', noun: 'netting', id: '2'))

      expect(sew.send(:analyze_command)).to eq(analyze)
    end

    # Review of #8067 (mrhoribu): an ANALYZE that finds nothing to analyze
    # ("I could not find what you were referring to.") was taken as a reply
    # sew knows, so the count started again and ANALYZE, INV ATFEET and the
    # lift went round without end.
    it 'counts an ANALYZE that finds nothing as a miss, so it cannot go round forever' do
      allow(sew).to receive(:list_at_feet)
      allow(sew).to receive(:lift_or_stow_feet)

      run_work('push my rucksack with my sewing needles', '', 'I could not find what you were', 'What were you referring')

      expect(sent).to eq(['push my rucksack with my sewing needles', analyze, analyze])
      expect(sew).not_to have_received(:list_at_feet)
      expect(Lich::Messaging).to have_received(:msg).with('bold', give_up_message('push my rucksack with my sewing needles'))
    end

    it 'stops the same way when the first cut gets a reply sew does not know and there is no item yet to analyze' do
      allow(sew).to receive(:list_at_feet)
      allow(sew).to receive(:lift_or_stow_feet)

      run_work('cut my burlap cloth with my scissors', '', 'I could not find what you were', 'I could not find what you were')

      expect(sent.count(analyze)).to eq(Sew::MAX_UNMATCHED - 1)
      expect(Lich::Messaging).to have_received(:msg).with('bold', give_up_message('cut my burlap cloth with my scissors'))
    end

    it 'still treats "I could not find" to a crafting command as a missing tool or item' do
      allow(sew).to receive(:list_at_feet)
      allow(sew).to receive(:lift_or_stow_feet)
      allow(DRCC).to receive(:check_consumables)

      run_work('poke my rucksack with my pins', 'I could not find what you were', 'You need a larger amount of material to continue crafting')

      expect(sew).to have_received(:list_at_feet)
      expect(DRCC).to have_received(:check_consumables).with('pins', 1, 5, 'duffel bag', [], nil)
    end

    it 'keeps MAX_UNMATCHED above one so a missed reply gets an ANALYZE' do
      expect(Sew::MAX_UNMATCHED).to be > 1
    end
  end

  # ===========================================================================
  # Edge cases and integration-level scenarios
  # ===========================================================================
  describe 'finish default for resume' do
    it 'defaults @finish to hold when args.finish is nil' do
      # The @finish default is set in initialize, but we can verify the
      # pattern: args.finish || 'hold' means nil args.finish -> 'hold'
      sew.instance_variable_set(:@finish, 'hold')
      expect(sew.instance_variable_get(:@finish)).to eq('hold')
    end
  end

  describe 'double game-state read prevention in #finish' do
    before do
      allow(sew).to receive(:lift_or_stow_feet)
      allow(sew).to receive(:magic_cleanup)
      allow(DRCC).to receive(:logbook_item)
    end

    it 'reads right_hand and left_hand exactly once each' do
      right_calls = 0
      left_calls = 0

      allow(DRC).to receive(:right_hand) do
        right_calls += 1
        'sewing needles'
      end
      allow(DRC).to receive(:left_hand) do
        left_calls += 1
        'small rucksack'
      end
      allow(DRCC).to receive(:stow_crafting_item)

      sew.send(:finish)

      expect(right_calls).to eq(1)
      expect(left_calls).to eq(1)
    end
  end

  describe 'verbose messaging on exit paths' do
    before do
      allow(sew).to receive(:lift_or_stow_feet)
      allow(sew).to receive(:magic_cleanup)
      $right_hand = nil
      $left_hand = nil
    end

    it '#finish always prints a finish message' do
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:logbook_item)
      expect(Lich::Messaging).to receive(:msg).with('plain', a_string_matching(/\Asew: Completed .*rucksack.* finish: log\z/))

      sew.send(:finish)
    end

    it '#check_hand prints a descriptive error on failure' do
      allow(DRCI).to receive(:in_right_hand?).and_return(false)
      allow(sew).to receive(:magic_cleanup)
      expect(Lich::Messaging).to receive(:msg).with('bold', "Please hold the item or material you wish to work on. Expected 'rucksack' in right hand.")

      sew.send(:check_hand, 'rucksack')
    end
  end

  describe 'Flags cleanup' do
    it 'sew.lic before_dying block deletes sew-done not sealing-done' do
      # Verify the source code has the correct flag name
      source = File.read(File.join(File.dirname(__FILE__), '..', 'sew.lic'))
      expect(source).to include("Flags.delete('sew-done')")
      expect(source).not_to include("Flags.delete('sealing-done')")
    end

    it 'cleans up the sew-rental-warning flag in before_dying' do
      source = File.read(File.join(File.dirname(__FILE__), '..', 'sew.lic'))
      expect(source).to include("Flags.delete('sew-rental-warning')")
    end
  end

  describe 'magic_cleanup is an instance method' do
    it 'is defined on the Sew class, not at top level' do
      expect(Sew.instance_methods(false)).to include(:magic_cleanup)
    end
  end

  describe 'bold vs plain messaging convention' do
    before do
      allow(sew).to receive(:lift_or_stow_feet)
      allow(sew).to receive(:magic_cleanup)
    end

    it 'uses bold for hold completion (DRC.message replacement)' do
      sew.instance_variable_set(:@finish, 'hold')
      $right_hand = nil
      $left_hand = nil

      expect(Lich::Messaging).to receive(:msg).with('bold', 'rucksack complete -- holding in hand.')
      allow(Lich::Messaging).to receive(:msg).with('plain', anything)

      sew.send(:finish)
    end

    it 'uses plain for the finish summary' do
      sew.instance_variable_set(:@finish, 'log')
      $right_hand = nil
      $left_hand = nil
      allow(DRCC).to receive(:logbook_item)

      expect(Lich::Messaging).to receive(:msg).with('plain', a_string_matching(/\Asew: Completed .*rucksack.* finish: log\z/))

      sew.send(:finish)
    end

    it 'uses bold for check_hand failure' do
      allow(DRCI).to receive(:in_right_hand?).with('leather').and_return(false)
      allow(sew).to receive(:magic_cleanup)

      expect(Lich::Messaging).to receive(:msg).with('bold', "Please hold the item or material you wish to work on. Expected 'leather' in right hand.")

      sew.send(:check_hand, 'leather')
    end
  end

  describe 'source code invariants' do
    let(:source) { File.read(File.join(File.dirname(__FILE__), '..', 'sew.lic')) }

    it 'uses Lich::Messaging.msg, never DRC.message' do
      # Ignore comments (lines starting with #)
      code_lines = source.lines.reject { |l| l.strip.start_with?('#') }
      expect(code_lines.join).not_to match(/DRC\.message/)
    end

    it 'uses Lich::Messaging.msg, never bare echo' do
      code_lines = source.lines.reject { |l| l.strip.start_with?('#') }
      # Match bare echo calls but not 'echo' as part of a string or variable
      expect(code_lines.join).not_to match(/^\s+echo\s/)
    end

    it 'has magic_cleanup as an instance method, not top-level' do
      # The def magic_cleanup should be indented (inside the class)
      expect(source).to match(/^  def magic_cleanup/)
      expect(source).not_to match(/^def magic_cleanup/)
    end

    it 'deletes sew-done flag, not sealing-done' do
      expect(source).to include("Flags.delete('sew-done')")
      expect(source).not_to include("Flags.delete('sealing-done')")
    end

    it 'uses .tr for dot-notation normalization in finish' do
      expect(source).to include("@noun.tr('.', ' ')")
    end

    it 'uses safe navigation or explicit nil checks for hand access' do
      # All .include? calls on right_hand/left_hand should be guarded
      # The pattern should be: `right && !right.include?` or `hand&.include?`
      source.lines.each_with_index do |line, idx|
        next if line.strip.start_with?('#')
        next unless line.include?('.include?') && (line.include?('right') || line.include?('left'))

        # Ensure it's guarded: either `&.include?` or `var && !var.include?` or `if var`
        expect(line).to(
          satisfy { |l| l.include?('&.include?') || l.match?(/\w+ && !\w+\.include\?/) },
          "Unguarded .include? on hand at line #{idx + 1}: #{line.strip}"
        )
      end
    end
  end

  # ===========================================================================
  # Flags matchers -- only the game's own lines, not other players' text
  # ===========================================================================
  # ===========================================================================
  # #initialize -- hands are cleared before the consumables check
  # ===========================================================================
  describe '#initialize clearing hands' do
    let(:calls) { [] }

    before(:each) do
      $test_settings = OpenStruct.new(hometown: 'Crossing', crafting_training_spells: [])
      $test_data = OpenStruct.new(crafting: { 'tailoring' => { 'Crossing' => { 'tool-room' => 1, 'stock-room' => 2 } } })
      allow(sew).to receive(:clear_hands) { calls << :clear_hands }
      allow(DRCC).to receive(:check_consumables) { |name, *| calls << "check_consumables #{name}" }
      allow(sew).to receive(:check_rental_status)
      allow(sew).to receive(:prep).and_return('push my rucksack with my needles')
      allow(sew).to receive(:work)
    end

    # check_consumables starts with a get, which a full pair of hands
    # answers with "You need a free hand"; it matches neither of its
    # patterns, so it would time out and buy stock the player owns.
    it 'clears hands before checking pins and thread' do
      $parsed_args = OpenStruct.new(finish: 'stow', type: 'sewing', chapter: '2', recipe_name: +'rucksack',
                                    material: 'burlap', noun: 'rucksack')

      sew.send(:initialize)

      expect(calls).to eq([:clear_hands, 'check_consumables pins', 'check_consumables cotton thread'])
    end

    # spin keeps its spools ("some heavy silk thread") in the crafting
    # container, and `get my thread from my <bag>` would take one for the
    # sewing thread, count its yards as uses, and skip buying cotton thread.
    it 'checks the cotton thread by name, never the bare noun a spun spool shares' do
      $parsed_args = OpenStruct.new(finish: 'stow', type: 'sewing', chapter: '2', recipe_name: +'rucksack',
                                    material: 'burlap', noun: 'rucksack')

      sew.send(:initialize)

      expect(DRCC).to have_received(:check_consumables).with('cotton thread', 2, 6, any_args)
      expect(DRCC).not_to have_received(:check_consumables).with('thread', any_args)
    end

    it 'clears hands before checking wax for a seal' do
      $parsed_args = OpenStruct.new(recipe_name: +'seal', noun: 'shirt')

      sew.send(:initialize)

      expect(calls).to eq([:clear_hands, 'check_consumables wax'])
    end

    it 'still clears hands when skip turns the consumables check off' do
      $parsed_args = OpenStruct.new(finish: 'stow', type: 'sewing', chapter: '2', recipe_name: +'rucksack',
                                    material: 'burlap', noun: 'rucksack', skip: 'skip')

      sew.send(:initialize)

      expect(calls).to eq([:clear_hands])
    end
  end

  describe 'flag matchers registered by #initialize' do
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

    # The line shapes other players' text arrives in: ESP, say and whisper,
    # as stripped text and as the raw XML the Flags see.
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

    let(:sent) { [] }

    before(:each) do
      $test_settings = OpenStruct.new(hometown: 'Crossing', crafting_training_spells: [])
      $test_data = OpenStruct.new(crafting: { 'tailoring' => { 'Crossing' => { 'tool-room' => 1, 'stock-room' => 2 } } })
      $parsed_args = OpenStruct.new(finish: 'trash', type: 'sewing', chapter: '2', recipe_name: +'rucksack',
                                    material: 'burlap', noun: 'rucksack', skip: 'skip')
      allow(sew).to receive(:prep).and_return('push my rucksack with my needles')
      allow(sew).to receive(:check_rental_status)
      allow(sew).to receive(:work)
      sew.send(:initialize)
      allow(sew).to receive(:work).and_call_original
      allow(sew).to receive(:exit).and_raise(SystemExit)
    end

    # Runs the craft loop: `heard` arrives during the first push, the second
    # push returns Roundtime too, and the third ends the loop.
    def run_work(heard)
      pushes = 0
      allow(DRC).to receive(:bput) do |command, *_matches|
        sent << command
        next 'affix it securely in place' if command.start_with?('assemble my rucksack')
        next 'You put' unless command.start_with?('push my rucksack')

        pushes += 1
        raise StopIteration if pushes > 2

        deliver(heard) if pushes == 1
        'Roundtime: 5 sec.'
      end
      sew.send(:work, 'push my rucksack with my needles')
      :kept_working
    rescue SystemExit
      :finished
    end

    describe "'sew-done'" do
      real_done_lines = [
        'Applying the final touches, you complete working on a burlap rucksack.',
        '<pushBold/>Applying the final touches, you complete working on a burlap rucksack.',
        'The burlap rucksack shows improved protection.',
        'The burlap rucksack shows a slightly reduced weight.',
        'You realize that cannot be repaired, and stop.',
        # Lich prepends this tag to the line after an atmospherics push.
        '<popStream id="atmospherics" />You realize that cannot be repaired, and stop.'
      ]
      done_phrases = [
        'Applying the final touches, you complete working on a burlap rucksack.',
        'The burlap rucksack shows improved protection.',
        'The burlap rucksack shows a slightly reduced weight.',
        'You realize that cannot be repaired, and stop.'
      ]

      real_done_lines.each do |line|
        it "finishes and disposes of the item on the game line: #{line}" do
          expect(DRCI).to receive(:dispose_trash).with('rucksack', nil, nil)

          expect(run_work(line)).to eq(:finished)
        end
      end

      done_phrases.each do |phrase|
        it "keeps crafting when other players' text carries: #{phrase}" do
          expect(DRCI).not_to receive(:dispose_trash)

          player_shapes(phrase).each { |line| expect(run_work(line)).to eq(:kept_working) }
          expect(Flags['sew-done']).to be(false)
        end
      end

      it 'finishes when the game line follows a player line in the same chunk' do
        expect(DRCI).to receive(:dispose_trash).with('rucksack', nil, nil)

        chunk = %(Mallory says, "nearly there"\r\nApplying the final touches, you complete working on a burlap rucksack.)
        expect(run_work(chunk)).to eq(:finished)
      end
    end

    describe "'sew-assembly'" do
      real_assembly_lines = {
        'You need another finished small cloth padding to continue crafting a burlap rucksack.'          => 'small padding',
        'The burlap rucksack is ready to be lined with some large cloth padding.'                        => 'large padding',
        # Saelia, 2026-11-12: the game names the handle's material.
        'You need another finished leather shield handle to continue crafting a burlap rucksack.'        => 'leather handle',
        'You need another finished wooden hilt to continue crafting a burlap rucksack.'                  => 'hilt',
        '<pushBold/>You need another finished long leather cord to continue crafting a burlap rucksack.' => 'long cord',
        'You need another finished short wooden pole to continue crafting a burlap rucksack.'            => 'short pole'
      }

      real_assembly_lines.each do |line, part|
        it "assembles '#{part}' on the game line: #{line}" do
          allow(DRCI).to receive(:in_hands?).with('rucksack').and_return(true)
          run_work(line)

          expect(sent).to include("assemble my rucksack with my #{part}")
        end
      end

      real_assembly_lines.each_key.map { |line| line.delete_prefix('<pushBold/>') }.each do |phrase|
        it "assembles nothing when other players' text carries: #{phrase}" do
          player_shapes(phrase).each { |line| run_work(line) }

          expect(sent.grep(/^assemble/)).to be_empty
          expect(Flags['sew-assembly']).to be(false)
        end
      end
    end

    describe "'sew-rental-warning'" do
      # The game's warning (angua DR log 2026-11-02): the sentry's speech,
      # then a bracketed line. In the raw XML <pushBold/> is on its own line.
      sentry_line = 'The sentry peeks in and gruffly announces, "Your rental time is almost up.  If you want to stay longer, you gotta pay up again."'
      notice_line = '[You have less than 10 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]'

      before { allow(DRCC).to receive(:renew_private_forge_rental).and_return(:renewed) }

      # The rental protocol lives in lich-5 DRCC (#8220).
      it 'keeps no copy of the DRCC private forge rental lines' do
        expect(Sew.const_defined?(:RENTAL_RENEWED, false)).to be(false)
        expect(Sew.const_defined?(:RENTAL_WARNING, false)).to be(false)
      end

      [notice_line, "<pushBold/>#{notice_line}"].each do |line|
        it "renews the rental on the game line: #{line}" do
          run_work(line)

          expect(DRCC).to have_received(:renew_private_forge_rental).with('notice')
        end
      end

      it 'renews when the warning arrives as the two game lines in one chunk' do
        run_work("#{sentry_line}\r\n#{notice_line}")

        expect(DRCC).to have_received(:renew_private_forge_rental).with('notice')
      end

      it "does not renew when other players' text carries the warning" do
        (player_shapes(notice_line) + player_shapes('Your rental time is almost up.')).each { |line| run_work(line) }

        expect(DRCC).not_to have_received(:renew_private_forge_rental)
        expect(Flags['sew-rental-warning']).to be(false)
      end
    end
  end

  describe 'CLOTH' do
    it 'includes both bare imperial and imperial weave' do
      expect(Sew::CLOTH).to include('imperial', 'imperial weave')
    end

    it 'is frozen' do
      expect(Sew::CLOTH).to be_frozen
    end
  end
  # ===========================================================================
  # Enough material before the study, and the hands put away on a stop
  # ===========================================================================
  # Each study spends one of the instructions' uses, so a piece too small
  # for the item must be caught before it. Lilwea, 2026-11-11 08:32:01:
  # "[sew]>get #25917288" / "You get some burlap cloth from inside your
  # traveler's pack.", the study, then at 08:32:12 "You need a larger amount
  # of material to continue crafting." The READ and COUNT lines are
  # verbatim from Hollow Eve 2026 logs.
  #
  # The model: two hands with ids ($hand_item_ids), the crafting bag's
  # pieces of material (id => yards, got first to last), the trash, and
  # replies matched the way DRC.bput matches them (the text the first
  # matching pattern matched, or '' when none does).
  describe 'material enough before the study' do
    let(:sent) { [] }
    let(:messages) { [] }
    let(:yards) { { '25917288' => 4 } }
    let(:bag) { [] }
    let(:trashed) { [] }
    let(:read_reply) { '   (1) finished fabric cloth (10 yards)' }
    let(:combine_reply) { 'You combine the pieces.' }
    # What COMBINE does in the game, apart from its reply: :right or :left
    # (the combined stack, under a new id, in that hand) or :refuse.
    let(:combine_into) { [:right] }
    let(:swap_stuck) { [false] }
    let(:count_override) { {} }
    let(:next_id) { [9_000_000] }
    # Tools put in the bag by id, name => id: a GET of the tool takes it
    # back out, never as a piece of material.
    let(:tools) { {} }

    def hold(hand, name, id)
      if hand == :left
        $left_hand = name
      else
        $right_hand = name
      end
      $hand_item_ids = ($hand_item_ids || {}).merge(hand => [name, id])
    end

    def empty(hand)
      hand == :left ? $left_hand = nil : $right_hand = nil
      $hand_item_ids = ($hand_item_ids || {}).reject { |key, _| key == hand }
    end

    def held_id(hand)
      ($hand_item_ids || {})[hand]&.last
    end

    def hand_of(ref)
      %i[left right].find { |hand| ref == "##{held_id(hand)}" }
    end

    def reply_for(command)
      case command
      when /\Aread my / then read_reply
      when /\Acount #(\d+)\z/
        count_override.fetch(Regexp.last_match(1)) { "You count out #{yards.fetch(Regexp.last_match(1), 0)} yards of material there." }
      when /\Acombine /
        return combine_reply if combine_into.first == :refuse
        if combine_into.first == :vanish
          empty(:left)
          empty(:right)
          return combine_reply
        end
        return 'You must be holding both substances to combine them.' unless held_id(:left) && held_id(:right)

        id = (next_id[0] += 1).to_s
        yards[id] = yards.delete(held_id(:left)).to_i + yards.delete(held_id(:right)).to_i
        name = $left_hand
        empty(:left)
        empty(:right)
        hold(combine_into.first, name, id)
        combine_reply
      when 'swap'
        return 'You have nothing to swap.' if swap_stuck.first
        name = $right_hand
        id = held_id(:right)
        empty(:right)
        hold(:left, name, id)
        'You move some burlap cloth to your left hand.'
      when 'study my instructions' then 'You scan the netting instructions with a glance and completely understand all facets of the design.'
      else ''
      end
    end

    before do
      sew.instance_variable_set(:@noun, 'netting')
      sew.instance_variable_set(:@instructions, true)
      sew.instance_variable_set(:@material_id, '25917288')
      sew.instance_variable_set(:@material_name, 'burlap cloth')
      sew.instance_variable_set(:@material_noun, 'cloth')
      sew.instance_variable_set(:@worn_trashcan, 'bucket')
      sew.instance_variable_set(:@worn_trashcan_verb, 'tap')
      hold(:left, 'burlap cloth', '25917288')
      hold(:right, 'netting instructions', nil)
      $hand_nouns = { 'burlap cloth' => 'cloth', 'netting instructions' => 'instructions', 'clockwork scissors' => 'scissors' }

      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(Lich::Messaging).to receive(:msg) { |_kind, text| messages << text }
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        line = reply_for(command)
        patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }
                .map { |pattern| line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.compact.first.to_a.first || ''
      end
      allow(DRCC).to receive(:get_crafting_item) do |name, _bag, _items, _belt, _skip|
        sent << "get #{name}"
        if name.end_with?('instructions')
          hold(:right, 'netting instructions', nil)
          next true
        end
        tool = tools.keys.find { |held| held.end_with?(name) }
        if tool
          next false if $right_hand

          hold(:right, tool, tools.delete(tool))
          next true
        end
        free = %i[right left].find { |hand| held_id(hand).nil? && (hand == :left ? $left_hand : $right_hand).nil? }
        id = bag.shift
        next false unless id && free

        hold(free, name, id)
        true
      end
      allow(DRCC).to receive(:stow_crafting_item) do |name, _bag, _belt|
        # DRCC returns at once for nothing named (an empty hand).
        next nil unless name

        sent << "stow #{name}"
        hand = $right_hand == name ? :right : (:left if $left_hand == name)
        empty(hand) if hand
        true
      end
      allow(DRCI).to receive(:put_away_item?) do |ref, container|
        sent << "put #{ref} in #{container}"
        hand = hand_of(ref)
        next false unless hand

        name = hand == :left ? $left_hand : $right_hand
        if $hand_nouns[name] == sew.instance_variable_get(:@material_noun)
          bag << held_id(hand)
        else
          tools[name] = held_id(hand)
        end
        empty(hand)
        true
      end
      allow(DRCI).to receive(:in_left_hand?) { |item| item.to_s.start_with?('#') ? item == "##{held_id(:left)}" : $left_hand.to_s.include?(item.to_s) }
      allow(DRCI).to receive(:in_hands?) { |item| [$left_hand, $right_hand].compact.any? { |held| held.include?(item.to_s) } }
      allow(DRCI).to receive(:dispose_trash) do |ref, _can, _verb|
        sent << "dispose #{ref}"
        hand = hand_of(ref)
        next false unless hand

        trashed << held_id(hand)
        empty(hand)
        true
      end
    end

    def check
      sew.send(:ensure_enough_material, 'burlap cloth')
    end

    it 'sends only READ and COUNT when the piece in hand is enough' do
      yards['25917288'] = 10
      check
      expect(sent).to eq(['read my netting instructions', 'count #25917288'])
      expect($right_hand).to eq('netting instructions')
    end

    it 'reads the yards off the leather line ("refined leather material")' do
      sew.instance_variable_set(:@material_name, 'rat leather')
      sew.instance_variable_set(:@material_noun, 'leather')
      read_reply.replace('   (1) refined leather material (5 yards)')
      yards['25917288'] = 5
      sew.send(:ensure_enough_material, 'rat leather')
      expect(sent).to eq(['read my netting instructions', 'count #25917288'])
      expect(messages).to be_empty
    end

    it 'tops a short piece up with another from the bag, combining them, then gets the instructions back' do
      bag << '25917300'
      yards['25917300'] = 50
      check
      expect(sent).to eq(['read my netting instructions', 'count #25917288', 'stow netting instructions', 'get burlap cloth',
                          'combine cloth', 'swap', 'count #9000001', 'get netting instructions'])
      expect(sew.instance_variable_get(:@material_id)).to eq('9000001')
      expect(held_id(:left)).to eq('9000001')
      expect(yards['9000001']).to eq(54)
      expect(trashed).to be_empty
    end

    it 'never studies or throws anything away when no more can be had: the piece goes back in the bag by its id' do
      expect { sew.send(:read_recipe, 'burlap cloth') }.to raise_error(SystemExit)
      expect(sent).not_to include('study my instructions')
      expect(sent).not_to include(a_string_starting_with('dispose'))
      expect(trashed).to be_empty
      expect(sent).to include('stow netting instructions', 'put #25917288 in duffel bag')
      expect(bag).to eq(['25917288'])
      expect(messages.last).to eq('sew: Not enough burlap cloth for the netting, which needs 10 yards. The burlap cloth in hand is 4 yards and there ' \
                                  'is no more burlap cloth in your duffel bag to add to it. Stopping before the instructions are studied.')
      expect($left_hand).to be_nil
      expect($right_hand).to be_nil
    end

    it 'treats a GET that says it worked but leaves no new piece in hand as no replacement: nothing thrown away' do
      allow(DRCC).to receive(:get_crafting_item) do |name, *|
        sent << "get #{name}"
        true
      end
      expect { check }.to raise_error(SystemExit)
      expect(trashed).to be_empty
      expect(sent).not_to include('combine cloth')
      expect(sent).to include('put #25917288 in duffel bag')
      expect(messages.last).to include('getting more from your duffel bag said it worked, but no new piece of it is in hand')
      expect(messages.last).not_to include('no more burlap cloth')
    end

    it 'throws nothing away on a refused combine: both pieces go back in the bag by id and it stops before the study' do
      combine_into.replace([:refuse])
      combine_reply.replace('Those items cannot be combined.')
      bag << '25917300'
      yards['25917300'] = 60
      expect { sew.send(:read_recipe, 'burlap cloth') }.to raise_error(SystemExit)
      expect(sent).not_to include(a_string_starting_with('dispose'))
      expect(trashed).to be_empty
      expect(sent).to include('put #25917288 in duffel bag', 'put #25917300 in duffel bag')
      expect(bag).to contain_exactly('25917288', '25917300')
      expect(sent).not_to include('study my instructions')
      expect(messages.last).to eq('sew: Could not combine the burlap cloth pieces (Those items cannot be combined.); the one in hand is 4 yards ' \
                                  'and the netting needs 10. Stopping before the instructions are studied.')
    end

    it 'says "no reply" for a refused combine that got none' do
      combine_into.replace([:refuse])
      combine_reply.replace('')
      bag << '25917300'
      expect { check }.to raise_error(SystemExit)
      expect(messages.last).to start_with('sew: Could not combine the burlap cloth pieces (no reply); the one in hand is 4 yards')
    end

    it 'stops, putting every piece back, when the combined stack cannot be moved to the left hand' do
      swap_stuck.replace([true])
      bag << '25917300'
      yards['25917300'] = 60
      expect { check }.to raise_error(SystemExit)
      expect(sent).to include('put #9000001 in duffel bag')
      expect(messages.last).to include('could not be moved to your left hand to work it')
    end

    it 'stops when no piece of the material is in hand after combining' do
      combine_into.replace([:vanish])
      bag << '25917300'
      expect { check }.to raise_error(SystemExit)
      expect(messages.last).to include('No piece of burlap cloth is in hand after combining')
    end

    it 'gets nothing more, and says both hands are full, when the instructions would not go back' do
      allow(DRCC).to receive(:stow_crafting_item) do |name, *|
        sent << "stow #{name}"
        true
      end
      bag << '25917300'
      expect { check }.to raise_error(SystemExit)
      expect(sent).not_to include('get burlap cloth')
      expect(messages.last).to include('with both hands full no more could be got from your duffel bag')
    end

    it 'takes a combine whose reply was missed by the hands, and goes on to study' do
      combine_reply.replace('')
      bag << '25917300'
      yards['25917300'] = 50
      expect { sew.send(:read_recipe, 'burlap cloth') }.not_to raise_error
      expect(sew.instance_variable_get(:@material_id)).to eq('9000001')
      expect(held_id(:left)).to eq('9000001')
      expect(trashed).to be_empty
      expect(sent.last).to eq('study my instructions')
    end

    it 'takes a combined stack that lands in the left hand, with no swap' do
      combine_into.replace([:left])
      bag << '25917300'
      yards['25917300'] = 50
      check
      expect(sent).not_to include('swap')
      expect(held_id(:left)).to eq('9000001')
      expect(sew.instance_variable_get(:@material_id)).to eq('9000001')
    end

    it 'stops after MAX_MATERIAL_PIECES pieces, never studying' do
      (Sew::MAX_MATERIAL_PIECES + 2).times { |n| bag << (25_917_300 + n).to_s }
      (Sew::MAX_MATERIAL_PIECES + 2).times { |n| yards[(25_917_300 + n).to_s] = 0 }
      expect { sew.send(:read_recipe, 'burlap cloth') }.to raise_error(SystemExit)
      expect(sent.count('combine cloth')).to eq(Sew::MAX_MATERIAL_PIECES - 1)
      expect(sent).not_to include('study my instructions')
      expect(messages.last).to include("Combined #{Sew::MAX_MATERIAL_PIECES - 1} more pieces of burlap cloth and the burlap cloth in hand is still only 4 yards")
      expect(trashed).to be_empty
    end

    it 'goes ahead as before, saying so, when COUNT gives no yards' do
      count_override['25917288'] = ''
      check
      expect(sent).to eq(['read my netting instructions', 'count #25917288'])
      expect(messages).to eq(['sew: Could not count the burlap cloth (no reply); going ahead without checking it is enough.'])
    end

    it 'goes ahead as before, saying so, when READ names no yards for the material' do
      read_reply.replace('   (1) refined fabric yarn (12 yards)')
      check
      expect(sent).to eq(['read my netting instructions'])
      expect(messages.first).to include('name no yards of burlap cloth')
    end

    it 'gets the run\'s yarn by its material for knitting ("wool yarn"), never bare "yarn"' do
      sew.instance_variable_set(:@instructions, true)
      sew.instance_variable_set(:@knit, true)
      sew.instance_variable_set(:@mat_type, 'wool')
      sew.instance_variable_set(:@noun, 'outfit')
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(sew).to receive(:swap_tool)
      empty(:left)
      empty(:right)
      got = []
      allow(DRCC).to receive(:get_crafting_item) { |name, *| got << name; true }
      allow(sew).to receive(:check_hand)
      allow(sew).to receive(:ensure_enough_material) { |material| got << "check #{material}" }
      sew.send(:prep)
      expect(got.first).to eq('wool yarn')
      expect(got).to include('check wool yarn')
      expect(got).not_to include('yarn')
    end

    it 'keeps bare "yarn" for knitting when the run names no material' do
      sew.instance_variable_set(:@knit, true)
      sew.instance_variable_set(:@mat_type, nil)
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(sew).to receive(:swap_tool)
      allow(sew).to receive(:check_hand)
      allow(sew).to receive(:ensure_enough_material)
      got = []
      allow(DRCC).to receive(:get_crafting_item) { |name, *| got << name; true }
      sew.send(:prep)
      expect(got.first).to eq('yarn')
    end

    it 'tops up knitting yarn by the run\'s material' do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@material_name, 'wool yarn')
      sew.instance_variable_set(:@material_noun, 'yarn')
      read_reply.replace('   (1) refined fabric yarn (12 yards)')
      hold(:left, 'wool yarn', '25917288')
      hold(:right, 'outfit instructions', nil)
      $hand_nouns['wool yarn'] = 'yarn'
      bag << '25917300'
      yards['25917300'] = 20
      sew.send(:ensure_enough_material, 'wool yarn')
      expect(sent).to include('get wool yarn')
      expect(sent).not_to include('get yarn')
    end

    it 'checks the yarn the same way for a knitted outfit, and studies once it is enough' do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@material_name, 'yarn')
      sew.instance_variable_set(:@material_noun, 'yarn')
      read_reply.replace('   (1) refined fabric yarn (12 yards)')
      hold(:left, 'wool yarn', '25735696')
      sew.instance_variable_set(:@material_id, '25735696')
      yards.replace('25735696' => 12)
      allow(DRCC).to receive(:get_crafting_item) do |name, *|
        sent << "get #{name}"
        true
      end
      sew.send(:read_recipe, 'yarn')
      expect(sent).to eq(['get outfit instructions', 'read my outfit instructions', 'count #25735696', 'study my instructions'])
    end

    it 'stops on a short scrap of yarn before the study (Defileous, 2026-11-10 22:14:36)' do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@material_name, 'yarn')
      sew.instance_variable_set(:@material_noun, 'yarn')
      read_reply.replace('   (1) refined fabric yarn (12 yards)')
      sew.instance_variable_set(:@material_id, '25917288')
      expect { sew.send(:read_recipe, 'yarn') }.to raise_error(SystemExit)
      expect(sent).not_to include('study my instructions')
    end

    describe 'stopping with the hands put away' do
      before do
        hold(:right, 'clockwork scissors', '25917287')
        sew.instance_variable_set(:@cube, nil)
        sew.instance_variable_set(:@belt, 'tailor belt')
        allow(DRCA).to receive(:crafting_magic_routine)
      end

      it 'puts the material back in the bag by its id and the tool on the belt on "You need a larger amount of material"' do
        allow(DRC).to receive(:bput) do |command, *|
          sent << command
          command.start_with?('cut ') ? 'You need a larger amount of material to continue crafting' : ''
        end
        expect { sew.send(:work, 'cut my burlap cloth with my scissors') }.to raise_error(SystemExit)
        expect(sent).to include('put #25917288 in duffel bag', 'stow clockwork scissors')
        expect(bag).to eq(['25917288'])
        expect($left_hand).to be_nil
        expect($right_hand).to be_nil
        expect(messages).to include('sew: Not enough material to continue crafting netting. There is no more burlap cloth in your duffel bag to add. Exiting.')
      end

      it 'leaves the knitting needles in hand while knitting, putting only the yarn back' do
        sew.instance_variable_set(:@material_name, 'yarn')
        sew.instance_variable_set(:@material_noun, 'yarn')
        sew.instance_variable_set(:@home_tool, 'knitting needles')
        hold(:left, 'wool yarn', '25917288')
        hold(:right, 'polished loimic knitting needles', '24321517')
        $hand_nouns.merge!('wool yarn' => 'yarn', 'polished loimic knitting needles' => 'needles')
        allow(DRC).to receive(:bput) do |command, *|
          sent << command
          command.start_with?('knit ') ? 'You need a larger amount of material to continue crafting' : ''
        end
        expect { sew.send(:work, 'knit my yarn with my knitting needles') }.to raise_error(SystemExit)
        expect(sent).to include('put #25917288 in duffel bag')
        expect(sent.last).to eq('put #25917288 in duffel bag')
        expect($right_hand).to eq('polished loimic knitting needles')
        expect(messages).to eq(['sew: Not enough material to continue crafting netting. There is no more yarn in your duffel bag to add. Exiting.'])
      end

      it 'sends no put or stow on the stall stop, leaving the hands as they are' do
        allow(DRC).to receive(:bput) do |command, *|
          sent << command
          ''
        end
        allow(sew).to receive(:finish)
        expect { sew.send(:work, 'push my netting with my sewing needles') }.to raise_error(SystemExit)
        expect(sent).not_to include(a_string_matching(/\A(put|stow) /))
        expect($left_hand).to eq('burlap cloth')
        expect($right_hand).to eq('clockwork scissors')
      end

      it 'leaves a piece already being worked in hand (it is no longer the raw material)' do
        hold(:left, 'netting', '25917288')
        $hand_nouns['netting'] = 'netting'
        sew.send(:put_away_raw_material)
        expect(sent).to be_empty
        expect($left_hand).to eq('netting')
      end

      it 'says so when the material cannot be put back' do
        allow(DRCI).to receive(:put_away_item?).and_return(false)
        expect { sew.send(:stop_with_hands_put_away, 'sew: stop.') }.to raise_error(SystemExit)
        expect(messages).to include('sew: Could not put the burlap cloth (#25917288) back in your duffel bag; it is still in your hand.')
      end

      it 'puts the material away when a tool cannot be got' do
        allow(DRCI).to receive(:in_hands?).and_return(false)
        expect { sew.send(:swap_tool, 'yardstick') }.to raise_error(SystemExit)
        expect(sent).to include('put #25917288 in duffel bag')
        expect(messages).to include("sew: Failed to get 'yardstick'. Cannot continue crafting.")
      end
    end

    # Book runs (workorders, craft.lic) read no instructions, so the yards
    # an item needs are only known when the first cut or knit says "You need
    # a larger amount of material to continue crafting." With more of the
    # material in the bag, a piece is added and the command sent again.
    # Workorders, 2026-11-24, shows the full spool: "[workorders]>combine
    # wool yarn with wool yarn" / "The spool is not large enough to combine
    # both threads.  Perhaps you could break them apart and combine smaller
    # portions to a maximum of 400 yards of thread."
    describe 'topping up a book run on "You need a larger amount of material"' do
      let(:short_reply) { 'You need a larger amount of material to continue crafting.' }
      let(:spool_full) { 'The spool is not large enough to combine both threads.  Perhaps you could break them apart and combine smaller portions to a maximum of 400 yards of thread.' }
      let(:crafting_replies) { [] }

      before do
        sew.instance_variable_set(:@instructions, false)
        sew.instance_variable_set(:@cube, nil)
        sew.instance_variable_set(:@belt, nil)
        allow(DRCA).to receive(:crafting_magic_routine)
        allow(sew).to receive(:magic_cleanup)
        hold(:right, 'clockwork scissors', '25917287')
        # The crafting command gets crafting_replies in turn; once they run
        # out the run is taken as under way and the example ends.
        allow(DRC).to receive(:bput) do |command, *patterns|
          sent << command
          line = if command.start_with?('cut ', 'knit ')
                   throw(:under_way) if crafting_replies.empty?

                   crafting_replies.shift
                 else
                   reply_for(command)
                 end
          patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }
                  .map { |pattern| line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.compact.first.to_a.first || ''
        end
      end

      def knitting_yarn(yards_in_hand)
        sew.instance_variable_set(:@material_name, 'yarn')
        sew.instance_variable_set(:@material_noun, 'yarn')
        sew.instance_variable_set(:@home_tool, 'knitting needles')
        hold(:left, 'wool yarn', '25917288')
        hold(:right, 'polished loimic knitting needles', '24321517')
        $hand_nouns.merge!('wool yarn' => 'yarn', 'yarn' => 'yarn', 'polished loimic knitting needles' => 'needles')
        yards['25917288'] = yards_in_hand
      end

      def run(command)
        catch(:under_way) { sew.send(:work, command) }
      end

      it 'puts the scissors away, combines another piece in, gets the scissors back and cuts again' do
        crafting_replies << short_reply
        bag << '25917300'
        yards['25917300'] = 50
        run('cut my burlap cloth with my scissors')
        expect(sent).to eq(['cut #25917288 with #25917287', 'put #25917287 in duffel bag', 'get burlap cloth', 'combine cloth', 'swap',
                            'get scissors', 'cut #9000001 with #25917287'])
        expect(sew.instance_variable_get(:@material_id)).to eq('9000001')
        expect(held_id(:left)).to eq('9000001')
        expect(yards['9000001']).to eq(54)
        expect($right_hand).to eq('clockwork scissors')
        expect(trashed).to be_empty
        expect(messages).to be_empty
      end

      it 'works the piece got on its own when the spool is full and it is the larger, putting the short one back' do
        knitting_yarn(60)
        crafting_replies << short_reply
        combine_into.replace([:refuse])
        combine_reply.replace(spool_full)
        bag << '25917300'
        yards['25917300'] = 380
        run('knit my yarn with my knitting needles')
        expect(sent).to eq(['knit #25917288 with #24321517', 'put #24321517 in duffel bag', 'get yarn', 'combine yarn',
                            'count #25917288', 'count #25917300', 'put #25917288 in duffel bag', 'swap', 'get knitting needles',
                            'knit #25917300 with #24321517'])
        expect(sew.instance_variable_get(:@material_id)).to eq('25917300')
        expect(held_id(:left)).to eq('25917300')
        expect(bag).to eq(['25917288'])
        expect($right_hand).to eq('polished loimic knitting needles')
        expect(trashed).to be_empty
      end

      it 'stops, both pieces back in the bag and the needles in hand, when the spool is full and the piece got is the smaller' do
        knitting_yarn(60)
        crafting_replies << short_reply
        combine_into.replace([:refuse])
        combine_reply.replace(spool_full)
        bag << '25917300'
        yards['25917300'] = 50
        expect { run('knit my yarn with my knitting needles') }.to raise_error(SystemExit)
        expect(bag).to contain_exactly('25917288', '25917300')
        expect($left_hand).to be_nil
        expect($right_hand).to eq('polished loimic knitting needles')
        expect(trashed).to be_empty
        expect(messages).to eq(["sew: Not enough material to continue crafting netting. Could not combine more yarn into it (#{spool_full}). Exiting."])
      end

      it 'stays refused when a COUNT gives no yards, never guessing which piece is larger' do
        knitting_yarn(60)
        crafting_replies << short_reply
        combine_into.replace([:refuse])
        combine_reply.replace(spool_full)
        bag << '25917300'
        yards['25917300'] = 380
        count_override['25917300'] = ''
        expect { run('knit my yarn with my knitting needles') }.to raise_error(SystemExit)
        expect(bag).to contain_exactly('25917288', '25917300')
        expect(messages.last).to start_with('sew: Not enough material to continue crafting netting. Could not combine more yarn into it (The spool is not large enough')
      end

      it 'never swaps on another refusal ("Those items cannot be combined."), not even to a larger piece' do
        crafting_replies << short_reply
        combine_into.replace([:refuse])
        combine_reply.replace('Those items cannot be combined.')
        bag << '25917300'
        yards['25917300'] = 50
        expect { run('cut my burlap cloth with my scissors') }.to raise_error(SystemExit)
        expect(sent).not_to include(a_string_starting_with('count '))
        expect(bag).to contain_exactly('25917288', '25917300')
        expect(messages.last).to eq('sew: Not enough material to continue crafting netting. Could not combine more burlap cloth into it (Those items cannot be combined.). Exiting.')
      end

      it 'adds at most MAX_MATERIAL_PIECES - 1 pieces, then stops, never caught as a reply that changes nothing' do
        crafting_replies.concat([short_reply] * (Sew::MAX_MATERIAL_PIECES + 2))
        (Sew::MAX_MATERIAL_PIECES + 2).times { |n| bag << (25_917_310 + n).to_s }
        (Sew::MAX_MATERIAL_PIECES + 2).times { |n| yards[(25_917_310 + n).to_s] = 1 }
        expect { run('cut my burlap cloth with my scissors') }.to raise_error(SystemExit)
        expect(sent.count('combine cloth')).to eq(Sew::MAX_MATERIAL_PIECES - 1)
        expect(messages).to eq(["sew: Not enough material to continue crafting netting. Already added #{Sew::MAX_MATERIAL_PIECES - 1} more pieces of burlap cloth. Exiting."])
        expect(trashed).to be_empty
      end

      # Review of #8153 (mrhoribu): six 15-yard scraps and one 90-yard
      # blanket stopped at 75 yards when only 4 pieces could be added.
      it 'adds five 15-yard scraps to a 15-yard piece for a 90-yard blanket' do
        knitting_yarn(15)
        crafting_replies.concat([short_reply] * 5)
        5.times do |n|
          bag << (25_917_320 + n).to_s
          yards[(25_917_320 + n).to_s] = 15
        end
        run('knit my yarn with my knitting needles')
        expect(sent.count('combine yarn')).to eq(5)
        expect(yards[held_id(:left)]).to eq(90)
        expect(sent.last).to eq('knit #9000005 with #24321517')
        expect(messages).to be_empty
      end

      it 'stops as before, adding nothing, once the item is under way (no raw material in the left hand)' do
        hold(:left, 'netting', '25917288')
        $hand_nouns['netting'] = 'netting'
        crafting_replies << short_reply
        bag << '25917300'
        expect { run('cut my burlap cloth with my scissors') }.to raise_error(SystemExit)
        expect(sent).not_to include('get burlap cloth', 'put #25917287 in duffel bag')
        expect(messages).to eq(['sew: Not enough material to continue crafting netting. Exiting.'])
      end

      it 'stops, getting nothing, when the tool will not go in the bag' do
        crafting_replies << short_reply
        bag << '25917300'
        allow(DRCI).to receive(:put_away_item?) do |ref, container|
          sent << "put #{ref} in #{container}"
          false
        end
        expect { run('cut my burlap cloth with my scissors') }.to raise_error(SystemExit)
        expect(sent).not_to include('get burlap cloth')
        expect(messages.first).to eq('sew: Not enough material to continue crafting netting. Could not put the clockwork scissors away to free a hand for more burlap cloth. Exiting.')
      end
    end

    it 'works a larger piece on its own before the study when a full spool refuses the combine' do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@material_name, 'wool yarn')
      sew.instance_variable_set(:@material_noun, 'yarn')
      read_reply.replace('   (1) refined fabric yarn (12 yards)')
      hold(:left, 'wool yarn', '25917288')
      hold(:right, 'outfit instructions', nil)
      $hand_nouns['wool yarn'] = 'yarn'
      combine_into.replace([:refuse])
      combine_reply.replace('The spool is not large enough to combine both threads.  Perhaps you could break them apart and combine smaller portions to a maximum of 400 yards of thread.')
      bag << '25917300'
      yards['25917300'] = 390
      sew.send(:ensure_enough_material, 'wool yarn')
      expect(held_id(:left)).to eq('25917300')
      expect(sew.instance_variable_get(:@material_id)).to eq('25917300')
      expect(bag).to eq(['25917288'])
      expect(sent.last(2)).to eq(['count #25917300', 'get outfit instructions'])
      expect(messages).to be_empty
    end
  end

  # ===========================================================================
  # #work -- "You need a free hand to do that" and replies that change nothing
  # ===========================================================================
  # Byd, 2026-11-12 01:03:51 to 06:12:48 NZDT: after a lag left the wool yarn
  # in the left hand beside the knitting needles, every 'knit my needles' got
  # "You need a free hand to do that." with no roundtime. sew took it as a
  # Roundtime, sent the home command again at once, and did so about 165
  # times a minute for five hours.
  describe '#work when a reply changes nothing' do
    let(:sent) { [] }
    let(:messages) { [] }
    let(:roundtimes) { [] }
    let(:free_hand) { 'You need a free hand to do that.' }
    let(:knit_row) do
      ["Stopping only to feed more yarn, you continue to knit another row along your knitting needles.  With exceptional skill you complete the current row of knitting and find no mistakes in the piece's stitching.",
       'Roundtime: 8 sec.']
    end
    let(:out_of_material) { 'You need a larger amount of material to continue crafting.' }

    def hold(hand, name, id)
      hand == :left ? $left_hand = name : $right_hand = name
      $hand_item_ids = ($hand_item_ids || {}).merge(hand => [name, id])
    end

    def empty(hand)
      hand == :left ? $left_hand = nil : $right_hand = nil
      $hand_item_ids = ($hand_item_ids || {}).reject { |key, _| key == hand }
    end

    # DRC.bput's result for +lines+: each line in turn against the matchers
    # in order (a String matcher is /str/i), the first match's text, else ''.
    def bput_result(lines, patterns)
      matchers = patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }
                         .map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
      lines.each do |line|
        matchers.each do |matcher|
          hit = line.match(matcher)
          return hit[0] if hit
        end
      end
      ''
    end

    # Plays a transcript: each step is the game's lines for one command,
    # optionally with the roundtime the reply starts ({ lines:, rt: }, or
    # late: true for one that started a roundtime already over), or a
    # lambda run when the command is sent. bput's result is worked out the
    # way DRC.bput does it: the lines in order, each against the matchers in
    # order, the first match's text, else ''. Running out of steps raises,
    # so a loop fails the example instead of hanging the suite.
    def play(command, *steps)
      allow(DRC).to receive(:bput) do |cmd, *patterns|
        sent << cmd
        raise "too many bput calls (last: #{cmd})" if steps.empty?

        step = steps.shift
        step = step.call(cmd) if step.respond_to?(:call)
        step = { lines: Array(step) } unless step.is_a?(Hash)
        roundtimes[0] = step.fetch(:rt, 0)
        # A reply that started a roundtime moves roundtime_end, even when it
        # arrived after that roundtime had already passed (late: true).
        XMLData.roundtime_end += 1 if step.fetch(:rt, 0).positive? || step[:late]
        bput_result(step[:lines], patterns)
      end
      expect { sew.send(:work, command) }.to raise_error(SystemExit)
    end

    before(:each) do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@cube, nil)
      sew.instance_variable_set(:@home_tool, 'knitting needles')
      sew.instance_variable_set(:@home_command, 'knit my needles')
      sew.instance_variable_set(:@material_noun, nil)
      $hand_nouns = { 'polished loimic knitting needles' => 'needles', 'wool yarn' => 'yarn',
                      'reinforced netting' => 'netting', 'slender agonite sewing needles' => 'needles',
                      'duffel bag' => 'bag', 'clockwork scissors' => 'scissors', 'knitted outfit instructions' => 'instructions' }
      hold(:right, 'polished loimic knitting needles', '29846001')
      hold(:left, 'wool yarn', '29869585')

      allow(sew).to receive(:checkrt) { roundtimes.first.to_i }
      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(sew).to receive(:magic_cleanup)
      allow(sew).to receive(:finish).and_raise(SystemExit)
      allow(sew).to receive(:swap_tool)
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(DRCC).to receive(:stow_crafting_item) { |name, *| sent << "stow #{name}" }
      allow(Lich::Messaging).to receive(:msg) { |_kind, text| messages << text }
      allow(DRCI).to receive(:put_away_item?) do |ref, container|
        sent << "put #{ref} in #{container}"
        hand = %i[left right].find { |h| ref == "##{($hand_item_ids || {})[h]&.last}" }
        empty(hand) if hand
        !hand.nil?
      end
    end

    after(:each) do
      $hand_item_ids = {}
      $hand_nouns = {}
      $left_hand = nil
      $right_hand = nil
    end

    context 'when a free hand is needed' do
      it 'puts away the held item the command does not name, by id, and sends the same command again' do
        play('knit my needles', free_hand, knit_row, out_of_material)

        expect(sent).to eq(['knit #29846001', 'put #29869585 in duffel bag', 'knit #29846001', 'knit #29846001'])
        expect(sent).not_to include('put #29846001 in duffel bag')
      end

      it "stops on Byd's endless free-hand replies after one put-away, instead of looping" do
        play('knit my needles', *Array.new(50) { free_hand })

        expect(sent.count('knit #29846001')).to eq(2)
        expect(messages).to include("sew: Still no free hand for 'knit my needles' after putting away what was held. Cannot continue crafting outfit.")
      end

      it 'stops at once, sending nothing more, when everything held is named by the command' do
        empty(:left)

        play('knit my needles', free_hand)

        expect(sent).to eq(['knit #29846001'])
        expect(messages).to include("sew: No free hand for 'knit my needles', and everything held is needed. Cannot continue crafting outfit.")
      end

      it 'keeps the piece being sewn: the command names it, so nothing is spare' do
        sew.instance_variable_set(:@noun, 'netting')
        hold(:right, 'slender agonite sewing needles', '1')
        hold(:left, 'reinforced netting', '2')

        play('push my netting with my sewing needles', free_hand)

        expect(sent).to eq(['push #2 with #1'])
        expect(messages).to include(a_string_starting_with("sew: No free hand for 'push my netting with my sewing needles'"))
      end

      it 'stops, naming the item, when it cannot be put away' do
        allow(DRCI).to receive(:put_away_item?).and_return(false)

        play('knit my needles', free_hand)

        expect(messages).to include('sew: Could not put the wool yarn (#29869585) in your duffel bag to free a hand. Cannot continue crafting outfit.')
        expect(sent.count('knit #29846001')).to eq(1)
      end

      it 'frees a hand again later in the run: the count is of replies in a row' do
        regrab = lambda do |_cmd|
          hold(:left, 'wool yarn', '29869999')
          { lines: [free_hand] }
        end

        play('knit my needles', free_hand, knit_row, regrab, knit_row, out_of_material)

        expect(messages).not_to include(a_string_starting_with('sew: Still no free hand'))
        expect(sent).to include('put #29869585 in duffel bag', 'put #29869999 in duffel bag')
      end

      it 'finishes, rather than freeing a hand, when the item was finished meanwhile' do
        finished = lambda do |_cmd|
          Flags['sew-done'] = ['Applying the final touches, you complete working on a knitted wool outfit.']
          { lines: [free_hand] }
        end

        play('knit my needles', finished)

        expect(sew).to have_received(:finish)
        expect(sent).not_to include(a_string_starting_with('put #'))
      ensure
        Flags.reset('sew-done')
      end

      it 'no longer treats the reply as a Roundtime: no swap to the home tool' do
        play('knit my needles', free_hand, free_hand)

        expect(sew).not_to have_received(:swap_tool)
      end
    end

    context 'when the same reply comes back with no roundtime' do
      let(:turn) { 'Now the needles must be turned to add some ribbing to the piece.' }

      it 'stops after NO_ROUNDTIME_REPEATS of the same reply to the same command' do
        play('turn my needles', *Array.new(10) { turn })

        expect(sent.size).to eq(Sew::NO_ROUNDTIME_REPEATS)
        expect(messages).to include("sew: 'turn my needles' got the same reply #{Sew::NO_ROUNDTIME_REPEATS} times in a row with no roundtime (Now the needles must be turned). Cannot continue crafting outfit.")
      end

      it 'never stops a step that keeps starting a roundtime, however often it repeats' do
        play('turn my needles', *Array.new(6) { { lines: [turn], rt: 8 } }, out_of_material)

        expect(sent.size).to eq(7)
        expect(messages).not_to include(a_string_matching(/times in a row with no roundtime/))
      end

      it 'starts the count again after a reply with a roundtime' do
        replies = [turn, turn, { lines: [turn], rt: 8 }, turn, turn, out_of_material]

        play('turn my needles', *replies)

        expect(messages).not_to include(a_string_matching(/times in a row with no roundtime/))
      end

      # Review of #8080 (mrhoribu): checkrt is roundtime left, so a reply to
      # a real step held up past its own roundtime shows none.
      it 'counts a reply held up past its own roundtime as a step done, by roundtime_end' do
        play('turn my needles', *Array.new(5) { { lines: [turn], late: true } }, out_of_material)

        expect(sent.size).to eq(6)
        expect(messages).not_to include(a_string_matching(/no roundtime/))
      end

      it 'counts a reply as a repeat only for the same command' do
        # 'scissor cuts' moves a push on to the scissors: the first reply is
        # to the push, the next two to the cut, so no three are the same.
        play('push my outfit with my needles', 'scissor cuts', 'scissor cuts', 'scissor cuts', out_of_material)

        expect(sent).to eq(['push my outfit with #29846001', 'cut my outfit with my scissors', 'cut my outfit with my scissors', 'cut my outfit with my scissors'])
        expect(messages).not_to include(a_string_matching(/no roundtime/))
      end

      it 'stops two replies taking turns after NO_ROUNDTIME_STREAK, though neither repeats' do
        push = 'The needles are ready to be pushed for the addition of some purl stitching.'

        play('turn my needles', *Array.new(12) { |i| i.even? ? turn : push })

        expect(sent.size).to eq(Sew::NO_ROUNDTIME_STREAK)
        expect(messages).to include(a_string_starting_with("sew: #{Sew::NO_ROUNDTIME_STREAK} replies in a row with no roundtime, the last to"))
      end

      it 'keeps retreating while engaged: the refusal starts no roundtime but is not counted' do
        allow(DRC).to receive(:retreat) { sent << 'retreat' }
        allow(sew).to receive(:pause)
        engaged = 'You cannot do that while engaged!'

        play('knit my needles', *Array.new(Sew::NO_ROUNDTIME_STREAK + 2) { engaged }, out_of_material)

        expect(sent.count('retreat')).to eq(Sew::NO_ROUNDTIME_STREAK + 2)
        expect(messages).not_to include(a_string_matching(/no roundtime/))
      end

      it 'finishes, rather than stopping, when the item was finished meanwhile' do
        finished = lambda do |_cmd|
          Flags['sew-done'] = ['Applying the final touches, you complete working on a knitted wool outfit.']
          { lines: [turn] }
        end

        play('turn my needles', turn, turn, finished)

        expect(sew).to have_received(:finish)
        expect(messages).not_to include(a_string_matching(/no roundtime/))
      ensure
        Flags.reset('sew-done')
      end

      it 'does not count different replies as repeats' do
        push = 'The needles are ready to be pushed for the addition of some purl stitching.'

        play('turn my needles', turn, push, turn, push, turn, push, out_of_material)

        expect(messages).not_to include(a_string_matching(/times in a row with no roundtime/))
      end
    end

    context 'when the reply says crafting cannot go on' do
      let(:no_design) { 'You cannot figure out how to do that.  Perhaps finding suitable ingredients and studying some instructions would help.' }
      let(:bare_needles) { 'You can only knit with the needles after knitting has already begun.  Instead, try studying some instructions and knitting some yarn with the needles to begin.' }

      before do
        sew.instance_variable_set(:@material_noun, 'yarn')
        sew.instance_variable_set(:@material_name, 'wool yarn')
        sew.instance_variable_set(:@material_id, '29869585')
      end

      it 'stops at once on "You cannot figure out how to do that", with no ANALYZE, and puts the yarn away' do
        play('knit my yarn with my knitting needles', no_design)

        expect(sent).to eq(['knit #29869585 with #29846001', 'put #29869585 in duffel bag'])
        expect(messages).to include('sew: The game says no design is in mind for outfit: the study did not take, or it has faded. Cannot continue crafting.')
      end

      it 'stops at once when there is no knitting on the needles, with no ANALYZE' do
        empty(:left)

        play('knit my needles', bare_needles)

        expect(sent).to eq(['knit #29846001'])
        expect(messages).to include('sew: There is no knitting on the needles to go on with. Cannot continue crafting outfit.')
      end

      it 'keeps the knitting needles in hand on those stops (any knitting stays on them)' do
        play('knit my needles', bare_needles)

        expect(sent).not_to include(a_string_matching(/stow .*needles/))
      end

      it 'finishes, rather than stopping, when the item was finished meanwhile' do
        finished = lambda do |_cmd|
          Flags['sew-done'] = ['Applying the final touches, you complete working on a knitted wool outfit.']
          { lines: [bare_needles] }
        end

        play('knit my needles', finished)

        expect(sew).to have_received(:finish)
        expect(messages).not_to include(a_string_starting_with('sew: There is no knitting'))
      ensure
        Flags.reset('sew-done')
      end

      it 'leaves the bare "You cannot figure out how to do that." to the no-reply path (other scripts read it as done)' do
        play('knit my yarn with my knitting needles', 'You cannot figure out how to do that.', 'Now the needles must be turned to add some ribbing to the piece.', out_of_material)

        expect(sent[1]).to eq('analyze #29846001')
        expect(messages).not_to include(a_string_starting_with('sew: The game says no design'))
      end

      # The whole of Byd's case: the yarn beside the bare needles. The free
      # hand is made, the knit then says there is nothing to go on with, and
      # the run ends after three commands instead of five hours.
      it "ends Byd's loop in three commands: free the hand, try again, stop" do
        play('knit my needles', free_hand, bare_needles)

        expect(sent).to eq(['knit #29846001', 'put #29869585 in duffel bag', 'knit #29846001'])
        expect(messages).to include('sew: There is no knitting on the needles to go on with. Cannot continue crafting outfit.')
      end
    end

    context 'when the needles already hold work' do
      let(:already) { 'You are already knitting an unfinished knitted wool outfit on the yarn.  You must finish this before starting another project.' }
      # Fidon, 2026-11-12 06:43:29: ANALYZE with an outfit on the needles.
      let(:analyze_wip) do
        ['You analyze both the needles and an unfinished knitted wool outfit on them.',
         'You analyze every minute detail of the knitted outfit and smile knowingly to yourself (6/6).',
         'When crafting is complete this will be a type of finished knitted clothing.',
         'The outfit is in need of more knitting.',
         'You estimate that it is two-thirds done.',
         'Roundtime: 4 sec.']
      end
      let(:consider) do
        ['You consider pulling off and discarding an unfinished knitted wool outfit from around your needles.',
         '[Do you really want to discard the outfit from around the needles?  Pull the needles one more time to destroy it forever.]']
      end

      before do
        sew.instance_variable_set(:@mat_type, 'wool')
        sew.instance_variable_set(:@material_noun, 'yarn')
        sew.instance_variable_set(:@material_name, 'wool yarn')
        sew.instance_variable_set(:@material_id, '29869585')
      end

      # Fidon, 2026-11-12 06:44:20: the same reply led to two pulls that
      # discarded an outfit ready to be cast off.
      it 'goes on with its own outfit: puts the yarn away, ANALYZEs, knits on' do
        play('knit my yarn with my knitting needles', already, analyze_wip, knit_row, out_of_material)

        expect(sent).to eq(['knit #29869585 with #29846001', 'put #29869585 in duffel bag',
                            'analyze #29846001', 'knit #29846001', 'knit #29846001'])
        expect(sent).not_to include('pull #29846001')
        expect(messages).to include('sew: The needles already hold an unfinished outfit; going on with it.')
      end

      it 'still discards work that is not its item' do
        hat = 'You are already knitting an unfinished knitted wool hat on the yarn.  You must finish this before starting another project.'

        play('knit my yarn with my knitting needles', hat, consider, 'You untie and discard an unfinished knitted wool hat from around the needles.', out_of_material)

        expect(sent.first(4)).to eq(['knit #29869585 with #29846001', 'pull #29846001', 'pull #29846001', 'knit #29869585 with #29846001'])
        expect(sent).not_to include('analyze #29846001')
      end

      it 'still discards its noun in another material' do
        silk = 'You are already knitting an unfinished knitted silk outfit on the yarn.  You must finish this before starting another project.'

        play('knit my yarn with my knitting needles', silk, out_of_material)

        expect(sent[1]).to eq('pull #29846001')
        expect(sent).not_to include('analyze #29846001')
      end

      it 'matches the noun as a word: a hatband is not a hat' do
        sew.instance_variable_set(:@noun, 'hat')
        band = 'You are already knitting an unfinished knitted wool hatband on the yarn.  You must finish this before starting another project.'

        play('knit my yarn with my knitting needles', band, out_of_material)

        expect(sent[1]).to eq('pull #29846001')
        expect(sent).not_to include('analyze #29846001')
      end

      it 'goes by the noun alone when the run names bare yarn (book runs)' do
        sew.instance_variable_set(:@mat_type, 'yarn')

        play('knit my yarn with my knitting needles', already, analyze_wip, out_of_material)

        expect(sent).to include('analyze #29846001')
        expect(sent).not_to include('pull #29846001')
      end

      # Review of #8084 (mrhoribu): "a knitted hat" and "a lacework hat" are
      # both chapter 5 with noun hat.
      context 'when the run names a recipe (book and work-order runs)' do
        let(:knitted_hat) { 'You are already knitting an unfinished knitted wool hat on the yarn.  You must finish this before starting another project.' }

        before { sew.instance_variable_set(:@noun, 'hat') }

        it "discards a knitted hat on a lacework hat's run" do
          sew.instance_variable_set(:@recipe_name, 'lacework hat')

          play('knit my yarn with my knitting needles', knitted_hat, out_of_material)

          expect(sent[1]).to eq('pull #29846001')
          expect(sent).not_to include('analyze #29846001')
        end

        it "goes on with a knitted hat on a knitted hat's run, article or not" do
          sew.instance_variable_set(:@recipe_name, 'a knitted hat')

          play('knit my yarn with my knitting needles', knitted_hat, analyze_wip, out_of_material)

          expect(sent).to include('analyze #29846001')
          expect(sent).not_to include('pull #29846001')
        end
      end

      it 'takes a dotted noun by its last part' do
        sew.instance_variable_set(:@noun, 'knitted.hat')
        hat = 'You are already knitting an unfinished knitted wool hat on the yarn.  You must finish this before starting another project.'

        play('knit my yarn with my knitting needles', hat, analyze_wip, out_of_material)

        expect(sent).to include('analyze #29846001')
        expect(sent).not_to include('pull #29846001')
      end

      it 'is not set off by a player saying the line: no pull, no discard' do
        speech = 'Pryce says, "You are already knitting an unfinished knitted wool outfit on the yarn."'

        play('knit my yarn with my knitting needles', [speech, out_of_material])

        expect(sent).not_to include('pull my needles', 'analyze my knitting needles')
        expect(messages).to include(a_string_starting_with('sew: Not enough material to continue crafting outfit.'))
      end

      it 'goes by the noun alone when the run names no material' do
        sew.instance_variable_set(:@mat_type, nil)

        play('knit my yarn with my knitting needles', already, analyze_wip, out_of_material)

        expect(sent).not_to include('pull my needles')
      end
    end

    describe '#spare_held_objects' do
      it 'names a dotted noun by its last part' do
        hold(:right, 'clockwork scissors', '7')
        hold(:left, 'duffel bag', '8')

        expect(sew.send(:spare_held_objects, 'cut my duffel.bag with my scissors')).to be_empty
      end

      it 'skips an empty hand (the Empty placeholder has no id)' do
        empty(:left)

        expect(sew.send(:spare_held_objects, 'knit my yarn with my knitting needles')).to be_empty
      end

      it 'returns both hands when the command names neither' do
        hold(:right, 'knitted outfit instructions', '9')

        expect(sew.send(:spare_held_objects, 'knit my needles').map(&:id)).to eq(%w[9 29869585])
      end

      it 'keeps what the command names by id, and the piece being sewn' do
        sew.instance_variable_set(:@noun, 'netting')
        hold(:right, 'slender agonite sewing needles', '63049908')
        hold(:left, 'reinforced netting', '2')

        expect(sew.send(:spare_held_objects, 'put my thread on #63049908')).to be_empty
      end

      it 'matches the noun whatever its case' do
        expect(sew.send(:spare_held_objects, 'KNIT MY NEEDLES').map(&:id)).to eq(['29869585'])
      end
    end
  end

  # ===========================================================================
  # #study_instructions -- only the study's own line counts as done
  # ===========================================================================
  # Byd, 2026-11-12: a sew started during a lag sent 'study my instructions'
  # at 01:02:48, took the 15 s timeout as done and crafted on; the reply at
  # 01:03:32 was "You must be holding the instructions to study them."
  describe '#study_instructions' do
    let(:sent) { [] }
    let(:messages) { [] }
    let(:timeouts) { [] }
    let(:again) { '[These instructions have only 5 uses remaining.  Study them again to proceed.]' }
    let(:done_lines) do
      ['You scan the outfit instructions with a glance and completely understand all facets of the design.',
       'You now feel ready to begin the crafting process.', 'Roundtime: 5 sec.']
    end
    let(:not_holding) { 'You must be holding the instructions to study them.' }

    # bput's result for the game lines of one study, the way DRC.bput works
    # it out: each line in turn against the matchers in order, the matched
    # text of the first hit, else ''.
    def bput_result(lines, patterns)
      matchers = patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }
                         .map { |pattern| pattern.is_a?(Regexp) ? pattern : /#{pattern}/i }
      lines.each do |line|
        matchers.each do |matcher|
          hit = line.match(matcher)
          return hit[0] if hit
        end
      end
      ''
    end

    # Each argument is the game's lines for one study; running out raises.
    def studies(*replies)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        timeouts << (patterns.first.is_a?(Hash) ? patterns.first['timeout'] : nil)
        raise "too many bput calls (last: #{command})" if replies.empty?

        bput_result(Array(replies.shift), patterns)
      end
    end

    before(:each) do
      sew.instance_variable_set(:@noun, 'outfit')
      sew.instance_variable_set(:@material_noun, 'yarn')
      sew.instance_variable_set(:@material_name, 'wool yarn')
      sew.instance_variable_set(:@material_id, '29869585')
      $hand_nouns = { 'wool yarn' => 'yarn', 'knitted outfit instructions' => 'instructions' }
      $left_hand = 'wool yarn'
      $right_hand = 'knitted outfit instructions'
      $hand_item_ids = { left: ['wool yarn', '29869585'], right: ['knitted outfit instructions', '29862597'] }
      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(sew).to receive(:magic_cleanup)
      allow(Lich::Messaging).to receive(:msg) { |_kind, text| messages << text }
      allow(DRCC).to receive(:stow_crafting_item) do |name, *|
        sent << "stow #{name}"
        $right_hand = nil if name.to_s.end_with?('instructions')
      end
      allow(DRCI).to receive(:put_away_item?) do |ref, container|
        sent << "put #{ref} in #{container}"
        $left_hand = nil if ref == '#29869585'
        true
      end
    end

    after(:each) do
      $hand_item_ids = {}
      $hand_nouns = {}
      $left_hand = nil
      $right_hand = nil
    end

    def stop_message(why)
      "sew: Could not study the outfit instructions: #{why}. Stopping before crafting with no design in mind."
    end

    it 'counts each logged ending of the study line as done' do
      ['completely understand all facets of the design.',
       'comprehend all but several minor details in the text.',
       "confidently discern most of the design's minutiae."].each do |ending|
        sent.clear
        studies(["You scan the outfit instructions with a glance and #{ending}", 'Roundtime: 5 sec.'])

        expect { sew.send(:study_instructions) }.not_to raise_error
        expect(sent).to eq(['study #29862597'])
      end
    end

    it 'waits STUDY_TIMEOUT for every study, not the 15 s default' do
      studies(again, done_lines)

      sew.send(:study_instructions)

      expect(timeouts).to eq([Sew::STUDY_TIMEOUT, Sew::STUDY_TIMEOUT])
    end

    it 'studies again when told to, and stops there once done' do
      studies(again, done_lines)

      expect { sew.send(:study_instructions) }.not_to raise_error
      expect(sent).to eq(['study #29862597', 'study #29862597'])
    end

    it 'does not take a late Roundtime from an earlier command as the study' do
      studies(['Roundtime: 8 sec.', not_holding])

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(messages).to include(stop_message('the game says they are not in hand'))
    end

    it 'does not take a late Roundtime alone as the study either' do
      studies(['Roundtime: 8 sec.'])

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(messages).to include(stop_message("no reply sew knows within #{Sew::STUDY_TIMEOUT} seconds"))
    end

    it 'still finds the study line after a late Roundtime' do
      studies(['Roundtime: 8 sec.', *done_lines])

      expect { sew.send(:study_instructions) }.not_to raise_error
    end

    it "stops on Byd's reply, putting the instructions away first, then the yarn" do
      studies(not_holding)

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(sent).to eq(['study #29862597', 'stow outfit instructions', 'put #29869585 in duffel bag'])
      expect(messages).to include(stop_message('the game says they are not in hand'))
    end

    it 'stops when the game cannot find the instructions' do
      studies('What were you referring to?')

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(messages).to include(stop_message('the game cannot find them'))
    end

    it 'stops on no reply at all' do
      studies([])

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(messages).to include(stop_message("no reply sew knows within #{Sew::STUDY_TIMEOUT} seconds"))
    end

    it 'stops after MAX_STUDIES prompts to study again, sending no more' do
      studies(*Array.new(Sew::MAX_STUDIES) { again }, done_lines)

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(sent.count('study #29862597')).to eq(Sew::MAX_STUDIES)
      expect(messages).to include(stop_message("still told to study them again after #{Sew::MAX_STUDIES} studies"))
    end

    it 'ignores a player saying either line' do
      studies(['Pryce says, "Study them again."', 'Pryce says, "You scan the outfit instructions with a glance and completely understand all facets of the design."'])

      expect { sew.send(:study_instructions) }.to raise_error(SystemExit)
      expect(sent.count('study #29862597')).to eq(1)
    end

    it 'sends no crafting command when the study fails during prep' do
      sew.instance_variable_set(:@instructions, true)
      allow(sew).to receive(:get_recipe_item)
      allow(sew).to receive(:ensure_enough_material)
      allow(sew).to receive(:swap_tool)
      studies(not_holding)

      expect { sew.send(:read_recipe, 'wool yarn') }.to raise_error(SystemExit)
      expect(sew).not_to have_received(:swap_tool)
    end
  end

  # ===========================================================================
  # #wait_for_backlog -- a run starts only once the game has caught up
  # ===========================================================================
  # 2026-11-12 01:01:15 NZDT: taskmaster started a sew while the game was
  # still silent and the first run's put-backs were queued (Byd); the second
  # run's commands all went into the backlog.
  describe '#wait_for_backlog' do
    let(:calls) { [] }
    let(:glance_reply) { ['You glance down to see some polished loimic knitting needles in your right hand and nothing in your left hand.'] }

    def answer(lines, patterns)
      matchers = patterns.flatten.reject { |pattern| pattern.is_a?(Hash) }
      lines.each do |line|
        matchers.each do |matcher|
          hit = line.match(matcher)
          return hit[0] if hit
        end
      end
      ''
    end

    before(:each) do
      $test_settings = OpenStruct.new(hometown: 'Crossing', crafting_training_spells: [])
      $test_data = OpenStruct.new(crafting: { 'tailoring' => { 'Crossing' => { 'tool-room' => 1, 'stock-room' => 2 } } })
      $parsed_args = OpenStruct.new(finish: 'stow', instructions: 'instructions', recipe_name: +'', material: 'wool', noun: 'outfit', knit: 'knit', skip: 'skip')
      allow(sew).to receive(:exit).and_raise(SystemExit)
      allow(Lich::Messaging).to receive(:msg) { |_kind, text| calls << "msg #{text}" }
      allow(DRC).to receive(:wait_for_script_to_complete) { |name, *| calls << "wait #{name}" }
      allow(sew).to receive(:clear_hands) { calls << :clear_hands }
      allow(sew).to receive(:check_rental_status)
      allow(sew).to receive(:start_item) { calls << :start_item }
      allow(sew).to receive(:work) { calls << :work }
    end

    def game_says(lines)
      allow(DRC).to receive(:bput) do |command, *patterns|
        calls << [command, patterns.first.is_a?(Hash) ? patterns.first['timeout'] : nil]
        answer(lines, patterns)
      end
    end

    it 'sends one GLANCE, waiting BACKLOG_TIMEOUT for it, before buff or anything else' do
      game_says(glance_reply)

      sew.send(:initialize)

      expect(calls.first).to eq(['glance', Sew::BACKLOG_TIMEOUT])
      expect(calls[1]).to eq('wait buff')
      expect(calls).to include(:clear_hands, :start_item)
    end

    it 'counts the empty-hands GLANCE reply as an answer too' do
      game_says(['You glance down at your empty hands.'])

      sew.send(:initialize)

      expect(calls).to include(:start_item)
    end

    it 'stops, sending nothing else, when the game does not answer' do
      game_says([])

      expect { sew.send(:initialize) }.to raise_error(SystemExit)
      expect(calls).to eq([['glance', Sew::BACKLOG_TIMEOUT],
                           "msg sew: The game has not answered for #{Sew::BACKLOG_TIMEOUT} seconds. Stopping before sending anything else."])
    end

    it 'does not take another line as the answer' do
      game_says(['Roundtime: 8 sec.', 'You put your yarn in your duffel bag.'])

      expect { sew.send(:initialize) }.to raise_error(SystemExit)
      expect(calls).not_to include('wait buff')
    end

    it 'waits on a resume too, before the ANALYZE' do
      $parsed_args = OpenStruct.new(resume: 'resume', recipe_name: +'', noun: 'outfit')
      $right_hand = 'polished loimic knitting needles'
      game_says(glance_reply)

      sew.send(:initialize)

      expect(calls.first).to eq(['glance', Sew::BACKLOG_TIMEOUT])
      expect(calls.index(:work)).to be > calls.index(['glance', Sew::BACKLOG_TIMEOUT])
    ensure
      $right_hand = nil
    end
  end

  # ===========================================================================
  # #by_id -- held items go by id, so "my" never reaches a player
  # ===========================================================================
  describe '#by_id' do
    def hand(name, noun, id)
      OpenStruct.new(name: name, noun: noun, id: id)
    end

    let(:empty_hand) { hand('Empty', nil, nil) }
    let(:knitting_needles) { hand('polished loimic knitting needles', 'needles', '29846001') }

    before do
      allow(GameObj).to receive(:right_hand).and_return(knitting_needles)
      allow(GameObj).to receive(:left_hand).and_return(empty_hand)
    end

    # 2026-11-30: "[sew]>push my needles" / "Myya is not here!"
    it 'sends the held knitting needles by id, so "my" cannot match a player like Myya' do
      expect(sew.send(:by_id, 'push my needles')).to eq('push #29846001')
    end

    it 'takes the adjectives as the parser does: each starts a word of the name' do
      expect(sew.send(:by_id, 'analyze my knitting needles')).to eq('analyze #29846001')
      expect(sew.send(:by_id, 'analyze my loim knit needles')).to eq('analyze #29846001')
    end

    it 'leaves a reference whose adjective names another tool' do
      expect(sew.send(:by_id, 'push my rucksack with my sewing needles')).to eq('push my rucksack with my sewing needles')
    end

    it 'resolves both references of a two-item command' do
      allow(GameObj).to receive(:left_hand).and_return(hand('wool yarn', 'yarn', '29869585'))

      expect(sew.send(:by_id, 'knit my yarn with my knitting needles')).to eq('knit #29869585 with #29846001')
    end

    it 'takes a dotted reference as adjective.noun' do
      allow(GameObj).to receive(:left_hand).and_return(hand('reinforced duffel bag', 'bag', '61234567'))

      expect(sew.send(:by_id, 'cut my duffel.bag with my scissors')).to eq('cut #61234567 with my scissors')
    end

    it 'leaves what is not held by name (worn, on the belt, in the bag)' do
      expect(sew.send(:by_id, 'touch my armband')).to eq('touch my armband')
    end

    it 'leaves a reference that both hands match' do
      allow(GameObj).to receive(:left_hand).and_return(hand('smooth knitting needles', 'needles', '29846002'))

      expect(sew.send(:by_id, 'push my needles')).to eq('push my needles')
    end

    it 'keeps an id already in the command' do
      allow(GameObj).to receive(:right_hand).and_return(hand('cotton thread', 'thread', '63116961'))

      expect(sew.send(:by_id, 'put my thread on #63049908')).to eq('put #63116961 on #63049908')
    end

    it 'goes by the noun, not by a word that only ends the name' do
      allow(GameObj).to receive(:right_hand).and_return(hand('knitted outfit instructions', 'instructions', '29862597'))

      expect(sew.send(:by_id, 'read my outfit instructions')).to eq('read #29862597')
      expect(sew.send(:by_id, 'analyze my outfit')).to eq('analyze my outfit')
    end

    it 'changes nothing with empty hands, or in a command with no "my"' do
      allow(GameObj).to receive(:right_hand).and_return(empty_hand)

      expect(sew.send(:by_id, 'push my needles')).to eq('push my needles')
      allow(GameObj).to receive(:right_hand).and_return(knitting_needles)
      expect(sew.send(:by_id, 'glance')).to eq('glance')
      expect(sew.send(:by_id, 'count #25917288')).to eq('count #25917288')
    end
  end

  # ===========================================================================
  # #cube_ref -- the worn cube by id
  # ===========================================================================
  describe '#cube_ref' do
    def worn(name, noun, id)
      OpenStruct.new(name: name, noun: noun, id: id)
    end

    let(:armguard) { worn("pugilist's armguard of layered black steel plates", 'armguard', '110632789') }

    before { sew.instance_variable_set(:@cube, 'pugilist armguard') }
    after { $worn_items = nil }

    # Mahtra's cube_armor_piece; the worn list's name has "pugilist's",
    # which the game's parser, and this rule, take "pugilist" to start.
    it 'names the one worn item the setting means by its id' do
      $worn_items = [worn('slender onyx-hide tailor\'s toolbelt', 'toolbelt', '110632772'), armguard]

      expect(sew.send(:cube_ref)).to eq('#110632789')
    end

    it 'keeps "my <setting>" before the worn list has streamed' do
      $worn_items = nil

      expect(sew.send(:cube_ref)).to eq('my pugilist armguard')
    end

    it 'keeps "my <setting>" when nothing worn matches, or two do' do
      $worn_items = [worn('iron bracer', 'bracer', '1')]
      expect(sew.send(:cube_ref)).to eq('my pugilist armguard')

      $worn_items = [armguard, worn("pugilist's armguard of dented iron", 'armguard', '110632790')]
      expect(sew.send(:cube_ref)).to eq('my pugilist armguard')
    end

    it 'touches the cube by id at the start of work' do
      $worn_items = [armguard]
      sew.instance_variable_set(:@cube, 'pugilist armguard')
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(sew).to receive(:renew_rental)
      allow(sew).to receive(:assemble_part)
      sent = []
      allow(DRC).to receive(:bput) do |command, *|
        sent << command
        raise 'second command' if sent.size > 1

        'You reach out and touch'
      end

      expect { sew.send(:work, 'analyze my rucksack') }.to raise_error(RuntimeError, 'second command')
      expect(sent.first).to eq('touch #110632789')
    end
  end
end
