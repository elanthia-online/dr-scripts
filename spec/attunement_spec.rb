# frozen_string_literal: true

require_relative 'spec_helper'

load_lic_class('attunement.lic', 'Attunement')

# crossing-training's Empathy turn runs `attunement health <n> rooms=10` and
# relies on rooms= to end the walk when Empathy stalls below its target, and on
# attunement keeping its place so the next turn carries on from there.
RSpec.describe 'Attunement#train_skill room bound' do
  let(:rooms) { [101, 102, 103, 104, 105, 106, 107] }
  let(:walked) { [] }
  let(:stop_walk) { Class.new(StandardError) }

  # An instance in the state #initialize leaves for `attunement health 12
  # rooms=<room_count>` at Empathy 18.
  def walker(room_count)
    Attunement.allocate.tap do |a|
      a.instance_variable_set(:@skill_to_train, 'Empathy')
      a.instance_variable_set(:@room_count, room_count)
      a.instance_variable_set(:@exp_stop_mindstate, 30)
      allow(a).to receive(:get_rooms).and_return(rooms)
      allow(a).to receive(:train_skill_in_room) { |room_id| walked << room_id }
    end
  end

  before do
    SessionVars.attunement_start_room = { 'Empathy' => 0 }
    DRSkill._set_xp('Empathy', 18)
  end

  it 'walks exactly rooms= rooms, wrapping the list, when Empathy never moves' do
    walker(10).train_skill({})

    expect(walked).to eq([101, 102, 103, 104, 105, 106, 107, 101, 102, 103])
  end

  it 'starts the next run where the last one stopped' do
    walker(10).train_skill({})
    walked.clear

    walker(3).train_skill({})

    expect(walked).to eq([104, 105, 106])
  end

  it 'stops before rooms= once Empathy reaches the target' do
    a = walker(10)
    allow(a).to receive(:train_skill_in_room) do |room_id|
      walked << room_id
      DRSkill._set_xp('Empathy', 30) if walked.size == 2
    end

    a.train_skill({})

    expect(walked).to eq([101, 102])
  end

  it 'without rooms= only stops when Empathy reaches the target' do
    a = walker(Float::INFINITY)
    allow(a).to receive(:train_skill_in_room) do |room_id|
      walked << room_id
      raise stop_walk, 'still walking' if walked.size == 50
    end

    expect { a.train_skill({}) }.to raise_error(stop_walk, 'still walking')
    expect(walked.size).to eq(50)
  end
end
