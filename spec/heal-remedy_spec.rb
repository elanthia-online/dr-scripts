# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'
require_relative 'support/hand_model'

HealRemedyMethods = load_lic_methods(
  'heal-remedy.lic',
  'wounds',
  'remedy_apply_wounds',
  'remedy_apply_scars',
  'remedy_apply_general_scar',
  'herb_apply_wounds',
  'herb_apply_scars',
  'drink_remedy?',
  'eat_remedy?',
  'inhale_remedy?',
  'put_held_remedy_away',
  'pick_up_lowered_item',
  'with_held_remedy',
  'rub_remedy?'
)

RSpec.describe 'heal-remedy.lic' do
  let(:test_class) do
    Class.new do
      include HealRemedyMethods

      attr_accessor :settings, :override_mode, :wounds_applied, :remedy_container,
                    :drink_remedy_success_patterns, :drink_remedy_eat_patterns,
                    :remedy_inhale_patterns, :remedy_failure_patterns,
                    :eat_remedy_success_patterns, :eat_remedy_drink_patterns

      def initialize
        @settings = OpenStruct.new(herbs: true, remedy_container: 'apron')
        @remedy_container = 'apron'
        @override_mode = false
        @wounds_applied = false
        @drink_remedy_success_patterns = [/You drink/, /You take a drink/]
        @remedy_inhale_patterns = [/^You'd be better off trying to inhale/]
        @drink_remedy_eat_patterns = [/can't drink/]
        @remedy_failure_patterns = [/Drink what?/, /you referring to?/]
        @eat_remedy_success_patterns = [/You eat/]
        @eat_remedy_drink_patterns = [/^You'd be better off trying to drink/, /you should try drinking that?/]
      end

      def pause(_seconds = 0); end
    end
  end

  let(:runner) { test_class.new }
  let(:wound_struct) { Struct.new(:body_part) }

  before do
    $debug_mode_hr = false
    $heal_level = 0
    $quick_mode = true
    $nohands_mode = false
    $remedies = {
      'remedies' => {
        'external' => {
          'limbs' => ['jadice salve', 'yelith potion']
        },
        'scars'    => {
          'limbs'   => ['blocil ointment', 'nuloe draught'],
          'general' => ['dioica ointment', 'belradi draught']
        }
      }
    }

    allow(DRCH).to receive(:check_health).and_return(
      'wounds' => { 1 => [wound_struct.new('Right Arm')] }
    )
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput).and_return('You')
    allow(DRCI).to receive(:get_item?).and_return(true)
    allow(DRCI).to receive(:put_away_item?).and_return(true)
  end

  after do
    $debug_mode_hr = nil
    $heal_level = nil
    $quick_mode = nil
    $nohands_mode = nil
    $remedies = nil
  end

  describe '#wounds routing with override' do
    context 'when herbs is true and override_mode is true' do
      it 'routes to remedy_apply_wounds and remedy_apply_scars instead of herb functions' do
        runner.override_mode = true
        expect(runner).to receive(:remedy_apply_wounds).with('limbs').and_call_original
        expect(runner).to receive(:remedy_apply_scars).with('limbs').and_call_original
        expect(runner).not_to receive(:herb_apply_wounds)
        expect(runner).not_to receive(:herb_apply_scars)

        runner.wounds
      end
    end

    context 'when herbs is true and override_mode is false' do
      it 'routes to herb_apply_wounds and herb_apply_scars' do
        runner.override_mode = false
        expect(runner).to receive(:herb_apply_wounds).with('limbs')
        expect(runner).not_to receive(:remedy_apply_wounds)

        runner.wounds
      end
    end

    context 'when herbs is false regardless of override_mode' do
      it 'routes to remedy_apply_wounds' do
        runner.settings.herbs = false
        runner.override_mode = false
        expect(runner).to receive(:remedy_apply_wounds).with('limbs').and_call_original
        expect(runner).not_to receive(:herb_apply_wounds)

        runner.wounds
      end
    end
  end

  describe '#remedy_apply_wounds' do
    context 'when $nohands_mode is false' do
      it 'gets rubbable remedies into hand and drinks potions from container' do
        $nohands_mode = false
        expect(DRCI).to receive(:get_item?).with('jadice salve', 'apron').and_return(true)
        expect(DRC).to receive(:bput).with('rub my jadice salve', 'You')
        expect(DRCI).to receive(:put_away_item?).with('jadice salve', 'apron')

        expect(runner).to receive(:drink_remedy?).with('yelith potion').and_return(true)
        expect(DRCI).not_to receive(:get_item?).with('yelith potion', any_args)

        runner.remedy_apply_wounds('limbs')
      end
    end

    context 'when $nohands_mode is true' do
      it 'skips salves that require hands and drinks potions without getting them' do
        $nohands_mode = true
        expect(DRCI).not_to receive(:get_item?).with('jadice salve', any_args)
        expect(runner).to receive(:drink_remedy?).with('yelith potion').and_return(true)

        runner.remedy_apply_wounds('limbs')
      end
    end

    context 'when an elixir is configured for wounds' do
      it 'eats the elixir directly without getting it into hand' do
        $remedies['remedies']['external']['limbs'] = ['hulij elixir']
        expect(runner).to receive(:eat_remedy?).with('hulij elixir').and_return(true)
        expect(DRCI).not_to receive(:get_item?).with('hulij elixir', any_args)

        runner.remedy_apply_wounds('limbs')
      end
    end
  end

  describe '#remedy_apply_scars' do
    context 'when $nohands_mode is true' do
      it 'skips scar ointments that require hands and drinks draughts' do
        $nohands_mode = true
        expect(DRCI).not_to receive(:get_item?).with('blocil ointment', any_args)
        expect(runner).to receive(:drink_remedy?).with('nuloe draught').and_return(true)

        runner.remedy_apply_scars('limbs')
      end
    end

    context 'when an elixir is configured for scars' do
      it 'eats the elixir directly without getting it into hand' do
        $remedies['remedies']['scars']['limbs'] = ['hulij elixir']
        expect(runner).to receive(:eat_remedy?).with('hulij elixir').and_return(true)
        expect(DRCI).not_to receive(:get_item?).with('hulij elixir', any_args)

        runner.remedy_apply_scars('limbs')
      end
    end

    context 'when the area-specific scar remedy is missing' do
      it 'falls back to the general scar remedies' do
        $nohands_mode = true
        $remedies['remedies']['scars']['limbs'] = ['nuloe draught']
        allow(DRC).to receive(:bput).with('drink my nuloe draught', any_args).and_return('Drink what?')
        expect(DRC).to receive(:bput).with('drink my belradi draught', any_args).and_return('You drink')

        runner.remedy_apply_scars('limbs')

        expect(runner.wounds_applied).to be(true)
      end
    end
  end

  # combat-trainer runs heal-remedy as its child (CTChildScript.run), so a
  # ;kill of combat-trainer stops heal-remedy wherever it is. Lich kills the
  # script's threads with Thread#kill (nothing after the blocked call runs),
  # then runs its before_dying blocks (lich-5 script.rb __run_kill_cleanup).
  # An item inhale_remedy? lowered to free a hand must be picked up from
  # there, or it stays on the floor. The hands follow the game
  # (spec/support/hand_model.rb): a GET fails when both are full, and the kill
  # comes while the remedy is in the hand the LOWER freed, so the remedy must
  # be put away first.
  describe 'a kill partway through #inhale_remedy?' do
    include HandModel

    before { model_hands(left: 'target shield', right: 'broadsword') }

    # The real column-0 `before_dying do ... end` block from heal-remedy.lic,
    # evaluated on the runner with before_dying stubbed to capture it.
    let(:teardown) do
      path = lic_path('heal-remedy.lic')
      lines = File.readlines(path)
      start_idx = lines.index { |l| l =~ /^before_dying\s+do\s*$/ }
      raise "Could not find top-level 'before_dying do' in heal-remedy.lic" unless start_idx

      end_idx = start_idx + 1 + lines[(start_idx + 1)..].index { |l| l =~ /^end\s*$/ }
      captured = nil
      runner.define_singleton_method(:before_dying) { |&block| captured = block }
      runner.instance_eval(lines[start_idx..end_idx].join, path, start_idx + 1)
      captured
    end

    def kill_while_inhaling
      reached = Queue.new
      allow(DRC).to receive(:bput).with('inhale my jadice salve', any_args) do
        reached << true
        sleep
      end
      worker = Thread.new { runner.inhale_remedy?('jadice salve') }
      reached.pop
      worker.kill
      worker.join
    end

    it 'leaves the lowered item for before_dying' do
      kill_while_inhaling

      expect(DRCI).to have_received(:lower_item?).with('target shield')
      expect(DRCI).not_to have_received(:get_item?).with('target shield')
    end

    it 'puts the remedy away, then picks the lowered item back up, from before_dying' do
      kill_while_inhaling
      expect(hands).to eq(['jadice salve', 'broadsword'])

      teardown.call

      expect(DRCI).to have_received(:put_away_item?).with('jadice salve', 'apron')
      expect(hands).to eq(['target shield', 'broadsword'])
      expect(DRC).not_to have_received(:message)
    end

    it 'says the item is still on the ground when the remedy cannot be put away' do
      kill_while_inhaling
      allow(DRCI).to receive(:put_away_item?).and_return(false)

      teardown.call

      expect(hands).to eq(['jadice salve', 'broadsword'])
      expect(DRC).to have_received(:message).with(/could not pick up your target shield, it is still on the ground/)
    end

    it 'puts away nothing when the kill came before the remedy was in hand' do
      reached = Queue.new
      allow(DRCI).to receive(:get_item?).with('jadice salve', 'apron') do
        reached << true
        sleep
      end
      worker = Thread.new { runner.inhale_remedy?('jadice salve') }
      reached.pop
      worker.kill
      worker.join

      teardown.call

      expect(DRCI).not_to have_received(:put_away_item?)
      expect(hands).to eq(['target shield', 'broadsword'])
    end

    it 'reports nothing when the kill came before the LOWER landed' do
      reached = Queue.new
      allow(DRCI).to receive(:lower_item?) do
        reached << true
        sleep
      end
      worker = Thread.new { runner.inhale_remedy?('jadice salve') }
      reached.pop
      worker.kill
      worker.join

      teardown.call

      expect(hands).to eq(['target shield', 'broadsword'])
      expect(DRC).not_to have_received(:message)
    end

    it 'puts away and picks up nothing a finished inhale already did' do
      allow(DRC).to receive(:bput).and_return('You inhale')
      runner.inhale_remedy?('jadice salve')

      teardown.call

      expect(DRCI).to have_received(:put_away_item?).once
      expect(DRCI).to have_received(:get_item?).with('target shield').once
      expect(hands).to eq(['target shield', 'broadsword'])
    end
  end

  # The same kill can land while a salve is in hand for a rub: every
  # GET -> rub -> put-away path records the remedy, so before_dying puts it
  # back (combat-trainer's ;kill stops heal-remedy as its child).
  describe 'a kill partway through a rub' do
    include HandModel

    before { model_hands(left: nil, right: 'broadsword') }

    let(:teardown) do
      path = lic_path('heal-remedy.lic')
      lines = File.readlines(path)
      start_idx = lines.index { |l| l =~ /^before_dying\s+do\s*$/ }
      end_idx = start_idx + 1 + lines[(start_idx + 1)..].index { |l| l =~ /^end\s*$/ }
      captured = nil
      runner.define_singleton_method(:before_dying) { |&block| captured = block }
      runner.instance_eval(lines[start_idx..end_idx].join, path, start_idx + 1)
      captured
    end

    # Runs +call+ on a thread, kills it while it rubs +remedy+, then runs before_dying.
    def kill_while_rubbing(remedy, &call)
      reached = Queue.new
      allow(DRC).to receive(:bput).with("rub my #{remedy}", any_args) do
        reached << true
        sleep
      end
      worker = Thread.new { call.call }
      reached.pop
      worker.kill
      worker.join
      teardown.call
    end

    {
      'remedy_apply_wounds'       => ['limbs', 'jadice salve'],
      'remedy_apply_scars'        => ['limbs', 'blocil ointment'],
      'remedy_apply_general_scar' => ['general', 'dioica ointment'],
      'herb_apply_wounds'         => ['limbs', 'jadice salve']
    }.each do |method, (body_part, remedy)|
      it "puts the #{remedy} back from before_dying when #{method} is killed mid-rub" do
        kill_while_rubbing(remedy) { runner.public_send(method, body_part) }

        expect(DRCI).to have_received(:put_away_item?).with(remedy, 'apron')
        expect(hands).to eq([nil, 'broadsword'])
      end
    end

    it 'puts away nothing from before_dying after a rub that finished' do
      runner.remedy_apply_wounds('limbs')
      expect(DRCI).to have_received(:put_away_item?).with('jadice salve', 'apron').once

      teardown.call

      expect(DRCI).to have_received(:put_away_item?).with('jadice salve', 'apron').once
    end

    it 'does not rub or record anything when the GET fails' do
      allow(DRCI).to receive(:get_item?).and_return(false)

      expect(runner.rub_remedy?('jadice salve', 'You')).to be(false)

      expect(DRC).not_to have_received(:bput).with('rub my jadice salve', any_args)
      expect(runner.instance_variable_get(:@held_remedy)).to be_nil
    end
  end

  describe 'when no remedy could be used' do
    it 'leaves wounds_applied false so the scar pass is skipped' do
      $nohands_mode = true
      allow(DRC).to receive(:bput).with('drink my yelith potion', any_args).and_return('Drink what?')

      runner.remedy_apply_wounds('limbs')

      expect(runner.wounds_applied).to be(false)
    end
  end
end
