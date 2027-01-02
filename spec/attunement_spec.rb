# frozen_string_literal: true

require_relative 'spec_helper'

load_lic_class('attunement.lic', 'Attunement')

# crossing-training's Empathy turn runs `attunement health <n> rooms=10` and
# relies on rooms= to end the walk when Empathy stalls below its target, and on
# attunement keeping its place so the next turn carries on from there (the
# startup checks that decide that are covered further down).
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

# The whole start, #initialize included, as Lich 5.27 runs it: CharSettings
# hands a saved container back wrapped in a SettingsProxy
# (lib/common/settings.rb wrap_value_if_container). The proxy's class is not
# Hash, while is_a?, == and != answer for the wrapped value
# (lib/common/settings/settings_proxy.rb), and a write through it is saved.
RSpec.describe 'Attunement startup keeps its place between runs' do
  let(:rooms) { [101, 102, 103, 104, 105, 106, 107] }
  let(:walked) { [] }

  let(:proxy_class) do
    Class.new do
      attr_reader :target

      def initialize(target)
        @target = target
      end

      def is_a?(klass)
        @target.is_a?(klass)
      end

      def ==(other)
        @target == (other.respond_to?(:target) ? other.target : other)
      end

      def !=(other)
        !(self == other)
      end

      def empty?
        @target.empty?
      end

      def [](key)
        value = @target[key]
        value.is_a?(Hash) || value.is_a?(Array) ? self.class.new(value) : value
      end

      def []=(key, value)
        @target[key] = value
      end
    end
  end

  let(:char_settings) do
    store = {}
    wrap = proxy_class
    Object.new.tap do |cs|
      cs.define_singleton_method(:[]) do |name|
        value = store[name]
        value.is_a?(Hash) || value.is_a?(Array) ? wrap.new(value) : value
      end
      cs.define_singleton_method(:[]=) { |name, value| store[name] = value }
    end
  end

  before do
    stub_const('CharSettings', char_settings)
    DRStats.guild = 'Empath'
    DRSkill._set_xp('Empathy', 18)
    $test_settings = OpenStruct.new(hometown: 'Shard', perceive_health_rooms: rooms, attunement_target_increment: 17)
    $parse_args_model = true
  end

  # Runs `;attunement <argv>` once and returns the rooms it walked.
  def run_attunement(*argv)
    $script_vars = [argv.join(' '), *argv]
    walked.clear
    instance = Attunement.allocate
    allow(instance).to receive(:train_skill_in_room) { |room_id| walked << room_id }
    instance.send(:initialize)
    walked.dup
  end

  it 'starts the second run in the same login at the room after the first run stopped' do
    expect(run_attunement('health', '12', 'rooms=3')).to eq([101, 102, 103])

    expect(run_attunement('health', '12', 'rooms=3')).to eq([104, 105, 106])
  end

  it 'starts over at the first room when asked to reset' do
    run_attunement('health', '12', 'rooms=3')

    expect(run_attunement('health', '12', 'rooms=3', 'reset')).to eq([101, 102, 103])
  end

  it 'starts over at the first room when the room list changes' do
    run_attunement('health', '12', 'rooms=3')
    $test_settings.perceive_health_rooms = [201, 202, 203, 204]

    expect(run_attunement('health', '12', 'rooms=3')).to eq([201, 202, 203])
  end

  it 'loads the setup profiles named by the leftover arguments' do
    run_attunement('health', '12', 'rooms=1', 'shard')

    expect($settings_called_with).to eq(['shard'])
  end

  it 'loads only the setup file when no profile is named' do
    run_attunement('health', '12', 'rooms=1')

    expect($settings_called_with).to eq([])
  end
end
