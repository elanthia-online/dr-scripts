# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

DRC.define_singleton_method(:collect) { |*_args| } unless DRC.respond_to?(:collect)
DRC.define_singleton_method(:forage?) { |*_args| } unless DRC.respond_to?(:forage?)
DRC.define_singleton_method(:retreat) { |*_args| } unless DRC.respond_to?(:retreat)

DRCI.define_singleton_method(:dispose_trash) { |*_args| } unless DRCI.respond_to?(:dispose_trash)

load_lic_class('outdoorsmanship.lic', 'Outdoorsmanship')

RSpec.describe Outdoorsmanship do
  before(:each) do
    reset_data

    allow(DRC).to receive(:collect)
    allow(DRC).to receive(:forage?)
    allow(DRC).to receive(:retreat)
    allow(DRC).to receive(:bput)
    allow(DRCI).to receive(:in_hands?).and_return(false)
    allow(DRCI).to receive(:dispose_trash)
    allow(DRCA).to receive(:crafting_magic_routine)
    allow(DRC).to receive(:message)
  end

  # Helper to build an Outdoorsmanship instance without calling initialize
  def build_outdoorsmanship(overrides = {})
    defaults = {
      settings: OpenStruct.new(crafting_training_spells: []),
      training_spells: [],
      skill_name: 'Outdoorsmanship',
      end_exp: 34,
      targetxp: 3,
      max_attempts: 3,
      forage_item: 'rock',
      train_method: 'collect',
      skip_magic: true,
      worn_trashcan: nil,
      worn_trashcan_verb: nil
    }
    described_class.allocate.tap do |o|
      defaults.merge(overrides).each do |key, value|
        o.instance_variable_set(:"@#{key}", value)
      end
    end
  end

  describe '#train_outdoorsmanship' do
    context 'when collecting' do
      let(:outdoorsmanship) { build_outdoorsmanship(train_method: 'collect') }

      before { Harness::DRSkill._set_xp('Outdoorsmanship', 0) }

      it 'terminates after max_attempts collect attempts when XP stays low' do
        expect(DRC).to receive(:collect).with('rock').exactly(3).times
        outdoorsmanship.train_outdoorsmanship
      end

      it 'stops collecting early when XP reaches the target' do
        call_count = 0
        allow(DRC).to receive(:collect) do
          call_count += 1
          Harness::DRSkill._set_xp('Outdoorsmanship', 34) if call_count == 2
        end
        outdoorsmanship.train_outdoorsmanship
        expect(call_count).to eq(2)
      end

      it 'passes forage_item directly to collect without local alias' do
        obj = build_outdoorsmanship(train_method: 'collect', forage_item: 'jadice flower')
        expect(DRC).to receive(:collect).with('jadice flower').exactly(3).times
        obj.train_outdoorsmanship
      end
    end

    context 'when foraging' do
      let(:outdoorsmanship) { build_outdoorsmanship(train_method: 'forage') }

      before { Harness::DRSkill._set_xp('Outdoorsmanship', 0) }

      it 'terminates after max_attempts forage attempts' do
        expect(DRC).to receive(:forage?).with('rock').exactly(3).times
        outdoorsmanship.train_outdoorsmanship
      end

      it 'disposes foraged items found in hands' do
        allow(DRCI).to receive(:in_hands?).with('rock').and_return(true)
        expect(DRCI).to receive(:dispose_trash).with('rock', nil, nil).exactly(3).times
        outdoorsmanship.train_outdoorsmanship
      end

      it 'skips disposal when item is not in hands' do
        allow(DRCI).to receive(:in_hands?).with('rock').and_return(false)
        expect(DRCI).not_to receive(:dispose_trash)
        outdoorsmanship.train_outdoorsmanship
      end
    end

    context 'combat retreat' do
      before { Harness::DRSkill._set_xp('Outdoorsmanship', 0) }

      it 'retreats before each forage attempt' do
        obj = build_outdoorsmanship(train_method: 'forage', max_attempts: 2)
        expect(DRC).to receive(:retreat).exactly(2).times.ordered
        allow(DRC).to receive(:forage?)
        obj.train_outdoorsmanship
      end

      it 'retreats before each collect attempt' do
        obj = build_outdoorsmanship(train_method: 'collect', max_attempts: 2)
        expect(DRC).to receive(:retreat).exactly(2).times.ordered
        allow(DRC).to receive(:collect)
        obj.train_outdoorsmanship
      end

      it 'retreats before crafting magic routine, not after' do
        obj = build_outdoorsmanship(train_method: 'collect', max_attempts: 1, skip_magic: false)
        call_order = []
        allow(DRC).to receive(:retreat) { call_order << :retreat }
        allow(DRCA).to receive(:crafting_magic_routine) { call_order << :magic }
        allow(DRC).to receive(:collect) { call_order << :collect }
        obj.train_outdoorsmanship
        expect(call_order).to eq([:retreat, :magic, :collect])
      end
    end

    context 'XP cap behavior' do
      it 'caps end_exp at MINDSTATE_CAP when start_exp + targetxp exceeds it' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 30)
        obj = build_outdoorsmanship(
          train_method: 'collect',
          targetxp: 10,
          end_exp: [30 + 10, Outdoorsmanship::MINDSTATE_CAP].min
        )
        expect(obj.instance_variable_get(:@end_exp)).to eq(34)
      end

      it 'stops when XP reaches end_exp even if attempts remain' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 32)
        obj = build_outdoorsmanship(train_method: 'collect', targetxp: 10, end_exp: 34)
        call_count = 0
        allow(DRC).to receive(:collect) do
          call_count += 1
          Harness::DRSkill._set_xp('Outdoorsmanship', 34)
        end
        obj.train_outdoorsmanship
        expect(call_count).to eq(1)
      end
    end

    context 'perception mode' do
      it 'checks Perception XP instead of Outdoorsmanship' do
        Harness::DRSkill._set_xp('Perception', 0)
        Harness::DRSkill._set_xp('Outdoorsmanship', 34) # would stop if checking wrong skill
        obj = build_outdoorsmanship(train_method: 'collect', skill_name: 'Perception', max_attempts: 2)
        expect(DRC).to receive(:collect).exactly(2).times
        obj.train_outdoorsmanship
      end
    end

    # The number argument is the mindstate goal, not an attempt count: 34
    # collects took Perception only from ~1 to ~21/34 (2026-12-31), and
    # `outdoorsmanship 34` stopped there with the skill unlocked.
    context 'without an attempts limit' do
      def collects_until(obj)
        count = 0
        allow(DRC).to receive(:collect) do
          count += 1
          yield count
        end
        obj.train_outdoorsmanship
        count
      end

      it 'trains to the goal however many attempts it takes' do
        Harness::DRSkill._set_xp('Perception', 0)
        obj = build_outdoorsmanship(skill_name: 'Perception', targetxp: 34, end_exp: 34, max_attempts: nil)

        count = collects_until(obj) { |n| Harness::DRSkill._set_xp('Perception', (n * 0.6).floor) }

        expect(count).to eq(57)
        expect(DRSkill.getxp('Perception')).to eq(34)
      end

      it 'stops after STALL_ATTEMPTS attempts in a row that teach nothing, and says why' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 5)
        obj = build_outdoorsmanship(targetxp: 34, end_exp: 34, max_attempts: nil)

        count = collects_until(obj) { |_n| nil }

        expect(count).to eq(Outdoorsmanship::STALL_ATTEMPTS)
        expect(DRC).to have_received(:message).with(/10 attempts in a row taught no Outdoorsmanship\. Stopping at 5\/34/)
      end

      it 'counts the stall again from the last attempt that taught' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 5)
        obj = build_outdoorsmanship(targetxp: 34, end_exp: 34, max_attempts: nil)

        count = collects_until(obj) { |n| Harness::DRSkill._set_xp('Outdoorsmanship', 6) if n == 9 }

        expect(count).to eq(9 + Outdoorsmanship::STALL_ATTEMPTS)
      end

      it 'does not count a drop and a climb back as learning' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 5)
        obj = build_outdoorsmanship(targetxp: 34, end_exp: 34, max_attempts: nil)

        count = collects_until(obj) { |n| Harness::DRSkill._set_xp('Outdoorsmanship', n.odd? ? 4 : 5) }

        expect(count).to eq(Outdoorsmanship::STALL_ATTEMPTS)
      end

      it 'never makes more than MAX_ATTEMPTS' do
        stub_const('Outdoorsmanship::MAX_ATTEMPTS', 5)
        Harness::DRSkill._set_xp('Outdoorsmanship', 0)
        obj = build_outdoorsmanship(targetxp: 34, end_exp: 34, max_attempts: nil)

        count = collects_until(obj) { |n| Harness::DRSkill._set_xp('Outdoorsmanship', n) }

        expect(count).to eq(5)
      end

      it 'still stops on a stall within an attempts limit' do
        Harness::DRSkill._set_xp('Outdoorsmanship', 5)
        obj = build_outdoorsmanship(targetxp: 34, end_exp: 34, max_attempts: 50)

        expect(collects_until(obj) { |_n| nil }).to eq(Outdoorsmanship::STALL_ATTEMPTS)
      end
    end

    context 'magic integration' do
      before { Harness::DRSkill._set_xp('Outdoorsmanship', 0) }

      it 'calls crafting_magic_routine each iteration when magic enabled' do
        obj = build_outdoorsmanship(train_method: 'collect', skip_magic: false, max_attempts: 3)
        expect(DRCA).to receive(:crafting_magic_routine).exactly(3).times
        obj.train_outdoorsmanship
      end

      it 'skips crafting_magic_routine when skip_magic is true' do
        obj = build_outdoorsmanship(train_method: 'collect', skip_magic: true, max_attempts: 3)
        expect(DRCA).not_to receive(:crafting_magic_routine)
        obj.train_outdoorsmanship
      end

      it 'calls magic_cleanup at the end when magic enabled' do
        obj = build_outdoorsmanship(
          train_method: 'collect',
          skip_magic: false,
          max_attempts: 1,
          training_spells: ['spell']
        )
        expect(DRC).to receive(:bput).with('release spell', anything, anything)
        expect(DRC).to receive(:bput).with('release mana', anything, anything)
        obj.train_outdoorsmanship
      end
    end
  end

  describe '#skill_to_track' do
    def tracker(settings)
      described_class.allocate.tap { |o| o.instance_variable_set(:@settings, OpenStruct.new(settings)) }
    end

    it 'counts Outdoorsmanship by default' do
      expect(tracker({}).skill_to_track(nil)).to eq('Outdoorsmanship')
    end

    it 'counts Perception when the perception argument is given' do
      expect(tracker({}).skill_to_track('perception')).to eq('Perception')
    end

    it 'counts Perception when outdoorsmanship_perception is set' do
      expect(tracker(outdoorsmanship_perception: true).skill_to_track(nil)).to eq('Perception')
    end

    it 'still counts Perception for the argument with the setting off' do
      expect(tracker(outdoorsmanship_perception: false).skill_to_track('perception')).to eq('Perception')
    end

    it 'counts Outdoorsmanship with the setting off and no argument' do
      expect(tracker(outdoorsmanship_perception: false).skill_to_track(nil)).to eq('Outdoorsmanship')
    end

    it 'counts Outdoorsmanship for the outdoorsmanship argument with the setting on' do
      expect(tracker(outdoorsmanship_perception: true).skill_to_track(nil, 'outdoorsmanship')).to eq('Outdoorsmanship')
    end

    it 'counts Perception when both arguments are given' do
      expect(tracker({}).skill_to_track('perception', 'outdoorsmanship')).to eq('Perception')
    end
  end

  # Runs an argument list through the model of lich-5's parser, the way a caller's
  # DRC.wait_for_script_to_complete('outdoorsmanship', args) reaches parse_args.
  describe 'ARG_DEFINITIONS' do
    def parsed(args)
      ArgParserModel.parse(described_class::ARG_DEFINITIONS, ArgParserModel.caller_vars(args).drop(1))
    end

    it 'takes outdoorsmanship as the argument, not as an item to collect' do
      args = parsed(['outdoorsmanship'])
      expect(args.outdoorsmanship).to eq('outdoorsmanship')
      expect(args.collect_item).to be_nil
    end

    it 'still takes another word as the item to collect' do
      args = parsed(['outdoorsmanship', 'blue flower'])
      expect(args.outdoorsmanship).to eq('outdoorsmanship')
      expect(args.collect_item).to eq('blue flower')
    end

    it "parses athletics' arguments as before" do
      args = parsed(['4', 'room=1234', 'rock', nil])
      expect([args.mindstates, args.room, args.collect_item, args.outdoorsmanship]).to eq(['4', 'room=1234', 'rock', nil])
    end
  end

  describe '#magic_cleanup' do
    it 'skips releasing when skip_magic is true' do
      obj = build_outdoorsmanship(skip_magic: true, training_spells: ['spell'])
      expect(DRC).not_to receive(:bput)
      obj.magic_cleanup
    end

    it 'skips releasing when training_spells is empty' do
      obj = build_outdoorsmanship(skip_magic: false, training_spells: [])
      expect(DRC).not_to receive(:bput)
      obj.magic_cleanup
    end

    it 'releases spell and mana when magic was used' do
      obj = build_outdoorsmanship(skip_magic: false, training_spells: ['spell'])
      expect(DRC).to receive(:bput).with('release spell', anything, anything)
      expect(DRC).to receive(:bput).with('release mana', anything, anything)
      obj.magic_cleanup
    end
  end

  describe '#validate_settings' do
    it 'does not exit when outdoors_room is nil' do
      obj = build_outdoorsmanship(outdoors_room: nil, forage_item: 'rock')
      expect { obj.validate_settings }.not_to raise_error
    end

    it 'exits with message when forage_item is nil' do
      obj = build_outdoorsmanship(outdoors_room: 1234, forage_item: nil)
      expect(DRC).to receive(:message).with(/forage_item/)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end

    it 'exits with message when targetxp is zero' do
      obj = build_outdoorsmanship(outdoors_room: 1234, forage_item: 'rock', targetxp: 0)
      expect(DRC).to receive(:message).with(/mindstate goal must be positive/)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end

    it 'exits with message when targetxp is negative' do
      obj = build_outdoorsmanship(outdoors_room: 1234, forage_item: 'rock', targetxp: -1)
      expect(DRC).to receive(:message).with(/mindstate goal must be positive/)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end

    it 'exits with message when attempts is zero' do
      obj = build_outdoorsmanship(outdoors_room: 1234, forage_item: 'rock', targetxp: 3, max_attempts: 0)
      expect(DRC).to receive(:message).with(/attempts must be positive/)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end

    it 'does not exit when all settings are valid' do
      obj = build_outdoorsmanship(outdoors_room: 1234, forage_item: 'rock', targetxp: 3)
      expect { obj.validate_settings }.not_to raise_error
    end
  end

  describe '#validate_settings -- already at cap' do
    it 'exits with message when skill XP already at end_exp' do
      Harness::DRSkill._set_xp('Outdoorsmanship', 34)
      obj = build_outdoorsmanship(end_exp: 34, outdoors_room: 1234, forage_item: 'rock')
      expect(DRC).to receive(:message).with(/already at/)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end

    it 'exits before walking or buffing' do
      Harness::DRSkill._set_xp('Outdoorsmanship', 34)
      obj = build_outdoorsmanship(end_exp: 34, outdoors_room: 1234, forage_item: 'rock')
      allow(DRC).to receive(:message)
      expect(DRCT).not_to receive(:walk_to)
      expect(DRC).not_to receive(:collect)
      expect { obj.validate_settings }.to raise_error(SystemExit)
    end
  end

  describe 'arguments' do
    let(:defs) { described_class::ARG_DEFINITIONS.first }

    it 'gives attempts= its own argument, ahead of collect_item' do
      names = defs.map { |d| d[:name] }

      expect(names.index('attempts')).to be < names.index('collect_item')
    end

    it 'takes attempts=N as attempts and a bare number as the mindstate goal' do
      attempts = defs.find { |d| d[:name] == 'attempts' }[:regex]
      mindstates = defs.find { |d| d[:name] == 'mindstates' }[:regex]

      expect(attempts).to match('attempts=4')
      expect(attempts).not_to match('4')
      expect(attempts).not_to match('rock')
      expect(mindstates).to match('34')
      expect(mindstates).not_to match('attempts=4')
    end
  end

  describe 'constants' do
    it 'defines MINDSTATE_CAP as 34' do
      expect(Outdoorsmanship::MINDSTATE_CAP).to eq(34)
    end

    it 'defines FORAGE_RANK_THRESHOLD as 20' do
      expect(Outdoorsmanship::FORAGE_RANK_THRESHOLD).to eq(20)
    end
  end

  # The whole suite shares one DRSkill double, and the global reset_data hook
  # runs before every example. Learning set through it must be cleared by
  # reset_data so it cannot reach the next example, in this file or any other.
  describe 'shared DRSkill double' do
    it 'reset_data clears learning set through DRSkill._set_xp' do
      Harness::DRSkill._set_xp('Outdoorsmanship', 20)
      expect(DRSkill.getxp('Outdoorsmanship')).to eq(20)

      reset_data

      expect(DRSkill.getxp('Outdoorsmanship')).to eq(0)
    end
  end
end
