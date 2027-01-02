# frozen_string_literal: true

require 'fileutils'
require 'ostruct'
require 'tmpdir'
require 'yaml'
require_relative 'support/hunt_loop_harness'

# The contract between hunting-buddy and combat-trainer, driven from both
# sides with the real code: HuntingBuddy#hunt against a real CombatTrainer.
#
# What hunting-buddy relies on (hunting-buddy.lic hunt, over_box_limit? and
# stop_hunting; CONTRACT.md "$COMBAT_TRAINER global"):
# - start_script('combat-trainer', plan.args) hands the hunt's args to
#   CombatTrainer's parse_args and get_settings;
# - $COMBAT_TRAINER is nil from the top of the script's run, before its plugins
#   load, then the new run's CombatTrainer from the moment its #initialize
#   starts; its #running
#   is false while it is built and turns true once it is built, so
#   hunting-buddy's start wait does not end early;
# - $COMBAT_TRAINER.get_process('loot').at_box_limit? says when a boxes hunt
#   has enough boxes; over_box_limit? is falsy, not an error, while the handle
#   is nil or has no loot process yet;
# - a $COMBAT_TRAINER.stop sent while CombatTrainer is being built is kept,
#   with its emergency, and the clean-up starts before the first tick;
# - $COMBAT_TRAINER.stop walks CombatTrainer through its cleanup steps, after
#   which #running turns false and the script ends;
# - #running is false once the script has ended, however it ended (cleanup
#   done, a combat_tick plugin's :break, an error, a ;kill), so the final
#   wait of #hunt returns;
# - Script.running?('combat-trainer') turns false when the script ends;
#   hunting-buddy checks it every tick and ends the hunt, and every hunt
#   after it, with :combat_trainer_stopped once it does;
# - after $COMBAT_TRAINER.stop, CombatTrainer's kill step is capped at 120 s
#   and its cleanup follows, inside hunting-buddy's 180 s bound on its final
#   wait (which tells it to stop once a second, then stops the script itself);
# - CombatTrainer's SafetyProcess ends the hunt through
#   $HUNTING_BUDDY.stop_hunting, naming its cause (:ct_vanish, :ct_stunned,
#   :ct_concentration, :bleeding) when stop_hunting takes one and calling it
#   bare when it does not (an older hunting-buddy), and keeps that cause in
#   $COMBAT_TRAINER.last_stop_reason;
# - $COMBAT_TRAINER.hidden_after_vanish?, read after the script has ended,
#   says a safety Vanish left the character unseen, and hunting-buddy then
#   leaves its after-hunt retreat out;
# - a combat-trainer already running as a hunt starts (Lich would refuse a
#   second start) is stopped through $COMBAT_TRAINER.stop and the same
#   bounded wait, and a fresh one is started with the hunt's args.
#
# Later layers that change this contract extend this file fail-first.
#
# The model of the two scripts:
# - CombatTrainer is built by its real #initialize: set_args with the
#   harness's parse_args in lich-5 ArgParser mode, profiles/base.yaml as
#   get_settings returns it, the real #setup and #make_processes. LootProcess
#   and SafetyProcess are the real classes, built from those settings.
#   GameState is a real GameState with only its cleanup step set (its
#   constructor needs a whole character's settings), and the other processes
#   are doubles; one of them finishes each cleanup step in one tick, as the
#   real processes do once no creature is left.
# - Lich runs combat-trainer on its own thread. Here the script is a Fiber:
#   start_script('combat-trainer', args) creates it (and, as Lich does,
#   refuses with nil while the script is already running, and for one step
#   after it ends, while lich-5 still has it on its stopping list with its
#   cleanup unfinished), and each hunting-buddy
#   pause (one fake second) runs it until its next `pause @loop_tick`. On its
#   first run it runs combat-trainer.lic's real entry point (run_lic_entry:
#   the before_dying registration, the plugin glob, `$COMBAT_TRAINER =
#   CombatTrainer.new` and `$COMBAT_TRAINER.start_combat`). So the handle is
#   nil for the first second after start_script (4-12 s in game). When the
#   entry returns or raises, the script runs its before_dying blocks, which
#   send game commands, and ends one step later, so
#   Script.running?('combat-trainer') is true from start_script until one
#   step after start_combat returns or raises. An error the entry raises ends
#   the script, as it does under Lich, and is kept in combat_trainer_errors;
#   an example that does not expect one fails in the after hook. Each
#   before_dying block runs in its own guard, as under lich-5: an error ends
#   that block and is kept in combat_trainer_errors too. A ;kill
#   (kill_combat_trainer_script) runs the before_dying blocks and ends the
#   script without resuming it.
# - LootProcess#execute is stubbed: looting is LootProcess's own spec's
#   business, and with no creatures it would only read the room. It does one
#   thing: stows, through the real LootProcess#stow_loot, each item an example
#   has put in loot_on_the_ground, so an example can make CombatTrainer's box
#   count move partway through a hunt.

load_lic_class('hunting-buddy.lic', 'HuntingBuddy')
load_lic_module('combat-trainer.lic', 'CTGameLine')
load_lic_module('combat-trainer.lic', 'CTTargets')
load_lic_module('combat-trainer.lic', 'CTItemNames')
load_lic_module('combat-trainer.lic', 'CTHands')
load_lic_class('combat-trainer.lic', 'LootProcess')
load_lic_class('combat-trainer.lic', 'GameState')
load_lic_class('combat-trainer.lic', 'SafetyProcess')
load_lic_class('combat-trainer.lic', 'SetupProcess')
load_lic_class('combat-trainer.lic', 'SpellProcess')
load_lic_class('combat-trainer.lic', 'PetProcess')
load_lic_class('combat-trainer.lic', 'AbilityProcess')
load_lic_class('combat-trainer.lic', 'TrainerProcess')
load_lic_class('combat-trainer.lic', 'AttackProcess')
load_lic_class('combat-trainer.lic', 'CombatTrainer')

