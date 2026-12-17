# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

load_lic_class('mining-buddy.lic', 'MiningBuddy')

# check_repair's shop repair: the mining implement goes to the hometown's
# repairer in base-town.yaml (the first of its `repairers` list, or the older
# metal_repair / leather_repair keys of a data/custom copy).
RSpec.describe MiningBuddy do
  let(:buddy) { MiningBuddy.allocate }
  let(:steps) { [] }
  # The ANALYZE reply of a worn implement: check_repair reads Roundtime as "needs repair".
  let(:analyze_reply) { 'Roundtime' }

  before do
    buddy.instance_variable_set(:@hometown, 'Langenfirth')
    buddy.instance_variable_set(:@mining_implement, 'shovel')
    buddy.instance_variable_set(:@bag, 'backpack')
    buddy.instance_variable_set(:@bag_items, [])
    buddy.instance_variable_set(:@forging_belt, nil)
    buddy.instance_variable_set(:@mine_repair_own_tools, false)
    allow(DRCI).to receive(:in_hands?).and_return(false)
    allow(DRCC).to receive(:get_crafting_item) { |item, *| steps << "get #{item}" }
    allow(DRCC).to receive(:stow_crafting_item) { |item, *| steps << "stow #{item}" }
    allow(DRCT).to receive(:walk_to) { |room| steps << "walk to #{room}" }
    allow(DRC).to receive(:message) { |text| steps << "message: #{text}" }
    allow(DRC).to receive(:bput) do |command, *_patterns|
      steps << command
      case command
      when /^analyze/ then analyze_reply
      when /^look at my ticket/ then 'should be ready by now'
      else ''
      end
    end
    allow(buddy).to receive(:waitrt?)
    allow(buddy).to receive(:pause)
  end

  def town(data)
    $test_data = OpenStruct.new(town: data)
  end

  it "takes a worn implement to the first of the hometown's repairers (Kamze in Langenfirth)" do
    town('Langenfirth' => { 'repairers' => [{ 'id' => 12_209, 'name' => 'Kamze' }, { 'id' => 12_218, 'name' => 'Dagul' }] })

    buddy.check_repair
    expect(steps).to include('walk to 12209', 'give Kamze')
    expect(steps.grep(/Dagul|12218/)).to be_empty
  end

  it 'takes it to the metal repairer of an older data/custom copy, else to its leather repairer' do
    town('Langenfirth' => { 'leather_repair' => { 'id' => 12_209, 'name' => 'Kamze' }, 'metal_repair' => { 'id' => 12_218, 'name' => 'Dagul' } })
    buddy.check_repair
    expect(steps).to include('walk to 12218', 'give Dagul')

    steps.clear
    town('Langenfirth' => { 'leather_repair' => { 'id' => 12_209, 'name' => 'Kamze' } })
    buddy.check_repair
    expect(steps).to include('walk to 12209', 'give Kamze')
  end

  # Review of #8296: a repairers written as one entry (a data/custom copy)
  # raised TypeError (Hash#first gave ["id", 12209]).
  it 'takes a repairers written as one entry, not a list' do
    town('Langenfirth' => { 'repairers' => { 'id' => 12_209, 'name' => 'Kamze' } })

    expect { buddy.check_repair }.not_to raise_error
    expect(steps).to include('walk to 12209', 'give Kamze')
  end

  it 'says the hometown has no repairer and skips the repair, rather than walking nowhere' do
    town('Langenfirth' => { 'currency' => 'lirums' })

    expect { buddy.check_repair }.not_to raise_error
    expect(steps).to eq(['get shovel', 'analyze my shovel', 'stow shovel',
                         'message: No repairer for Langenfirth in base-town.yaml; not repairing your shovel.'])
  end

  it 'does the same for a hometown base-town.yaml does not list' do
    town({})

    expect { buddy.check_repair }.not_to raise_error
    expect(steps.last).to eq('message: No repairer for Langenfirth in base-town.yaml; not repairing your shovel.')
    expect(DRCT).not_to have_received(:walk_to)
  end

  it 'leaves an implement that needs no repair alone' do
    town('Langenfirth' => {})
    allow(DRC).to receive(:bput) do |command, *_patterns|
      steps << command
      'in good condition'
    end

    buddy.check_repair
    expect(steps).to eq(['get shovel', 'analyze my shovel', 'stow shovel'])
  end
end
