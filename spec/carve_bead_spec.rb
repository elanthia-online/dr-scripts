# frozen_string_literal: true

require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

load_lic_class('carve-bead.lic', 'CarveBead')

# carve-bead forages its limb in the limb foraging room of the town theurgy
# uses (theurgy_town, else fang_cove_override_town, else hometown), and
# stops, saying why, before it prepares, forages or shapes when it can't
# make a block there (#8671). Before, it read an unset @hometown, walked
# nowhere and went through every step in whatever room it stood in:
# "You survey the area and realize that any foraging efforts would be
# futile." then "Sprinkle ON what?" and "cast my limb" with no limb
# (player log, 2022-03-07).
#
# Town data is the real base-theurgy.yaml; the forage, the carve and the
# shape are stubbed to change what the hands hold, with lich-5's helpers
# (DRC.forage?, DRCT.walk_to) stubbed at their return values. The items
# are named as a run that worked named them: "You manage to find a spruce
# limb.", "...leaving you holding a rough spruce block." and "...completing
# a spruce wolverine bead." (player log, 2022-03-20). Stubbed bput replies
# are the pattern's own text (bput gives back the text it matched); no game
# line is claimed for them.
RSpec.describe CarveBead do
  let(:theurgy_data) { YAML.unsafe_load_file(File.expand_path('../data/base-theurgy.yaml', __dir__)) }
  let(:messages) { [] }
  let(:walks) { [] }
  let(:bputs) { [] }

  before do
    $test_settings = OpenStruct.new(
      'carve-bead'             => {},
      hometown: 'Crossing',
      theurgy_supply_container: "traveler's pack",
      water_holder: 'chalice',
      immortal_aspect: 'ram',
      crafting_container: 'backpack',
      crafting_items_in_container: [],
      engineering_belt: nil
    )
    $test_data.theurgy = theurgy_data
    $right_hand = nil
    $left_hand = nil

    allow(DRC).to receive(:message) { |text| messages << text }
    allow(DRCI).to receive(:in_right_hand?) { |noun| $right_hand.to_s.include?(noun) }
    allow(DRCI).to receive(:in_left_hand?) { |noun| $left_hand.to_s.include?(noun) }
    allow(DRCI).to receive(:stow_hands)
    allow(DRCI).to receive(:stow_hand)
    allow(DRCTH).to receive(:has_holy_water?).and_return(true)
    allow(DRCT).to receive(:walk_to) { |room| walks << room; true }
    allow(DRCA).to receive(:prepare?).and_return(true)
    allow(DRCA).to receive(:cast?).and_return(true)
    allow(DRC).to receive(:forage?) { $right_hand = 'a spruce limb'; true }
    allow(DRCI).to receive(:get_item?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
    allow(DRCC).to receive(:get_crafting_item)
    allow(DRCC).to receive(:stow_crafting_item)
    allow(DRC).to receive(:bput) do |command, *_patterns|
      bputs << command
      case command
      when /^carve my limb/ then $right_hand = 'a rough spruce block'
      when /^shape my block/ then $right_hand = 'a spruce ram bead'
      when 'swap' then $right_hand, $left_hand = $left_hand, $right_hand
      end
      'Roundtime'
    end
    allow_any_instance_of(described_class).to receive(:pause)
    allow_any_instance_of(described_class).to receive(:waitrt?)
  end

  # Runs carve-bead as Lich does (theurgy starts it with no arguments) and
  # gives the exit status, or nil when it ran to the end.
  def run_carve_bead
    described_class.new
    nil
  rescue SystemExit => e
    e.status
  end

  def stop_lines
    messages.grep(/^carve-bead: stopping/)
  end

  describe 'making a block' do
    it 'walks to the Crossing limb foraging room (1030), then forages, carves and shapes there' do
      expect(run_carve_bead).to be_nil

      expect(walks).to eq([1030])
      expect(DRC).to have_received(:forage?).with('limb')
      expect(bputs).to include('carve my limb with my knife', 'shape my block to ram')
      expect(stop_lines).to be_empty
    end

    it 'walks to the Shard limb foraging room (2789)' do
      $test_settings.hometown = 'Shard'

      expect(run_carve_bead).to be_nil

      expect(walks).to eq([2789])
    end

    it 'walks before it prepares Bless or forages' do
      order = []
      allow(DRCT).to receive(:walk_to) { order << :walk; true }
      allow(DRCA).to receive(:prepare?) { order << :prepare; true }
      allow(DRC).to receive(:forage?) { order << :forage; $right_hand = 'a spruce limb'; true }

      run_carve_bead

      expect(order).to eq(%i[walk prepare forage])
    end
  end

  # The same order as theurgy.lic (TheurgyActions#initialize).
  describe 'the town it forages in' do
    it 'takes theurgy_town over fang_cove_override_town and hometown' do
      $test_settings.hometown = 'Fang Cove'
      $test_settings.fang_cove_override_town = 'Crossing'
      $test_settings.theurgy_town = 'Shard'

      run_carve_bead

      expect(walks).to eq([2789])
    end

    it 'takes fang_cove_override_town over hometown' do
      $test_settings.hometown = 'Fang Cove'
      $test_settings.fang_cove_override_town = 'Shard'

      run_carve_bead

      expect(walks).to eq([2789])
    end

    # get_data gives an OpenStruct in Lich, with each town by Symbol.
    it 'reads the town and the towns to suggest from get_data as Lich gives it (an OpenStruct)' do
      $test_data.theurgy = OpenStruct.new(theurgy_data)
      $test_settings.hometown = 'Riverhaven'

      run_carve_bead
      $test_settings.hometown = 'Shard'
      run_carve_bead

      expect(stop_lines.first).to include('(Crossing, Shard)')
      expect(walks).to eq([2789])
    end
  end

  describe 'stopping before it prepares, forages or shapes' do
    def expect_nothing_done
      expect(DRCA).not_to have_received(:prepare?)
      expect(DRC).not_to have_received(:forage?)
      expect(DRCC).not_to have_received(:get_crafting_item)
      expect(bputs.grep(/^(sprinkle|shape|carve)/)).to be_empty
    end

    it 'names the town and its setting, and suggests theurgy_town, when the town has no limb foraging room' do
      $test_settings.hometown = 'Riverhaven'

      expect(run_carve_bead).to eq(0)

      expect(stop_lines).to eq(
        ['carve-bead: stopping: base-theurgy.yaml names no limb foraging room for Riverhaven (hometown), ' \
         'so there is no limb to carve a block from. Set theurgy_town to a town it names one for (Crossing, Shard), ' \
         'or hold a block when carve-bead starts.']
      )
      expect(walks).to be_empty
      expect(DRCI).not_to have_received(:stow_hands)
      expect(DRCTH).not_to have_received(:has_holy_water?)
      expect_nothing_done
    end

    it 'names fang_cove_override_town when it chose a town with no limb foraging room' do
      $test_settings.hometown = 'Crossing'
      $test_settings.fang_cove_override_town = 'Fang Cove'

      expect(run_carve_bead).to eq(0)

      expect(stop_lines.first).to include('for Fang Cove (fang_cove_override_town)')
      expect_nothing_done
    end

    it 'stops the same way for a town base-theurgy.yaml has no entry for' do
      $test_settings.hometown = 'Leth Deriel'

      expect(run_carve_bead).to eq(0)

      expect(stop_lines.first).to include('for Leth Deriel (hometown)')
      expect_nothing_done
    end

    it 'says no town is set when no setting names one' do
      $test_settings.hometown = nil

      expect(run_carve_bead).to eq(0)

      expect(stop_lines.first).to include('for an unset town (theurgy_town, fang_cove_override_town and hometown are all unset)')
      expect_nothing_done
    end

    it 'names the room when the walk fails' do
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect(run_carve_bead).to eq(0)

      expect(stop_lines).to eq(['carve-bead: stopping: could not walk to the limb foraging room in Crossing (room 1030).'])
      expect_nothing_done
    end

    it 'says what to fill when there is no holy water, and does not walk' do
      allow(DRCTH).to receive(:has_holy_water?).and_return(false)

      expect(run_carve_bead).to eq(0)

      expect(stop_lines).to eq(
        ["carve-bead: stopping: found no holy water in your chalice (water_holder) in your traveler's pack " \
         '(theurgy_supply_container). Fill it with holy water, or hold a block when carve-bead starts.']
      )
      expect(walks).to be_empty
      expect_nothing_done
    end
  end

  describe 'when the forage fails' do
    it 'releases Bless and stops before the holy water, the cast or the knife come out' do
      allow(DRC).to receive(:forage?).and_return(false)

      expect(run_carve_bead).to eq(0)

      expect(stop_lines).to eq(['carve-bead: stopping: could not forage a limb in room 1030.'])
      expect(bputs).to eq(['release spell'])
      expect(DRCI).not_to have_received(:get_item?)
      expect(DRCA).not_to have_received(:cast?)
      expect(DRCC).not_to have_received(:get_crafting_item)
    end

    it 'releases Bless, stows what it found and stops when foraging brings no limb to hand' do
      allow(DRC).to receive(:forage?) { $right_hand = 'some rocks'; true }

      expect(run_carve_bead).to eq(0)

      expect(stop_lines).to eq(['carve-bead: stopping: foraging brought no limb to hand in room 1030.'])
      expect(bputs).to eq(['release spell'])
      expect(DRCI).to have_received(:stow_hands).twice
      expect(DRCA).not_to have_received(:cast?)
    end

    it 'swaps a limb that lands in the left hand to the right and carries on' do
      allow(DRC).to receive(:forage?) { $left_hand = 'a spruce limb'; true }

      expect(run_carve_bead).to be_nil

      expect(bputs.first).to eq('swap')
      expect(bputs).to include('carve my limb with my knife', 'shape my block to ram')
      expect(stop_lines).to be_empty
    end
  end

  it 'stops without shaping when carving leaves no block in the right hand' do
    allow(DRC).to receive(:bput) do |command, *_patterns|
      bputs << command
      $right_hand = nil if command.start_with?('carve my limb')
      'Roundtime'
    end

    expect(run_carve_bead).to eq(0)

    expect(stop_lines).to eq(['carve-bead: stopping: carving the limb left no block in your right hand, so there is nothing to shape.'])
    expect(DRCC).not_to have_received(:get_crafting_item).with('shaper', any_args)
  end

  # A held block needs no town data: it is shaped wherever carve-bead runs.
  describe 'with a block already in hand' do
    before { $test_settings.hometown = 'Riverhaven' }

    it 'shapes a block in the right hand without walking, the holy water or foraging' do
      $right_hand = 'a rough spruce block'

      expect(run_carve_bead).to be_nil

      expect(bputs).to eq(['shape my block to ram'])
      expect(walks).to be_empty
      expect(DRCTH).not_to have_received(:has_holy_water?)
      expect(DRC).not_to have_received(:forage?)
      expect(stop_lines).to be_empty
    end

    it 'swaps a block in the left hand to the right and shapes it, stowing what was in the right' do
      $left_hand = 'a rough spruce block'
      $right_hand = 'a steel knife'

      expect(run_carve_bead).to be_nil

      expect(bputs).to eq(['swap', 'shape my block to ram'])
      expect(DRCI).to have_received(:stow_hand).with('left')
      expect(walks).to be_empty
      expect(DRC).not_to have_received(:forage?)
      expect(stop_lines).to be_empty
    end
  end
end
