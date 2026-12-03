# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('smelt.lic', 'Smelt')

RSpec.describe Smelt do
  let(:smelter) do
    Smelt.allocate.tap do |s|
      s.instance_variable_set(:@rod, 'stirring rod')
      s.instance_variable_set(:@bag, 'odaj')
      s.instance_variable_set(:@belt, nil)
    end
  end

  # The forge room Saelia smelted in on 2026-12-04, as its links list it.
  let(:forge_loot) do
    [
      OpenStruct.new(id: '77849', noun: 'bucket', name: 'large waste bucket'),
      OpenStruct.new(id: '77848', noun: 'fuel', name: 'pile of fuel'),
      OpenStruct.new(id: '77847', noun: 'cutter', name: 'ingot cutter'),
      OpenStruct.new(id: '77846', noun: 'crucible', name: 'granite crucible')
    ]
  end

  let(:held) { { 'stirring rod' => '8678372', 'flux' => '8678600', 'bellows' => '8678374', 'tongs' => '8678373', 'shovel' => '8678375' } }
  let(:sent) { [] }

  # Plays +replies+ to the bput calls in order, recording each command.
  def reply_with(*replies)
    allow(DRC).to receive(:bput) do |command, *_matches|
      sent << command
      replies.shift || 'roundtime'
    end
  end

  before do
    $room_loot = forge_loot
    allow(smelter).to receive(:swap_tool)
    allow(smelter).to receive(:waitrt?)
    allow(DRCI).to receive(:held_id) { |name| held[name] }
    Flags['smelt-done'] = nil
  end

  after { $room_loot = nil }

  it 'stirs the crucible by its room id with the rod by its id' do
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end

  it 'pours the flux by id into the crucible by id, then stirs' do
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour #8678600 in #77846', 'stir #77846 with #8678372'])
  end

  it 'turns the crucible, pushes the bellows and shovels the fuel pile by id' do
    reply_with('clumps of molten metal', 'flickers and is unable to consume', 'needs more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'turn #77846 with #8678372', 'push #8678374', 'push #77848 with #8678375'])
  end

  it 'pushes the fuel with the adjustable tongs when the setup has them' do
    reply_with('needs some more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373'])
  end

  # The command used to keep naming the tongs after swapping to the shovel.
  it 'retries the fuel with the shovel it swapped to when the tongs will not push' do
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
  end

  it 'stops instead of looping when the shovel will not push the fuel either' do
    messages = []
    allow(DRC).to receive(:message) { |text| messages << text }
    reply_with('needs more fuel', 'think pushing that would have any effect', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
    expect(messages).to eq(['*** The shovel will not push the fuel either. Stopping the smelt; tend the forge by hand. ***'])
  end

  it 'stops at once when a plain shovel will not push the fuel' do
    allow(DRC).to receive(:message)
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678375'])
  end

  it 'falls back to the nouns when the room has no links and the hands give no id' do
    $room_loot = []
    allow(DRCI).to receive(:held_id).and_return(nil)
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour my flux in crucible', 'stir crucible with my stirring rod'])
  end

  it 'names the crucible by noun when the room has two' do
    $room_loot = forge_loot + [OpenStruct.new(id: '77850', noun: 'crucible', name: 'iron crucible')]
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir crucible with #8678372'])
  end

  it 'stops when the smelting is done' do
    allow(DRC).to receive(:bput) do |command, *_|
      sent << command
      Flags['smelt-done'] = true
      'roundtime'
    end
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end
end
