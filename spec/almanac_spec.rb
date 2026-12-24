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

    expect(almanac).to have_received(:use_almanac).with([], any_args)
  end

  it 'waits for the pause lock, since it has nothing else to do' do
    almanac.run

    expect(almanac).to have_received(:use_almanac).with(anything, wait_for_pause: true)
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

# A Premium-only almanac on a non-Premium account answers every study with a
# refusal. The handler used to call exit. On a combat-trainer handoff that exit
# ran on combat-trainer's thread: it ended combat-trainer and skipped the
# unpause, so hunting-buddy and almanac stayed paused (#8563). use_almanac now
# stows the book once, unpauses and returns :premium_only, and the caller stops.
RSpec.describe 'Almanac#use_almanac when the almanac refuses a non-Premium account' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:refusal) { '[This diamond-hide almanac is only usable by a character with a Premium subscription.]' }
  let(:paused) { ['hunting-buddy', 'almanac'] }
  let(:almanac) do
    instance = Almanac.allocate
    instance.instance_variable_set(:@no_use_scripts, ['combat-trainer', 'hunting-buddy'])
    instance.instance_variable_set(:@almanac_skills, [])
    instance.instance_variable_set(:@almanac, 'almanac')
    instance.instance_variable_set(:@report_usage_details, false)
    instance
  end

  before do
    reset_data
    $running_scripts = ['hunting-buddy', 'combat-trainer', 'almanac']
    UserVars.almanac_last_use = Time.at(0)
    allow(almanac).to receive(:pause)
    allow(DRC).to receive(:safe_pause_list).and_return(paused)
    allow(DRC).to receive(:safe_unpause_list)
    allow(DRC).to receive(:message)
    allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
    allow(DRCI).to receive(:in_hands?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
  end

  shared_examples 'a refused study' do
    it 'returns :premium_only instead of exiting' do
      expect(almanac.use_almanac).to eq(:premium_only)
    end

    it 'stows the book once and unpauses every script it paused' do
      almanac.use_almanac

      expect(DRCI).to have_received(:put_away_item?).with('almanac').once
      expect(DRC).to have_received(:safe_unpause_list).with(paused).once
    end

    it 'leaves the use timer alone' do
      almanac.use_almanac

      expect(UserVars.almanac_last_use).to eq(Time.at(0))
    end

    it 'says why' do
      almanac.use_almanac

      expect(DRC).to have_received(:message).with('Premium almanac detected in a non-premium account.')
    end

    it 'never takes the book out again on a later call' do
      almanac.use_almanac

      expect(almanac.use_almanac).to eq(:premium_only)
      expect(DRC).to have_received(:safe_pause_list).once
      expect(DRCI).to have_received(:get_item_if_not_held?).once
    end
  end

  context 'when the book is open' do
    before do
      allow(DRC).to receive(:bput) { |command, *| command.start_with?('study') ? refusal : 'You turn' }
    end

    it_behaves_like 'a refused study'
  end

  # A closed book answers the first study with "STUDY its contents.", and
  # study_almanac opens it and studies again. The refusal comes on the retry.
  context 'when the book is closed' do
    before do
      studies = ['You will need to open it first and then STUDY its contents.', refusal]
      allow(DRC).to receive(:bput) do |command, *|
        if command.start_with?('study') then studies.shift
        elsif command.start_with?('open') then 'You open your almanac.'
        else 'You turn'
        end
      end
    end

    it_behaves_like 'a refused study'

    it 'opens the book once' do
      almanac.use_almanac

      expect(DRC).to have_received(:bput).with('open my almanac', any_args).once
      expect(DRC).to have_received(:bput).with('study my almanac', any_args).twice
    end
  end

  context 'with almanac_report_details on' do
    before do
      almanac.instance_variable_set(:@report_usage_details, true)
      allow(DRC).to receive(:bput) { |command, *| command.start_with?('study') ? refusal : 'You turn' }
    end

    it 'turns the experience echo back off' do
      almanac.use_almanac

      expect(UserVars.echo_exp).to be(false)
    end
  end

  context 'when the study succeeds' do
    before do
      allow(DRC).to receive(:bput) { |command, *| command.start_with?('study') ? "You believe you've learned something significant about Bow!" : 'You turn' }
    end

    it 'returns nil, which no caller reads as a refusal' do
      expect(almanac.use_almanac).to be_nil
    end
  end
end

# Standalone almanac reports the refusal and exits, but only after use_almanac
# has stowed the book and unpaused the other scripts.
RSpec.describe 'Almanac#run when the almanac refuses a non-Premium account' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) { Almanac.allocate }

  before do
    reset_data
    allow(almanac).to receive(:exit_if_all_skills_capped)
    # Leave the loop on the second pause, so a run loop that never exits fails
    # the example instead of spinning forever.
    allow(almanac).to receive(:pause).and_invoke(->(*) {}, ->(*) { raise StopIteration })
    allow(DRC).to receive(:message)
  end

  it 'exits on the pass after use_almanac returns :premium_only' do
    allow(almanac).to receive(:should_not_use_almanac?).and_return(false)
    allow(almanac).to receive(:use_almanac) do
      almanac.instance_variable_set(:@premium_only, true)
      :premium_only
    end

    expect { almanac.run }.to raise_error(SystemExit)
    expect(almanac).to have_received(:use_almanac).once
    expect(DRC).to have_received(:message).with('Exiting')
  end

  # combat-trainer's handoff found the refusal; the run loop must not take the
  # book out again just to be refused.
  it 'exits without trying the almanac when a handoff was already refused' do
    almanac.instance_variable_set(:@premium_only, true)
    allow(almanac).to receive(:should_not_use_almanac?)
    allow(almanac).to receive(:use_almanac)

    expect { almanac.run }.to raise_error(SystemExit)
    expect(almanac).not_to have_received(:should_not_use_almanac?)
    expect(almanac).not_to have_received(:use_almanac)
  end
