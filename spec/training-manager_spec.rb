# frozen_string_literal: true

require 'yaml'
require_relative 'spec_helper'

load_lic_class('training-manager.lic', 'TrainingManager')

RSpec.describe TrainingManager do
  # Every hunt ends in check_repair (hunting_combo). These examples drive it one
  # hunt at a time and record the args each repair run got.
  let(:runs) { [] }
  let(:last_repair) { Time.at(1_000_000) }

  # initialize sends 'awaken' and loops forever, so build a bare instance and
  # set the two settings check_repair reads.
  def manager(repair_every:, skip_repair: false)
    tm = TrainingManager.allocate
    tm.instance_variable_set(:@repair_every, repair_every)
    tm.instance_variable_set(:@skip_repair, skip_repair)
    tm
  end

  # The value initialize keeps for a repair_every line in a character yaml.
  def repair_every_from_yaml(line)
    TrainingManager.allocate.repair_every_setting(YAML.safe_load(line)['repair_every'])
  end

  # The repair script finishes: its last step records when it finished
  # (crossing-repair's repair_handler, UserVars.repair_timer_snap = Time.now).
  def repair_runs_finish
    allow(DRC).to receive(:wait_for_script_to_complete) do |_name, args|
      runs << args.dup
      UserVars.repair_timer_snap = Time.now
      :script_handle
    end
  end

  # The repair script stops before its last step (stop_repair, a config exit,
  # ;kill): spec/crossing-repair_spec.rb shows each of those leaves the
  # snapshot alone.
  def repair_runs_stop_early
    allow(DRC).to receive(:wait_for_script_to_complete) do |_name, args|
      runs << args.dup
      :script_handle
    end
  end

  before do
    UserVars.repair_every_counter = 0
    UserVars.repair_timer_snap = last_repair
  end

  describe '#check_repair' do
    context 'with repair_every: 3' do
      it 'lets the repair script decide for the first two hunts' do
        repair_runs_finish
        tm = manager(repair_every: 3)

        2.times { tm.check_repair }

        expect(runs).to eq([[], []])
        expect(UserVars.repair_every_counter).to eq(2)
      end

      it 'forces the third hunt and starts counting again once that run finishes' do
        repair_runs_finish
        UserVars.repair_every_counter = 2

        manager(repair_every: 3).check_repair

        expect(runs).to eq([['force']])
        expect(UserVars.repair_every_counter).to eq(0)
      end

      it 'keeps the count while the forced run is still going' do
        counter_during_run = nil
        allow(DRC).to receive(:wait_for_script_to_complete) do
          counter_during_run = UserVars.repair_every_counter
          UserVars.repair_timer_snap = Time.now
        end
        UserVars.repair_every_counter = 2

        manager(repair_every: 3).check_repair

        expect(counter_during_run).to eq(3)
      end

      it 'forces again after the next hunt when the forced run stopped early' do
        repair_runs_stop_early
        UserVars.repair_every_counter = 2
        tm = manager(repair_every: 3)

        tm.check_repair
        tm.check_repair

        expect(runs).to eq([['force'], ['force']])
        expect(UserVars.repair_every_counter).to eq(4)
      end

      it 'forces every hunt while the forced run keeps stopping early' do
        repair_runs_stop_early
        tm = manager(repair_every: 3)

        5.times { tm.check_repair }

        expect(runs).to eq([[], [], ['force'], ['force'], ['force']])
      end

      it 'forces again after the next hunt when the repair script never started' do
        allow(DRC).to receive(:wait_for_script_to_complete) do |_name, args|
          runs << args.dup
          nil
        end
        UserVars.repair_every_counter = 2
        tm = manager(repair_every: 3)

        tm.check_repair
        tm.check_repair

        expect(runs).to eq([['force'], ['force']])
        expect(UserVars.repair_every_counter).to eq(4)
      end

      # lich-5 DRC.wait_for_script_to_complete returns false at once when
      # start_script refuses a script that is already running.
      it 'counts a repair run that was already going (started elsewhere) as unfinished' do
        allow(DRC).to receive(:wait_for_script_to_complete) do |_name, args|
          runs << args.dup
          false
        end
        UserVars.repair_every_counter = 2

        manager(repair_every: 3).check_repair

        expect(runs).to eq([['force']])
        expect(UserVars.repair_every_counter).to eq(3)
      end

      it 'starts counting again on the first forced run that finishes' do
        UserVars.repair_every_counter = 2
        tm = manager(repair_every: 3)
        repair_runs_stop_early
        tm.check_repair
        repair_runs_finish

        tm.check_repair
        tm.check_repair

        expect(runs).to eq([['force'], ['force'], []])
        expect(UserVars.repair_every_counter).to eq(1)
      end

      it 'keeps counting when an unforced run finishes (the repair script repaired on its own timer)' do
        repair_runs_finish
        UserVars.repair_every_counter = 1

        manager(repair_every: 3).check_repair

        expect(runs).to eq([[]])
        expect(UserVars.repair_every_counter).to eq(2)
      end

      # crossing-repair's initialize seeds the snapshot (||= Time.now) before it
      # decides whether to repair, so a character's first-ever forced run looks
      # finished even if it then stops: one early restart of the count, once.
      it 'treats the first snapshot ever written as a finished run' do
        UserVars.repair_timer_snap = nil
        allow(DRC).to receive(:wait_for_script_to_complete) { UserVars.repair_timer_snap ||= Time.now }
        UserVars.repair_every_counter = 2

        manager(repair_every: 3).check_repair

        expect(UserVars.repair_every_counter).to eq(0)
      end
    end

    context 'with repair_every: 1 (the base.yaml default)' do
      it 'forces every hunt' do
        repair_runs_finish
        tm = manager(repair_every: 1)

        2.times { tm.check_repair }

        expect(runs).to eq([['force'], ['force']])
        expect(UserVars.repair_every_counter).to eq(0)
      end
    end

    context 'with repair_every: 0' do
      it 'forces every hunt' do
        repair_runs_finish
        tm = manager(repair_every: 0)

        2.times { tm.check_repair }

        expect(runs).to eq([['force'], ['force']])
      end
    end

    context 'with repair_every: .inf' do
      it 'never forces and stops counting hunts' do
        repair_runs_finish
        UserVars.repair_every_counter = 1_000_000
        tm = manager(repair_every: repair_every_from_yaml('repair_every: .inf'))

        3.times { tm.check_repair }

        expect(runs).to eq([[], [], []])
        expect(UserVars.repair_every_counter).to eq(1_000_000)
      end
    end

    context "with a quoted repair_every: '3'" do
      it 'counts it as 3 instead of ending training-manager at the first hunt' do
        repair_runs_finish
        tm = manager(repair_every: repair_every_from_yaml("repair_every: '3'"))

        3.times { tm.check_repair }

        expect(runs).to eq([[], [], ['force']])
      end
    end

    context 'with a repair_every that is not a number' do
      it 'lets the repair script decide every hunt and does not count' do
        repair_runs_finish
        tm = manager(repair_every: repair_every_from_yaml('repair_every: three'))

        2.times { tm.check_repair }

        expect(runs).to eq([[], []])
        expect(UserVars.repair_every_counter).to eq(0)
      end
    end

    context 'without repair_every' do
      it 'lets the repair script decide and does not count' do
        repair_runs_finish

        manager(repair_every: nil).check_repair

        expect(runs).to eq([[]])
        expect(UserVars.repair_every_counter).to eq(0)
      end
    end

    context 'with skip_repair' do
      it 'runs no repair and leaves the count alone' do
        repair_runs_finish
        UserVars.repair_every_counter = 2

        expect(manager(repair_every: 3, skip_repair: true).check_repair).to be false
        expect(runs).to be_empty
        expect(UserVars.repair_every_counter).to eq(2)
      end
    end
  end

  describe '#initialize' do
    # Runs the real initialize on a bare instance with the game calls stubbed,
    # so the yaml value goes through the same path as at start.
    def start_with_yaml(yaml)
      tm = TrainingManager.allocate
      allow(tm).to receive(:fput)
      allow(tm).to receive(:parse_args).and_return(OpenStruct.new)
      allow(tm).to receive(:get_settings).and_return(OpenStruct.new(YAML.safe_load(yaml)))
      allow(tm).to receive(:get_data).and_return({})
      allow(tm).to receive(:town_loop)
      tm.send(:initialize)
      tm
    end

    it "keeps a quoted repair_every: '3' as the number 3, so the first compare after a hunt does not raise" do
      tm = start_with_yaml("repair_every: '3'")

      expect(tm.instance_variable_get(:@repair_every)).to eq(3)
    end
  end

  describe '#repair_every_setting' do
    subject(:tm) { TrainingManager.allocate }

    it 'keeps a whole number' do
      expect(tm.repair_every_setting(3)).to eq(3)
    end

    it 'keeps 0, which forces every hunt' do
      expect(tm.repair_every_setting(0)).to eq(0)
    end

    it 'turns a quoted whole number into that number, without a message' do
      expect(DRC).not_to receive(:message)

      expect(repair_every_from_yaml("repair_every: '3'")).to eq(3)
    end

    it 'reads a quoted number with a leading zero as decimal, not octal' do
      expect(tm.repair_every_setting('010')).to eq(10)
    end

    it 'turns a quoted decimal into that number' do
      expect(tm.repair_every_setting('2.5')).to eq(2.5)
    end

    it 'treats .inf as off, without a message' do
      expect(DRC).not_to receive(:message)

      expect(repair_every_from_yaml('repair_every: .inf')).to be_nil
    end

    it 'treats a blank or missing value as off, without a message' do
      expect(DRC).not_to receive(:message)

      expect(repair_every_from_yaml('repair_every:')).to be_nil
      expect(tm.repair_every_setting(false)).to be_nil
    end

    it 'treats a word as off and says so once' do
      expect(DRC).to receive(:message).with(/repair_every "three" is not a number/).once

      expect(repair_every_from_yaml('repair_every: three')).to be_nil
    end

    it 'treats an empty quoted value as off and says so' do
      expect(DRC).to receive(:message).with(/repair_every "" is not a number/).once

      expect(repair_every_from_yaml("repair_every: ''")).to be_nil
    end

    it 'treats true as off and says so' do
      expect(DRC).to receive(:message).with(/repair_every true is not a number/).once

      expect(repair_every_from_yaml('repair_every: true')).to be_nil
    end

    it 'treats .nan as off and says so' do
      expect(DRC).to receive(:message).with(/repair_every NaN is not a number/).once

      expect(repair_every_from_yaml('repair_every: .nan')).to be_nil
    end
  end

  # Favors are kept by favor check (favor.lic), not a copy of its logic here.
  describe '#check_favors' do
    def favor_manager(settings)
      tm = TrainingManager.allocate
      tm.instance_variable_set(:@settings, OpenStruct.new(settings))
      tm
    end

    before do
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRC).to receive(:bput)
    end

    it 'runs favor check when favor_goal is set, and sends nothing itself' do
      favor_manager(favor_goal: 50, favor_god: 'Kuniyo').check_favors

      expect(DRC).to have_received(:wait_for_script_to_complete).with('favor', ['check'])
      expect(DRC).not_to have_received(:bput)
    end

    # OSXLich-Doug on #8591: profiles/Samples/Bard/Karaleigh-setup.yaml sets
    # favor_goal: .inf, which to_i can't convert.
    it 'starts favor check once for an unlimited favor_goal (.inf, from the sample profile)' do
      goal = YAML.unsafe_load_file(File.expand_path('../profiles/Samples/Bard/Karaleigh-setup.yaml', __dir__))['favor_goal']

      favor_manager(favor_goal: goal, favor_god: 'Meraud').check_favors

      expect(DRC).to have_received(:wait_for_script_to_complete).with('favor', ['check']).once
    end

    it 'does not start favor with favor_goal: 0, which turns favors off' do
      favor_manager(favor_goal: 0, favor_god: 'Kuniyo').check_favors

      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end

    it 'does not start favor without a favor_goal' do
      favor_manager(favor_god: 'Kuniyo').check_favors

      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end
  end
end
