# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'
require_relative 'support/hand_model'

load_lic_class('locksmithing.lic', 'Locksmithing')

# Locksmithing#pick_box sends `pick my <trainer>` and picks a branch from the
# line DRC.bput returns: close and relock, stop, or throw the trainer away.
# DRC.bput is replaced by a model of lich-5's DRC.bput: String patterns become
# case-insensitive regexes, the incoming lines are read in order, the first
# line matching any pattern wins, and bput returns the matched text (or ''
# when nothing matches).
#
# The reply patterns must match only the game's own line, not another
# player's speech, ESP or whisper that contains the same words.
RSpec.describe Locksmithing do
  let(:trainer) { 'locksmith box' }
  let(:locksmith) { Locksmithing.allocate }
  let(:bput_commands) { [] }
  let(:progress_line) { 'You are not making any progress on the lock.' }

  # Incoming lines for each `pick` command, one list per pick.
  let(:pick_replies) { [] }

  before do
    locksmith.instance_variable_set(:@worn_trashcan, 'bucket')
    locksmith.instance_variable_set(:@worn_trashcan_verb, 'put')
    locksmith.instance_variable_set(:@pick_once, false)
    @held = true
    allow(DRCI).to receive(:in_hands?) { @held }
    allow(DRCI).to receive(:dispose_trash)
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput) do |command, *patterns|
      bput_commands << command
      next 'You close' unless command.start_with?('pick ')

      raise "sent #{command.inspect} more than 5 times" if bput_commands.count(command) > 5

      lines = pick_replies.shift || []
      # The trainer is put down once the scripted picks run out.
      @held = false if pick_replies.empty?
      model_bput(lines, patterns)
    end
  end

  # lich-5 DRC.bput matching: Strings compile to /x/i, each line is tried
  # against every pattern in order, and the first match's text is returned.
  def model_bput(lines, patterns)
    regexes = patterns.flatten.map { |item| item.is_a?(Regexp) ? item : /#{item}/i }
    lines.each do |line|
      regexes.each do |regex|
        match = line.match(regex)
        return match.to_a.first if match
      end
    end
    ''
  end

  def pick(*replies)
    @held = true
    pick_replies.concat(replies)
    locksmith.pick_box(trainer)
  end

  def picks
    bput_commands.count("pick my #{trainer}")
  end

  def esp(text)
    %([General][Mallory] "#{text}")
  end

  def say(text)
    %(Mallory says, "#{text}")
  end

  def whisper(text)
    %(Mallory whispers, "#{text}")
  end

  def player_lines(text)
    [esp(text), say(text), whisper(text)]
  end

  # The text corpus has no trainer replies, so the game lines below put each
  # phrase at the start of the line and after narrative text without a quote
  # (the shape of the one corpus hit, "... With a faint *CLICK* it opens.").
  describe 'with the game lines' do
    it 'throws the trainer away when the lock looks weak' do
      pick(['The lock looks weak.'])
      expect(DRCI).to have_received(:dispose_trash).with(trainer, 'bucket', 'put')
      expect(picks).to eq(1)
    end

    it 'throws the trainer away when the weak-lock message follows other text' do
      pick(['With a faint *CLICK* the lock gives way.  The lock looks weak.'])
      expect(DRCI).to have_received(:dispose_trash).with(trainer, 'bucket', 'put')
    end

    it 'stops without throwing the trainer away when the lock feels warm' do
      pick(['The lock feels warm.'])
      expect(DRC).to have_received(:message).with('Charges Burned, moving on.')
      expect(DRCI).not_to have_received(:dispose_trash)
      expect(picks).to eq(1)
    end

    it 'closes and relocks the trainer when it opens, then picks again' do
      pick(['With a faint *CLICK* it opens.'], [progress_line])
      expect(bput_commands).to eq(["pick my #{trainer}", "close my #{trainer}", "lock my #{trainer}", "pick my #{trainer}"])
    end

    it 'stops after one opening with the once argument' do
      locksmith.instance_variable_set(:@pick_once, true)
      allow(DRC).to receive(:retreat).and_return(false)
      pick(['With a faint *CLICK* it opens.'], [progress_line])
      expect(picks).to eq(1)
      expect(locksmith.instance_variable_get(:@once_picked_twice_shy)).to be(true)
    end

    it "closes and relocks the trainer when it isn't locked" do
      pick(["The locksmith box isn't locked."])
      expect(bput_commands).to eq(["pick my #{trainer}", "close my #{trainer}", "lock my #{trainer}"])
    end

    it 'closes and relocks the trainer when told to close it' do
      pick(['Maybe you should close the locksmith box first.'])
      expect(bput_commands).to eq(["pick my #{trainer}", "close my #{trainer}", "lock my #{trainer}"])
    end

    it 'keeps picking while no progress is made' do
      pick([progress_line], [progress_line], [progress_line])
      expect(picks).to eq(3)
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it 'stops on a box that shares the noun' do
      pick(["It's not even locked, why bother?"])
      expect(DRC).to have_received(:message).with(/is not a valid option but shares a noun/)
      expect(picks).to eq(1)
    end

    it 'stops when the trainer is not held' do
      pick(["But you aren't holding that."])
      expect(DRC).to have_received(:message).with(/may not be specific enough/)
      expect(picks).to eq(1)
    end

    it 'exits without lockpicks' do
      expect { pick(['You need some type of tool to pick most locks.']) }.to raise_error(SystemExit)
    end

    it 'treats Pick what? as no branch and picks again' do
      pick(['Pick what?'], [progress_line])
      expect(picks).to eq(2)
    end
  end

  describe 'with player lines in the pick window' do
    phrases = ['The lock looks weak', 'The lock feels warm', 'With a faint *CLICK* it opens.', "isn't locked",
               'Maybe you should close', 'why bother', "But you aren't holding", 'You need some type of tool to pick',
               'Pick what']

    phrases.each do |phrase|
      it "ignores #{phrase.inspect} in ESP, speech and whispers" do
        # A matched lockpick-missing line would exit the script.
        player_lines(phrase).each { |line| expect { pick([line, progress_line]) }.not_to raise_error }
        expect(picks).to eq(3)
        expect(DRCI).not_to have_received(:dispose_trash)
        expect(DRC).not_to have_received(:message)
        expect(bput_commands.uniq).to eq(["pick my #{trainer}"])
      end
    end

    it 'still throws the trainer away on the game line after a player line' do
      pick([esp('The lock feels warm'), 'The lock looks weak.'])
      expect(DRCI).to have_received(:dispose_trash).with(trainer, 'bucket', 'put')
      expect(DRC).not_to have_received(:message)
    end
  end

  # ;locksmithing once (combat-trainer's Locksmithing) lowers the left-hand
  # item when both hands are full, picks a trainer, then lifts the item.
  describe '#pick_once' do
    before do
      $left_hand = 'target shield'
      $right_hand = 'broadsword'
      allow(DRCI).to receive(:lower_item?).with('target shield').and_return(true)
      allow(DRCI).to receive(:lift?).and_return(true)
      allow(locksmith).to receive(:exit)
    end

    # lich-5 DRCI.lift?(item = nil) returns false without sending anything
    # when no item is named, so the lift must name it.
    it 'lifts the lowered item by name' do
      allow(locksmith).to receive(:lock_box_trainers)

      locksmith.pick_once

      expect(DRCI).to have_received(:lift?).with('target shield')
    end

    it 'lowers and lifts nothing when a hand is free' do
      $right_hand = nil
      allow(locksmith).to receive(:lock_box_trainers)

      locksmith.pick_once

      expect(DRCI).not_to have_received(:lower_item?)
      expect(DRCI).not_to have_received(:lift?)
    end

    # combat-trainer runs locksmithing as its child (CTChildScript.run), so a
    # ;kill of combat-trainer stops it wherever it is. Lich kills the
    # script's threads with Thread#kill (nothing after the blocked call runs),
    # then runs its before_dying blocks (lich-5 script.rb
    # __run_kill_cleanup), which must lift the item.
    context 'when killed while picking' do
      def kill_while_picking
        reached = Queue.new
        allow(locksmith).to receive(:lock_box_trainers) do
          reached << true
          sleep
        end
        worker = Thread.new { locksmith.pick_once }
        reached.pop
        worker.kill
        worker.join
      end

      it 'leaves the lowered item for before_dying' do
        kill_while_picking

        expect(DRCI).to have_received(:lower_item?).with('target shield')
        expect(DRCI).not_to have_received(:lift?)
      end

      it 'lifts the lowered item from before_dying' do
        kill_while_picking

        locksmith.put_back_after_stop

        expect(DRCI).to have_received(:lift?).with('target shield')
      end
    end

    it 'lifts nothing more from before_dying once the pick has lifted the item' do
      allow(locksmith).to receive(:lock_box_trainers)
      locksmith.pick_once

      locksmith.put_back_after_stop

      expect(DRCI).to have_received(:lift?).once
    end
  end

  # The real pick loop under a model of the hands (spec/support/hand_model.rb):
  # GET, REMOVE and LIFT fail when both hands are full. A stop partway through
  # comes while the trainer box is in the hand the LOWER freed, so
  # before_dying (put_back_after_stop) must put the box away before the LIFT
  # can work.
  describe 'a stop partway through ;locksmithing once' do
    include HandModel

    before do
      model_hands(left: 'target shield', right: 'broadsword')
      allow(locksmith).to receive(:get_settings)
        .and_return(OpenStruct.new(training_box_list: [trainer]))
      locksmith.instance_variable_set(:@box_list, [trainer])
      locksmith.instance_variable_set(:@consumable_container, 'backpack')
      locksmith.instance_variable_set(:@worn_lockbox, false)
      locksmith.instance_variable_set(:@pick_once, true)
      allow(DRC).to receive(:retreat).and_return(false)
      # pick_once's own last step; the stops below come before it.
      allow(locksmith).to receive(:exit).and_raise('pick_once ran to the end')
    end

    def kill_mid_pick
      reached = Queue.new
      allow(DRC).to receive(:bput).with("pick my #{trainer}", any_args) do
        reached << true
        sleep
      end
      worker = Thread.new { locksmith.pick_once }
      reached.pop
      worker.kill
      worker.join
    end

    it 'puts the box away, then lifts the item, after a kill mid-pick' do
      kill_mid_pick
      expect(hands).to eq([trainer, 'broadsword'])

      locksmith.put_back_after_stop

      expect(DRCI).to have_received(:put_away_item?).with(trainer, 'backpack')
      expect(hands).to eq(['target shield', 'broadsword'])
      expect(DRC).not_to have_received(:message)
    end

    it 'wears a worn daily trainer again before lifting the item' do
      locksmith.instance_variable_set(:@worn_lockbox, true)
      kill_mid_pick
      expect(DRCI).to have_received(:remove_item?).with("first #{trainer}")

      locksmith.put_back_after_stop

      expect(DRCI).to have_received(:wear_item?).with(trainer)
      expect(hands).to eq(['target shield', 'broadsword'])
    end

    it 'puts the box away, then lifts the item, after the no-lockpicks exit' do
      allow(DRC).to receive(:bput).with("pick my #{trainer}", any_args)
                                  .and_return('You need some type of tool to pick')
      allow(locksmith).to receive(:exit).and_call_original

      expect { locksmith.pick_once }.to raise_error(SystemExit)
      expect(hands).to eq([trainer, 'broadsword'])
      locksmith.put_back_after_stop

      expect(hands).to eq(['target shield', 'broadsword'])
    end

    it 'says the item is still on the ground when the box cannot be put away' do
      kill_mid_pick
      allow(DRCI).to receive(:put_away_item?).and_return(false)

      locksmith.put_back_after_stop

      expect(hands).to eq([trainer, 'broadsword'])
      expect(DRC).to have_received(:message).with(/could not lift your target shield, it is still on the ground/)
    end

    it 'reports nothing when a kill came before the LOWER landed' do
      reached = Queue.new
      allow(DRCI).to receive(:lower_item?) do
        reached << true
        sleep
      end
      worker = Thread.new { locksmith.pick_once }
      reached.pop
      worker.kill
      worker.join

      locksmith.put_back_after_stop

      expect(hands).to eq(['target shield', 'broadsword'])
      expect(DRC).not_to have_received(:message)
    end

    it 'puts away nothing a finished pick already put away' do
      allow(DRC).to receive(:bput).with("pick my #{trainer}", any_args).and_return('With a faint *CLICK* it opens.')

      expect { locksmith.pick_once }.to raise_error('pick_once ran to the end')
      locksmith.put_back_after_stop

      expect(DRCI).to have_received(:put_away_item?).once
      expect(DRCI).to have_received(:lift?).once
      expect(hands).to eq(['target shield', 'broadsword'])
    end
  end

  describe '#initialize' do
    it 'registers before_dying to put back what a stop left' do
      hooks = []
      allow(locksmith).to receive(:before_dying) { |&hook| hooks << hook }
      allow(locksmith).to receive(:put_back_after_stop)
      allow(locksmith).to receive(:get_settings).and_return(OpenStruct.new(burgle_settings: {}))
      allow(EquipmentManager).to receive(:new).and_return(double('equipment manager'))

      locksmith.send(:initialize)
      hooks.each(&:call)

      expect(locksmith).to have_received(:put_back_after_stop)
    end
  end
end
