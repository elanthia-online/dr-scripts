# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

load_lic_class('forestry-buddy.lic', 'ForestryBuddy')

# check_repair: the lumber implement goes to the hometown's repairer in
# base-town.yaml (the first of its `repairers` list, or the older
# metal_repair / leather_repair keys of a data/custom copy).
RSpec.describe ForestryBuddy do
  let(:buddy) { ForestryBuddy.allocate }
  let(:steps) { [] }

  before do
    buddy.instance_variable_set(:@hometown, 'Langenfirth')
    buddy.instance_variable_set(:@lumber_implement, 'axe')
    allow(buddy).to receive(:fput) { |command| steps << command }
    allow(buddy).to receive(:waitrt?)
    allow(buddy).to receive(:pause)
    allow(DRCT).to receive(:walk_to) { |room| steps << "walk to #{room}" }
    allow(DRC).to receive(:message) { |text| steps << "message: #{text}" }
    allow(DRC).to receive(:bput) do |command, *_patterns|
      steps << command
      command.start_with?('app ') ? 'Roundtime' : 'should be ready by now'
    end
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
    expect(steps).to eq(['get axe', 'app my axe', 'stow axe',
                         'message: No repairer for Langenfirth in base-town.yaml; not repairing your axe.'])
  end

  it 'does the same for a hometown base-town.yaml does not list' do
    town({})

    expect { buddy.check_repair }.not_to raise_error
    expect(steps.last).to eq('message: No repairer for Langenfirth in base-town.yaml; not repairing your axe.')
    expect(DRCT).not_to have_received(:walk_to)
  end
end
