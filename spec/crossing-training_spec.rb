# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('crossing-training.lic', 'CrossingTraining')

RSpec.describe CrossingTraining do
  # cast_spell's moon-spell path: DRCMM.check_moonwatch says whether
  # moonwatch's moon data is available at all (false when moonwatch can't be
  # found, stops, or never publishes); DRCMM.set_moon_data picks a visible moon
  # for data['cast'], falls back to ambient light for Cage of Light, and
  # returns nil when no moon is usable. The real set_moon_data also calls
  # check_moonwatch internally (through visible_moons); it is stubbed here, so
  # check_moonwatch counts below cover only cast_spell's own direct call.
  let(:outdoor_room) { 1234 }
  let(:settings) do
    OpenStruct.new(
      outdoor_room: outdoor_room,
      cambrinth_items: [{ 'name' => 'cambrinth armband', 'cap' => 32, 'stored' => true }],
      dedicated_camb_use: nil,
      cambrinth_invoke_exact_amount: nil,
      custom_spell_prep: nil
    )
  end
  let(:trainer) do
    described_class.allocate.tap { |t| t.instance_variable_set(:@settings, settings) }
  end
  let(:moon_spell) do
    { 'abbrev' => 'moonblade', 'name' => 'Moonblade', 'moon' => true, 'mana' => 5, 'cambrinth' => [[]] }
  end
  let(:cage_of_light) do
    { 'abbrev' => 'col', 'name' => 'Cage of Light', 'moon' => true, 'mana' => 5, 'cambrinth' => [[]] }
  end
  # Moons set_moon_data finds visible, one entry per call (the last repeats).
  let(:visible_moons_per_call) { [[]] }

  before(:each) do
    allow(DRCA).to receive(:check_discern) { |data, _settings| data }
    allow(DRCA).to receive(:prepare?).and_return(true)
    allow(DRCA).to receive(:cast?).and_return(true)
    allow(DRCA).to receive(:release_cyclics)
    allow(DRCA).to receive(:find_charge_invoke_stow)
    allow(DRC).to receive(:bput).with('weather', any_args).and_return('You glance up at the sky.')
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(trainer).to receive(:fput)

    calls = visible_moons_per_call.dup
    allow(DRCMM).to receive(:set_moon_data) do |data|
      moons = calls.size > 1 ? calls.shift : calls.first
      if moons.any?
        data['cast'] = "cast #{moons.first}"
        data
      elsif data['name'].casecmp?('cage of light')
        data['cast'] = 'cast ambient'
        data
      end
    end
  end

  describe '#cast_spell with a moon spell' do
    context 'when moonwatch data is unavailable (check_moonwatch returns false)' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(false) }

      it 'does not check the weather or perceive the moons' do
        trainer.cast_spell(moon_spell, 'Augmentation')

        expect(DRC).not_to have_received(:bput).with('weather', any_args)
        expect(trainer).not_to have_received(:fput).with('perceive moons')
      end

      it 'does not walk even when the character is inside' do
        allow(DRC).to receive(:bput).with('weather', any_args).and_return('inside')

        trainer.cast_spell(moon_spell, 'Augmentation')

        expect(DRCT).not_to have_received(:walk_to)
      end

      it 'does not prepare or cast the spell' do
        trainer.cast_spell(moon_spell, 'Augmentation')

        expect(DRCA).not_to have_received(:prepare?)
        expect(DRCA).not_to have_received(:cast?)
      end

      it 'asks set_moon_data once, so its "no moon" message is printed once' do
        trainer.cast_spell(moon_spell, 'Augmentation')

        expect(DRCMM).to have_received(:set_moon_data).once
      end

      it 'calls check_moonwatch directly once' do
        trainer.cast_spell(moon_spell, 'Augmentation')

        expect(DRCMM).to have_received(:check_moonwatch).once
      end

      it 'still casts Cage of Light on ambient light, which needs no moon' do
        trainer.cast_spell(cage_of_light, 'Augmentation')

        expect(DRCA).to have_received(:prepare?).with('col', 5, nil, 'prepare', false, nil, false, nil)
        expect(DRCA).to have_received(:cast?).with('cast ambient', nil, nil, nil)
        expect(DRCT).not_to have_received(:walk_to)
        expect(trainer).not_to have_received(:fput).with('perceive moons')
      end

      context 'when moonwatch publishes between the check and the moon lookup' do
        let(:visible_moons_per_call) { [%w[xibar]] }

        it 'casts at the moon set_moon_data found' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCA).to have_received(:cast?).with('cast xibar', nil, nil, nil)
        end
      end
    end

    context 'on a Lich whose check_moonwatch returns nil (no availability answer)' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(nil) }

      context 'and no moon is up from inside' do
        let(:visible_moons_per_call) { [[], %w[katamba]] }

        before(:each) do
          allow(DRC).to receive(:bput).with('weather', any_args).and_return('inside')
        end

        it 'still goes to the outdoor room, perceives the moons and casts at the moon found then' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCT).to have_received(:walk_to).with(outdoor_room)
          expect(trainer).to have_received(:fput).with('perceive moons')
          expect(DRCA).to have_received(:cast?).with('cast katamba', nil, nil, nil)
        end
      end

      context 'and a moon is up' do
        let(:visible_moons_per_call) { [%w[xibar]] }

        it 'casts at that moon' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCA).to have_received(:cast?).with('cast xibar', nil, nil, nil)
        end
      end
    end

    context 'when moonwatch data is available' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(true) }

      context 'and a moon is up' do
        let(:visible_moons_per_call) { [%w[katamba]] }

        it 'casts at that moon without going outside' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCA).to have_received(:cast?).with('cast katamba', nil, nil, nil)
          expect(DRCT).not_to have_received(:walk_to)
          expect(trainer).not_to have_received(:fput).with('perceive moons')
        end

        it 'looks the moon up once' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCMM).to have_received(:set_moon_data).once
        end
      end

      context 'and the moon sets between two lookups' do
        # A second lookup would find no moon; the first answer is the one used.
        let(:visible_moons_per_call) { [%w[yavash], []] }

        it 'casts at the moon from the first lookup' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCA).to have_received(:cast?).with('cast yavash', nil, nil, nil)
        end
      end

      context 'and no moon is up from inside' do
        let(:visible_moons_per_call) { [[], %w[xibar]] }

        before(:each) do
          allow(DRC).to receive(:bput).with('weather', any_args).and_return('inside')
        end

        it 'goes to the outdoor room, perceives the moons and casts at the moon found then' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCT).to have_received(:walk_to).with(outdoor_room)
          expect(trainer).to have_received(:fput).with('perceive moons')
          expect(DRCA).to have_received(:cast?).with('cast xibar', nil, nil, nil)
        end
      end

      context 'and no moon is up from outdoors' do
        let(:visible_moons_per_call) { [[], %w[xibar]] }

        it 'perceives the moons without walking' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(DRCT).not_to have_received(:walk_to)
          expect(trainer).to have_received(:fput).with('perceive moons')
          expect(DRCA).to have_received(:cast?).with('cast xibar', nil, nil, nil)
        end
      end

      context 'and still no moon after perceiving' do
        let(:visible_moons_per_call) { [[]] }

        it 'does not prepare or cast' do
          trainer.cast_spell(moon_spell, 'Augmentation')

          expect(trainer).to have_received(:fput).with('perceive moons')
          expect(DRCMM).to have_received(:set_moon_data).twice
          expect(DRCA).not_to have_received(:prepare?)
          expect(DRCA).not_to have_received(:cast?)
        end
      end
    end
  end

  describe '#cast_spell with a spell that needs no moon' do
    it 'does not check moonwatch' do
      allow(DRCMM).to receive(:check_moonwatch)

      trainer.cast_spell({ 'abbrev' => 'ease', 'mana' => 5, 'cambrinth' => [[]] }, 'Augmentation')

      expect(DRCMM).not_to have_received(:check_moonwatch)
      expect(DRCMM).not_to have_received(:set_moon_data)
      expect(DRCA).to have_received(:cast?)
    end
  end
  # After a symbiosis cast, cast_spell moves the spell's stored extra mana
  # ('more' in its UserVars.discerns entry): down by one (not below 0) when
  # the cast fails, up by one when it learned less than
  # symbiosis_learning_threshold. check_discern wrote the entry at the top of
  # cast_spell, but `;discern reset` (discern.lic: UserVars.discerns = {}) can
  # empty it on its own thread before the cast resolves, and a symbiosis
  # discern that drew no recognised reply stores an entry without 'more'.
  describe '#cast_spell symbiosis bookkeeping (UserVars.discerns more)' do
    let(:settings) do
      OpenStruct.new(
        cambrinth_items: [{ 'name' => 'cambrinth armband', 'cap' => 32, 'stored' => true }],
        symbiosis_learning_threshold: 2 # the profiles/base.yaml default
      )
    end
    let(:symbiosis_spell) { { 'abbrev' => 'ease', 'mana' => 5, 'symbiosis' => true, 'cast' => 'cast', 'cambrinth' => [[]] } }

    before(:each) do
      allow(trainer).to receive(:waitcastrt?)
      allow(trainer).to receive(:pause)
      allow(DRSkill).to receive(:getxp).and_return(10) # no learning
    end

    it 'survives a failed cast after ;discern reset emptied UserVars.discerns, and does not re-create the entry' do
      allow(DRCA).to receive(:check_discern) do |data, _settings|
        UserVars.discerns = {} # ;discern reset ran while the spell was preparing
        data
      end
      allow(DRCA).to receive(:cast?).and_return(false)

      expect { trainer.cast_spell(symbiosis_spell, 'Augmentation') }.not_to raise_error

      expect(UserVars.discerns).to eq({})
    end

    it 'survives a failed cast when UserVars.discerns is not set at all' do
      UserVars.discerns = nil
      allow(DRCA).to receive(:cast?).and_return(false)

      expect { trainer.cast_spell(symbiosis_spell, 'Augmentation') }.not_to raise_error

      expect(UserVars.discerns).to be_nil
    end

    it 'counts a missing more as 0 on a failed cast: stores 0, not -1' do
      UserVars.discerns = { 'ease' => { 'mana' => 1, 'cambrinth' => nil } }
      allow(DRCA).to receive(:cast?).and_return(false)

      expect { trainer.cast_spell(symbiosis_spell, 'Augmentation') }.not_to raise_error

      expect(UserVars.discerns['ease']).to eq({ 'mana' => 1, 'cambrinth' => nil, 'more' => 0 })
    end

    it 'counts a non-numeric more as 0 on a cast that learned too little: stores 1' do
      UserVars.discerns = { 'ease' => { 'mana' => 1, 'more' => 'lots' } }
      allow(DRSkill).to receive(:getxp).and_return(10, 11) # +1, one short of the threshold of 2

      expect { trainer.cast_spell(symbiosis_spell, 'Augmentation') }.not_to raise_error

      expect(UserVars.discerns['ease']['more']).to eq(1)
    end

    it 'lowers more by one on a failed cast (2 -> 1), never below 0' do
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }
      allow(DRCA).to receive(:cast?).and_return(false)

      3.times { trainer.cast_spell(symbiosis_spell, 'Augmentation') }

      expect(UserVars.discerns['ease']['more']).to eq(0)
    end

    it 'lowers more by exactly one on a failed cast (2 -> 1)' do
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }
      allow(DRCA).to receive(:cast?).and_return(false)

      trainer.cast_spell(symbiosis_spell, 'Augmentation')

      expect(UserVars.discerns['ease']['more']).to eq(1)
    end

    it 'raises more by one when the cast learned less than the threshold (2 -> 3)' do
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }
      allow(DRSkill).to receive(:getxp).and_return(10, 11)

      trainer.cast_spell(symbiosis_spell, 'Augmentation')

      expect(UserVars.discerns['ease']['more']).to eq(3)
    end

    it 'leaves more alone when the cast learned enough' do
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }
      allow(DRSkill).to receive(:getxp).and_return(10, 12) # +2, exactly the threshold of 2

      trainer.cast_spell(symbiosis_spell, 'Augmentation')

      expect(UserVars.discerns['ease']['more']).to eq(2)
    end
  end
