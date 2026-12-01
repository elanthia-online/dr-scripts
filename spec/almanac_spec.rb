# frozen_string_literal: true

require_relative 'spec_helper'

# use_almanac pauses other scripts, then gets the almanac. should_not_use_almanac?
# checks almanac_no_use_scripts before that, but a script can start between the
# check and the pause: taskmaster started remedy in that gap, remedy wasn't in
# the pause list, and the almanac took the hand remedy needed for its
# instructions ("Remedy: could not study the potion instructions. Stopping.").
RSpec.describe 'Almanac#use_almanac' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) do
    instance = Almanac.allocate
    instance.instance_variable_set(:@no_use_scripts, ['remedy', 'sew'])
    instance.instance_variable_set(:@almanac_skills, [])
    instance.instance_variable_set(:@almanac, 'almanac')
    instance.instance_variable_set(:@report_usage_details, false)
    instance
  end

  before do
    reset_data
    $running_scripts = []
    allow(almanac).to receive(:pause)
    allow(DRC).to receive(:safe_pause_list).and_return(['t2', 'taskmaster'])
    allow(DRC).to receive(:safe_unpause_list)
    allow(DRC).to receive(:bput) do |command, *_patterns|
      command.start_with?('study') ? "You believe you've learned something significant about Bow!" : 'You turn'
    end
    allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
    allow(DRCI).to receive(:in_hands?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
  end

  context 'when a no-use script starts after the check but before the pause' do
    before do
      allow(DRC).to receive(:safe_pause_list) do
        $running_scripts << 'remedy'
        ['t2', 'taskmaster']
      end
    end

    it 'does not get the almanac' do
      almanac.use_almanac

      expect(DRCI).not_to have_received(:get_item_if_not_held?)
      expect(DRC).not_to have_received(:bput)
    end

    it 'unpauses exactly the scripts it paused' do
      almanac.use_almanac

      expect(DRC).to have_received(:safe_unpause_list).with(['t2', 'taskmaster']).once
    end

    it 'leaves the use timer alone, so the next loop tries again' do
      UserVars.almanac_last_use = Time.at(0)

      almanac.use_almanac

      expect(UserVars.almanac_last_use).to eq(Time.at(0))
    end
  end

  context 'when no no-use script is running after the pause' do
    before { $running_scripts = ['t2', 'taskmaster', 'go2'] }

    it 'gets and studies the almanac, then unpauses' do
      almanac.use_almanac

      expect(DRCI).to have_received(:get_item_if_not_held?).with('almanac')
      expect(DRC).to have_received(:bput).with('study my almanac', any_args)
      expect(DRC).to have_received(:safe_unpause_list).with(['t2', 'taskmaster']).once
    end
  end
end

# The capped check used to run only at startup. When the last skill capped while
# almanac was running, every skill read 34/34, no skill was left to pick, and
# use_almanac returned before starting the cooldown: "training skill is" every
# second, forever (Mahtra, Alchemy 1750, 2026-12-01).
RSpec.describe 'Almanac#run' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) { Almanac.allocate }
  let(:skill) { Struct.new(:name, :rank, :exp) }

  before do
    reset_data
    allow(almanac).to receive(:pause)
    allow(DRC).to receive(:message)
  end

  context 'when every skill caps while the script runs' do
    before do
      allow(DRSkill).to receive(:list).and_return([skill.new('Alchemy', 1750, 34), skill.new('Forging', 1750, 34)])
    end

    it 'exits with a message before trying the almanac' do
      allow(almanac).to receive(:should_not_use_almanac?)

      expect { almanac.run }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('All skills are capped, exiting')
      expect(almanac).not_to have_received(:should_not_use_almanac?)
    end
  end

  context 'when a skill is still below 1750' do
    before do
      allow(DRSkill).to receive(:list).and_return([skill.new('Alchemy', 1749, 32), skill.new('Forging', 1750, 34)])
      # Leave the loop on the second pass.
      allow(almanac).to receive(:should_not_use_almanac?).and_return(true, true)
      allow(almanac).to receive(:pause).and_invoke(->(*) {}, ->(*) { raise StopIteration })
    end

    it 'keeps looping' do
      almanac.run

      expect(almanac).to have_received(:should_not_use_almanac?).twice
      expect(DRC).not_to have_received(:message)
    end
  end

  context 'when the skill list has not been parsed yet' do
    before { allow(DRSkill).to receive(:list).and_return([]) }

    it 'does not treat it as capped' do
      expect(almanac.send(:all_skills_capped?)).to be(false)
    end
  end
end