RSpec.describe 'hunting-buddy <-> CombatTrainer contract' do
  include HuntLoopHarness

  let(:buddy) { HuntingBuddy.allocate }
  # Every CombatTrainer combat-trainer's entry point built, oldest first.
  let(:trainers) { [] }
  # The settings each CombatTrainer handed to GameState.new, oldest first.
  let(:trainer_settings) { [] }
  # The cleanup steps CombatTrainer's processes worked through, in order.
  let(:cleanup_steps) { [] }
  # What CombatTrainer#running said at each of those cleanup steps.
  let(:running_during_cleanup) { [] }
  # Items CombatTrainer's LootProcess stows on its next run, oldest first.
  let(:loot_on_the_ground) { [] }
  # What each CombatTrainer's set_args asked get_settings for, oldest first.
  let(:get_settings_requests) { [] }
  # Errors combat-trainer's entry point or one of its before_dying blocks
  # raised, oldest first.
  let(:combat_trainer_errors) { [] }
  # Each DRC.retreat: whether CombatTrainer was still running and whether the
  # combat-trainer script was still running at that moment.
  let(:retreats) { [] }

  # profiles/base.yaml with base-empty.yaml's empty_values filling the keys
  # base.yaml leaves nil, as an OpenStruct: lich-5 SettingsTransformer's
  # apply_defaults step only (lib/common/settings_transformer.rb:26-55). The
  # other steps (enrich_spells, compose_lists, the uservars fallback, hometown
  # lookups, denylists, legacy migrations) are left out; none of the keys
  # these examples read depends on them.
  def base_settings(**overrides)
    root = File.expand_path('..', __dir__)
    settings = OpenStruct.new(YAML.unsafe_load_file(File.join(root, 'profiles/base.yaml')))
    YAML.unsafe_load_file(File.join(root, 'profiles/base-empty.yaml'))['empty_values'].each do |name, value|
      settings[name] = value if settings[name].nil?
    end
    overrides.each { |name, value| settings[name] = value }
    settings
  end

  # data/base-<name>.yaml as lich-5's get_data returns it: an OpenStruct.
  def base_data(name)
    OpenStruct.new(YAML.unsafe_load_file(File.expand_path("../data/base-#{name}.yaml", __dir__)))
  end

  # What start_script('combat-trainer', args) does in Lich: lich-5 joins the
  # args with spaces and Script splits them back into `variable`
  # (lich-5 v5.25.1: start_script in lib/global_defs.rb, Script#initialize in
  # lib/common/script.rb), then runs the
  # script on its own thread, here a Fiber (see the top of this file).
  def start_combat_trainer_script(args)
    record_combat_trainers
    script_vars = ArgParserModel.script_vars(args.join(' '))
    @combat_trainer_script_killed = false
    at_exit_blocks = @combat_trainer_at_exit_blocks = []
    @combat_trainer_script = Fiber.new do
      $parse_args_model = true
      $script_vars = script_vars
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      begin
        # The code after the last class in combat-trainer.lic, GameState: the
        # before_dying block, the plugin glob and the entry point.
        run_lic_entry('combat-trainer.lic', 'GameState')
      rescue StandardError => e
        combat_trainer_errors << e
      end
      run_combat_trainer_at_exit_blocks
      Fiber.yield
    end
  end

  # Records every CombatTrainer the entry point builds, and what its set_args
  # asked get_settings for (recorded as each is built: before_dying asks
  # get_settings again for a run that died before set_args), and makes
  # its `pause @loop_tick` hand the step back to hunting-buddy.
  def record_combat_trainers
    return if @recording_combat_trainers

    @recording_combat_trainers = true
    allow(CombatTrainer).to receive(:new).and_wrap_original do |original, *args|
      original.call(*args).tap do |trainer|
        trainers << trainer
        get_settings_requests << $settings_called_with
        allow(trainer).to receive(:pause) { Fiber.yield }
      end
    end
  end

  # Script.running?('combat-trainer'): from start_script until one step after
  # the entry point returns or raises, or until a ;kill.
  def combat_trainer_script_running?
    return false if @combat_trainer_script_killed

    @combat_trainer_script&.alive? || false
  end

  # What `;kill combat-trainer` does under Lich (lich-5 Script#kill): it tells
  # the script's thread to die, runs the script's before_dying blocks without
  # waiting for that thread, and the script has ended. Modelled at its worst
  # for CombatTrainer: the script (the Fiber, paused in `pause @loop_tick`) is
  # never resumed, so nothing in start_combat runs again, ensure included.
  def kill_combat_trainer_script
    run_combat_trainer_at_exit_blocks
    @combat_trainer_script_killed = true
    @combat_trainer_script_stopping = true
  end

  # Runs the script's before_dying blocks as lich-5 does at the end of a
  # script: each in its own guard (lich-5 v5.25.1 lib/common/script.rb:
  # Script#__run_kill_cleanup runs @at_exit_procs through
  # Script#__run_cleanup_callback), so an error ends that block,
  # is reported (kept here in combat_trainer_errors) and the next block runs.
  def run_combat_trainer_at_exit_blocks
    @combat_trainer_at_exit_blocks.each do |block|
      block.call
    rescue StandardError => e
      combat_trainer_errors << e
    end
  end

  # Runs the combat-trainer script until its next pause. A script that has
  # ended stays on Lich's stopping list until the next step: lich-5
  # Script#__complete_stop takes it off the running list (Script.running?
  # turns false) before it joins the script's threads and finalizes, and
  # Script.start refuses the name until then (Script.__active_named_script
  # also checks the stopping list). Modelled at its worst, one whole step.
  def run_combat_trainer_script
    unless combat_trainer_script_running?
      @combat_trainer_script_stopping = false
      return
    end

    @combat_trainer_script.resume
    @combat_trainer_script_stopping = true unless combat_trainer_script_running?
  end

  # What lich-5 Script.start checks before it starts combat-trainer: a copy
  # on the running list, or one still on the stopping list.
  def combat_trainer_start_refused?
    combat_trainer_script_running? || @combat_trainer_script_stopping || false
  end

  # Ends the hunt on its first tick (the plugin :break) and records, for that
  # tick, the fake time, whether $COMBAT_TRAINER was the newest CombatTrainer
  # and what its #running said.
  def record_first_tick(clock)
    seen = {}
    plugin = Object.new
    trainers_built = trainers
    plugin.define_singleton_method(:hunt_tick) do |_buddy, counter:|
      if counter.zero?
        seen[:at] = clock.elapsed
        seen[:newest_trainer] = !trainers_built.empty? && $COMBAT_TRAINER.equal?(trainers_built.last)
        seen[:running] = $COMBAT_TRAINER.running
      end
      :break
    end
    HuntingBuddy.register_plugin(plugin)
    seen
  end

  before do
    # Lich's nil answers (HuntLoopHarness#stub_lich_nil): :downcase and :[]
    # for LootProcess#initialize, which downcases base.yaml's blank
    # thanatology ritual_type and reads settings.bonebug['make'] (base.yaml
    # has no bonebug). hunt reads the handle with &. while it is still nil.
    stub_lich_nil(:downcase, :[])

    # hunting-buddy side, as in hunting_buddy_spec's #hunt examples.
    buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
    buddy.instance_variable_set(:@stop_on_familiar_drag, false)
    allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:verify_script).and_return(true)
    allow(DRC).to receive(:retreat) do
      retreats << { running: $COMBAT_TRAINER&.running, script_running: combat_trainer_script_running? }
    end
    allow(DRStats).to receive_messages(health: 100, concentration: 100)
    allow(buddy).to receive_messages(fput: nil, encumbered?: false)
    # lich-5 Script.start answers nil, starting nothing, while a script of
    # that name is running or still stopping ("combat-trainer is already
    # running").
    allow(buddy).to receive(:start_script) { |_name, args| start_combat_trainer_script(args) unless combat_trainer_start_refused? }
    allow(Script).to receive(:running?).and_return(false)
    allow(Script).to receive(:running?).with('combat-trainer') { combat_trainer_script_running? }

    # combat-trainer side.
    # before_dying hands its block to Script.at_exit, as the harness's does;
    # workorders_spec redefines the top-level before_dying as a no-op, which
    # in a full-suite run would drop combat-trainer's block.
    allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
    @debug_mode_ct = $debug_mode_ct # the debug arg sets it in CombatTrainer#setup
    # The entry point's plugin glob finds no plugin file under this directory.
    stub_const('SCRIPT_DIR', File.join(Dir.tmpdir, 'hb-ct-contract-no-scripts'))
    $test_settings = base_settings
    $test_data = { spells: base_data('spells'), items: base_data('items') }
    # A double, not the harness class: other specs reopen EquipmentManager.
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', empty_hands: nil, wear_equipment_set?: true))
    allow(DRC).to receive(:bput).with(/^stance set /, 'Setting your')
                                .and_return('Setting your Evasion stance to 100%, your Parry stance to 0%, and your Shield stance to 80%.')
    allow(DRCA).to receive(:parse_regalia).and_return([])
    allow(DRCI).to receive(:count_all_boxes).and_return(0)
    allow(GameState).to receive(:new) do |settings, _equipment_manager|
      trainer_settings << settings
      game_state = GameState.allocate
      game_state.instance_variable_set(:@clean_up_step, nil)
      game_state
    end
    allow(LootProcess).to receive(:new).and_wrap_original do |original, *args|
      original.call(*args).tap do |loot|
        allow(loot).to receive(:execute) do |game_state|
          loot.stow_loot(loot_on_the_ground.shift, game_state) until loot_on_the_ground.empty?
          false
        end
      end
    end
    # A SetupProcess stand-in that finishes each cleanup step in one tick.
    finishes_cleanup_steps = instance_double(SetupProcess)
    allow(finishes_cleanup_steps).to receive(:execute) do |game_state|
      if game_state.cleaning_up? && !game_state.done_cleaning_up?
        cleanup_steps << game_state.clean_up_step
        running_during_cleanup << trainers.last.running
        game_state.next_clean_up_step
      end
      false
    end
    allow(SetupProcess).to receive(:new).and_return(finishes_cleanup_steps)
    [SpellProcess, PetProcess, AbilityProcess, TrainerProcess, AttackProcess].each do |process_class|
      allow(process_class).to receive(:new).and_return(instance_double(process_class, execute: false))
    end
  end

  after do
    expect(combat_trainer_errors).to be_empty, "combat-trainer's entry point raised: #{combat_trainer_errors.map(&:full_message).join("\n")}"
    $debug_mode_ct = @debug_mode_ct
    HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    CombatTrainer.registered_plugins.clear
    $COMBAT_TRAINER = nil
    $HUNTING_BUDDY = nil
  end

  # CombatTrainer#setup starts CTTargets' room, other-engagement and range
  # watches, and the before_dying block stops them. A before_dying cut short
  # by an error (release_cyclics raises in one example below), or a
  # CombatTrainer built and never ended, leaves them on. In Lich the script's
  # death removes its persist: false hooks anyway (lich-5 ScriptDeath and
  # DownstreamHook.cleanup_on_death), and the next run's #setup starts the
  # watches afresh. The harness models neither, so stop them here: a range
  # watch left on makes later specs read every creature as out of reach.
  # A hook of its own, so the error check above cannot skip it.
  after do
    CTTargets.stop_watching_room_refresh
    CTTargets.stop_watching_other_engagement
    CTTargets.stop_watching_ranges
  end

  describe 'starting combat-trainer' do
    # One row per argument CombatTrainer#set_args reads, as hunting_info's
    # args pass them through plan.args, then all of them together: the args,
    # the settings CombatTrainer built from them, and what set_args asked
    # get_settings for (the setup suffix, if any). An optional arg's value is
    # the matched word, lowercased (lich-5 ArgParser), so construct reads
    # 'construct'. Real hunting_info entries pass undead (for example
    # `args: [d0, undead]`).
    [
      [%w[d2], { dance_threshold: 2 }, []],
      [%w[r3], { retreat_threshold: 3 }, []],
      [%w[construct], { construct: 'construct' }, []],
      [%w[undead], { undead: 'undead' }, []],
      [%w[innocence], { innocence: 'innocence' }, []],
      [%w[debug], { debug_mode: 'debug' }, []],
      [%w[back], {}, ['back']],
      [%w[d2 r3 construct undead innocence debug back],
       { dance_threshold: 2, retreat_threshold: 3, construct: 'construct', undead: 'undead', innocence: 'innocence', debug_mode: 'debug' },
       ['back']]
    ].each do |args, expected_settings, expected_get_settings|
      it "hands the hunt's args #{args.inspect} to CombatTrainer: settings #{expected_settings.keys.inspect}, get_settings(#{expected_get_settings.inspect})" do
        clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })
        record_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: args, duration: 30))

        expect(trainer_settings.size).to eq(1)
        expect(trainer_settings.first).to have_attributes(expected_settings)
        expect(get_settings_requests).to eq([expected_get_settings])
      end
    end

    it 'runs the first hunt tick only once the new CombatTrainer is built, published and running' do
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })
      first_tick = record_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(first_tick).to eq(at: 1, newest_trainer: true, running: true)
    end

    it "does not take the previous run's handle, still reading running and at its box limit, for the new one" do
      $test_settings = base_settings(box_loot_limit: 30)
      allow(DRCI).to receive(:count_all_boxes).and_return(30)
      previous = CombatTrainer.new # built, never finished: running is still true
      $COMBAT_TRAINER = previous
      allow(DRCI).to receive(:count_all_boxes).and_return(5)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_boxes: true))

      expect(previous.running).to be(true)
      expect(previous.get_process('loot').at_box_limit?).to be(true)
      expect(buddy.hunt_stop_reason).to eq(:duration)
      expect(previous.instance_variable_get(:@stop)).to be(false)
      expect(trainers.last.running).to be(false)
      expect(clock.ticks).to eq(61)
    end
  end

  # a combat-trainer already running as the
  # hunt started made Lich refuse hunting-buddy's start; the hunt cleared the
  # handle, hunted with the old copy's args and never sent it a stop.
  describe 'when combat-trainer is already running at hunt start' do
    it "stops the running CombatTrainer through every cleanup step, waits for its script to end, then starts a fresh one with the hunt's args" do
      start_combat_trainer_script(%w[d2]) # `;combat-trainer d2`, typed before hunting-buddy
      run_combat_trainer_script # built and published; now in its first `pause @loop_tick`
      old_copy = trainers.first
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })
      first_tick = record_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: %w[r3], duration: 30))

      expect(trainers.size).to eq(2)
      expect(trainer_settings.first).to have_attributes(dance_threshold: 2)
      expect(trainer_settings.last).to have_attributes(retreat_threshold: 3)
      expect(old_copy.running).to be(false)
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow] * 2) # the old copy's, then the fresh one's at the end
      # The old copy ends at +6; Lich refuses the start made that step (its
      # cleanup still finishing) and the retry a second later starts it.
      expect(buddy).to have_received(:start_script).twice
      expect(first_tick).to eq(at: 8, newest_trainer: true, running: true)
      expect(DRC).to have_received(:message).with("***STATUS*** combat-trainer is already running; stopping it to start this hunt's own")
      expect(retreats).to eq([{ running: false, script_running: false }])
    end
  end

  # CombatTrainer used to set $COMBAT_TRAINER only once .new had
  # returned (4-12 s after start_script in game), and its #setup set @stop
  # back to false, so a stop sent in that window was lost. It now publishes
  # itself first, keeps #running false until it is built, and keeps a stop
  # sent while it is being built.
  describe 'while CombatTrainer is being built' do
    # Makes GameState.new, inside CombatTrainer#setup, take `seconds` fake
    # seconds: the combat-trainer script hands the step back to
    # hunting-buddy once a second, as a construction that takes seconds in
    # game does.
    def take_seconds_to_build_the_game_state(seconds)
      allow(GameState).to receive(:new) do |settings, _equipment_manager|
        seconds.times { Fiber.yield }
        trainer_settings << settings
        GameState.allocate.tap { |game_state| game_state.instance_variable_set(:@clean_up_step, nil) }
      end
    end

    # Records the clean-up step (nil: still hunting) each time the attack
    # process runs: it runs last in a tick, after the setup stand-in has moved
    # the step on.
    def record_attack_ticks
      attack_ticks = []
      attacker = instance_double(AttackProcess)
      allow(attacker).to receive(:execute) do |game_state|
        attack_ticks << game_state.clean_up_step
        false
      end
      allow(AttackProcess).to receive(:new).and_return(attacker)
      attack_ticks
    end

    it "keeps hunting-buddy in its start wait while CombatTrainer is built: the handle is the new CombatTrainer, #running false, and over_box_limit? is falsy, not an error, until it is built" do
      take_seconds_to_build_the_game_state(5)
      $test_settings = base_settings(box_loot_limit: 30)
      allow(DRCI).to receive(:count_all_boxes).and_return(30)
      seen = [] # each second before the first tick: [fake second, the handle, its #running, over_box_limit?]
      bound_hunt_loop(buddy, on_pause: lambda { |clock|
        seen << [clock.elapsed.to_i, $COMBAT_TRAINER, $COMBAT_TRAINER&.running, buddy.over_box_limit?] if clock.ticks.zero?
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_boxes: true))

      handle_is_new_trainer = seen.map { |second, handle, running, over| [second, handle.equal?(trainers.first), running, over] }
      expect(handle_is_new_trainer).to eq([
                                            [1, false, nil, nil], # start_script has returned; combat-trainer has not run yet
                                            [2, true, false, nil], # published as #initialize starts; GameState.new takes 5 s
                                            [3, true, false, nil],
                                            [4, true, false, nil],
                                            [5, true, false, nil],
                                            [6, true, false, nil] # built during this pause; the wait ends after it
                                          ])
      expect(buddy.hunt_stop_reason).to eq(:boxes_full) # on the first tick: 30 of 30
      expect(trainers.size).to eq(1)
    end

    [
      ['a bare stop', {}, %w[kill clear_magic dismiss_pet stow]],
      ['stop(emergency: true)', { emergency: true }, %w[clear_magic dismiss_pet stow]]
    ].each do |name, stop_args, expected_steps|
      it "keeps #{name} sent while CombatTrainer is being built, as a fleet manager or `;e $COMBAT_TRAINER.stop` would send it: it cleans up (#{expected_steps.first} first) without hunting, and the hunt ends with :combat_trainer_stopped" do
        take_seconds_to_build_the_game_state(5)
        attack_ticks = record_attack_ticks
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          # In Lich nil.stop is a no-op (the NilClass patch), hence &.
          $COMBAT_TRAINER&.stop(**stop_args) if clock.elapsed == 3
          run_combat_trainer_script
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        expect(trainers.size).to eq(1)
        expect(cleanup_steps).to eq(expected_steps)
        expect(attack_ticks).not_to include(nil)
        expect(trainers.first.running).to be(false)
        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(clock.ticks).to be < 61 # not hunted out the minute
        expect(retreats).to eq([{ running: false, script_running: false }])
      end
    end

    it "clears the previous run's handle at the top of the script's run, before its plugins load, when started by something that leaves the handle set (ulfhara, a fleet manager)" do
      previous = CombatTrainer.allocate
      previous.instance_variable_set(:@running, false)
      $COMBAT_TRAINER = previous
      handle_when_plugins_load = []
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, 'custom'))
        File.write(File.join(dir, 'custom', 'combat-trainer-plugin-handle-probe.rb'), "$ct_handle_probe << $COMBAT_TRAINER\n")
        stub_const('SCRIPT_DIR', dir)
        $ct_handle_probe = handle_when_plugins_load
        start_combat_trainer_script([])

        run_combat_trainer_script
        $COMBAT_TRAINER.stop
        10.times { run_combat_trainer_script }
      ensure
        $ct_handle_probe = nil
      end

      expect(handle_when_plugins_load).to eq([nil])
      expect(trainers.size).to eq(1)
      expect(previous.instance_variable_get(:@stop)).to be_nil
      expect(combat_trainer_script_running?).to be(false)
    end
  end

  describe 'stopping combat-trainer at the end of a hunt' do
    it 'walks CombatTrainer through every cleanup step with running still true, and returns and retreats once, only once running is false and the script has ended' do
      bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(buddy.hunt_stop_reason).to eq(:duration)
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
      expect(running_during_cleanup).to eq([true, true, true, true])
      expect(trainers.size).to eq(1)
      expect(trainers.first.running).to be(false)
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    it 'stops CombatTrainer itself when something outside both scripts calls stop_hunting partway through: :manual_stop, every cleanup step, then one retreat' do
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        buddy.stop_hunting if clock.elapsed == 5 # as coordinator or `;e $HUNTING_BUDDY.stop_hunting` would
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.hunt_stop_reason).to eq(:manual_stop)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping because manual intervention')
      expect(clock.ticks).to eq(5) # ticks at +1..+5: the stop came during the +5 pause
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
      expect(trainers.first.running).to be(false)
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    # stop_hunting(cause = :manual_stop). The bare call above
    # is unchanged; a caller may now pass why, and combat-trainer (#8325) passes
    # one only when the arity allows it.
    it 'takes an optional cause on stop_hunting and reports it, stopping CombatTrainer the same way' do
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        buddy.stop_hunting(:too_injured) if clock.elapsed == 5
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.method(:stop_hunting).arity).to eq(-1)
      expect(buddy.hunt_stop_reason).to eq(:too_injured)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping because you are too injured to hunt')
      expect(clock.ticks).to eq(5)
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
      expect(trainers.first.running).to be(false)
      expect(retreats).to eq([{ running: false, script_running: false }])
    end
  end

  describe "hunting-buddy's bound on its final wait" do
    # A creature that never dies: the processes never finish the 'kill' step,
    # and finish every later step in one tick.
    def never_finish_the_kill
      stuck_on_kill = instance_double(SetupProcess)
      allow(stuck_on_kill).to receive(:execute) do |game_state|
        if game_state.cleaning_up? && !game_state.done_cleaning_up? && !game_state.finish_killing?
          cleanup_steps << game_state.clean_up_step
          game_state.next_clean_up_step
        end
        false
      end
      allow(SetupProcess).to receive(:new).and_return(stuck_on_kill)
    end

    it "lets CombatTrainer's own 120 s cap end a kill that never finishes, and its cleanup, inside the 180 s bound: no stop_script" do
      never_finish_the_kill
      allow(buddy).to receive(:stop_script)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })
      record_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy).not_to have_received(:stop_script)
      expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
      expect(trainers.first.running).to be(false)
      expect(clock.elapsed).to eq(127) # kill step from +2, forced to clear_magic after 120 s at +123, three cleanup steps, then the script ends
      expect(retreats).to eq([{ running: false, script_running: false }])
    end
  end

  describe 'when the real CombatTrainer fails' do
    # hunting-buddy used to hunt out the whole duration with no
    # combat-trainer here (:duration, the 30 s start wait, then 61 ticks).
    it 'ends the hunt and every hunt after it with :combat_trainer_stopped as soon as the script ends, when CombatTrainer.new raises' do
      allow(EquipmentManager).to receive(:new).and_raise(StandardError, 'CombatTrainer#initialize failed')
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(combat_trainer_errors.map(&:message)).to eq(['CombatTrainer#initialize failed'])
      combat_trainer_errors.clear
      expect(trainers).to be_empty
      # published as #initialize starts, so the handle is the partly
      # built CombatTrainer, its #running still false, not nil.
      expect($COMBAT_TRAINER).to be_a(CombatTrainer)
      expect($COMBAT_TRAINER.running).to be(false)
      expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer never started')
      expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
      expect(clock.ticks).to eq(2) # missing on the ticks at +2 and +3 (COMBAT_TRAINER_MISSING_TICKS)
      expect(clock.elapsed).to eq(3) # the script raised during +1 and ended during +2
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    # #running used to stay true in these cases, and the final wait
    # never ended. hunting-buddy used to hunt out the duration with no
    # combat-trainer (:duration, 61 ticks); it now ends the hunt, and every
    # hunt after it, on the second tick in a row the script has been gone
    # (COMBAT_TRAINER_MISSING_TICKS).
    it 'ends the hunt with :combat_trainer_stopped and retreats once when start_combat raises partway through: running is false once the script has ended' do
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        allow(DRStats).to receive(:concentration).and_raise(StandardError, 'start_combat failed') if clock.elapsed == 10
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(combat_trainer_errors.map(&:message)).to eq(['start_combat failed'])
      combat_trainer_errors.clear
      expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer is no longer running')
      expect(clock.ticks).to eq(12) # ticks at +1..+12: it raised during +10, the script ended during +11, gone at +11 and +12
      expect(trainers.first.running).to be(false)
      expect(cleanup_steps).to be_empty
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    it "ends the hunt with :combat_trainer_stopped and retreats once when a combat_tick plugin's :break ends combat-trainer partway through the hunt" do
      breaker = Object.new
      breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 5 }
      CombatTrainer.register_plugin(breaker)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      expect(clock.ticks).to eq(7) # ticks at +1..+7: :break during +5, the script ended during +6, gone at +6 and +7
      expect(trainers.first.running).to be(false)
      expect(cleanup_steps).to be_empty
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    it 'ends the hunt with :combat_trainer_stopped and retreats once when combat-trainer is killed partway through the hunt (;kill), its before_dying run before the killed thread finishes' do
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        if clock.elapsed == 10
          kill_combat_trainer_script
        else
          run_combat_trainer_script
        end
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      expect(clock.ticks).to eq(11) # ticks at +1..+11: killed during +10, gone at +10 and +11
      expect(trainers.first.running).to be(false)
      expect(cleanup_steps).to be_empty
      expect(retreats).to eq([{ running: false, script_running: false }])
    end

    # hunting_info args: [back] start combat-trainer with the back file layered
    # over the setup file (get_settings(['back'])). Its before_dying block
    # released cyclics with a plain get_settings, the setup file's list, so a
    # cyclic only the back file spares was released on the kill.
    it "releases cyclics on a ;kill with the list of the settings combat-trainer read with the hunt's suffix, not the setup file's" do
      $test_settings = base_settings(cyclic_no_release: ['Ghost Shroud'])
      # The block runs at the top level of combat-trainer.lic; the setup file alone there.
      allow(TOPLEVEL_BINDING.receiver).to receive(:get_settings).and_return(base_settings(cyclic_no_release: ['Rite of Contrition']))
      allow(DRCA).to receive(:release_cyclics)
      bound_hunt_loop(buddy, on_pause: lambda { |clock|
        if clock.elapsed == 10
          kill_combat_trainer_script
        else
          run_combat_trainer_script
        end
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: %w[back], duration: 1))

      expect(get_settings_requests).to eq([['back']])
      expect(DRCA).to have_received(:release_cyclics).with(['Ghost Shroud']).once
      expect(DRCA).not_to have_received(:release_cyclics).with(['Rite of Contrition'])
    end

    # The before_dying block clears #running before anything else: Lich ends a
    # before_dying block at its first error, so a step that raises
    # (release_cyclics here) must not keep #running true.
    it 'ends the hunt with :combat_trainer_stopped and retreats once when combat-trainer is killed and a step of its before_dying raises before the end of the block' do
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        if clock.elapsed == 10
          allow(DRCA).to receive(:release_cyclics).and_raise(StandardError, 'release_cyclics failed')
          kill_combat_trainer_script
        else
          run_combat_trainer_script
        end
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(combat_trainer_errors.map(&:message)).to eq(['release_cyclics failed'])
      combat_trainer_errors.clear
      expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      expect(clock.ticks).to eq(11)
      expect(trainers.first.running).to be(false)
      expect(retreats).to eq([{ running: false, script_running: false }])
    end
  end

  describe "a boxes hunt and CombatTrainer's box count" do
    it "stops with :boxes_full on the first tick when CombatTrainer's box count starts at box_loot_limit (30 of 30)" do
      $test_settings = base_settings(box_loot_limit: 30)
      allow(DRCI).to receive(:count_all_boxes).and_return(30)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_boxes: true))

      expect(buddy.hunt_stop_reason).to eq(:boxes_full)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping hunt because have enough boxes')
      expect(clock.ticks).to eq(1)
      expect(trainers.first.running).to be(false)
    end

    it "stops with :boxes_full on the next tick when CombatTrainer stows the box that reaches the limit partway through the hunt (29, then 30 of 30), the game answering \"You put your coffer in your traveler's pack.\"" do
      $test_settings = base_settings(box_loot_limit: 30)
      allow(DRCI).to receive(:count_all_boxes).and_return(29)
      # lich-5 DRC.bput: the first reply pattern that matches the game's line
      # returns its matched text.
      allow(DRC).to receive(:bput).with('stow coffer', any_args) do |_command, *patterns|
        line = "You put your coffer in your traveler's pack."
        patterns.flatten.lazy.map { |p| line.match(p.is_a?(Regexp) ? p : /#{p}/i) }.find(&:itself).to_a.first.to_s
      end
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        loot_on_the_ground << 'coffer' if clock.elapsed == 10
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_boxes: true))

      expect(DRC).to have_received(:bput).with('stow coffer', any_args).once
      expect(trainers.first.get_process('loot').at_box_limit?).to be(true)
      expect(buddy.hunt_stop_reason).to eq(:boxes_full)
      expect(clock.ticks).to eq(10) # ticks at +1..+10: the box came in combat-trainer's run during the +10 pause
      expect(trainers.first.running).to be(false)
    end

    it 'keeps hunting until the time is up one box short of the limit (29 of 30)' do
      $test_settings = base_settings(box_loot_limit: 30)
      allow(DRCI).to receive(:count_all_boxes).and_return(29)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_boxes: true))

      expect(buddy.hunt_stop_reason).to eq(:duration)
      expect(clock.ticks).to eq(61)
    end

    it 'keeps hunting until the time is up when box_loot_limit is unset, as in base.yaml, whatever the box count' do
      expect(base_settings.box_loot_limit).to be_nil
      allow(DRCI).to receive(:count_all_boxes).and_return(500)
      clock = bound_hunt_loop(buddy, on_pause: ->(_clock) { run_combat_trainer_script })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_boxes: true))

      expect(buddy.hunt_stop_reason).to eq(:duration)
      expect(clock.ticks).to eq(61)
    end
  end

  describe "CombatTrainer's SafetyProcess ending the hunt" do
    it 'ends the hunt and every hunt after it through stop_hunting(:ct_concentration), and CombatTrainer cleans up and keeps the cause' do
      $test_settings = base_settings(safety_concentration_minimum: 50)
      $HUNTING_BUDDY = buddy
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        allow(DRStats).to receive(:concentration).and_return(10) if clock.elapsed == 5
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.hunt_stop_reason).to eq(:ct_concentration)
      expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer stopped for low concentration')
      expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
      expect(clock.ticks).to eq(5) # ticks at +1..+5: the stop came in combat-trainer's run during the +5 pause
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
      expect(trainers.first.running).to be(false)
      expect(trainers.first.last_stop_reason).to eq(:ct_concentration)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.hunt_stop_reason).to eq(:ct_concentration)
      expect(trainers.size).to eq(1)
      expect(buddy).to have_received(:start_script).once
    end

    # Version skew: a partial ;repository update or a
    # custom/ copy can leave an older hunting-buddy, whose stop_hunting takes
    # no argument, beside this combat-trainer. A cause passed to it would
    # raise ArgumentError in SafetyProcess before CombatTrainer was told to stop.
    it 'stops an older hunting-buddy whose stop_hunting takes no argument with a bare call: :manual_stop there, the cause still kept in last_stop_reason' do
      $test_settings = base_settings(safety_concentration_minimum: 50)
      $HUNTING_BUDDY = buddy
      buddy.define_singleton_method(:stop_hunting) { @stop_hunting = true } # an older hunting-buddy, before stop_hunting took a cause
      bound_hunt_loop(buddy, on_pause: lambda { |clock|
        allow(DRStats).to receive(:concentration).and_return(10) if clock.elapsed == 5
        run_combat_trainer_script
      })

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.method(:stop_hunting).arity).to eq(0)
      expect(buddy.hunt_stop_reason).to eq(:manual_stop)
      expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
      expect(trainers.first.running).to be(false)
      expect(trainers.first.last_stop_reason).to eq(:ct_concentration)
    end

    # an escape stop is CombatTrainer#stop(emergency: true). The
    # concentration halt above keeps the last kill; an escape skips it, and
    # hunting-buddy's own bare stop after it does not bring the kill back.
    describe 'with an escape stop' do
      # The commands combat-trainer's before_dying block sent with fput. The
      # block runs at the top level of the script (run_lic_entry evaluates it
      # in TOPLEVEL_BINDING), so its fput goes to the top-level object.
      let(:combat_trainer_fputs) { [] }

      before do
        allow(TOPLEVEL_BINDING.receiver).to receive(:fput) { |command| combat_trainer_fputs << command }
      end

      # A Thief who knows Khri Vanish, at safety_escape_health_threshold 90,
      # whose health falls to 87 during the +5 pause. Vanish goes through when
      # `vanish_works` and then shows the character invisible, as the game's
      # IconINVISIBLE does, or only hidden (IconHIDDEN) with
      # `unseen_as: :hidden`. With `seen_again_at`, the character is seen
      # again (neither invisible nor hidden) at that fake second.
      def hunt_until_vanish(vanish_works:, unseen_as: :invisible, seen_again_at: nil)
        $test_settings = base_settings(safety_escape_health_threshold: 90)
        $HUNTING_BUDDY = buddy
        allow(DRStats).to receive(:thief?).and_return(true)
        allow(DRSpells).to receive(:known_spells).and_return({ 'Vanish' => true })
        allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish') do
          if unseen_as == :hidden
            $hidden = vanish_works
          else
            $invisible = vanish_works
          end
          vanish_works
        end
        # A spell prepared when the stop comes, so the before_dying block has
        # one to release: lich-5 XMLData.prepared_spell holds the game's
        # <spell> text, 'None' when nothing is prepared.
        XMLData.prepared_spell = 'Fire Shards'
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          allow(DRStats).to receive(:health).and_return(87) if clock.elapsed == 5
          if clock.elapsed == seen_again_at
            $invisible = false
            $hidden = false
          end
          run_combat_trainer_script
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))
        clock
      end

      it "skips the kill after a Thief's Vanish at health 87 < 90, and sends no 'release spell' at exit while still invisible" do
        clock = hunt_until_vanish(vanish_works: true)

        expect(buddy.hunt_stop_reason).to eq(:ct_vanish)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer stopped to escape with Khri Vanish')
        expect(clock.ticks).to eq(5)
        expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
        expect(trainers.first.running).to be(false)
        expect(trainers.first.last_stop_reason).to eq(:ct_vanish)
        expect(combat_trainer_fputs).not_to include('release spell')
      end

      it "skips the kill after a Vanish that failed too, and sends 'release spell' at exit as usual" do
        hunt_until_vanish(vanish_works: false)

        expect(buddy.hunt_stop_reason).to eq(:ct_vanish)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer stopped to escape with Khri Vanish')
        expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
        expect(trainers.first.running).to be(false)
        expect(combat_trainer_fputs).to include('release spell')
      end

      # hunting-buddy's after-hunt DRC.retreat would undo the Vanish the
      # same way combat-trainer's own clean-up retreat would, so it is left
      # out while $COMBAT_TRAINER.hidden_after_vanish? holds. Every other
      # stop still ends in exactly one retreat.
      describe "hunting-buddy's after-hunt retreat" do
        it 'sends no retreat after a Vanish that left the Thief invisible, once combat-trainer has ended' do
          hunt_until_vanish(vanish_works: true)

          expect(trainers.first.running).to be(false)
          expect(combat_trainer_script_running?).to be(false)
          expect(trainers.first.hidden_after_vanish?).to be(true)
          expect(retreats).to be_empty
        end

        it 'sends no retreat after a Vanish that left the Thief hidden but not invisible' do
          hunt_until_vanish(vanish_works: true, unseen_as: :hidden)

          expect($invisible).to be(false)
          expect(trainers.first.hidden_after_vanish?).to be(true)
          expect(retreats).to be_empty
        end

        it 'retreats once, after combat-trainer has ended, when the Vanish failed' do
          hunt_until_vanish(vanish_works: false)

          expect(trainers.first.hidden_after_vanish?).to be(false)
          expect(retreats).to eq([{ running: false, script_running: false }])
        end

        it 'retreats once when the Thief is seen again before combat-trainer has ended' do
          hunt_until_vanish(vanish_works: true, seen_again_at: 6)

          expect(trainers.first.hidden_after_vanish?).to be(false)
          expect(retreats).to eq([{ running: false, script_running: false }])
          expect(combat_trainer_fputs).to include('release spell')
        end

        it 'retreats once after a concentration halt by a character who was already hidden, with no Vanish' do
          $test_settings = base_settings(safety_concentration_minimum: 50)
          $HUNTING_BUDDY = buddy
          $hidden = true
          bound_hunt_loop(buddy, on_pause: lambda { |clock|
            allow(DRStats).to receive(:concentration).and_return(10) if clock.elapsed == 5
            run_combat_trainer_script
          })

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy.hunt_stop_reason).to eq(:ct_concentration)
          expect(trainers.first.hidden_after_vanish?).to be(false)
          expect(retreats).to eq([{ running: false, script_running: false }])
        end
      end

      it "sends 'release spell' at exit when combat-trainer dies in setup, before $COMBAT_TRAINER is set" do
        # hunting-buddy clears the handle before start_script; CombatTrainer.new
        # raising leaves it nil when the before_dying block runs.
        $COMBAT_TRAINER = nil
        XMLData.prepared_spell = 'Fire Shards'
        start_combat_trainer_script([])
        allow(CombatTrainer).to receive(:new).and_raise(RuntimeError, 'setup failed')

        expect { run_combat_trainer_script }.not_to raise_error

        expect(combat_trainer_errors.map(&:message)).to eq(['setup failed'])
        combat_trainer_errors.clear
        expect(combat_trainer_fputs).to include('release spell')
      end

      it 'skips the kill after a stun at health 70 < 80 with safety_exit_when_stunned, though hunting-buddy then sends its own bare stops' do
        $test_settings = base_settings(safety_exit_when_stunned: true)
        $HUNTING_BUDDY = buddy
        stops = [] # the keyword arguments of each CombatTrainer#stop, in order
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          if clock.elapsed == 2 # built during the +1 pause
            allow(trainers.first).to receive(:stop).and_wrap_original do |original, **kwargs|
              stops << kwargs
              original.call(**kwargs)
            end
          end
          if clock.elapsed == 5
            allow(DRStats).to receive(:health).and_return(70)
            $stunned = true
          end
          run_combat_trainer_script
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:ct_stunned)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping because combat-trainer stopped for a stun at low health')
        expect(clock.ticks).to eq(5)
        expect(stops.first).to eq(emergency: true, reason: :ct_stunned)
        expect(stops.drop(1)).not_to be_empty
        expect(stops.drop(1)).to all(eq({})) # hunting-buddy's bare stop, once a second until it exits
        expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
        expect(trainers.first.running).to be(false)
      end

      it "names a bleed CombatTrainer stops for (base.yaml's stop_hunting_if_bleeding) :bleeding, with hunting-buddy's own bleed check off, and ends every hunt after it" do
        # A real profile cannot split them: stop_hunting_if_bleeding turns on
        # hunting-buddy's own bleed check too. The buddy's is off here (the
        # before block) so only combat-trainer's stop names the cause. Either
        # way #main's stop path then winds down by stop_for_bleeding, with
        # its retreat and tendme stop ('#main' in hunting_buddy_spec).
        $HUNTING_BUDDY = buddy
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          $bleeding = true if clock.elapsed == 5
          run_combat_trainer_script
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:bleeding)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping because you are bleeding')
        expect(clock.ticks).to eq(5)
        expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
        expect(trainers.first.last_stop_reason).to eq(:bleeding)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:bleeding)
        expect(trainers.size).to eq(1)
      ensure
        $bleeding = nil
      end

      it "with hunting-buddy's own bleed check on too, as a real profile has it, leaves both the :bleeding stop and stopped_for_bleeding set, and #main's stop path then winds down as a bleed stop" do
        buddy.instance_variable_get(:@settings).stop_hunting_if_bleeding = true
        $HUNTING_BUDDY = buddy
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          $bleeding = true if clock.elapsed == 5
          run_combat_trainer_script
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:bleeding)
        expect(buddy.instance_variable_get(:@stopped_for_bleeding)).to be(true)
        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true) # so #main takes the stop path first ('#main' in hunting_buddy_spec)
        # hunt_stop_reason above comes from hunting-buddy's own check; this pins combat-trainer's cause.
        expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:bleeding)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping because bleeding')
        expect(retreats.size).to eq(1) # the hunt's own retreat once combat-trainer has exited

        # #main's next step: the stop path ends all hunting the bleed way,
        # retreating again and stopping tendme.
        allow(Script).to receive(:running?).with('tendme').and_return(true)
        allow(buddy).to receive(:stop_script)
        expect(buddy.send(:end_all_hunting_if_stopped, HuntingBuddy::HuntPlan.new(args: []))).to be(true)
        expect(DRC).to have_received(:message).with('***STATUS*** Stopping all hunting because bleeding')
        expect(retreats).to eq([{ running: false, script_running: false }] * 2)
        expect(buddy).to have_received(:stop_script).with('tendme')
      ensure
        $bleeding = nil
      end

      # base.yaml's stop_hunting_if_bleeding gives combat-trainer a
      # heal-over-time grace (SafetyProcess#bleeding_stop_reason: no stop while
      # Heal, Regenerate or Devour is active and vitality is at or above
      # safety_escape_health_threshold, 80 when blank). hunting-buddy's own
      # bleed check, which the same key turns on, has no grace and ends the
      # hunt on the first bleeding tick. The user kept that strict stop;
      # base.yaml and base-help.yaml say the grace then covers only
      # combat-trainer's last kill. Every example bleeds from +5 s.
      %w[Heal Regenerate Devour].each do |spell|
        context "with a bleed while a heal-over-time (#{spell}) is active, at vitality 95" do
          before do
            DRSpells._set_active_spells({ spell => 20 })
            allow(DRStats).to receive(:health).and_return(95)
          end

          after do
            DRSpells._set_active_spells({})
            $bleeding = nil
          end

          it "hunts out the whole duration with only combat-trainer's bleed check on: its heal-over-time grace" do
            $HUNTING_BUDDY = buddy
            clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
              $bleeding = true if clock.elapsed == 5
              run_combat_trainer_script
            })

            buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

            expect(buddy.hunt_stop_reason).to eq(:duration)
            expect(clock.ticks).to eq(61)
            expect(trainers.first.last_stop_reason).to be_nil
            expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
            expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
          end

          it "stops on the first bleeding tick once hunting-buddy's own bleed check is on, as stop_hunting_if_bleeding turns it on in a real profile: no grace for the hunt under hunting-buddy" do
            buddy.instance_variable_get(:@settings).stop_hunting_if_bleeding = true
            $HUNTING_BUDDY = buddy
            clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
              $bleeding = true if clock.elapsed == 5
              run_combat_trainer_script
            })

            buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

            expect(buddy.hunt_stop_reason).to eq(:bleeding)
            expect(buddy.stopped_for_bleeding).to be(true)
            expect(DRC).to have_received(:message).with('***STATUS*** Stopping because bleeding')
            expect(clock.ticks).to eq(5) # the first tick after the +5 s pause, as combat-trainer's graceless stop above
            # combat-trainer did not stop for the bleed: hunting-buddy ended the
            # hunt and stopped it the usual way, last kill included (the
            # grace still holds during that kill).
            expect(trainers.first.last_stop_reason).to be_nil
            expect(buddy.instance_variable_get(:@stop_hunting_cause)).to be_nil
            expect(cleanup_steps).to eq(%w[kill clear_magic dismiss_pet stow])
          end
        end
      end

      # Below the vitality floor the grace no longer holds, so both checks
      # fire; hunting-buddy's still ends the hunt on the first bleeding tick.
      context 'with a bleed while a heal-over-time (Regenerate) is active, at vitality 70 (below the floor)' do
        before do
          DRSpells._set_active_spells({ 'Regenerate' => 20 })
          allow(DRStats).to receive(:health).and_return(70)
        end

        after do
          DRSpells._set_active_spells({})
          $bleeding = nil
        end

        it "stops on the first bleeding tick with hunting-buddy's own bleed check on" do
          buddy.instance_variable_get(:@settings).stop_hunting_if_bleeding = true
          $HUNTING_BUDDY = buddy
          clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
            $bleeding = true if clock.elapsed == 5
            run_combat_trainer_script
          })

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy.hunt_stop_reason).to eq(:bleeding)
          expect(buddy.stopped_for_bleeding).to be(true)
          expect(clock.ticks).to eq(5)
          expect(trainers.first.last_stop_reason).to eq(:bleeding)
          expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:bleeding)
          expect(cleanup_steps).to eq(%w[clear_magic dismiss_pet stow])
        end
      end
    end
  end
end