end

# DRC.safe_pause_list returns false while another script (buff-watcher,
# smartlisten, wand-watcher, ...) holds the pause lock. use_almanac then waited
# 30 seconds at a time. On a combat-trainer handoff that wait ran on
# combat-trainer's thread, after it had retreated, and froze it in the fight
# ("Cannot pause, trying again in 30 seconds." from combat-trainer).
RSpec.describe 'Almanac#use_almanac when another script holds the pause lock' do
  before(:all) { load_lic_class('almanac.lic', 'Almanac') }

  let(:almanac) do
    instance = Almanac.allocate
    instance.instance_variable_set(:@no_use_scripts, ['combat-trainer', 'hunting-buddy'])
    instance.instance_variable_set(:@almanac_skills, [])
    instance.instance_variable_set(:@almanac, 'almanac')
    instance.instance_variable_set(:@report_usage_details, false)
    instance
  end

  before do
    reset_data
    $running_scripts = ['hunting-buddy', 'combat-trainer', 'almanac']
    UserVars.almanac_last_use = Time.at(0)
    allow(almanac).to receive(:pause)
    allow(almanac).to receive(:echo)
    allow(DRC).to receive(:safe_unpause_list)
    allow(DRC).to receive(:bput) { |command, *| command.start_with?('study') ? "You believe you've learned something significant about Bow!" : 'You turn' }
    allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
    allow(DRCI).to receive(:in_hands?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
  end

  context 'when called by combat-trainer' do
    before do
      # Busy every time; raise rather than spin if use_almanac keeps waiting.
      tries = 0
      allow(DRC).to receive(:safe_pause_list) do
        raise 'kept waiting for the pause lock' if (tries += 1) > 3

        false
      end
    end

    it 'skips the study without waiting' do
      expect(almanac.use_almanac).to be_nil

      expect(almanac).not_to have_received(:pause)
      expect(DRC).to have_received(:safe_pause_list).once
      expect(DRCI).not_to have_received(:get_item_if_not_held?)
    end

    it 'unpauses nothing, since it paused nothing and holds no lock' do
      almanac.use_almanac

      expect(DRC).not_to have_received(:safe_unpause_list)
    end

    it 'leaves the use timer alone, so the next turn tries again' do
      almanac.use_almanac

      expect(UserVars.almanac_last_use).to eq(Time.at(0))
    end

    it 'says why' do
      almanac.use_almanac

      expect(almanac).to have_received(:echo).with('Another script is pausing scripts, skipping the almanac for now.')
    end

    it 'studies on a later call once the lock is free' do
      almanac.use_almanac
      allow(DRC).to receive(:safe_pause_list).and_return(['t2'])

      almanac.use_almanac

      expect(DRC).to have_received(:bput).with('study my almanac', any_args).once
      expect(DRC).to have_received(:safe_unpause_list).with(['t2']).once
    end
  end

  context 'when called by the run loop' do
    before do
      # The run loop only gets here when no no-use script is running.
      $running_scripts = ['t2', 'almanac']
      allow(DRC).to receive(:safe_pause_list).and_return(false, false, ['t2'])
    end

    it 'waits 30 seconds at a time until the lock is free, then studies' do
      almanac.use_almanac([], wait_for_pause: true)

      expect(almanac).to have_received(:pause).with(30).twice
      expect(DRC).to have_received(:bput).with('study my almanac', any_args).once
      expect(DRC).to have_received(:safe_unpause_list).with(['t2']).once
    end
  end
end
