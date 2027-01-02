# frozen_string_literal: true

require 'ostruct'

load_lic_class('theurgy.lic', 'TheurgyActions')

# TheurgyActions#bathe walks back out of the pool with each move of the
# town's bath path_out (base-theurgy.yaml: Crossing OUT from 13215, Ratha
# CLIMB EDGE from 14341). A move that doesn't go (false or nil from Lich's
# move) used to pass unchecked, so a bath that woke returned true with the
# character still in the pool. Every exit move is now checked, on the
# normal path and on the early exit after a failed herb: the first that
# doesn't go ends the walk out, says where it stopped, and bathe returns
# false.
#
# Game lines: the RUB reply is verbatim from a player log, 2022-03-20
# (Kaerna bath, 13215); the wake line is the one bathe already waits for.
RSpec.describe TheurgyActions, '#bathe walking out of the pool' do
  # Player log, 2022-03-20 (Kaerna bath, 13215), verbatim.
  rubbed = 'You rub the sage into your skin, splashing some of the water from the pool onto your body to further the work of the herbs.'
  woke = 'You wake up once more, blinking dazedly.'

  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@settings, OpenStruct.new)
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
      a.instance_variable_set(:@data, { 'bath' => bath })
    end
  end

  let(:crossing_bath) { { 'id' => 11_690, 'path_in' => ['go pool'], 'path_out' => ['out'] } }
  let(:ratha_bath) { { 'id' => 7489, 'path_in' => ['go pool'], 'path_out' => ['climb edge'] } }
  let(:bath) { crossing_bath }
  let(:moves) { [] }
  let(:messages) { [] }

  # Each move's result, as Lich's move gives it: true, false or nil.
  def moves_go(results)
    allow(actions).to receive(:move) do |dir|
      moves << dir
      results.fetch(dir, true)
    end
  end

  before do
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(DRC).to receive(:fix_standing)
    allow(DRCI).to receive(:stow_hands)
    allow(actions).to receive(:safe_walk_to).and_return(true)
    allow(actions).to receive(:get_supply).and_return('#80001')
    allow(actions).to receive(:put_supply).and_return(true)
    allow(actions).to receive(:matchtimeout).and_return(woke)
    allow(DRC).to receive(:bput).with(/^rub my/, any_args) do |_command, *patterns|
      patterns.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }.find { |r| r.match?(rubbed) }.then { |r| r ? rubbed[r] : '' }
    end
    allow(Room).to receive(:current).and_return(OpenStruct.new(id: 13_215))
  end

  it 'returns true, with no message, when it woke and walked out' do
    moves_go({})

    expect(actions.bathe).to be(true)

    expect(moves).to eq(['go pool', 'out'])
    expect(messages).to be_empty
  end

  it 'returns false and says where it stopped when it woke but OUT did not go (nil: blocked for now)' do
    moves_go('out' => nil)

    expect(actions.bathe).to be(false)

    expect(DRC).to have_received(:fix_standing)
    expect(moves).to eq(['go pool', 'out'])
    expect(messages).to eq(
      ["Theurgy: ending the bathe ritual: couldn't leave the bath: going 'out' did not work; you may still be in the pool (room 13215)."]
    )
  end

  it 'returns false when OUT says the exit is wrong (false)' do
    moves_go('out' => false)

    expect(actions.bathe).to be(false)

    expect(messages.last).to include("going 'out' did not work")
  end

  it 'leaves the room out of the message when the room is unknown' do
    moves_go('out' => nil)
    allow(Room).to receive(:current).and_return(nil)

    expect(actions.bathe).to be(false)

    expect(messages).to eq(
      ["Theurgy: ending the bathe ritual: couldn't leave the bath: going 'out' did not work; you may still be in the pool."]
    )
  end

  it 'says both when it did not wake and OUT did not go' do
    moves_go('out' => nil)
    allow(actions).to receive(:matchtimeout).and_return(false)

    expect(actions.bathe).to be(false)

    expect(messages).to eq(
      ["Theurgy: ending the bathe ritual: you didn't wake from the bath within 300 seconds.",
       "Theurgy: ending the bathe ritual: couldn't leave the bath: going 'out' did not work; you may still be in the pool (room 13215)."]
    )
  end

  it 'says where it stopped when OUT does not go on the early exit after a failed herb' do
    moves_go('out' => nil)
    allow(DRC).to receive(:bput).with('rub my sage', any_args).and_return('')

    expect(actions.bathe).to be(false)

    expect(DRCI).to have_received(:stow_hands)
    expect(actions).not_to have_received(:matchtimeout)
    expect(moves).to eq(['go pool', 'out'])
    expect(messages).to eq(
      ['Theurgy: ending the bathe ritual: rubbing your sage did not work (no reply theurgy knows).',
       "Theurgy: ending the bathe ritual: couldn't leave the bath: going 'out' did not work; you may still be in the pool (room 13215)."]
    )
  end

  it 'stops at the first exit move that does not go and sends none after it' do
    bath['path_out'] = ['out', 'go path']
    moves_go('out' => nil)

    expect(actions.bathe).to be(false)

    expect(moves).to eq(['go pool', 'out'])
  end

  context 'in Ratha (CLIMB EDGE)' do
    let(:bath) { ratha_bath }

    before { allow(Room).to receive(:current).and_return(OpenStruct.new(id: 14_341)) }

    it 'returns true when CLIMB EDGE goes' do
      moves_go({})

      expect(actions.bathe).to be(true)

      expect(moves).to eq(['go pool', 'climb edge'])
      expect(messages).to be_empty
    end

    it 'returns false and names CLIMB EDGE and the pool room when it does not go' do
      moves_go('climb edge' => nil)

      expect(actions.bathe).to be(false)

      expect(messages).to eq(
        ["Theurgy: ending the bathe ritual: couldn't leave the bath: going 'climb edge' did not work; you may still be in the pool (room 14341)."]
      )
    end
  end
end
