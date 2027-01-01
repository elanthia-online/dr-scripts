# frozen_string_literal: true

require_relative 'spec_helper'

load_lic_class('attunement.lic', 'Attunement')

RSpec.describe Attunement do
  include GameLineFeed

  # DR-Tenuk/2027/01/2027-01-02_00-49-44.xml:6138
  let(:perceived) { 'You reach out with your senses and see blinding (21/21) streams of golden Holy mana radiating through the area.' }
  let(:settings) { OpenStruct.new }

  # Build without initialize, which parses args and trains straight away.
  def attunement(here: false, rooms: Float::INFINITY, skill: 'Attunement')
    instance = Attunement.allocate
    instance.instance_variable_set(:@here, here)
    instance.instance_variable_set(:@room_count, rooms)
    instance.instance_variable_set(:@skill_to_train, skill)
    instance.instance_variable_set(:@exp_stop_mindstate, 34)
    instance
  end

  before do
    allow(DRStats).to receive(:moon_mage?).and_return(false)
    allow(DRStats).to receive(:trader?).and_return(false)
    allow(DRCT).to receive(:walk_to).and_return(true)
    SessionVars.attunement_start_room = { 'Attunement' => 2 }
  end

  describe '#train_skill' do
    context 'with here and rooms=1' do
      it 'perceives once in the current room without reading the room list' do
        sent = bput_replying(perceived)
        runner = attunement(here: true, rooms: 1)
        expect(runner).not_to receive(:get_rooms)

        runner.train_skill(settings)

        expect(DRCT).to have_received(:walk_to).with(Room.current.id).once
        expect(sent).to eq(['perceive'])
      end

      it 'leaves the saved room rotation where the last walking run left it' do
        bput_replying(perceived)

        attunement(here: true, rooms: 1).train_skill(settings)

        expect(SessionVars.attunement_start_room).to eq('Attunement' => 2)
      end

      # The guard that resets a rotation past the end of the list must not
      # measure the saved index against the one-room list of a here run.
      it 'keeps a saved rotation index larger than the one-room list' do
        SessionVars.attunement_start_room = { 'Attunement' => 3 }
        bput_replying(perceived)

        attunement(here: true, rooms: 1).train_skill(settings)

        expect(SessionVars.attunement_start_room).to eq('Attunement' => 3)
      end

      it 'does not perceive once the skill has reached the stop mindstate' do
        DRSkill._set_xp('Attunement', 34)
        sent = bput_replying(perceived)

        attunement(here: true, rooms: 1).train_skill(settings)

        expect(sent).to be_empty
      end
    end

    context 'without here' do
      it 'walks the next room in the list and advances the rotation' do
        bput_replying(perceived)
        runner = attunement(rooms: 1)
        allow(runner).to receive(:get_rooms).and_return([10, 20, 30])

        runner.train_skill(settings)

        expect(DRCT).to have_received(:walk_to).with(30).once
        expect(SessionVars.attunement_start_room).to eq('Attunement' => 0)
      end
    end
  end

  describe '#get_perceive_command' do
    before { allow(DRStats).to receive(:moon_mage?).and_return(true) }

    # magic-training starts a new attunement run for every perceive, so the
    # rotation has to carry over from one run to the next.
    it 'carries the lunar perceive rotation over to the next run' do
      commands = Array.new(4) { attunement(here: true, rooms: 1).get_perceive_command }

      expect(commands).to eq(['perceive mana', 'perceive moons in sky', 'perceive planets', 'perceive mana'])
    end
  end
end
