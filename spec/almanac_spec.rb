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

  # combat-trainer's Almanac training ability calls $ALMANAC.use_almanac with no
  # arguments. combat-trainer is on almanac_no_use_scripts, as is the
  # hunting-buddy that started it, so the check after the pause used to find
  # one running every time and return without studying or starting the
  # cooldown: combat-trainer retreated and engaged for nothing every 30 seconds
  # for the whole hunt (Jazriel, 2026-12-24).
  context 'when called by combat-trainer during a hunt' do
    before do
      almanac.instance_variable_set(:@no_use_scripts, ['combat-trainer', 'hunting-buddy', 'remedy'])
      $running_scripts = ['t2', 'hunting-buddy', 'combat-trainer']
      allow(DRC).to receive(:safe_pause_list).and_return(['t2', 'hunting-buddy'])
    end

    it 'studies the almanac and unpauses what it paused' do
      almanac.use_almanac

      expect(DRCI).to have_received(:get_item_if_not_held?).with('almanac')
      expect(DRC).to have_received(:bput).with('study my almanac', any_args)
      expect(DRC).to have_received(:safe_unpause_list).with(['t2', 'hunting-buddy']).once
    end

    it 'starts the cooldown' do
      UserVars.almanac_last_use = Time.at(0)

      almanac.use_almanac

      expect(almanac.send(:almanac_on_cooldown?)).to be(true)
    end

    # safe_pause_list leaves out a script that is already paused, one with
    # no_pause_all, and a child whose parent it paused first. hunting-buddy is
    # still running then, and must not block the study either.
    it 'studies when hunting-buddy is running but not in the pause list' do
      allow(DRC).to receive(:safe_pause_list).and_return(['t2'])

      almanac.use_almanac

      expect(DRC).to have_received(:bput).with('study my almanac', any_args)
    end

    it 'still stops when another no-use script starts during the pause' do
      allow(DRC).to receive(:safe_pause_list) do
        $running_scripts << 'remedy'
        ['t2', 'hunting-buddy']
      end

      almanac.use_almanac

      expect(DRCI).not_to have_received(:get_item_if_not_held?)
      expect(DRC).to have_received(:safe_unpause_list).with(['t2', 'hunting-buddy']).once
    end
  end

  context 'when almanac_no_use_scripts is blank in the yaml' do
    before do
      almanac.instance_variable_set(:@no_use_scripts, nil)
      $running_scripts = ['combat-trainer']
    end

    it 'studies the almanac' do
      almanac.use_almanac

      expect(DRC).to have_received(:bput).with('study my almanac', any_args)
    end
  end

  # The run loop calls use_almanac only after should_not_use_almanac? found no
  # no-use script running, so any that is running after the pause started in
  # the gap, even one that was already running when use_almanac began.
  context 'when called by the run loop' do
    before do
      almanac.instance_variable_set(:@no_use_scripts, ['combat-trainer', 'remedy'])
      $running_scripts = ['t2', 'combat-trainer']
    end

    it 'stops for a no-use script that is running after the pause' do
      almanac.use_almanac([])

      expect(DRCI).not_to have_received(:get_item_if_not_held?)
      expect(DRC).to have_received(:safe_unpause_list).with(['t2', 'taskmaster']).once
    end
  end
end

RSpec.describe 'Almanac#run calling use_almanac' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) { Almanac.allocate }

  before do
    reset_data
    allow(almanac).to receive(:exit_if_all_skills_capped)
    allow(almanac).to receive(:should_not_use_almanac?).and_return(false)
    allow(almanac).to receive(:use_almanac)
    allow(almanac).to receive(:pause).and_raise(StopIteration)
  end

  it 'passes no already-running scripts, since it has just checked for them' do
    almanac.run

    expect(almanac).to have_received(:use_almanac).with([])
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

  # EXP ALL 0 lists untrained skills at rank 0. Mahtra, fully capped, still showed
  # "Mechanical Lore:      0 00% clear" (2026-12-01 21:20:39), and Lich keeps it
  # in DRSkill.list, so a plain all-at-1750 check never fired for her. Others
  # hold real Mechanical Lore ranks (Byd: 121), which the almanac never trains.
  context 'when the only skills below 1750 are at rank 0 or Mechanical Lore' do
    before do
      allow(DRSkill).to receive(:list).and_return(
        [skill.new('Alchemy', 1750, 34), skill.new('Mechanical Lore', 121, 0), skill.new('Thievery', 0, 0)]
      )
      allow(almanac).to receive(:should_not_use_almanac?)
    end

    it 'exits with a message' do
      expect { almanac.run }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('All skills are capped, exiting')
    end
  end

  context 'when the skill list has not been parsed yet' do
    before { allow(DRSkill).to receive(:list).and_return([]) }

    it 'does not treat it as capped' do
      expect(almanac.send(:all_skills_capped?)).to be(false)
    end
  end
end

RSpec.describe 'Almanac#skill_with_lowest_mindstate' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) { Almanac.allocate }
  let(:skill) { Struct.new(:name, :rank, :exp) }

  it 'picks the uncapped skill with the lowest mindstate, skipping rank 0 and Mechanical Lore' do
    allow(DRSkill).to receive(:list).and_return(
      [skill.new('Mechanical Lore', 0, 0), skill.new('Thievery', 0, 0), skill.new('Alchemy', 1750, 34),
       skill.new('Forging', 1600, 20), skill.new('Life Magic', 1700, 5)]
    )

    expect(almanac.send(:skill_with_lowest_mindstate)).to eq('Magic')
  end

  it 'returns nil when nothing is left to train' do
    allow(DRSkill).to receive(:list).and_return([skill.new('Alchemy', 1750, 34), skill.new('Mechanical Lore', 0, 0)])

    expect(almanac.send(:skill_with_lowest_mindstate)).to be_nil
  end
end

# When no training skill is found, use_almanac used to return without touching
# the use timer, so the run loop came straight back every second.
RSpec.describe 'Almanac#use_almanac with nothing to train' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:skill) { Struct.new(:name, :rank, :exp) }
  let(:almanac) do
    instance = Almanac.allocate
    instance.instance_variable_set(:@almanac_skills, ['Alchemy'])
    instance.instance_variable_set(:@priority_skills, [])
    instance
  end

  before do
    reset_data
    DRSkill._set_xp('Alchemy', 34)
    allow(DRSkill).to receive(:list).and_return([skill.new('Alchemy', 1750, 34), skill.new('Mechanical Lore', 0, 0)])
    allow(DRC).to receive(:safe_pause_list)
    allow(almanac).to receive(:echo)
  end

  it 'waits a minute before trying again and does not pause scripts' do
    UserVars.almanac_last_use = Time.at(0)

    almanac.use_almanac

    expect(Time.now - UserVars.almanac_last_use).to be_within(5).of(540)
    expect(almanac.send(:almanac_on_cooldown?)).to be(true)
    expect(DRC).not_to have_received(:safe_pause_list)
  end
end
