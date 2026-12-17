# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

load_lic_class('forestry-buddy.lic', 'ForestryBuddy')

# check_repair: a worn implement goes to ;repair, which banks, walks to the
# repairer, hands it in, collects the ticket and puts it back, or stops saying
# what is left to do. Its own hand-in used to send two GIVEs after a walk that
# failed and then LOOK at a ticket forever (issue #8308).
RSpec.describe ForestryBuddy do
  let(:buddy) { ForestryBuddy.allocate }
  let(:steps) { [] }
  # The APPRAISE replies in turn: worn (Roundtime reads as "needs repair"),
  # then, after ;repair, repaired.
  let(:appraise_replies) { ['Roundtime', 'pristine condition'] }
  # Whether the implement is on the character after ;repair.
  let(:implement_back) { true }

  before do
    buddy.instance_variable_set(:@hometown, 'Langenfirth')
    buddy.instance_variable_set(:@lumber_implement, 'steel axe')
    allow(buddy).to receive(:fput) { |command| steps << command }
    allow(buddy).to receive(:waitrt?)
    allow(buddy).to receive(:pause)
    allow(DRCT).to receive(:walk_to)
    allow(DRC).to receive(:wait_for_script_to_complete) { |name, args| steps << ";#{name} #{args.join(' | ')}" }
    allow(DRC).to receive(:message) { |text| steps << "message: #{text}" }
    allow(DRCI).to receive(:exists?) do |item|
      steps << "tap #{item}"
      implement_back
    end
    allow(DRC).to receive(:bput) do |command, *_patterns|
      steps << command
      command.start_with?('app ') ? appraise_replies.shift.to_s : ''
    end
  end

  it 'has ;repair repair a worn implement, named as one word, then finds it back and chops on' do
    expect { buddy.check_repair }.not_to raise_error

    expect(steps).to eq(['get steel axe', 'app my steel axe', 'stow steel axe',
                         ';repair steel axe',
                         'tap steel axe', 'get steel axe', 'app my steel axe', 'stow steel axe'])
    expect(DRC).to have_received(:wait_for_script_to_complete).with('repair', ['steel axe'])
  end

  it 'walks, gives and waits for no ticket itself' do
    buddy.check_repair

    expect(DRCT).not_to have_received(:walk_to)
    expect(steps.grep(/^give|ticket/)).to be_empty
  end

  # ;repair stopped (a walk that failed, no ticket, a ticket never ready) and
  # said what is left; chopping on would only fail at the next APPRAISE.
  context 'when the implement is not back from ;repair' do
    let(:implement_back) { false }

    it 'stops, saying so' do
      expect { buddy.check_repair }.to raise_error(SystemExit)
      expect(steps.last).to eq('message: *** Your steel axe is not back from ;repair: its messages above say what is left to do. Stopping forestry-buddy. ***')
    end
  end

  # ;repair ended without handing it in (a walk that failed, a hand-in with
  # no ticket, no repairer, Fang Cove closed): chopping on would start
  # ;repair again at every room.
  context 'when the implement is back but still worn' do
    let(:appraise_replies) { %w[Roundtime Roundtime] }

    it 'stops, saying so' do
      expect { buddy.check_repair }.to raise_error(SystemExit)
      expect(steps.last).to eq('message: *** Your steel axe still needs repair after ;repair: its messages above say why. Stopping forestry-buddy. ***')
      expect(steps.count(';repair steel axe')).to eq(1)
    end
  end

  context 'with an implement in good condition' do
    let(:appraise_replies) { ['in good condition'] }

    it 'leaves it alone' do
      buddy.check_repair
      expect(steps).to eq(['get steel axe', 'app my steel axe', 'stow steel axe'])
    end
  end
end
