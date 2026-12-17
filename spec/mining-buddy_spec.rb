# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

load_lic_class('mining-buddy.lic', 'MiningBuddy')

# check_repair's shop repair: a worn implement goes to ;repair, which banks,
# walks to the repairer, hands it in, collects the ticket and puts it back, or
# stops saying what is left to do. Its own hand-in used to send two GIVEs
# after a walk that failed and then LOOK at a ticket forever (issue #8308).
RSpec.describe MiningBuddy do
  let(:buddy) { MiningBuddy.allocate }
  let(:steps) { [] }
  # The ANALYZE replies in turn: worn (Roundtime reads as "needs repair"),
  # then, after ;repair, repaired.
  let(:analyze_replies) { ['Roundtime', 'You are certain that the pickaxe is in pristine condition.'] }
  # Whether the implement is on the character after ;repair.
  let(:implement_back) { true }

  before do
    buddy.instance_variable_set(:@hometown, 'Langenfirth')
    buddy.instance_variable_set(:@mining_implement, 'steel pickaxe')
    buddy.instance_variable_set(:@bag, 'backpack')
    buddy.instance_variable_set(:@bag_items, [])
    buddy.instance_variable_set(:@forging_belt, nil)
    buddy.instance_variable_set(:@mine_repair_own_tools, false)
    allow(DRCI).to receive(:in_hands?).and_return(false)
    allow(DRCC).to receive(:get_crafting_item) do |item, _bag, _bag_items, _belt, skip_exit = false|
      steps << "get #{item}"
      skip_exit ? implement_back : true
    end
    allow(DRCC).to receive(:stow_crafting_item) do |item, *|
      steps << "stow #{item}"
      true
    end
    allow(DRC).to receive(:wait_for_script_to_complete) { |name, args| steps << ";#{name} #{args.join(' | ')}" }
    allow(DRC).to receive(:message) { |text| steps << "message: #{text}" }
    allow(DRC).to receive(:bput) do |command, *_patterns|
      steps << command
      command.start_with?('analyze') ? analyze_replies.shift.to_s : ''
    end
    allow(DRCT).to receive(:walk_to)
    allow(buddy).to receive(:waitrt?)
    allow(buddy).to receive(:pause)
  end

  it 'has ;repair repair a worn implement, named as one word, then finds it back and mines on' do
    expect { buddy.check_repair }.not_to raise_error

    expect(steps).to eq(['get steel pickaxe', 'analyze my steel pickaxe', 'stow steel pickaxe',
                         ';repair steel pickaxe',
                         'get steel pickaxe', 'analyze my steel pickaxe', 'stow steel pickaxe'])
    expect(DRC).to have_received(:wait_for_script_to_complete).with('repair', ['steel pickaxe'])
  end

  it 'walks, gives and waits for no ticket itself' do
    buddy.check_repair

    expect(DRCT).not_to have_received(:walk_to)
    expect(steps.grep(/^give|ticket/)).to be_empty
  end

  # ;repair stopped (a walk that failed, no ticket, a ticket never ready) and
  # said what is left; mining on would only fail at the next ANALYZE.
  context 'when the implement is not back from ;repair' do
    let(:implement_back) { false }

    it 'stops, saying so' do
      expect { buddy.check_repair }.to raise_error(SystemExit)
      expect(steps.last(2)).to eq(['get steel pickaxe',
                                   'message: *** Your steel pickaxe is not back from ;repair: its messages above say what is left to do. Stopping mining-buddy. ***'])
    end
  end

  # ;repair ended without handing it in (a walk that failed, a hand-in with
  # no ticket, no repairer, Fang Cove closed): mining on would start ;repair
  # again at every room.
  context 'when the implement is back but still worn' do
    let(:analyze_replies) { %w[Roundtime Roundtime] }

    it 'stops, saying so' do
      expect { buddy.check_repair }.to raise_error(SystemExit)
      expect(steps.last).to eq('message: *** Your steel pickaxe still needs repair after ;repair: its messages above say why. Stopping mining-buddy. ***')
      expect(steps.count(';repair steel pickaxe')).to eq(1)
    end
  end

  context 'with an implement in good condition' do
    let(:analyze_replies) { ['in good condition'] }

    it 'leaves it alone' do
      buddy.check_repair
      expect(steps).to eq(['get steel pickaxe', 'analyze my steel pickaxe', 'stow steel pickaxe'])
    end
  end

  it 'repairs it itself with mine_repair_own_tools, without ;repair' do
    buddy.instance_variable_set(:@mine_repair_own_tools, true)
    $test_data = OpenStruct.new(crafting: { 'blacksmithing' => { 'Langenfirth' => {} } })
    allow(DRCC).to receive(:repair_own_tools)

    buddy.check_repair
    expect(DRCC).to have_received(:repair_own_tools).with({}, 'steel pickaxe', 'backpack', [], nil)
    expect(DRC).not_to have_received(:wait_for_script_to_complete)
  end
end