end

# ===========================================================================
# CrossingTraining#running however crossing-training ends
#
# training-manager.lic (`pause 1 while $CROSSING_TRAINER.running`, after its
# stop) and coordinator.lic (`while $CROSSING_TRAINER.running`) wait on
# #running. It used to turn false only on the normal stop path of #main, so an
# error out of the training loop (or out of the walk before it) or a ;kill
# left it true after the script had ended, and both waited forever.
# crossing-training has no plugin hooks, so no :break can end it early: the
# loop's one `break` is the normal stop.
#
# The examples drive the real CrossingTraining#main with the training loop's
# body (#event_loop) stubbed, and the real entry code (the before_dying block,
# `$CROSSING_TRAINER = CrossingTraining.new`, `.main`) through run_lic_entry.
# ===========================================================================
RSpec.describe 'CrossingTraining#running however crossing-training ends' do
  before(:each) do
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(DRC).to receive(:wait_for_script_to_complete)
    allow(DRC).to receive(:stop_playing)
  end

  # A CrossingTraining as #initialize leaves it (running true, no stop) whose
  # training loop runs the given block once per pass. Its pauses are bounded:
  # a loop that never ends fails the example instead of hanging it.
  def trainer_whose_pass(&pass)
    trainer = CrossingTraining.allocate
    { settings: OpenStruct.new(waggle_sets: {}), training_room: 1234, stop: false, running: true, idling: false }
      .each { |name, value| trainer.instance_variable_set(:"@#{name}", value) }
    pauses = 0
    allow(trainer).to receive(:pause) { raise 'the training loop never ended' if (pauses += 1) > 50 }
    passes = 0
    allow(trainer).to receive(:event_loop) { pass&.call(trainer, passes += 1) }
    trainer
  end

  it 'is false after a stop on the normal path, and turns false only once the song has stopped' do
    trainer = trainer_whose_pass { |t, pass| t.stop if pass == 3 }
    trainer.instance_variable_set(:@did_play, true)
    running_at_stop_play = []
    allow(DRC).to receive(:stop_playing) { running_at_stop_play << trainer.running }

    trainer.main

    expect(trainer.running).to be(false)
    expect(running_at_stop_play).to eq([true])
  end

  it 'stays true while a stop waits for a research project, and turns false once the project ends' do
    running_per_pass = []
    trainer = trainer_whose_pass do |t, pass|
      running_per_pass << t.running
      t.stop if pass == 1
      t.instance_variable_set(:@researching, false) if pass == 3
    end
    trainer.instance_variable_set(:@researching, true)

    trainer.main

    expect(running_per_pass).to eq([true, true, true])
    expect(trainer.running).to be(false)
  end

  it 'is false after the training loop raises partway through, and the error still ends main' do
    trainer = trainer_whose_pass { |_t, pass| raise NoMethodError, 'crash in training' if pass == 3 }

    expect { trainer.main }.to raise_error(NoMethodError, 'crash in training')

    expect(trainer).to have_received(:event_loop).exactly(3).times
    expect(trainer.running).to be(false)
  end

  it 'is false when the walk to the training room raises before the loop starts' do
    trainer = trainer_whose_pass
    allow(DRCT).to receive(:walk_to).and_raise(StandardError, 'walk failed')

    expect { trainer.main }.to raise_error(StandardError, 'walk failed')

    expect(trainer).not_to have_received(:event_loop)
    expect(trainer.running).to be(false)
  end

  it 'is false after stop_play raises on the normal stop path' do
    trainer = trainer_whose_pass { |t, _pass| t.stop }
    trainer.instance_variable_set(:@did_play, true)
    allow(DRC).to receive(:stop_playing).and_raise(StandardError, 'stop playing failed')

    expect { trainer.main }.to raise_error(StandardError, 'stop playing failed')

    expect(trainer.running).to be(false)
  end

  it "is false once the script's thread is killed while it idles (;kill), though the loop never finished" do
    trainer = trainer_whose_pass { |t, _pass| t.instance_variable_set(:@idling, true) }
    paused = Queue.new
    allow(trainer).to receive(:pause) do
      paused << true
      sleep
    end
    training_thread = Thread.new { trainer.main }
    paused.pop
    expect(trainer.running).to be(true)

    training_thread.kill.join(5)

    expect(training_thread).not_to be_alive
    expect(trainer.running).to be(false)
  end

  describe 'the before_dying block' do
    let(:dying_blocks) { [] }
    let(:trainer) do
      CrossingTraining.allocate.tap { |t| t.instance_variable_set(:@running, true) }
    end

    before(:each) do
      # Stubbed on main, where run_lic_entry evaluates the entry.
      allow(TOPLEVEL_BINDING.receiver).to(receive(:before_dying)) { |&block| dying_blocks << block }
      allow(Flags).to receive(:delete)
      allow(CrossingTraining).to receive(:new).and_return(trainer)
      # A ;kill at its worst: lich-5 Script#kill runs the before_dying blocks
      # without waiting for the killed thread, so main's ensure has not run.
      allow(trainer).to receive(:main)
      @previous_trainer = $CROSSING_TRAINER
    end

    after(:each) do
      $CROSSING_TRAINER = @previous_trainer
    end

    it "clears #running on a ;kill, before the killed thread has run main's ensure" do
      run_lic_entry('crossing-training.lic', 'CrossingTraining')
      expect($CROSSING_TRAINER).to equal(trainer)
      expect(trainer.running).to be(true)

      dying_blocks.each(&:call)

      expect(trainer.running).to be(false)
    end

    it 'clears #running first, so a failing flag cleanup after it cannot skip it' do
      allow(Flags).to receive(:delete).and_raise(StandardError, 'flag cleanup failed')
      run_lic_entry('crossing-training.lic', 'CrossingTraining')

      expect { dying_blocks.each(&:call) }.to raise_error(StandardError, 'flag cleanup failed')

      expect(trainer.running).to be(false)
    end

    it 'does not raise when no CrossingTraining was ever built ($CROSSING_TRAINER nil)' do
      run_lic_entry('crossing-training.lic', 'CrossingTraining')
      $CROSSING_TRAINER = nil

      expect { dying_blocks.each(&:call) }.not_to raise_error
      expect(Flags).to have_received(:delete).with('ct-song')
    end
  end

  describe 'CrossingTraining#mark_finished' do
    it 'is private: other scripts cannot clear #running through $CROSSING_TRAINER' do
      expect(CrossingTraining.private_method_defined?(:mark_finished)).to be(true)
    end

    it 'turns #running false on a running CrossingTraining, and again on a second call' do
      trainer = trainer_whose_pass

      expect(trainer.send(:mark_finished)).to be(false)
      expect(trainer.running).to be(false)
      expect(trainer.send(:mark_finished)).to be(false)
      expect(trainer.running).to be(false)
    end

    it 'leaves #running false, not nil, on a CrossingTraining that never ran #initialize' do
      trainer = CrossingTraining.allocate

      trainer.send(:mark_finished)

      expect(trainer.running).to be(false)
    end
  end
end

# ===========================================================================
# Which skill outdoorsmanship counts for crossing-training. crossing-training
# runs it for either skill, so each run names its skill: an Outdoorsmanship run
# would otherwise count Perception for a character with outdoorsmanship_perception
# set, and end at once while Perception is full.
# ===========================================================================
RSpec.describe 'CrossingTraining runs outdoorsmanship for the skill it picked' do
  let(:trainer) do
    CrossingTraining.allocate.tap do |t|
      t.instance_variable_set(:@settings, OpenStruct.new)
      t.instance_variable_set(:@training_room, 1234)
    end
  end

  before(:each) do
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(DRC).to receive(:wait_for_script_to_complete)
  end

  it 'passes outdoorsmanship for an Outdoorsmanship run' do
    trainer.train_outdoorsmanship
    expect(DRC).to have_received(:wait_for_script_to_complete).with('outdoorsmanship', ['outdoorsmanship'])
  end

  it 'passes perception for a Perception run' do
    trainer.train_perception
    expect(DRC).to have_received(:wait_for_script_to_complete).with('outdoorsmanship', ['perception'])
  end
end

RSpec.describe 'CrossingTraining#train_empathy hands the perceive health walk to attunement' do
  let(:trainer) do
    instance = CrossingTraining.allocate
    instance.instance_variable_set(:@settings, OpenStruct.new(crossing_training: %w[Empathy Attunement]))
    instance
  end

  before do
    allow(DRC).to receive(:wait_for_script_to_complete)
    DRSkill._set_rank('Empathy', 100)
    DRSkill._set_rank('Attunement', 100)
  end

  it 'asks attunement for the mindstates left up to 30, over at most one turn of rooms' do
    DRSkill._set_xp('Empathy', 18)

    trainer.train_empathy

    expect(DRC).to have_received(:wait_for_script_to_complete).with('attunement', %w[health 12 rooms=10])
  end

  it 'hands attunement the setup profiles this run loaded, after its own arguments' do
    trainer.instance_variable_set(:@profiles, ['shard'])
    DRSkill._set_xp('Empathy', 18)

    trainer.train_empathy

    expect(DRC).to have_received(:wait_for_script_to_complete).with('attunement', %w[health 12 rooms=10 shard])
  end

  it 'does not run attunement once Empathy is at 30' do
    DRSkill._set_xp('Empathy', 30)

    trainer.train_empathy

    expect(DRC).not_to have_received(:wait_for_script_to_complete)
  end

  it 'still drops Empathy from the list below rank 75' do
    DRSkill._set_rank('Empathy', 60)
    DRSkill._set_rank('Attunement', 60)

    trainer.train_empathy

    expect(trainer.instance_variable_get(:@settings).crossing_training).to eq(%w[Attunement])
    expect(DRC).not_to have_received(:wait_for_script_to_complete)
  end
end
